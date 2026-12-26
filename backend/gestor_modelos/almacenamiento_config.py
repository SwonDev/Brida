"""Resolución de rutas de bibliotecas desde la configuración de Brida.

No contiene valores de ruta por defecto. Sin una configuración legible o un
volumen realmente montado, devuelve ``None`` para que el llamador falle cerrado.

Un volumen solo se acepta si el identificador del volumen que está montado en la ruta
coincide con el guardado en la configuración: otro disco en la misma ruta de montaje se
rechaza (fallo cerrado), igual que hace la aplicación.
"""

from __future__ import annotations

import contextlib
import errno
import ctypes
import ctypes.util
import hashlib
import hmac
import json
import logging
import os
import platform
import pwd
import re
import secrets
import socket
import stat
import struct
import sys
import subprocess
import tempfile
import threading
import time
import unicodedata
import urllib.parse
import uuid as _uuid
from pathlib import Path
from typing import Any


def _ruta_configuracion(home: str | os.PathLike | None = None) -> Path:
    indicada = os.environ.get("BRIDA_ALMACENAMIENTO_CONFIG")
    if indicada:
        return Path(indicada).expanduser()
    base = Path(home).expanduser() if home is not None else Path.home()
    return base / ".config" / "brida" / "almacenamiento.json"


def cargar(home: str | os.PathLike | None = None) -> dict[str, Any]:
    try:
        datos = json.loads(_ruta_configuracion(home).read_text(encoding="utf-8"))
    except (OSError, ValueError, TypeError):
        return {}
    return datos if isinstance(datos, dict) and datos.get("version") == 1 else {}


class _ListaAtributos(ctypes.Structure):
    _fields_ = [
        ("bitmapcount", ctypes.c_ushort),
        ("reserved", ctypes.c_ushort),
        ("commonattr", ctypes.c_uint32),
        ("volattr", ctypes.c_uint32),
        ("dirattr", ctypes.c_uint32),
        ("fileattr", ctypes.c_uint32),
        ("forkattr", ctypes.c_uint32),
    ]


_ATTR_BIT_MAP_COUNT = 5
_ATTR_VOL_INFO = 0x80000000
_ATTR_VOL_NAME = 0x00002000
_ATTR_VOL_UUID = 0x00040000
_SISTEMAS_ARCHIVOS_RED = frozenset({"smbfs", "nfs", "afpfs", "webdav"})
# En SMB y AFP el nombre del recurso no distingue mayúsculas: se comparan decodificados y en minúsculas.
_RED_SIN_CAJA = frozenset({"smbfs", "afpfs"})


class _StatFS(ctypes.Structure):
    """Layout de `struct statfs` de macOS de 64 bits (`sys/mount.h`)."""

    _fields_ = [
        ("f_bsize", ctypes.c_uint32),
        ("f_iosize", ctypes.c_int32),
        ("f_blocks", ctypes.c_uint64),
        ("f_bfree", ctypes.c_uint64),
        ("f_bavail", ctypes.c_uint64),
        ("f_files", ctypes.c_uint64),
        ("f_ffree", ctypes.c_uint64),
        ("f_fsid", ctypes.c_int32 * 2),
        ("f_owner", ctypes.c_uint32),
        ("f_type", ctypes.c_uint32),
        ("f_flags", ctypes.c_uint32),
        ("f_fssubtype", ctypes.c_uint32),
        ("f_fstypename", ctypes.c_char * 16),
        ("f_mntonname", ctypes.c_char * 1024),
        ("f_mntfromname", ctypes.c_char * 1024),
        ("f_flags_ext", ctypes.c_uint32),
        ("f_reserved", ctypes.c_uint32 * 7),
    ]


_TAMANO_STATFS_64 = 2168


def es_apple_silicon() -> bool:
    """Única comprobación de Apple Silicon para arranque y ABI, también bajo Rosetta."""
    if sys.platform != "darwin":
        return False
    try:
        respuesta = subprocess.run(
            ["/usr/sbin/sysctl", "-n", "hw.optional.arm64"],
            capture_output=True, text=True, timeout=2, check=False)
        if respuesta.returncode == 0 and respuesta.stdout.strip() == "1":
            return True
    except (OSError, subprocess.SubprocessError) as error:
        logging.getLogger(__name__).debug(
            "sysctl no está disponible; se usa la arquitectura del proceso: %s", type(error).__name__)
    return platform.machine() == "arm64"


def _resolver_libc() -> tuple[Any, Any, Any]:
    """(statfs, getattrlist, getfsstat) de libc, resueltos una sola vez; ``None`` donde no hay ABI verificable.

    `statfs` y `getfsstat` solo con el layout de 64 bits comprobado para Apple Silicon.
    """
    if sys.platform != "darwin":
        return None, None, None
    try:
        libc = ctypes.CDLL(ctypes.util.find_library("c") or None, use_errno=True)
    except OSError:
        return None, None, None
    statfs = getfsstat = None
    if es_apple_silicon() and ctypes.sizeof(_StatFS) == _TAMANO_STATFS_64:
        statfs = getattr(libc, "statfs", None)
        if statfs is not None:
            statfs.argtypes = [ctypes.c_char_p, ctypes.POINTER(_StatFS)]
            statfs.restype = ctypes.c_int
        getfsstat = getattr(libc, "getfsstat", None)
        if getfsstat is not None:
            getfsstat.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
            getfsstat.restype = ctypes.c_int
    getattrlist = getattr(libc, "getattrlist", None)
    if getattrlist is not None:
        getattrlist.argtypes = [
            ctypes.c_char_p,
            ctypes.POINTER(_ListaAtributos),
            ctypes.c_void_p,
            ctypes.c_size_t,
            ctypes.c_ulong,
        ]
        getattrlist.restype = ctypes.c_int
    return statfs, getattrlist, getfsstat


_STATFS, _GETATTRLIST, _GETFSSTAT = _resolver_libc()


def _leer_statfs(ruta: Path) -> _StatFS | None:
    """Lee `statfs` de macOS, o ``None`` si no hay un ABI de 64 bits verificado o la llamada falla."""
    if _STATFS is None:
        return None
    try:
        datos = _StatFS()
        if _STATFS(os.fsencode(ruta), ctypes.byref(datos)) != 0:
            return None
        return datos
    except (AttributeError, OSError, ctypes.ArgumentError):
        return None


def _texto_statfs(valor: bytes) -> str:
    return os.fsdecode(valor.split(b"\0", 1)[0])


# `MNT_LOCAL` de `sys/mount.h` de macOS: un volumen de red no lo lleva.
MNT_LOCAL = 0x00001000

LOCAL = "local"
RED = "red"
INDETERMINADA = "indeterminada"


def localidad(ruta: str | os.PathLike) -> str:
    """`LOCAL`, `RED` o `INDETERMINADA` según `statfs`, mirando el ancestro existente más cercano.

    Distingue «de red» de «no se pudo comprobar»: sin ABI de `statfs` (otra plataforma) la respuesta es
    `INDETERMINADA`, y quien llama no puede afirmar que la ruta sea de red. Una ruta inexistente se decide
    por su ancestro existente: un `flock` sobre un montaje SMB falla con EOPNOTSUPP aunque la carpeta no
    exista todavía.
    """
    actual = Path(os.path.normpath(os.fspath(ruta)))
    while True:
        datos = _leer_statfs(actual)
        if datos is not None:
            return LOCAL if datos.f_flags & MNT_LOCAL else RED
        if str(actual) == os.sep:
            return INDETERMINADA
        padre = actual.parent
        if padre == actual:
            return INDETERMINADA
        actual = padre


def es_local(ruta: str | os.PathLike) -> bool:
    """`True` solo si la localidad está confirmada como local."""
    return localidad(ruta) == LOCAL


def _host_valido(autoridad: str) -> str | None:
    """Host (con `:puerto` si lo trae) sin credenciales; ``None`` si quedan restos de credenciales."""
    host = autoridad.rsplit("@", 1)[-1]
    if not host or ";" in host or "@" in host:
        return None
    if ":" in host:
        nombre, _, puerto = host.partition(":")
        if not nombre or not puerto.isascii() or not puerto.isdigit() or not 1 <= int(puerto) <= 65535:
            return None
    return host.lower()


def _partes_de_red(tipo: str, origen: str) -> tuple[str, str, str] | None:
    """(tipo, host, recurso con «/» inicial) de un origen de montaje de red, sin credenciales.

    Formas admitidas: `//[usuario[;dominio][:clave]@]host[:puerto]/recurso` (smbfs, afpfs), `host:/ruta` (nfs) y
    `http(s)://host/ruta` (webdav). Las credenciales nunca pasan al resultado: si algo de ellas sobrevive al
    separar la autoridad, o el recurso contiene «@» o «:», se rechaza.
    """
    if not isinstance(tipo, str) or not isinstance(origen, str):
        return None
    tipo_normalizado = tipo.lower()
    if tipo_normalizado not in _SISTEMAS_ARCHIVOS_RED:
        return None
    if origen.startswith("//"):
        fuente = origen[2:]
    elif tipo_normalizado == "webdav" and origen.lower().startswith(("http://", "https://")):
        fuente = origen.split("://", 1)[1]
    elif tipo_normalizado == "nfs" and ":/" in origen and "/" not in origen.split(":/", 1)[0]:
        autoridad, _, ruta = origen.partition(":/")
        fuente = f"{autoridad}/{ruta}"
    else:
        fuente = origen
    autoridad, separador, resto = fuente.partition("/")
    recurso = separador + resto
    if not separador or not autoridad or len(recurso) <= 1:
        return None
    host = _host_valido(autoridad)
    if host is None or "@" in recurso or ":" in recurso:
        return None
    return tipo_normalizado, host, recurso


def _identificador_de_red(tipo: str, origen: str) -> str | None:
    """Identificador `red:<tipo>://<host>/<recurso>`, sin credenciales.

    La forma emitida es estable: conserva literalmente el recurso y sus escapes `%` (es la que guarda la app en
    `almacenamiento.json`). La comparación usa `_clave_de_red`, que sí normaliza.
    """
    partes = _partes_de_red(tipo, origen)
    if partes is None:
        return None
    tipo_normalizado, host, recurso = partes
    return f"red:{tipo_normalizado}://{host}{recurso}"


def _clave_de_red(identificador: str) -> str | None:
    """Forma canónica para comparar: en SMB y AFP, recurso con `%XX` decodificado y en minúsculas."""
    if not isinstance(identificador, str) or not identificador.startswith("red:"):
        return None
    tipo, separador, resto = identificador[4:].partition("://")
    partes = _partes_de_red(tipo, "//" + resto) if separador else None
    if partes is None:
        return None
    tipo_normalizado, host, recurso = partes
    if tipo_normalizado in _RED_SIN_CAJA:
        if re.search(r"%(?![0-9A-Fa-f]{2})", recurso):
            return None
        try:
            recurso = urllib.parse.unquote(recurso, errors="strict")
        except UnicodeDecodeError:
            return None
        if "@" in recurso or ":" in recurso:
            return None
        recurso = recurso.lower()
    return f"red:{tipo_normalizado}://{host}{recurso}"


# --- Tabla de montajes sin tocar ningún volumen (C1) ---
# Con un recurso de red colgado (cable desconectado sin desmontar), cualquier stat, ismount, realpath, statfs o open
# sobre su punto de montaje puede quedarse bloqueado en el núcleo, y un syscall bloqueado no es una excepción. La
# tabla de `getfsstat(MNT_NOWAIT)` se lee de la memoria del núcleo sin preguntar a ningún sistema de archivos; con
# ella se decide si una ruta es local o de red y, si es de red, se sondea el anfitrión por TCP con un plazo corto
# antes de tocar nada. La app (Swift) aplica la misma regla.
_MNT_NOWAIT = 2
_PUERTOS_RED = {"smbfs": 445, "afpfs": 548, "nfs": 2049}
_PLAZO_SONDEO_S = 1.0
_TTL_SONDEO_S = 10.0
_TTL_MONTAJES_S = 1.0
_CACHE_SONDEO: dict[tuple[str, int], tuple[float, bool]] = {}
_CACHE_MONTAJES: list[Any] = [0.0, None]


