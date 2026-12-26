"""`modelos-control almacenamiento --json` (pantalla de almacenamiento de la app): SOLO LECTURA.

Da el espacio del volumen, el tamaño y la fecha de cada carpeta de primer nivel de la raíz de datos de la IA, los
repositorios de la caché de Hugging Face, las carpetas de models/ y packs/, y los modelos de Ollama. Cada uno trae
quién lo usa (el catálogo de chat, el de imagen u otros servicios conocidos). También da los pesos huérfanos y una
propuesta de limpieza que es SOLO INFORMATIVA: este módulo nunca borra, mueve ni escribe nada. El borrado seguirá
exigiendo la confirmación del usuario por otra orden.

Coste: el recorrido completo del volumen (`calcular`) pasó de ~0,3 s (108 000 archivos) a ~10 s con ~1 millón de
archivos tras llevar los motores al almacenamiento de datos. Por eso `almacenamiento()` responde al momento con la
última lectura en caché (`calculado` es la hora real de esa lectura) y, si tiene más de MAX_EDAD_S o no existe, la
rehace en segundo plano como trabajo (`tipo: almacenamiento`; nunca dos a la vez). El volumen (libre y ocupado) se
lee siempre al momento. Búsqueda de nombres con tope de profundidad, tamaño y número de archivos. Ante la duda, un
elemento cuenta como «en uso»: una propuesta de limpieza nunca debe incluir algo que use un servicio. Los tamaños
son el espacio asignado de cada archivo; los clones APFS cuentan enteros en cada sitio, así que el dato real de
ocupación es el libre del volumen.
"""
from __future__ import annotations

import contextlib
import datetime as _dt
import json
import os
import re
import stat
import threading
import time
from collections import Counter
from collections.abc import Iterator

from . import bibliotecas, cache_hf, idioma, permiso_macos, pesos_en_uso, pesos_estado, relojes, rutas, util
from .almacenamiento_config import (almacen_conectado, aviso_sin_almacen, inaccesible, montaje_de, sin_elegir,
                                    nombre_visible, volumen_del_almacen)

VERSION = 1
H = os.path.expanduser("~")
VOLUMEN = os.path.dirname(rutas.NVME)
RAIZ = rutas.NVME
HUB = rutas.HF_HUB   # se elige aparte de RAIZ: puede ser una caché que la persona ya tenía en otra carpeta
OLLAMA = f"{RAIZ}/ollama/models"
CATALOGOS = [rutas.CATALOGO, rutas.OVERRIDES, rutas.CATALOGO_IMAGEN]
# Dónde se busca por nombre a los consumidores que no están en el catálogo (EmbeddingGemma, Laya, Whisper…).
CONSUMIDORES = [*((f"{H}/{n}", 0) for n in (".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile", ".profile")),
                (f"{H}/Library/LaunchAgents", 1), (f"{H}/.config", 3), (f"{H}/.local/bin", 1),
                (f"{H}/.local/lib/gestor_modelos", 1), (f"{H}/.embeddinggemma/src", 4), (f"{H}/AI/runtimes", 2)]
SALTAR = {".venv", "venv", "site-packages", "node_modules", ".git", "build", "__pycache__", "dist", "cache"}
MAX_ARCHIVO = 1 << 20
MAX_GRANDE = 8 << 20
MAX_ARCHIVOS = 6000
_DESCARGA_DE_OLLAMA_S = 3600
# Un archivo sin acabar de bajar: el de `huggingface_hub`, o el de Brida (`rangos.parcial`), que solo escribe en los blobs de un
# repositorio. Fuera de ahí, un `.parcial` es la copia de una importación, que puede estar en marcha.
_A_MEDIAS = re.compile(r"\.incomplete\Z|/(?:models|datasets|spaces)--[^/]+/blobs/[^/]+\.parcial\Z")
TIPOS = {"huggingface": "caché de Hugging Face", "models": "modelos", "packs": "packs de modelos",
         "ollama": "Ollama (modelos y estado)", "mtp": "cabezas MTP", "mtplx": "sesiones de MTPLX",
         "omlx": "oMLX", "splash": "Splash (caché)", "megakernel-zoo": "megakernel-zoo (estado de mkserve)",
         "strata-components": "componentes de Strata", "qwegn": "Qwegn", "runtimes": "motores",
         "install": "instalaciones", "referencias": "referencias", "conversation-spill": "volcado de conversaciones",
         "llama.cpp": "llama.cpp", "llamacpp": "llama.cpp (conversaciones)", "lmstudio": "LM Studio (externo)", "torch": "PyTorch",
         "cache": "caché de paquetes", "generaciones": "creaciones"}

# Las carpetas propias que guardan modelos de un tipo. Las demás de Brida son cachés, motores, conversaciones y creaciones: no son
# modelos, y no les falta un tipo.
MODALIDAD_DE_CARPETA = {"imagen": "imagen", "adaptadores": "imagen", "magenta-rt": "musica", "mtp": "texto", "traduccion": "texto",
                        "strata-components": "texto", "megakernel-zoo": "texto"}
# Carpetas de primer nivel que Brida crea y vuelve a usar: vacías no sobran, solo están sin estrenar.
ESTRUCTURA = frozenset({"adaptadores", "cache", "comfyui", "datasets", "estado", "generaciones", "huggingface", "imagen",
                        "llama.cpp", "llamacpp", "locales", "magenta-rt", "models", "motores-datos", "mtp", "mtplx", "ollama",
                        "omlx", "packs", "pruebas-gestor", "runtimes", "runtimes-locales", "splash",
                        "strata-components", "sushi", "torch", "traduccion"})


def _iso(ts: float | None) -> str | None:
    return _dt.datetime.fromtimestamp(ts, _dt.timezone.utc).isoformat(timespec="seconds") if ts else None


def _recorrer_entradas_acotado(base: str, avisos: list[str] | None = None):
    """Como os.walk(base) sin seguir enlaces, pero con listados acotados: un listado NO se salta con aviso y uno
    LENTO conserva lo ya leído (el ayudante devuelve las entradas parciales)."""
    pila = [base]
    while pila:
        raiz = pila.pop()
        entradas, estado = rutas.scandir_entradas_acotado(raiz, avisos=avisos)
        if estado == rutas.NO:
            rutas._anotar_sin_permiso(avisos, raiz)
            continue
        dirs, nombres = [], []
        for nombre, clase in entradas:
            if clase == "d":
                dirs.append(nombre)
            else:
                nombres.append(nombre)
        yield raiz, dirs, nombres
        pila.extend(os.path.join(raiz, d) for d in reversed(dirs))


def _real(ruta: str) -> str:
    """La ruta sin enlaces, con plazo; si no contesta, la misma ruta."""
    return rutas.realpath_acotado(ruta) or ruta


def _bajo(ruta: str, base: str) -> bool:
    return ruta == base or ruta.startswith(base.rstrip("/") + "/")


def _hubs() -> list[str]:
    """Las cachés de Hugging Face que se inventarían, sin repetir: la elegida, la que cuelga del almacén y las de las
    bibliotecas anteriores."""
    res, vistos = [], set()
    for hub in (HUB, f"{RAIZ}/huggingface/hub", *(b.hub for b in bibliotecas.anteriores())):
        if (real := _real(hub)) not in vistos:
            vistos.add(real)
            res.append(hub)
    return res


