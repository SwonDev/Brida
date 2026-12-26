"""Gestión y migración idempotente del auxiliar «Acceso almacenamiento.app».

El auxiliar permite que los servicios y tareas en segundo plano de Brida (LaunchAgents,
descargas, vigilante, generación) accedan a los volúmenes externos o de red que la persona
ha autorizado en macOS, sin depender de un nombre de volumen concreto.

Identidad vigente:
- Bundle: `~/Applications/Acceso almacenamiento.app`
- `CFBundleName`: `Acceso almacenamiento`
- `CFBundleIdentifier`: `rutas.ACCESO_BUNDLE_ID` (uno ya instalado conserva el suyo, que lleva el permiso)
- Ejecutable: `Contents/MacOS/acceso-almacenamiento`

El auxiliar solo abre órdenes de la Brida que lo instaló (`plantillas/acceso_almacenamiento.c`).

Si existe el auxiliar heredado y aún no existe el nuevo, instala el nuevo de forma atómica,
actualiza los `ProgramArguments` de los LaunchAgents gestionados por Brida (heredados y propios,
excluyendo siempre el agente de índice de proyectos del usuario) y los recarga con rollback ante fallo. Solo retira el bundle heredado cuando ningún
LaunchAgent del directorio lo referencia ya. Si no existe ningún auxiliar, lo crea con
el ejecutable que viaja en la app (o, desde el repositorio, desde `plantillas/acceso_almacenamiento.c`).
"""

from __future__ import annotations

import contextlib
import errno
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from typing import Callable

from . import cuarentena, identidad, procesos, rutas, util

# Sondeo acotado tras `bootout` y reintentos de `bootstrap` ante códigos transitorios 5 y 37
# (mismo patrón que `modelos-servicios`).
MAX_SONDEO_SALIDA = 10
REINTENTOS_BOOTSTRAP = 4
ESPERA_SALIDA_S = 0.05
ESPERA_BOOTSTRAP_S = 0.05
TIMEOUT_SALUD_S = 1.5
QUIETO_S = 2.0   # sin ninguna petición, antes de relevar un gestor
PASO_QUIETO_S = 0.2
RECHAZADA = 77   # su código de salida cuando no abre una orden
VIDA_RESPALDO_S = 7 * 24 * 3600   # lo que dura la vuelta atrás de una reparación

NOMBRE_APP = rutas.ACCESO_NOMBRE_APP
BUNDLE_ID = rutas.ACCESO_BUNDLE_ID
EJECUTABLE = rutas.ACCESO_EJECUTABLE

# Identidad heredada solo para migración automática (no es el nombre vigente).
_APP_HEREDADA = rutas.ACCESO_APP_ANTERIOR
_EJECUTABLE_HEREDADO = rutas.ACCESO_EJECUTABLE_ANTERIOR
_IDENTIFICADORES = tuple(filter(None, (BUNDLE_ID, rutas.ACCESO_BUNDLE_ID_ANTERIOR)))

# LaunchAgents gestionables en la migración; el índice de proyectos nunca se toca.
_PREFIJOS_AGENTES = tuple(f"{e}." for e in (rutas.ETIQUETA_HEREDADA, *identidad.anteriores("etiquetas_ajenas"),
                                            rutas.ETIQUETA) if e)
_AGENTES_EXENTOS = frozenset(filter(None, (identidad.anterior("agente_indice"),)))

_PLANTILLAS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "plantillas")
FUENTE_C = os.path.join(_PLANTILLAS, "acceso_almacenamiento.c")
PLANTILLA_PLIST = os.path.join(_PLANTILLAS, "acceso_almacenamiento.plist")

AVISO_PERMISO_VOLUMENES = (
    "macOS pedirá permiso una vez para que «Acceso almacenamiento» pueda acceder a los volúmenes "
    "de almacenamiento. Acepta el diálogo del sistema cuando aparezca o actívalo en Ajustes del "
    "Sistema › Privacidad y seguridad › Archivos y carpetas."
)


class ErrorAuxiliar(RuntimeError):
    """Fallo al crear, migrar o recargar el auxiliar de acceso a volúmenes."""


def ruta_bundle(home: str | None = None) -> str:
    """Ruta del bundle `~/Applications/Acceso almacenamiento.app`."""
    base = os.path.expanduser(home) if home is not None else rutas.H
    return os.path.join(base, "Applications", f"{NOMBRE_APP}.app")


def ruta_ejecutable(home: str | None = None) -> str:
    """Ruta del ejecutable del auxiliar vigente (fuente única en `rutas.acceso`)."""
    return rutas.acceso(home)


def ruta_bundle_heredado(home: str | None = None) -> str | None:
    """Ruta del bundle heredado, únicamente para migrarlo y retirarlo cuando quede sin uso."""
    base = os.path.expanduser(home) if home is not None else rutas.H
    return os.path.join(base, "Applications", _APP_HEREDADA) if _APP_HEREDADA else None