def _leer_tabla_montajes() -> list[dict[str, str]] | None:
    """`getfsstat(MNT_NOWAIT)`: punto, tipo y origen de cada montaje; ``None`` si no se puede leer."""
    if _GETFSSTAT is None:
        return None
    try:
        for _ in range(3):
            cantidad = _GETFSSTAT(None, 0, _MNT_NOWAIT)
            if cantidad < 0:
                return None
            capacidad = cantidad + 8
            tabla = (_StatFS * capacidad)()
            leidos = _GETFSSTAT(tabla, ctypes.sizeof(tabla), _MNT_NOWAIT)
            if leidos < 0:
                return None
            if leidos < capacidad:
                return [
                    {
                        "punto": _texto_statfs(tabla[i].f_mntonname),
                        "tipo": _texto_statfs(tabla[i].f_fstypename),
                        "origen": _texto_statfs(tabla[i].f_mntfromname),
                    }
                    for i in range(leidos)
                ]
    except (OSError, ctypes.ArgumentError):
        return None
    return None


def montajes() -> list[dict[str, str]]:
    """Montajes del sistema (`punto`, `tipo`, `origen`) sin tocar ninguno. Caché de un segundo."""
    ahora = time.monotonic()
    if _CACHE_MONTAJES[1] is not None and ahora - _CACHE_MONTAJES[0] < _TTL_MONTAJES_S:
        return _CACHE_MONTAJES[1]
    tabla = _leer_tabla_montajes()
    if tabla is None:
        return []
    _CACHE_MONTAJES[:] = [ahora, tabla]
    return tabla


def _comparable(texto: str) -> str:
    """Forma de comparar rutas como lo hace macOS: sin distinguir mayúsculas ni la forma Unicode (NFC/NFD)."""
    return unicodedata.normalize("NFD", texto).casefold()


def contiene(raiz: str, ruta: str) -> bool:
    """¿`ruta` es `raiz` o cuelga de ella? Comparación de texto con la forma de macOS, sin tocar el disco.

    Sustituye a los `os.path.commonpath` sobre rutas crudas: un alias que solo varía en mayúsculas sigue bajo el mismo
    punto de montaje; dos formas Unicode distintas de la misma carpeta tampoco cuentan como dos sitios.
    """
    if not isinstance(raiz, str) or not isinstance(ruta, str) or not raiz.startswith("/") or not ruta.startswith("/"):
        return False
    base, texto = _comparable(os.path.normpath(raiz)), _comparable(os.path.normpath(ruta))
    return texto == base or texto.startswith(base.rstrip("/") + "/")


def montaje_de(ruta: str | os.PathLike, tabla: list[dict[str, str]] | None = None) -> dict[str, str] | None:
    """Montaje que contiene `ruta` por prefijo de texto del punto de montaje (el más largo). No toca la ruta.

    Se compara sin distinguir mayúsculas ni forma Unicode: un alias en minúsculas del volumen de
    datos abre su montaje, y casarlo con «/» haría tocar un recurso de red sin sondearlo."""
    texto = os.path.normpath(os.fspath(ruta))
    if not texto.startswith("/"):
        return None
    texto = _comparable(texto)
    elegido, largo = None, -1
    for montaje, punto in _con_puntos_comparables(montajes() if tabla is None else tabla):
        if texto == punto or punto == "/" or texto.startswith(punto.rstrip("/") + "/"):
            if len(punto) > largo:
                elegido, largo = montaje, len(punto)
    return elegido


_CACHE_COMPARABLES: list[Any] = [None, None]


def _con_puntos_comparables(tabla: list[dict[str, str]]) -> list[tuple[dict[str, str], str]]:
    """(montaje, punto comparable) de la tabla; se calcula una vez por tabla (va en cada tramo de cada ruta)."""
    if _CACHE_COMPARABLES[0] is not tabla:
        _CACHE_COMPARABLES[:] = [tabla, [(m, _comparable(m.get("punto") or "")) for m in tabla]]
    return _CACHE_COMPARABLES[1]


def _destino_sondeo(montaje: dict[str, str]) -> tuple[str, int] | None:
    tipo = (montaje.get("tipo") or "").lower()
    partes = _partes_de_red(tipo, montaje.get("origen") or "")
    if partes is None:
        return None
    host = partes[1]
    nombre, _, puerto = host.partition(":")
    if puerto:
        return nombre, int(puerto)
    if tipo == "webdav":
        return nombre, 80 if (montaje.get("origen") or "").lower().startswith("http://") else 443
    return nombre, _PUERTOS_RED[tipo]


def _responde(host: str, puerto: int, plazo: float = _PLAZO_SONDEO_S) -> bool:
    """Conexión TCP con un plazo absoluto compartido; la resolución del nombre va en un hilo aparte.

    El ``timeout`` del socket y el ``join`` se miden contra el mismo instante de fin, así que DNS + conexión +
    espera del hilo nunca superan `plazo` (una sonda fallida no bloquea al llamante más de un segundo).
    """
    limite = time.monotonic() + plazo
    resultado: list[bool] = []

    def sondear() -> None:
        restante = limite - time.monotonic()
        if restante <= 0:
            return
        try:
            with socket.create_connection((host, puerto), timeout=restante):
                resultado.append(True)
        except OSError:
            resultado.append(False)

    hilo = threading.Thread(target=sondear, name="brida-sondeo-red", daemon=True)
    hilo.start()
    hilo.join(max(0.0, limite - time.monotonic()))
    return bool(resultado and resultado[0])


def ruta_accesible(ruta: str | os.PathLike) -> bool:
    """¿Se puede tocar `ruta` sin riesgo de quedarse colgado?

    Local: sí. De red: solo si su anfitrión responde por TCP en un segundo (caché de 10 s). Sin tabla de montajes
    legible (otra plataforma) no hay forma de saberlo y se considera accesible; sin montaje que la contenga, no.
    """
    if _GETFSSTAT is None:
        return True
    montaje = montaje_de(ruta)
    if montaje is None:
        return False
    if (montaje.get("tipo") or "").lower() not in _SISTEMAS_ARCHIVOS_RED:
        return True
    destino = _destino_sondeo(montaje)
    if destino is None:
        return False
    ahora = time.monotonic()
    guardado = _CACHE_SONDEO.get(destino)
    if guardado is not None and ahora - guardado[0] < _TTL_SONDEO_S:
        return guardado[1]
    vivo = _responde(*destino)
    _CACHE_SONDEO[destino] = (time.monotonic(), vivo)
    return vivo


def responde_ahora(ruta: str | os.PathLike) -> bool:
    """Como `ruta_accesible`, pero sondeando ya, sin caché (y dejando el resultado en ella). Tras un error de
    E/S sirve para distinguir «el recurso de red dejó de responder» de un fallo propio del archivo."""
    if _GETFSSTAT is None:
        return True
    montaje = montaje_de(ruta)
    if montaje is None:
        return False
    if (montaje.get("tipo") or "").lower() not in _SISTEMAS_ARCHIVOS_RED:
        return True
    destino = _destino_sondeo(montaje)
    if destino is None:
        return False
    vivo = _responde(*destino)
    _CACHE_SONDEO[destino] = (time.monotonic(), vivo)
    return vivo


# Errores que da el núcleo cuando el transporte (red, cable, USB) falla a mitad: no dicen que el archivo falte.
_ERRNO_TRANSPORTE = frozenset(
    getattr(errno, nombre)
    for nombre in (
        "EIO",
        "ETIMEDOUT",
        "EHOSTDOWN",
        "EHOSTUNREACH",
        "ENETDOWN",
        "ENETUNREACH",
        "ENETRESET",
        "ENOTCONN",
        "ECONNRESET",
        "ECONNABORTED",
        "ESTALE",
        "ENXIO",
    )
    if hasattr(errno, nombre)
)


def _es_transporte(error: BaseException) -> bool:
    return isinstance(error, OSError) and error.errno in _ERRNO_TRANSPORTE


def _anotar_sin_respuesta(ruta: str | os.PathLike) -> None:
    """Un error de transporte en un montaje de red lo marca como caído en la caché del sondeo (hasta su TTL):
    las llamadas siguientes fallan cerradas sin volver a tocarlo."""
    montaje = montaje_de(ruta) if _GETFSSTAT is not None else None
    if montaje is not None and (montaje.get("tipo") or "").lower() in _SISTEMAS_ARCHIVOS_RED:
        destino = _destino_sondeo(montaje)
        if destino is not None:
            _CACHE_SONDEO[destino] = (time.monotonic(), False)


EXISTE = "existe"
FALTA = "falta"
INACCESIBLE = "inaccesible"
BUCLE = "bucle"  # más de 40 saltos de enlaces: no es una raíz válida (nunca `local`)


def _recorrer_tramos(ruta: str | os.PathLike, *, seguir_final: bool, conservar_sufijo: bool) -> tuple[str, str | None]:
    """Recorrido común de `estado_ruta` y `real_de_la_ruta`: resuelve enlaces sin entrar en un montaje caído.

    Devuelve ``(EXISTE, real)``, ``(FALTA, rest)`` o ``(INACCESIBLE, rest)``. Con `conservar_sufijo` el segundo
    valor es el camino resuelto hasta el tramo que falla más lo que quedaba (una carpeta nueva bajo un volumen de
    red conserva su prefijo real); sin él es ``None``, como espera `estado_ruta`.
    """
    pendientes = [p for p in os.path.abspath(os.path.expanduser(os.fspath(ruta))).split("/") if p]
    actual = "/"
    saltos = 0

    def resto(candidata: str) -> str | None:
        return os.path.join(candidata, *pendientes) if conservar_sufijo else None

    while pendientes:
        parte = pendientes.pop(0)
        if parte == ".":
            continue
        if parte == "..":
            actual = os.path.dirname(actual)
            continue
        candidata = os.path.join(actual, parte)
        if not ruta_accesible(candidata):
            return INACCESIBLE, resto(candidata)
        try:
            info = os.lstat(candidata)
        except OSError as error:
            if _es_transporte(error):  # el recurso dejó de responder tras el sondeo: no es que falte
                _anotar_sin_respuesta(candidata)
                return INACCESIBLE, resto(candidata)
            return FALTA, resto(candidata)
        if stat.S_ISLNK(info.st_mode) and (pendientes or seguir_final):
            saltos += 1
            if saltos > 40:
                return BUCLE, resto(candidata)
            try:
                destino = os.readlink(candidata)
            except OSError as error:
                if _es_transporte(error):
                    _anotar_sin_respuesta(candidata)
                    return INACCESIBLE, resto(candidata)
                return FALTA, resto(candidata)
            if destino.startswith("/"):
                actual = "/"
            pendientes = [p for p in destino.split("/") if p] + pendientes
            continue
        actual = candidata
    return EXISTE, actual


def estado_ruta(ruta: str | os.PathLike, *, seguir_final: bool = True) -> tuple[str, str | None]:
    """Estado de `ruta` sin entrar nunca en un montaje inaccesible: ``(EXISTE, real)``, ``(FALTA, None)`` o
    ``(INACCESIBLE, None)``.

    Resuelve componente a componente con `lstat`/`readlink` y, antes de tocar cada uno, comprueba `ruta_accesible`
    (un enlace del disco del Mac puede apuntar a un recurso de red caído). FALTA coincide con lo que diría
    `os.path.exists` (con `seguir_final=False`, `os.path.lexists`): quien llama separa «no responde» de «no está»
    y, con el volumen accesible, sigue haciendo exactamente la comprobación de siempre sobre `real`. Con
    `seguir_final=False` el último tramo no se sigue aunque sea un enlace (para `islink`/`readlink`).
    """
    return _recorrer_tramos(ruta, seguir_final=seguir_final, conservar_sufijo=False)


def realpath_seguro(ruta: str | os.PathLike) -> str | None:
    """`realpath` que no entra en un montaje inaccesible: ``None`` si algún tramo no es accesible o no existe."""
    return estado_ruta(ruta)[1]


def inaccesible(ruta: str | os.PathLike, *, seguir_final: bool = True) -> bool:
    """¿Comprobar `ruta` obligaría a tocar un montaje que no responde? Va delante de `exists`/`isdir`/`islink`/
    `realpath`/`disk_usage`: si es True se toma la rama de fallo cerrado; si no, la comprobación de siempre."""
    return estado_ruta(ruta, seguir_final=seguir_final)[0] == INACCESIBLE