def _carpetas_externas() -> list[tuple[str, str]]:
    """(nombre, ruta) de las carpetas con modelos que no están dentro de RAIZ: una caché en otra carpeta, otro disco o
    un enlace que sale de ella, y las bibliotecas anteriores."""
    base = _real(RAIZ)
    carpetas = [("huggingface", hub) for hub in _hubs()]
    for b in bibliotecas.anteriores():
        carpetas += [("imagen", b.imagen), ("models", b.models), ("packs", b.packs),
                     ("ollama", os.path.join(b.raiz, "ollama"))]
    return [(nombre, ruta) for nombre, ruta in carpetas if not _bajo(_real(ruta), base)]


def _raices_reales() -> list[str]:
    """Lo que se recorre, sin enlaces y sin repetir: RAIZ y las carpetas de modelos que un enlace lleva fuera."""
    res: list[str] = []
    for ruta in (RAIZ, *_hubs(), f"{RAIZ}/models", f"{RAIZ}/packs", *_de_ollama(), *(r for _, r in _carpetas_externas())):
        real = _real(ruta)
        if not any(_bajo(real, base) for base in res) and rutas.es_directorio_acotado(real) != rutas.NO:
            res.append(real)
    return res


def _recorrer(avisos: list[str] | None = None) -> tuple[dict, list]:
    """{ruta real de archivo: (bytes asignados, mtime)} del almacén y sus cachés, y las descargas a medias."""
    archivos = {}
    for base in _raices_reales():
        for raiz, _dirs, nombres in _recorrer_entradas_acotado(base, avisos):
            for n in nombres:
                ruta = os.path.join(raiz, n)
                estado, st = rutas.stat_acotado(ruta, seguir=False)
                if estado != rutas.SI or st is None or stat.S_ISLNK(st.st_mode):
                    continue
                archivos[ruta] = (st.st_blocks * 512, st.st_mtime)
    return archivos, [ruta for ruta in archivos if _A_MEDIAS.search(ruta)]


def _suma(archivos: dict, prefijo: str) -> tuple[int, int, float | None]:
    prefijo = _real(prefijo)
    p = prefijo.rstrip("/") + "/"
    sel = [v for k, v in archivos.items() if k.startswith(p) or k == prefijo]
    return sum(b for b, _ in sel), len(sel), max((m for _, m in sel), default=None)


def _bytes_de(ruta: str) -> int:
    """Espacio asignado de lo que hay bajo `ruta`. No sigue enlaces: una caché no arrastra los pesos que enlace."""
    total = 0
    for raiz, dirs, nombres in os.walk(ruta):
        dirs[:] = [d for d in dirs if not os.path.islink(os.path.join(raiz, d))]
        for n in nombres:
            try:
                info = os.lstat(os.path.join(raiz, n))
            except OSError:
                continue
            total += getattr(info, "st_blocks", 0) * 512 or info.st_size
    return total


def _en_la_cache(ruta: str) -> dict:
    """De qué repositorios sale una ruta registrada y por qué archivo de una instantánea pasa. Vacío si no sale de ninguno o
    no se puede saber."""
    try:
        repos, blob = cache_hf.repos_de(ruta), cache_hf.blob_de(ruta)
    except OSError:
        return {}
    return {"repos": repos, "archivo": blob.instantanea if blob else None}


def _rutas_del_catalogo() -> list[dict]:
    """Cada ruta que nombra el catálogo (modelo, motor, campo), resuelta con realpath (`~/AI/models` enlaza al almacenamiento configurado)."""
    refs = []

    def visitar(valor, modelo, motor, campo):
        if isinstance(valor, dict):
            for k, v in valor.items():
                if campo is None and k == "motores" and isinstance(v, dict):
                    for m, sub in v.items():
                        visitar(sub, modelo, m, None)
                else:
                    visitar(v, modelo, motor, k)
        elif isinstance(valor, list):
            for v in valor:
                visitar(v, modelo, motor, campo)
        elif isinstance(valor, str) and (valor.startswith(("/", "~/"))):
            ruta = os.path.expanduser(valor)
            if inaccesible(ruta):
                # En un almacenamiento que no responde no se resuelve: se compara tal cual (ante la duda, en uso).
                refs.append({"modelo": modelo, "motor": motor, "campo": campo, "ruta": os.path.abspath(ruta),
                             "destino": os.path.abspath(ruta)})
                return
            # Dos formas: con el último enlace sin resolver (un archivo de un snapshot de HF es un enlace a su blob y
            # tiene que seguir contando para su repo) y resuelta del todo.
            refs.append({"modelo": modelo, "motor": motor, "campo": campo,
                         "ruta": os.path.join(os.path.realpath(os.path.dirname(ruta)), os.path.basename(ruta)),
                         "destino": os.path.realpath(ruta), **_en_la_cache(ruta)})
        elif isinstance(valor, str) and campo == "modelo_ollama":
            refs.append({"modelo": modelo, "motor": motor, "campo": campo, "ollama": valor})
        elif isinstance(valor, str) and campo in ("modelo_hf", "repo") and "/" in valor:
            refs.append({"modelo": modelo, "motor": motor, "campo": campo, "repo": valor.split(":")[0]})
    for ruta in CATALOGOS:
        try:
            datos = json.load(open(ruta, encoding="utf-8"))
        except (OSError, ValueError):
            continue
        modelos = datos.get("modelos", datos) if isinstance(datos, dict) else {}
        for ident, spec in (modelos.items() if isinstance(modelos, dict) else []):
            visitar(spec, ident, (spec or {}).get("motor") if isinstance(spec, dict) else None, None)
    return refs


def _recorrer_sin_seguir(base: str):
    """`os.walk(base)` sin mirar nunca el destino de un enlace: `os.walk` clasifica cada entrada con un `stat` que
    sigue enlaces, y un enlace de ~/AI/runtimes a un recurso de red caído lo dejaría colgado. Los enlaces van a la
    lista de archivos (quien llama los descarta, como antes) y el orden de recorrido es el de `os.walk`."""
    pila = [base]
    while pila:
        raiz = pila.pop()
        try:
            with os.scandir(raiz) as it:
                entradas = list(it)
        except OSError:
            continue
        dirs, nombres = [], []
        for e in entradas:
            try:
                (dirs if e.is_dir(follow_symlinks=False) else nombres).append(e.name)
            except OSError:
                nombres.append(e.name)
        yield raiz, dirs, nombres
        pila.extend(os.path.join(raiz, d) for d in reversed(dirs))


def _de_brida(ruta: str) -> bool:
    """Si es un enlace a un archivo de Brida, de esta copia o de la instalada: habla de todos los modelos y no es otro servicio."""
    if not os.path.islink(ruta):
        return False
    real, propia = os.path.realpath(ruta), os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
    return _bajo(real, propia) or "/gestor_modelos/" in real or "/Brida.app/" in real