def ruta_ejecutable_heredado(home: str | None = None) -> str | None:
    """Ruta del ejecutable dentro del bundle heredado."""
    return rutas.acceso_anterior(home)


def info_plist_nuevo() -> bytes:
    """`Info.plist` del auxiliar de una Brida sin firma de equipo: se fía de la carpeta desde la que se instala."""
    with open(PLANTILLA_PLIST, "rb") as fh:
        datos = plistlib.load(fh)
    datos |= {"CFBundleIdentifier": BUNDLE_ID, "BridaInstalacion": rutas.BACKEND, "BridaHuella": _huella_fuente()}
    if not os.path.realpath(sys.executable).startswith(os.path.dirname(rutas.BACKEND) + "/python/bin/"):
        datos["BridaPython"] = os.path.dirname(os.path.realpath(sys.executable))
    return plistlib.dumps(datos, fmt=plistlib.FMT_XML)


def _huella_fuente() -> str:
    with open(FUENTE_C, "rb") as fh:
        return hashlib.sha256(fh.read()).hexdigest()


def por_renovar(home: str | None = None) -> str | None:
    """Por qué conviene renovar el auxiliar instalado: `sin_restringir` si es de los que abrían cualquier programa y
    `desfasado` si no conoce las tareas de esta Brida. No se cambia solo cuando macOS retiraría el permiso de discos, que
    concede a ese programa exacto."""
    if home is None and rutas.aislado():
        return None
    ejecutable = ruta_ejecutable(home)
    if not _bundle_valido(ruta_bundle(home)):
        return None
    if rutas.instalacion_del_acceso(ejecutable) is None:
        return "sin_restringir"
    return "desfasado" if _desfasado(home) else None


def comprobar_apertura() -> bool:
    """¿Abre el auxiliar las tareas de esta Brida? Se le pide la ayuda de una de ellas, que no hace nada.

    Cuando exige la firma de la app, basta un archivo cambiado para que rechace todas, y quien las lanza no ve por qué: las
    descargas se quedarían en la cola y ningún modelo arrancaría. El rechazo se anota y, mientras dure, las tareas corren
    sin él: pierden los discos externos, pero no dejan de funcionar."""
    ejecutable = ruta_ejecutable()
    if rutas.instalacion_del_acceso(ejecutable) != "firma" or rutas.app_contenedora() is None:
        return True
    try:
        codigo = subprocess.run([ejecutable, rutas.orden_propia("modelos-descargas"), "--help"], stdin=subprocess.DEVNULL,
                                capture_output=True, timeout=60).returncode
    except (OSError, subprocess.SubprocessError):
        return not rutas.acceso_rechazado()
    if codigo == RECHAZADA:
        util.guardar_json(rutas.marca_acceso_rechazado(), {"instalacion": rutas.instalacion_de_la_app()})
        return False
    if codigo == 0:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(rutas.marca_acceso_rechazado())
    return True


def aviso_app_alterada() -> str:
    from . import idioma
    return f"{idioma.texto('averia_app_alterada_titulo')}: {idioma.texto('averia_acceso_app_alterada')}"


def _desfasado(home: str | None) -> bool:
    ejecutable = ruta_ejecutable(home)
    return rutas.instalacion_del_acceso(ejecutable) is not None and rutas.acceso_admite_esta_brida(ejecutable) \
        and rutas.dato_del_acceso(ejecutable, "BridaHuella") != _huella_fuente()


def _requisito(app_dir: str) -> str | None:
    """Con qué reconoce macOS a un programa: si no cambia, el permiso que le dio la persona sigue valiendo."""
    res = subprocess.run(["/usr/bin/codesign", "-d", "-r-", app_dir], capture_output=True, text=True, timeout=60)
    linea = next((x for x in res.stdout.splitlines() if x.startswith("designated => ")), None)
    return linea if res.returncode == 0 and linea and "cdhash" not in linea else None


def _conserva_el_permiso(app_dir: str) -> bool:
    return os.path.isdir(_incluido()) and _firmado_por_equipo(_incluido()) and \
        (requisito := _requisito(app_dir)) is not None and requisito == _requisito(_incluido())


def _sin_brida(home: str) -> bool:
    """¿Se fía de una carpeta que ya no existe? Entonces no abre nada y hay que volver a instalarlo."""
    instalacion = rutas.instalacion_del_acceso(ruta_ejecutable(home))
    return instalacion not in (None, "firma") and not os.path.isdir(instalacion)


