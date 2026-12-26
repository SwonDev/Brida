"""Brida detecta y repara sola las rutas muertas de runtimes y almacenamiento.

Cuando el volumen de datos configurado no está disponible, la configuración viva sigue apuntando a él y nada lo
reparaba: los binarios de los runtimes, los checkpoints, el snapshot de HF, `ref_audio_carpeta`, los
`WatchPaths` de los LaunchAgents quedaban muertos. Este módulo es el comprobador y la reparación: una sola
operación de backend, `reparar-rutas`, con modo de diagnóstico (solo lectura) y modo de aplicar (la que el
ciclo periódico lanza sola).

Fuentes que recorre (todas de solo lectura en el diagnóstico):
- `~/.config/modelos-locales/modalidades.json` (binarios de modalidades, `pesos`, `ruta`, `entorno`,
  `_config.ref_audio_carpeta`).
- `~/.config/modelos-locales/mlx-entornos.json` (raíz, snapshot de prueba, venv del mantenedor,
  entornos protegidos y raíces extra).
- Los LaunchAgents que gestiona Brida (solo sus claves de ruta).
- `raices.json` (las cinco raíces configuradas).

Clasificación de cada ruta (cinco categorías):
- `viva`: existe y responde.
- `muerta_volumen_desaparecido`: cuelga de un volumen que no está montado.
- `volumen_colgado`: cuelga de un volumen montado que no responde.
- `runtime_vacio`: la ruta es de un runtime pero su carpeta local está vacía o le falta la versión.
- `runtime_en_red`: la ruta es de un runtime y cae en un volumen de red. PROHIBIDO: los runtimes van
  siempre en la carpeta local que decide el producto (`motores.carpeta`); en red solo van datos.

Reparación (modo aplicar), reutilizando lo que ya existe, sin una segunda reparación:
- Un runtime ausente se reinstala por la vía única del producto (el instalador gestionado `motor instalar` y el
  Autopiloto): la versión que pide el catálogo, nunca el alias `actual` (ese enlace lo crea o actualiza el
  instalador). Lo que ya existe y está sano no se reinstala; un runtime que `motor instalar` no gestiona no
  aborta la reparación de los demás (queda pendiente y visible). La carpeta de destino la decide
  `motores.carpeta` (un solo sitio), no una segunda función de destino.
- Atomicidad por elemento: un fallo de la propuesta o la instalación de un runtime no revierte la reparación de
  los demás; ese runtime queda pendiente y visible, y el rollback queda para los fallos de escritura y recarga.
  Una hoja que aún no existe dentro de un runtime instalado (p. ej. los checkpoints de ACE-Step, que se crean
  en la primera generación) no es una ruta muerta: queda pendiente de primer uso y la pasada siguiente llega a
  0.
- Las rutas de datos (generaciones, snapshots de HF, checkpoints) se reescriben a la raíz de almacenamiento
  configurada (`raices` / `HF_HUB_CACHE` de `rutas.env`), nunca a `~/`. Los `WatchPaths` se reencuadran
  conservando el sufijo: la raíz `<volumen>/AI` apunta a la raíz nvme configurada y el resto del volumen a la
  raíz de su volumen configurado. Si el artefacto no existe y es identificable, se encola la descarga por la
  cola de `plan ejecutar` con una entrada válida (`hf.parsear_entrada`); si no lo es, queda pendiente sin
  encolar nada que el trabajador no sepa procesar.
- Escritura atómica con copia previa y rollback: cada fichero que se reescribe se respalda (en el
  estado, nunca junto a la configuración viva) y, si algo falla, se recupera.
- Los `WatchPaths` se reescriben de forma atómica y el plist se recarga (bootout/bootstrap) DESPUÉS de
  escribirlo, y solo si cambió de verdad. Los LaunchAgents que no son de Brida no se tocan; los respaldos se
  podan con una retención acotada.
- Idempotente: una segunda pasada no encuentra ninguna ruta muerta y no cambia ningún fichero.
- La pasada automática la lanza el ciclo periódico en un proceso aparte con el entorno del paquete de Brida
  (`GESTOR_LIB` o, si no, el paquete al que pertenece este módulo); solo anota «lanzado» y devuelve True si el
  proceso arrancó de verdad, y un fallo de importación se ve (log y marca) y se reintenta en la pasada
  siguiente.

Contrato: `version_contrato: 1`, `estado`, `error: {codigo, mensaje} | None`. Nada de la entrada elige
rutas ni motores: el catálogo y las raíces los fija, y la aplicación vuelve a diagnosticar antes de tocar
nada. Las superficies (CLI, Asistente, app, barra) consumen esta misma operación; el aviso de una línea
con su acción lo publica el ciclo periódico en el estado del vigilante, y la barra solo lo muestra si hay
rutas muertas.
"""

from __future__ import annotations

import json
import math
import os
import plistlib
import re
import shutil
import stat
import time

from . import (almacenamiento_config as ac, descargas, hf, idioma, modalidades, motores, procedencia, rutas, util)

VERSION_CONTRATO = 1

# Categorías del comprobador. Estables: las consumen la app y el Asistente.
VIVA = "viva"
MUERTA_VOLUMEN = "muerta_volumen_desaparecido"
RUNTIME_VACIO = "runtime_vacio"
RUNTIME_EN_RED = "runtime_en_red"
VOLUMEN_COLGADO = "volumen_colgado"

MUERTAS = (MUERTA_VOLUMEN, RUNTIME_VACIO, RUNTIME_EN_RED, VOLUMEN_COLGADO)
PLAZO_VOLUMEN_AUSENTE_S = 7 * 24 * 60 * 60
_CLAVE_AUSENCIAS = "rutas_volumen_ausente"
_VERSION_AUSENCIAS = 2

# Claves reservadas del catálogo de modalidades que no son modalidades.
_CONFIG = "_config"

# Campos de una modalidad que nombran una ruta de disco.
_CAMPOS_RUTA_MODALIDAD = ("binario", "pesos", "ruta")
# Claves de `_config` que nombran una ruta.
_CAMPOS_RUTA_CONFIG = ("ref_audio_carpeta",)

# LaunchAgents de Brida, y solo sus claves de ruta. Los demás son de la persona: que apunten a un disco
# externo desconectado no significa que estén rotos, así que ni se diagnostican ni se tocan.
_AGENTES_GESTIONADOS = tuple(f"{etiqueta}." for etiqueta in (rutas.ETIQUETA_HEREDADA, rutas.ETIQUETA) if etiqueta)

_RE_RUTA = re.compile(r"^(/|~/|\$|\{)")
_SUBARBOLE_RUNTIMES = "runtimes/"

# Ventana de la pasada automática que lanza el ciclo periódico: como mucho cada VIGENCIA_S y solo con
# todo ocioso, con su cerrojo (igual que `actualizaciones.quizas_comprobar`).
VIGENCIA_S = 10 * 60

# Retención acotada de los respaldos de la reparación: se podan a los RETENCION_RESPALDOS_D días.
RETENCION_RESPALDOS_D = 7


class ErrorEntrada(ValueError):
    """Entrada inválida del contrato; `codigo` es estable."""

    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo = codigo
        self.mensaje = mensaje


# ── Lectura de las fuentes (solo lectura; las rutas son sustituibles en pruebas) ───────────────────────────

def _leer_json(ruta: str) -> dict:
    try:
        with open(ruta, encoding="utf-8") as fh:
            datos = json.load(fh)
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as exc:
        raise ErrorEntrada("configuracion", f"no se puede leer {ruta}: {exc}") from exc
    if not isinstance(datos, dict):
        raise ErrorEntrada("configuracion", f"{ruta} debe ser un objeto JSON")
    return datos


def _es_ruta(valor) -> bool:
    """¿El valor nombrado es una ruta de disco? Acepta rutas absolutas, de HOME y con `$VAR`/`${VAR}`
    (los `pesos` del catálogo empiezan por `$HF_HUB_CACHE/...`)."""
    return isinstance(valor, str) and bool(_RE_RUTA.match(valor.strip()))


def _valor_rutas_env(resto: str) -> str:
    """El valor de una línea `export NOMBRE=<resto>`: entre comillas si las trae, y hasta el comentario
    `#` si no. El parser anterior se quedaba con el comentario dentro del valor."""
    resto = resto.strip()
    if resto[:1] in ('"', "'"):
        coma = resto.find(resto[0], 1)
        if coma > 0:
            return resto[1:coma]
        resto = resto[1:]
    return resto.split("#", 1)[0].strip()


def _entorno_rutas_env(ruta: str) -> dict[str, str]:
    """Variables de `rutas.env` (sin pisar ni escribir el entorno del proceso)."""
    entorno: dict[str, str] = {}
    try:
        with open(ruta, encoding="utf-8") as fh:
            for linea in fh:
                m = re.match(r"\s*export\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)\s*$", linea)
                if m:
                    entorno[m.group(1)] = _valor_rutas_env(m.group(2))
    except OSError:
        pass
    return entorno