def _archivos_consumidores() -> Iterator[tuple[str, str]]:
    """(carpeta, archivo) de lo que puede nombrar pesos. Una carpeta enlazada se sigue una vez y si sale de las que ya se miran:
    así guardan muchos su configuración. De ella no se leen los documentos, y a los modelos no se entra."""
    pendientes, vistas = list(CONSUMIDORES), set()
    bases, modelos = [os.path.realpath(b) for b, _ in CONSUMIDORES], [os.path.realpath(r) for r in (RAIZ, *_hubs())]
    while pendientes:
        base, profundidad = pendientes.pop(0)
        if inaccesible(base):
            continue
        if os.path.isfile(base) or not permiso_macos.deja_abrir(base):   # lo que no se deja abrir lo apunta quien lo lea
            yield os.path.dirname(base), base
            continue
        enlazada = os.path.islink(base) and os.path.realpath(base) in vistas
        for raiz, dirs, nombres in _recorrer_sin_seguir(base) if os.path.isdir(base) else ():
            nivel = raiz[len(base):].count(os.sep)
            dirs[:] = [] if nivel >= profundidad else [d for d in dirs if d not in SALTAR and not d.startswith(".")]
            for n in nombres:
                ruta = os.path.join(raiz, n)
                if nivel < profundidad and n not in SALTAR and not n.startswith(".") and os.path.islink(ruta) and not inaccesible(ruta) and os.path.isdir(ruta):
                    real = os.path.realpath(ruta)
                    if real not in vistas and not any(_bajo(real, b) for b in (*bases, *modelos)) and not any(_bajo(m, real) for m in modelos):
                        vistas.add(real)
                        pendientes.append((ruta, profundidad - nivel - 1))
                    continue
                if not (enlazada and n.lower().endswith(pesos_en_uso.DOCUMENTOS)):
                    yield raiz, ruta


def _textos_consumidores(sin_leer: list[str] | None = None, *, grandes: bool = False) -> list[tuple[str, str]]:
    """(ruta, texto) de los archivos de configuración donde otros servicios nombran sus pesos. Con tope: en `sin_leer` quedan los
    que no se han podido leer y pueden nombrar alguno. `grandes`: también los listados de más de `MAX_ARCHIVO`, que solo sirven
    para buscar rutas; por su nombre, los hay que citan todos los modelos que existen."""
    sin_leer = [] if sin_leer is None else sin_leer
    res, vistos = [], 0
    for raiz, ruta in _archivos_consumidores():
        if vistos >= MAX_ARCHIVOS:
            sin_leer.append(raiz)
            return res
        if ruta.endswith((".bak", ".log", ".jsonl", ".db", ".sqlite3")) or ".antes" in os.path.basename(ruta):
            continue
        try:
            if inaccesible(ruta) or _de_brida(ruta) or not os.path.exists(ruta):
                continue
            if not permiso_macos.deja_abrir(ruta):
                sin_leer.append(ruta)
                continue
            if not os.path.isfile(ruta):
                continue
            with open(ruta, "rb") as f:
                if (ocupa := os.fstat(f.fileno()).st_size) > MAX_ARCHIVO:
                    if not grandes:
                        continue
                    if pesos_en_uso.descifrar(f.read(4096)) is None:
                        continue   # un programa
                    if ocupa > MAX_GRANDE:
                        sin_leer += [ruta] if pesos_en_uso.nombra_alguna(f, _hubs()) else []
                        continue
                    f.seek(0)
                texto = pesos_en_uso.descifrar(f.read())
        except FileNotFoundError:
            continue
        except OSError:
            sin_leer.append(ruta)
            continue
        if texto is not None:
            vistos += 1
            res.append((ruta, texto))
    return res


def _corto(ruta: str) -> str:
    return "~" + ruta[len(H):] if ruta.startswith(H) else ruta


def _leer_usos(textos: list, avisos: list[str], sin_leer: list[str]) -> pesos_en_uso.Usos | None:
    """Quién enlaza o abre cada archivo desde fuera de las cachés, o None si no se puede saber: entonces nada sobra."""
    try:
        return pesos_en_uso.leer(CATALOGOS, textos, _hubs(), sin_leer)
    except OSError as e:
        avisos += [str(e)] if str(e) not in avisos else []
        return None


def _uso(unidad_ruta: str, nombres: list[str], refs: list[dict], textos: list, destinos=None,
         usos_de_fuera: pesos_en_uso.Usos | None = None) -> list[dict]:
    """Quién usa la unidad. `destinos()` da los archivos a los que llevan sus enlaces: una ruta registrada que acaba
    en uno de ellos (un enlace de otra carpeta, un blob compartido) también la usa."""
    unidades = {unidad_ruta, _real(unidad_ruta)}
    usos = [{"modelo": r["modelo"], "motor": r["motor"], "campo": r["campo"]} for r in refs
            if any(x and _bajo(x, u) for x in (r.get("ruta"), r.get("destino")) for u in unidades)]
    usos += [{"modelo": r["modelo"], "motor": r["motor"], "campo": r["campo"]} for r in refs
             if r.get("repo") and f"models--{r['repo'].replace('/', '--')}" == os.path.basename(unidad_ruta)]
    if not usos and destinos is not None and any(r.get("destino") for r in refs):
        alcanzados = destinos()
        usos = [{"modelo": r["modelo"], "motor": r["motor"], "campo": r["campo"]} for r in refs
                if r.get("destino") in alcanzados]
    unicos, vistos = [], set()
    for u in usos:
        if (u["modelo"], u["motor"], u["campo"]) not in vistos:
            vistos.add((u["modelo"], u["motor"], u["campo"]))
            unicos.append(u)
    if not unicos:   # nadie en el catálogo: ¿lo nombra la configuración de otro servicio?
        externos = [_corto(ruta) for ruta, texto in textos
                    if not ruta.lower().endswith(pesos_en_uso.DOCUMENTOS) and any(n and n in texto for n in nombres)]
        unicos += [{"consumidor": c} for c in externos[:3]]
    if not unicos:   # sin saberlo no se dice que sobra
        try:
            quien = usos_de_fuera.quien(unidad_ruta) if usos_de_fuera else idioma.texto("comparte_desconocido")
        except OSError:
            quien = idioma.texto("comparte_desconocido")
        unicos += [{"consumidor": quien}] if quien else []
    return unicos


def _destinos(ruta: str, avisos: list[str]) -> set:
    """Archivos de verdad a los que apuntan los enlaces de un repo (snapshots y blobs), con sondas acotadas."""
    res = set()
    for raiz, _dirs, nombres in _recorrer_entradas_acotado(ruta, avisos):
        for x in nombres:
            r = os.path.join(raiz, x)
            estado, info = rutas.stat_acotado(r, seguir=False)
            if estado == rutas.SI and info is not None and stat.S_ISLNK(info.st_mode):
                destino = rutas.realpath_acotado(r)
                if destino is not None:
                    res.add(destino)
                    continue
            if estado == rutas.LENTO or info is not None and stat.S_ISLNK(info.st_mode):
                rutas._anotar_lento(avisos, r)
    return res


def _artefacto(repo: str, carpeta: str, hub: str) -> dict:
    """Rol del artefacto local por sus archivos (un draft DFlash/DSpark/MTP no es un modelo utilizable)."""
    if not carpeta.startswith("models--"):
        return {"artefacto": None, "pesos": []}
    try:
        from . import artefactos
        pesos = artefactos.locales_hf(repo, hub)
        resumen = artefactos.resumen_local(pesos)
    except Exception:   # noqa: BLE001
        return {"artefacto": None, "pesos": []}
    return {"artefacto": resumen, "pesos": [{k: p[k] for k in ("nombre", "revision", "rol", "fuente")} for p in pesos]}