def _bundle_valido(app_dir: str) -> bool:
    """True si `app_dir` contiene el `Info.plist` vigente y su ejecutable con permiso `+x`."""
    info_path = os.path.join(app_dir, "Contents", "Info.plist")
    bin_path = os.path.join(app_dir, "Contents", "MacOS", EJECUTABLE)
    if not (rutas.es_archivo_acotado(info_path) == rutas.SI and rutas.es_archivo_acotado(bin_path) == rutas.SI
            and rutas.permiso_ruta(bin_path, os.X_OK, archivo=True) == rutas.SI):
        return False
    try:
        with open(info_path, "rb") as fh:
            info = plistlib.load(fh)
    except (OSError, ValueError, plistlib.InvalidFileException):
        return False
    return (
        isinstance(info, dict)
        and info.get("CFBundleIdentifier") in _IDENTIFICADORES
        and info.get("CFBundleName") == NOMBRE_APP
        and info.get("CFBundleExecutable") == EJECUTABLE
    )


def _incluido() -> str:
    """El auxiliar que viaja en la app, ya montado."""
    return rutas.herramienta_app(f"{NOMBRE_APP}.app")


def _firmado_por_equipo(app_dir: str) -> bool:
    """Con la firma de equipo de Brida, el permiso concedido vale también para las versiones siguientes."""
    res = subprocess.run(["/usr/bin/codesign", "-dv", app_dir], capture_output=True, text=True, timeout=60)
    equipo = re.search(r"^TeamIdentifier=(\S+)$", res.stderr, re.M)
    return res.returncode == 0 and equipo is not None


def _compilar_por_defecto(fuente_c: str, destino_bin: str) -> None:
    """Pone en `destino_bin` el ejecutable que trae la app; desde el repositorio, lo compila."""
    incluido = os.path.join(_incluido(), "Contents", "MacOS", EJECUTABLE)
    if os.path.isfile(incluido):
        shutil.copyfile(incluido, destino_bin)
        return
    if not os.path.isfile(fuente_c):
        raise ErrorAuxiliar(f"falta el fuente del auxiliar: {fuente_c}")
    if not rutas.herramientas_desarrollo():
        raise ErrorAuxiliar("esta copia de Brida no trae «Acceso almacenamiento» y el Mac no tiene las herramientas de "
                            "desarrollo de Apple para compilarlo; vuelve a instalar Brida")
    res = subprocess.run(
        ["/usr/bin/cc", "-O2", "-Wall", "-Wextra", "-framework", "CoreFoundation", "-framework", "Security",
         "-o", destino_bin, fuente_c],
        capture_output=True,
        text=True,
        timeout=60,
    )
    if res.returncode != 0:
        detalle = (res.stderr or res.stdout).strip()
        raise ErrorAuxiliar(f"no se pudo compilar «Acceso almacenamiento»: {detalle or f'código {res.returncode}'}")


def _firmar_por_defecto(app_dir: str) -> None:
    # Con el entorno endurecido, nadie le carga una biblioteca con `DYLD_INSERT_LIBRARIES` para usar su permiso.
    res = subprocess.run(
        ["/usr/bin/codesign", "--force", "--options", "runtime", "-s", "-", app_dir],
        capture_output=True,
        text=True,
        timeout=60,
    )
    if res.returncode != 0:
        detalle = (res.stderr or res.stdout).strip()
        raise ErrorAuxiliar(f"no se pudo firmar «Acceso almacenamiento»: {detalle or f'código {res.returncode}'}")


def _publicar_bundle(origen_tmp: str, destino_app: str) -> None:
    """Publica `origen_tmp` en `destino_app` sin dejar un bundle a medias ante fallo."""
    respaldo = None
    padre = os.path.dirname(destino_app)
    if os.path.lexists(destino_app):
        respaldo = tempfile.mkdtemp(prefix=".acceso-respaldo-", dir=padre)
        os.rmdir(respaldo)
        os.replace(destino_app, respaldo)
    try:
        os.replace(origen_tmp, destino_app)
    except OSError as exc:
        if respaldo and os.path.lexists(respaldo) and not os.path.lexists(destino_app):
            os.replace(respaldo, destino_app)
        raise ErrorAuxiliar(f"no se pudo instalar «Acceso almacenamiento» en {destino_app}: {exc}") from exc
    if respaldo and os.path.exists(respaldo):
        shutil.rmtree(respaldo, ignore_errors=True)


