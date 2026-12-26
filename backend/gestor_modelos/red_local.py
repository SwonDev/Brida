"""La puerta por la que otros equipos de la red local usan los modelos de este Mac. De fábrica, cerrada.

Es la API unificada en un proceso y un puerto aparte (`unificada --red`), así que vale para cualquier motor: los gestores y los
motores siguen escuchando solo en este Mac, y la API local no cambia al abrir ni al cerrar. Cerrar es parar ese proceso.

- La abre solo la persona. La primera vez se le explica qué supone (`aviso`) y nada se abre hasta que lo acepta.
- Pide siempre una clave, nueva en cada apertura: cerrar deja sin acceso a quien la tenía. Vive en un archivo que solo lee esta
  cuenta, viaja al proceso por su entorno y la enseña `clave`; no sale en `estado`, en los registros ni en lo que ve el
  Asistente.
- Una orden cortada a medias puede dejar una puerta sin apuntar. Por eso abrir, cerrar y reponer miran los procesos, y no solo
  lo apuntado: ninguna sigue atendiendo sin que se sepa.
- Sigue abierta hasta que se cierra, también al reiniciar el Mac: el vigilante la repone (`mantener`). Tras actualizar Brida
  la releva por la de esta versión, en el mismo puerto y con la misma clave, cuando no está respondiendo a nadie.
"""
from __future__ import annotations

import contextlib
import os
import re
import secrets
import signal
import socket
import subprocess
import time

from . import acceso_almacenamiento, acceso_local, idioma, operaciones, puertos_gestores, puertos_prueba, rutas, \
    unificada_control as uc, util
from .tabla_procesos import salida_ps

VERSION_CONTRATO = 1
PUERTOS = (8929, 8928, 8927)   # los últimos de los de la API: la local empieza por los primeros
GESTOR = "mcode"
ESPERA_CIERRE_S = 5.0
ESPERA_PUERTO_S = 2.0
_PUERTA = re.compile(r"\s*(\d+)\s+(\d+)\s.*/unificada --red --puerto (\d+)(?:\s|$)")


def _archivo() -> str:
    return rutas.estado("red-local.json")


def _archivo_clave() -> str:
    return rutas.estado("red-local.token")


def _log() -> str:
    return os.path.join(uc._carpeta_logs(), "red-local.log")