def _blobs_exclusivos(ruta: str, revisiones: list[str], sobrantes: list[str], avisos: list[str]) -> dict[str, str] | None:
    """{blob del repo: archivo al que lleva} de los que solo enlazan las revisiones sobrantes. `None` si algo no se pudo leer
    entero: sin saber qué enlazan las revisiones que se conservan, no se puede dar ningún blob por sobrante."""
    sin_leer: list[str] = []
    nombres, leida = rutas.scandir_nombres_acotado(f"{ruta}/blobs", avisos=sin_leer)
    por_destino = {rutas.realpath_acotado(f"{ruta}/blobs/{n}"): f"{ruta}/blobs/{n}" for n in nombres}
    enlazados: dict[bool, set[str]] = {True: set(), False: set()}
    completo = leida == rutas.SI and None not in por_destino
    for revision in revisiones:
        for raiz, _, archivos in _recorrer_entradas_acotado(f"{ruta}/snapshots/{revision}", sin_leer):
            for x in archivos:
                destino = rutas.realpath_acotado(os.path.join(raiz, x))
                completo = completo and destino is not None
                if destino in por_destino:
                    enlazados[revision in sobrantes].add(destino)
    avisos += [aviso for aviso in sin_leer if aviso not in avisos]
    if not completo or sin_leer:
        return None
    return {por_destino[d]: d for d in enlazados[True] - enlazados[False]}


def _enlaces_de_las_caches(avisos: list[str]) -> tuple[dict[str, dict[str, set]], list[str]]:
    """({caché: {carpeta: archivos a los que llevan sus enlaces}}, lo que no se pudo leer). Para saber quién usa cada blob
    cuenta cualquier carpeta de cualquiera de las cachés."""
    res, sin_leer = {}, []
    for hub in _hubs():
        estado = rutas.es_directorio_acotado(hub)
        if estado == rutas.LENTO:
            rutas._anotar_lento(sin_leer, hub)
        nombres, leida = rutas.scandir_nombres_acotado(hub, avisos=sin_leer) if estado == rutas.SI else ([], estado)
        if (estado, leida) == (rutas.SI, rutas.NO):
            rutas._anotar_sin_permiso(sin_leer, hub)
        res[hub] = {c: _destinos(f"{hub}/{c}", sin_leer) for c in sorted(nombres)
                    if c != "blobs" and rutas.es_directorio_acotado(f"{hub}/{c}") != rutas.NO}
    avisos.extend(a for a in sin_leer if a not in avisos)
    return res, sin_leer


def _repos_hf(archivos: dict, refs: list, textos: list, avisos: list[str],
              usos_de_fuera: pesos_en_uso.Usos | None) -> tuple[list, list, dict]:
    """(repositorios, propuestas de limpieza, {carpeta: bytes que se van con ese repositorio}) de todas las cachés."""
    enlaces, sin_leer = _enlaces_de_las_caches(avisos)
    usos = Counter(d for destinos_de in enlaces.values() for destinos in destinos_de.values() for d in destinos)
    compartidos = {d for d, n in usos.items() if n > 1}
    repos, viejas, propios = [], [], {}
    for hub, destinos_de in enlaces.items():
        for carpeta in destinos_de:   # se listan los tipos que Brida sabe describir
            if carpeta.startswith(("models--", "datasets--", "spaces--")):
                ficha, vieja, suyos = _repo_hf(hub, carpeta, destinos_de[carpeta], compartidos, archivos, refs, textos, avisos,
                                              usos_de_fuera)
                repos.append(ficha)
                viejas += vieja
                propios[ficha["ruta"]] = suyos
    limpieza = viejas + _blobs_sin_repo(set(usos), archivos, refs)
    if limpieza and not sin_leer and usos_de_fuera:
        try:   # otra biblioteca, o un modelo montado en otra carpeta, puede usar lo que aquí parece sobrar
            return repos, [e for e in limpieza if not usos_de_fuera.quien(e["ruta"], e.get("partes") or ())], propios
        except OSError as e:
            avisos += [str(e)] if str(e) not in avisos else []
    return repos, [], propios


def _revision(ref: dict, repos: tuple[str, str]) -> str | None:
    """La revisión del repositorio a la que lleva una ruta registrada, o None si no consta."""
    for camino in (ref.get("ruta"), ref.get("archivo"), ref.get("destino")):
        for repo in repos:
            if camino and camino.startswith(f"{repo}/snapshots/"):
                return camino[len(f"{repo}/snapshots/"):].split("/")[0]
    return None


def _sin_sustituto(snapshots: str, revision: str, conservadas: set[str]) -> bool:
    """Si una revisión tiene algún archivo que no está, con el mismo nombre, en ninguna de las que se conservan. Entonces no
    es la versión anterior de nada: puede ser un trozo, una tabla o un borrador que se abre junto a la nueva."""
    try:
        nombres = {os.path.relpath(a, f"{snapshots}/{revision}") for a in cache_hf._archivos(f"{snapshots}/{revision}")}
    except OSError:
        return True
    return any(not any(os.path.exists(f"{snapshots}/{c}/{n}") for c in conservadas) for n in nombres)


def _de_una_funcion(repo: str) -> list[dict]:
    """El uso de un repositorio que carga una función de Brida: hablar, dictar, buscar por significado, decidir…"""
    from . import funciones_brida
    return [{"consumidor": frase} for frase in funciones_brida.frases(repo)]


def _de_un_motor(repo: str) -> list[dict]:
    """El uso de un repositorio que un motor instalado carga por su cuenta, sin que lo nombre ningún archivo de la persona."""
    from . import modelo_ejecutable
    return [{"consumidor": idioma.texto("uso_motor_instalado")}] if modelo_ejecutable.de_otro(repo) else []


def _de_que_tipo(usado: list[dict]) -> list[str]:
    """El tipo de los modelos del catálogo que lo usan. Uno de chat es de texto, vea o no: es lo que dice en el Inventario."""
    def idents(archivo: str) -> set[str]:
        datos = d if isinstance(d := util.leer_json(archivo, {}), dict) else {}
        return set(datos["modelos"] if isinstance(datos.get("modelos"), dict) else datos)
    modelos = [u["modelo"] for u in usado if u.get("modelo")]
    if not modelos:
        return []
    de_chat, de_imagen = idents(rutas.CATALOGO), idents(rutas.CATALOGO_IMAGEN)
    return ["texto" if m in de_chat else "imagen" for m in modelos if m in de_chat or m in de_imagen]


def _clasificar(repo: str, usado: list[dict], carpetas: list[str], artefacto: dict | None = None) -> dict:
    """El tipo de un modelo del disco y, si no se sabe, qué es."""
    from . import modalidad_local
    modalidad = modalidad_local.de_repositorio(repo, carpetas, suyos=_de_que_tipo(usado), rol=(artefacto or {}).get("rol"))
    return {"modalidad": modalidad, "que_es": None if modalidad else modalidad_local.que_es(carpetas)}