def crear_desde_cero(
    destino_app: str,
    *,
    compilar: Callable[[str, str], None] | None = None,
    firmar: Callable[[str], None] | None = None,
) -> str:
    """Instala «Acceso almacenamiento.app»: el de la app tal cual si lleva la firma de equipo; si no, uno propio de esta
    carpeta, firmado en este Mac."""
    padre = os.path.dirname(os.path.abspath(destino_app))
    os.makedirs(padre, mode=0o755, exist_ok=True)
    tmp_dir = tempfile.mkdtemp(prefix=".acceso-crear-", dir=padre)
    try:
        app_tmp = os.path.join(tmp_dir, f"{NOMBRE_APP}.app")
        if os.path.isdir(_incluido()) and _firmado_por_equipo(_incluido()):
            shutil.copytree(_incluido(), app_tmp, symlinks=True)
            cuarentena.quitar_de(app_tmp)
            _publicar_bundle(app_tmp, destino_app)
            return destino_app
        macos_dir = os.path.join(app_tmp, "Contents", "MacOS")
        os.makedirs(macos_dir, mode=0o755)
        bin_tmp = os.path.join(macos_dir, EJECUTABLE)
        (compilar or _compilar_por_defecto)(FUENTE_C, bin_tmp)
        if not os.path.isfile(bin_tmp):
            raise ErrorAuxiliar("el compilador no produjo el ejecutable de «Acceso almacenamiento»")
        os.chmod(bin_tmp, 0o755)
        with open(os.path.join(app_tmp, "Contents", "Info.plist"), "wb") as fh:
            fh.write(info_plist_nuevo())
        cuarentena.quitar_de(app_tmp)   # el ejecutable sale de Brida, que puede llevarla si la bajó un navegador
        (firmar or _firmar_por_defecto)(app_tmp)
        _publicar_bundle(app_tmp, destino_app)
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)
    return destino_app


def _respaldo(home: str) -> str:
    return os.path.join(home, "Applications", f".{NOMBRE_APP} anterior.app")


def renovar(home: str | None = None) -> None:
    """Cambia un auxiliar que abría cualquier programa por el de esta Brida. macOS volverá a pedir el permiso de discos: por
    eso solo se hace cuando la persona lo pide. El anterior se guarda unos días, por si quiere volver a él."""
    base = os.path.expanduser(home) if home is not None else rutas.H
    app, respaldo = ruta_bundle(base), _respaldo(base)
    shutil.rmtree(respaldo, ignore_errors=True)
    os.replace(app, respaldo)
    os.utime(respaldo)
    try:
        crear_desde_cero(app)
    except (ErrorAuxiliar, OSError, subprocess.SubprocessError):
        if not os.path.lexists(app):
            os.replace(respaldo, app)
        raise


def restaurar(home: str | None = None) -> None:
    """Vuelve al auxiliar que había antes de `renovar`."""
    base = os.path.expanduser(home) if home is not None else rutas.H
    if not os.path.isdir(_respaldo(base)):
        raise ErrorAuxiliar(f"ya no se guarda el «{NOMBRE_APP}» anterior")
    _publicar_bundle(_respaldo(base), ruta_bundle(base))


def _olvidar_respaldo(home: str) -> None:
    respaldo = _respaldo(home)
    with contextlib.suppress(OSError):
        # reloj: sin saber su edad no se borra
        if time.time() - os.stat(respaldo).st_mtime > VIDA_RESPALDO_S:
            shutil.rmtree(respaldo, ignore_errors=True)


def _es_ruta_heredada(arg: object, ruta_vieja: str | None) -> bool:
    if not isinstance(arg, str) or ruta_vieja is None:
        return False
    sufijo = f"/{_APP_HEREDADA}/Contents/MacOS/{_EJECUTABLE_HEREDADO}"
    return arg == ruta_vieja or arg.endswith(sufijo)


def _escribir_atomico_bytes(ruta: str, datos: bytes) -> None:
    padre = os.path.dirname(os.path.abspath(ruta))
    os.makedirs(padre, exist_ok=True)
    fd, temporal = tempfile.mkstemp(prefix=".plist-migrar-", dir=padre)
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(datos)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(temporal, ruta)
    except OSError:
        if os.path.exists(temporal):
            os.unlink(temporal)
        raise


def _launchctl_por_defecto(args: list[str]) -> subprocess.CompletedProcess:
    return subprocess.run(["launchctl", *args], capture_output=True, text=True, timeout=15)


def _puerto_modelo_de_plist(etiqueta: str, datos: dict) -> int | None:
    """Puerto del servidor de modelo declarado en el plist, o None si no es un servicio de modelo."""
    args = datos.get("ProgramArguments")
    if not isinstance(args, list):
        return None
    es_modelo = (
        etiqueta.startswith((f"{rutas.ETIQUETA}.modelo.", rutas.etiqueta_heredada("modelo.") or f"{rutas.ETIQUETA}.modelo."))
        or any(isinstance(a, str) and os.path.basename(a) == "mcode-servidor" for a in args)
    )
    if not es_modelo:
        return None
    for idx, arg in enumerate(args):
        if arg == "--puerto" and idx + 1 < len(args):
            try:
                puerto = int(args[idx + 1])
                return puerto if 1 <= puerto <= 65535 else None
            except (TypeError, ValueError):
                return None
    return None