_RE_VAR = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)|\{([A-Za-z_][A-Za-z0-9_]*)\}")


def _expandir_valor(valor: str, entorno: dict[str, str]) -> str:
    """Expande `~`, las variables de `rutas.env` y del entorno de una ruta configurada, con y sin
    llaves: `${VAR}`, `$VAR` y `{VAR}` (la forma con llaves dejaba un `$` delante del valor)."""
    def _sustituir(m):
        clave = m.group(1) or m.group(2) or m.group(3)
        for origen in (entorno, os.environ):
            if clave in origen:
                return origen[clave]
        return m.group(0)
    return os.path.expanduser(_RE_VAR.sub(_sustituir, valor.strip()))


def _rutas_modalidades(datos: dict, entorno: dict[str, str]) -> list[dict]:
    """Cada ruta nombrada por el catálogo de modalidades, con su origen (modalidad y campo)."""
    salida: list[dict] = []
    config = datos.get(_CONFIG)
    if isinstance(config, dict):
        for campo in _CAMPOS_RUTA_CONFIG:
            valor = config.get(campo)
            if _es_ruta(valor):
                salida.append({"origen": f"modalidades:{_CONFIG}", "campo": campo,
                               "ruta_cruda": valor, "ruta": _expandir_valor(valor, entorno)})
    for ident, entrada in datos.items():
        if ident.startswith("_") or not isinstance(entrada, dict):
            continue
        for campo in _CAMPOS_RUTA_MODALIDAD:
            valor = entrada.get(campo)
            if _es_ruta(valor):
                salida.append({"origen": f"modalidades:{ident}", "campo": campo,
                               "ruta_cruda": valor, "ruta": _expandir_valor(valor, entorno)})
        entorno_modalidad = entrada.get("entorno")
        if isinstance(entorno_modalidad, dict):
            for campo, valor in entorno_modalidad.items():
                if _es_ruta(valor):
                    salida.append({"origen": f"modalidades:{ident}", "campo": f"entorno.{campo}",
                                   "ruta_cruda": valor, "ruta": _expandir_valor(valor, entorno)})
    return salida


def _rutas_mlx_entornos(datos: dict, entorno: dict[str, str]) -> list[dict]:
    """Cada ruta nombrada por `mlx-entornos.json`."""
    salida: list[dict] = []

    def anotar(origen: str, campo: str, valor):
        if _es_ruta(valor):
            salida.append({"origen": f"mlx-entornos:{origen}", "campo": campo,
                           "ruta_cruda": valor, "ruta": _expandir_valor(valor, entorno)})

    anotar("raiz", "nvme_ai", datos.get("nvme_ai"))
    anotar("prueba", "modelo_prueba", datos.get("modelo_prueba"))
    pines = datos.get("pines_mantenedor")
    if isinstance(pines, dict):
        for ruta_venv in pines:
            anotar("mantenedor", "pines_mantenedor", ruta_venv)
    protegidos = datos.get("entornos_protegidos")
    if isinstance(protegidos, list):
        for ruta_prot in protegidos:
            anotar("protegido", "entornos_protegidos", ruta_prot)
    extras = datos.get("raices_extra")
    if isinstance(extras, list):
        for raiz_extra in extras:
            anotar("raiz_extra", "raices_extra", raiz_extra)
    return salida


def _rutas_launchagents(directorio: str) -> list[dict]:
    """Las claves de ruta (`WatchPaths`) de los LaunchAgents gestionados por Brida."""
    salida: list[dict] = []
    nombres_leidos, estado = rutas.scandir_nombres_acotado(directorio)
    if estado == rutas.NO:
        return salida
    for nombre in sorted(nombres_leidos):
        if not nombre.endswith(".plist"):
            continue
        if not any(nombre.startswith(prefijo) for prefijo in _AGENTES_GESTIONADOS):
            continue
        ruta_plist = os.path.join(directorio, nombre)
        try:
            with open(ruta_plist, "rb") as fh:
                plist = plistlib.load(fh)
        except (OSError, ValueError):
            continue
        if not isinstance(plist, dict):
            continue
        label = str(plist.get("Label") or nombre[:-len(".plist")])
        for clave in ("WatchPaths",):
            valores = plist.get(clave)
            if isinstance(valores, list):
                for valor in valores:
                    if _es_ruta(valor):
                        salida.append({"origen": f"launchagent:{label}", "campo": clave,
                                       "ruta_cruda": valor, "ruta": valor, "plist": ruta_plist})
    return salida


def _rutas_raices(raices: dict) -> list[dict]:
    """Las cinco raíces configuradas, como rutas a clasificar."""
    salida = []
    for clave, valor in raices.items():
        if isinstance(valor, str) and valor:
            salida.append({"origen": "raices", "campo": clave, "ruta_cruda": valor, "ruta": valor})
    return salida


# ── Clasificación ───────────────────────────────────────────────────────────────────────────────────────────

def _es_ruta_runtime(ruta: str, raices_runtime: str) -> bool:
    """¿La ruta pertenece a un runtime (cae en un árbol `runtimes/` o es un venv de runtime)?"""
    texto = ruta.replace(os.sep, "/")
    if f"/{_SUBARBOLE_RUNTIMES}" in texto or texto.startswith(f"{raices_runtime}/") or texto == raices_runtime:
        return True
    # Un venv de runtime (`<runtime>/<version>/.venv/...`) cuelga siempre de la raíz de runtimes.
    return "/.venv/" in texto


def _runtime_ref(ruta: str) -> tuple[str, str, list[str]] | None:
    """(runtime, versión, resto) que referencia una ruta de runtime, o None. El resto es lo que cuelga de
    `<runtime>/<versión>`. Se parsea del marcador `runtimes/`, así funciona aunque la ruta muerta cuelgue
    del volumen viejo y no de la raíz local."""
    texto = ruta.replace(os.sep, "/")
    marcador = "/" + _SUBARBOLE_RUNTIMES
    idx = texto.find(marcador)
    if idx < 0:
        return None
    partes = texto[idx + len(marcador):].split("/")
    if len(partes) < 2 or not partes[0] or not partes[1]:
        return None
    return partes[0], partes[1], partes[2:]


def _carpeta_runtime(runtime: str) -> str | None:
    """La carpeta del runtime según la decisión única del producto (`motores.carpeta`), o None si no se
    puede resolver. No hay una segunda función de destino."""
    try:
        carpeta = motores.carpeta(runtime)
    except Exception:   # noqa: BLE001 — un registro roto no debe tumbar el diagnóstico
        return None
    return carpeta if isinstance(carpeta, str) and carpeta.startswith("/") else None


def _runtime_instalado(runtime: str, version: str | None) -> bool:
    """¿El runtime ya tiene su versión en la carpeta local y no está vacía? Con el alias `actual`, el
    enlace apunta a una versión con contenido. Es la guarda de `planificar`: lo que existe y está
    sano no se reinstala. Una carpeta ilegible no lanza (fallo cerrado: no instalada)."""
    carpeta = _carpeta_runtime(runtime)
    if carpeta is None:
        return False
    try:
        if version in (None, "actual", "latest"):
            activo = os.path.join(carpeta, "actual")
            estado_a, info_a = rutas.stat_acotado(activo, seguir=False)
            if estado_a != rutas.SI or info_a is None:
                return False
            real = rutas.realpath_acotado(activo) if stat.S_ISLNK(info_a.st_mode) else activo
            if real is None or rutas.es_directorio_acotado(real) != rutas.SI:
                return False
            nombres, estado = rutas.scandir_nombres_acotado(real)
            return estado == rutas.SI and bool(nombres)
        version_dir = os.path.join(carpeta, version)
        if rutas.es_directorio_acotado(version_dir) != rutas.SI:
            return False
        nombres, estado = rutas.scandir_nombres_acotado(version_dir)
        return estado == rutas.SI and bool(nombres)
    except OSError:
        return False


def _versiones_local(carpeta: str) -> list[str]:
    """Carpetas de versión con contenido en la carpeta del runtime (sin enlaces ni temporales)."""
    entradas, estado = rutas.scandir_entradas_acotado(carpeta)
    if estado == rutas.NO:
        return []
    salida = []
    for nombre, clase in entradas:
        if nombre in ("actual", "anterior") or nombre.startswith("."):
            continue
        ruta = os.path.join(carpeta, nombre)
        if clase == "d" and rutas.scandir_nombres_acotado(ruta)[0]:
            salida.append(nombre)
    return salida


def _clave_version(nombre: str):
    """Clave de orden natural: los trozos numéricos se comparan como número, el resto como texto."""
    return tuple((0, int(p)) if p.isdigit() else (1, p)
                 for p in re.split(r"[._-]", nombre) if p)


def _version_mas_reciente(nombres: list[str]) -> str:
    """La versión más reciente de una lista."""
    return max(nombres, key=_clave_version)