def _repo_hf(hub: str, carpeta: str, destinos: set, compartidos: set, archivos: dict, refs: list, textos: list,
             avisos: list[str], usos_de_fuera: pesos_en_uso.Usos | None) -> tuple[dict, list, int]:
    """(ficha del repositorio, sus revisiones que sobran, bytes que se van con él)."""
    limpieza = []
    ruta = f"{hub}/{carpeta}"
    real = _real(ruta)
    repo = carpeta.split("--", 1)[1].replace("--", "/")
    b, n, m = _suma(archivos, ruta)
    # Esta caché guarda el contenido en hub/blobs/xx/<sha> (el descargador del gestor) y los blobs del repo son
    # enlaces: el tamaño es el de lo que enlaza (un blob compartido cuenta en cada repo que lo use).
    ajenos = [d for d in destinos if not _bajo(d, real) and d in archivos]
    suyos = b + sum(archivos[d][0] for d in ajenos if d not in compartidos)
    b += sum(archivos[d][0] for d in ajenos)
    n += len(ajenos)
    m = max([m or 0, *(archivos[d][1] for d in ajenos)]) or None
    # Compartir un blob con el repositorio de un modelo registrado no es usarlo.
    suyas = [r for r in refs if not r.get("repos") or real in r["repos"]]
    usado = _uso(ruta, [repo, carpeta], suyas, textos, lambda: destinos, usos_de_fuera)
    # Lo que use Brida dice más que «lo nombra un archivo de configuración»: va en su lugar.
    usado = [u for u in usado if u.get("modelo")] + (_de_una_funcion(repo) or [u for u in usado if not u.get("modelo")]) or _de_un_motor(repo)
    snapshots = f"{ruta}/snapshots"
    if rutas.es_directorio_acotado(snapshots) == rutas.SI:
        nombres_snap, _ = rutas.scandir_nombres_acotado(snapshots, avisos=avisos)
        revisiones = sorted(nombres_snap)
    else:
        revisiones = []
    # Revisiones que se conservan: las que nombra el catálogo por ruta y las de refs/ (main…). Si solo se usa por nombre (otro
    # servicio), si no se sabe cuál usa un modelo o si refs/ no se puede leer, se conservan todas.
    por_ruta = {_revision(r, (ruta, real)) for r in suyas
                if real in r.get("repos", ()) or _bajo(r.get("ruta", ""), ruta) or _bajo(r.get("ruta", ""), real)}
    refs_dir = f"{ruta}/refs"
    apuntadas, refs_sin_leer = set(), []
    if rutas.es_directorio_acotado(refs_dir) != rutas.NO:
        for raiz, _, nombres in _recorrer_entradas_acotado(refs_dir, refs_sin_leer):
            for x in nombres:
                try:
                    with open(os.path.join(raiz, x), encoding="utf-8") as f:
                        apuntadas.add(f.read().strip())
                except OSError:
                    rutas._anotar_sin_permiso(refs_sin_leer, os.path.join(raiz, x))
    avisos += [aviso for aviso in refs_sin_leer if aviso not in avisos]
    conservar = set(revisiones) if not usado or not por_ruta or None in por_ruta or refs_sin_leer or not usos_de_fuera \
        else por_ruta | apuntadas
    if len(conservar) < len(revisiones):
        conservar |= {r for r in revisiones if usos_de_fuera.pasa_por(f"{real}/snapshots/{r}")}
        conservar |= {r for r in set(revisiones) - conservar if _sin_sustituto(snapshots, r, conservar & set(revisiones))}
    sobrantes = [r for r in revisiones if r not in conservar]
    if sobrantes and rutas.es_directorio_acotado(f"{ruta}/blobs") == rutas.SI:
        exclusivos = _blobs_exclusivos(ruta, revisiones, sobrantes, avisos)
        # El enlace al almacén común se quita aunque otro use su contenido; un archivo del propio repo, no.
        partes = {blob: d for blob, d in (exclusivos or {}).items() if d not in compartidos or not _bajo(d, real)}
        viejas = [f"{ruta}/snapshots/{r}" for r in sobrantes]
        bytes_sobrantes = sum(archivos.get(d, (0, 0))[0] for d in set(partes.values()) - compartidos) \
            + sum(_suma(archivos, x)[0] for x in viejas)
        if exclusivos is not None and bytes_sobrantes:
            limpieza.append({"ruta": viejas[0], "partes": [*viejas[1:], *sorted(partes)],
                             "bytes": bytes_sobrantes, "tipo": "revision_antigua",
                             "motivo": f"{len(sobrantes)} revisiones de {repo} que no usa nadie "
                                       f"({', '.join(x[:8] for x in sobrantes)})", "riesgo": "bajo"})
    ficha = {"repo": repo, "ruta": ruta, "bytes": b, "archivos": n, "modificado": _iso(m),
             "revisiones": [{"revision": r, "en_uso": r in conservar} for r in revisiones],
             "usado_por": usado, "huerfano": not usado, **(suyo := _artefacto(repo, carpeta, hub)),
             **_clasificar(repo, usado, [f"{snapshots}/{r}" for r in revisiones], suyo["artefacto"])}
    return ficha, limpieza, suyos


def _blobs_sin_repo(citados: set, archivos: dict, refs: list) -> list[dict]:
    """Los blobs de los almacenes comunes a los que no llega ningún enlace de un repositorio ni una ruta registrada. Su `.refs`
    solo dice de quién fueron: puede nombrar repositorios que ya no los enlazan."""
    almacenes = tuple(f"{_real(hub)}/blobs/" for hub in _hubs())
    citados = citados | {r["destino"] for r in refs if r.get("destino")}
    limpieza = []
    for k in sorted(k for k in archivos if k.startswith(almacenes) and cache_hf.nombra_comun(k) and k not in citados):
        try:
            with open(f"{k}.refs", encoding="utf-8") as f:
                repos_refs = [x.split("/blobs/")[0] for x in f.read().split()]
        except OSError:
            repos_refs = []
        motivo = (idioma.texto("cache_blob_sin_repo_de", repos=", ".join(sorted(set(repos_refs)))) if repos_refs
                  else idioma.texto("cache_blob_sin_repo"))
        limpieza.append({"ruta": k, "bytes": archivos[k][0], "tipo": "blob_sin_repo", "riesgo": "bajo",
                         "motivo": motivo})
    return limpieza


def _carpetas_de(base: str, archivos: dict, refs: list, textos: list, avisos: list[str] | None = None,
                 usos_de_fuera: pesos_en_uso.Usos | None = None) -> list:
    res = []
    estado = rutas.es_directorio_acotado(base)
    if estado == rutas.LENTO:
        rutas._anotar_lento(avisos, base)
    if estado != rutas.SI:
        return res
    nombres, _ = rutas.scandir_nombres_acotado(base, avisos=avisos)
    for n in sorted(nombres):
        if n.startswith(".") or n.endswith(".done"):
            continue
        ruta = f"{base}/{n}"
        if rutas.es_directorio_acotado(ruta) == rutas.SI:
            b, cuantos, m = _suma(archivos, ruta)
        else:   # un archivo suelto (p. ej. un mmproj .gguf)
            real = _real(ruta)
            b, m = archivos.get(real, (0, None))
            cuantos = 1 if real in archivos else 0
        nombre = re.sub(r"\.(gguf|safetensors)$", "", n)
        usado = _uso(ruta, [n, nombre], refs, textos, lambda: _destinos(ruta, avisos), usos_de_fuera)
        res.append({"nombre": n, "ruta": ruta, "bytes": b, "archivos": cuantos, "modificado": _iso(m),
                    "usado_por": usado, "huerfano": not usado, **_clasificar(n, usado, [ruta])})
    return res


def _de_ollama() -> list[str]:
    """Las carpetas de modelos de Ollama, sin repetir: la del almacén y las de las bibliotecas anteriores."""
    por_real: dict[str, str] = {}
    for base in (OLLAMA, *(os.path.join(b.raiz, "ollama", "models") for b in bibliotecas.anteriores())):
        por_real.setdefault(_real(base), base)
    return list(por_real.values())