def puerto_en_uso(puerto: int, *, sesiones: bool = True) -> bool:
    """True si el servidor de ese puerto está atendiendo a alguien o no se puede confirmar que descanse.

    Sigue exactamente la regla conservadora de `modelos-servicios._en_uso`: puerto cerrado o
    `/health` con `en_vuelo == 0` y `kv.activas == 0` → ocioso; cualquier otro caso → ocupado. El gestor
    publica además las `sesiones` abiertas de las herramientas, que también cuentan como uso; con `sesiones=False` solo
    cuentan las peticiones en curso.
    """
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{puerto}/health", timeout=TIMEOUT_SALUD_S) as resp:
            info = json.load(resp)
    except urllib.error.HTTPError:
        return True
    except urllib.error.URLError as exc:
        if isinstance(exc.reason, ConnectionRefusedError):
            return False
        return True
    except (OSError, ValueError):
        return True
    if not isinstance(info, dict):
        return True
    try:
        en_vuelo = int(info.get("en_vuelo"))
        activas = int((info.get("kv") or {}).get("activas"))
        abiertas = int(info.get("sesiones") or 0) if sesiones else 0
    except (TypeError, ValueError, AttributeError):
        return True
    return not (en_vuelo == 0 and activas == 0 and abiertas == 0)


def respondiendo(puerto: int | None) -> bool:
    """Si relevar ahora al gestor de ese puerto, o a quien le reenvía peticiones, cortaría a alguien.

    Una herramienta abierta que no pide nada no cuenta: su petición siguiente llega al nuevo. Un agente las encadena y deja
    instantes libres entre dos, así que hace falta un momento entero sin ninguna."""
    if puerto is None:
        return False
    limite = time.monotonic() + QUIETO_S
    while not puerto_en_uso(puerto, sesiones=False):
        if time.monotonic() >= limite or not procesos.escucha(puerto):
            return False
        time.sleep(PASO_QUIETO_S)
    return True


def _servicio_en_uso(etiqueta: str, datos: dict) -> bool:
    """True si el agente es un modelo con trabajo en curso o cuyo descanso no se puede confirmar."""
    puerto = _puerto_modelo_de_plist(etiqueta, datos)
    return puerto is not None and puerto_en_uso(puerto)


def _bootstrap_con_reintentos(
    ejecutar_launchctl: Callable[[list[str]], subprocess.CompletedProcess],
    uid: int,
    ruta_plist: str,
    esperar: Callable[[float], None],
) -> subprocess.CompletedProcess | None:
    """Llama a `launchctl bootstrap` con reintentos acotados en códigos transitorios 5 y 37."""
    ultimo = None
    for intento in range(REINTENTOS_BOOTSTRAP):
        ultimo = ejecutar_launchctl(["bootstrap", f"gui/{uid}", ruta_plist])
        if ultimo.returncode == 0 or ultimo.returncode not in (5, 37):
            return ultimo
        if intento + 1 < REINTENTOS_BOOTSTRAP:
            esperar(ESPERA_BOOTSTRAP_S)
    return ultimo


def _recargar_agente(
    etiqueta: str,
    ruta_plist: str,
    uid: int,
    ejecutar_launchctl: Callable[[list[str]], subprocess.CompletedProcess],
    *,
    esperar: Callable[[float], None] = time.sleep,
) -> tuple[bool, str, bool, bool]:
    """Recarga un LaunchAgent ya reescrito conservando su estado previo.

    Devuelve `(ok, detalle, recargado, descargado)`:
    - Si tiene parada deliberada o no estaba cargado (`print` rc != 0): no hace `bootout` ni
      `bootstrap` (el plist queda actualizado en disco sin revivir el servicio).
    - Si estaba cargado: ejecuta `bootout`, sondea `print` hasta confirmar salida, reintenta
      `bootstrap` en códigos transitorios 5/37 y confirma con `print`.
    - `descargado` indica si `bootout` llegó a sacar el servicio de `launchd`, para que el
      rollback solo recargue cuando corresponde.
    """
    if rutas.hay_parada_deliberada(etiqueta):
        return True, "", False, False
    objetivo = f"gui/{uid}/{etiqueta}"
    try:
        consulta = ejecutar_launchctl(["print", objetivo])
    except (OSError, subprocess.SubprocessError) as exc:
        return False, f"no se pudo consultar {etiqueta}: {exc}", False, False
    if consulta.returncode != 0:
        return True, "", False, False

    try:
        baja = ejecutar_launchctl(["bootout", objetivo])
    except (OSError, subprocess.SubprocessError) as exc:
        return False, f"no se pudo descargar {etiqueta}: {exc}", False, False

    salio = False
    for intento in range(MAX_SONDEO_SALIDA):
        try:
            estado_post = ejecutar_launchctl(["print", objetivo])
        except (OSError, subprocess.SubprocessError) as exc:
            return False, f"no se pudo comprobar la salida de {etiqueta}: {exc}", False, baja.returncode == 0
        if estado_post.returncode != 0:
            salio = True
            break
        if intento + 1 < MAX_SONDEO_SALIDA:
            esperar(ESPERA_SALIDA_S)

    if not salio:
        if baja.returncode != 0:
            detalle = (baja.stderr or baja.stdout or "").strip()
            return False, f"bootout falló en {etiqueta} (código {baja.returncode}{': ' + detalle if detalle else ''})", False, False
        return False, f"el servicio {etiqueta} sigue cargado después del bootout", False, False

    try:
        alta = _bootstrap_con_reintentos(ejecutar_launchctl, uid, ruta_plist, esperar)
    except (OSError, subprocess.SubprocessError) as exc:
        return False, f"no se pudo cargar {etiqueta}: {exc}", False, True
    if alta is None or alta.returncode != 0:
        codigo = alta.returncode if alta is not None else -1
        detalle = ((alta.stderr or alta.stdout) if alta is not None else "").strip()
        return False, f"bootstrap falló en {etiqueta} (código {codigo}{': ' + detalle if detalle else ''})", False, True
    try:
        verif = ejecutar_launchctl(["print", objetivo])
    except (OSError, subprocess.SubprocessError) as exc:
        return False, f"no se pudo confirmar la carga de {etiqueta}: {exc}", False, True
    if verif.returncode != 0:
        return False, f"bootstrap aceptado en {etiqueta} pero launchctl print no confirma la carga", False, True
    return True, "", True, True