def _binario_version(runtime: str, version: str) -> str | None:
    """El binario de la versión `runtime` `version`, a medida que se pueda: el `binario` del registro,
    cambiando el enlace «actual» por la versión concreta o uniéndolo a la carpeta local."""
    m = motores.registro().get(motores.resolver(runtime)) or {}
    binario = m.get("binario")
    if not isinstance(binario, str) or not binario.strip():
        return None
    texto = binario.strip()
    if "/actual/" in texto:
        texto = texto.replace("/actual/", f"/{version}/")
    else:
        carpeta = _carpeta_runtime(runtime)
        if carpeta is None:
            return None
        texto = os.path.join(carpeta, version, texto)
    return os.path.expanduser(texto)


def _arranca_en_seco(binario: str | None, *, plazo: float = 10) -> bool:
    """Arranque en seco barato: el binario responde a `--version` (o el equivalente del motor) dentro del
    plazo. Sin binario o sin respuesta, no arranca (fallo cerrado: no se enlaza un binario roto)."""
    import subprocess
    if not binario or not os.path.isfile(binario):
        return False
    try:
        r = subprocess.run([binario, "--version"], capture_output=True, text=True, timeout=plazo)
        return r.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def _instalar_o_anotar(runtime: str, version: str | None, instalador, pendientes: list[dict]) -> None:
    """Instala por la vía única del producto y anota el pendiente si `motor instalar` no lo gestiona,
    la propuesta falla o la instalación no termina (un fallo de un runtime no revierte la
    reparación de los demás; el rollback queda para los fallos de escritura y recarga)."""
    try:
        resultado = instalador(runtime, version)
    except Exception as exc:   # noqa: BLE001 — M1: fallo por elemento, no global
        pendientes.append({"tipo": "runtime", "runtime": runtime, "version": version,
                           "motivo": f"la propuesta/instalación falló: {exc}"})
        return
    estado_inst = str((resultado or {}).get("estado") or "")
    if estado_inst == "no_gestionado":
        pendientes.append({"tipo": "runtime", "runtime": runtime, "version": version,
                           "motivo": "Brida no gestiona este runtime; usa su actualizador"})
    elif estado_inst not in ("completado", "ok", ""):
        # El pendiente lleva el motivo de `motor instalar`, para que la próxima pasada automática (que
        # sí firma) sepa por qué quedó pendiente en vez de un «no terminó» sin causa.
        detalle = str(((resultado or {}).get("error") or {}).get("mensaje") or "").strip()
        pendientes.append({"tipo": "runtime", "runtime": runtime, "version": version,
                           "motivo": f"la instalación no terminó: {estado_inst}" + (f" ({detalle})" if detalle else "")})


def _enlazar_actual(carpeta: str, version: str) -> None:
    """Enlaza «actual» a `version` de forma atómica y conserva la previa en «anterior», igual que el
    mecanismo de enlace del producto (`motores._enlazar`)."""
    actual = os.path.join(carpeta, "actual")
    tmp = os.path.join(carpeta, ".actual.tmp")
    if os.path.lexists(tmp):
        os.unlink(tmp)
    os.symlink(version, tmp)
    try:
        if os.path.islink(actual) and os.readlink(actual) != version:
            anterior_tmp = os.path.join(carpeta, ".anterior.tmp")
            if os.path.lexists(anterior_tmp):
                os.unlink(anterior_tmp)
            os.symlink(os.readlink(actual), anterior_tmp)
            os.replace(anterior_tmp, os.path.join(carpeta, "anterior"))
        os.replace(tmp, actual)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def _version_dir_runtime(ruta: str, raices_runtime: str) -> str | None:
    """Carpeta `<raíz>/<runtime>/<versión>` que la ruta referencia, o None si no es de un runtime versionado."""
    texto = os.path.normpath(ruta)
    prefijo = os.path.normpath(raices_runtime) + os.sep
    if not texto.startswith(prefijo):
        return None
    resto = texto[len(prefijo):]
    partes = resto.split(os.sep)
    if len(partes) < 2:
        return None
    runtime, version = partes[0], partes[1]
    if not runtime or not version:
        return None
    return os.path.join(prefijo, runtime, version)


def _runtime_vacio(ruta: str, raices_runtime: str) -> bool:
    """¿La carpeta local del runtime que la ruta referencia está vacía o le falta la versión? Usa la
    carpeta que decide el producto (`motores.carpeta`) y, si no se puede resolver, la raíz de runtimes."""
    ref = _runtime_ref(ruta)
    if ref is not None:
        runtime, version, _resto = ref
        carpeta = _carpeta_runtime(runtime)
        if carpeta is not None:
            return not _runtime_instalado(runtime, version)
    version_dir = _version_dir_runtime(ruta, raices_runtime)
    if version_dir is None:
        # Sin versión explícita (enlace `actual`): la raíz del runtime entera.
        texto = os.path.normpath(ruta)
        prefijo = os.path.normpath(raices_runtime) + os.sep
        if texto.startswith(prefijo):
            version_dir = os.path.join(prefijo, texto[len(prefijo):].split(os.sep)[0])
    if version_dir is None:
        return False
    estado_dir = rutas.es_directorio_acotado(version_dir)
    if estado_dir == rutas.NO:
        return True
    if estado_dir != rutas.SI:
        return False
    nombres, estado = rutas.scandir_nombres_acotado(version_dir)
    if estado == rutas.LENTO:
        return False
    return not nombres


def _clasificar_identidad(ruta: str, *, es_runtime: bool, raices_runtime: str,
                          identidad: dict) -> str:
    """Aplica la política a una identidad ya obtenida para mantener categoría y diagnóstico coherentes."""
    # La política del producto no permite runtimes en red, incluso si ese volumen está desconectado o colgado.
    if es_runtime and (identidad.get("tipo") == "red" or ac.en_volumen_de_red(ruta)):
        return RUNTIME_EN_RED
    if identidad.get("confianza") == ac.COLGADO:
        return VOLUMEN_COLGADO
    if identidad.get("confianza") == ac.DESCONECTADO:
        return MUERTA_VOLUMEN
    estado, _real = ac.estado_ruta(ruta)
    if estado == ac.FALTA:
        # Un runtime ausente es un runtime vacío solo si le falta la versión o está vacía: una hoja que aún
        # no existe dentro de un runtime instalado (p. ej. los checkpoints que se crean en la primera
        # generación) es un dato pendiente de primer uso, no una ruta muerta. Una ruta de datos ausente en
        # un volumen sano también es descarga pendiente (el volumen caído ya se capturó arriba).
        if es_runtime and _runtime_vacio(ruta, raices_runtime):
            return RUNTIME_VACIO
        return VIVA
    if es_runtime and _runtime_vacio(ruta, raices_runtime):
        return RUNTIME_VACIO
    return VIVA


def _diagnostico_rutas(rutas_encontradas: list[dict], raices: dict,
                       config_almacenamiento: dict | None = None) -> list[dict]:
    """Clasifica cada ruta encontrada y devuelve el informe (orden estable)."""
    config_almacenamiento = (ac.cargar() if config_almacenamiento is None else config_almacenamiento)
    raices_runtime = raices.get("runtimes") or os.path.join(rutas.H, "AI", "runtimes")
    informe = []
    for entrada in rutas_encontradas:
        ruta = entrada["ruta"]
        es_runtime = _es_ruta_runtime(ruta, raices_runtime)
        identidad = ac.identidad_raiz(ruta, config=config_almacenamiento)
        categoria = (_clasificar_identidad(ruta, es_runtime=es_runtime, raices_runtime=raices_runtime,
                                           identidad=identidad)
                     if isinstance(ruta, str) and ruta else VIVA)
        punto = identidad.get("punto")
        informe.append({**entrada, "es_runtime": es_runtime, "categoria": categoria,
                        "confianza_volumen": identidad.get("confianza"),
                        "volumen_configurado": bool(identidad.get("declarado")),
                        "punto_volumen": punto,
                        "volumen": identidad.get("volumen") or (os.path.basename(punto) if punto else None)})
    orden = {MUERTA_VOLUMEN: 0, VOLUMEN_COLGADO: 1, RUNTIME_EN_RED: 2, RUNTIME_VACIO: 3, VIVA: 4}
    informe.sort(key=lambda i: (orden.get(i["categoria"], 9), i["origen"], i["campo"], i["ruta"]))
    return informe


def _recolectar(*, catalogo_modalidades: str, mlx_entornos: str, rutas_env: str,
                launchagents_dir: str, raices: dict,
                config_almacenamiento: dict | None = None,
                home: str | None = None) -> list[dict]:
    # Fuente única de verdad: prioriza las variables derivadas de Brida (`almacenamiento_config`);
    # `rutas.env` solo sirve como respaldo si no hay configuración de Brida o para variables extra.
    entorno_brida = ac.rutas_entorno(config=config_almacenamiento, raices=raices, home=home)
    entorno = {**_entorno_rutas_env(rutas_env), **entorno_brida}
    encontradas: list[dict] = []
    encontradas += _rutas_modalidades(_leer_json(catalogo_modalidades), entorno)
    encontradas += _rutas_mlx_entornos(_leer_json(mlx_entornos), entorno)
    encontradas += _rutas_launchagents(launchagents_dir)
    encontradas += _rutas_raices(raices)
    return encontradas