def real_de_la_ruta(ruta: str | os.PathLike) -> tuple[str, str | None]:
    """``(estado, resuelta)`` de `ruta` sin entrar nunca en un montaje que no responde.

    Resuelve los enlaces de todos los tramos con `lstat`/`readlink` y `ruta_accesible` (la misma sonda tri-estado,
    sin sondas nuevas). A diferencia de `estado_ruta`, conserva el camino ya resuelto cuando el último tramo aún no
    existe: una carpeta nueva bajo un volumen de red se identifica por el prefijo real que sí existe. Con un tramo
    inaccesible devuelve el camino que se pretendía leer, ya resuelto hasta ahí, para que quien llama pueda informar
    del punto y del tipo de montaje sin tocarlo.
    """
    return _recorrer_tramos(ruta, seguir_final=True, conservar_sufijo=True)


def _uuid_nativo_del_volumen(ruta: Path) -> str | None:
    if _GETATTRLIST is None:
        return None
    try:
        atributos = _ListaAtributos(_ATTR_BIT_MAP_COUNT, 0, 0, _ATTR_VOL_INFO | _ATTR_VOL_UUID, 0, 0, 0)
        buffer = ctypes.create_string_buffer(64)
        if _GETATTRLIST(os.fsencode(ruta), ctypes.byref(atributos), buffer, 64, 0) != 0:
            return None
        valor = _uuid.UUID(bytes=buffer.raw[4:20])
        return str(valor).upper() if valor.int else None
    except (AttributeError, OSError, ValueError, ctypes.ArgumentError):
        return None


def nombre_del_disco_del_mac() -> str:
    """El nombre que la persona ve en el Finder para el disco de este Mac; «este Mac» si no se puede leer."""
    if _GETATTRLIST is not None:
        try:
            atributos = _ListaAtributos(_ATTR_BIT_MAP_COUNT, 0, 0, _ATTR_VOL_INFO | _ATTR_VOL_NAME, 0, 0, 0)
            buffer = ctypes.create_string_buffer(1024)
            if _GETATTRLIST(b"/", ctypes.byref(atributos), buffer, len(buffer), 0) == 0:
                # Tras la longitud total va una referencia: distancia al texto (desde ella misma) y su longitud.
                distancia, longitud = struct.unpack_from("=iI", buffer.raw, 4)
                nombre = buffer.raw[4 + distancia:4 + distancia + longitud].split(b"\0", 1)[0].decode("utf-8").strip()
                if nombre:
                    return nombre
        except (AttributeError, OSError, ValueError, struct.error, ctypes.ArgumentError):
            pass
    from .idioma import texto
    return texto("almacen.este_mac")


# Caché corta del identificador por (ruta real, dispositivo): un volumen distinto en la misma ruta tiene otro
# `st_dev` y no reutiliza la entrada. Solo se guardan identificadores leídos, nunca un fallo.
_TTL_IDENTIFICADOR_S = 30.0
_CACHE_IDENTIFICADOR: dict[tuple[str, int], tuple[float, str]] = {}


# Caché corta de la identidad completa: en caliente se pregunta por motor y por raíz, y cada llamada leería el
# token TOFU del montaje de red. Tres segundos evitan 34 lecturas SMB por invocación sin que un cambio de montaje o
# de configuración se quede pegado: la clave incluye la configuración declarada y la generación de la tabla de
# montajes, y las pruebas la vacían con `_vaciar_cache`.
_TTL_IDENTIDAD_S = 3.0
_CACHE_IDENTIDAD: dict[tuple[Any, ...], tuple[float, dict[str, Any]]] = {}


def _vaciar_cache() -> None:
    _CACHE_IDENTIFICADOR.clear()
    _CACHE_IDENTIDAD.clear()


def _uuid_del_volumen(ruta: Path) -> str | None:
    """Identificador del volumen que contiene `ruta`, o ``None`` si no se puede leer.

    Los sistemas de archivos de red usan siempre `red:<tipo>://<host>/<recurso>`, aunque el servidor exponga
    un UUID (no es estable entre montajes). Los discos conservan el UUID que ve la app (`volumeUUIDString`).
    """
    from . import rutas
    estado_ruta, info_ruta = rutas.stat_acotado(str(ruta))
    if estado_ruta != rutas.SI or info_ruta is None:
        return None
    dispositivo = info_ruta.st_dev
    consulta = ruta
    try:
        if dispositivo == os.stat("/").st_dev:
            consulta = Path("/System/Volumes/Data")
    except OSError:
        return None
    real = rutas.realpath_acotado(str(consulta))
    if real is None:
        return None
    clave = (real, dispositivo)
    guardado = _CACHE_IDENTIFICADOR.get(clave)
    ahora = time.monotonic()
    if guardado is not None and ahora - guardado[0] < _TTL_IDENTIFICADOR_S:
        return guardado[1]
    datos = _leer_statfs(consulta)
    tipo = _texto_statfs(datos.f_fstypename).lower() if datos is not None else ""
    if tipo in _SISTEMAS_ARCHIVOS_RED:
        identificador = _identificador_de_red(tipo, _texto_statfs(datos.f_mntfromname))
    else:
        identificador = _uuid_nativo_del_volumen(consulta)
    if identificador is not None:
        _CACHE_IDENTIFICADOR[clave] = (ahora, identificador)
    return identificador


def _es_el_volumen_esperado(ruta: Path, esperado: str) -> bool:
    real = _uuid_del_volumen(ruta)
    if real is None:
        return False
    if real.startswith("red:") or esperado.startswith("red:"):
        clave_real, clave_esperada = _clave_de_red(real), _clave_de_red(esperado)
        return clave_real is not None and clave_real == clave_esperada
    return real.upper() == esperado.upper()


# --- Identidad verificable de los volúmenes de red (TOFU) ---
# Host y recurso se pueden suplantar en la red. La primera vez que el backend verifica un volumen `red:` deja en
# la raíz del montaje un token aleatorio y guarda su sha256 en este Mac; después solo acepta el volumen si el
# token coincide. Si el volumen ya trae token pero este Mac no tiene registro (HOME nuevo, registro perdido), lo
# adopta: es el mismo primer uso de confianza, y fallar ahí dejaría el troncal inservible sin vía de arreglo.
ARCHIVO_TOKEN_RED = ".brida-volumen"
_BYTES_TOKEN = 32
_registro = logging.getLogger(__name__)


def _ruta_registro_red() -> Path:
    indicada = os.environ.get("BRIDA_VOLUMENES_RED")
    if indicada:
        return Path(indicada).expanduser()
    return Path.home() / ".config" / "brida" / "volumenes-red.json"


def _cargar_registro_red() -> dict[str, Any]:
    try:
        datos = json.loads(_ruta_registro_red().read_text(encoding="utf-8"))
    except (OSError, ValueError, TypeError):
        return {}
    volumenes = datos.get("volumenes") if isinstance(datos, dict) and datos.get("version") == 1 else None
    return volumenes if isinstance(volumenes, dict) else {}


def _guardar_registro_red(volumenes: dict[str, Any]) -> bool:
    destino = _ruta_registro_red()
    try:
        destino.parent.mkdir(parents=True, exist_ok=True)
        descriptor, temporal = tempfile.mkstemp(prefix=destino.name + ".", suffix=".tmp", dir=destino.parent)
        try:
            with os.fdopen(descriptor, "w", encoding="utf-8") as archivo:
                json.dump({"version": 1, "volumenes": volumenes}, archivo, ensure_ascii=False, indent=1)
                archivo.flush()
                os.fsync(archivo.fileno())
            os.chmod(temporal, 0o600)
            os.replace(temporal, destino)
        except BaseException:
            with contextlib.suppress(OSError):
                os.unlink(temporal)
            raise
    except OSError as error:
        _registro.warning("no se pudo guardar el registro de volúmenes de red: %s", error)
        return False
    return True


@contextlib.contextmanager
def _cerrojo_registro_red():
    """Cerrojo exclusivo sobre el registro durante leer-modificar-escribir."""
    # Este módulo también debe poder cargarse como archivo suelto en las pruebas.
    from . import util

    ruta = _ruta_registro_red()
    ruta.parent.mkdir(parents=True, exist_ok=True)
    with util.cerrojo(f"{ruta}.lock", no_seguir=True):
        yield


_FALTA = "falta"
_INVALIDO = "invalido"
_SIN_RESPUESTA = "sin_respuesta"
# Motivo con el que `verificar_token_red` dice que el volumen dejó de responder: `verificar_volumen` lo da como
# no conectado (nunca como una marca que no cuadra, y nunca se borra ni se rehace la marca por ello).
MOTIVO_NO_RESPONDE = "no responde"


