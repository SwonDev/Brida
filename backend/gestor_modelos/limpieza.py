"""Limpieza ejecutable con huella, sobre `propuesta_limpieza`.

- `limpieza preparar --json-stdin`: los elementos que se pueden limpiar, con `id` estable, bytes y si son
  ejecutables. Con `seleccion`, la huella de esa selección exacta.
  Con `repos`, solo esos repositorios de la caché de modelos: es la petición expresa de borrarlos.
- `limpieza ejecutar --json-stdin`: vuelve a escanear y comprueba la huella. Borra a la PAPELERA del disco de cada
  elemento (`~/.Trash` en el del Mac, `<volumen>/.Trashes/<uid>` en los demás) si la admite; si no, de forma definitiva. Siempre con la huella y la lista
  exacta.

Lo de los motores (`limpieza_motores`: programas, versiones, cachés y conversaciones) tiene sus propias reglas y sus
rutas exactas, y se borra del todo: se rehace o se vuelve a descargar. Lo que esté en uso queda esperando.

Reglas fijas para los modelos: solo dentro del almacenamiento de datos o de la caché de modelos elegida (comprobado con `realpath`), nunca
la raíz, una carpeta de primer nivel ni la propia caché; nunca lo que nombran el catálogo, los overrides, los servicios o los LaunchAgents de los modelos, lo que enlaza
una carpeta de fuera de la caché (`pesos_en_uso`), lo que tiene abierto un proceso, ni las descargas de un trabajo vivo, ni un repo de HF que use ComfyUI, un flujo de
generación, el catálogo de generación o el historial de descargas. Al ejecutar se revalida cada elemento (tamaño
e inodo) y se omite el que haya cambiado.

Reparación: la limpieza del 26/11 borró seis repos de HF como «huérfanos» aunque los enlaces de `<raíz>/imagen/**/huggingface` (y el historial de `plan ejecutar`) los
seguían usando para generar. Ningún repo referenciado por esas fuentes vuelve a ser marcado como huérfano.
"""

from __future__ import annotations

import contextlib
import errno
import glob
import hashlib
import json
import os
import re
import secrets
import shutil
import stat
import subprocess
import time
from collections.abc import Callable

from . import bibliotecas, cache_hf, funciones_brida, conversaciones_disco, equipo_remoto, idioma, limpieza_motores, pesos_en_uso, rutas, util
from .almacenamiento_config import nombre_visible, sin_elegir
from .tabla_procesos import ruta_lsof, salida_ps

VERSION_CONTRATO = 1
TIPOS = (
    "blob_sin_repo",
    "revision_antigua",
    "carpeta_vacia",
    "capas_sin_manifiesto",
    "descarga_a_medias",
    "huerfano_carpeta",
    "duplicado",
    "sin_uso",
    "anterior_actualizacion",
    *limpieza_motores.TIPOS,
)
EJECUTABLES_POR_OMISION = set(TIPOS) - {"huerfano_carpeta"}
# Se llevan pesos: antes de ofrecerlos y de borrarlos se mira quién los enlaza, los nombra o los tiene abiertos.
DE_PESOS = {"blob_sin_repo", "revision_antigua", "capas_sin_manifiesto", "huerfano_carpeta", "duplicado", "sin_uso",
            "anterior_actualizacion"}
_PLAZO_S = 600   # con muchos elementos, los que no dé tiempo a mirar se quedan: la app corta la orden a los 900 s
DUPLICADOS = rutas.estado("duplicados.json")
LAUNCH_AGENTS = os.path.expanduser("~/Library/LaunchAgents")


def raiz() -> str:
    """Raíz de datos configurada, fallando cerrado si no está montada.

    Nunca cae a `~/AI`: sin la raíz configurada no se borra nada.
    """
    rutas.exigir_nvme()
    return rutas.NVME


def ruta_papelera(ruta: str) -> str:
    """La papelera del disco donde está `ruta`, sin crear nada: `~/.Trash` si comparte disco con la carpeta personal
    (un cambio de nombre no cruza de disco) y `<volumen>/.Trashes/<uid>` en los demás."""
    actual = os.path.realpath(ruta)
    while not os.path.exists(actual) and actual != os.path.dirname(actual):
        actual = os.path.dirname(actual)
    casa = os.path.realpath(os.path.expanduser("~"))
    if os.stat(actual).st_dev == os.stat(casa).st_dev:
        return os.path.join(casa, ".Trash")
    while not os.path.ismount(actual):
        actual = os.path.dirname(actual)
    return os.path.join(actual, ".Trashes", str(os.getuid()))


def _papelera(ruta: str | None = None) -> str | None:
    """La papelera del disco de `ruta` (por omisión, el del almacén), creada si falta; None si ese disco no la admite."""
    try:
        propia = ruta_papelera(ruta or raiz())
        contenedor = os.path.dirname(propia)
        if not os.path.isdir(contenedor):   # un volumen sin `.Trashes` no tiene papelera
            return None
        os.makedirs(propia, mode=0o700, exist_ok=True)
    except OSError:
        return None
    return propia if rutas.sonda_escritura(propia) == rutas.SI else None   # sin `access()`: se cuelga en smbfs


def _papeleras() -> Callable[[str], str | None]:
    """La papelera a la que iría cada archivo, comprobada una vez por disco: con la que se aprueba una limpieza se ejecuta."""
    por_disco: dict[str, str | None] = {}

    def de(ruta: str) -> str | None:
        carpeta = os.path.dirname(ruta)   # `ruta` puede ser un enlace: se quita de donde está, no de adonde lleva
        try:
            disco = ruta_papelera(carpeta)
        except OSError:
            return None
        if disco not in por_disco:
            por_disco[disco] = _papelera(carpeta)
        return por_disco[disco]
    return de


# ── Seguridad ─────────────────────────────────────────────────────────────────────────────────────────────────
def _hubs() -> list[str]:
    """Las cachés de Hugging Face que se pueden limpiar, sin enlaces: las mismas que se inventarían."""
    return [os.path.realpath(h) for h in bibliotecas.hubs()]


def dentro(ruta: str) -> bool:
    """Dentro del almacenamiento de datos y a dos niveles como mínimo, un repositorio o blob de la caché de modelos, o
    un modelo de una biblioteca anterior: nunca la raíz, una carpeta de primer nivel, la propia caché ni su almacén de
    blobs."""
    base = os.path.realpath(raiz())
    real = os.path.realpath(ruta)
    hubs = _hubs()
    if any(real == hub or real == os.path.join(hub, "blobs") for hub in hubs):
        return False
    if real.startswith(base + os.sep):
        return len(os.path.relpath(real, base).split(os.sep)) >= 2
    for hub in hubs:
        if real.startswith(hub + os.sep):
            return os.path.relpath(real, hub).startswith(("models--", "datasets--", "spaces--", "blobs" + os.sep))
    return any(real.startswith(os.path.realpath(carpeta) + os.sep)
               for b in bibliotecas.anteriores()
               for carpeta in (b.models, b.imagen, b.packs, os.path.join(b.raiz, "ollama", "models")))


def _textos_uso() -> list[str]:
    textos = []
    for fuente in (rutas.CATALOGO, rutas.OVERRIDES, rutas.SERVICIOS):
        try:
            with open(fuente, encoding="utf-8", errors="replace") as f:
                textos.append(f.read())
        except OSError:
            continue
    for plist in (p for etiqueta in (rutas.ETIQUETA, rutas.ETIQUETA_HEREDADA) if etiqueta
                  for p in glob.glob(os.path.join(LAUNCH_AGENTS, f"{etiqueta}.modelo*.plist"))):
        try:
            with open(plist, encoding="utf-8", errors="replace") as f:
                textos.append(f.read())
        except OSError:
            continue
    try:
        from .almacenamiento import _textos_consumidores

        textos += [texto for _, texto in _textos_consumidores()]
    except Exception:  # noqa: BLE001
        pass
    return textos


# ── Repos de HF en uso por generación (reparación) ───────────────────────────────────────────────────
RE_REPO_DIR = re.compile(r"models--[A-Za-z0-9][\w.-]*--[\w.-]+")
RE_REPO_ID = re.compile(r"^[A-Za-z0-9][\w.-]*/[\w.-]+$")
MOTIVO_REPO_GENERACION = "lo usa ComfyUI, un flujo de generación, el catálogo de generación o el historial de descargas"