def _casa() -> str:
    """Casa del usuario. Punto inyectable único: las pruebas la sustituyen para que ninguna ruta de
    reparación dependa del HOME real (incidente: una prueba con `expanduser("~")` borró la
    configuración real). `diagnosticar` y `aplicar` la usan para las rutas por defecto."""
    return os.path.expanduser("~")


# ── Operación: diagnóstico (solo lectura) ──────────────────────────────────────────────────────────────────

def diagnosticar(*, catalogo_modalidades: str | None = None, mlx_entornos: str | None = None,
                 rutas_env: str | None = None, launchagents_dir: str | None = None,
                 raices: dict | None = None, config_almacenamiento: dict | None = None) -> dict:
    """Modo de diagnóstico: recorre las fuentes y clasifica cada ruta. Solo lee; nunca escribe ni arranca."""
    home = _casa()
    catalogo_modalidades = catalogo_modalidades or modalidades.CATALOGO_MODALIDADES
    mlx_entornos = mlx_entornos or os.path.join(home, ".config", "modelos-locales", "mlx-entornos.json")
    rutas_env = rutas_env or os.path.join(home, ".config", "modelos-locales", "rutas.env")
    launchagents_dir = launchagents_dir or os.path.join(home, "Library", "LaunchAgents")
    if raices is None:
        raices = rutas.raices_efectivas()
    encontradas = _recolectar(catalogo_modalidades=catalogo_modalidades, mlx_entornos=mlx_entornos,
                              rutas_env=rutas_env, launchagents_dir=launchagents_dir, raices=raices,
                              config_almacenamiento=config_almacenamiento, home=home)
    informe = _diagnostico_rutas(encontradas, raices, config_almacenamiento)
    muertas = [i for i in informe if i["categoria"] in MUERTAS]
    recuento = {cat: sum(1 for i in informe if i["categoria"] == cat)
                for cat in (MUERTA_VOLUMEN, VOLUMEN_COLGADO, RUNTIME_VACIO, RUNTIME_EN_RED, VIVA)}
    return {
        "version_contrato": VERSION_CONTRATO,
        "estado": "ok",
        "modo": "diagnostico",
        "escrituras": False,
        "rutas": informe,
        "muertas": muertas,
        "recuento": recuento,
        "raices": raices,
        "error": None,
    }


# ── Reparación (modo aplicar) ──────────────────────────────────────────────────────────────────────────────

def _volumen_configurado(raices: dict) -> str | None:
    """La raíz del volumen de almacenamiento configurado: el padre de la raíz nvme (`.../AI` → el volumen)."""
    nvme = raices.get("nvme")
    if not isinstance(nvme, str) or not nvme:
        return None
    return os.path.dirname(os.path.normpath(nvme))


def _ruta_nueva(ruta: str, *, es_runtime: bool, raices: dict) -> str | None:
    """Destino configurado de una ruta muerta: runtimes a la carpeta que decide el producto; datos y raíces al
    almacenamiento configurado, reencuadrando el volumen perdido y conservando el sufijo.

    La raíz del volumen perdido es el punto de montaje que su identidad espera (`identidad_raiz`, la fuente
    única del producto para la identidad de volumen). El sufijo tras esa raíz se reencuadra al
    almacenamiento configurado: `<volumen-perdido>/AI/<sufijo>` apunta a la raíz nvme configurada y el resto
    del volumen a la raíz del volumen configurado. None si la ruta
    no cuelga de un volumen mapeable."""
    texto = os.path.normpath(ruta)
    if es_runtime:
        ref = _runtime_ref(texto)
        if ref is None:
            return None
        runtime, version, resto = ref
        carpeta = _carpeta_runtime(runtime)
        if carpeta is None:
            return None
        version_dir = "actual" if version in ("actual", "latest") else version
        return os.path.normpath(os.path.join(carpeta, version_dir, *resto)) if resto \
            else os.path.normpath(os.path.join(carpeta, version_dir))
    nvme = raices.get("nvme")
    if not isinstance(nvme, str) or not nvme:
        return None
    nvme = os.path.normpath(nvme)
    volumen_config = _volumen_configurado(raices)
    if not volumen_config:
        return None
    punto = ac.identidad_raiz(texto).get("punto")
    if not isinstance(punto, str) or not punto:
        return None
    punto = os.path.normpath(punto)
    if texto == punto:
        sufijo = []
    elif texto.startswith(punto + os.sep):
        sufijo = texto[len(punto) + 1:].split(os.sep)
    else:
        return None
    if sufijo and sufijo[0] == "AI":
        base, sufijo = nvme, sufijo[1:]
    else:
        base = volumen_config
    return os.path.normpath(os.path.join(base, *sufijo)) if sufijo else os.path.normpath(base)


_RE_CACHE_HF = re.compile(r"models--([A-Za-z0-9._-]+)--(.+)")


def _descriptor_hf(destino: str) -> str | None:
    """El repositorio Hugging Face identificable de un artefacto de datos ausente (`org/repo`), a partir
    de la caché `models--org--repo`. None si el artefacto no es identificable."""
    for componente in reversed(os.path.normpath(destino).split(os.sep)):
        m = _RE_CACHE_HF.fullmatch(componente)
        if m and m.group(1) and m.group(2):
            return f"{m.group(1)}/{m.group(2)}"
    return None


def _respaldo(ruta: str, carpeta_respaldos: str) -> str | None:
    """Copia previa de `ruta` para el rollback, en la carpeta de estado (nunca junto a la configuración
    viva). None si no existe."""
    if not os.path.exists(ruta):
        return None
    os.makedirs(carpeta_respaldos, exist_ok=True)
    respaldo = os.path.join(carpeta_respaldos, os.path.basename(ruta) + ".antes-reparar-rutas")
    shutil.copy2(ruta, respaldo)
    # La poda cuenta desde que se guardó la copia; la fecha del original puede ser muy anterior.
    os.utime(respaldo)
    return respaldo


def _podar_respaldos(carpeta_respaldos: str, *, ahora: float | None = None) -> None:
    """Retira los respaldos más antiguos que la retención vigente. Best-effort: una poda fallida
    nunca tumba la reparación."""
    if rutas.en_volumen_de_red(carpeta_respaldos):
        return   # raíz de red: no se lista siquiera; la poda no justifica colgar la pasada
    limite = (ahora if ahora is not None else time.time()) - RETENCION_RESPALDOS_D * 86400
    nombres, _estado = rutas.scandir_nombres_acotado(carpeta_respaldos)
    for nombre in nombres:
        if not nombre.endswith(".antes-reparar-rutas"):
            continue
        ruta = os.path.join(carpeta_respaldos, nombre)
        estado, info = rutas.stat_acotado(ruta, seguir=False)
        if estado != rutas.SI or info is None:
            continue
        try:
            # reloj: sin saber su edad no se borra
            if info.st_mtime < limite:
                os.unlink(ruta)
        except OSError:
            pass


def _escribir_atomico(ruta: str, contenido: str) -> None:
    directorio = os.path.dirname(ruta)
    os.makedirs(directorio, exist_ok=True)
    temporal = f"{ruta}.tmp-reparar-rutas"
    with open(temporal, "w", encoding="utf-8") as fh:
        fh.write(contenido)
    os.replace(temporal, ruta)


def _escribir_plist_atomico(ruta_plist: str, plist: dict) -> None:
    """Escribe el LaunchAgent de forma atómica (`.tmp` + `os.replace`), como el JSON."""
    directorio = os.path.dirname(ruta_plist)
    os.makedirs(directorio, exist_ok=True)
    temporal = f"{ruta_plist}.tmp-reparar-rutas"
    with open(temporal, "wb") as fh:
        plistlib.dump(plist, fh)
    os.replace(temporal, ruta_plist)