def _referencias_heredadas(launchagents_dir: str, ruta_vieja: str) -> list[str]:
    """Etiquetas o archivos de `launchagents_dir` que aún referencian el auxiliar heredado (fallo cerrado)."""
    en_uso_por: list[str] = []
    if not os.path.isdir(launchagents_dir):
        return en_uso_por
    for nombre in sorted(os.listdir(launchagents_dir)):
        if not nombre.endswith(".plist"):
            continue
        ruta_plist = os.path.join(launchagents_dir, nombre)
        if os.path.islink(ruta_plist) or not os.path.isfile(ruta_plist):
            continue
        try:
            with open(ruta_plist, "rb") as fh:
                datos = plistlib.loads(fh.read())
        except (OSError, ValueError, plistlib.InvalidFileException):
            en_uso_por.append(nombre)   # fallo cerrado: un plist ilegible puede seguir usándolo
            continue
        if not isinstance(datos, dict):
            continue
        args = datos.get("ProgramArguments")
        if isinstance(args, list) and any(_es_ruta_heredada(a, ruta_vieja) for a in args):
            en_uso_por.append(str(datos.get("Label") or nombre[:-6]))
    return en_uso_por


def migrar_launchagents(
    launchagents_dir: str,
    ruta_vieja: str,
    ruta_nueva: str,
    *,
    ejecutar_launchctl: Callable[[list[str]], subprocess.CompletedProcess] | None = None,
    uid: int | None = None,
    excluir_prefijos: tuple[str, ...] = (),
    esta_ocupado: Callable[[str, dict], bool] | None = None,
    esperar: Callable[[float], None] = time.sleep,
) -> dict:
    """Reescribe los ProgramArguments de los agentes gestionados (heredados y propios) que apunten al
    auxiliar heredado y los recarga conservando su estado previo.

    Nunca toca el agente de índice de proyectos ni hace `bootout` de un modelo ocupado (lo pospone
    para la siguiente pasada). Los agentes parados o con parada deliberada se actualizan en disco
    sin arrancar ni cargar. Restaura el plist si la recarga falla.
    """
    lctl = ejecutar_launchctl or _launchctl_por_defecto
    comprobar_ocupado = _servicio_en_uso if esta_ocupado is None else esta_ocupado
    uid_efectivo = os.getuid() if uid is None else uid
    migrados: list[str] = []
    recargados: list[str] = []
    omitidos: list[str] = []
    pospuestos: list[str] = []
    errores: list[str] = []

    if not os.path.isdir(launchagents_dir):
        return {
            "migrados": migrados,
            "recargados": recargados,
            "omitidos": omitidos,
            "pospuestos": pospuestos,
            "errores": errores,
            "en_uso_por": [],
        }

    for nombre in sorted(os.listdir(launchagents_dir)):
        if not nombre.endswith(".plist"):
            continue
        ruta_plist = os.path.join(launchagents_dir, nombre)
        if os.path.islink(ruta_plist) or not os.path.isfile(ruta_plist):
            continue
        etiqueta_archivo = nombre[:-6]
        if etiqueta_archivo in _AGENTES_EXENTOS:
            omitidos.append(etiqueta_archivo)
            continue
        try:
            with open(ruta_plist, "rb") as fh:
                anterior = fh.read()
            datos = plistlib.loads(anterior)
        except (OSError, ValueError, plistlib.InvalidFileException) as exc:
            errores.append(f"{nombre}: no se pudo leer ({exc})")
            continue
        if not isinstance(datos, dict):
            continue
        etiqueta = str(datos.get("Label") or etiqueta_archivo)
        if etiqueta in _AGENTES_EXENTOS:
            omitidos.append(etiqueta)
            continue
        if excluir_prefijos and etiqueta.startswith(excluir_prefijos):
            omitidos.append(etiqueta)
            continue
        if not etiqueta.startswith(_PREFIJOS_AGENTES):
            continue
        args = datos.get("ProgramArguments")
        if not isinstance(args, list) or not any(_es_ruta_heredada(a, ruta_vieja) for a in args):
            continue
        if comprobar_ocupado(etiqueta, datos):
            pospuestos.append(etiqueta)
            continue
        nuevos_args = [ruta_nueva if _es_ruta_heredada(a, ruta_vieja) else a for a in args]
        datos["ProgramArguments"] = nuevos_args
        nuevo_bytes = plistlib.dumps(datos, fmt=plistlib.FMT_XML)
        try:
            with rutas.cerrojo_servicio(etiqueta):
                # Segunda comprobación dentro del cerrojo: entre la comprobación inicial y la toma
                # del cerrojo puede llegar una petición; así nada ocupa el servicio sin que lo
                # veamos antes del bootout.
                if comprobar_ocupado(etiqueta, datos):
                    pospuestos.append(etiqueta)
                    continue
                try:
                    _escribir_atomico_bytes(ruta_plist, nuevo_bytes)
                except OSError as exc:
                    errores.append(f"{etiqueta}: no se pudo escribir el plist ({exc})")
                    continue
                ok, detalle, recargado, descargado = _recargar_agente(
                    etiqueta, ruta_plist, uid_efectivo, lctl, esperar=esperar
                )
                if ok:
                    migrados.append(etiqueta)
                    if recargado:
                        recargados.append(etiqueta)
                else:
                    # Rollback atómico del plist; solo recarga si `bootout` llegó a sacar el agente.
                    try:
                        _escribir_atomico_bytes(ruta_plist, anterior)
                        if descargado:
                            _bootstrap_con_reintentos(lctl, uid_efectivo, ruta_plist, esperar)
                    except (OSError, subprocess.SubprocessError) as exc_rb:
                        detalle = f"{detalle}; además falló la restauración ({exc_rb})"
                    errores.append(f"{etiqueta}: {detalle}")
        except rutas.ServicioEnCurso:
            pospuestos.append(etiqueta)
            continue

    en_uso_por = _referencias_heredadas(launchagents_dir, ruta_vieja)
    return {
        "migrados": migrados,
        "recargados": recargados,
        "omitidos": omitidos,
        "pospuestos": pospuestos,
        "errores": errores,
        "en_uso_por": en_uso_por,
    }