def _carpeta_repo(repo) -> str | None:
    """`org/nombre` → `.../huggingface/hub/models--org--nombre` (sin tocar el disco)."""
    if not isinstance(repo, str) or not RE_REPO_ID.match(repo) or ".." in repo:
        return None
    return os.path.join(
        os.path.realpath(rutas.HF_HUB), "models--" + repo.replace("/", "--")
    )


def _repos_en_json(datos, sal: set[str]) -> None:
    if isinstance(datos, dict):
        for clave, valor in datos.items():
            if clave in ("repo", "repositorio", "hf_repo") and (
                carpeta := _carpeta_repo(valor)
            ):
                sal.add(carpeta)
            _repos_en_json(valor, sal)
    elif isinstance(datos, list):
        for valor in datos:
            _repos_en_json(valor, sal)


def _referencias_hf(historial: bool = True) -> set[str]:
    """Repos de HF que NUNCA son huérfanos. Solo lectura. Con `historial=False` (borrar un modelo concreto) se omiten
    el historial y los planes de descargas, que nombran cualquier repo descargado. Fuentes:

    - enlaces de ComfyUI en `AI/imagen/**/huggingface` del almacenamiento y sus sidecars `.hf.json`/`.civitai.json`;
    - historial y planes de descargas del gestor, incluidas las canceladas y las fallidas;
    - catálogo de flujos y componentes de generación y lo detectado por ComfyUI;
    - plantillas de generación: los nombres «oficiales» de cada componente se resuelven en esos enlaces.

    No se lee `almacenamiento-cache.json`: su `propuesta_limpieza` es justo la lista que hay que revisar, y
    protegerla sería un bucle que impediría limpiar cualquier huérfano.
    """
    sal: set[str] = set()
    for directorio, _, nombres in (paso for b in bibliotecas.todas() for paso in os.walk(os.path.realpath(b.imagen))):
        for nombre in nombres:
            ruta = os.path.join(directorio, nombre)
            if os.path.islink(ruta):
                sal |= cache_hf.repos_de(ruta)
            if nombre.endswith((".hf.json", ".civitai.json")):
                datos = util.leer_json(ruta, {}) or {}
                if isinstance(datos, dict):
                    if carpeta := _carpeta_repo(datos.get("repo")):
                        sal.add(carpeta)
                    espejo = datos.get("espejo")
                    if isinstance(espejo, dict) and (
                        carpeta := _carpeta_repo(espejo.get("repo"))
                    ):
                        sal.add(carpeta)
    fuentes = [
        rutas.estado(n)
        for n in (
            ("descargas.json", "componentes-comfyui.json", "detecciones-comfyui.json", "indice-instalados.json")
            if historial
            else ("componentes-comfyui.json", "detecciones-comfyui.json")
        )
    ]
    if historial:
        fuentes += sorted(glob.glob(os.path.join(rutas.estado("planes"), "*.json")))
    fuentes += sorted(
        glob.glob(os.path.join(rutas.estado("componentes-grupos"), "*.json"))
    )
    for fuente in fuentes:
        try:
            with open(fuente, encoding="utf-8", errors="replace") as f:
                texto = f.read()
        except OSError:
            continue
        for nombre in RE_REPO_DIR.findall(texto):
            sal.add(os.path.join(os.path.realpath(rutas.HF_HUB), nombre))
        try:
            _repos_en_json(json.loads(texto), sal)
        except ValueError:
            pass
    from . import generar

    for plantilla in sorted(glob.glob(os.path.join(generar.DIR_PLANTILLAS, "*.json"))):
        try:
            datos = util.leer_json(plantilla, {}) or {}
        except (OSError, ValueError):
            continue
        componentes = datos.get("componentes")
        if not isinstance(componentes, dict):
            continue
        for regla in componentes.values():
            if not isinstance(regla, dict) or not isinstance(regla.get("carpeta"), str):
                continue
            for nombre in regla.get("oficiales") or []:
                if isinstance(nombre, str):
                    enlace = bibliotecas.imagen(os.path.join(regla["carpeta"], "huggingface", os.path.basename(nombre)))
                    sal |= cache_hf.repos_de(enlace)
    return sal


def _uso_en_cache(ruta: str, protegidos: set[str], solo_el_enlace: bool = False) -> str | None:
    """Por qué no se puede borrar algo de la caché de HF: su repo está protegido o es un blob común con repos. Lo segundo no
    cuenta si solo se va a quitar un enlace a él."""
    nombres = {os.path.basename(p) for p in protegidos}   # la referencia puede nombrar el repo de otra biblioteca
    try:
        if any(os.path.basename(repo) in nombres for repo in cache_hf.repos_de(ruta)):
            return MOTIVO_REPO_GENERACION
        enlazado = not solo_el_enlace and cache_hf.es_comun(ruta) and cache_hf.usos(ruta)
        return idioma.texto("cache_blob_enlazado") if enlazado else None
    except OSError as e:
        return idioma.texto("cache_uso_desconocido", causa=str(e.strerror or e))


def _nombrada(ruta: str, textos: list[str]) -> bool:
    """Si alguno de esos textos nombra la ruta o algo que hay dentro. Una más larga que empieza igual es otra cosa: el
    original (`…--Zeta-9B`) no lo usa quien usa su conversión (`…--Zeta-9B-4bit`)."""
    for candidata in {ruta, os.path.realpath(ruta)}:
        patron = re.compile(re.escape(candidata) + r"(?![\w-]|\.\w)")
        if any(candidata in t and patron.search(t) for t in textos):
            return True
    return False


def en_uso(
    ruta: str, textos: list[str] | None = None, protegidos: set[str] | None = None, *, solo_el_enlace: bool = False
) -> str | None:
    """Motivo por el que NO se puede tocar, o None. Con `solo_el_enlace`, `ruta` es adonde lleva lo que se quita."""
    textos = _textos_uso() if textos is None else textos
    protegidos = _referencias_hf() if protegidos is None else protegidos
    real = os.path.realpath(ruta)
    if motivo := _uso_en_cache(ruta, protegidos, solo_el_enlace):
        return motivo
    if _nombrada(ruta, textos):
        return idioma.texto("limpieza_nombrada")
    if abierto(real):
        return idioma.texto("limpieza_abierta")
    return None