def aplicar(*, catalogo_modalidades: str | None = None, mlx_entornos: str | None = None,
            rutas_env: str | None = None, launchagents_dir: str | None = None, raices: dict | None = None,
            instalador=None, encolar_descarga=None, recargar_plist=None, fuente=None,
            ruta_estado: str | None = None, carpeta_respaldos: str | None = None, arranca=None,
            publicar=None, config_almacenamiento: dict | None = None, automatico: bool = False,
            volumenes_vencidos: list[str] | tuple[str, ...] | set[str] = (), firmar: bool = False) -> dict:
    """Modo de aplicar: repara las rutas muertas. Atómico con rollback e idempotente.

    `instalador(runtime, version)`, `encolar_descarga(entrada)`, `recargar_plist(plist)` y `arranca(binario)` son
    las vías que reutilizan el instalador gestionado, la cola de descargas, `launchctl` y el arranque en seco; en
    pruebas se simulan. `fuente` inyecta la consulta del instalador (pruebas sin red). El aviso se emite o se
    retira según el estado final: también en el retorno temprano cuando no hay nada que reparar."""
    home = _casa()
    catalogo_modalidades = catalogo_modalidades or modalidades.CATALOGO_MODALIDADES
    mlx_entornos = mlx_entornos or os.path.join(home, ".config", "modelos-locales", "mlx-entornos.json")
    rutas_env = rutas_env or os.path.join(home, ".config", "modelos-locales", "rutas.env")
    launchagents_dir = launchagents_dir or os.path.join(home, "Library", "LaunchAgents")
    if raices is None:
        raices = rutas.raices_efectivas()
    raices_runtime = raices.get("runtimes") or os.path.join(rutas.H, "AI", "runtimes")
    carpeta_respaldos = carpeta_respaldos or os.path.join(rutas.ESTADO, "respaldos-reparar-rutas")

    diagnostico = diagnosticar(catalogo_modalidades=catalogo_modalidades, mlx_entornos=mlx_entornos,
                               rutas_env=rutas_env, launchagents_dir=launchagents_dir, raices=raices,
                               config_almacenamiento=config_almacenamiento)
    muertas = diagnostico["muertas"]

    if automatico:
        autorizados = {os.path.normpath(v) for v in volumenes_vencidos
                       if isinstance(v, str) and v.startswith("/Volumes/")}
        muertas = [e for e in muertas if e["categoria"] in (RUNTIME_VACIO, RUNTIME_EN_RED) or
                   (e["categoria"] == MUERTA_VOLUMEN and not e["volumen_configurado"] and
                    e["confianza_volumen"] == ac.DESCONECTADO and e["punto_volumen"] in autorizados)]

    # Una raíz configurada muerta es un error explícito (no se «repara» reescribiéndola a sí misma).
    raices_muertas = [i for i in muertas if i["origen"] == "raices"]
    if raices_muertas and not automatico:
        return {"version_contrato": VERSION_CONTRATO, "estado": "error", "modo": "aplicar",
                "escrituras": False, "rutas": diagnostico["rutas"], "muertas": muertas,
                "recuento": diagnostico["recuento"], "raices": raices, "reparado": [], "descargas": [],
                "plists": [], "pendientes": [], "mensaje": None,
                "error": {"codigo": "raices", "mensaje": "la raíz de almacenamiento configurada está muerta; "
                                                          "repara el almacenamiento antes de reencuadrar rutas"}}

    # Sin rutas muertas, el aviso se retira (idempotente) y no se toca ningún fichero.
    if not muertas:
        publicar = publicar or (lambda m: publicar_avisos(m, ruta_estado=ruta_estado))
        publicar([])
        return {**diagnostico, "modo": "aplicar", "reparado": [], "descargas": [], "plists": [],
                "pendientes": [], "aviso": None, "mensaje": "no hay rutas muertas que reparar"}

    instalador = instalador or (lambda r, v: _instalador_gestionado(r, v, fuente=fuente, firmar=firmar))
    encolar_descarga = encolar_descarga or _encolar_descarga_gestionada
    recargar_plist = recargar_plist or _recargar_plist_gestionado
    arranca = arranca or _arranca_en_seco

    respaldos: dict[str, str] = {}
    reparado: list[dict] = []
    descargas: list[dict] = []
    plists: list[dict] = []
    pendientes: list[dict] = []
    try:
        # 1) Runtimes: re-enlaza o reinstala solo lo que falta, por la vía única del producto;
        #    reescribe al destino local.
        for entrada in muertas:
            if not entrada["es_runtime"]:
                continue
            destino = _ruta_nueva(entrada["ruta"], es_runtime=True, raices=raices)
            ref = _runtime_ref(entrada["ruta"])
            if ref is not None:
                runtime, version, _resto = ref
                carpeta = _carpeta_runtime(runtime)
                if carpeta is not None and (suya := procedencia.motivo_de(runtime)):
                    pendientes.append({"tipo": "runtime", "runtime": runtime, "version": version, "motivo": suya})
                elif carpeta is not None and not _runtime_instalado(runtime, version):
                    versiones = _versiones_local(carpeta)
                    if version in (None, "actual", "latest") and versiones:
                        # Caso qwegn: hay versiones instaladas pero falta el enlace «actual». Arranque en
                        # seco (barato, --version) de la más reciente hacia la anterior; se enlaza la primera
                        # que arranca. Si ninguna arranca, no se enlaza y se deriva a `motor instalar`: nunca
                        # se enlaza un binario roto.
                        enlazado = False
                        for v in sorted(versiones, key=_clave_version, reverse=True):
                            if arranca(_binario_version(runtime, v)):
                                _enlazar_actual(carpeta, v)
                                enlazado = True
                                break
                        if not enlazado:
                            _instalar_o_anotar(runtime, version, instalador, pendientes)
                    else:
                        _instalar_o_anotar(runtime, version, instalador, pendientes)
            if destino and destino != entrada["ruta_cruda"]:
                reparado.append({"origen": entrada["origen"], "campo": entrada["campo"],
                                 "de": entrada["ruta_cruda"], "a": destino,
                                 "categoria": entrada["categoria"]})
            elif not destino:
                pendientes.append({"tipo": "runtime", "origen": entrada["origen"],
                                   "motivo": "no se puede resolver la carpeta local del runtime"})

        # 2) Datos: reescribe a la raíz de almacenamiento; si el artefacto falta y es identificable, encola
        #    una descarga válida; si no, queda pendiente sin encolar nada irprocesable.
        for entrada in muertas:
            if entrada["es_runtime"] or entrada["origen"].startswith("launchagent:"):
                continue
            destino = _ruta_nueva(entrada["ruta"], es_runtime=False, raices=raices)
            if not destino:
                continue
            if not os.path.exists(destino):
                descriptor = _descriptor_hf(destino)
                if descriptor:
                    try:
                        encolar_descarga({"origen": entrada["origen"], "campo": entrada["campo"],
                                          "ruta": destino, "descriptor": descriptor,
                                          "categoria": entrada["categoria"]})
                    except Exception as exc:   # noqa: BLE001 — M1: fallo por elemento, no global
                        pendientes.append({"tipo": "datos", "origen": entrada["origen"],
                                           "campo": entrada["campo"], "ruta": destino,
                                           "motivo": f"no se pudo encolar la descarga: {exc}"})
                    else:
                        descargas.append({"origen": entrada["origen"], "campo": entrada["campo"],
                                          "ruta": destino, "descriptor": descriptor})
                else:
                    pendientes.append({"tipo": "datos", "origen": entrada["origen"], "campo": entrada["campo"],
                                       "ruta": destino, "motivo": "el artefacto no es identificable; lo pedirá "
                                       "el catálogo/alta cuando tenga el descriptor"})
            if destino != entrada["ruta_cruda"]:
                reparado.append({"origen": entrada["origen"], "campo": entrada["campo"],
                                 "de": entrada["ruta_cruda"], "a": destino,
                                 "categoria": entrada["categoria"]})

        # 3) LaunchAgents: WatchPaths a la raíz configurada; se recargan después de
        #    escribirlos y solo si cambiaron.
        for entrada in muertas:
            if entrada["origen"].startswith("launchagent:") and entrada.get("plist"):
                plists.append({"plist": entrada["plist"], "campo": entrada["campo"],
                               "de": entrada["ruta_cruda"],
                               "a": _ruta_nueva(entrada["ruta"],
                                               es_runtime=_es_ruta_runtime(entrada["ruta"], raices_runtime),
                                               raices=raices)})

        # Primero se escriben los ficheros (atómico + respaldo); después se recargan solo los
        # plists que cambiaron de verdad (el conjunto escrito, no el previsto).
        plists_escritos = _reescribir_config(catalogo_modalidades, mlx_entornos, launchagents_dir, muertas,
                                             raices, raices_runtime, respaldos, carpeta_respaldos)
        for ruta_plist in plists_escritos:
            recargar_plist(ruta_plist)

        # Veredicto y aviso: tras reparar, el diagnóstico dice si quedan rutas muertas (idempotencia) y
        # el aviso de una línea se emite o se retira según ese estado.
        veredicto = diagnosticar(catalogo_modalidades=catalogo_modalidades, mlx_entornos=mlx_entornos,
                                 rutas_env=rutas_env, launchagents_dir=launchagents_dir, raices=raices,
                                 config_almacenamiento=config_almacenamiento)
        publicar = publicar or (lambda m: publicar_avisos(m, ruta_estado=ruta_estado))
        aviso = publicar(veredicto["muertas"])
        _podar_respaldos(carpeta_respaldos)   # Retención acotada de respaldos
    except Exception as exc:   # noqa: BLE001 — rollback completo ante cualquier fallo
        _rollback(respaldos)
        return {"version_contrato": VERSION_CONTRATO, "estado": "error", "modo": "aplicar",
                "escrituras": False, "rutas": diagnostico["rutas"], "muertas": muertas,
                "recuento": diagnostico["recuento"], "raices": raices, "reparado": [], "descargas": [],
                "plists": [], "pendientes": [], "mensaje": None,
                "error": {"codigo": "reparacion", "mensaje": f"la reparación se revirtió: {exc}"}}
    return {
        "version_contrato": VERSION_CONTRATO,
        "estado": "ok",
        "modo": "aplicar",
        "escrituras": True,
        "rutas": veredicto["rutas"],
        "muertas": veredicto["muertas"],
        "recuento": veredicto["recuento"],
        "raices": raices,
        "reparado": reparado,
        "descargas": descargas,
        "plists": plists,
        "pendientes": pendientes,
        "aviso": aviso,
        "mensaje": f"reparadas {len(reparado)} rutas",
        "error": None,
    }