def retirar_heredado_si_sin_uso(
    *,
    home: str | None = None,
    launchagents_dir: str | None = None,
) -> bool:
    """Retira el bundle heredado solo cuando el nuevo es válido y ningún LaunchAgent lo referencia."""
    if rutas.aislado() and home is None:
        raise ErrorAuxiliar("en modo aislado se debe pasar un `home` temporal; nunca se toca el HOME real")
    base_home = os.path.abspath(os.path.expanduser(home)) if home is not None else rutas.H
    la_dir = launchagents_dir if launchagents_dir is not None else os.path.join(base_home, "Library", "LaunchAgents")
    nuevo_app = ruta_bundle(base_home)
    viejo_app = ruta_bundle_heredado(base_home)
    ruta_vieja = ruta_ejecutable_heredado(base_home)
    if not viejo_app or not os.path.exists(viejo_app) or not _bundle_valido(nuevo_app):
        return False
    if _referencias_heredadas(la_dir, ruta_vieja):
        return False
    shutil.rmtree(viejo_app)
    return True


def asegurar_auxiliar(
    *,
    home: str | None = None,
    launchagents_dir: str | None = None,
    compilar: Callable[[str, str], None] | None = None,
    firmar: Callable[[str], None] | None = None,
    ejecutar_launchctl: Callable[[list[str]], subprocess.CompletedProcess] | None = None,
    uid: int | None = None,
    excluir_prefijos: tuple[str, ...] = (),
    esta_ocupado: Callable[[str, dict], bool] | None = None,
    esperar: Callable[[float], None] = time.sleep,
) -> dict:
    """Asegura de forma idempotente que «Acceso almacenamiento.app» está instalado y migrado.

    - Si existe el auxiliar heredado y no el nuevo: instala el nuevo, migra/recarga los
      LaunchAgents de Brida (sin tocar `_AGENTES_EXENTOS`, sin tumbar modelos
      ocupados ni arrancar servicios parados) y retira el heredado solo si ningún
      LaunchAgent lo sigue usando ni hubo errores ni agentes pospuestos.
    - Si ya existe el nuevo: lo conserva tal cual, aunque sea anterior y abra cualquier programa, porque cambiarlo
      obliga a conceder otra vez el permiso (lo renueva la persona desde Avisos); solo se cambia si el nuevo conserva ese
      permiso o si la Brida que lo instaló ya no está. Verifica que no queden LaunchAgents apuntando al heredado y
      retira el heredado solo si ya no tiene referencias.
    - Si no existe ninguno: lo compila y firma desde cero.
    """
    if rutas.aislado() and home is None:
        raise ErrorAuxiliar("en modo aislado se debe pasar un `home` temporal; nunca se toca el HOME real")
    base_home = os.path.abspath(os.path.expanduser(home)) if home is not None else rutas.H
    la_dir = launchagents_dir if launchagents_dir is not None else os.path.join(base_home, "Library", "LaunchAgents")

    nuevo_app = ruta_bundle(base_home)
    viejo_app = ruta_bundle_heredado(base_home)
    ruta_nueva = ruta_ejecutable(base_home)
    ruta_vieja = ruta_ejecutable_heredado(base_home)

    if _bundle_valido(nuevo_app) and _desfasado(base_home) and _conserva_el_permiso(nuevo_app):
        accion = "actualizado"
        crear_desde_cero(nuevo_app)
    elif _bundle_valido(nuevo_app) and not _sin_brida(base_home):
        accion = "ya_existente"
    else:
        accion = "renovado" if _bundle_valido(nuevo_app) else "migrado" if viejo_app and os.path.isdir(viejo_app) else "creado"
        crear_desde_cero(nuevo_app, compilar=compilar, firmar=firmar)

    agentes = migrar_launchagents(
        la_dir,
        ruta_vieja,
        ruta_nueva,
        ejecutar_launchctl=ejecutar_launchctl,
        uid=uid,
        excluir_prefijos=excluir_prefijos,
        esta_ocupado=esta_ocupado,
        esperar=esperar,
    )

    _olvidar_respaldo(base_home)
    viejo_retirado = False
    if not agentes["errores"] and not agentes["pospuestos"]:
        viejo_retirado = retirar_heredado_si_sin_uso(home=base_home, launchagents_dir=la_dir)

    aviso_permiso = AVISO_PERMISO_VOLUMENES if accion not in ("ya_existente", "actualizado") else None
    estado = "ok" if not agentes["errores"] else "parcial"
    return {
        "estado": estado,
        "accion": accion,
        "ruta_app": nuevo_app,
        # El de otra Brida no abre las órdenes de esta: sin él, las tareas usan los permisos de quien las lanza.
        "ejecutable": ruta_nueva if rutas.acceso_admite_esta_brida(ruta_nueva) else "",
        "bundle_id": BUNDLE_ID,
        "nombre_app": NOMBRE_APP,
        "viejo_retirado": viejo_retirado,
        "agentes": agentes,
        "aviso_permiso": aviso_permiso,
        "error": "; ".join(agentes["errores"]) if agentes["errores"] else None,
    }