def _ollama(archivos: dict, refs: list, avisos: list[str]) -> tuple[list, list]:
    """(modelos de Ollama de todas las bibliotecas, capas que no cita ninguno de sus manifiestos)."""
    modelos, almacenes, sin_leer = [], [], []
    citadas: set[str] = set()   # por su archivo real: una capa puede ser un enlace a la de otra biblioteca
    for base in _de_ollama():
        manif = f"{base}/manifests"
        estado_manif = rutas.es_directorio_acotado(manif)
        if estado_manif == rutas.LENTO:
            rutas._anotar_lento(sin_leer, manif)
        if estado_manif != rutas.SI:
            continue   # sin manifiestos no se sabe qué capas se usan: de aquí no se propone ninguna
        almacenes.append(f"{_real(f'{base}/blobs')}/sha256-")
        for raiz, _, nombres in _recorrer_entradas_acotado(manif, sin_leer):
            for tag in nombres:
                if not tag.startswith("."):
                    leido = _modelo_de_ollama(base, os.path.join(raiz, tag), archivos, refs)
                    if leido is None:
                        rutas._anotar_sin_permiso(sin_leer, os.path.join(raiz, tag))
                        continue
                    modelos.append(leido[0])
                    citadas |= leido[1]
    sueltas = [k for k in sorted(archivos) if k.startswith(tuple(almacenes)) and k not in citadas]
    # Ollama escribe el manifiesto al acabar: hasta entonces, las capas de una descarga parecen de nadie.
    if any(relojes.reciente(archivos[k][1], _DESCARGA_DE_OLLAMA_S) for k in sueltas):
        sueltas = []
    if sueltas:
        try:
            bibliotecas.exigir_todas()
        except OSError as e:
            sin_leer.append(str(e))
    avisos += [aviso for aviso in sin_leer if aviso not in avisos]
    if sin_leer:   # un manifiesto sin leer cita capas que aquí parecerían sueltas
        return modelos, []
    return modelos, [{"ruta": k, "bytes": archivos[k][0], "tipo": "capas_sin_manifiesto",
                      "motivo": "capa de Ollama que no cita ningún manifiesto", "riesgo": "bajo"} for k in sueltas]


def _de_ollama_que_tipo(manifiesto: dict, base: str) -> str:
    """El tipo de un modelo de Ollama: si lleva proyector, ve; si su familia es de las que solo buscan, busca; si no, conversa."""
    if any(str(c.get("mediaType")).endswith(".projector") for c in manifiesto.get("layers") or []):
        return "multimodal"
    digest = str((manifiesto.get("config") or {}).get("digest") or "")
    config = util.leer_json(f"{base}/blobs/{digest.replace(':', '-')}", None) if digest else None
    familia = str(config.get("model_family") or "") if isinstance(config, dict) else ""
    return "embeddings" if "bert" in familia or "embed" in familia else "texto"


def _modelo_de_ollama(base: str, manifiesto: str, archivos: dict, refs: list) -> tuple[dict, set[str]] | None:
    """(ficha del modelo, archivos reales de sus capas), o None si su manifiesto no se puede leer."""
    try:
        with open(manifiesto, encoding="utf-8") as f:
            contenido = json.load(f)
        digests = [c["digest"] for c in [contenido.get("config") or {}, *(contenido.get("layers") or [])] if c.get("digest")]
        capas = [_real(f"{base}/blobs/{d.replace(':', '-')}") for d in digests]
    except (OSError, ValueError, AttributeError, TypeError):
        return None
    carpeta, tag = os.path.split(manifiesto)
    nombre = os.path.basename(carpeta)
    completo = f"{nombre}:{tag}"
    usado = []
    for r in refs:
        u = {"modelo": r["modelo"], "motor": r["motor"], "campo": r["campo"]}
        if r.get("ollama") in (completo, nombre if tag == "latest" else None) and u not in usado:
            usado.append(u)
    estado, info = rutas.stat_acotado(manifiesto)
    mtime = info.st_mtime if estado == rutas.SI and info is not None else None
    return {"nombre": completo, "manifiesto": manifiesto, "bytes": sum(archivos.get(c, (0, 0))[0] for c in capas),
            "capas": len(digests), "modificado": _iso(mtime), "usado_por": usado, "huerfano": not usado,
            "modalidad": _de_ollama_que_tipo(contenido, base), "que_es": None}, set(capas)


def montado() -> bool:
    """Conectado y respondiendo: un recurso de red caído cuenta como no conectado (todo lo demás pasa por aquí)."""
    return almacen_conectado(RAIZ)


def _volumen() -> dict:
    """El disco donde está el almacén, por su punto de montaje: es como lo busca la app entre los conectados."""
    st = os.statvfs(RAIZ)
    return {"ruta": volumen_del_almacen(RAIZ) or VOLUMEN, "montado": True, "sistema": "apfs" if _es_apfs() else None,
            "total_bytes": st.f_blocks * st.f_frsize, "libre_bytes": st.f_bavail * st.f_frsize,
            "usado_bytes": (st.f_blocks - st.f_bfree) * st.f_frsize}


def _es_estructura(ruta: str) -> bool:
    """¿Es una carpeta propia de Brida, o contiene una de las raíces que la persona eligió?"""
    elegidas = (*_hubs(), rutas.RUNTIMES, rutas.GENERACIONES, rutas.ESTADO)
    return os.path.basename(ruta) in ESTRUCTURA or any(_bajo(r, ruta) for r in elegidas)


def _vacia(ruta: str) -> bool:
    """Sin nada dentro salvo subcarpetas vacías. Un enlace, o una carpeta que no se pudo leer entera, no lo está."""
    avisos: list[str] = []
    if os.path.islink(ruta) or any(nombres for _, _, nombres in _recorrer_entradas_acotado(ruta, avisos)):
        return False
    return not avisos


def _caches_de_runtime() -> list[dict]:
    """Cachés de estado de runtime que Brida mantiene FUERA del volumen (en el disco del Mac), declaradas para que no
    crezcan sin control: la caché KV paginada de oMLX, con su tope configurado (20 GB por defecto, decisión).

    Tipo propio, `cache_runtime`: se informa con su tamaño y su tope, pero `limpieza` no la borra (vive fuera del
    volumen y es caché viva). La limpieza la purga y el borrado exige la confirmación del usuario. La sonda va delante:
    no se mide una ruta de red que no responde.
    """
    from . import rutas

    caches = []
    ruta = getattr(rutas, "OMLX_SSD_CACHE", None)
    if isinstance(ruta, str) and ruta.startswith("/") and not inaccesible(ruta) and os.path.isdir(ruta):
        caches.append({"ruta": ruta, "tipo": "cache_runtime", "riesgo": "bajo",
                       "tope": getattr(rutas, "OMLX_CACHE_MAX", None),
                       "motivo": f"caché KV paginada de oMLX (estado del runtime); tope "
                                 f"{getattr(rutas, 'OMLX_CACHE_MAX', 'sin tope')}; la limpieza automática la purga"})
    return caches


def _sin_almacen() -> dict:
    codigo = "sin_elegir" if sin_elegir() else "no_montado"
    return {"version_contrato": VERSION, "estado": "error", "error": {"codigo": codigo, "mensaje": aviso_sin_almacen(RAIZ)}}