def _nombre() -> str:
    """El nombre con el que los demás equipos encuentran este Mac, como `mi-mac.local`; vacío si no se sabe."""
    try:
        salida = subprocess.run(["/usr/sbin/scutil", "--get", "LocalHostName"], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return ""
    nombre = salida.stdout.strip()
    return f"{nombre}.local" if salida.returncode == 0 and nombre else ""


def _direccion() -> str | None:
    """La dirección de este Mac en su red local, o None si no está en ninguna. No se envía nada."""
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        try:
            s.connect(("198.51.100.1", 9))   # reservada para ejemplos: solo sirve para que el sistema elija la salida
            direccion = s.getsockname()[0]
        except OSError:
            return None
    return direccion if acceso_local.es_privada(direccion) and not direccion.startswith("127.") else None


def _leer() -> dict:
    datos = util.leer_json(_archivo(), {})
    return datos if isinstance(datos, dict) else {}


def _guardar(**cambios) -> None:
    util.guardar_json(_archivo(), {**_leer(), **cambios}, 0o600)


def clave() -> str | None:
    try:
        with open(_archivo_clave(), encoding="ascii") as f:
            return f.read(200) or None
    except (OSError, ValueError):
        return None


def _borrar_clave() -> None:
    with contextlib.suppress(FileNotFoundError):
        os.unlink(_archivo_clave())


def _clave_nueva() -> None:
    _borrar_clave()
    os.makedirs(os.path.dirname(_archivo_clave()), mode=0o700, exist_ok=True)
    with os.fdopen(os.open(_archivo_clave(), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
        f.write(secrets.token_urlsafe(24))


def _proceso(datos: dict) -> int | None:
    """El proceso de la puerta, si sigue vivo y es el que se abrió."""
    return int(datos["pid"]) if uc._identidad_viva(datos) else None


def _puertas() -> dict[int, int]:
    """`{pid: puerto}` de todas las puertas en marcha de esta cuenta, estén o no apuntadas. En la casa de una prueba, solo las
    de su bloque: las demás son las de verdad de este Mac."""
    puertos = set(PUERTOS)
    if rutas.home_ajeno() or rutas.aislado():
        puertos &= set(puertos_prueba.rango())
    filas = (_PUERTA.match(linea) for linea in salida_ps(["ps", "-axwwo", "pid=,uid=,command="], check=True).splitlines())
    return {int(f[1]): int(f[3]) for f in filas if f and int(f[2]) == os.getuid() and int(f[3]) in puertos}


def _suelta() -> int | None:
    """El puerto de una puerta que atiende sin estar apuntada, si se puede saber."""
    try:
        return next((puerto for pid, puerto in _puertas().items() if uc._escucha_el_proceso(puerto, pid)), None)
    except (OSError, subprocess.SubprocessError):
        return None


def estado() -> dict:
    datos = _leer()
    abierta = datos.get("abierta") is True
    pid = _proceso(datos)
    atiende = pid is not None and uc._escucha_el_proceso(int(datos["puerto"]), pid) is not False
    if pid is None and (suelta := _suelta()):
        datos, abierta, atiende = {**datos, "puerto": suelta}, True, True
    direccion, error = _direccion(), None
    if abierta and not atiende:
        error = {"codigo": "parada", "mensaje": idioma.texto("red_local_parada")}
    elif abierta and direccion is None:
        error = {"codigo": "sin_red", "mensaje": idioma.texto("red_local_sin_red")}
    puerto = datos.get("puerto") if abierta else None
    anfitriones = [a for a in (direccion, _nombre()) if a] if puerto and direccion else []
    return {"version_contrato": VERSION_CONTRATO, "abierta": abierta, "atiende": atiende, "puerto": puerto,
            "direcciones": [f"http://{a}:{puerto}/v1" for a in anfitriones], "desde": datos.get("desde") if abierta else None,
            "aviso": None if datos.get("aviso_visto") else idioma.texto("red_local_aviso"), "error": error}


def _fallo(codigo: str, clave_texto: str, **valores: str) -> dict:
    return {**estado(), "error": {"codigo": codigo, "mensaje": idioma.texto(clave_texto, **valores)}}


def _lanzar(puerto: int) -> bool:
    """Deja la puerta atendiendo en `puerto`, con la clave guardada."""
    argv = [uc._ejecutable(), "--red", "--puerto", str(puerto), "--gestor", GESTOR, "--inactividad", "0"]
    pid = uc._lanzar(argv, _log(), {"UNIFICADA_TOKEN": clave() or "", "UNIFICADA_NOMBRE": _nombre()})
    fin = time.monotonic() + uc.ESPERA_ARRANQUE_S
    while time.monotonic() < fin and uc._vivo(pid):
        if uc._escucha_el_proceso(puerto, pid):
            _guardar(pid=pid, inicio=uc._inicio_proceso(pid), puerto=puerto, instalacion=rutas.instalacion_de_la_app())
            return True
        time.sleep(0.2)
    uc._matar(pid, signal.SIGKILL)
    return False


def _parar(datos: dict, *, menos: int | None = None) -> bool:
    """Para la puerta apuntada y todas las demás, salvo `menos`. ¿Ha quedado alguna, o no se ha podido mirar? False."""
    try:
        puertas = _puertas()
        pids = {*puertas, _proceso(datos)} - {None, menos}
    except (OSError, subprocess.SubprocessError):
        return False
    for senal, plazo in ((signal.SIGTERM, ESPERA_CIERRE_S), (signal.SIGKILL, uc.PLAZO_SIGKILL_S)):
        for pid in pids:
            with contextlib.suppress(ProcessLookupError):
                os.kill(pid, senal)
        pids = {pid for pid in pids if not uc._esperar_muerte(pid, plazo)}
    # Un proceso que está terminando ya no cuenta como vivo, pero aún puede tener el puerto un instante.
    fin = time.monotonic() + ESPERA_PUERTO_S
    while time.monotonic() < fin and any(uc._escucha(puerto) for pid, puerto in puertas.items() if pid != menos):
        time.sleep(0.05)
    return not pids


def _turno():
    return util.cerrojo(_archivo() + ".lock")


def abrir(entendido: bool = False, *, actor: str = "usuario") -> dict:
    """Abre la puerta con una clave nueva. Sin `entendido`, la primera vez solo devuelve el aviso."""
    with _turno():
        datos = _leer()
        if not datos.get("aviso_visto") and not entendido:
            return estado()
        viva = _proceso(datos) if datos.get("abierta") else None
        if not _parar(datos, menos=viva):
            return _fallo("parar", "red_local_no_cierra")
        if viva is not None:
            return estado()
        if not uc._ejecutable_disponible():
            return _fallo("motor", "brida_falta_orden", orden="unificada")
        puerto = next((p for p in PUERTOS if not uc._escucha(p)), None)
        if puerto is None:
            return _fallo("puerto", "red_local_sin_puerto")
        _clave_nueva()
        if not _lanzar(puerto):
            _borrar_clave()
            return _fallo("arranque", "red_local_no_abre")
        _guardar(abierta=True, desde=time.strftime("%F %T"), aviso_visto=True)
        operaciones.registrar_ajuste("red_local", {"abierta": True, "puerto": puerto}, "cerrada", actor=actor)
        return estado()


def cerrar(*, actor: str = "usuario") -> dict:
    """Cierra la puerta y borra su clave. Lo primero es dejar de atender; si no se puede, se dice y sigue constando abierta."""
    with _turno():
        datos = _leer()
        estaba = datos.get("abierta") or _suelta() is not None
        if not _parar(datos):
            return _fallo("parar", "red_local_no_cierra")
        _borrar_clave()
        if estaba:
            _guardar(abierta=False, desde=None, pid=None, inicio=None)
            operaciones.registrar_ajuste("red_local", {"abierta": False}, "abierta", actor=actor)
        return estado()


def _por_relevar(datos: dict) -> bool:
    """La puerta viva es de una Brida anterior y cerrarla ahora no corta a nadie. Todo lo que atiende pasa por el gestor."""
    instalada = rutas.instalacion_de_la_app()
    return instalada is not None and datos.get("instalacion") != instalada and uc._ejecutable_disponible() \
        and clave() is not None and not acceso_almacenamiento.respondiendo(puertos_gestores.puerto(GESTOR))


def mantener() -> bool:
    """Lo llama el vigilante: si la persona la dejó abierta y su proceso ya no está (al reiniciar el Mac) o es el de una Brida
    anterior, la repone con la misma clave. True si la ha repuesto. Las que no están apuntadas las cierra."""
    if _leer().get("abierta") is not True and _suelta() is None:
        return False
    with _turno():
        datos = _leer()
        viva = _proceso(datos) if datos.get("abierta") is True else None
        if viva is not None and _por_relevar(datos):
            viva = None
        if not _parar(datos, menos=viva) or viva is not None:
            return False
        if datos.get("abierta") is not True:
            _borrar_clave()
            return False
        if not clave():
            return False
        # Primero el de siempre: los demás equipos lo llevan escrito.
        puertos = sorted(PUERTOS, key=lambda p: p != datos.get("puerto"))
        puerto = next((p for p in puertos if not uc._escucha(p)), None)
        return puerto is not None and uc._ejecutable_disponible() and _lanzar(puerto)


def despachar(argv: list[str], leer_entrada) -> dict:
    """`red-local estado|cerrar --json` | `red-local abrir --json-stdin` con `{entendido: bool}`: la persona ya leyó el aviso."""
    if argv[1:] == ["estado", "--json"]:
        return estado()
    if argv[1:] == ["cerrar", "--json"]:
        return cerrar()
    if argv[1:] == ["abrir", "--json-stdin"]:
        entendido = leer_entrada().get("entendido", False)
        if not isinstance(entendido, bool):
            raise ValueError("entendido tiene que ser verdadero o falso")
        return abrir(entendido)
    raise ValueError("red-local admite estado|cerrar --json o abrir --json-stdin")