def abierto(ruta: str) -> bool:
    """Si un proceso tiene abierto ese archivo o algo de esa carpeta, también lo que un repositorio guarda en el almacén
    común de la caché."""
    lsof = ruta_lsof()
    try:
        orden = (
            [lsof, "-t", "+D", ruta, "--", *sorted(cache_hf.comunes_de(ruta))]
            if os.path.isdir(ruta)
            else [lsof, "-t", "--", ruta]
        )
        r = salida_ps(orden, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        return True  # si no se puede saber, se trata como abierto
    return bool(r.strip())


class _Vigia:
    """Quién usa lo que se va a quitar. Lee una sola vez lo que enlazan y nombran los demás: para mirar otra vez hace falta otro.
    Lo que no se puede saber cuenta como en uso."""

    def __init__(self) -> None:
        self._usos: pesos_en_uso.Usos | OSError | None = None

    @property
    def sabe(self) -> bool:
        return not isinstance(self._usos, OSError)

    def _ahora(self) -> pesos_en_uso.Usos:
        if self._usos is None:
            try:
                self._usos = pesos_en_uso.leer()
            except OSError as e:
                self._usos = e
        if isinstance(self._usos, OSError):
            raise self._usos
        return self._usos

    def usos(self, elementos: list[dict]) -> dict[str, str]:
        """{ruta: quién la enlaza o la nombra} de los que usa alguien."""
        res = {}
        for e in elementos:
            ruta, partes = e["ruta"], e.get("_partes") or ()
            try:
                if quien := self._ahora().quien(ruta, partes, modelo=e.get("modelo_id") if e["tipo"] == "sin_uso" else None):
                    res[ruta] = idioma.texto("limpieza_enlazada", quien=quien)
            except OSError as error:
                res[ruta] = idioma.texto("cache_uso_desconocido", causa=str(error.strerror or error))
        return res

    def motivos(self, elementos: list[dict]) -> dict[str, str]:
        """{ruta: por qué no se puede quitar} de los que alguien usa."""
        return _con_los_abiertos(elementos, self.usos(elementos))


def _con_los_abiertos(elementos: list[dict], usos: dict[str, str]) -> dict[str, str]:
    """Los que ya tienen quien los use y, de los demás, los que algún proceso tiene abiertos ahora mismo."""
    res, salen = dict(usos), {}
    for e in elementos:
        if (ruta := e["ruta"]) not in res:
            try:
                salen[ruta] = pesos_en_uso.lo_que_se_va(ruta, e.get("_partes") or ())
            except OSError as error:
                res[ruta] = idioma.texto("cache_uso_desconocido", causa=str(error.strerror or error))
    try:
        abiertos = pesos_en_uso.abiertos(archivo for suyos in salen.values() for archivo in suyos)
    except OSError:
        return res | dict.fromkeys(salen, idioma.texto("limpieza_abierta"))   # si no se puede saber, se trata como abierto
    return res | {ruta: idioma.texto("limpieza_abierta") for ruta, suyos in salen.items()
                  if any((i.st_dev, i.st_ino) in abiertos for i in suyos.values())}


def _motivos_para_ensenar(elementos: list[dict]) -> dict[str, str]:
    """`_Vigia.motivos`, con lo que enlazan y nombran los demás guardado un rato: leerlo tarda segundos y la lista se abre muchas
    veces. Solo sirve para enseñarla: al confirmar y al borrar se lee otra vez. Quien llega mientras otro lo lee espera su
    respuesta."""
    from . import almacenamiento
    archivo = rutas.estado("limpieza-usos.json")
    pedidos = sorted(e["id"] for e in elementos)
    firma = [idioma.resolver(), *(_firma_de_copia(c) if os.path.isfile(c) else None for c in (rutas.CATALOGO, rutas.OVERRIDES))]
    with util.cerrojo(f"{archivo}.lock"):
        visto = util.leer_json(archivo, None)
        if isinstance(visto, dict) and visto.get("firma") == firma and util.reciente(visto.get("ts"), almacenamiento.MAX_EDAD_S) \
                and set(pedidos) <= set(visto.get("pedidos") or []):
            usos = visto["usos"]
        else:
            vigia = _Vigia()
            usos = vigia.usos(elementos)
            if vigia.sabe:   # lo que no se pudo mirar se vuelve a intentar la próxima vez
                util.guardar_json(archivo, {"ts": time.time(), "firma": firma, "pedidos": pedidos, "usos": usos}, 0o600)
    return _con_los_abiertos(elementos, usos)


def motivo_en_uso(ruta: str, partes=(), *, con_su_modelo: bool = False) -> str | None:
    """Por qué no se pueden quitar esos pesos, mirado ahora mismo, o None. `con_su_modelo`: se quitan con el modelo del catálogo
    que es solo eso, así que lo que cuenta es quién más los usa."""
    vigia, suyo = _Vigia(), {}
    if con_su_modelo:
        try:
            duenos = vigia._ahora().modelos_de(ruta)
        except OSError as error:
            return idioma.texto("cache_uso_desconocido", causa=str(error.strerror or error))
        suyo = {"modelo_id": duenos[0]} if len(duenos) == 1 else {}
    elemento = {"tipo": "sin_uso" if suyo else "anterior_actualizacion", "ruta": ruta, "_partes": sorted(partes), **suyo}
    return vigia.motivos([elemento]).get(ruta)


def _descarga_viva() -> bool | set[str]:
    """Los repositorios que tienen una descarga sin acabar, también en pausa, o `True` si no se sabe cuáles son."""
    from . import descargas

    try:
        ocupados = descargas.repos_ocupados()
    except rutas.VolumenCaido:
        return True   # sin la cola no se sabe: se trata como viva y no se limpia nada que pueda ser suyo
    return True if ocupados is None else ocupados


def _de_una_viva(repo: str | None, viva: bool | set[str]) -> bool:
    """Si un archivo a medias es de una descarga sin acabar. El que no se sabe de qué repositorio es, mientras haya alguna."""
    return bool(viva) and (viva is True or repo is None or repo.casefold() in viva)


# ── Escaneo ───────────────────────────────────────────────────────────────────────────────────────────────────
def _id(tipo: str, ruta: str) -> str:
    try:
        inodo = os.lstat(ruta).st_ino
    except OSError:
        inodo = 0
    return hashlib.sha256(f"{tipo}|{ruta}|{inodo}".encode()).hexdigest()[:16]


def _inodo(ruta: str):
    try:
        st = os.lstat(ruta)
        return st.st_ino
    except OSError:
        return None


def _bytes(ruta: str) -> int:
    if os.path.isfile(ruta) or os.path.islink(ruta):
        try:
            return (
                os.lstat(ruta).st_size
                if os.path.islink(ruta)
                else os.path.getsize(ruta)
            )
        except OSError:
            return 0
    total = 0
    for r, _, ns in os.walk(ruta):
        for n in ns:
            try:
                total += os.lstat(os.path.join(r, n)).st_size
            except OSError:
                pass
    # Lo que un repo de la caché de HF tiene en el almacén común y no usa nadie más se va con él.
    return total + sum(os.path.getsize(c) for c in _exclusivos(ruta))


def _exclusivos(ruta: str) -> list[str]:
    try:
        return cache_hf.exclusivos(ruta) if cache_hf.es_repo(os.path.basename(ruta)) else []
    except OSError:
        return []   # sin saber quién lo usa, se queda


_LECTURA: dict = {}


def _motivo_del_disco(tipo: str) -> str | None:
    """Qué es lo que se encontró al leer el disco. La lectura se guarda, y su frase se quedaría en el idioma de aquel día."""
    clave = {"huerfano_carpeta": "limpieza_motivo_huerfano", "descarga_a_medias": "limpieza_motivo_a_medias",
             "carpeta_vacia": "limpieza_motivo_vacia", "capas_sin_manifiesto": "limpieza_motivo_capas",
             "revision_antigua": "limpieza_motivo_revision"}.get(tipo)
    return idioma.texto(clave) if clave else None


def _propuesta_almacenamiento() -> list[dict]:
    """La propuesta de la última lectura del volumen (con caché: responde al momento y, si es vieja, la rehace en
    segundo plano). Anota de cuándo es para que `preparar` lo diga."""
    from . import almacenamiento

    a = almacenamiento.almacenamiento() or {}
    _LECTURA.clear()
    _LECTURA.update(
        {
            "estado": a.get("estado"),
            "calculado": a.get("calculado"),
            "trabajo": a.get("trabajo"),
        }
    )
    return list((a.get("propuesta_limpieza") or {}).get("elementos") or [])


def _propuesta_fresca() -> list[dict]:
    """Para EJECUTAR: el recorrido de ahora mismo (y se guarda en la caché). Una lectura vieja nunca decide un borrado:
    un blob «sin repo» de hace diez minutos puede tener hoy un repo que lo enlaza."""
    from . import almacenamiento

    a = almacenamiento.calcular()
    if a.get("estado") != "ok":
        raise RuntimeError(
            (a.get("error") or {}).get("mensaje") or "no se pudo leer el volumen"
        )
    almacenamiento.guardar_cache(a)
    return list((a.get("propuesta_limpieza") or {}).get("elementos") or [])


def _sin_uso(dias: float) -> list[dict]:
    """Modelos del catálogo sin ninguna petición en `dias` y sin cargar. Ejecutable solo si lo dio de alta el
    gestor, no tiene servicio dedicado y sus pesos solo los nombra esa entrada."""
    from . import historial, retencion
    from .actualizaciones import _hf_de

    try:
        from .estado import estado_menu

        activos = {
            m.get("id")
            for m in (estado_menu() or {}).get("modelos") or []
            if m.get("activo") or m.get("cargado") or m.get("ram_gib")
        }
    except Exception:  # noqa: BLE001
        activos = set()
    catalogo = util.leer_json(rutas.CATALOGO, {}) or {}
    overrides = util.leer_json(rutas.OVERRIDES, {}) or {}
    sal = []
    for ident, spec in sorted(catalogo.items()):
        if not isinstance(spec, dict) or ident in activos:
            continue
        try:
            uso = historial.consultar(dias=dias, modelo=ident)
        except Exception:  # noqa: BLE001
            continue
        if _peticiones(uso):
            continue
        hf = _hf_de(spec)
        ruta = hf[2] if hf else None
        if not ruta:
            continue
        # Las funciones de Brida lo cargan sin pasar por el chat: ahí no constan peticiones.
        if (repo_hf := cache_hf.repo_de(ruta)) and funciones_brida.en_uso_ahora(repo_hf):
            continue
        motivo = None
        otros = json.dumps(
            {k: v for k, v in catalogo.items() if k != ident}, ensure_ascii=False
        )
        if ident not in overrides:
            motivo = idioma.texto("limpieza_ajeno")
        elif spec.get("servicio") or spec.get("servidor_propio"):
            # E2E: solo un servicio propio de verdad. El «compartido» lo da modelos-servicios a todo modelo del
            # catálogo (bajo demanda) y lo retira solo cuando el modelo sale de él: antes bloqueaba a todos.
            motivo = idioma.texto("limpieza_con_servicio")
        elif ruta in otros:
            motivo = idioma.texto("limpieza_pesos_de_otro")
        # E2E: si el repo de HF solo tiene esta instantánea y nadie más lo nombra, se mueve el repo entero (los pesos
        # están en sus `blobs`; mover solo la instantánea dejaba los GB en su sitio).
        repo = (
            os.path.dirname(os.path.dirname(ruta))
            if os.path.basename(os.path.dirname(ruta)) == "snapshots"
            else None
        )
        if (
            motivo is None
            and repo
            and os.path.basename(repo).startswith("models--")
            and repo not in otros
            and sorted(os.listdir(os.path.join(repo, "snapshots")))
            == [os.path.basename(ruta)]
        ):
            ruta = repo
        sal.append(
            {
                "tipo": "sin_uso",
                "ruta": ruta,
                "bytes": None,
                "riesgo": "medio",
                "modelo_id": ident,
                "nombre": spec.get("nombre") or ident,
                "ultimo_uso": retencion.ultimo_uso(ident),
                "motivo": idioma.texto("limpieza_motivo_sin_uso", dias=f"{dias:g}"),
                "ejecutable_forzado": motivo is None,
                "motivo_no_ejecutable": motivo,
            }
        )
    return sal


def _peticiones(uso) -> int:
    if isinstance(
        uso, list
    ):  # historial.consultar: una fila por periodo con su número de peticiones
        return sum(int(f.get("peticiones") or 0) for f in uso if isinstance(f, dict))
    if isinstance(uso, dict):
        for k in ("peticiones", "total", "n"):
            if isinstance(uso.get(k), int):
                return uso[k]
        filas = uso.get("filas") or uso.get("series") or []
        return sum(
            int(f.get("peticiones") or f.get("n") or 0)
            for f in filas
            if isinstance(f, dict)
        )
    return 0


def _anteriores() -> list[dict]:
    from . import trabajos

    sal = []
    for t in trabajos.listar():
        meta = t.get("meta") or {}
        ant = meta.get("anterior_final")
        if (
            t.get("tipo") == "actualizar_modelo"
            and t.get("estado") == "completado"
            and isinstance(ant, dict)
            and ant.get("ruta")
        ):
            sal.append(
                {
                    "tipo": "anterior_actualizacion",
                    "ruta": ant["ruta"],
                    "bytes": None,
                    "riesgo": "bajo",
                    "modelo_id": meta.get("modelo_id"),
                    "motivo": idioma.texto("limpieza_motivo_anterior", modelo=str(meta.get("modelo_id"))),
                }
            )
    return sal


def _duplicados() -> list[dict]:
    """Los confirmados por `verificar_duplicados` (hash calculado de verdad): se propone la copia sin uso."""
    datos = util.leer_json(DUPLICADOS, {}) or {}
    return [
        {
            "tipo": "duplicado",
            "ruta": ruta,
            "bytes": None,
            "riesgo": "bajo",
            "sha256": d.get("sha256"),
            "conserva": d.get("de"),
            "motivo": idioma.texto("limpieza_motivo_duplicado", ruta=str(d.get("de"))),
        }
        for ruta, d in sorted(datos.items())
        if isinstance(d, dict) and d.get("firma") and _queda_la_otra(ruta, str(d.get("de") or ""), d["firma"])
    ]


def _firma_de_copia(ruta: str) -> list[int]:
    info = os.stat(ruta)
    return [info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns]


def _queda_la_otra(ruta: str, otra: str, firma=None) -> bool:
    """Si siguen estando las dos copias que se compararon, cada una con su contenido. Una pudo borrarse o cambiar después."""
    try:
        una, dos = _firma_de_copia(ruta), _firma_de_copia(otra)
    except OSError:
        return False
    return una[:2] != dos[:2] and una[2] == dos[2] and firma in (None, [una, dos])


def _solo_en_el_estudio(ruta: str, otra: str) -> bool:
    """Si es la copia que ve el Estudio: abre lo que hay en cada carpeta de imagen, y no sabe de otra igual en otro sitio."""
    return any(ruta.startswith(os.path.realpath(b.imagen) + os.sep) for b in bibliotecas.todas()) \
        and os.path.dirname(otra) != os.path.dirname(ruta)


def escanear(
    tipos=None,
    dias_sin_uso: float = 30,
    *,
    propios=None,
    propuesta=None,
    sin_uso=None,
    anteriores=None,
    duplicados=None,
    textos=None,
    descarga_viva=None,
    protegidos=None,
    motivos=None,
) -> list[dict]:
    """`motivos`: quién dice por qué no se puede quitar cada cosa; si no se da, se mira ahora mismo."""
    tipos = set(tipos or TIPOS)
    sal = _del_almacen(tipos, dias_sin_uso, propuesta, sin_uso, anteriores, duplicados, textos, descarga_viva,
                       protegidos, motivos or _Vigia().motivos) if tipos - set(limpieza_motores.TIPOS) else []
    for e in (propios or limpieza_motores.elementos)(tipos, dias_sin_uso):
        sal.append({**e, "id": _id(e["tipo"], e["ruta"]), "_inodo": _inodo(e["ruta"]), "_partes": []})
    return sorted(sal, key=lambda e: -(e["bytes"] or 0))


def _del_almacen(tipos: set[str], dias_sin_uso: float, propuesta, sin_uso, anteriores, duplicados, textos, descarga_viva,
                 protegidos, motivos) -> list[dict]:
    """Lo que sobra entre los modelos, mirado quién lo usa. Es lo que tarda: lo de los motores no lo necesita."""
    crudos = [
        e for e in (propuesta or _propuesta_almacenamiento)() if isinstance(e, dict)
    ]
    crudos = [
        {
            **e,
            "tipo": "huerfano_carpeta"
            if str(e.get("tipo", "")).startswith("huerfano")
            else e.get("tipo"),
        }
        for e in crudos
    ]
    crudos += (sin_uso or _sin_uso)(dias_sin_uso) if "sin_uso" in tipos else []
    crudos += (anteriores or _anteriores)() if "anterior_actualizacion" in tipos else []
    crudos += (duplicados or _duplicados)() if "duplicado" in tipos else []
    textos = _textos_uso() if textos is None else textos
    protegidos = _referencias_hf() if protegidos is None else protegidos
    viva = (descarga_viva or _descarga_viva)()
    vistos, sal = set(), []
    for e in crudos:
        tipo, ruta = e.get("tipo"), str(e.get("ruta") or "")
        if tipo not in tipos or not ruta or ruta in vistos:
            continue
        vistos.add(ruta)
        motivo = e.get("motivo_no_ejecutable")
        repo = cache_hf.repo_de(ruta) if tipo == "descarga_a_medias" else None
        if not dentro(ruta):  # lo primero: fuera del almacenamiento nunca, exista o no
            motivo = idioma.texto("limpieza_fuera", disco=nombre_visible("titulo"))
        elif not os.path.lexists(ruta):
            motivo = idioma.texto("limpieza_no_existe")
        elif os.path.basename(ruta.rstrip("/")).startswith("."):
            motivo = idioma.texto("limpieza_oculto")
        elif uso := _uso_en_cache(ruta, protegidos):
            # Reparación: ni con `incluir_huerfanos` se puede borrar un repo que use la generación.
            motivo = uso
        elif tipo == "huerfano_carpeta":
            motivo = motivo or idioma.texto("limpieza_huerfano_expreso")
        elif tipo == "descarga_a_medias" and _de_una_viva(repo, viva):
            motivo = idioma.texto("limpieza_descarga_en_curso")
        elif tipo == "duplicado" and _solo_en_el_estudio(os.path.realpath(ruta), os.path.realpath(str(e.get("conserva") or ""))):
            motivo = idioma.texto("limpieza_imagen_unica")
        elif tipo == "sin_uso" and not e.get("ejecutable_forzado"):
            motivo = motivo or idioma.texto("limpieza_sin_condiciones")
        if motivo is None and tipo not in ("sin_uso", "anterior_actualizacion"):
            if _nombrada(ruta, textos):
                motivo = idioma.texto("limpieza_nombrada")
        partes = [str(p) for p in e.get("partes") or []]
        if motivo is None and not all(acompana(p, ruta) and os.path.lexists(p) for p in partes):
            motivo = idioma.texto("limpieza_cambio")
        b = (
            e.get("bytes")
            if isinstance(e.get("bytes"), int)
            else (_bytes(ruta) if os.path.lexists(ruta) else 0)
        )
        sal.append(
            {
                "id": _id(tipo, ruta),
                "tipo": tipo,
                "ruta": ruta,
                "bytes": b,
                "riesgo": e.get("riesgo") or "bajo",
                "motivo": _motivo_del_disco(tipo) or e.get("motivo"),
                "ejecutable": motivo is None,
                "motivo_no_ejecutable": motivo,
                "conserva": e.get("conserva"),
                "modelo_id": e.get("modelo_id"),
                "nombre": e.get("nombre") or repo,
                "ultimo_uso": e.get("ultimo_uso"),
                "pierde": idioma.texto(f"espacio_pierde_{tipo}"),
                "_inodo": _inodo(ruta),
                "_partes": partes,
            }
        )
    expreso = idioma.texto("limpieza_huerfano_expreso")
    dudosos = [e for e in sal if e["tipo"] in DE_PESOS and e["motivo_no_ejecutable"] in (None, expreso)]
    en_uso_por = motivos(dudosos)
    for e in dudosos:
        if e["ruta"] in en_uso_por:
            e["ejecutable"], e["motivo_no_ejecutable"] = False, en_uso_por[e["ruta"]]
    return sal


def _publico(e: dict, papelera: Callable[[str], str | None]) -> dict:
    return {**{k: v for k, v in e.items() if not k.startswith("_")}, "ubicacion": _ubicacion(e),
            "recuperable": _recuperable(e, papelera)}


def _recuperable(e: dict, papelera: Callable[[str], str | None]) -> str:
    """Cómo se vuelve a tener: `solo` (se rehace al usarlo), `papelera`, `descarga` o `no`."""
    if e["tipo"] in ("cache_paquetes", "conversaciones"):
        return "solo"
    if _papelera_de(e, papelera):
        return "papelera"
    return "descarga" if e["tipo"] in ("motor", "sin_uso", "descarga_a_medias") else "no"


def _ubicacion(e: dict) -> str:
    """La ruta contada desde el almacenamiento: es más corta y no lleva el nombre del disco. Un elemento con varias
    revisiones las nombra todas."""
    if e["tipo"] in limpieza_motores.TIPOS:
        casa = os.path.expanduser("~") + os.sep
        return "~/" + e["ruta"][len(casa):] if e["ruta"].startswith(casa) else e["ruta"]
    carpeta, nombre = os.path.split(e["ruta"])
    otras = [os.path.basename(p) for p in e.get("_partes") or [] if os.path.dirname(p) == carpeta]
    nombres = ", ".join(n[:8] for n in (nombre, *otras)) if otras else nombre
    return os.path.join(carpeta, nombres).removeprefix(raiz().rstrip(os.sep) + os.sep)


def _papelera_de(e: dict, papelera: Callable[[str], str | None]) -> str | None:
    """La papelera a la que irá ese elemento, o `None` si se borra del todo."""
    return None if e["tipo"] in limpieza_motores.TIPOS else papelera(e["ruta"])


def acompana(parte: str, ruta: str) -> bool:
    """Lo que se quita o se restaura con un elemento está a su lado o en su mismo repo, y nunca fuera."""
    carpeta, otra = os.path.dirname(ruta), os.path.dirname(parte)
    if not dentro(parte) or otra == carpeta:
        return dentro(parte)
    try:
        repos = cache_hf.repos_de(carpeta)
        return bool(repos) and cache_hf.repos_de(otra) == repos
    except OSError:
        return False


def huella(elementos: list[dict], papelera: Callable[[str], str | None]) -> str:
    """Liga la confirmación a esos archivos, a su tamaño y a la papelera de la que se podrá recuperar cada uno, si la hay."""
    def partes(e: dict) -> list:
        # Lo de una conversación cambia mientras se decide; lo de un motor es una lista exacta de carpetas, y lo que les
        # pasa a sus modelos.
        return [*e["_piezas"], *e.get("_consecuencias", [])] if e["tipo"] in limpieza_motores.TIPOS and e["tipo"] != "conversaciones" else [
            (p, _inodo(p)) for p in e.get("_partes") or []]

    canon = sorted((e["id"], e["ruta"], None if e["tipo"] in limpieza_motores.TIPOS else e["bytes"], e.get("_inodo"), partes(e),
                    _papelera_de(e, papelera) or "definitivo") for e in elementos)
    return hashlib.sha256(json.dumps(canon, ensure_ascii=False).encode()).hexdigest()


def _todo_recuperable(elementos: list[dict], papelera: Callable[[str], str | None]) -> bool:
    """Si todo irá a una papelera; sin elementos, si la hay en el disco del almacén."""
    if not elementos:
        return papelera(os.path.join(raiz(), "models")) is not None
    return all(_papelera_de(e, papelera) for e in elementos)


def _destino(elegidos: list[dict], papelera: Callable[[str], str | None]) -> str:
    """Qué pasa con lo elegido, dicho a la persona. Puede haber de todo: cada disco tiene su papelera, o no la tiene."""
    recuperables = sum(_papelera_de(e, papelera) is not None for e in elegidos)
    definitivos = len(elegidos) - recuperables
    clave = ("limpieza_definitiva" if not recuperables else "limpieza_mixta" if definitivos else "limpieza_a_papelera")
    frases = [idioma.texto(clave, recuperables=recuperables, definitivos=definitivos)]
    if any(e["tipo"] == "huerfano_carpeta" for e in elegidos):
        frases.append(idioma.texto("limpieza_huerfanos"))
    return " ".join(frases)


def _disco() -> dict:
    try:
        st = os.statvfs(raiz())
        return {
            "volumen_usado": (st.f_blocks - st.f_bfree) * st.f_frsize,
            "volumen_libre": st.f_bavail * st.f_frsize,
        }
    except OSError:
        return {"volumen_usado": None, "volumen_libre": None}


def _ocupado(elementos: list[dict]) -> int | None:
    """Lo usado, ahora mismo, en todos los discos de esos elementos y en el del almacén."""
    discos: dict[int, int] = {}
    for ruta in (raiz(), *(e["ruta"] for e in elementos)):
        while not os.path.exists(ruta) and ruta != os.path.dirname(ruta):
            ruta = os.path.dirname(ruta)
        try:
            info = os.statvfs(ruta)
            discos[os.stat(ruta).st_dev] = (info.f_blocks - info.f_bfree) * info.f_frsize
        except OSError:
            return None
    return sum(discos.values())


def _entrada(datos) -> tuple[dict | None, dict | None]:
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO:
        return None, {"codigo": "entrada", "mensaje": "versión de contrato no admitida"}
    tipos = datos.get("tipos")
    if tipos is not None and (
        not isinstance(tipos, list) or any(t not in TIPOS for t in tipos)
    ):
        return None, {"codigo": "entrada", "mensaje": "tipo de limpieza desconocido"}
    dias = datos.get("dias_sin_uso", 30)
    if (
        isinstance(dias, bool)
        or not isinstance(dias, (int, float))
        or not 1 <= dias <= 3650
    ):
        return None, {"codigo": "entrada", "mensaje": "dias_sin_uso entre 1 y 3650"}
    sel = datos.get("seleccion")
    if sel is not None and (
        not isinstance(sel, list)
        or len(sel) > 5000
        or any(
            not isinstance(i, str) or not re.fullmatch(r"[0-9a-f]{16}", i) for i in sel
        )
    ):
        return None, {"codigo": "entrada", "mensaje": "seleccion: lista de ids"}
    repos = datos.get("repos")
    if repos is not None and (not isinstance(repos, list) or not 1 <= len(repos) <= 50 or not all(map(_carpeta_repo, repos))):
        return None, {"codigo": "entrada", "mensaje": "repos: de 1 a 50 nombres org/modelo"}
    return {
        "tipos": ["huerfano_carpeta"] if repos else tipos,
        "dias": dias,
        "seleccion": sel,
        "repos": repos,
        "incluir_huerfanos": bool(repos) or datos.get("incluir_huerfanos") is True,
    }, None


def _pedidos(repos: list[str], textos: list[str]) -> dict:
    """Lo que se mira cuando la persona pide borrar repositorios concretos de la caché de modelos: solo ellos. Haberlos
    descargado con Brida no los retiene; que los use un motor, un modelo del catálogo o ComfyUI, sí."""
    from . import modelo_ejecutable

    def propuesta() -> list[dict]:
        filas = []
        for repo in repos:
            ruta = bibliotecas.repositorio(repo)
            usado = modelo_ejecutable.de_otro(repo) or _nombrada(ruta, textos)
            filas.append({"tipo": "huerfano_carpeta", "ruta": ruta, "nombre": repo, "riesgo": "medio",
                          "motivo_no_ejecutable": idioma.texto("limpieza_nombrada") if usado else None})
        return filas

    return {"propuesta": propuesta, "propios": lambda *_: [], "protegidos": _referencias_hf(historial=False), "textos": textos}


def _elementos(p: dict, **kw) -> list[dict]:
    """Lo que se puede limpiar con esa entrada: igual al prepararlo y al ejecutarlo."""
    elementos = escanear(p["tipos"], p["dias"], **kw)
    if p["incluir_huerfanos"]:
        for e in elementos:
            if e["tipo"] == "huerfano_carpeta" and e["motivo_no_ejecutable"] == idioma.texto("limpieza_huerfano_expreso"):
                e["ejecutable"], e["motivo_no_ejecutable"] = True, None
    return elementos


def preparar(datos, **kw) -> dict:
    return _preparar(datos, _papeleras(), **kw)


def _preparar(datos, papelera: Callable[[str], str | None], **kw) -> dict:
    p, err = _entrada(datos)
    sal = {
        "version_contrato": VERSION_CONTRATO,
        "estado": "error",
        "error": err,
        "elementos": [],
        "red": {
            "usa": False,
            "proveedores": [],
            "peticiones_estimadas": 0,
            "coste_conocido": None,
        },
        "lee_llavero": False,
    }
    if err:
        return sal
    try:
        rutas.exigir_nvme()
    except rutas.SinNvme as e:
        codigo = "sin_elegir" if sin_elegir() else "volumen"
        return {**sal, "error": {"codigo": codigo, "mensaje": str(e)[:200]}}
    _LECTURA.clear()
    if p["repos"]:
        kw = {**_pedidos(p["repos"], kw.get("textos") or _textos_uso()), **kw}
    pedidos = set(p["seleccion"] or ())
    kw.setdefault("motivos", _motivos_para_ensenar if p["seleccion"] is None else
                  lambda dudosos: _Vigia().motivos([e for e in dudosos if e["id"] in pedidos]))
    elementos = _elementos(p, **kw)
    # Aditivo: de cuándo es la lectura del volumen en que se basa la propuesta y, si se está rehaciendo, el trabajo
    # que la rehace. Sin lectura del volumen («calculando»), la lista solo trae lo demás.
    sal["almacenamiento"] = dict(_LECTURA) if _LECTURA else None
    disco = _disco()
    recuperables = sum(e["bytes"] or 0 for e in elementos if e["ejecutable"])
    sal.update(
        estado="ok",
        elementos=[_publico(e, papelera) for e in elementos],
        bytes_antes=disco,
        bytes_recuperables=recuperables,
        papelera=_todo_recuperable([e for e in elementos if e["ejecutable"]], papelera),
        bytes_despues_estimado=(disco["volumen_usado"] - recuperables)
        if disco["volumen_usado"]
        else None,
    )
    if p["seleccion"] is not None:
        elegidos = limpieza_motores.con_seleccion([e for e in elementos if e["id"] in pedidos])
        faltan = sorted(set(p["seleccion"]) - {e["id"] for e in elegidos})
        no_ejec = [e["id"] for e in elegidos if not e["ejecutable"]]
        if faltan or no_ejec:
            sal["estado"], sal["error"] = (
                "error",
                {
                    "codigo": "seleccion",
                    "mensaje": "la selección tiene elementos "
                    "que ya no están o no se pueden limpiar",
                },
            )
            sal["seleccion_invalida"] = faltan + no_ejec
            return sal
        sal["seleccion"] = {
            "ids": sorted(e["id"] for e in elegidos),
            "bytes": sum(e["bytes"] or 0 for e in elegidos),
            "elementos": [{**_publico(e, papelera), "papelera": _papelera_de(e, papelera) is not None} for e in elegidos],
            "destino": _destino(elegidos, papelera),
        }
        sal["papelera"] = _todo_recuperable(elegidos, papelera)
        sal["confirmacion"] = {
            "requerida": True,
            "huella": huella(elegidos, papelera),
            "confirmado": False,
        }
    return sal


SIDECARS = (".civitai.json", ".hf.json")


def _nombre_en_papelera(ruta: str, papelera: str) -> str:
    nombre = os.path.basename(ruta.rstrip("/"))
    destino = os.path.join(papelera, nombre)
    try:
        os.lstat(destino)   # sin `lexists`: un permiso denegado no puede pasar por «libre» y pisar lo que haya
    except FileNotFoundError:
        return destino
    return os.path.join(papelera, f"{nombre} {time.strftime('%Y-%m-%d %H.%M.%S')}")


def _borrar_comun(comun: str, papelera: str | None, medido: os.stat_result | None = None) -> list[dict]:
    """Retira un blob del almacén común de la caché de HF y sus referencias. Lanza `OSError` si alguien lo usa."""
    with cache_hf.libre(comun) as sin_uso:   # con el cerrojo de `huggingface_hub`: una descarga pudo enlazarlo
        if not sin_uso:
            raise OSError(errno.EBUSY, idioma.texto("cache_blob_enlazado"))
        hechos = [{"ruta": comun, "papelera": _borrar(comun, papelera, medido)}]
        with contextlib.suppress(OSError):
            referencias = comun + cache_hf.REFERENCIAS
            hechos.append({"ruta": referencias, "papelera": _borrar(referencias, papelera)})
    return hechos


def _borrar(ruta: str, papelera: str | None, medido: os.stat_result | None = None) -> str | None:
    """Manda `ruta` a la papelera, o la borra, solo si sigue siendo lo que se midió (disco, inodo y tipo). Su carpeta se abre
    sin seguir enlaces y todo va por ese descriptor: cambiar la ruta por el camino no lleva a borrar otra cosa. Devuelve
    dónde queda; lanza `OSError` si no se quita."""
    from . import gestion
    medido = medido or os.lstat(ruta)
    ruta = gestion._lexica(ruta)
    carpeta, nombre = os.path.split(ruta.rstrip("/"))
    abierta = gestion._abrir_carpeta(carpeta)
    if abierta is None:
        raise OSError(errno.ESTALE, os.strerror(errno.ESTALE))
    fd = abierta[0]
    apartado = f".brida-borrando-{secrets.token_hex(16)}"
    try:
        os.rename(nombre, apartado, src_dir_fd=fd, dst_dir_fd=fd)
        try:
            visto = os.stat(apartado, dir_fd=fd, follow_symlinks=False)
            if not _es_el_mismo(visto, medido):
                raise OSError(errno.ESTALE, os.strerror(errno.ESTALE))
            if papelera:
                destino = _nombre_en_papelera(ruta, papelera)
                os.rename(apartado, destino, src_dir_fd=fd)   # mismo volumen: instantáneo y reversible desde el Finder
                return destino
            # Apartado ya no se puede abrir por su nombre: quien lo use ahora lo abrió antes. Sin Papelera no hay vuelta atrás.
            dentro = pesos_en_uso.lo_que_se_va(os.path.join(carpeta, apartado))
            if pesos_en_uso.abiertos(dentro) & {(i.st_dev, i.st_ino) for i in dentro.values()}:
                raise OSError(errno.EBUSY, idioma.texto("limpieza_abierta"))
            if stat.S_ISDIR(visto.st_mode):
                shutil.rmtree(apartado, dir_fd=fd)
            else:
                os.unlink(apartado, dir_fd=fd)
        except OSError as error:
            if not gestion._renombrar_sin_pisar(fd, apartado, nombre):
                raise OSError(error.errno, f"{error.strerror}; se conserva como {os.path.join(carpeta, apartado)}") from error
            raise
    finally:
        os.close(fd)
    return None


def _es_el_mismo(uno: os.stat_result, otro: os.stat_result) -> bool:
    return (uno.st_dev, uno.st_ino, stat.S_IFMT(uno.st_mode)) == (otro.st_dev, otro.st_ino, stat.S_IFMT(otro.st_mode))


def _medir(rutas_: tuple[str, ...]) -> dict[str, os.stat_result]:
    medidos = {}
    for ruta in rutas_:
        with contextlib.suppress(OSError):
            medidos[ruta] = os.lstat(ruta)
    return medidos


def _es_la_ultima(e: dict, ultimas: set[pesos_en_uso.Inodo]) -> str | None:
    """Si se llevaría la copia que se conserva de un duplicado que se acaba de quitar."""
    salen = pesos_en_uso.lo_que_se_va(e["ruta"], e["_partes"]).values() if ultimas else ()
    return idioma.texto("limpieza_unica_copia") if any((i.st_dev, i.st_ino) in ultimas for i in salen) else None


def _quitar_override(ident: str) -> dict | None:
    """sin_uso: la baja del catálogo, en los overrides (la propaga la cadena de siempre). Devuelve la entrada quitada
    para poder restaurarla (`limpieza restaurar`)."""
    with util.cerrojo(rutas.OVERRIDES + ".lock"):
        over = util.leer_json(rutas.OVERRIDES, {}) or {}
        quitada = over.pop(ident, None)
        if quitada is not None:
            tmp = rutas.OVERRIDES + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(over, f, indent=2, ensure_ascii=False)
            os.replace(tmp, rutas.OVERRIDES)
        return quitada if isinstance(quitada, dict) else None


def reponer_override(ident: str, entrada: dict) -> bool:
    """Vuelve a dar de alta una entrada que quitó una limpieza, si no hay otra con ese id."""
    with util.cerrojo(rutas.OVERRIDES + ".lock"):
        over = util.leer_json(rutas.OVERRIDES, {}) or {}
        if ident in over:
            return False
        over[ident] = entrada
        tmp = rutas.OVERRIDES + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(over, f, indent=2, ensure_ascii=False)
        os.replace(tmp, rutas.OVERRIDES)
        return True


def ejecutar(datos, **kw) -> dict:
    try:
        rutas.exigir_nvme()
    except rutas.SinNvme as e:
        codigo = "sin_elegir" if sin_elegir() else "volumen"
        return {
            "version_contrato": VERSION_CONTRATO,
            "estado": "error",
            "error": {"codigo": codigo, "mensaje": str(e)[:200]},
            "elementos": [],
            "red": {"usa": False, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": None},
            "lee_llavero": False,
        }
    entrada = _entrada(datos)[0]
    if entrada and entrada["repos"]:
        kw = {**_pedidos(entrada["repos"], kw.get("textos") or _textos_uso()), **kw}
    if (
        "propuesta" not in kw
    ):  # borrar decide con el volumen de AHORA (la preparación pudo usar la caché)
        try:
            ahora = _propuesta_fresca()
        except Exception as e:  # noqa: BLE001
            return {
                "version_contrato": VERSION_CONTRATO,
                "estado": "error",
                "elementos": [],
                "error": {"codigo": "volumen", "mensaje": str(e)[:200]},
                "red": {
                    "usa": False,
                    "proveedores": [],
                    "peticiones_estimadas": 0,
                    "coste_conocido": None,
                },
                "lee_llavero": False,
            }
        kw["propuesta"] = lambda: list(ahora)
    papelera = _papeleras()   # la misma para comprobar lo aprobado y para borrar
    prep = _preparar(datos, papelera, **kw)
    if prep["estado"] != "ok" or "confirmacion" not in prep:
        if prep["estado"] == "ok":
            prep["estado"], prep["error"] = (
                "error",
                {"codigo": "seleccion", "mensaje": "falta la selección"},
            )
        return prep
    conf = (
        datos.get("confirmacion") if isinstance(datos.get("confirmacion"), dict) else {}
    )
    if (
        conf.get("confirmado") is not True
        or conf.get("huella") != prep["confirmacion"]["huella"]
    ):
        return {
            **prep,
            "estado": "error",
            "error": {
                "codigo": "confirmacion",
                "mensaje": "confirmación no ligada a esta selección exacta",
            },
        }
    from . import firmas

    if error_firma := firmas.verificar(
        conf, accion="limpieza.ejecutar", huella=prep["confirmacion"]["huella"]
    ):
        return {**prep, "estado": "error", "error": error_firma}
    p = _entrada(datos)[0]
    elementos = {e["id"]: e for e in _elementos(p, **kw)}
    elegidos = limpieza_motores.con_seleccion([elementos[i] for i in prep["seleccion"]["ids"] if i in elementos])
    elementos.update((e["id"], e) for e in elegidos)
    antes = _disco()
    ocupado_antes = _ocupado(elegidos)
    borrados, omitidos, esperan, textos, empezado = [], [], [], kw.get("textos"), time.monotonic()
    ultimas: set[pesos_en_uso.Inodo] = set()   # las copias que se conservan al quitar un duplicado
    for i in prep["seleccion"]["ids"]:
        e = elementos.get(i)
        if (
            not e
            or not e["ejecutable"]
        ):
            omitidos.append({"id": i, "motivo": idioma.texto("limpieza_cambio")})
            continue
        if time.monotonic() - empezado > _PLAZO_S:
            omitidos.append({"id": i, "motivo": idioma.texto("limpieza_sin_tiempo")})
            continue
        if e["tipo"] in limpieza_motores.TIPOS:
            try:
                hecho, ocupaba = limpieza_motores.borrar(e)
            except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
                omitidos.append({"id": i, "motivo": str(error)[:300]})
                continue
            fila = {"id": i, "tipo": e["tipo"], "ruta": e["ruta"], "bytes": ocupaba, "papelera": None, "acompanantes": [],
                    "_modelo_id": e.get("modelo_id"), "_override": None}
            (borrados if hecho else esperan).append(fila)
            continue
        medidos = _medir((e["ruta"], *(e.get("_partes") or ())))   # antes de mirar si se usa: es lo que se comprueba y lo que se quita
        if e["ruta"] not in medidos or medidos[e["ruta"]].st_ino != e.get("_inodo"):
            omitidos.append({"id": i, "motivo": "cambió desde la preparación"})
            continue
        if not dentro(e["ruta"]):
            omitidos.append({"id": i, "motivo": idioma.texto("limpieza_fuera", disco=nombre_visible("titulo"))})
            continue
        motivo = (
            en_uso(e["ruta"], textos, kw.get("protegidos"))
            if e["tipo"] not in ("sin_uso", "anterior_actualizacion")
            else (
                idioma.texto("limpieza_abierta")
                if abierto(os.path.realpath(e["ruta"]))
                else None
            )
        )
        if motivo is None and any(abierto(os.path.realpath(parte)) for parte in e["_partes"]):
            motivo = idioma.texto("limpieza_abierta")
        if motivo is None and e["tipo"] == "duplicado" and not _queda_la_otra(e["ruta"], e["conserva"]):
            motivo = idioma.texto("limpieza_unica_copia")
        if motivo:
            omitidos.append({"id": i, "motivo": motivo})
            continue
        destino_papelera = papelera(e["ruta"])
        quitada = None
        try:
            # Lo del almacén común que se queda sin nadie se va con el repo o con los enlaces de esta revisión.
            comunes = [*_exclusivos(e["ruta"]),
                       *(os.path.realpath(p) for p in e["_partes"] if os.path.islink(p) and cache_hf.es_comun(os.path.realpath(p)))]
            # La procedencia (`.civitai.json`, `.hf.json`) va con su archivo; huérfana, lo seguiría dando por
            # instalado.
            sidecars = [] if os.path.isdir(e["ruta"]) else [
                e["ruta"] + sufijo for sufijo in SIDECARS
                if os.path.isfile(e["ruta"] + sufijo) and not os.path.islink(e["ruta"] + sufijo)]
            acompanantes = []
            # Lo último antes de quitar nada: desde que se decidió, alguien ha podido enlazarlo, nombrarlo o abrirlo.
            if e["tipo"] in DE_PESOS and (motivo := _Vigia().motivos([e]).get(e["ruta"]) or _es_la_ultima(e, ultimas)):
                omitidos.append({"id": i, "motivo": motivo})
                continue
            if e["tipo"] == "sin_uso" and e.get("modelo_id"):
                quitada = _quitar_override(e["modelo_id"])
            if cache_hf.es_comun(e["ruta"]):
                principal, *acompanantes = _borrar_comun(e["ruta"], destino_papelera, medidos[e["ruta"]])
                final = principal["papelera"]
            else:
                final = _borrar(e["ruta"], destino_papelera, medidos[e["ruta"]])
            if e["tipo"] == "duplicado":
                ultimas.add(tuple(_firma_de_copia(e["conserva"])[:2]))
            for parte in (*(p for p in e["_partes"] if p in medidos), *sidecars):
                with contextlib.suppress(OSError):
                    acompanantes.append({"ruta": parte, "papelera": _borrar(parte, destino_papelera, medidos.get(parte))})
            for comun in comunes:
                with contextlib.suppress(OSError):   # si alguien lo usa todavía, se queda
                    acompanantes += _borrar_comun(comun, destino_papelera)
        except OSError as error:
            if quitada is not None:
                reponer_override(
                    e["modelo_id"], quitada
                )  # no se borró: la entrada vuelve
            omitidos.append(
                {
                    "id": i,
                    "motivo": idioma.texto("limpieza_no_se_pudo", causa=str(error.strerror or type(error).__name__)),
                }
            )
            continue
        borrados.append(
            {
                "id": i,
                "tipo": e["tipo"],
                "ruta": e["ruta"],
                "bytes": e["bytes"],
                "papelera": final,
                "acompanantes": acompanantes,
                "_modelo_id": e.get("modelo_id"),
                "_override": quitada,
            }
        )
        if e["tipo"] == "sin_uso" and e.get("modelo_id"):
            with contextlib.suppress(OSError, RuntimeError, ValueError):   # sin el modelo no sirven; si falla, salen en la lista
                conversaciones_disco.quitar_modelo(e["modelo_id"])
    despues, ocupado_despues = _disco(), _ocupado(elegidos)
    liberados = ocupado_antes - ocupado_despues if ocupado_antes is not None and ocupado_despues is not None else None
    toca_catalogo = any(b["tipo"] == "sin_uso" for b in borrados)
    en_papelera = sum(b["bytes"] or 0 for b in borrados if b["papelera"])
    a_papelera = any(b["papelera"] for b in borrados) if borrados else prep["papelera"]
    movidos = sum(b["bytes"] or 0 for b in borrados)
    # El cuadre explícito entre lo anunciado y lo liberado. En modo papelera, el espacio del volumen no se libera
    # hasta vaciarla: queda como `pendiente_de_vaciar`.
    cotejo = {
        "anunciado": prep["seleccion"]["bytes"],
        "procesado": movidos,
        "omitido": prep["seleccion"]["bytes"] - movidos,
        "liberado_real": liberados,
        "pendiente_de_vaciar": en_papelera,
        "diferencia": (movidos - en_papelera - liberados)
        if liberados is not None
        else None,
    }
    from . import operaciones

    try:
        operacion_id = operaciones.registrar_limpieza(
            "papelera" if a_papelera else "definitivo", borrados, cotejo
        )
    except OSError:
        operacion_id = None
    nombres = {i: e.get("nombre") or e.get("modelo_id") or os.path.basename(e["ruta"].rstrip("/")) for i, e in elementos.items()}
    borrados, esperan, omitidos = ([{**{k: v for k, v in b.items() if not k.startswith("_")}, "nombre": nombres.get(b["id"])}
                                    for b in filas] for filas in (borrados, esperan, omitidos))
    return {
        "version_contrato": VERSION_CONTRATO,
        "estado": "ok",
        "error": None,
        "modo": "papelera" if a_papelera else "definitivo",
        "bytes_antes": antes,
        "bytes_despues": despues,
        "liberados": liberados,
        "en_papelera": en_papelera,
        "cotejo": cotejo,
        "operacion_id": operacion_id,
        "restaurable": bool(a_papelera and borrados and operacion_id),
        "borrados": borrados,
        "omitidos": omitidos,
        "esperan": esperan,
        "confirmacion": {**prep["confirmacion"], "confirmado": True},
        "propagacion": {
            "automatizacion": "ai.gestor-modelos-app.modelos-autodetectar → modelos-sincronizar",
            "estado": "desconocido",
            "destinos": equipo_remoto.destinos(),
            "iniciada_por_app": False,
        }
        if toca_catalogo
        else {
            "automatizacion": None,
            "estado": "no_aplica",
            "destinos": [],
            "iniciada_por_app": False,
        },
    }


# ── verificar_duplicados (trabajo) ────────────────────────────────────────────────────────────────────────
def hashes_conocidos() -> dict:
    """{sha256: ruta} de lo que ya trae su hash en el nombre o en un sidecar (sin leer los archivos)."""
    conocidos = {}
    for ruta in (r for hub in _hubs() for r in glob.glob(os.path.join(hub, "models--*", "blobs", "*"))):
        n = os.path.basename(ruta)
        if re.fullmatch(r"[0-9a-f]{64}", n) and os.path.isfile(ruta):
            conocidos.setdefault(n, ruta)
    for ruta in glob.glob(
        os.path.join(raiz(), "ollama", "models", "blobs", "sha256-*")
    ):
        n = os.path.basename(ruta)[7:]
        if re.fullmatch(r"[0-9a-f]{64}", n):
            conocidos.setdefault(n, ruta)
    from . import (
        indice_instalados,
    )  # Sin recorrer el almacenamiento (cada ruta se comprueba abajo)

    for sc in indice_instalados.leer():
        sha = str(sc.get("sha256") or "").lower()
        ruta = os.path.join(os.path.dirname(sc["_ruta"]), sc.get("archivo") or "")
        if re.fullmatch(r"[0-9a-f]{64}", sha) and os.path.isfile(ruta):
            conocidos.setdefault(sha, ruta)
    return conocidos


MAX_VERIFICAR = 200 * 1024**3


def verificar_duplicados(
    al_progreso=None, *, conocidos=None, candidatos=None, comprobar=None
) -> dict:
    """Trabajo: SHA-256 de los candidatos sueltos (como mucho 200 GiB). Los confirmados se guardan para `escanear`;
    nunca se propone un blob de HF ni de Ollama (los usa su repo o su manifiesto), solo la copia suelta."""
    conocidos = hashes_conocidos() if conocidos is None else conocidos
    por_ruta = {v: k for k, v in conocidos.items()}
    pares = candidatos_duplicados(conocidos) if candidatos is None else candidatos
    total = min(
        sum(os.path.getsize(s) for s, _ in pares if os.path.isfile(s)), MAX_VERIFICAR
    )
    hechos, confirmados, leidos = 0, {}, 0
    for suelto, conocido in pares:
        if comprobar:
            comprobar()
        try:
            tam = os.path.getsize(suelto)
        except OSError:
            continue
        if leidos + tam > MAX_VERIFICAR:
            break
        h = hashlib.sha256()
        with open(suelto, "rb") as f:
            for trozo in iter(lambda: f.read(8 * 1024 * 1024), b""):
                h.update(trozo)
                hechos += len(trozo)
                if al_progreso:
                    al_progreso(hechos, total)
        leidos += tam
        if h.hexdigest() == por_ruta.get(conocido):
            confirmados[suelto] = {"sha256": h.hexdigest(), "de": conocido, "firma": [_firma_de_copia(suelto), _firma_de_copia(conocido)]}
    previos = util.leer_json(DUPLICADOS, {}) or {}
    previos = {r: d for r, d in previos.items() if os.path.exists(r)}
    previos.update(confirmados)
    util.guardar_json(DUPLICADOS, previos)
    return {
        "candidatos": len(pares),
        "verificados_bytes": leidos,
        "confirmados": len(confirmados),
    }


def candidatos_duplicados(conocidos: dict | None = None) -> list[tuple[str, str]]:
    """Archivos sueltos (AI/models, AI/imagen) del mismo tamaño que uno de hash conocido: [(suelto, conocido)]."""
    conocidos = hashes_conocidos() if conocidos is None else conocidos
    por_tam = {}
    for sha, ruta in conocidos.items():
        try:
            por_tam.setdefault(os.path.getsize(ruta), []).append(ruta)
        except OSError:
            continue
    sal = []
    carpetas = [os.path.join(raiz(), carpeta) for carpeta in ("models", "imagen")]
    for biblioteca in bibliotecas.anteriores():
        carpetas += [biblioteca.models, biblioteca.imagen]
    for carpeta in carpetas:
        for r, _, ns in os.walk(carpeta):
            for n in ns:
                ruta = os.path.join(r, n)
                if os.path.islink(ruta) or not n.lower().endswith(
                    (".gguf", ".safetensors", ".bin", ".ckpt", ".pt")
                ):
                    continue
                try:
                    tam = os.path.getsize(ruta)
                except OSError:
                    continue
                for otro in por_tam.get(tam, []):
                    if os.path.realpath(otro) != os.path.realpath(ruta):
                        sal.append((ruta, otro))
    return sal