def _reescribir_config(catalogo: str, entornos: str, launchagents: str, muertas: list[dict],
                       raices: dict, raices_runtime: str, respaldos: dict[str, str],
                       carpeta_respaldos: str) -> list[str]:
    """Reescribe modalidades.json, mlx-entornos.json y los plists con las rutas nuevas (atómico +
    respaldo). Devuelve los plists escritos."""
    reemplazos: dict[str, str] = {}
    for entrada in muertas:
        destino = _ruta_nueva(entrada["ruta"], es_runtime=entrada["es_runtime"], raices=raices)
        if destino and destino != entrada["ruta_cruda"]:
            reemplazos[entrada["ruta_cruda"]] = destino

    if reemplazos:
        # Del más largo al más corto: la raíz `<volumen>/AI` es prefijo de las demás rutas y, si se
        # sustituye primero, corrompe las rutas de runtime y datos que contenía.
        ordenados = sorted(reemplazos.items(), key=lambda par: len(par[0]), reverse=True)
        for ruta_fichero in (catalogo, entornos):
            if not os.path.exists(ruta_fichero):
                continue
            respaldo = _respaldo(ruta_fichero, carpeta_respaldos)
            if respaldo:
                respaldos[ruta_fichero] = respaldo
            with open(ruta_fichero, encoding="utf-8") as fh:
                texto = fh.read()
            nuevo = texto
            for viejo, nuevo_ruta in ordenados:
                nuevo = nuevo.replace(viejo, nuevo_ruta)
            if nuevo != texto:
                _escribir_atomico(ruta_fichero, nuevo)
        return _reescribir_plists(muertas, raices, raices_runtime, reemplazos, respaldos,
                                  carpeta_respaldos)
    return []


def _reescribir_plists(muertas: list[dict], raices: dict, raices_runtime: str,
                       reemplazos: dict[str, str], respaldos: dict[str, str],
                       carpeta_respaldos: str) -> list[str]:
    """Reescribe los plists gestionados (solo sus `WatchPaths`) y devuelve los escritos: son los únicos
    que se recargan."""
    plists_afectados = {e["plist"] for e in muertas if e["origen"].startswith("launchagent:") and e.get("plist")}
    escritos: list[str] = []
    for ruta_plist in sorted(plists_afectados):
        try:
            with open(ruta_plist, "rb") as fh:
                plist = plistlib.load(fh)
        except (OSError, ValueError):
            continue
        if not isinstance(plist, dict):
            continue
        changed = False
        for clave in ("WatchPaths",):
            valores = plist.get(clave)
            if not isinstance(valores, list):
                continue
            nuevos = []
            for valor in valores:
                if isinstance(valor, str) and valor in reemplazos:
                    nuevos.append(reemplazos[valor])
                    changed = True
                else:
                    nuevos.append(valor)
            plist[clave] = nuevos
        if changed:
            respaldo = _respaldo(ruta_plist, carpeta_respaldos)
            if respaldo:
                respaldos[ruta_plist] = respaldo
            _escribir_plist_atomico(ruta_plist, plist)
            escritos.append(ruta_plist)
    return escritos


def _rollback(respaldos: dict[str, str]) -> None:
    """Recupera cada fichero respaldado (vuelta atrás de la reparación)."""
    for ruta, respaldo in respaldos.items():
        try:
            if os.path.exists(respaldo):
                shutil.move(respaldo, ruta)
        except OSError:
            pass


def _version_a_instalar(version: str | None) -> str | None:
    """La versión que pide el catálogo para instalar: el alias `actual`/`latest` no es una versión; con
    None la propuesta resuelve el canal y el instalador crea o actualiza el enlace `actual`."""
    return None if version in (None, "actual", "latest") else version


def _instalador_gestionado(runtime: str, version: str | None, *, fuente=None, iniciar=None,
                          catalogo=None, rutas_mod=None, firmar=False) -> dict:
    """Reinstala un runtime por la vía única del producto (`instalar_motor`, la del Autopiloto): la versión
    que pide el catálogo, nunca el alias `actual`. `fuente` inyecta la consulta, `iniciar` la ejecución y
    `catalogo`/`rutas_mod` el registro y las raíces (pruebas sin red). Devuelve el resultado de la
    instalación o un estado de no gestionado. La puerta es la del producto: `motores.instalable` (gestión
    de registro, origen instalable y sin bloqueo). Con `firmar=True` (la vía automática) respeta la versión
    fijada, el veto y el CVE y firma la confirmación con la clave de operador."""
    reg = catalogo if catalogo is not None else motores.registro()
    if not motores.instalable(runtime, reg) or (reg.get(runtime) or {}).get("desinstalado"):
        # Fuera de la gestión `motor instalar` (actualizador propio, origen no instalable o
        # vetado): no se reinstala ni se aborta; un `no_gestionado` silencioso es preferible a
        # proponer lo vetado.
        return {"estado": "no_gestionado", "runtime": runtime}
    if firmar and not motores.instalado(runtime):
        from . import motores_reconciliar
        permitido, motivo = motores_reconciliar.puede_anadirse(runtime)
        if not permitido:
            raise ErrorEntrada("firma", str(motivo))
    from . import instalar_motor
    propuesta = instalar_motor.propuesta(runtime, _version_a_instalar(version), fuente=fuente,
                                         catalogo=catalogo, rutas_mod=rutas_mod)
    if propuesta.get("estado") != "preparado":
        error = propuesta.get("error") or {}
        raise ErrorEntrada(error.get("codigo") or "instalacion",
                           f"no se puede proponer {runtime}: {error.get('mensaje')}")
    from . import firmas_auto
    datos = dict(propuesta)
    if firmar:
        # La reinstalación automática respeta la versión fijada, el veto y el CVE del registro vigente
        # (igual que `motores_autoinstalar`); sin versión no se puede revalidar.
        version_inst = datos.get("version")
        if not version_inst:
            raise ErrorEntrada("entrada", "la propuesta no trae una «version» de texto; "
                                          "sin versión no se puede revalidar el veto ni el canal")
        reg = catalogo if catalogo is not None else motores.registro()
        if (motores._vetada(version_inst, motores.versiones_malas(runtime), runtime)
                or motores._veto_cve(runtime, version_inst)):
            raise ErrorEntrada("vetada", "la versión de la propuesta está vetada o con CVE")
        canal = motores.canal((reg.get(runtime) or {}).get("origen") or {})
        if canal == motores.CANAL_CONGELADA:
            raise ErrorEntrada("congelada", "el canal del motor está congelada")
        if canal == motores.CANAL_FIJADA:
            raise ErrorEntrada("fijada", "el canal del motor está fijada")
    confirmacion = dict(datos.get("confirmacion") or {})
    confirmacion["confirmado"] = True
    if firmar:
        try:
            confirmacion["firma"] = firmas_auto.firmar("motor.instalar", confirmacion.get("huella") or "")
        except firmas_auto.ErrorFirmaAuto as e:
            raise ErrorEntrada("firma", str(e)) from e
    datos["confirmacion"] = confirmacion
    resultado = (iniciar or instalar_motor.iniciar)(datos)
    return resultado if isinstance(resultado, dict) else {"estado": "ok", "runtime": runtime}


def _encolar_descarga_gestionada(entrada: dict) -> dict:
    """Encola la descarga de un artefacto de datos ausente por la cola de `plan ejecutar`, con una entrada
    válida (lo que devuelve `hf.parsear_entrada`, el mismo constructor que usa `plan ejecutar`). Si el
    artefacto no es identificable, no encola nada que el trabajador no sepa procesar."""
    descriptor = entrada.get("descriptor")
    if not descriptor:
        return {"estado": "pendiente", "motivo": "el artefacto no es identificable"}
    try:
        valida = hf.parsear_entrada(descriptor)
    except ValueError:
        return {"estado": "pendiente", "motivo": "el artefacto no es identificable"}
    return descargas.encolar(valida)


def _recargar_plist_gestionado(ruta_plist: str) -> None:
    """Recarga un LaunchAgent con bootout/bootstrap (kickstart no relee el plist)."""
    import subprocess
    dominio = f"gui/{os.getuid()}"
    label = os.path.basename(ruta_plist)[:-len(".plist")]
    subprocess.run(["launchctl", "bootout", f"{dominio}/{label}"], capture_output=True)
    subprocess.run(["launchctl", "bootstrap", dominio, ruta_plist], capture_output=True)