def diagnosticar_permiso(
    volumen: str | None = None,
    *,
    home: str | None = None,
    sonda: Callable[[str], str] | None = None,
) -> dict:
    """Diagnóstico de solo lectura del auxiliar y su permiso de acceso al volumen de almacenamiento."""
    nuevo_app = ruta_bundle(home)
    heredado = ruta_ejecutable_heredado(home)
    heredado_util = heredado is not None and rutas.permiso_ruta(heredado, os.X_OK, archivo=True) == rutas.SI
    if not _bundle_valido(nuevo_app) and not heredado_util:
        return {
            "ok": False,
            "codigo": "falta_auxiliar",
            "mensaje": (
                f"Falta «{NOMBRE_APP}.app» ({BUNDLE_ID}) en ~/Applications. "
                "Vuelve a ejecutar la puesta en marcha o los servicios de Brida para crearlo."
            ),
        }
    if volumen:
        comprobar = sonda or rutas.sonda_lectura
        try:
            res = comprobar(volumen)
        except PermissionError:
            return {"ok": False, "codigo": "permiso_volumenes", "mensaje": AVISO_PERMISO_VOLUMENES}
        except OSError as exc:
            if exc.errno in (errno.EPERM, errno.EACCES):
                return {"ok": False, "codigo": "permiso_volumenes", "mensaje": AVISO_PERMISO_VOLUMENES}
            return {"ok": True, "codigo": None, "mensaje": None}
        if res == rutas.NO and os.path.isdir(volumen):
            return {"ok": False, "codigo": "permiso_volumenes", "mensaje": AVISO_PERMISO_VOLUMENES}
    return {"ok": True, "codigo": None, "mensaje": None}