def _leer_token(archivo: Path) -> bytes | str:
    """El token, o `_FALTA` (no existe), `_INVALIDO` (vacío, truncado, no es un archivo normal o un enlace) o
    `_SIN_RESPUESTA` (error de transporte: el recurso dejó de responder, no dice nada de la marca)."""
    try:
        descriptor = os.open(archivo, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError as error:
        if _es_transporte(error):
            return _SIN_RESPUESTA
        return _FALTA if error.errno == errno.ENOENT else _INVALIDO
    try:
        if not stat.S_ISREG(os.fstat(descriptor).st_mode):
            return _INVALIDO
        contenido = os.read(descriptor, 4 * _BYTES_TOKEN + 1).strip()
    except OSError as error:
        return _SIN_RESPUESTA if _es_transporte(error) else _INVALIDO
    finally:
        os.close(descriptor)
    if len(contenido) != 2 * _BYTES_TOKEN or not all(c in b"0123456789abcdefABCDEF" for c in contenido):
        return _INVALIDO
    return contenido


def _crear_token(archivo: Path) -> bytes | OSError:
    """Crea el token con `O_EXCL` y `fsync`; ante un fallo a medias no deja un archivo parcial."""
    token = secrets.token_hex(_BYTES_TOKEN).encode("ascii")
    try:
        descriptor = os.open(archivo, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    except OSError as error:
        return error
    try:
        with os.fdopen(descriptor, "wb") as salida:
            salida.write(token + b"\n")
            salida.flush()
            os.fsync(salida.fileno())
    except OSError as error:
        with contextlib.suppress(OSError):
            os.unlink(archivo)
        return error
    return token


def _huella(token: bytes) -> str:
    return hashlib.sha256(token).hexdigest()


_SOLO_LECTURA = (errno.EROFS, errno.EACCES, errno.EPERM)


def verificar_token_red(punto: Path, identificador: str) -> str | None:
    """Motivo por el que el volumen de red de `punto` NO es el que este Mac conoció con `identificador`, o ``None``.

    Primera vez (sin registro): adopta el token del volumen o, si no tiene, lo crea (0600, `fsync`). Un token
    inválido (vacío o truncado por un fallo de escritura) sin registro previo se borra y se vuelve a crear. Si el
    volumen no es escribible o el registro no se puede guardar, no se acepta y queda anotado.
    """
    clave = _clave_de_red(identificador)
    if clave is None:
        return "su identificador de red no es válido"
    archivo = Path(punto) / ARCHIVO_TOKEN_RED
    conocido = _cargar_registro_red().get(clave)
    if isinstance(conocido, dict) and isinstance(conocido.get("sha256"), str):
        token = _leer_token(archivo)
        if token == _SIN_RESPUESTA:
            return MOTIVO_NO_RESPONDE
        if token == _FALTA:
            return "falta su marca de identidad (.brida-volumen)"
        if not isinstance(token, bytes) or not hmac.compare_digest(_huella(token), conocido["sha256"]):
            return "su marca de identidad no coincide con la que conoce este Mac"
        return None
    with _cerrojo_registro_red():
        volumenes = _cargar_registro_red()
        conocido = volumenes.get(clave)
        if isinstance(conocido, dict) and isinstance(conocido.get("sha256"), str):
            # Otro proceso lo dio de alta mientras se esperaba el cerrojo.
            return verificar_token_red(punto, identificador)
        token = _leer_token(archivo)
        if token == _SIN_RESPUESTA:
            return MOTIVO_NO_RESPONDE  # nunca se borra ni se rehace la marca por un fallo de transporte
        if token == _INVALIDO and not responde_ahora(archivo):
            return MOTIVO_NO_RESPONDE
        if token == _INVALIDO:
            try:
                os.unlink(archivo)
            except OSError as error:
                _registro.warning(
                    "volumen de red %s: marca de identidad inválida que no se puede borrar (%s)", identificador, error
                )
                return "su marca de identidad está dañada y no se puede rehacer"
            token = _FALTA
        if token == _FALTA:
            creado = _crear_token(archivo)
            if isinstance(creado, OSError) and creado.errno == errno.EEXIST:
                creado = _leer_token(archivo)  # otro Mac o proceso la creó a la vez: se adopta
            if creado == _SIN_RESPUESTA or _es_transporte(creado):
                return MOTIVO_NO_RESPONDE
            if not isinstance(creado, bytes):
                solo_lectura = isinstance(creado, OSError) and creado.errno in _SOLO_LECTURA
                _registro.warning(
                    "volumen de red %s: no se pudo crear %s (%s); no se acepta", identificador, archivo, creado
                )
                return (
                    "el volumen es de solo lectura y no se pudo dejar su marca de identidad"
                    if solo_lectura
                    else "no se pudo dejar su marca de identidad"
                )
            token = creado
        volumenes[clave] = {"sha256": _huella(token), "fijado": time.strftime("%Y-%m-%dT%H:%M:%S%z")}
        if not _guardar_registro_red(volumenes):
            return "no se pudo guardar su identidad en este Mac"
    return None


def token_red_confiable(punto: Path, identificador: str) -> bool:
    """¿El volumen de red montado en `punto` es el que este Mac conoció con `identificador`? Falla cerrado."""
    return verificar_token_red(punto, identificador) is None


def punto_de_montaje(ruta: Path) -> Path | None:
    """Punto de montaje que contiene `ruta` (por la tabla de montajes, sin tocar la ruta), o ``None``."""
    if _GETFSSTAT is not None:
        # Con la tabla del núcleo disponible no se recurre a resolver la ruta (tocaría un montaje colgado).
        montaje = montaje_de(ruta)
        return Path(montaje["punto"]) if montaje is not None else None
    cursor = Path(ruta).resolve(strict=False)
    while cursor != cursor.parent and not cursor.is_mount():
        cursor = cursor.parent
    return cursor if cursor.is_mount() else None


CONECTADO = "conectado"
SIN_VERIFICAR = "sin_verificar"
NO_CONECTADO = "no_conectado"


def verificar_volumen(asignacion: Any, *, config: dict[str, Any] | None = None) -> dict[str, Any]:
    """Estado de un volumen de `almacenamiento.json`: `conectado` (con `raiz`), `sin_verificar` (está montado pero
    su identidad, su marca o sus permisos no cuadran; con `punto` y `motivo`) o `no_conectado`.

    `config` es la configuración con la que se decide (la de disco si no se pasa): quien evalúa una configuración
    candidata (el cambio de almacenamiento, las pruebas) no debe leer `protegerDiscoInterno` del
    `almacenamiento.json` que haya en disco. Nada toca un recurso de red cuyo anfitrión no responde: ese volumen
    cuenta como no conectado.
    """
    actual = cargar() if config is None else config

    def resultado(estado: str, raiz: Path | None = None, punto: Path | None = None, motivo: str | None = None):
        return {"estado": estado, "raiz": raiz, "punto": punto, "motivo": motivo}

    if not isinstance(asignacion, dict):
        return resultado(NO_CONECTADO, motivo="no está configurado")
    ruta, identificador = asignacion.get("ruta"), asignacion.get("uuid")
    if not isinstance(ruta, str) or not ruta.startswith("/") or not isinstance(identificador, str) or not identificador:
        return resultado(NO_CONECTADO, motivo="su configuración no es válida")
    if not ruta_accesible(ruta):
        return resultado(NO_CONECTADO, motivo="no responde")
    resuelta = realpath_seguro(ruta)
    if resuelta is None:
        return resultado(NO_CONECTADO, motivo="no está montado")
    raiz = Path(resuelta)
    if raiz == Path("/"):
        if actual.get("protegerDiscoInterno", False):
            return resultado(SIN_VERIFICAR, punto=raiz, motivo="el disco del Mac está protegido")
        if not _es_el_volumen_esperado(raiz, identificador):
            return resultado(SIN_VERIFICAR, punto=raiz, motivo="no es el volumen configurado")
        return resultado(CONECTADO, raiz=raiz, punto=raiz)
    # Una ruta bajo /Volumes debe seguir siendo un montaje distinto del sistema.
    cursor = raiz
    while cursor != cursor.parent and not cursor.is_mount():
        cursor = cursor.parent
    if cursor == Path("/") or not cursor.is_mount():
        return resultado(NO_CONECTADO, motivo="no está montado")
    # Evita aceptar una ruta manipulada que resolvió a otro volumen (stat con plazo: la raíz puede estar en red).
    from . import rutas
    try:
        estado_raiz, info_raiz = rutas.stat_acotado(str(raiz))
        estado_cursor, info_cursor = rutas.stat_acotado(str(cursor))
        estado_disco, info_disco = rutas.stat_acotado("/")
        if rutas.LENTO in (estado_raiz, estado_cursor, estado_disco):
            return resultado(NO_CONECTADO, motivo="no responde")
        if estado_raiz != rutas.SI or estado_cursor != rutas.SI or estado_disco != rutas.SI \
                or info_raiz is None or info_cursor is None or info_disco is None:
            return resultado(NO_CONECTADO, motivo="no está montado")
        dispositivo = info_raiz.st_dev
        if not stat.S_ISDIR(info_raiz.st_mode) or dispositivo != info_cursor.st_dev:
            return resultado(SIN_VERIFICAR, punto=cursor, motivo="la carpeta configurada no está en ese volumen")
        if actual.get("protegerDiscoInterno", False) and dispositivo == info_disco.st_dev:
            return resultado(SIN_VERIFICAR, punto=cursor, motivo="el disco del Mac está protegido")
    except OSError:
        return resultado(NO_CONECTADO, motivo="no está montado")
    # En red, `statfs` debe confirmar que el cursor es exactamente el punto montado.
    # Si una comprobación falla, antes de dar el volumen por suplantado se sondea de nuevo: si el recurso dejó de
    # responder entre tanto, está desconectado, no «sin verificar».
    if identificador.startswith("red:"):
        datos = _leer_statfs(cursor)
        if datos is None and not responde_ahora(cursor):
            return resultado(NO_CONECTADO, motivo="no responde")
        if datos is None or _texto_statfs(datos.f_mntonname) != str(cursor):
            return resultado(SIN_VERIFICAR, punto=cursor, motivo="su punto de montaje no cuadra")
    # El montaje de la ruta debe ser el volumen guardado, no otro que ocupe el mismo punto.
    if not _es_el_volumen_esperado(cursor, identificador):
        if not responde_ahora(cursor):
            return resultado(NO_CONECTADO, motivo="no responde")
        return resultado(SIN_VERIFICAR, punto=cursor, motivo="hay otro volumen en su lugar")
    # En red, host y recurso no bastan: el token del volumen tiene que coincidir (TOFU).
    if identificador.startswith("red:"):
        motivo = verificar_token_red(cursor, identificador)
        if motivo == MOTIVO_NO_RESPONDE:
            return resultado(NO_CONECTADO, motivo="no responde")
        if motivo is not None:
            return resultado(SIN_VERIFICAR, punto=cursor, motivo=motivo)
    return resultado(CONECTADO, raiz=raiz, punto=cursor)


def _raiz_montada(asignacion: Any) -> Path | None:
    return verificar_volumen(asignacion)["raiz"]


def estado_troncal(config: dict[str, Any] | None = None) -> dict[str, Any] | None:
    """`verificar_volumen` del troncal configurado, o ``None`` si no hay troncal en la configuración."""
    actual = cargar() if config is None else config
    troncal = actual.get("troncal")
    return verificar_volumen(troncal, config=actual) if isinstance(troncal, dict) else None


# --- Identidad y confianza de una raíz (sustituye a `volumen-nvme.json`) --- La identidad de una raíz es la del
# volumen montado en su punto de montaje, comparada con los volúmenes declarados en `almacenamiento.json` (troncal y
# adicionales). La sonda tri-estado va delante de cualquier `stat`: un recurso de red que no responde sale `colgado`
# dentro de su plazo y no se toca nada suyo. El punto de montaje y el tipo salen de la tabla del núcleo
# (`montaje_de`), así que tampoco aquí se entra en el volumen para decidirlos.
VERIFICADA = "verificada"
CONFLICTO = "conflicto"
DESCONECTADO = "desconectado"
COLGADO = "colgado"
LOCAL = "local"
CONFIANZAS = (VERIFICADA, CONFLICTO, DESCONECTADO, COLGADO, LOCAL)
CONFIANZAS_CONFIABLES = (VERIFICADA, LOCAL)
ARCHIVO_VOLUMEN_NVME = "volumen-nvme.json"
_FICHAS_SIN_LEER: set[str] = set()


def volumen_del_almacen(raiz_de_modelos: str | os.PathLike) -> str | None:
    """Punto de montaje del disco donde está el almacén cuya raíz de modelos es `raiz_de_modelos`; ``None`` si no se
    puede usar.

    En un disco externo o de red exige que esté montado: con el disco desconectado su carpeta puede seguir
    existiendo vacía. En el disco del Mac (`/`) no hay ningún montaje que esperar y basta con que la carpeta exista.
    Un recurso que no responde nunca cuenta como conectado.
    """
    raiz = os.fspath(raiz_de_modelos)
    volumen = os.path.dirname(raiz)
    if not os.path.isabs(raiz) or inaccesible(volumen):
        return None
    if os.path.ismount(volumen):
        return volumen
    real = realpath_seguro(raiz)
    if real is None or not os.path.isdir(real):
        return None
    punto = _volumen_de_la_ruta(real)
    return punto if punto == "/" or os.path.ismount(punto) else None


def almacen_conectado(raiz_de_modelos: str | os.PathLike) -> bool:
    """¿Se puede usar el almacén cuya raíz de modelos es `raiz_de_modelos` (`<volumen>/AI` o `<casa>/Brida/AI`)?"""
    return volumen_del_almacen(raiz_de_modelos) is not None


def _volumen_de_la_ruta(ruta: str) -> str:
    """Carpeta del volumen que contiene `ruta` por su texto: `/Volumes/<nombre>` o `/` (el disco del Mac).

    No toca la ruta ni la tabla de montajes: sirve para emparejar la raíz con su declaración incluso con el volumen
    desconectado.
    """
    partes = os.path.normpath(ruta).split("/")
    if len(partes) >= 3 and partes[1] == "Volumes" and partes[2]:
        return f"/Volumes/{partes[2]}"
    return "/"


def _es_el_disco_del_mac(punto: str) -> bool:
    """True si el punto de montaje es el disco del Mac (su volumen de sistema o el de datos)."""
    comparable = _comparable(punto)
    return comparable == "/" or comparable.startswith("/system/volumes/")


def _nombre_del_punto(punto: str) -> str | None:
    """Nombre visible de un punto de montaje (`/Volumes/<datos>` → `<datos>`); ``None`` en `/`."""
    limpio = (punto or "").rstrip("/")
    return os.path.basename(limpio) or None


def _punto_declarado(ruta_declarada: str) -> str:
    """Punto de montaje esperado de una asignación declarada, por su texto y sin tocar nada.

    La app declara la ruta del volumen (`/Volumes/<nombre>`), y también se acepta una carpeta dentro de él: en los
    dos casos el volumen es `/Volumes/<nombre>`. Fuera de `/Volumes` (un punto de montaje en otro sitio) se toma la
    ruta declarada tal cual, que es la que el usuario eligió.
    """
    partes = os.path.normpath(ruta_declarada).split("/")
    if len(partes) >= 3 and partes[1] == "Volumes" and partes[2]:
        return f"/Volumes/{partes[2]}"
    return os.path.normpath(ruta_declarada)


def _mismo_identificador(uno: str, otro: str) -> bool:
    """Dos identificadores de volumen, iguales: en red por su forma canónica (SMB/AFP sin caja), si no sin caja."""
    if uno.startswith("red:") or otro.startswith("red:"):
        clave_uno, clave_otro = _clave_de_red(uno), _clave_de_red(otro)
        return clave_uno is not None and clave_uno == clave_otro
    return uno.upper() == otro.upper()


def _declaraciones(config: dict[str, Any]) -> list[dict[str, Any]]:
    """Volúmenes declarados (troncal y adicionales) con su ruta y su punto de montaje esperado. Solo lee la
    configuración: no toca ningún volumen, así que vale también con el recurso desconectado."""
    candidatas: list[Any] = [config.get("troncal")]
    candidatas += [a.get("volumen") for a in (config.get("adicionales") or []) if isinstance(a, dict)]
    salida: list[dict[str, Any]] = []
    for asignacion in candidatas:
        if not isinstance(asignacion, dict):
            continue
        ruta, identificador = asignacion.get("ruta"), asignacion.get("uuid")
        if not isinstance(ruta, str) or not ruta.startswith("/"):
            continue
        nombre = asignacion.get("nombre")
        punto = _punto_declarado(ruta)
        salida.append(
            {
                "asignacion": asignacion,
                "ruta": os.path.normpath(ruta),
                "punto": punto,
                "nombre": nombre.strip()
                if isinstance(nombre, str) and nombre.strip()
                else os.path.basename(punto) or None,
                "uuid": identificador if isinstance(identificador, str) and identificador else None,
                "red": isinstance(identificador, str) and identificador.lower().startswith("red:"),
            }
        )
    return salida


def _declaracion_por_punto(ruta: str | os.PathLike, config: dict[str, Any]) -> dict[str, Any] | None:
    """La declaración que contiene `ruta`: la de prefijo más largo (la del volumen, o una carpeta dentro de él).

    Se compara por texto: una raíz dentro de la ruta declarada casa, y `/Volumes/<datos>` casa con
    `/Volumes/<datos>/AI`. Un punto de montaje distinto con el mismo nombre no casa (`/Volumes/<otro>`). El disco del
    Mac («/») es prefijo de todo, pero solo cubre lo suyo: nunca otro punto de montaje, esté montado o no.
    """
    try:
        absoluta = os.path.normpath(os.path.abspath(os.path.expanduser(os.fspath(ruta))))
    except (TypeError, ValueError):
        return None
    texto = _comparable(absoluta)
    en_este_mac = not texto.startswith("/volumes/") \
        and _es_el_disco_del_mac((montaje_de(absoluta) or {}).get("punto") or "/")
    elegida, largo = None, -1
    for declaracion in _declaraciones(config):
        # La ruta declarada y su destino real: la app puede haber guardado una ruta con enlaces (p. ej. /var en
        # macOS) y la identidad ya llega resuelta. Se acepta cualquiera de las dos formas, sin tocar el volumen.
        bases = {_comparable(declaracion["ruta"])}
        resuelta = real_de_la_ruta(declaracion["ruta"])[1]
        if isinstance(resuelta, str) and resuelta:
            bases.add(_comparable(os.path.normpath(resuelta)))
        for base in bases:
            if base == "/" and not en_este_mac:
                continue
            if (texto == base or texto.startswith(base.rstrip("/") + "/")) and len(base) > largo:
                elegida, largo = declaracion, len(base)
    return elegida


def declaracion_de(ruta: str | os.PathLike, *, config: dict[str, Any] | None = None) -> dict[str, Any] | None:
    """La asignación de `almacenamiento.json` (troncal o adicional) declarada para `ruta` y su contenedor.

    Es exactamente la correspondencia que usa `identidad_raiz`: la app declara primero el volumen y el backend solo
    lee. ``None`` si esa ruta no cuelga de ningún volumen declarado. No toca ningún volumen.
    """
    encontrada = _declaracion_por_punto(ruta, cargar() if config is None else config)
    return encontrada["asignacion"] if encontrada is not None else None


def _montado_en(punto_montaje: str, punto_esperado: str) -> bool:
    """¿El volumen esperado es el que hay montado en esa ruta, según el punto que devolvió la tabla del núcleo?"""
    return _comparable(os.path.normpath(punto_montaje)) == _comparable(os.path.normpath(punto_esperado))


def identidad_raiz(ruta: str | os.PathLike, *, config: dict[str, Any] | None = None) -> dict[str, Any]:
    """Identidad y confianza de una raíz, con la regla única de C0 («Identidad y confianza»).

    Devuelve ``{"confianza", "punto", "volumen", "tipo", "declarado", "motivo"}``:

    - ``confianza``: ``verificada`` (el identificador del volumen montado coincide con el declarado y, en red, su
      marca TOFU es válida) · ``conflicto`` (otro volumen en el mismo punto de montaje, o un volumen externo o de
      red sin declarar: sin identidad no se usa) · ``desconectado`` (el volumen no está montado) · ``colgado`` (la
      sonda tri-estado no respondió en el plazo) · ``local`` (el disco del Mac).
    - ``punto``: punto de montaje, o el punto esperado cuando el volumen está desconectado.
    - ``volumen``: nombre declarado del volumen, o el del punto de montaje; ``None`` en el disco del Mac.
    - ``tipo``: ``local`` | ``externo`` | ``red``.
    - ``declarado``: hay una asignación en `almacenamiento.json` para ese punto de montaje.
    - ``motivo``: por qué no es ``verificada``; ``None`` cuando lo es o es local.

    Antes de clasificar resuelve todos los enlaces de la ruta con `real_de_la_ruta`: un enlace del disco del Mac
    hacia un volumen de red, a otro volumen o a un montaje colgado se juzga por su destino real, no por el texto del
    enlace; si algún tramo no responde, la raíz es ``colgado`` sin tocar el montaje. Una carpeta aún inexistente se
    clasifica por el prefijo real que sí existe (el cambio de almacenamiento crea carpetas nuevas).

    Reutiliza `montaje_de` (tabla del núcleo, sin tocar nada), `real_de_la_ruta`/`estado_ruta` (sonda tri-estado),
    `verificar_volumen` (identificador, `statfs`, `st_dev` y token TOFU) y `declaracion_de`; no sondea por su
    cuenta. La protección del disco interno es una política de escritura, no de identidad: un disco del Mac es
    ``local`` aunque esté protegido.
    """
    actual = cargar() if config is None else config
    try:
        crudo = os.fspath(ruta)
        texto = os.path.abspath(os.path.expanduser(crudo)) if os.path.isabs(os.path.expanduser(crudo)) else None
    except (TypeError, ValueError):
        texto = None
    if not isinstance(texto, str) or not texto.startswith("/"):
        return {
            "confianza": DESCONECTADO,
            "punto": None,
            "volumen": None,
            "tipo": "externo",
            "declarado": False,
            "motivo": "su ruta no es una ruta absoluta",
        }
    # Caché corta: la clave incluye la configuración declarada y la generación de la tabla de montajes, así que
    # un cambio de volumen no se queda pegado más de lo que tarda la tabla en refrescarse. Se pide la tabla
    # antes de la clave para que su generación ya esté fijada en la primera llamada de un proceso.
    montajes()
    clave = (texto, _huella_declaraciones(actual), _CACHE_MONTAJES[0])
    ahora = time.monotonic()
    guardada = _CACHE_IDENTIDAD.get(clave)
    if guardada is not None and ahora - guardada[0] < _TTL_IDENTIDAD_S:
        return dict(guardada[1])
    resultado = _identidad_raiz(texto, actual)
    if len(_CACHE_IDENTIDAD) > 512:
        _CACHE_IDENTIDAD.clear()
    _CACHE_IDENTIDAD[clave] = (ahora, dict(resultado))
    return resultado


def _huella_declaraciones(config: dict[str, Any]) -> tuple[Any, ...]:
    """Huella barata de lo que puede cambiar una identidad: la protección y los volúmenes declarados."""
    return (
        bool(config.get("protegerDiscoInterno")),
        tuple((d["ruta"], d["uuid"], d["nombre"]) for d in _declaraciones(config)),
    )


def _identidad_raiz(texto: str, actual: dict[str, Any]) -> dict[str, Any]:
    """Cuerpo de `identidad_raiz` con la ruta ya normalizada; la caché corta vive en la envoltura."""
    resultado: dict[str, Any] = {
        "confianza": DESCONECTADO,
        "punto": None,
        "volumen": None,
        "tipo": "externo",
        "declarado": False,
        "motivo": None,
    }
    estado, resuelta = real_de_la_ruta(texto)
    if isinstance(resuelta, str) and resuelta:
        texto = resuelta
    declaracion = _declaracion_por_punto(texto, actual)
    if declaracion is not None:
        resultado.update(declarado=True, volumen=declaracion["nombre"], punto=declaracion["punto"])
    if estado == BUCLE:
        montaje = montaje_de(texto)
        punto = (montaje or {}).get("punto") or resultado["punto"] or texto
        tipo = ((montaje or {}).get("tipo") or "").lower()
        resultado.update(
            confianza=CONFLICTO,
            punto=punto,
            tipo="red" if tipo in _SISTEMAS_ARCHIVOS_RED else "externo",
            volumen=(declaracion or {}).get("nombre") or _nombre_del_punto(punto),
            motivo="hay un bucle de enlaces simbólicos",
        )
        return resultado
    if estado == INACCESIBLE:
        # Ningún tramo, enlaces incluidos, puede sacar la raíz de la sonda: si el recurso no responde, `colgado`.
        montaje = montaje_de(texto)
        punto = (montaje or {}).get("punto") or resultado["punto"] or texto
        tipo = ((montaje or {}).get("tipo") or "").lower()
        resultado.update(
            confianza=COLGADO,
            punto=punto,
            tipo="red" if tipo in _SISTEMAS_ARCHIVOS_RED else "externo",
            volumen=(declaracion or {}).get("nombre") or _nombre_del_punto(punto),
            motivo="su disco no respondió a la comprobación de almacenamiento",
        )
        return resultado
    montaje = montaje_de(texto)
    if montaje is None:
        resultado["motivo"] = "no se pudo determinar su punto de montaje"
        return resultado
    punto_montaje = montaje["punto"]
    if declaracion is not None:
        esperado = declaracion["punto"]
    else:
        esperado = _volumen_de_la_ruta(texto)  # `/Volumes/<nombre>` o «/» (fuera de /Volumes)
    tipo_montaje = (montaje.get("tipo") or "").lower()
    if esperado != "/" and not _montado_en(punto_montaje, esperado):
        # `/Volumes/<nombre>` sin montar: el núcleo resuelve la ruta al disco del Mac porque el volumen no está. No
        # es un disco local: es el volumen esperado que no está conectado. Lo que hay montado en su punto lo juzga
        # `verificar_volumen` (caso 1 de C0), no esta comprobación.
        resultado.update(
            confianza=DESCONECTADO,
            punto=esperado,
            volumen=(declaracion or {}).get("nombre") or _nombre_del_punto(esperado),
            tipo="red" if (declaracion or {}).get("red") else "externo",
            motivo="su volumen no está montado",
        )
        return resultado
    resultado["punto"] = punto_montaje
    if _es_el_disco_del_mac(punto_montaje) and tipo_montaje not in _SISTEMAS_ARCHIVOS_RED:
        # El disco del Mac: `local` es su confianza, no hay identidad de volumen externo que comparar.
        resultado.update(confianza=LOCAL, tipo="local", volumen=None)
        return resultado
    resultado["tipo"] = "red" if tipo_montaje in _SISTEMAS_ARCHIVOS_RED else "externo"
    if resultado["volumen"] is None:
        resultado["volumen"] = _nombre_del_punto(punto_montaje)
    if declaracion is None:
        # Si el mismo UUID está declarado bajo otro punto (disco renombrado o «Nombre 1»), se falla cerrado
        # igual, pero el motivo dice dónde está declarado: «no está declarado» ocultaría el caso real.
        identificador = _uuid_del_volumen(Path(punto_montaje))
        if identificador is not None:
            for otra in _declaraciones(actual):
                if otra.get("uuid") and _mismo_identificador(identificador, otra["uuid"]):
                    resultado.update(
                        confianza=CONFLICTO,
                        volumen=otra["nombre"],
                        punto=punto_montaje,
                        motivo=(
                            f"su volumen está declarado en {otra['punto']} y está montado en {punto_montaje}; "
                            f"actualiza su ruta en Ajustes"
                        ),
                    )
                    return resultado
        # Un volumen externo o de red del que no se declaró identidad no se usa (la app lo declara primero).
        resultado.update(confianza=CONFLICTO, motivo="su volumen no está declarado en la configuración")
        return resultado
    veredicto = verificar_volumen(declaracion["asignacion"], config=actual)
    if veredicto.get("punto") is not None:
        resultado["punto"] = str(veredicto["punto"])
    if veredicto["estado"] == CONECTADO:
        resultado["confianza"] = VERIFICADA
        return resultado
    motivo = veredicto.get("motivo")
    if veredicto["estado"] == SIN_VERIFICAR:
        resultado.update(confianza=CONFLICTO, motivo=motivo or "su identidad no coincide con la declarada")
    elif motivo == "no responde":
        resultado.update(confianza=COLGADO, motivo=motivo)
    elif motivo in ("no está montado", "no está configurado"):
        resultado.update(confianza=DESCONECTADO, motivo=motivo)
    else:
        resultado.update(confianza=DESCONECTADO, motivo=motivo or "no está conectado")
    return resultado


def migrar_volumen_nvme(
    ruta: str | os.PathLike, *, config: dict[str, Any] | None = None, ahora: time.struct_time | None = None
) -> dict[str, Any]:
    """Migración única e idempotente de la ficha caducada `volumen-nvme.json` (C0).

    Si su `uuid` no corresponde a ningún volumen declarado en `almacenamiento.json`, la ficha se renombra a
    ``<ruta>.bak-<AAAAMMDD-HHMMSS>`` y se registra en el log; si coincide, se conserva como caché. Nunca se borra:
    un archivo ilegible se deja como está y un estado inaccesible no se toca. La segunda pasada no cambia nada (la
    ficha ya no está en su ruta). Devuelve ``{"estado", "origen", "destino", "uuid", "motivo"}`` con ``estado``
    ``ausente`` | ``conservado`` | ``migrado`` | ``ilegible`` | ``inaccesible`` | ``error``.
    """
    destino = os.path.abspath(os.path.expanduser(os.fspath(ruta)))
    resultado: dict[str, Any] = {"estado": "ausente", "origen": destino, "destino": None, "uuid": None, "motivo": None}
    if estado_ruta(destino)[0] == INACCESIBLE:
        resultado.update(estado="inaccesible", motivo="su carpeta de estado no responde")
        return resultado
    try:
        with open(destino, encoding="utf-8") as archivo:
            datos = json.load(archivo)
    except FileNotFoundError:
        return resultado
    except (OSError, ValueError) as error:
        if destino not in _FICHAS_SIN_LEER:
            _FICHAS_SIN_LEER.add(destino)
            _registro.warning("%s: no se puede leer la ficha de volumen (%s); se deja como está", destino, error)
        resultado.update(estado="ilegible", motivo="no se puede leer la ficha de volumen")
        return resultado
    guardado = datos.get("uuid") if isinstance(datos, dict) else None
    guardado = guardado.strip() if isinstance(guardado, str) and guardado.strip() else None
    resultado["uuid"] = guardado
    declarados = [d["uuid"] for d in _declaraciones(cargar() if config is None else config) if d["uuid"]]
    if guardado is not None and any(_mismo_identificador(guardado, otro) for otro in declarados):
        resultado.update(estado="conservado", motivo="su identificador coincide con un volumen declarado")
        return resultado
    fecha = time.strftime("%Y%m%d-%H%M%S", ahora or time.localtime())
    respaldo = f"{destino}.bak-{fecha}"
    sufijo = 2
    while os.path.lexists(respaldo):
        respaldo = f"{destino}.bak-{fecha}-{sufijo}"
        sufijo += 1
    try:
        os.rename(destino, respaldo)
    except OSError as error:
        _registro.warning("%s: no se pudo apartar la ficha de volumen caducada (%s)", destino, error)
        resultado.update(estado="error", destino=respaldo, motivo="no se pudo renombrar la ficha")
        return resultado
    motivo = (
        "no tiene identificador" if guardado is None else "su identificador no corresponde a ningún volumen declarado"
    )
    _registro.warning("%s: ficha de volumen caducada (%s); se conserva en %s", destino, motivo, respaldo)
    resultado.update(estado="migrado", destino=respaldo, motivo=motivo)
    return resultado


def troncal_de_red(config: dict[str, Any] | None = None) -> bool:
    """True si el troncal configurado es un volumen de red (`red:<tipo>://…`). Solo lee la configuración:
    no toca el volumen, así que vale también con el recurso desconectado o colgado."""
    try:
        troncal = (cargar() if config is None else config).get("troncal")
    except Exception:
        return False
    uuid = troncal.get("uuid") if isinstance(troncal, dict) else None
    return isinstance(uuid, str) and uuid.lower().startswith("red:")


def en_volumen_de_red(ruta: str | os.PathLike) -> bool:
    """True si `ruta` cae en un montaje de red según la tabla de montajes. No toca la ruta (prefijo de texto)."""
    montaje = montaje_de(ruta)
    return bool(montaje) and (montaje.get("tipo") or "").lower() in _SISTEMAS_ARCHIVOS_RED


def raiz_troncal() -> Path | None:
    return _raiz_montada(cargar().get("troncal"))


def raiz_biblioteca(tipo: str) -> Path | None:
    if not isinstance(tipo, str) or not tipo:
        return None
    config = cargar()
    for adicional in config.get("adicionales") or []:
        if not isinstance(adicional, dict) or tipo not in (adicional.get("tipos") or []):
            continue
        return _raiz_montada(adicional.get("volumen"))
    return raiz_troncal()


def ruta_biblioteca(tipo: str, *componentes: str) -> Path | None:
    raiz = raiz_biblioteca(tipo)
    if raiz is None or any(not pieza or pieza in {".", ".."} or "/" in pieza for pieza in componentes):
        return None
    destino = raiz.joinpath(*componentes)
    return destino if destino == raiz or raiz in destino.parents else None


# --- Contrato de la raíz de modelos, compartido con la app (`RaizModelos` en Swift) ---
# La MISMA regla en los dos lados: lo que la app escribe como `nvme` en `raices.json` es exactamente lo que
# deriva aquí. Con el troncal en el volumen de sistema la raíz de modelos vive en la carpeta personal
# (`<casa>/Brida/AI`), nunca en la raíz del sistema (`/AI`), que es de solo lectura.
CARPETA_EN_SISTEMA = "Brida"
SUBCARPETA_MODELOS = "AI"
SUBCARPETA_DATOS = "Datos"


def carpeta_personal() -> Path:
    """Carpeta personal de la cuenta: la misma que usa la app (`FileManager.homeDirectoryForCurrentUser`).

    No se usa `$HOME`: la app tampoco, así que un HOME aislado no cambia la raíz que deriva cada lado.
    """
    return Path(pwd.getpwuid(os.getuid()).pw_dir)


def _normalizada(texto: object) -> str | None:
    if not isinstance(texto, str) or not texto.strip():
        return None
    ruta = os.path.normpath(texto.strip())
    return ruta if ruta.startswith("/") else None


def _cuelga_de_la_raiz_del_sistema(ruta: str) -> bool:
    """True si la ruta es `/` o cuelga directamente de `/`: ahí no se escribe nunca."""
    return ruta == "/" or os.path.dirname(ruta) == "/"


def _escribible_y_sistema(raiz_volumen: object, carpeta: object) -> tuple[Path | None, bool]:
    """(carpeta escribible del volumen, True si es el volumen de sistema); (None, False) si no se puede derivar."""
    raiz = _normalizada(str(raiz_volumen)) if isinstance(raiz_volumen, (str, Path)) else None
    if raiz is None:
        return None, False
    if raiz == "/":
        casa = _normalizada(str(carpeta)) if carpeta is not None else str(carpeta_personal())
        if casa is None or _cuelga_de_la_raiz_del_sistema(casa):
            return None, True
        return Path(casa), True
    if _cuelga_de_la_raiz_del_sistema(raiz):
        return None, False
    return Path(raiz), False


def raiz_escribible(raiz_volumen: object, carpeta: object = None) -> Path | None:
    """Carpeta del volumen donde Brida puede escribir. El volumen de sistema («/») no admite escrituras en su
    raíz: usa la carpeta personal, que está en el mismo disco."""
    base, _ = _escribible_y_sistema(raiz_volumen, carpeta)
    return base


def raiz_modelos(raiz_volumen: object, carpeta: object = None) -> Path | None:
    """Raíz de modelos y cachés (`nvme` en `raices.json`): `<volumen>/AI`, y `<casa>/Brida/AI` cuando el
    volumen es el de sistema. Nunca una ruta en la raíz del sistema."""
    base, sistema = _escribible_y_sistema(raiz_volumen, carpeta)
    if base is None:
        return None
    destino = base / CARPETA_EN_SISTEMA / SUBCARPETA_MODELOS if sistema else base / SUBCARPETA_MODELOS
    return None if _cuelga_de_la_raiz_del_sistema(str(destino)) else destino


def raiz_datos(raiz_volumen: object, carpeta: object = None) -> Path | None:
    """Datos propios de Brida en el volumen: `<carpeta escribible>/Brida/Datos`."""
    base, _ = _escribible_y_sistema(raiz_volumen, carpeta)
    if base is None:
        return None
    destino = base / CARPETA_EN_SISTEMA / SUBCARPETA_DATOS
    return None if _cuelga_de_la_raiz_del_sistema(str(destino)) else destino


def raiz_modelos_troncal() -> Path | None:
    """Raíz de modelos del troncal configurado: la que la app escribe como `nvme` en `raices.json`."""
    return raiz_modelos(raiz_troncal())


def raiz_modelos_biblioteca(tipo: str) -> Path | None:
    """Raíz de modelos del volumen asignado al tipo (el troncal si no hay adicional)."""
    return raiz_modelos(raiz_biblioteca(tipo))


def ruta_modelos(tipo: str, *componentes: str) -> Path | None:
    """Ruta hija dentro de la raíz de modelos del tipo; ningún componente puede salir de ella."""
    raiz = raiz_modelos_biblioteca(tipo)
    if raiz is None or any(not pieza or pieza in {".", ".."} or "/" in pieza for pieza in componentes):
        return None
    destino = raiz.joinpath(*componentes)
    return destino if destino == raiz or raiz in destino.parents else None


# --- Nombre visible del almacenamiento de datos (paridad con `NombreAlmacenamiento` de la app) ---
NOMBRE_GENERICO = "el almacenamiento de datos"
_FORMAS_GENERICAS = {
    "frase": NOMBRE_GENERICO,
    "titulo": "Almacenamiento de datos",
    "inicio": "El almacenamiento de datos",
    "en": "en el almacenamiento de datos",
    "a": "al almacenamiento de datos",
    "de": "del almacenamiento de datos",
}


def nombre_troncal(config: dict[str, Any] | None = None) -> str | None:
    """Nombre del troncal configurado (sin espacios sobrantes), o ``None`` si no hay ninguno."""
    troncal = (cargar() if config is None else config).get("troncal")
    nombre = troncal.get("nombre") if isinstance(troncal, dict) else None
    limpio = nombre.strip() if isinstance(nombre, str) else ""
    return limpio or None


def _disco_de_la_biblioteca() -> str | None:
    """El disco del Mac, si la biblioteca está en él: la primera ejecución la guarda sin elegir troncal."""
    from . import rutas
    return nombre_del_disco_del_mac() if almacen_en_este_mac(rutas.NVME) else None


def nombre_visible(forma: str = "frase", config: dict[str, Any] | None = None) -> str:
    """Nombre del almacenamiento de datos para los textos que ve el usuario.

    Formas: «frase» (en medio de una frase), «titulo», «inicio» (sujeto al principio), y con preposición
    «en», «a» y «de» (con las contracciones «al» y «del» en la forma genérica). Se lee al llamar: nunca
    se congela en un texto de módulo.
    """
    if forma not in _FORMAS_GENERICAS:
        raise ValueError(f"forma de nombre desconocida: {forma}")
    nombre = nombre_troncal(config) or _disco_de_la_biblioteca()
    if nombre is None:
        return _FORMAS_GENERICAS[forma]
    return f"{forma} {nombre}" if forma in ("en", "a", "de") else nombre


def _aviso_no_conectado(nombre: str | None, codigo: str | None) -> str:
    from .idioma import texto
    return texto("almacen.no_conectado", codigo=codigo, nombre=nombre or texto("almacen.generico", codigo=codigo))


def almacen_en_este_mac(raiz_de_modelos: str | os.PathLike) -> bool:
    """¿El almacén elegido está en el disco del Mac, exista ya su carpeta o no?"""
    raiz = os.fspath(raiz_de_modelos)
    # Lo que ya cuelga de `/Volumes` no se resuelve: ese disco puede no estar o no responder.
    return _volumen_de_la_ruta(raiz) == "/" and _volumen_de_la_ruta(real_de_la_ruta(raiz)[1] or raiz) == "/"


def _disco_de(ruta: str) -> str | None:
    """Nombre del disco de `ruta`: el declarado o, sin declarar, el de su carpeta en `/Volumes`. ``None`` si la ruta no
    dice cuál es."""
    from . import rutas
    config = cargar()
    # Lo que ya cuelga de `/Volumes` no se resuelve: ese disco puede no estar o no responder.
    real = ruta if _volumen_de_la_ruta(ruta) != "/" else real_de_la_ruta(ruta)[1] or ruta
    declaracion = _declaracion_por_punto(real, config)
    if declaracion is not None:
        return declaracion["nombre"]
    nombre = _nombre_del_punto(_volumen_de_la_ruta(real))
    return nombre_troncal(config) if nombre in (None, rutas.NVME_NO_MONTADO) else nombre


def sin_elegir() -> bool:
    """Nadie ha elegido aún dónde guardar los modelos. Un disco elegido que ahora no está conectado no cuenta."""
    from . import rutas
    return rutas.es_marcador_no_montado(rutas.NVME) and not os.path.exists(rutas.RAICES_CONFIG) \
        and not (rutas.cargar() or {}).get("troncal")


def aviso_sin_almacen(raiz_de_modelos: str | os.PathLike | None = None) -> str:
    """Por qué no se puede usar el almacén, en el idioma de la orden y sin punto final.

    Con el almacén en el disco del Mac no hay ningún disco que conectar: lo que falta es su carpeta. Sin
    `raiz_de_modelos` se mira la biblioteca vigente; con la carpeta de motores se nombra el disco de los motores, que
    puede ser otro.
    """
    from . import rutas
    from .idioma import texto
    raiz = os.fspath(rutas.NVME if raiz_de_modelos is None else raiz_de_modelos)
    if almacen_en_este_mac(raiz):
        return texto("almacen.sin_carpeta")
    if rutas.es_marcador_no_montado(raiz) and sin_elegir():
        return texto("almacen.sin_elegir")
    return _aviso_no_conectado(_disco_de(raiz), None)


def avisos_sin_almacen() -> tuple[str, ...]:
    """Todo lo que `aviso_sin_almacen` puede decir de las raíces vigentes y de los discos declarados, y sin nombre, en
    cada idioma."""
    from . import rutas
    from .idioma import IDIOMAS, texto
    vigentes = (rutas.NVME, rutas.HF_HUB, rutas.RUNTIMES, rutas.RUNTIMES_DEDICADOS)
    nombres = dict.fromkeys([None, *(d["nombre"] for d in _declaraciones(cargar())), *map(_disco_de, vigentes)])
    return tuple(
        aviso for codigo in IDIOMAS
        for aviso in (texto("almacen.sin_carpeta", codigo=codigo), texto("almacen.sin_elegir", codigo=codigo),
                      *(_aviso_no_conectado(nombre, codigo) for nombre in nombres))
    )


# --- Fuente única de verdad del almacenamiento y generación derivada de `rutas.env` ---
# El ajuste de almacenamiento de Brida (`almacenamiento.json` / `raices.json`) manda siempre.
# Ningún módulo del backend lee `rutas.env` como fuente de verdad: si los harnesses necesitan
# `rutas.env`, Brida lo regenera al cambiar el almacenamiento, nunca al revés.
CLAVES_RUTAS_ENTORNO = (
    "MODELOS_LOCALES",
    "HF_HUB_CACHE",
    "HF_ASSETS_CACHE",
    "HF_XET_CACHE",
    "LLAMA_CACHE",
    "TORCH_HOME",
    "UV_CACHE_DIR",
)

_RE_EXPORT_RUTAS_ENV = re.compile(r'^export\s+([A-Z0-9_]+)=(.*)$')


def ruta_rutas_env(home: str | os.PathLike | None = None) -> Path:
    """Ruta derivada de `rutas.env` que Brida regenera para los harnesses externos."""
    base = Path(home).expanduser() if home is not None else Path.home()
    return base / ".config" / "modelos-locales" / "rutas.env"


def _ruta_raices_json(home: str | os.PathLike | None = None) -> Path:
    indicada = os.environ.get("BRIDA_CONFIG_DIR")
    if indicada:
        return Path(indicada).expanduser() / "raices.json"
    base = Path(home).expanduser() if home is not None else Path.home()
    return base / ".config" / "brida" / "raices.json"


def _leer_raices_brida(raices_path: str | os.PathLike | None = None, *, home: str | os.PathLike | None = None) -> dict[str, str]:
    destino = Path(raices_path).expanduser() if raices_path is not None else _ruta_raices_json(home)
    try:
        datos = json.loads(destino.read_text(encoding="utf-8"))
    except (OSError, ValueError, TypeError):
        return {}
    if not isinstance(datos, dict):
        return {}
    return {k: v for k, v in datos.items() if isinstance(k, str) and isinstance(v, str) and v.strip()}


def rutas_entorno(
    raiz_modelos_ruta: str | os.PathLike | None = None,
    *,
    config: dict[str, Any] | None = None,
    raices: dict[str, str] | None = None,
    carpeta_personal_ruta: str | os.PathLike | None = None,
    home: str | os.PathLike | None = None,
) -> dict[str, str]:
    """Variables de almacenamiento derivadas exclusivamente de la configuración de Brida.

    Paridad con `RutasEntorno.derivar` de la app Swift. Orden de resolución:
    1. `raiz_modelos_ruta` si se indica explícitamente;
    2. el `troncal` de `almacenamiento.json` (`config` o `cargar()`);
    3. `nvme` de `raices` (o `raices.json`).
    Nunca lee `rutas.env`. Sin raíz configurada devuelve `{}` (fallo cerrado).
    """
    base: str | None = None
    hf_hub: str | None = None

    if raiz_modelos_ruta is not None:
        base = _normalizada(os.fspath(raiz_modelos_ruta))
        if isinstance(raices, dict) and isinstance(raices.get("hf_hub"), str):
            hf_hub = _normalizada(raices["hf_hub"])
    else:
        cfg = cargar(home=home) if config is None else config
        troncal = cfg.get("troncal") if isinstance(cfg, dict) else None
        if isinstance(troncal, dict) and troncal.get("ruta"):
            derivada = raiz_modelos(troncal.get("ruta"), carpeta_personal_ruta or home)
            if derivada is not None:
                base = str(derivada)
        if base is None:
            mapa = raices if raices is not None else _leer_raices_brida(home=home)
            if isinstance(mapa, dict) and isinstance(mapa.get("nvme"), str):
                base = _normalizada(mapa["nvme"])
                if isinstance(mapa.get("hf_hub"), str):
                    hf_hub = _normalizada(mapa["hf_hub"])
        elif isinstance(raices, dict) and isinstance(raices.get("hf_hub"), str):
            hf_hub = _normalizada(raices["hf_hub"])

    if not base:
        return {}
    limpia = base.rstrip("/")
    return {
        "MODELOS_LOCALES": f"{limpia}/models",
        "HF_HUB_CACHE": hf_hub or f"{limpia}/huggingface/hub",
        "HF_ASSETS_CACHE": f"{limpia}/huggingface/assets",
        "HF_XET_CACHE": f"{limpia}/huggingface/xet",
        "LLAMA_CACHE": f"{limpia}/llama.cpp",
        "TORCH_HOME": f"{limpia}/torch",
        "UV_CACHE_DIR": f"{limpia}/cache/uv",
    }


def _asignacion_rutas_env(linea: str) -> tuple[str, str] | None:
    """`export CLAVE="valor"  # comentario` → `(CLAVE, "  # comentario")`."""
    m = _RE_EXPORT_RUTAS_ENV.match(linea)
    if not m:
        return None
    clave, resto = m.group(1), m.group(2)
    if resto.startswith('"'):
        cierre = resto.find('"', 1)
        if cierre != -1:
            return clave, resto[cierre + 1:]
    return clave, ""


def aplicar_sobre_rutas_env(valores: dict[str, str], existente: str | None) -> str:
    """Genera o actualiza `rutas.env` preservando comentarios y variables ajenas (paridad con Swift)."""
    ordenadas = [(clave, valores[clave]) for clave in CLAVES_RUTAS_ENTORNO if clave in valores]
    if not existente:
        lineas = [
            "# Rutas únicas de modelos locales, generadas por Brida.",
            "# No editar a mano: el volumen de almacenamiento se cambia en Brida.",
            *[f'export {clave}="{ruta}"' for clave, ruta in ordenadas],
        ]
        return "\n".join(lineas) + "\n"

    vistas: set[str] = set()
    lineas_sal: list[str] = []
    for linea in existente.split("\n"):
        asig = _asignacion_rutas_env(linea)
        if asig is not None and asig[0] in valores:
            clave, cola = asig
            vistas.add(clave)
            lineas_sal.append(f'export {clave}="{valores[clave]}"{cola}')
        else:
            lineas_sal.append(linea)
    faltan = [(clave, ruta) for clave, ruta in ordenadas if clave not in vistas]
    if faltan:
        while lineas_sal and lineas_sal[-1] == "":
            lineas_sal.pop()
        lineas_sal.extend(f'export {clave}="{ruta}"' for clave, ruta in faltan)
        lineas_sal.append("")
    texto = "\n".join(lineas_sal)
    return texto if texto.endswith("\n") else texto + "\n"


def _escribir_atomico_0600(destino: Path, contenido: bytes) -> None:
    destino.parent.mkdir(parents=True, exist_ok=True)
    fd, temporal = tempfile.mkstemp(prefix=f".{destino.name}.", dir=str(destino.parent))
    try:
        with os.fdopen(fd, "wb") as fh:
            os.fchmod(fh.fileno(), 0o600)
            fh.write(contenido)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(temporal, destino)
    except OSError:
        if os.path.exists(temporal):
            os.unlink(temporal)
        raise


def _volumen_desde_raiz_modelos(
    raiz_modelos_str: str,
    carpeta_personal_ruta: str | os.PathLike | None = None,
) -> str:
    """Deriva la ruta del volumen troncal para `almacenamiento.json` a partir de `raices['nvme']`.

    Es la inversa de `raiz_modelos`: `<home>/Brida/AI` —y cualquier otra carpeta de la casa de la persona, que está
    en el disco del Mac— corresponde a `/`, `<volumen>/AI` corresponde a `<volumen>`, y las demás usan su punto de
    montaje o la propia ruta normalizada.
    """
    raiz_sistema = raiz_modelos("/", carpeta_personal_ruta)
    if raiz_sistema is not None and raiz_modelos_str == str(raiz_sistema):
        return "/"
    casa = _normalizada(os.fspath(carpeta_personal_ruta or carpeta_personal()))
    if casa is not None and raiz_modelos_str.startswith(casa + "/") \
            and _es_el_disco_del_mac((montaje_de(raiz_modelos_str) or {}).get("punto") or ""):
        return "/"
    ruta = Path(raiz_modelos_str)
    if ruta.name == "AI" and ruta.parent != Path("/"):
        return str(ruta.parent)
    punto = identidad_raiz(raiz_modelos_str).get("punto")
    return _normalizada(punto) or raiz_modelos_str


def _instalaciones(carpeta: str) -> set[str]:
    """Nombres de las carpetas de motores que hay en `carpeta`; vacío si no existe o no contesta."""
    from . import rutas
    entradas, _ = rutas.scandir_entradas_acotado(carpeta)
    return {nombre for nombre, clase in entradas if clase in ("d", "l") and not nombre.startswith(".")}


def runtimes_a_conservar(anterior: str, nueva: str) -> str | None:
    """La carpeta de motores en uso, si el cambio de almacén la dejaría atrás; ``None`` si vale la del nuevo.

    Se conserva cuando tiene algún motor que falta en la nueva: ni se reinstala ni se da por ausente lo que ya
    funciona. Una carpeta en red nunca se conserva: los motores se ejecutan siempre en este Mac.
    """
    if _comparable(anterior) == _comparable(nueva):
        return None
    real = realpath_seguro(anterior)
    if real is None or en_volumen_de_red(real):
        return None
    instalados = _instalaciones(anterior)
    return anterior if instalados and instalados - _instalaciones(nueva) else None


def _completar_raices(nuevas: dict[str, str], previas: dict[str, str], home: str | os.PathLike | None) -> dict[str, str]:
    """Las raíces que se escriben al cambiar de almacén: las pedidas más lo que la persona ya tenía.

    De lo declarado antes se conserva todo menos la caché y las salidas que colgaban del almacén anterior, que siguen
    al nuevo (paridad con `RaicesBackend.contenido` de la app). Sin `runtimes` declarada, se fija la que tiene los
    motores instalados si la carpeta por defecto del almacén nuevo es otra.
    """
    from . import rutas
    anterior = _normalizada(previas.get("nvme")) if previas.get("nvme") else None
    completas = {clave: ruta for clave, ruta in previas.items()
                 if not (clave in ("hf_hub", "generaciones") and anterior and ruta.startswith(anterior + "/"))}
    completas.update(nuevas)
    if "runtimes" not in completas:
        casa = os.fspath(home) if home is not None else None
        en_uso = rutas.runtimes_por_defecto(anterior or rutas.NVME_NO_MONTADO, casa)
        if conservada := runtimes_a_conservar(en_uso, rutas.runtimes_por_defecto(completas["nvme"], casa)):
            completas["runtimes"] = conservada
    return completas


CARPETAS_CON_MODELOS = (os.path.join("huggingface", "hub"), "models", "imagen", "packs")


def _tiene_modelos(biblioteca: str, hub: str | None, config: dict[str, Any]) -> bool:
    """¿Hay algo de la persona en esa biblioteca? La de un disco que ahora no se puede leer cuenta: volverá."""
    from . import rutas
    if identidad_raiz(biblioteca, config=config)["confianza"] in (DESCONECTADO, COLGADO):
        return True
    carpetas = [os.path.join(biblioteca, c) for c in CARPETAS_CON_MODELOS] + ([hub] if hub else [])
    return any(not nombre.startswith(".") for c in carpetas for nombre in rutas.scandir_nombres_acotado(c)[0])


def _asignacion_del_disco(ruta: str, config: dict[str, Any], casa: str | os.PathLike | None) -> dict[str, Any] | None:
    """El disco de `ruta` como se declara: el que ya lo estaba o, si está conectado, el que hay montado ahí."""
    if (declarada := declaracion_de(ruta, config=config)) is not None:
        return declarada
    identidad = identidad_raiz(ruta, config=config)
    if identidad["tipo"] == "local":
        punto = "/"
    elif identidad["tipo"] == "externo" and identidad["confianza"] == CONFLICTO:
        punto = identidad["punto"]
    else:
        return None
    identificador = _uuid_del_volumen(Path(punto))
    if identificador is None:
        return None
    nombre = nombre_del_disco_del_mac() if punto == "/" else os.path.basename(punto)
    return {"uuid": identificador, "nombre": nombre or "Almacenamiento", "ruta": punto}


def _declarar_lo_que_se_queda(cfg: dict[str, Any], antes: dict[str, Any], previas: dict[str, str],
                              nuevas: dict[str, str], casa: str | os.PathLike | None) -> bool:
    """Deja declarado en `cfg` lo que el cambio de almacén no se lleva; True si queda algo que declarar.

    - La biblioteca anterior, si tiene modelos: sigue en su sitio y se lee como una más (`bibliotecas`). Va sin
      `tipos`, así que no recibe nada nuevo.
    - El disco de cada raíz que se conserva, como la de los motores: sin declarar, ese disco no se puede usar.
    """
    previa = _normalizada(previas.get("nvme"))
    if previa is None and isinstance(antes.get("troncal"), dict) \
            and (derivada := raiz_modelos(antes["troncal"].get("ruta"), casa)) is not None:
        previa = str(derivada)
    nueva = _comparable(nuevas["nvme"])
    adicionales = []
    for adicional in cfg.get("adicionales") or []:
        if isinstance(adicional, dict) and "bibliotecas" in adicional:
            quedan = [b for b in adicional["bibliotecas"] or []
                      if isinstance(b, dict) and _comparable(str(b.get("raiz"))) not in (nueva, _comparable(previa or ""))]
            adicional = {**adicional, "bibliotecas": quedan}
            if not quedan:
                del adicional["bibliotecas"]
        if not isinstance(adicional, dict) or adicional.get("tipos") or adicional.get("bibliotecas"):
            adicionales.append(adicional)
    cfg["adicionales"] = adicionales

    def anotar(asignacion: dict[str, Any], biblioteca: dict[str, str] | None = None) -> None:
        for adicional in adicionales:
            volumen = adicional.get("volumen") if isinstance(adicional, dict) else None
            if isinstance(volumen, dict) and volumen.get("ruta") == asignacion.get("ruta"):
                break
        else:
            adicional = {"volumen": dict(asignacion), "tipos": []}
            adicionales.append(adicional)
        if biblioteca is not None:
            adicional["bibliotecas"] = [*(adicional.get("bibliotecas") or []), biblioteca]

    if previa is not None and _comparable(previa) != nueva:
        hub = _normalizada(previas.get("hf_hub"))
        propio = hub if hub and hub.startswith(previa + "/") and hub != os.path.join(previa, "huggingface", "hub") else None
        if _tiene_modelos(previa, propio, antes) and (disco := _asignacion_del_disco(previa, antes, casa)):
            anotar(disco, {"raiz": previa, **({"hf_hub": propio} if propio else {})})
    for clave, ruta in nuevas.items():
        if clave != "nvme" and ruta.startswith("/") and identidad_raiz(ruta, config=cfg)["tipo"] != "local" \
                and declaracion_de(ruta, config=cfg) is None and (disco := _asignacion_del_disco(ruta, antes, casa)):
            anotar(disco)
    return bool(adicionales)


def _apartar_copia_a_medias(raiz: str) -> None:
    """Lo que la app dejó a medias al copiar otra biblioteca aquí (`MigracionAlmacenamiento`) no es una biblioteca: sus
    carpetas incompletas taparían los modelos buenos. Vuelve a la carpeta oculta donde la app copia
    (`CambioTroncal.provisional`), que es quien la reanuda o la descarta. En el diario queda dicho que estuvo en su
    sitio: puede tener descargas de la persona, y la app no las borra."""
    diario = Path(raiz, ".brida-progreso.json")
    if not inaccesible(raiz) and diario.is_file():
        try:
            progreso = json.loads(diario.read_text(encoding="utf-8"))
        except ValueError:
            progreso = None   # dañado: la app lo rechaza y no toca la carpeta. Si no se puede leer, el cambio se detiene
        if isinstance(progreso, dict):
            _escribir_atomico_0600(diario, json.dumps({**progreso, "estuvoEnSuSitio": True}).encode("utf-8"))
        madre, nombre = os.path.split(raiz)
        os.rename(raiz, os.path.join(madre, f".{nombre}.brida-copia"))


def _crear_raiz_modelos(raiz: str) -> None:
    """Crea la carpeta de modelos si el disco elegido está disponible. Un almacén sin carpeta cuenta como no
    conectado, y en un Mac recién configurado nadie más la crearía."""
    punto = _volumen_de_la_ruta(raiz)
    if not inaccesible(raiz) and (punto == "/" or os.path.ismount(punto)):
        os.makedirs(raiz, exist_ok=True)


def cambiar_almacenamiento(
    raices: dict[str, str],
    *,
    config_path: str | os.PathLike | None = None,
    raices_path: str | os.PathLike | None = None,
    rutas_env_path: str | os.PathLike | None = None,
    home: str | os.PathLike | None = None,
    carpeta_personal_ruta: str | os.PathLike | None = None,
    actualizar_almacenamiento: bool | None = None,
    actualizar_rutas_env: bool = True,
    sincronizar_modulo_rutas: bool = True,
) -> dict[str, Any]:
    """Aplica atómicamente un cambio de almacenamiento en Brida con rollback completo ante fallo a mitad.

    Usado por `primera_ejecucion.guardar()` como vía única de escritura del backend:
    - Escribe `raices.json` con las raíces confirmadas y conserva las que no se indican, también los motores ya
      instalados (`_completar_raices`): cambiar de almacén no los da por ausentes.
    - Si `almacenamiento.json` tiene troncal (o se indica `config_path` / `actualizar_almacenamiento=True`),
      actualiza también ese `troncal` en el mismo compromiso para evitar cualquier split-brain entre
      `almacenamiento.json`, `raices.json` y `rutas.env`.
    - Declara en `almacenamiento.json` lo que el cambio no se lleva: la biblioteca anterior y el disco de los motores
      (`_declarar_lo_que_se_queda`). Si la persona no eligió troncal, no se inventa uno: la app guarda sus datos
      según el troncal y dejaría de verlos.
    - Regenera `rutas.env` (si `actualizar_rutas_env=True`) preservando comentarios y variables ajenas.
    - Sincroniza `rutas.recargar()` (si `sincronizar_modulo_rutas=True`) para que descargas y lectura
      en el proceso reflejen el nuevo almacenamiento al instante.
    - Crea la carpeta de modelos si falta y su disco está disponible.
    """
    if not isinstance(raices, dict) or not isinstance(raices.get("nvme"), str) or not raices["nvme"].strip():
        raise ValueError("raices debe incluir una ruta válida para nvme")
    raiz_modelos_str = _normalizada(raices["nvme"])
    if raiz_modelos_str is None:
        raise ValueError("la raíz nvme debe ser absoluta")

    destino_cfg = Path(config_path).expanduser() if config_path is not None else _ruta_configuracion(home)
    destino_raices = Path(raices_path).expanduser() if raices_path is not None else _ruta_raices_json(home)
    destino_env = Path(rutas_env_path).expanduser() if rutas_env_path is not None else ruta_rutas_env(home)

    previo_cfg = destino_cfg.read_bytes() if actualizar_almacenamiento is not False and destino_cfg.exists() else None
    previo_raices = destino_raices.read_bytes() if destino_raices.exists() else None
    previo_env = destino_env.read_bytes() if (actualizar_rutas_env and destino_env.exists()) else None

    previas = _leer_raices_brida(destino_raices)
    raices = _completar_raices(raices, previas, home)

    operaciones: list[tuple[Path, bytes | None, bytes]] = []
    troncal_resultado: dict[str, Any] | None = None

    cfg: dict[str, Any] = {}
    if previo_cfg:
        try:
            cfg = json.loads(previo_cfg.decode("utf-8"))
        except (UnicodeDecodeError, ValueError) as exc:
            raise ValueError(f"almacenamiento.json ilegible: {exc}") from exc
        if not isinstance(cfg, dict):
            raise ValueError("almacenamiento.json debe ser un objeto JSON")
    antes = json.loads(json.dumps(cfg))
    cambia_troncal = (
        actualizar_almacenamiento
        if actualizar_almacenamiento is not None
        else (config_path is not None or isinstance(cfg.get("troncal"), dict))
    )
    if cambia_troncal:
        ruta_vol = _volumen_desde_raiz_modelos(raiz_modelos_str, carpeta_personal_ruta or home)
        ident_vol = _uuid_del_volumen(Path(ruta_vol)) or f"local:{ruta_vol}"
        etiqueta = (Path(ruta_vol).name if ruta_vol != "/" else nombre_del_disco_del_mac()) or "Almacenamiento"
        cfg["troncal"] = {"uuid": ident_vol, "nombre": etiqueta, "ruta": ruta_vol}
        troncal_resultado = cfg["troncal"]
    escribe_cfg = actualizar_almacenamiento is not False and (
        _declarar_lo_que_se_queda(cfg, antes, previas, raices, carpeta_personal_ruta or home)
        or cambia_troncal or previo_cfg is not None)
    if escribe_cfg:
        cfg["version"] = 1
        cfg.setdefault("protegerDiscoInterno", False)
        nuevo_cfg = (json.dumps(cfg, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")
        operaciones.append((destino_cfg, previo_cfg, nuevo_cfg))

    if _comparable(raiz_modelos_str) != _comparable(_normalizada(previas.get("nvme")) or ""):
        _apartar_copia_a_medias(raiz_modelos_str)
    _crear_raiz_modelos(raiz_modelos_str)
    nuevo_raices = (json.dumps(raices, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    operaciones.append((destino_raices, previo_raices, nuevo_raices))
    valores_env = rutas_entorno(raiz_modelos_str, raices=raices)

    if actualizar_rutas_env and valores_env:
        nuevo_env = aplicar_sobre_rutas_env(
            valores_env,
            previo_env.decode("utf-8") if previo_env is not None else None,
        ).encode("utf-8")
        operaciones.append((destino_env, previo_env, nuevo_env))

    escritos: list[tuple[Path, bytes | None]] = []
    try:
        for destino, previo, contenido in operaciones:
            _escribir_atomico_0600(destino, contenido)
            escritos.append((destino, previo))
    except OSError:
        for destino, previo in reversed(escritos):
            if previo is None:
                if destino.exists():
                    destino.unlink()
            else:
                _escribir_atomico_0600(destino, previo)
        raise

    _vaciar_cache()
    if sincronizar_modulo_rutas:
        from . import rutas as _rutas_mod
        _rutas_mod.recargar(config_path=str(destino_raices), forzar=True)

    return {
        "troncal": troncal_resultado,
        "raiz_modelos": raiz_modelos_str,
        "variables": valores_env,
        "almacenamiento": str(destino_cfg) if escribe_cfg else None,
        "raices": str(destino_raices),
        "rutas_env": str(destino_env) if actualizar_rutas_env else None,
    }