def calcular() -> dict:
    """El recorrido completo (sin escribir nada; la caché la guarda el trabajo de fondo)."""
    t0 = time.monotonic()
    if not montado():
        return _sin_almacen()
    avisos: list[str] = []
    archivos, incompletos = _recorrer(avisos)
    sin_leer: list[str] = []
    refs, todos = _rutas_del_catalogo(), _textos_consumidores(sin_leer, grandes=True)
    textos = [(ruta, texto) for ruta, texto in todos if len(texto) <= MAX_ARCHIVO]
    carpetas = []
    nombres_raiz, _ = rutas.scandir_nombres_acotado(RAIZ, avisos=avisos)
    primer_nivel = [(n, f"{RAIZ}/{n}") for n in sorted(nombres_raiz) if not n.startswith(".")]
    primer_nivel += [(n, externa) for n, externa in _carpetas_externas()
                     if not any(_bajo(_real(externa), _real(ruta)) for _, ruta in primer_nivel)]
    for n, ruta in primer_nivel:
        if rutas.es_directorio_acotado(ruta) != rutas.SI:
            continue
        b, cuantos, m = _suma(archivos, ruta)
        if m is None:
            estado, info = rutas.stat_acotado(ruta)
            if estado == rutas.SI and info is not None:
                m = info.st_mtime
        # `clase`: lo de Brida que no son modelos no tiene tipo que buscar. De una carpeta ajena se dice que lo es.
        propia = _es_estructura(ruta) or n in TIPOS
        carpetas.append({"nombre": n, "ruta": ruta, "tipo": TIPOS.get(n, "otra"), "bytes": b, "archivos": cuantos,
                         "modificado": _iso(m), "modalidad": MODALIDAD_DE_CARPETA.get(n),
                         "clase": "datos" if propia and n not in MODALIDAD_DE_CARPETA else None,
                         "que_es": None if propia else idioma.texto("sin_tipo_carpeta")})
    usos_de_fuera = _leer_usos(todos, avisos, sin_leer)
    repos, limpieza, propios = _repos_hf(archivos, refs, textos, avisos, usos_de_fuera)
    anteriores = bibliotecas.anteriores()
    modelos, packs = ([c for base in dict.fromkeys(bases) for c in _carpetas_de(base, archivos, refs, textos, avisos, usos_de_fuera)]
                      for bases in ((f"{RAIZ}/models", *(b.models for b in anteriores)),
                                    (f"{RAIZ}/packs", *(b.packs for b in anteriores))))
    ollama, capas_sueltas = _ollama(archivos, refs, avisos)
    limpieza += [c for c in capas_sueltas if usos_de_fuera and not usos_de_fuera.quien(c["ruta"])]
    huerfanos = [{"tipo": "repo_hf", "ruta": r["ruta"], "bytes": propios[r["ruta"]]} for r in repos if r["huerfano"]] + \
                [{"tipo": "carpeta", "ruta": c["ruta"], "bytes": c["bytes"]} for c in modelos + packs if c["huerfano"]] + \
                [{"tipo": "ollama", "ruta": o["manifiesto"], "bytes": o["bytes"]} for o in ollama if o["huerfano"]]
    for h in huerfanos:
        limpieza.append({**h, "tipo": f"huerfano_{h['tipo']}", "riesgo": "medio",
                         "motivo": "no lo nombra el catálogo ni ninguna configuración conocida; revisa que no lo use "
                                   "otra herramienta antes de borrarlo"})
    for ruta in incompletos:
        # Con lo que apunta qué tramos están: sin el archivo, no sirve.
        partes = [apunte] if (apunte := f"{ruta}.json") in archivos else []
        limpieza.append({"ruta": ruta, "partes": partes, "bytes": archivos[ruta][0], "tipo": "descarga_a_medias", "riesgo": "bajo",
                         "motivo": "descarga sin terminar (si hay una descarga en curso, es la suya)"})
    for c in carpetas:
        if c["archivos"] == 0 and not _es_estructura(c["ruta"]) and _vacia(c["ruta"]):
            limpieza.append({"ruta": c["ruta"], "bytes": 0, "tipo": "carpeta_vacia", "riesgo": "bajo",
                             "motivo": "carpeta vacía"})
    limpieza.sort(key=lambda x: -x["bytes"])
    # Cachés de runtime (fuera del volumen): se declaran con su tope; `limpieza` no las propone para
    # borrar.
    caches = _caches_de_runtime()
    for c in caches:
        try:
            c["bytes"] = _bytes_de(c["ruta"])
        except OSError:
            c["bytes"] = 0
    return {"version_contrato": VERSION, "estado": "ok", "error": None, "calculado": _iso(time.time()),
            "volumen": _volumen(), "raiz": RAIZ, "carpetas": carpetas, "huggingface": repos, "modelos": modelos, "packs": packs,
            "ollama": ollama, "huerfanos": huerfanos, "caches_runtime": caches, "avisos": avisos,
            "propuesta_limpieza": {"solo_informativa": True, "bytes_recuperables": sum(x["bytes"] for x in limpieza),
                                   "elementos": limpieza,
                                   "nota": "no se borra nada desde aquí; el borrado exige la confirmación del "
                                           "usuario por otra orden"},
            "limites": {"tamanos": "espacio asignado por archivo; los clones APFS cuentan enteros en cada sitio",
                        "consumidores": f"búsqueda por nombre en {len(textos)} archivos de configuración "
                                        f"(tope {MAX_ARCHIVOS})",
                        "duracion_s": round(time.monotonic() - t0, 2)}}


# ── Caché y trabajo de fondo (el panel de almacenamiento no bloquea el plazo de la app) ─────────────────────────
MAX_EDAD_S = 600
TIPO = "almacenamiento"
CACHE = "almacenamiento-cache.json"
CERROJO = "almacenamiento.lock"
ARRANQUE_MAX_S = 60   # un recálculo lanzado que no ha arrancado en este tiempo se da por fallido
VIDA_MAX_S = 300      # y uno que en este no ha avanzado nada, por colgado
AVANCE_CPU_S = 0.05
VACIO = {"carpetas": [], "huggingface": [], "modelos": [], "packs": [], "ollama": [], "huerfanos": [],
         "caches_runtime": [],
         "propuesta_limpieza": {"solo_informativa": True, "bytes_recuperables": 0, "elementos": [],
                                "nota": "todavía sin calcular"}, "limites": None}


def _lugares() -> list[str]:
    """Lo que se inventaría además de RAIZ: si cambia, la última lectura ya no vale."""
    return [HUB, *(ruta for _, ruta in _carpetas_externas())]


def _cache() -> tuple[dict | None, float | None]:
    """(lectura en caché de los MISMOS lugares y con las reglas de esta Brida, su antigüedad en segundos), o (None, None)."""
    d = util.leer_json(rutas.estado(CACHE), None)
    if not isinstance(d, dict) or (d.get("raiz"), d.get("_lugares"), d.get("_regla")) != (RAIZ, _lugares(), pesos_estado.REGLA) or d.get("estado") != "ok" or not isinstance(d.get("_t"), (int, float)):
        return None, None
    return d, max(0.0, time.time() - d["_t"])


def _trabajo_vivo(tm) -> str | None:
    """El id del recálculo que ya está en marcha (o recién lanzado), si lo hay. Uno colgado se corta: tiene el cerrojo, y todos los
    que vinieran detrás se quedarían esperándolo."""
    for t in reversed(tm.listar()):
        if t.get("tipo") != TIPO:
            continue
        if t.get("estado") == "en_curso" and tm.vivo(t):
            if util.reciente(float(t.get("actualizado") or 0), 2 * VIDA_MAX_S):   # él mismo dice que avanza, una vez por plazo
                return t["id"]
            tm.cancelar(t["id"])
        # reloj: está arrancando; darlo por muerto lanzaría otro
        if t.get("estado") == "preparado" and time.time() - float(t.get("creado") or 0) < ARRANQUE_MAX_S:
            return t["id"]
    return None