# ── Aviso de una línea con su acción (lo recoge el vigilante para la app y la barra) ──────────────────────

CLAVE_AVISO = "rutas:muertas"
ACCION_AVISO = "reparar-rutas"


def _texto_aviso(muertas: list[dict], volumenes_vencidos=()) -> str:
    """Explica el estado del disco y qué hará la reparación automática."""
    por_volumen = {}
    for entrada in muertas:
        categoria = entrada.get("categoria")
        punto = entrada.get("punto_volumen")
        if categoria not in (MUERTA_VOLUMEN, VOLUMEN_COLGADO) or not punto:
            continue
        nombre = entrada.get("volumen") or os.path.basename(punto)
        por_volumen[punto] = {"nombre": nombre, "configurado": entrada.get("volumen_configurado"),
                              "colgado": categoria == VOLUMEN_COLGADO}
    if por_volumen:
        vencidos = set(volumenes_vencidos)
        mensajes = []
        for punto, datos in sorted(por_volumen.items()):
            nombre = datos["nombre"]
            if datos["configurado"] or datos["colgado"]:
                clave = "volumen_no_responde" if datos["colgado"] else "volumen_no_conectado"
                mensajes.append(idioma.texto(clave, nombre=nombre))
            elif punto in vencidos:
                mensajes.append(f"El disco «{nombre}» lleva siete días sin aparecer con el Mac encendido: Brida deja de buscar ahí sus archivos.")
            else:
                mensajes.append(f"El disco «{nombre}» está desconectado. Conéctalo: si pasan siete días sin él, Brida dejará de buscar ahí sus archivos.")
        otros = [m for m in muertas if m.get("categoria") not in (MUERTA_VOLUMEN, VOLUMEN_COLGADO)]
        if otros:
            mensajes.append(_fuera_de_su_sitio(otros))
        return " ".join(mensajes)
    return _fuera_de_su_sitio(muertas)


def _fuera_de_su_sitio(muertas: list[dict]) -> str:
    """Lo que Brida arregla sin que nadie haga nada."""
    runtime = sum(1 for m in muertas if m.get("es_runtime"))
    datos = len(muertas) - runtime
    if runtime and datos:
        return "Unos motores y unas carpetas de datos no estaban donde Brida los guarda. Los vuelve a poner en su sitio sola."
    if runtime:
        return "Un motor no estaba donde Brida lo guarda. Lo vuelve a poner en su sitio sola." if runtime == 1 else (
            f"{runtime} motores no estaban donde Brida los guarda. Los vuelve a poner en su sitio sola.")
    return "Una carpeta de datos no estaba donde Brida la guarda. La vuelve a poner en su sitio sola." if datos == 1 else (
        f"{datos} carpetas de datos no estaban donde Brida las guarda. Las vuelve a poner en su sitio sola.")


def _pide_algo(muertas: list[dict]) -> bool:
    """Conectar un disco solo puede hacerlo la persona; lo demás lo arregla Brida y basta con que conste en Actividad."""
    return any(m.get("categoria") in (MUERTA_VOLUMEN, VOLUMEN_COLGADO) for m in muertas)


def _leer_estado(ruta: str) -> dict:
    try:
        with open(ruta, encoding="utf-8") as fh:
            estado = json.load(fh)
    except (OSError, ValueError):
        return {}
    return estado if isinstance(estado, dict) else {}


def _escribir_json_atomico(ruta: str, datos: dict) -> None:
    directorio = os.path.dirname(ruta)
    os.makedirs(directorio, exist_ok=True)
    temporal = f"{ruta}.tmp-reparar-rutas"
    with open(temporal, "w", encoding="utf-8") as fh:
        json.dump(datos, fh, ensure_ascii=False, indent=1)
    os.replace(temporal, ruta)


def publicar_avisos(muertas: list[dict], *, ruta_estado: str | None = None,
                    ahora: float | None = None) -> dict:
    """Emite el aviso de una línea (con su acción) cuando hay rutas muertas; lo retira si ya no las hay.

    La barra solo muestra el aviso si hay rutas muertas: con cero muertas, el aviso se retira del estado
    del vigilante (la app y la barra lo leen de ahí). La ruta del estado es sustituible en pruebas. Si
    el JSON resultante es idéntico al que ya está, no se reescribe (una segunda pasada no cambia ningún
    fichero)."""
    ruta_estado = ruta_estado or rutas.estado("vigilante.json")
    estado = _leer_estado(ruta_estado)
    from . import avisos as ciclo
    nuevo = json.loads(json.dumps(estado))
    if muertas:
        anterior = (nuevo.get("avisos") or {}).get(CLAVE_AVISO) or {}
        texto, pide = _texto_aviso(muertas), _pide_algo(muertas)
        # Cada pasada lo vuelve a ver hasta que está arreglado: en Actividad se cuenta una vez.
        contado = not pide and any(isinstance(a, dict) and a.get("id") == CLAVE_AVISO and a.get("texto") == texto
                                   and util.reciente(a.get("desde"), 86400, ahora)
                                   for a in nuevo.get("historial_avisos") or [])
        if contado:
            (nuevo.get("avisos") or {}).pop(CLAVE_AVISO, None)
        else:
            ciclo.importar(nuevo, CLAVE_AVISO, {"texto": texto, "severidad": "aviso" if pide else "info",
                                                "origen": "reparar-rutas", "accion": ACCION_AVISO,
                                                "desde": anterior.get("desde")}, ahora=ahora)
    else:
        (nuevo.get("avisos") or {}).pop(CLAVE_AVISO, None)
    if nuevo != estado:
        _escribir_json_atomico(ruta_estado, nuevo)
    return {"clave": CLAVE_AVISO, "muertas": len(muertas), "accion": ACCION_AVISO if muertas else None}


# ── El ciclo periódico lo ejecuta sola ────────────────────────────────────────────────────────────────

def _actualizar_ausencias(est: dict, muertas: list[dict], ahora: float, monotono: float) -> set[str]:
    """Acumula intervalos observados de ausencia con el Mac encendido, no tiempo de pared.

    Un reinicio o un intervalo de más de diez minutos suma cero; al reaparecer el volumen se elimina su estado.
    Una conexión que empieza y acaba entre dos pasadas de vigilancia, con un intervalo de hasta diez minutos,
    puede no observarse y no reinicia la cuenta. Las reapariciones observadas sí la reinician. Un estado dañado
    o de otra versión empieza de cero para no confiar en duraciones calculadas con otra regla."""
    detectados = {}
    for entrada in muertas:
        punto = entrada.get("punto_volumen")
        if (entrada.get("categoria") == MUERTA_VOLUMEN and punto and
                not entrada.get("volumen_configurado") and
                entrada.get("confianza_volumen") == ac.DESCONECTADO):
            detectados[punto] = True
    anterior = est.get(_CLAVE_AUSENCIAS)
    anterior = anterior if isinstance(anterior, dict) else {}
    nuevos, vencidos = {}, set()
    for punto in detectados:
        previo = anterior.get(punto)
        if (isinstance(previo, dict) and
                previo.get("version") == _VERSION_AUSENCIAS and
                all(isinstance(previo.get(clave), (int, float)) and math.isfinite(previo[clave])
                    for clave in ("primera_ausencia", "ultima_monotona", "duracion_s")) and
                0 <= previo["duracion_s"] <= PLAZO_VOLUMEN_AUSENTE_S):
            desde = previo["primera_ausencia"]
            duracion = previo["duracion_s"]
            intervalo = monotono - previo["ultima_monotona"]
            if 0 <= intervalo <= 10 * 60:
                duracion = min(PLAZO_VOLUMEN_AUSENTE_S, duracion + intervalo)
        else:
            desde, duracion = ahora, 0.0
        nuevos[punto] = {"version": _VERSION_AUSENCIAS, "primera_ausencia": desde,
                         "ultima_monotona": monotono, "duracion_s": duracion}
        if duracion >= PLAZO_VOLUMEN_AUSENTE_S:
            vencidos.add(punto)
    est[_CLAVE_AUSENCIAS] = nuevos
    return vencidos