def _lanzar(jid: str) -> None:
    import subprocess
    import sys
    from . import rutas
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) else []
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    env = {**os.environ, "PATH": rutas.PATH_COMPLETO,
           "PYTHONPATH": os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p)}
    subprocess.Popen([*lanzador, *rutas.orden_python("gestor_modelos.almacenamiento", "--job", jid)],
                     cwd=rutas.cwd_seguro(), env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)


def asegurar_recalculo(*, lanzar=None, trabajos_mod=None) -> str:
    """Lanza el recálculo de fondo si no hay uno en marcha; devuelve su id."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    # Varias pantallas lo piden a la vez: quien llega segundo encuentra ya registrado el del primero.
    with util.cerrojo(rutas.estado(f"{CERROJO}.lanzar")):
        if vivo := _trabajo_vivo(tm):
            return vivo
        t = tm.registrar(TIPO, {"fase": "aceptado", "paso": "en cola", "raiz": RAIZ})
    (lanzar or _lanzar)(t["id"])
    return t["id"]


def almacenamiento(*, max_edad_s: float = MAX_EDAD_S, lanzar=None, trabajos_mod=None) -> dict:
    """`almacenamiento --json`: responde al momento con la última lectura (con su `calculado` real) y, si es vieja o
    no existe, la rehace en segundo plano. Aditivo: `cache {calculado, edad_s, fresca}` y `trabajo {job_id}`;
    `estado` es «ok» (fresca), «actualizando» (vieja, recalculando) o «calculando» (sin datos aún)."""
    if not montado():
        return _sin_almacen()
    cache, edad = _cache()
    if cache is not None and util.reciente(cache["_t"], max_edad_s):
        return {**{k: v for k, v in cache.items() if not k.startswith("_")}, "volumen": _volumen(),
                "cache": {"calculado": cache.get("calculado"), "edad_s": round(edad), "fresca": True}, "trabajo": None}
    jid = asegurar_recalculo(lanzar=lanzar, trabajos_mod=trabajos_mod)
    if cache is not None:
        return {**{k: v for k, v in cache.items() if not k.startswith("_")}, "estado": "actualizando",
                "volumen": _volumen(), "cache": {"calculado": cache.get("calculado"), "edad_s": round(edad),
                                                 "fresca": False}, "trabajo": {"job_id": jid}}
    return {"version_contrato": VERSION, "estado": "calculando", "error": None, "calculado": None,
            "volumen": _volumen(), "raiz": RAIZ, **VACIO, "cache": None, "trabajo": {"job_id": jid}}


def guardar_cache(d: dict) -> None:
    if d.get("estado") == "ok":
        util.guardar_json(rutas.estado(CACHE), {**d, "_t": time.time(), "_lugares": _lugares(), "_regla": pesos_estado.REGLA}, 0o600)


def ejecutar_trabajo(jid: str, *, trabajos_mod=None, calcular_fn=None) -> dict:
    """El recálculo de fondo: con un cerrojo (uno a la vez en todo el Mac), prioridad baja y un tope de espera al disco."""
    from . import procesos, trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(jid) or {}
    if t.get("tipo") != TIPO or t.get("estado") != "preparado":
        return {"job_id": jid, "estado": "ignorado"}
    pgid = os.getpgid(0)
    tm.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    meta = dict(t.get("meta") or {})
    try:
        os.nice(10)
    except OSError:
        pass
    t0 = time.monotonic()

    def fallar(mensaje: str) -> None:
        meta.update(fase="fallido", paso="fallido", error={"codigo": "ejecucion", "mensaje": mensaje[:300]})
        tm.actualizar(jid, estado="fallido", meta=dict(meta))

    acabado = threading.Event()

    def vigilar() -> None:   # bloqueado en el disco no atiende a nada: solo queda acabar. Muchos archivos en uno lento gastan CPU
        gastado = time.process_time()
        while not acabado.wait(VIDA_MAX_S):
            if (ahora := time.process_time()) - gastado < AVANCE_CPU_S:
                fallar(idioma.texto("almacenamiento_colgado"))
                os._exit(1)
            gastado = ahora
            tm.actualizar(jid)
    threading.Thread(target=vigilar, daemon=True).start()
    try:
        with util.cerrojo(rutas.estado(CERROJO), plazo_s=VIDA_MAX_S) as turno:
            if not turno.adquirido:
                raise RuntimeError(idioma.texto("almacenamiento_colgado"))
            cache, _ = _cache()
            if cache is not None and util.reciente(cache["_t"], 60):   # otro recálculo acaba de terminar: no se repite
                meta.update(fase="completado", paso="ya estaba al día")
            else:
                meta.update(fase="calculando", paso="recorriendo el volumen")
                tm.actualizar(jid, meta=dict(meta))
                d = (calcular_fn or calcular)()
                if d.get("estado") != "ok":
                    raise RuntimeError((d.get("error") or {}).get("mensaje") or "no se pudo calcular")
                guardar_cache(d)
                meta.update(fase="completado", paso="completado", calculado=d.get("calculado"))
        meta["duracion_s"] = round(time.monotonic() - t0, 1)
        tm.actualizar(jid, estado="completado", meta=dict(meta))
        return {"job_id": jid, "estado": "completado"}
    except Exception as e:   # noqa: BLE001
        fallar(str(e))
        return {"job_id": jid, "estado": "fallido"}
    finally:
        acabado.set()


def estado(job_id, *, trabajos_mod=None) -> dict | None:
    """`trabajo estado <id> --json` de un recálculo."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") != TIPO:
        return None
    meta = t.get("meta") or {}
    reg = t.get("estado")
    actual = {"preparado": "aceptado", "en_curso": "ejecutando"}.get(reg, reg)
    error = meta.get("error")
    if reg == "en_curso" and not tm.vivo(t):
        actual = "fallido"
    # reloj: está arrancando; darlo por muerto lanzaría otro
    elif reg == "preparado" and time.time() - float(t.get("creado") or 0) > ARRANQUE_MAX_S:
        # Lanzado y nunca arrancó: no se espera para siempre (la próxima lectura lanza otro).
        actual, error = "fallido", {"codigo": "no_arranco", "mensaje": "el recálculo no llegó a arrancar"}
    return {"version_contrato": VERSION, "job_id": t["id"], "tipo": TIPO, "estado": actual, "paso": meta.get("paso"),
            "progreso": None, "cancelable": False, "calculado": meta.get("calculado"),
            "duracion_s": meta.get("duracion_s"), "vista_previa": None, "salidas": [], "error": error}


def cancelar(job_id, *, trabajos_mod=None) -> dict | None:
    """Un recálculo no se cancela (es de solo lectura y corto); se informa de su estado."""
    return estado(job_id, trabajos_mod=trabajos_mod)


def _es_apfs() -> bool:
    return (montaje_de(VOLUMEN) or {}).get("tipo") == "apfs"


if __name__ == "__main__":
    import argparse
    ap = argparse.ArgumentParser(description=f"Recálculo de fondo del inventario {nombre_visible('de')}")
    ap.add_argument("--job", required=True)
    print(json.dumps(ejecutar_trabajo(ap.parse_args().job), ensure_ascii=False))