def vigilar_rutas(est: dict, ocioso: bool, *, ahora: float | None = None, monotono: float | None = None,
                  lanzar=None) -> bool:
    """El extra del vigilante: diagnostica las rutas muertas (solo lectura), emite o retira el aviso de una
    línea en el estado del vigilante, y si hay rutas muertas y todo está ocioso lanza la reparación
    automática en un proceso aparte. Devuelve True si lanzó la reparación.

    El aviso se publica aquí (en el estado que guarda el vigilante) y no lo escribe el proceso de reparación:
    así no hay carrera entre el vigilante y la reparación que lanza sobre `vigilante.json`."""
    from . import avisos as ciclo
    ahora = ahora if ahora is not None else time.time()
    monotono = monotono if monotono is not None else time.monotonic()
    muertas = diagnosticar()["muertas"]
    volumenes_vencidos = _actualizar_ausencias(est, muertas, ahora, monotono)
    avisos = est.setdefault("avisos", {})
    anterior = avisos.get(CLAVE_AVISO) or {}
    if muertas:
        ciclo.importar(est, CLAVE_AVISO, {"texto": _texto_aviso(muertas, volumenes_vencidos), "severidad": "aviso",
                                          "origen": "reparar-rutas", "accion": ACCION_AVISO,
                                          "desde": anterior.get("desde")}, ahora=ahora)
    else:
        avisos.pop(CLAVE_AVISO, None)
    auto_reparables = any(e["categoria"] in (RUNTIME_VACIO, RUNTIME_EN_RED) or
                          (e["categoria"] == MUERTA_VOLUMEN and e.get("punto_volumen") in volumenes_vencidos)
                          for e in muertas)
    if not auto_reparables or not ocioso:
        return False
    return _lanzar_reparacion(lanzar=lanzar, ahora=ahora, volumenes_vencidos=volumenes_vencidos)


def _marca_ruta() -> str:
    return os.path.join(rutas.ESTADO, "reparar-rutas.automatico.json")


def _ruta_log() -> str:
    """El log de la pasada automática: stdout/stderr del hijo y su resumen. Los fallos se ven."""
    return os.path.join(rutas.ESTADO, "reparar-rutas.automatico.log")


def _lib_pquete() -> str:
    """El paquete con el que corre esta orden (`GESTOR_LIB` manda), el mismo que usan las demás órdenes."""
    return os.environ.get("GESTOR_LIB") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


# El hijo arranca con el entorno del paquete y confirma el arranque escribiendo la marca; un
# fallo de importación queda visible (log y marca «fallo») y la pasada siguiente lo reintenta.
_BOOTSTRAP_REPARAR = """
import json, os, sys, time
lib, marca = sys.argv[1], sys.argv[2]
volumenes_vencidos = json.loads(sys.argv[3])
sys.path.insert(0, lib)
def _anotar(estado, error=None):
    try:
        os.makedirs(os.path.dirname(marca), exist_ok=True)
    except OSError:
        pass
    try:
        with open(marca, "w", encoding="utf-8") as fh:
            json.dump({"ultimo": time.time(), "estado": estado,
                       **({"error": error} if error else {})}, fh)
    except OSError:
        pass
try:
    from gestor_modelos import reparar_rutas
except BaseException as exc:
    _anotar("fallo", "%s: %s" % (type(exc).__name__, exc))
    print("reparar-rutas: fallo al importar gestor_modelos.reparar_rutas: %s" % exc, file=sys.stderr)
    sys.exit(1)
_anotar("lanzado")
salida = reparar_rutas.reparar_automatico(volumenes_vencidos=volumenes_vencidos)
print(json.dumps({"estado": salida.get("estado"), "mensaje": salida.get("mensaje"),
                  "error": salida.get("error"), "muertas": len(salida.get("muertas") or [])},
                 ensure_ascii=False))
sys.exit(0 if not salida.get("error") else 1)
"""

ARRANQUE_S = 5.0   # Plazo acotado para comprobar que el hijo arrancó de verdad.


def _espera_arranque(proc, marca: str, *, plazo: float = ARRANQUE_S) -> bool:
    """Espera acotada: el hijo confirma el arranque escribiendo la marca («lanzado») o muere sin ella
    (fallo de importación, visible en el log). Si sigue vivo al vencer el plazo, arrancó: la
    reparación va en curso. Con un `lanzar` de pruebas (proc None) solo mira la marca."""
    limite = time.monotonic() + plazo
    while time.monotonic() < limite:
        estado = (_leer_estado(marca) or {}).get("estado")
        if estado == "lanzado":
            return True
        if estado == "fallo":
            return False
        if proc is not None and proc.poll() is not None:
            return False   # murió sin confirmar: el log guarda el motivo
        time.sleep(0.05)
    return proc is None or proc.poll() is None


def _de_lanzar(ahora: float | None = None) -> bool:
    """¿Toca lanzar la pasada automática? Como mucho cada VIGENCIA_S; un fallo de importación se
    reintenta en la pasada siguiente."""
    marca = _leer_estado(_marca_ruta())
    if marca.get("estado") == "fallo":
        return True
    ultimo = marca.get("ultimo")
    if ultimo is None:
        return True
    try:
        return not util.reciente(ultimo, VIGENCIA_S, ahora)
    except (TypeError, ValueError):
        return True


def _borrar_marca(marca: str) -> None:
    """Retira la marca previa antes de lanzar: solo cuenta la que escriba este hijo."""
    try:
        os.unlink(marca)
    except OSError:
        pass


def _lanzar_reparacion(*, lanzar=None, ahora: float | None = None, volumenes_vencidos=()) -> bool:
    """Lanza la reparación automática en un proceso aparte con el entorno del paquete de Brida (la
    misma resolución que el resto de órdenes), como mucho cada VIGENCIA_S y con su cerrojo. Solo
    anota «lanzado» y devuelve True si el proceso arrancó de verdad; un fallo de importación se ve
    (log y marca) y la pasada siguiente lo reintenta."""
    import fcntl
    import subprocess
    import sys

    if not _de_lanzar(ahora):
        return False
    os.makedirs(rutas.ESTADO, exist_ok=True)
    cerrojo = os.path.join(rutas.ESTADO, "reparar-rutas.lock")
    fd = os.open(cerrojo, os.O_WRONLY | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        os.close(fd)
        return False
    marca = _marca_ruta()
    try:
        _borrar_marca(marca)
        with open(_ruta_log(), "ab") as log:
            if sys.version_info >= (3, 11):
                argv = [sys.executable, "-P", "-B", "-c", _BOOTSTRAP_REPARAR]
            else:
                argv = [sys.executable, "-I", "-B", "-c", _BOOTSTRAP_REPARAR]
            argv.extend([_lib_pquete(), marca, json.dumps(sorted(volumenes_vencidos))])
            proc = (lanzar or subprocess.Popen)(
                argv,
                start_new_session=True, stdin=subprocess.DEVNULL, stdout=log, stderr=log)
        if not _espera_arranque(proc, marca):
            return False
        return True
    except Exception:   # noqa: BLE001 — un fallo al lanzar no tumba el vigilante
        return False
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)
        except OSError:
            pass


def reparar_automatico(*, volumenes_vencidos=(), **kw) -> dict:
    """La pasada que lanza el ciclo periódico: diagnostica, repara y deja el aviso al vigilante (que lo
    publica en su estado cada pasada). No escribe `vigilante.json`, así que no compite con el vigilante.
    Es la vía automática: firma la confirmación con la clave de operador (`firmar=True`)."""
    kw.pop("firmar", None)   # el automático siempre firma: un `firmar` del llamador no lo anula ni choca
    return aplicar(publicar=lambda _muertas: None, automatico=True, firmar=True,
                   volumenes_vencidos=volumenes_vencidos, **kw)


def reparar_rutas(*, solo_diagnostico: bool = False, **kw) -> dict:
    """La operación `reparar-rutas`: diagnóstico de solo lectura o aplicación (el botón, el CLI y el MCP).
    Esta vía manual no firma: `motor instalar` exige la confirmación firmada del operador y, sin ella,
    deja el pendiente con su motivo. Quien repara en automático es `reparar_automatico` (el ciclo
    periódico), que sí firma."""
    if solo_diagnostico:
        return diagnosticar(**kw)
    return aplicar(**kw)


def despachar(argv: list[str], stdin=None) -> dict:
    """Despacho del CLI `reparar-rutas`. `--solo-diagnostico` no escribe nada. Una `raices.json` inválida
    sale como error del contrato, no como traza."""
    solo = "--solo-diagnostico" in argv
    try:
        salida = reparar_rutas(solo_diagnostico=solo)
    except ErrorEntrada as exc:
        salida = {"version_contrato": VERSION_CONTRATO, "estado": "error",
                  "error": {"codigo": exc.codigo, "mensaje": exc.mensaje}}
    except rutas.RaicesInvalidas as exc:
        salida = {"version_contrato": VERSION_CONTRATO, "estado": "error",
                  "error": {"codigo": "raices", "mensaje": str(exc)}}
    return salida


if __name__ == "__main__":
    import sys
    _salida = reparar_automatico() if "--automatico" in sys.argv else reparar_rutas()
    print(json.dumps(_salida, ensure_ascii=False))
    sys.exit(0 if not _salida.get("error") else 1)


__all__ = ["VERSION_CONTRATO", "VIVA", "MUERTA_VOLUMEN", "VOLUMEN_COLGADO", "RUNTIME_VACIO",
           "RUNTIME_EN_RED", "MUERTAS",
           "CLAVE_AVISO", "ACCION_AVISO", "VIGENCIA_S", "ErrorEntrada", "diagnosticar", "aplicar",
           "reparar_rutas", "reparar_automatico", "vigilar_rutas", "publicar_avisos", "despachar"]
