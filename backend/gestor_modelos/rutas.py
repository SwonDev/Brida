"""Rutas del gestor, con un modo aislado para las pruebas.

Con `GESTOR_PRUEBA=<carpeta>` todo lo que el gestor ESCRIBE (overrides, catálogos, servicios, LaunchAgents,
estado, caché de HF de las descargas, destino de imágenes y motores instalados) va a esa carpeta o a
`<espacio reservado de pruebas>` (por omisión `<Brida datos>/tmp/pruebas-gestor/`, configurable con
`GESTOR_TMP_PRUEBAS` (solo dentro del espacio reservado); así una prueba nunca toca el
overrides real, cuya escritura dispara `ai.gestor-modelos-app.modelos-autodetectar` → `modelos-sincronizar` (que acaba
copiando al otro equipo, si hay uno, por SSH). Lo que solo se LEE (pesos ya instalados, binarios de los motores actuales) sigue
siendo lo real.
"""

from __future__ import annotations

import atexit
import contextlib
import fcntl
import functools
import json
import os
import pwd
import re
import shutil
import errno
import secrets
import stat
import sys
import threading
import time
import types

# Antes de tocar cualquier ruta de un volumen: un recurso de red colgado bloquea stat/ismount/realpath (C1).
# Importar este módulo solo declara las sondas; la primera resolución de raíces las usa de forma perezosa.
from .almacenamiento_config import (CONECTADO, LOCAL, _es_el_disco_del_mac, _es_transporte, almacen_en_este_mac,
                                    aviso_sin_almacen, cargar, en_volumen_de_red, inaccesible,
                                    localidad, montaje_de, montajes, ruta_accesible, verificar_volumen)
from . import claves_motor, util
from . import borrado_temporales  # borrado robusto de los temporales de pruebas
from . import identidad

H = os.path.expanduser("~")

# --- Sondas sin red y con plazo --- Se consultan desde una operación que necesita las raíces, nunca durante la
# importación de `rutas.py`. La clasificación de montajes usa texto y, si tiene que tocar una carpeta, `stat` en un hilo
# con plazo. `access()` no se usa sobre carpetas de datos: en smbfs se queda colgado sin límite aunque `stat`, listar y
# escribir respondan al instante. La escritura se comprueba creando y borrando un temporal propio con plazo. Un hilo
# colgado en el núcleo no se puede matar: por eso cada ruta tiene como mucho una sonda en vuelo, cada montaje un tope
# propio (un montaje colgado no deja sin sondas a los demás) y el resultado se guarda poco tiempo. En un montaje de red
# se sondea antes su punto de montaje: si no contesta, sus carpetas salen `LENTO` sin abrir otro hilo, así que un
# recurso caído cuesta uno, no uno por carpeta.
PLAZO_SONDA_S = 1.0
PLAZO_ESCRITURA_S = 2.0
_TTL_SONDA_S = 5.0
_MAX_SONDAS_POR_MONTAJE = 4
_EDAD_RESTO_SONDA_S = 3600.0
SI, NO, LENTO = "si", "no", "lento"
_SONDAS: dict[tuple[str, str], tuple[float, str]] = {}
_EN_VUELO: dict[tuple[str, str], threading.Event] = {}
_VUELO_POR_MONTAJE: dict[str, int] = {}
_CERROJO_SONDAS = threading.Lock()
_BARRIDAS: set[str] = set()


class VolumenLento(OSError):
    """El almacenamiento de una carpeta no respondió dentro del plazo: lento o no accesible."""

    codigo = "volumen_lento"

    def __init__(self, ruta: str):
        super().__init__(errno.ETIMEDOUT, f"El almacenamiento de {ruta} no responde a tiempo: puede estar lento o "
                                          "desconectado. Revisa su conexión y vuelve a intentarlo.")
        self.ruta = ruta


def _sonda(tipo: str, ruta: str, accion, plazo: float) -> str:
    """Ejecuta `accion(ruta)` (devuelve SI o NO) en un hilo con `plazo`; LENTO si no termina a tiempo.

    El tope de hilos en vuelo es por montaje (punto de montaje de la tabla, por texto): las sondas colgadas de un
    recurso caído no agotan las de otro disco. Sin tabla, todas comparten el mismo tope."""
    clave = (tipo, ruta)
    grupo = (montaje_de(ruta) or {}).get("punto") or ""
    ahora = time.monotonic()
    with _CERROJO_SONDAS:
        guardada = _SONDAS.get(clave)
        if guardada is not None and ahora - guardada[0] < _TTL_SONDA_S:
            return guardada[1]
        if clave in _EN_VUELO or _VUELO_POR_MONTAJE.get(grupo, 0) >= _MAX_SONDAS_POR_MONTAJE:
            return LENTO   # la anterior sigue colgada (o su montaje ya tiene demasiadas): no se apila otro hilo
        hecho = threading.Event()
        _EN_VUELO[clave] = hecho
        _VUELO_POR_MONTAJE[grupo] = _VUELO_POR_MONTAJE.get(grupo, 0) + 1
    resultado: list[str] = []

    def ejecutar() -> None:
        try:
            resultado.append(accion(ruta))
        except OSError as error:
            resultado.append(LENTO if _es_transporte(error) else NO)
        finally:
            with _CERROJO_SONDAS:
                _EN_VUELO.pop(clave, None)
                restantes = _VUELO_POR_MONTAJE.get(grupo, 1) - 1
                if restantes > 0:
                    _VUELO_POR_MONTAJE[grupo] = restantes
                else:
                    _VUELO_POR_MONTAJE.pop(grupo, None)
                if resultado:
                    _SONDAS[clave] = (time.monotonic(), resultado[0])
            hecho.set()

    threading.Thread(target=ejecutar, name=f"brida-sonda-{tipo}", daemon=True).start()
    hecho.wait(plazo)
    return resultado[0] if resultado else LENTO


def _stat_responde(ruta: str) -> str:
    try:
        os.stat(ruta)
    except OSError as error:
        if _es_transporte(error):
            raise
        # Contestó (la carpeta no está o no hay permiso): el almacenamiento responde.
    return SI


def responde(ruta: str) -> bool:
    """¿Se puede tocar `ruta` sin abrir sockets y sin riesgo de colgar? Para lo que corre al importar.

    Un `stat` con plazo en un hilo: es E/S del núcleo, no una conexión del proceso, y sigue los enlaces, así que un
    enlace local hacia un montaje que no contesta tampoco cuelga el arranque. En un montaje de red se sondea antes su
    punto de montaje: si no contesta, todas sus rutas salen al momento de la caché y un recurso caído cuesta un solo
    plazo, no uno por carpeta."""
    texto = os.path.abspath(ruta)
    return _montaje_responde(texto) and _sonda("stat", texto, _stat_responde, PLAZO_SONDA_S) == SI


def _montaje_responde(ruta: str) -> bool:
    """En un montaje de red, ¿contesta su punto de montaje? (una sonda por recurso). Fuera de la red, sí."""
    if not en_volumen_de_red(ruta):
        return True
    punto = (montaje_de(ruta) or {}).get("punto")
    return not punto or punto == ruta or _sonda("stat", punto, _stat_responde, PLAZO_SONDA_S) == SI


def _crear_y_borrar(carpeta: str) -> str:
    temporal = os.path.join(carpeta, f".brida-sonda-{secrets.token_hex(8)}")
    try:
        fd = os.open(temporal, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    except (PermissionError, FileNotFoundError, NotADirectoryError, IsADirectoryError):
        return NO
    except OSError as error:
        if error.errno in (errno.EROFS, errno.EACCES, errno.EPERM, errno.ENOSPC, errno.EDQUOT):
            return NO
        raise
    os.close(fd)
    os.unlink(temporal)   # solo el temporal propio, creado con O_EXCL
    if carpeta not in _BARRIDAS:
        _BARRIDAS.add(carpeta)
        _barrer_restos(carpeta)
    return SI


def _barrer_restos(carpeta: str) -> None:
    """Borra temporales de sonda que dejó un proceso que salió entre crearlos y borrarlos (una vez por carpeta).

    Solo archivos normales (`lstat`, sin seguir enlaces) con el prefijo propio y más de una hora de antigüedad."""
    limite = time.time() - _EDAD_RESTO_SONDA_S
    try:
        with os.scandir(carpeta) as entradas:
            for entrada in entradas:
                if not entrada.name.startswith(".brida-sonda-"):
                    continue
                info = entrada.stat(follow_symlinks=False)
                # reloj: sin saber su edad no se borra
                if stat.S_ISREG(info.st_mode) and info.st_mtime < limite:
                    os.unlink(entrada.path)
    except OSError:
        pass   # el barrido es limpieza: nunca cambia la respuesta de la sonda


def sonda_escritura(carpeta: str) -> str:
    """¿Se puede escribir en `carpeta` (que existe)? SI, NO o LENTO (no respondió en `PLAZO_ESCRITURA_S`).

    Sustituye a `os.access(carpeta, W_OK)`: crea y borra un temporal propio con nombre aleatorio. En un montaje de
    red se sondea antes su punto de montaje; si no contesta, la carpeta no se toca. Caché de `_TTL_SONDA_S` segundos."""
    texto = os.path.abspath(carpeta)
    if not _montaje_responde(texto):
        return LENTO
    return _sonda("escritura", texto, _crear_y_borrar, PLAZO_ESCRITURA_S)


def _abrir_lectura(carpeta: str) -> str:
    with os.scandir(carpeta) as it:
        next(it, None)
    return SI


def sonda_lectura(carpeta: str) -> str:
    """¿Se puede listar `carpeta`? SI, NO o LENTO; sustituye a `os.access(carpeta, R_OK | X_OK)`."""
    texto = os.path.abspath(carpeta)
    if not _montaje_responde(texto):
        return LENTO
    return _sonda("lectura", texto, _abrir_lectura, PLAZO_SONDA_S)


def _abrir_archivo(ruta: str) -> str:
    with open(ruta, "rb") as f:
        f.read(1)
    return SI


def sonda_lectura_archivo(ruta: str) -> str:
    """¿Se puede leer el archivo? SI, NO o LENTO; sustituye a `os.access(ruta, os.R_OK)` para rutas
    que pueden estar en un volumen colgado."""
    texto = os.path.abspath(ruta)
    if not _montaje_responde(texto):
        return LENTO
    return _sonda("lectura-archivo", texto, _abrir_archivo, PLAZO_SONDA_S)


# --- Sondas acotadas para rutas que pueden estar en un volumen de red ---
# Las rutas locales se resuelven en el hilo actual, sin plazo ni caché: un cambio de permisos o un archivo que se va
# se ve al momento y una ruta local nunca da un falso LENTO por la contención de las sondas de red. Las de red pasan
# por `_sonda_con_valor`, que limita los hilos en vuelo por montaje y guarda la respuesta `_TTL_SONDA_S` segundos.
def _anotar_lento(avisos: list[str] | None, ruta: str) -> None:
    """Anota que `ruta` no respondió dentro del plazo, una sola vez por lista de avisos."""
    if avisos is None:
        return
    aviso = f"no respondió dentro del plazo ({ruta})"
    if aviso not in avisos:
        avisos.append(aviso)


def _anotar_sin_permiso(avisos: list[str] | None, ruta: str) -> None:
    """Anota que `ruta` contestó pero no se pudo leer, una sola vez por lista de avisos."""
    if avisos is None:
        return
    aviso = f"no se pudo leer «{ruta}»"
    if aviso not in avisos:
        avisos.append(aviso)


def _ruta_enlaza_a_red(texto: str) -> bool:
    """True si algún tramo de `texto` es un enlace local cuyo destino es un volumen de red."""
    actual = "/"
    for parte in [p for p in os.path.abspath(texto).split(os.sep) if p]:
        siguiente = os.path.join(actual, parte)
        try:
            if os.path.islink(siguiente):
                destino = os.readlink(siguiente)
                if not os.path.isabs(destino):
                    destino = os.path.join(actual, destino)
                destino = os.path.normpath(destino)
                if en_volumen_de_red(destino):
                    return True
                actual = destino
                continue
        except OSError:
            return False
        actual = siguiente
    return False


def _sonda_con_valor(tipo: str, ruta: str, accion, plazo: float, *, cache: bool = True, red: bool | None = None):
    """Ejecuta `accion(ruta)` y devuelve su valor (o NO/LENTO si falla o no contesta a tiempo).

    Las rutas locales se resuelven directamente. Solo las de red (o a las que un enlace local lleva a la red) abren
    un hilo con plazo, respetan el tope por montaje y guardan el resultado no LENTO en la caché de sondas: la caché
    nunca se aplica a una ruta local."""
    texto = os.path.abspath(ruta)
    if red is None:
        red = en_volumen_de_red(texto) or _ruta_enlaza_a_red(texto)
    guardar = cache and en_volumen_de_red(ruta)
    clave = (tipo, texto)
    ahora = time.monotonic()
    if guardar:
        with _CERROJO_SONDAS:
            guardada = _SONDAS.get(clave)
            if guardada is not None and ahora - guardada[0] < _TTL_SONDA_S:
                return guardada[1]
    if not red:
        try:
            resultado_local = accion(texto)
        except OSError as error:
            if _es_transporte(error):
                return LENTO
            resultado_local = NO
        if guardar:
            with _CERROJO_SONDAS:
                _SONDAS[clave] = (time.monotonic(), resultado_local)
        return resultado_local
    grupo = (montaje_de(texto) or {}).get("punto") or ""
    with _CERROJO_SONDAS:
        if clave in _EN_VUELO or _VUELO_POR_MONTAJE.get(grupo, 0) >= _MAX_SONDAS_POR_MONTAJE:
            return LENTO
        hecho = threading.Event()
        _EN_VUELO[clave] = hecho
        _VUELO_POR_MONTAJE[grupo] = _VUELO_POR_MONTAJE.get(grupo, 0) + 1
    resultado: list = []

    def ejecutar() -> None:
        try:
            resultado.append(accion(texto))
        except OSError as error:
            resultado.append(LENTO if _es_transporte(error) else NO)
        finally:
            with _CERROJO_SONDAS:
                _EN_VUELO.pop(clave, None)
                restantes = _VUELO_POR_MONTAJE.get(grupo, 1) - 1
                if restantes > 0:
                    _VUELO_POR_MONTAJE[grupo] = restantes
                else:
                    _VUELO_POR_MONTAJE.pop(grupo, None)
                if guardar and resultado and resultado[0] != LENTO:
                    _SONDAS[clave] = (time.monotonic(), resultado[0])
            hecho.set()

    threading.Thread(target=ejecutar, name=f"brida-sonda-{tipo}", daemon=True).start()
    hecho.wait(plazo)
    return resultado[0] if resultado else LENTO


def stat_acotado(ruta: str, *, seguir: bool = True) -> tuple[str, os.stat_result | None]:
    """`(estado, stat)` de `ruta` con plazo en red: SI con el `stat`, NO si no existe o no se puede leer y LENTO
    si el almacenamiento no contesta. Local: `os.stat`/`os.lstat` directo, sin hilo ni caché."""
    texto = os.path.abspath(ruta)
    if not _montaje_responde(texto):
        return LENTO, None
    accion = os.stat if seguir else os.lstat
    # Tipo propio: «stat» guarda en la misma caché un simple SI/NO (`_responde`), no el `os.stat_result`.
    resultado = _sonda_con_valor("stat-datos" if seguir else "lstat-datos", texto, accion, PLAZO_SONDA_S)
    if isinstance(resultado, os.stat_result):
        return SI, resultado
    return (NO if resultado == NO else LENTO), None


def realpath_acotado(ruta: str, plazo: float = PLAZO_SONDA_S) -> str | None:
    """`os.path.realpath` con plazo cuando la ruta o un enlace local llevan a la red; None si no contesta."""
    texto = os.path.abspath(ruta)
    if not _montaje_responde(texto):
        return None
    resultado = _sonda_con_valor("realpath", texto, os.path.realpath, plazo)
    if isinstance(resultado, str) and resultado not in (NO, LENTO):
        return resultado
    return None


def es_directorio_acotado(ruta: str) -> str:
    """SI si `ruta` es un directorio, NO si no lo es o no existe, LENTO si no contesta."""
    estado, info = stat_acotado(ruta)
    if estado != SI or info is None:
        return estado
    return SI if stat.S_ISDIR(info.st_mode) else NO


def es_archivo_acotado(ruta: str) -> str:
    """SI si `ruta` es un archivo regular, NO si no lo es o no existe, LENTO si no contesta."""
    estado, info = stat_acotado(ruta)
    if estado != SI or info is None:
        return estado
    return SI if stat.S_ISREG(info.st_mode) else NO


def _clase_entrada(info: os.stat_result) -> str:
    """Clase de una entrada de directorio por su `lstat`, sin seguir enlaces: «d», «f», «l» u «o»."""
    modo = info.st_mode
    if stat.S_ISLNK(modo):
        return "l"
    if stat.S_ISDIR(modo):
        return "d"
    if stat.S_ISREG(modo):
        return "f"
    return "o"


def _leer_entradas(carpeta: str, limite: int | None, entradas: list, plazo: float) -> str:
    """Lista `carpeta` con `scandir` y un `lstat` por entrada hasta el límite o el plazo, guardando lo leído."""
    fin = time.monotonic() + plazo
    try:
        with os.scandir(carpeta) as it:
            for entrada in it:
                if time.monotonic() >= fin:
                    return LENTO
                try:
                    info = os.lstat(entrada.path)
                except OSError as error:
                    if _es_transporte(error):
                        return LENTO
                    continue
                entradas.append((entrada.name, _clase_entrada(info)))
                if limite is not None and len(entradas) >= limite:
                    return SI
    except OSError as error:
        return LENTO if _es_transporte(error) else NO
    return SI


def scandir_entradas_acotado(carpeta: str, limite: int | None = None, *, plazo: float | None = None,
                             avisos: list[str] | None = None) -> tuple[list[tuple[str, str]], str]:
    """`(entradas, estado)` de listar `carpeta`: cada entrada es `(nombre, clase)` con la clase de `_clase_entrada`.

    Un listado lento no pierde lo ya leído: devuelve las entradas obtenidas dentro del plazo con `LENTO` y aviso.
    NO (sin permiso o inexistente) devuelve [] y `NO`. En red el listado corre en un hilo con el tope de sondas."""
    texto = os.path.abspath(carpeta)
    plazo = PLAZO_SONDA_S if plazo is None else plazo
    if not _montaje_responde(texto):
        _anotar_lento(avisos, texto)
        return [], LENTO
    entradas: list[tuple[str, str]] = []
    if not (en_volumen_de_red(texto) or _ruta_enlaza_a_red(texto)):
        estado = _leer_entradas(texto, limite, entradas, plazo)
        if estado == LENTO:
            _anotar_lento(avisos, texto)
        return entradas, estado
    clave = ("listado", texto)
    grupo = (montaje_de(texto) or {}).get("punto") or ""
    with _CERROJO_SONDAS:
        if clave in _EN_VUELO or _VUELO_POR_MONTAJE.get(grupo, 0) >= _MAX_SONDAS_POR_MONTAJE:
            _anotar_lento(avisos, texto)
            return [], LENTO
        hecho = threading.Event()
        _EN_VUELO[clave] = hecho
        _VUELO_POR_MONTAJE[grupo] = _VUELO_POR_MONTAJE.get(grupo, 0) + 1
    estado_final: list[str] = []

    def ejecutar() -> None:
        try:
            estado_final.append(_leer_entradas(texto, limite, entradas, max(plazo, 30.0)))
        finally:
            with _CERROJO_SONDAS:
                _EN_VUELO.pop(clave, None)
                restantes = _VUELO_POR_MONTAJE.get(grupo, 1) - 1
                if restantes > 0:
                    _VUELO_POR_MONTAJE[grupo] = restantes
                else:
                    _VUELO_POR_MONTAJE.pop(grupo, None)
            hecho.set()

    threading.Thread(target=ejecutar, name="brida-listado", daemon=True).start()
    hecho.wait(plazo)
    if not hecho.is_set():
        _anotar_lento(avisos, texto)
        return list(entradas), LENTO   # resultado parcial: lo leído antes del plazo
    estado = estado_final[0] if estado_final else LENTO
    if estado == LENTO:
        _anotar_lento(avisos, texto)
    return entradas, estado


def scandir_nombres_acotado(carpeta: str, limite: int | None = None, *, plazo: float | None = None,
                            avisos: list[str] | None = None) -> tuple[list[str], str]:
    """`(nombres, estado)` de `scandir_entradas_acotado`: los nombres leídos dentro del plazo y el estado."""
    entradas, estado = scandir_entradas_acotado(carpeta, limite, plazo=plazo, avisos=avisos)
    return [nombre for nombre, _clase in entradas], estado


def _modo_stat_permite(info: os.stat_result, permiso: int) -> bool:
    """True si los bits de modo del `stat` permiten `permiso` al uid/gid efectivos (sin resolver ACL)."""
    if os.geteuid() == 0:
        return True
    if info.st_uid == os.geteuid():
        bits = (info.st_mode >> 6) & 0o7
    elif info.st_gid == os.getegid() or info.st_gid in os.getgroups():
        bits = (info.st_mode >> 3) & 0o7
    else:
        bits = info.st_mode & 0o7
    pedidos = 0
    if permiso & os.R_OK:
        pedidos |= 0o4
    if permiso & os.W_OK:
        pedidos |= 0o2
    if permiso & os.X_OK:
        pedidos |= 0o1
    return bits & pedidos == pedidos


def permiso_ruta(ruta: str, permiso: int, *, archivo: bool = False, avisos: list[str] | None = None) -> str:
    """SI, NO o LENTO para leer (`R_OK`) o ejecutar (`X_OK`) `ruta` sin `os.access` en la red.

    `archivo=True` exige un archivo regular. Local: `realpath` y `os.access` directos. Red (o un enlace local que
    lleva a la red): `realpath_acotado` y los bits de modo de `stat_acotado`. La escritura va por `sonda_escritura`."""
    if permiso & os.W_OK:
        raise ValueError("el permiso de escritura se comprueba con sonda_escritura, no con permiso_ruta")
    texto = os.path.abspath(ruta)
    if not (en_volumen_de_red(texto) or _ruta_enlaza_a_red(texto)):
        real = os.path.realpath(texto)
        if archivo and not os.path.isfile(real):
            return NO
        return SI if os.access(real, permiso) else NO
    if not _montaje_responde(texto):
        return LENTO
    resuelta = realpath_acotado(texto)
    if resuelta is None:
        return LENTO
    estado, info = stat_acotado(resuelta)
    if estado != SI or info is None:
        return estado
    if archivo and not stat.S_ISREG(info.st_mode):
        return NO
    pedido = permiso | (os.X_OK if (permiso & os.R_OK and not archivo) else 0)
    if not _modo_stat_permite(info, pedido):
        if avisos is not None:
            clase = "ejecución" if permiso & os.X_OK else "lectura"
            aviso = f"sin permiso de {clase}: {texto}"
            if aviso not in avisos:
                avisos.append(aviso)
        return NO
    return SI


# Home de la cuenta (no depende de $HOME): con `GESTOR_PRUEBA` el HOME está aislado y los
# programas instalados se LEEN de aquí.
H_CANONICO = pwd.getpwuid(os.getuid()).pw_dir

# --- Raíces configurables --- `raices.json` vive en el directorio de configuración de Brida
# (`~/.config/brida/`, o el directorio indicado por `BRIDA_CONFIG_DIR`). Sin ese archivo, las
# raíces son los valores por defecto detectados: de esta máquina, idénticos a los de antes.
# Las pruebas aisladas (`GESTOR_PRUEBA`) ignoran el archivo: el aislamiento manda sobre la
# configuración.
CONFIG_DIR_RAICES = os.environ.get("BRIDA_CONFIG_DIR") or os.path.join(H, ".config", "brida")
RAICES_CONFIG = os.path.join(CONFIG_DIR_RAICES, "raices.json")
CLAVES_RAICES = ("nvme", "hf_hub", "runtimes", "generaciones", "estado")


class SinNvme(RuntimeError):
    """El almacenamiento de datos o su raíz no son usables para las escrituras (descargas, altas, temporales de pruebas)."""


class VolumenCaido(SinNvme):
    """El volumen de una ruta del gestor está desmontado o no contesta: ni se lee ni se escribe en ella."""


class RaicesInvalidas(RuntimeError):
    """raices.json inválido o una raíz no usable: el gestor no puede arrancar con ella."""


class EstadoPartido(RaicesInvalidas):
    """Hay estado público en el HOME y en el volumen y nada declara cuál es la raíz: no se elige ninguno a ciegas."""


# Nombre que nunca existe: el placeholder de una raíz no montada. Nadie lo crea; su padre es de solo lectura.
NVME_NO_MONTADO = "__nvme_no_montado__"


# --- Clasificación de nombres del estado ---
# Va antes de las raíces porque la raíz del estado depende de ella al importar (`estado_con_contenido`).
# Marca de una alta o revocación de firmas publicada y aún sin asentar (vive en el HOME, 0600).
TRANSACCION_FIRMAS_PENDIENTE = "firma-transaccion-pendiente.json"
_SUFIJOS_SECRETOS = (".key", ".pem", ".p12", ".token")
_PATRONES_SECRETOS = (
    "token", "credencial", "credenciales", "credential", "credentials", "secret", "secrets", "secreto",
    "secretos", "password", "passwd", "contrasena", "apikey", "clave",
)
# Registros públicos/de auditoría de firmas compartidos; las claves privadas, sello HMAC,
# tokens y cursor siguen en el HOME privado.
_REGISTROS_FIRMA_COMPARTIDOS = {
    "firma-brida.json",
    "firma-brida-auditoria.jsonl",
    "firma-nonces.json",
    "firma-operador.json",
}


def _registro_firma_compartido(nombre: str) -> bool:
    base = os.path.basename(nombre).lower()
    if base.endswith(".lock"):
        base = base[:-5]
    return base in _REGISTROS_FIRMA_COMPARTIDOS


def es_sensible(nombre: str) -> bool:
    """Clasifica material secreto que permanece en HOME; los registros de firma van al estado compartido."""
    base = (nombre[: -len(".lock")] if nombre.endswith(".lock") else nombre).lower()
    if _registro_firma_compartido(nombre):
        return False
    partes = set(base.replace(".", "-").replace("_", "-").split("-"))
    return (
        base.startswith("firma-")
        or base == "cursor.key"
        or base.endswith(_SUFIJOS_SECRETOS)
        or any(patron in partes for patron in _PATRONES_SECRETOS)
        or {"api", "key"} <= partes  # api_key.txt, api-key.json: el sufijo no es «.key»
    )


def nombre_opaco(nombre: str) -> bool:
    """Nombre del estado que nunca se lee ni se copia como estado público.

    Secretos (`es_sensible`), todo lo que empieza por «firma» (registros de firma, `firmas-privadas/`), las
    cuentas, los cerrojos y los archivos ocultos del sistema. Se decide solo por el nombre: quien lo usa no abre
    el archivo para clasificarlo.
    """
    base = os.path.basename(nombre).lower()
    return (
        es_sensible(base)
        or base.startswith("firma")
        or base.endswith(".lock")
        or base == "cuentas.json"
        or base == ".ds_store"
    )


def estado_con_contenido(carpeta: str) -> bool:
    """True si `carpeta` es un directorio real con estado público en su RAÍZ.

    Cuenta un archivo regular (no un enlace), con contenido (tamaño > 0), cuyo nombre no empieza por «.» ni lo
    reserva `nombre_opaco`. Solo se mira la raíz: es donde los lectores (la app, la barra, el panel) buscan
    `vigilante.json`, `detectados.json`… Las subcarpetas (`trabajos/`, cachés), las ocultas (`.metadata/`) y las
    opacas (`firmas-privadas/`) nunca bastan, así un HOME con restos no hace que la app lea un estado vacío o
    partido mientras el estado completo está en el volumen. Solo usa nombres y `lstat`: no abre ningún archivo,
    no sigue enlaces (los de compatibilidad de una migración al volumen no cuentan) y no lanza por permisos.
    La app tiene la misma regla (`RaizEstadoBrida.tieneContenido`).
    """
    if not responde(carpeta):   # también un enlace del disco del Mac hacia un recurso caído (sin red)
        return False
    try:
        if not stat.S_ISDIR(os.lstat(carpeta).st_mode):
            return False
        with os.scandir(carpeta) as it:
            entradas = list(it)
    except OSError:
        return False
    for entrada in entradas:
        if entrada.name.startswith(".") or nombre_opaco(entrada.name):
            continue
        try:
            info = entrada.stat(follow_symlinks=False)
        except OSError:
            continue
        if stat.S_ISREG(info.st_mode) and info.st_size > 0:
            return True
    return False


def _migracion_hecha(home: str) -> bool:
    """El registro de la migración al volumen (`migracion_estado`) dice «migrada». Solo lee ese JSON del HOME."""
    ruta = os.path.join(home, ".local", "state", "brida-migracion.json")
    try:
        with open(ruta, encoding="utf-8") as f:
            datos = json.load(f)
    except (OSError, ValueError):
        return False
    return isinstance(datos, dict) and datos.get("estado") == "migrada"


def _mensaje_estado_partido(home_estado: str, volumen_estado: str) -> str:
    """Texto accionable del conflicto: qué hay en cada lado y cómo elegir o unir (ambas vías funcionan)."""
    return (
        f"el estado de Brida está partido: hay estado público en el HOME ({home_estado}) y en el volumen "
        f"({volumen_estado}) y ninguno está declarado como raíz. Declara «estado» en {RAICES_CONFIG} con la carpeta "
        "que debe usarse, o une los dos con «python3 -m gestor_modelos.migracion_estado fusionar --origen <la otra> "
        "--destino <la elegida>» (informe en seco; añade --si para aplicar)."
    )


def estado_por_defecto(nvme: str, nvme_configurado: bool = True, aislar_estado: bool = False, home: str | None = None):
    """(ruta, origen) del estado cuando `raices.json` no declara «estado».

    El estado real es el que ya existe. Orden:
    1. migración al volumen hecha (registro `migrada`): el volumen, como dejó la migración;
    2. un estado en el HOME con contenido público en su raíz (ver `estado_con_contenido`): el HOME. Retirar el anclaje
       de `raices.json` no parte el estado ni vuelve a elegir el volumen por detrás. Si el volumen TAMBIÉN tiene
       contenido público en su raíz, ninguno de los dos es la raíz completa: se lanza `EstadoPartido` (fallo explícito
       con el mensaje para declarar «estado»). Un HOME ajeno y desechable con el volumen solo autodetectado no compite
       con el volumen real: ahí no hay conflicto;
    3. HOME ajeno (copia desechable) con el volumen solo autodetectado: estado aislado bajo ese HOME;
    4. el volumen.
    """
    home = home or H
    volumen = os.path.join(nvme, "estado", "modelos-motores")
    if _migracion_hecha(home):
        return volumen, "migrada"
    heredado = os.path.join(home, ".local", "state", "modelos-motores")
    if estado_con_contenido(heredado):
        aislado = aislar_estado and not nvme_configurado
        if not aislado and estado_con_contenido(volumen):
            raise EstadoPartido(_mensaje_estado_partido(heredado, volumen))
        return heredado, "home"
    if aislar_estado and not nvme_configurado:
        return os.path.join(home, ".local", "state", "modelos-motores-aislado"), "aislado"
    return volumen, "volumen"


def protege_disco_interno() -> bool:
    """`protegerDiscoInterno` de `almacenamiento.json`."""
    config = cargar()
    return isinstance(config, dict) and config.get("protegerDiscoInterno") is True


def runtimes_por_defecto(biblioteca: str, home: str | None = None) -> str:
    """Raíz `runtimes` por defecto para una biblioteca (tabla de C0); la única derivación de esa raíz.

    `<biblioteca>/runtimes` si la biblioteca está en un disco de este Mac o conectado a él. `~/AI/runtimes` si está
    en red —los motores se ejecutan siempre en este Mac—, si todavía no hay biblioteca (el marcador de «sin volumen»)
    o si la tabla de montajes no se puede leer (sin poder descartar la red, se elige el disco del Mac). Sin red: un
    enlace se resuelve solo si su almacenamiento contesta a la sonda con plazo. `home` sustituye la carpeta personal.
    """
    texto = os.path.abspath(biblioteca)
    real = os.path.realpath(texto) if responde(texto) else texto
    if NVME_NO_MONTADO in texto.split(os.sep) or not montajes() or en_volumen_de_red(real):
        return os.path.join(home or H, "AI", "runtimes")
    return os.path.join(biblioteca, "runtimes")


def bajo_disco_interno(ruta: str) -> bool:
    """True si `ruta` está en el disco del Mac. Sin red: decide con la tabla de montajes (texto).

    Lo que cuelga de `/Volumes/<nombre>` (tras resolver los enlaces, si su almacenamiento contesta) nunca es el disco
    del Mac: es un volumen externo, de red o desconectado. El alias «Macintosh HD» se resuelve a «/».
    """
    texto = os.path.abspath(ruta)
    real = os.path.realpath(texto) if responde(texto) else texto
    if real.split(os.sep)[1:2] == ["Volumes"]:
        return False
    montaje = montaje_de(real)
    return montaje is not None and not en_volumen_de_red(real) and _es_el_disco_del_mac(montaje.get("punto") or "")


def en_disco_protegido(ruta: str) -> bool:
    """¿Está en el disco del Mac y la persona lo ha protegido? Entonces no admite raíces de datos (C0)."""
    return protege_disco_interno() and bajo_disco_interno(ruta)


RUTA_INVALIDA, DISCO_PROTEGIDO = "ruta_invalida", "disco_interno_protegido"


def rechazo_de_biblioteca(ruta: str) -> str | None:
    """Por qué una carpeta no vale como biblioteca (`RUTA_INVALIDA` o `DISCO_PROTEGIDO`), o None si vale.

    Es la única regla: la usan la detección, la lectura de `raices.json`, la primera ejecución y la puesta en marcha. La
    app tiene su gemela en `RaizModelos.rechazo` y Rust en `RutasBrida::rechazo_de_biblioteca`; las tres pasan los casos
    de `bibliotecas.json`. Vale cualquier carpeta de cualquier disco (C0), pero no la raíz del disco ni una que cuelgue de
    la del sistema, donde no se puede escribir. Que exista, esté conectada o deje escribir se comprueba al usarla.
    """
    texto = os.path.expanduser(ruta.strip())
    if not os.path.isabs(texto) or ".." in texto.split(os.sep) or os.path.dirname(os.path.abspath(texto)) in ("/", "/Volumes"):
        return RUTA_INVALIDA
    return DISCO_PROTEGIDO if en_disco_protegido(texto) else None


def _bibliotecas_declaradas(config: dict | None = None) -> list[str]:
    """Bibliotecas (`<volumen>/AI`) de los volúmenes declarados en `almacenamiento.json`.

    Se pregunta a `almacenamiento_config`: el troncal primero y después los adicionales. Solo cuenta un
    volumen montado según la tabla del núcleo: no se toca ningún recurso (ni `stat` ni sonda), así que
    enumerar destinos no espera a la red. La detección valida el troncal antes de elegirlo; cada consumidor
    valida la identidad de los destinos adicionales cuando los usa. Un adicional sin `tipos` no es un destino: su disco
    solo conserva una biblioteca anterior o los motores.
    """
    from .almacenamiento_config import raiz_modelos

    config = cargar() if config is None else config
    if not isinstance(config, dict):
        return []
    asignaciones = []
    if isinstance(config.get("troncal"), dict):
        asignaciones.append(config["troncal"])
    for adicional in config.get("adicionales") or []:
        if isinstance(adicional, dict) and isinstance(adicional.get("volumen"), dict) and adicional.get("tipos") != []:
            asignaciones.append(adicional["volumen"])
    bibliotecas = []
    for asignacion in asignaciones:
        ruta = asignacion.get("ruta")
        if not isinstance(ruta, str) or not ruta.startswith("/"):
            continue
        montaje = montaje_de(ruta)
        if montaje is None:
            continue
        # Un volumen declarado que no está montado cae en el montaje «/» de la tabla del núcleo: no se
        # propone. Se decide sin tocar el volumen, así que un recurso de red caído tampoco cuelga.
        if (montaje.get("punto") or "/") == "/" and ruta != "/":
            continue
        biblioteca = raiz_modelos(ruta)
        if biblioteca is not None:
            bibliotecas.append(str(biblioteca))
    return bibliotecas


def _detectar_nvme(*, raiz_volumenes: str = "/Volumes", verificar_montaje=None,
                   declaradas: list[str] | None = None,
                   config_almacenamiento: dict | None = None) -> str:
    """Carpeta `AI` de la biblioteca de Brida (C0).

    La biblioteca prioriza el troncal declarado en `almacenamiento.json` cuando su montaje e identidad
    coinciden. Las asignaciones adicionales siguen disponibles como destinos declarados. Sin troncal configurado,
    la detección conserva el comportamiento anterior: usa una única biblioteca declarada o un único volumen
    montado con `AI` o `.brida-volumen`; si hay más de una opción, falla cerrada.
    Si no hay exactamente una, devuelve un placeholder que no existe: el gestor falla cerrado y ninguna
    escritura cae a `~/AI` ni a otro volumen. `declaradas` permite inyectar las bibliotecas declaradas en
    las pruebas; `config_almacenamiento` permite probar una configuración aislada sin leer la del HOME.
    """
    comprobar_montaje = verificar_montaje or os.path.ismount
    raiz_volumenes = os.path.abspath(raiz_volumenes)
    es_configuracion_real = raiz_volumenes == "/Volumes" and verificar_montaje is None and declaradas is None
    config = cargar() if config_almacenamiento is None and es_configuracion_real else config_almacenamiento

    # El troncal es la decisión explícita del usuario. Si está configurado pero desconectado, suplantado
    # o sin identidad verificable, no se elige un candidato ni un adicional como sustituto.
    troncal = config.get("troncal") if isinstance(config, dict) else None
    if isinstance(config, dict) and "troncal" in config and troncal is not None and not isinstance(troncal, dict):
        return os.path.join(raiz_volumenes, NVME_NO_MONTADO, "AI")
    if isinstance(troncal, dict):
        estado = verificar_volumen(troncal, config=config)
        if estado.get("estado") != CONECTADO:
            return os.path.join(raiz_volumenes, NVME_NO_MONTADO, "AI")
        from .almacenamiento_config import raiz_modelos

        raiz_validada = estado.get("raiz")
        if raiz_validada is None:
            return os.path.join(raiz_volumenes, NVME_NO_MONTADO, "AI")
        biblioteca = raiz_modelos(raiz_validada)
        return str(biblioteca) if biblioteca is not None else os.path.join(raiz_volumenes, NVME_NO_MONTADO, "AI")

    if declaradas is None:
        declaradas = _bibliotecas_declaradas(config) if config is not None else []
    if declaradas:
        # Declarar más de una biblioteca sin elegir `nvme` es una ambigüedad real: no se decide por azar.
        declaradas = [r for r in declaradas if rechazo_de_biblioteca(r) is None]
        if len(declaradas) == 1:
            return declaradas[0]
        if len(declaradas) > 1:
            return os.path.join(raiz_volumenes, NVME_NO_MONTADO, "AI")
    candidatos = []
    # En prueba aislada no se enumeran los volúmenes reales del Mac: la suite entera trabaja dentro de su sandbox.
    if PRUEBA and raiz_volumenes == "/Volumes":
        volumenes = []
    else:
        try:
            volumenes = sorted(os.listdir(raiz_volumenes))
        except OSError:
            volumenes = []
    for vol in volumenes:
        raiz_vol = os.path.join(raiz_volumenes, vol)
        if not responde(raiz_vol) or not comprobar_montaje(raiz_vol):
            continue
        marcador = os.path.join(raiz_vol, ".brida-volumen")
        if os.path.isdir(os.path.join(raiz_vol, "AI")) or os.path.exists(marcador):
            biblioteca = os.path.join(raiz_vol, "AI")
            if rechazo_de_biblioteca(biblioteca) is None:
                candidatos.append(biblioteca)
    if len(candidatos) == 1:
        return candidatos[0]
    return os.path.join(raiz_volumenes, NVME_NO_MONTADO, "AI")


def _normalizar_raiz(clave, valor, comprobar_existencia=True):
    if not isinstance(valor, str) or not valor.strip():
        raise RaicesInvalidas(f"la raíz «{clave}» debe ser una ruta absoluta (texto no vacío)")
    valor = os.path.expanduser(valor.strip())
    if not os.path.isabs(valor):
        raise RaicesInvalidas(f"la raíz «{clave}» debe ser una ruta absoluta: {valor}")
    if ".." in valor.split(os.sep):
        raise RaicesInvalidas(f"la raíz «{clave}» no puede contener «..»: {valor}")
    raiz = os.path.abspath(valor)
    # Una carpeta que ya no se podría elegir se sigue leyendo; con el disco del Mac protegido, no.
    if clave == "nvme" and rechazo_de_biblioteca(raiz) == DISCO_PROTEGIDO:
        raise RaicesInvalidas(
            f"la raíz «nvme» ({raiz}) está en el disco del Mac, que está protegido: desactiva la protección en "
            "Ajustes › Almacenamiento o elige otro volumen"
        )
    # Una raíz externa puede no existir porque su volumen está desconectado. Se conserva
    # como configuración diferida: las órdenes que necesitan el volumen fallarán al ejecutarse,
    # pero importar el backend y abrir el asistente seguirá siendo posible.
    partes = raiz.split(os.sep)
    if not responde(raiz):
        return raiz   # almacenamiento que no responde (o un enlace hacia él): igual que un volumen desconectado
    if len(partes) >= 3 and partes[1] == "Volumes":
        volumen = os.sep.join(partes[:3])
        if not os.path.exists(volumen) and not os.path.lexists(volumen):
            return raiz
    if os.path.exists(raiz):
        if not os.path.isdir(raiz):
            raise RaicesInvalidas(f"la raíz «{clave}» existe pero no es un directorio: {raiz}")
        return raiz
    if not comprobar_existencia:
        return raiz  # valor por defecto (p. ej. un volumen que no está montado): se valida en runtime
    ancestro = raiz
    while not os.path.isdir(ancestro):
        if os.path.lexists(ancestro):
            raise RaicesInvalidas(f"la raíz «{clave}» ({raiz}) no puede crearse: «{ancestro}» es un archivo")
        padre = os.path.dirname(ancestro)
        if padre == ancestro:
            break
        ancestro = padre
    # Sin `access()` (se cuelga en smbfs): un temporal propio con plazo. Si no contesta a tiempo, la raíz queda
    # diferida como la de un volumen desconectado y la orden que la necesite falla al usarla, sin colgar el arranque.
    escritura = sonda_escritura(ancestro) if os.path.isdir(ancestro) else NO
    if escritura in (SI, LENTO):
        return raiz
    raise RaicesInvalidas(
        f"la raíz «{clave}» ({raiz}) no existe y su ancestro ({ancestro}) no es escribible; no se puede crear"
    )


def _leer_raices_config(ruta):
    try:
        with open(ruta, encoding="utf-8") as f:
            datos = json.load(f)
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as e:
        raise RaicesInvalidas(f"no se puede leer o no es un JSON válido: {e}") from e
    if not isinstance(datos, dict):
        raise RaicesInvalidas(f"debe ser un objeto JSON con las raíces: {', '.join(CLAVES_RAICES)}")
    desconocidas = sorted(set(datos) - set(CLAVES_RAICES))
    if desconocidas:
        raise RaicesInvalidas(f"tiene claves desconocidas: {', '.join(desconocidas)}")
    return datos


def home_ajeno() -> bool:
    """True si `$HOME` no es el HOME de la cuenta: una ejecución aislada (pruebas de integración, overlays de fusión).

    Ese HOME es una copia desechable: si además el volumen solo está autodetectado (sin `raices.json` que lo
    declare), su estado compartido no puede coincidir con el registro real del volumen (ver `raices_efectivas`).
    """
    return os.path.realpath(H) != os.path.realpath(H_CANONICO)


def _resolver_raices_efectivas(config_path=None, *, aislar_estado=False):
    """Resuelve las cinco raíces: de `raices.json` si existe; si no, de valores por defecto detectados.

    `config_path` sustituye la ruta por defecto. Sin «estado» en el archivo manda `estado_por_defecto` (un estado del HOME
    con contenido gana al volumen). Con `aislar_estado` (HOME ajeno) y un volumen solo autodetectado (sin «nvme» en
    `raices.json`), el estado compartido por defecto cuelga de ese HOME y no del volumen real: un HOME desechable no
    comparte el registro de firmas con el real. Un «estado» o un «nvme» explícitos mandan. Lanza RaicesInvalidas con un
    error claro y en español si el archivo es inválido o alguna raíz no es usable. La ruta convencional del volumen (la de
    hoy) y las derivadas de ella no se exigen físicamente en import: sin archivo, un volumen que no esté montado sigue
    siendo válido para importar (la verificación de arranque es la de `exigir_nvme`).
    """
    ruta = config_path or RAICES_CONFIG
    try:
        cfg = _leer_raices_config(ruta)
        nvme_configurado = "nvme" in cfg
        nvme_detectado = cfg["nvme"] if nvme_configurado else _detectar_nvme()
        nvme = _normalizar_raiz(
            "nvme",
            nvme_detectado,
            comprobar_existencia=nvme_configurado,
        )
        hf_hub = _normalizar_raiz(
            "hf_hub",
            cfg.get("hf_hub", os.path.join(nvme, "huggingface", "hub")),
            comprobar_existencia=("hf_hub" in cfg) or nvme_configurado,
        )
        # Derivada de la biblioteca (tabla de C0): no se exige físicamente al importar; las órdenes que
        # escriben en ella la crean o fallan con su propio mensaje (igual que `hf_hub` sin configurar).
        runtimes = _normalizar_raiz(
            "runtimes",
            cfg.get("runtimes", runtimes_por_defecto(nvme)),
            comprobar_existencia=("runtimes" in cfg),
        )
        generaciones = _normalizar_raiz(
            "generaciones",
            cfg.get("generaciones", os.path.join(nvme, "generaciones")),
            comprobar_existencia=("generaciones" in cfg) or nvme_configurado,
        )
        # Estado compartido (trabajos, locks, cachés): el declarado en raices.json o, sin él, el que ya existe
        # (`estado_por_defecto`: HOME con contenido, migración hecha, volumen). Sin el volumen el import no falla
        # (ver exigir_nvme); cualquier uso del estado en él sí. Las claves van aparte (ESTADO_FIRMAS).
        # Solo sin «estado» declarado se consulta el estado que ya existe: un declarado manda aunque el HOME y el
        # volumen tengan contenido (no hay conflicto que resolver).
        try:
            if "estado" in cfg:
                estado_crudo = cfg["estado"]
            else:
                estado_crudo = estado_por_defecto(nvme, nvme_configurado, aislar_estado)[0]
            estado = _normalizar_raiz(
                "estado",
                estado_crudo,
                comprobar_existencia=("estado" in cfg) or nvme_configurado,
            )
        except EstadoPartido as e:
            # Las demás raíces (la del volumen incluida) sí son las configuradas: el migrador las necesita.
            e.raices = {"nvme": nvme, "hf_hub": hf_hub, "runtimes": runtimes, "generaciones": generaciones,
                        "estado": ESTADO_NO_DECLARADO}
            raise
    except EstadoPartido:
        raise
    except RaicesInvalidas as e:
        raise RaicesInvalidas(f"raices.json ({ruta}): {e}") from e
    return {
        "nvme": nvme,
        "hf_hub": hf_hub,
        "runtimes": runtimes,
        "generaciones": generaciones,
        "estado": estado,
    }


def raices_efectivas(config_path=None, *, aislar_estado=None):
    """Resuelve explícitamente una configuración o devuelve las raíces efectivas ya verificadas.

    Una llamada con `config_path` es una resolución independiente, útil para configuración aislada y pruebas. Sin
    ruta explícita, la verificación del troncal se hace de forma perezosa y se conserva una sola vez por proceso;
    `recargar()` vuelve a comprobarla cuando la configuración cambia.
    """
    if config_path is not None:
        return _resolver_raices_efectivas(
            config_path, aislar_estado=False if aislar_estado is None else aislar_estado)
    aislamiento = home_ajeno() if aislar_estado is None else aislar_estado
    if aislamiento != home_ajeno():
        return _resolver_raices_efectivas(aislar_estado=aislamiento)
    _asegurar_raices()
    if _RAICES_EXCEPCION is not None:
        raise _RAICES_EXCEPCION
    return dict(_RAICES)


# Importar el módulo no toca volúmenes: la raíz de producción se verifica al primer uso de una raíz efectiva.
NVME = os.path.join(os.sep, "Volumes", NVME_NO_MONTADO, "AI")


def raiz_datos() -> str | None:
    """Carpeta de datos persistente de Brida, con la misma regla que la app (`AlmacenBrida.base`).

    `BRIDA_DATA_ROOT` si está definida (desarrollo y E2E). Si no, el disco troncal configurado
    (`<troncal>/Brida/Datos`, la regla de `almacenamiento_config.raiz_datos`) o, sin troncal,
    `~/Library/Application Support/Brida`. Con el troncal declarado pero no disponible devuelve `None`:
    un dato propio de Brida no cae nunca al disco del Mac ni a una ruta que no exista.
    """
    directa = str(os.environ.get("BRIDA_DATA_ROOT") or "").strip()
    if directa:
        return os.path.abspath(os.path.expanduser(directa))
    from . import almacenamiento_config

    if not almacenamiento_config.cargar().get("troncal"):
        return os.path.join(almacenamiento_config.carpeta_personal(), "Library", "Application Support", "Brida")
    datos = almacenamiento_config.raiz_datos(almacenamiento_config.raiz_troncal())
    return str(datos) if datos is not None else None


def _raiz_tmp_de_desarrollo() -> str:
    """Temporales de desarrollo: `BRIDA_TMP`, o un `tmp` local; nunca un volumen de red ni el troncal de datos.

    Sin `BRIDA_TMP`, el sandbox de pruebas usaría `<volumen de datos>/tmp`, que hoy es el volumen de datos por SMB: ahí un
    `flock` da EOPNOTSUPP y la suite se cuelga. Se usa `<checkout>/tmp` si el checkout es local; si no, la carpeta
    compartida `/private/tmp/brida-pruebas`. Una `BRIDA_TMP` de red se rechaza con un error claro.

    Dentro de `Brida.app` no hay checkout: escribir ahí rompería su firma, y puede ser de solo lectura. Los temporales
    van a la caché de la persona.
    """
    en_entorno = os.environ.get("BRIDA_TMP")
    if en_entorno:
        if localidad(en_entorno) != LOCAL:
            raise RuntimeError(
                f"BRIDA_TMP ({en_entorno}) está en un volumen de red o no se pudo comprobar: "
                "los temporales de pruebas tienen que estar en el disco local"
            )
        return en_entorno
    checkout = os.path.realpath(os.path.join(os.path.dirname(__file__), "..", ".."))
    if checkout.endswith(".app/Contents/Resources"):
        return os.path.join(os.path.expanduser("~"), "Library", "Caches", "Brida", "tmp")
    if localidad(checkout) == LOCAL:
        return os.path.join(checkout, "tmp")
    return "/private/tmp/brida-pruebas"


BRIDA_TMP = _raiz_tmp_de_desarrollo()
NVME_PRUEBAS_BASE = os.path.join(BRIDA_TMP, "pruebas-gestor")


def _limpiar_cwd_seguro(destino: str, base: str) -> None:
    """Retira el cwd creado por este proceso solo si sigue vacío y dentro de su BRIDA_TMP."""
    try:
        actual = os.path.realpath(os.getcwd())
        destino_real = os.path.realpath(destino)
        dentro = os.path.commonpath((actual, destino_real)) == destino_real
    except (OSError, ValueError):
        dentro = False
    if dentro and os.path.isdir(base):
        os.chdir(base)
    borrado_temporales.borrar_carpeta_vacia(destino, base)


def cwd_seguro() -> str:
    """Devuelve un cwd propio de Brida, privado y no compartido con otros usuarios locales."""
    base = os.path.abspath(BRIDA_TMP)
    os.makedirs(base, mode=0o700, exist_ok=True)
    info_base = os.lstat(base)
    if (not stat.S_ISDIR(info_base.st_mode) or info_base.st_uid != os.getuid()
            or info_base.st_mode & 0o022):
        raise RuntimeError(f"BRIDA_TMP no es un directorio seguro: {base}")

    destino = os.path.join(base, "cwd-seguro")
    try:
        os.mkdir(destino, 0o700)
    except FileExistsError:
        pass
    else:
        atexit.register(_limpiar_cwd_seguro, destino, base)
    info = os.lstat(destino)
    if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid()
            or (info.st_mode & 0o777) != 0o700):
        raise RuntimeError(f"el directorio cwd de Brida no es privado: {destino}")
    return destino


def orden_python(modulo: str, *argumentos: str, interprete: str | None = None) -> list[str]:
    """Construye una orden aislada del cwd, con -P o con -I y una ruta de paquete confiable.

    `interprete` es el python que arranca el módulo (el de un runtime dedicado cuando lo hay);
    por defecto, el de esta instalación.
    """
    ejecutable = interprete or sys.executable
    # Los módulos propios viajan dentro de Brida.app: un .pyc escrito junto a ellos invalida su firma.
    sin_pyc = ["-B"] if modulo.split(".")[0] == "gestor_modelos" else []
    if sys.version_info >= (3, 11):
        return [ejecutable, "-P", *sin_pyc, "-m", modulo, *map(str, argumentos)]

    # -I ignora PYTHONPATH; añade la raíz confiable del paquete desde esta instalación
    # y ejecuta el módulo con runpy, sin reintroducir el cwd en sys.path.
    raiz_paquete = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
    codigo = (
        "import runpy,sys; "
        f"sys.path.insert(0,{raiz_paquete!r}); "
        f"modulo={modulo!r}; "
        "sys.argv=[modulo,*sys.argv[1:]]; "
        "runpy.run_module(modulo,run_name='__main__')"
    )
    return [ejecutable, "-I", *sin_pyc, "-c", codigo, *map(str, argumentos)]


def _raiz_pruebas() -> str:
    """`GESTOR_TMP_PRUEBAS` solo dentro del espacio reservado del volumen, o el espacio reservado del volumen.

    Sin volumen montado y sin configuración explícita de datos (`BRIDA_TMP`/`BRIDA_DATA_ROOT`/
    `BRIDA_PROJECT_ROOT`), el espacio reservado no existe: la operación falla ruidosamente en vez de
    escribir silenciosamente en el disco interno.
    """
    solicitada = os.path.realpath(os.environ.get("GESTOR_TMP_PRUEBAS", NVME_PRUEBAS_BASE))
    base = os.path.realpath(NVME_PRUEBAS_BASE)
    try:
        return solicitada if os.path.commonpath((solicitada, base)) == base else base
    except ValueError:
        return base


NVME_PRUEBAS = _raiz_pruebas()


def orden_propia(nombre: str) -> str:
    """Ruta de una orden de Brida: la que viaja con este paquete, en la app o en el repositorio.

    Es la única forma de localizarlas. `~/.local/bin` queda para las herramientas ajenas a Brida: nadie garantiza que
    esa carpeta exista. `GESTOR_BIN` manda, como `GESTOR_LIB` con el paquete: borradores y pruebas la usan.
    """
    carpeta = os.environ.get("GESTOR_BIN") or os.path.join(
        os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "bin")
    return os.path.join(carpeta, nombre)


def herramienta_app(nombre: str) -> str:
    """Ruta de un programa que viaja en la app junto a su Python (`uv`, `uvx`, el auxiliar de discos); puede no existir."""
    return os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))),
                        "herramientas", nombre)


# Programas que en un Mac sin Xcode existen en `/usr/bin`, pero solo abren el diálogo que ofrece instalarlo.
DE_XCODE = frozenset({"git", "cc", "c++", "clang", "clang++", "gcc", "g++", "make", "swift", "swiftc", "xcrun", "xcodebuild"})
_HERRAMIENTAS_DESARROLLO = False   # solo se recuerda el sí: se pueden instalar con Brida abierta


def herramientas_desarrollo() -> bool:
    """¿Están las herramientas de desarrollo de Apple? Sin ellas, `/usr/bin/git` y `/usr/bin/cc` existen, pero solo
    abren el diálogo que ofrece instalarlas."""
    global _HERRAMIENTAS_DESARROLLO
    if _HERRAMIENTAS_DESARROLLO:
        return True
    import subprocess
    try:
        r = subprocess.run(["/usr/bin/xcode-select", "-p"], capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return False
    _HERRAMIENTAS_DESARROLLO = r.returncode == 0 and os.path.isdir(r.stdout.strip())
    return _HERRAMIENTAS_DESARROLLO


app_contenedora = identidad.app_contenedora


# Donde macOS deja las apps instaladas. Lo que se ejecute desde otro sitio puede estar en una ruta temporal.
CARPETAS_APLICACIONES = ("/Applications", os.path.join(os.path.realpath(H_CANONICO), "Applications"))


# Identidad con la que se firmó la app. La escribe `empaquetar.sh` en el Info.plist, que la propia firma sella.
CLAVE_PLIST_IDENTIDAD = "BridaIdentidadFirma"
# `proyecto`: el certificado sin Apple con el que se publica Brida. macOS reconoce la app de una versión a otra, pero su llavero
# solo se fía de un equipo de Apple, así que las claves van en archivos, igual que en la copia sin certificado.
_VALOR_IDENTIDAD = {"equipo": re.compile(r"[A-Z0-9]{10}"), "certificado": re.compile(r"[0-9a-f]{40}"),
                    "proyecto": re.compile(r"[0-9a-f]{40}"), "adhoc": re.compile("")}
IDENTIDADES_SIN_LLAVERO = ("proyecto", "adhoc")


def identidad_firma(app: str | None) -> dict | None:
    """`{tipo, valor, identificador}` de la app: equipo de Apple, certificado propio, el del proyecto o ad hoc. None si no lo
    declara."""
    if not app:
        return None
    import plistlib
    try:
        with open(os.path.join(app, "Contents", "Info.plist"), "rb") as archivo:
            info = plistlib.load(archivo)
    except (OSError, ValueError, plistlib.InvalidFileException):
        return None
    declarada = info.get(CLAVE_PLIST_IDENTIDAD) if isinstance(info, dict) else None
    if not isinstance(declarada, dict):
        return None
    tipo, valor, identificador = declarada.get("tipo"), declarada.get("valor", ""), info.get("CFBundleIdentifier")
    patron = _VALOR_IDENTIDAD.get(tipo) if isinstance(tipo, str) else None
    if patron is None or not isinstance(valor, str) or not patron.fullmatch(valor) \
            or not isinstance(identificador, str) or not re.fullmatch(r"[A-Za-z0-9.-]{1,120}", identificador):
        return None
    return {"tipo": tipo, "valor": valor, "identificador": identificador}


def _prueba_aislada() -> str:
    solicitada = os.environ.get("GESTOR_PRUEBA")
    if solicitada is None:
        # Variable ausente (producción): estado real, como siempre.
        return ""
    if not solicitada.strip():
        # Definida pero vacía: aborta siempre, con o sin GESTOR_TEST_INTERNO.
        raise RuntimeError(
            "GESTOR_PRUEBA está definida pero vacía: las pruebas no pueden escribir "
            "el estado real; lanzar con una carpeta aislada o sin la variable"
        )
    real = os.path.realpath(os.path.abspath(os.path.expanduser(solicitada)))
    if not os.path.isdir(real):
        raise RuntimeError(f"GESTOR_PRUEBA no apunta a una carpeta existente: {real}")
    try:
        if os.path.commonpath((real, NVME_PRUEBAS)) == NVME_PRUEBAS:
            return real
    except ValueError:
        pass
    raise RuntimeError(f"GESTOR_PRUEBA debe estar dentro de {NVME_PRUEBAS}")


PRUEBA = _prueba_aislada()


def raiz_de_prueba_pedida() -> str | None:
    """`GESTOR_PRUEBA_RAIZ`, o su nombre antiguo `GESTOR_NVME_PRUEBA`: ignorarlo dejaría a un guion antiguo fuera de
    su aislamiento. Si están las dos, manda la nueva."""
    return os.environ.get("GESTOR_PRUEBA_RAIZ", os.environ.get("GESTOR_NVME_PRUEBA"))


def _nvme_de_prueba() -> str | None:
    """`GESTOR_PRUEBA_RAIZ=<carpeta>`: en una prueba aislada, el volumen de datos es una carpeta del propio sandbox.

    Solo mueve la raíz hacia DENTRO de `GESTOR_PRUEBA` (nunca hacia datos reales); fuera de una prueba aislada, o con una
    carpeta que no es una subcarpeta existente del sandbox, aborta. Existe para que un E2E de ranura opere solo sobre
    datos de la ranura y `firmas.raiz_ranura` pueda aceptar su firma. Sin la variable no cambia nada.
    """
    solicitada = raiz_de_prueba_pedida()
    if solicitada is None:
        return None
    if not PRUEBA:
        raise RuntimeError("GESTOR_PRUEBA_RAIZ solo se admite con GESTOR_PRUEBA (prueba aislada)")
    real = os.path.realpath(os.path.abspath(os.path.expanduser(solicitada)))
    sandbox = os.path.realpath(PRUEBA)
    if not os.path.isdir(real) or real == sandbox or os.path.commonpath((real, sandbox)) != sandbox:
        raise RuntimeError(f"GESTOR_PRUEBA_RAIZ debe ser una subcarpeta existente de GESTOR_PRUEBA: {real}")
    return real


# El volumen real de datos de Brida se resuelve al primer uso y una vez por proceso, nunca al importar: la raíz
# confiable de las ranuras (`firmas._raiz_ranuras_derivada`) se deriva de `nvme_real()` y nunca de
# `GESTOR_PRUEBA_RAIZ`, que apunta dentro de la ranura. Los nombres con
# guion bajo quedan fuera de `firmas._rutas_datos()`.
_NVME_REAL_PRUEBA: str | None = None


def _detectar_nvme_real() -> str:
    """Detección verificada del volumen real de datos: el troncal con identidad verificada o el único montaje
    con biblioteca. Las sondas son las de siempre y tienen plazo: un volumen bloqueado no cuelga la resolución.

    En la suite (prueba aislada con `GESTOR_PRUEBA_RAIZ`) el volumen de trabajo del sandbox (`NVME`) hace de
    volumen real: ninguna prueba toca el volumen del usuario ni enumera `/Volumes`. Las pruebas que simulan el
    volumen sustituyen esta función."""
    if PRUEBA and raiz_de_prueba_pedida():
        return NVME
    return _detectar_nvme()


def nvme_real() -> str:
    """El volumen real de datos de Brida (la `AI` de la biblioteca), resuelto al primer uso y una vez por proceso.

    En producción son las raíces ya verificadas (`_asegurar_raices`, una resolución por proceso) y nunca se
    deriva de `GESTOR_PRUEBA_RAIZ`. En prueba aislada es la detección verificada, sin tocar el resto de raíces
    del sandbox; en la suite el volumen del sandbox hace de volumen real para no tocar el del usuario, y las
    pruebas que simulan el volumen sustituyen `_detectar_nvme_real`. Si el volumen no se resuelve devuelve el
    marcador no montado: quien dependa de él debe fallar cerrado (ver `firmas._raiz_ranuras_derivada`)."""
    global _NVME_REAL_PRUEBA
    if not PRUEBA:
        _asegurar_raices()
        return NVME
    # Sin candado a propósito: las pruebas de esta rama son de un solo hilo, y `threading.Lock` no es
    # reentrante (`_asegurar_raices`, rama de producción, ya toma el suyo): un candado aquí sería interbloqueo.
    if _NVME_REAL_PRUEBA is None:
        _NVME_REAL_PRUEBA = _detectar_nvme_real()
    return _NVME_REAL_PRUEBA


NVME = _nvme_de_prueba() or NVME


def carpeta_models() -> str:
    """Carpeta `models/` de la biblioteca efectiva: la ÚNICA función que la compone.

    Nadie más une `models` a una raíz; el catálogo y la sincronización preguntan aquí. Se lee `NVME` en
    cada llamada para respetar el aislamiento de pruebas y una configuración que cambie en marcha. No confundir con
    `almacenamiento_config.raiz_modelos(volumen)`, que da la carpeta `AI` (la biblioteca) de un volumen.
    """
    _asegurar_raices()
    return os.path.join(NVME, "models")


def _base_nvme_pruebas() -> str:
    if PRUEBA:
        return os.path.join(NVME_PRUEBAS, "aislados", str(os.getpid()))
    return NVME_PRUEBAS


def _limpiar_scratch_aislado() -> None:
    """Borra al salir el scratch propio de este proceso dentro del espacio de pruebas.

    Todo proceso aislado (subproceso de la suite, envoltorio interno, CLI lanzado por las pruebas)
    crea `aislados/<pid>` al escribir caché de HF, runtimes o generaciones; sin esta limpieza se
    acumulan cientos de directorios al día. Es best-effort: si un hijo sigue escribiendo, el
    residuo queda y lo delata la guarda de residuos.
    """
    if not PRUEBA:
        return
    base = os.path.join(NVME_PRUEBAS, "aislados")
    borrado_temporales.borrar_arbol(os.path.join(base, str(os.getpid())))
    try:
        os.rmdir(base)   # solo si quedó vacía; un proceso concurrente la recrea a demanda
    except OSError:
        pass


if PRUEBA:
    atexit.register(_limpiar_scratch_aislado)


def dentro_nvme(ruta: str) -> bool:
    """Valida una ruta de las bibliotecas de la persona: la vigente, la caché de modelos elegida, que puede estar en
    otra carpeta, y las que se quedaron en su sitio al cambiar de almacén. En pruebas admite solo el scratch dedicado
    de pruebas. Con la ruta o la raíz en un almacenamiento que no responde, no (fallo cerrado, sin resolver nada)."""
    _asegurar_raices()
    if inaccesible(ruta):
        return False
    real = os.path.realpath(ruta)
    if PRUEBA:
        prueba = os.path.realpath(PRUEBA)
        try:
            if os.path.commonpath((real, prueba)) == prueba:
                return False
        except ValueError:
            pass
    from . import bibliotecas
    raices = [os.path.realpath(raiz) for raiz in bibliotecas.raices() if not inaccesible(raiz)]
    if PRUEBA:
        raices.append(os.path.realpath(NVME_PRUEBAS))
    for raiz in raices:
        try:
            if os.path.commonpath((real, raiz)) == raiz:
                return True
        except ValueError:
            continue
    return False


def aislado() -> bool:
    return bool(PRUEBA)


def _p(real: str, prueba: str) -> str:
    return os.path.join(PRUEBA, prueba) if PRUEBA else real


# Almacén neutro del proyecto: lo propio de Brida deja de depender del directorio heredado del
# ecosistema de harnesses (`~/.minimax`). La primera vez se copia el archivo heredado, sin
# borrarlo: ningún estado del usuario se pierde en la mudanza. Los archivos que genera otra
# herramienta (`mcode-catalogo`) se leen de la copia neutra si existe y, si no, del sitio heredado.
DIR_PROPIO = f"{H}/.gestor-modelos-app"
DIR_HEREDADO = f"{H}/.minimax"


def _heredar(nombre: str) -> None:
    if PRUEBA:
        return
    destino = os.path.join(DIR_PROPIO, nombre)
    origen = os.path.join(DIR_HEREDADO, nombre)
    if os.path.exists(destino) or not os.path.isfile(origen):
        return
    os.makedirs(DIR_PROPIO, exist_ok=True)
    try:
        shutil.copy2(origen, destino)
    except OSError:
        pass


def ruta_propia(nombre: str) -> str:
    """Archivo propio en el almacén neutro, heredando el de ~/.minimax la primera vez."""
    _heredar(nombre)
    return os.path.join(DIR_PROPIO, nombre)


AJUSTES_DE_MODELOS = "modelos-locales.overrides.json"


def _sumar_ajustes(propios: dict, heredados: dict) -> dict:
    """Los ajustes de los dos almacenes, modelo a modelo. Ante un choque vale el heredado, el que aplicaba el catálogo."""
    suma = {**propios, **heredados}
    for ident, vigente in heredados.items():
        previo = propios.get(ident)
        if not (isinstance(previo, dict) and isinstance(vigente, dict)):
            continue
        suma[ident] = {**previo, **vigente}
        if isinstance(previo.get("motores"), dict) and isinstance(vigente.get("motores"), dict):
            suma[ident]["motores"] = {**previo["motores"], **vigente["motores"]}
        if "motor_elegido" not in vigente:   # sumarlo cambiaría el motor con el que ya funciona
            suma[ident].pop("motor_elegido", None)
    return suma


def _unir_ajustes_de_modelos() -> None:
    """Reúne en el almacén neutro los ajustes por modelo que quedaron repartidos entre los dos.

    El alta los escribía en el neutro, y el catálogo y el menú usaban los heredados. Se unen una sola vez: repetirlo
    devolvería los modelos que se quiten después. Lo que tenía el neutro queda en `….antes-de-unir`, que además
    indica que ya está hecho, y el archivo heredado no se toca. Si alguno no se puede leer, no se cambia nada.
    """
    destino = os.path.join(DIR_PROPIO, AJUSTES_DE_MODELOS)
    origen = os.path.join(DIR_HEREDADO, AJUSTES_DE_MODELOS)
    hecho = destino + ".antes-de-unir"
    if PRUEBA or os.path.exists(hecho) or not os.path.isfile(origen):
        return
    try:
        with util.cerrojo(destino + ".lock"):
            if os.path.exists(hecho):
                return
            heredados = util.leer_json(origen)
            propios = util.leer_json(destino) if os.path.exists(destino) else {}
            if not isinstance(heredados, dict) or not isinstance(propios, dict):
                return
            copia = hecho + ".tmp"
            if not os.path.exists(copia):   # un intento cortado a medias ya la dejó: es la buena
                util.guardar_json(copia, propios)
            util.guardar_json(destino, _sumar_ajustes(propios, heredados))
            os.replace(copia, hecho)
    except OSError:
        pass


def ruta_ajustes_de_modelos() -> str:
    """Los ajustes por modelo, los mismos para quien los escribe y para quien los lee."""
    _unir_ajustes_de_modelos()
    return _p(ruta_propia(AJUSTES_DE_MODELOS), "overrides.json")


def ruta_propia_aislada(nombre: str) -> str:
    """Como `ruta_propia`, pero en pruebas va al sandbox: un archivo que la app escribe."""
    return _p(ruta_propia(nombre), nombre)


def ruta_compartida(nombre: str) -> str:
    """Archivo que genera otra herramienta del ecosistema: copia neutra si existe; si no, la heredada."""
    destino = os.path.join(DIR_PROPIO, nombre)
    return destino if os.path.exists(destino) else os.path.join(DIR_HEREDADO, nombre)


# Los escribe la app; el backend solo los lee: los programas que la persona o Brida conectaron y lo que guardó de X.
_DATOS_APP = f"{H}/Library/Application Support/Brida"
HARNESSES_CONECTADOS = _p(f"{_DATOS_APP}/Harnesses/decisiones.json", "harnesses-conectados.json")


def guardados_x() -> str | None:
    """Con los datos de Brida en otro disco están allí; `None` si ese disco no está conectado."""
    if PRUEBA:
        return os.path.join(PRUEBA, "guardados-x.json")
    datos = raiz_datos()
    return datos and os.path.join(datos, "X", "guardados.json")


# Etiqueta del proyecto para los LaunchAgent propios.
ETIQUETA = "ai.gestor-modelos-app"
# La que usaron las versiones anteriores en este Mac; None si nunca hubo otra.
ETIQUETA_HEREDADA = identidad.anterior("etiquetas")


def etiqueta_heredada(resto: str) -> str | None:
    """`resto` (`modelo.x`, `mcode-servidor`…) con la etiqueta de las versiones anteriores, si la hubo."""
    return f"{ETIQUETA_HEREDADA}.{resto}" if ETIQUETA_HEREDADA else None


def etiqueta_servicio(nombre: str) -> str:
    """La etiqueta con la que launchd conoce hoy esa tarea: la heredada solo mientras no se haya migrado."""
    vigente, antigua = f"{ETIQUETA}.{nombre}", etiqueta_heredada(nombre)
    if antigua and not os.path.isfile(os.path.join(AGENTES, vigente + ".plist")) \
            and os.path.isfile(os.path.join(AGENTES, antigua + ".plist")):
        return antigua
    return vigente


def migrar_agente(etiqueta: str) -> None:
    """La etiqueta nueva toma el relevo de la heredada `<anterior>.<resto>`: la descarga y retira su
    plist. El estado del servicio (catálogos, puertos, logs) no vive en el plist y se conserva."""
    if PRUEBA or aislado() or not etiqueta.startswith(ETIQUETA + "."):
        return
    antigua = etiqueta_heredada(etiqueta[len(ETIQUETA) + 1:])
    if antigua is None:
        return
    import subprocess
    try:
        subprocess.run(["launchctl", "bootout", f"gui/{os.getuid()}/{antigua}"], capture_output=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return  # Sin launchctl no se puede retirar la etiqueta vieja; se reintentará en la siguiente reconciliación.
    plist = os.path.join(AGENTES, antigua + ".plist")
    if os.path.isfile(plist):
        try:
            os.remove(plist)
        except OSError:
            pass


def esta_cargado(etiqueta: str) -> bool:
    """True si la etiqueta está cargada en launchd; `launchctl print` lo confirma.

    Con launchctl ausente o colgado no se puede afirmar que esté cargada: devuelve False y
    quien llama no fuerza nada (la carga se reintenta en la siguiente reconciliación)."""
    import subprocess
    try:
        estado = subprocess.run(["launchctl", "print", f"gui/{os.getuid()}/{etiqueta}"],
                                capture_output=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return estado.returncode == 0


def asegurar_cargado(ruta: str, etiqueta: str) -> None:
    """Garantiza que el servicio está cargado en launchd sin reiniciarlo si ya lo está.

    `launchctl print` indica si la etiqueta está cargada; si no lo está, `bootstrap` la carga.
    Idempotente: un servicio ya cargado no se toca (no se reinicia). Con launchctl ausente o
    colgado, no se fuerza nada: el plist queda en disco y la carga se reintenta en la siguiente
    reconciliación."""
    import subprocess
    try:
        estado = subprocess.run(["launchctl", "print", f"gui/{os.getuid()}/{etiqueta}"],
                                capture_output=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return
    if estado.returncode != 0:
        subprocess.run(["launchctl", "bootstrap", f"gui/{os.getuid()}", ruta], capture_output=True)


# Lo que mantiene `runtimes-locales` (llama.cpp, mlx-serve, Node, uv…): siempre en la carpeta personal, aunque la persona
# guarde sus modelos y los demás motores en otra. `motores.json` y la orden en Rust usan esa misma ruta.
RUNTIMES_LOCALES = os.path.join(_base_nvme_pruebas(), "runtimes-locales") if PRUEBA else f"{H}/AI/runtimes"
REGISTRO_RUNTIMES_LOCALES = _p(f"{H}/.minimax/runtimes-locales.json", "runtimes-locales.json")

OVERRIDES = ruta_ajustes_de_modelos()
CATALOGO = _p(ruta_compartida("modelos-locales.json"), "catalogo.json")
SERVICIOS = _p(f"{H}/.config/modelos-locales/servicios.json", "servicios.json")
AGENTES = _p(f"{H}/Library/LaunchAgents", "LaunchAgents")
RAICES_ERROR = None
# Estado partido (EstadoPartido): texto del conflicto. ESTADO apunta entonces a un placeholder que no existe: ni el
# HOME ni el volumen se usan como raíz, y exigir_nvme() lo dice antes de cualquier escritura.
ESTADO_PARTIDO = None
ESTADO_NO_DECLARADO = os.path.join(os.sep, "Volumes", NVME_NO_MONTADO, "estado-partido")
if PRUEBA:
    # Prueba aislada: no se consulta ninguna configuración ni montaje al importar.
    _RAICES = {
        "nvme": NVME,
        "estado": _p(os.path.join(H, ".local", "state", "modelos-motores"), "estado"),
        "runtimes": os.path.join(_base_nvme_pruebas(), "runtimes-locales"),
        "hf_hub": os.path.join(_base_nvme_pruebas(), "hub"),
        "generaciones": os.path.join(_base_nvme_pruebas(), "generaciones"),
    }
else:
    # Marcadores no operativos mientras no se use el almacenamiento; el primer acceso valida troncal e identidad.
    _RAICES = {
        "nvme": NVME,
        "estado": os.path.join(H, ".local", "state", "modelos-motores"),
        "runtimes": os.path.join(NVME, "runtimes-locales"),
        "hf_hub": os.path.join(NVME, "huggingface", "hub"),
        "generaciones": os.path.join(NVME, "generaciones"),
    }
NVME = _RAICES["nvme"]
ESTADO = _RAICES["estado"]
RUNTIMES = _RAICES["runtimes"]
HF_HUB = _RAICES["hf_hub"]
GENERACIONES = _RAICES["generaciones"]
_RAICES_EXCEPCION = None
_RAICES_INICIALIZADAS = bool(PRUEBA)
_RAICES_INICIALIZANDO = False
_CERROJO_RAICES = threading.Lock()


def _aplicar_raices(nuevas: dict[str, str]) -> None:
    """Actualiza juntas todas las rutas derivadas tras verificar una raíz completa."""
    global _RAICES, NVME, ESTADO, RUNTIMES, RUNTIMES_DEDICADOS, HF_HUB, GENERACIONES
    global IMAGEN, COMFYUI, DEDICADOS_EN_MAC, CATALOGO_IMAGEN, LOG_SPLASH, LOG_COMPARATIVA
    global OLLAMA_ROOT, OLLAMA_MODELS, OLLAMA_HOME, OLLAMA_TMP, OLLAMA_SMOKE
    global OMLX_ROOT, OMLX_BASE, OMLX_SERVE, OMLX_SSD_CACHE, OMLX_TMP, OMLX_SMOKE
    global SUSHI_ROOT, SUSHI_HOME, SUSHI_SERVE, SUSHI_SMOKE, UZU_ROOT, UZU_HOME, UZU_SERVE

    _RAICES = dict(nuevas)
    NVME = _RAICES["nvme"]
    ESTADO = _RAICES["estado"]
    RUNTIMES = _RAICES["runtimes"]
    HF_HUB = _RAICES["hf_hub"]
    GENERACIONES = _RAICES["generaciones"]
    CATALOGO_IMAGEN = _p(ruta_propia("modelos-imagen.json"), "modelos-imagen.json")
    LOG_SPLASH = _p(ruta_propia("splash-automatico.log"), "splash-automatico.log")
    LOG_COMPARATIVA = _p(ruta_propia("comparativa-motores.log"), "comparativa-motores.log")
    DEDICADOS_EN_MAC = bool(not PRUEBA and _troncal_de_red())
    RUNTIMES_DEDICADOS = RUNTIMES
    IMAGEN = f"{NVME}/imagen"
    COMFYUI = f"{NVME}/comfyui"
    OLLAMA_ROOT = os.path.join(RUNTIMES_DEDICADOS, "ollama-run")
    OLLAMA_MODELS = os.path.join(NVME, "ollama", "models")
    OLLAMA_HOME = os.path.join(OLLAMA_ROOT, "home")
    OLLAMA_TMP = os.path.join(OLLAMA_ROOT, "tmp")
    OLLAMA_SMOKE = os.path.join(NVME, "ollama", "smoke")
    OMLX_ROOT = os.path.join(RUNTIMES_DEDICADOS, "omlx-run")
    OMLX_BASE = os.path.join(OMLX_ROOT, "base")
    OMLX_SERVE = os.path.join(OMLX_ROOT, "servir")
    OMLX_SSD_CACHE = os.path.join(OMLX_ROOT, "ssd-cache")
    OMLX_TMP = os.path.join(OMLX_ROOT, "tmp")
    OMLX_SMOKE = os.path.join(NVME, "omlx", "gestor", "smoke")
    SUSHI_ROOT = os.path.join(NVME, "sushi")
    SUSHI_HOME = os.path.join(SUSHI_ROOT, "home")
    SUSHI_SERVE = os.path.join(SUSHI_ROOT, "servir")
    SUSHI_SMOKE = os.path.join(SUSHI_ROOT, "smoke")
    UZU_ROOT = os.path.join(RUNTIMES_DEDICADOS, "uzu-run")
    UZU_HOME = os.path.join(UZU_ROOT, "home")
    UZU_SERVE = os.path.join(UZU_ROOT, "servir")


def _asegurar_raices() -> None:
    """Verifica el almacenamiento al primer uso, una vez por proceso, sin sondearlo durante la importación."""
    global _RAICES_INICIALIZADAS, _RAICES_INICIALIZANDO, _RAICES_EXCEPCION
    global RAICES_ERROR, ESTADO_PARTIDO
    if _RAICES_INICIALIZADAS or PRUEBA:
        return
    with _CERROJO_RAICES:
        if _RAICES_INICIALIZADAS:
            return
        _RAICES_INICIALIZANDO = True
        try:
            RAICES_ERROR = None
            ESTADO_PARTIDO = None
            _RAICES_EXCEPCION = None
            try:
                nuevas = _resolver_raices_efectivas(aislar_estado=home_ajeno())
            except RaicesInvalidas as exc:
                RAICES_ERROR = str(exc)
                _RAICES_EXCEPCION = exc
                if isinstance(exc, EstadoPartido):
                    ESTADO_PARTIDO = str(exc)
                    nuevas = exc.raices
                else:
                    nvme_raiz = os.path.join(os.sep, "Volumes", "AI")
                    nuevas = {
                        "nvme": nvme_raiz,
                        "estado": os.path.join(H, ".local", "state", "modelos-motores"),
                        "runtimes": os.path.join(nvme_raiz, "runtimes-locales"),
                        "hf_hub": os.path.join(nvme_raiz, "huggingface", "hub"),
                        "generaciones": os.path.join(nvme_raiz, "generaciones"),
                    }
            _aplicar_raices(nuevas)
            _RAICES_INICIALIZADAS = True
        finally:
            _RAICES_INICIALIZANDO = False
# Carpeta privada de los secretos: el HOME en producción (`~/.local/state/modelos-motores`, preexistente),
# la carpeta privada del sandbox en modo prueba. La migración mueve al almacenamiento configurado solo el estado compartido y los
# registros públicos de firma; ningún secreto acaba en el volumen ni en la copia heredada del HOME. La constante
# refleja siempre la carpeta privada vigente, nunca un HOME ajeno.
FIRMAS_PRUEBA = os.path.join(PRUEBA, "firmas-privadas") if PRUEBA else ""
ESTADO_FIRMAS = FIRMAS_PRUEBA if PRUEBA else os.path.join(H, ".local", "state", "modelos-motores")
CARPETA_FIRMA_LOCAL = "firma-local"


@functools.cache
def firma_local() -> bool:
    """La app que contiene este código no está firmada por un equipo de Apple ni por un certificado de quien la usa.

    Guarda sus claves en archivos y no en el llavero, así que lleva aparte también sus registros de firma: no puede
    tocar ni degradar los de una Brida firmada que use la misma cuenta.
    """
    return not PRUEBA and (identidad_firma(app_contenedora()) or {}).get("tipo") in IDENTIDADES_SIN_LLAVERO
CATALOGO_IMAGEN = _p(ruta_propia("modelos-imagen.json"), "modelos-imagen.json")
# Mantén separados los motores históricos simulados de los runtimes nuevos dedicados al volumen. Los runtimes dedicados
# nuevos (Seed-VC, idol-sdk, haru-mlx…) van con sus cachés aisladas, para dejar limpio el disco interno. Sin su destino
# disponible, no se instalan. Un troncal de red lo controla otra máquina; lo que se ejecute desde él hereda su
# confianza. Con troncal de red, los runtimes dedicados se quedan en el disco del Mac (RUNTIMES) y en la red solo van
# datos. Por eso la guarda de instalación y de arranque pregunta por el DESTINO REAL (`motores.destino_instalable`), no
# por el volumen.
from .almacenamiento_config import troncal_de_red as _troncal_de_red  # noqa: E402
# Rapid-MLX conserva el indicador de troncal de HEAD para validar la raíz de sus ejecutables dedicados.
DEDICADOS_EN_MAC = bool(not PRUEBA and _troncal_de_red())
if PRUEBA:
    RUNTIMES_DEDICADOS = os.path.join(_base_nvme_pruebas(), "runtimes")
else:
    # La raíz elegida por el usuario manda también con biblioteca local o red; el valor por defecto de RUNTIMES
    # sigue siendo NVME/runtimes. DEDICADOS_EN_MAC conserva el contrato de los consumidores que validan ejecutables.
    RUNTIMES_DEDICADOS = RUNTIMES
# Ollama: el daemon y su HOME/temporales van CON el runtime (disco del Mac con troncal de red); sus modelos son
# datos y el humo se prepara junto a ellos, en el almacenamiento de datos (no se cambian esas guardas). En pruebas,
# todo se redirige a GESTOR_PRUEBA.
OLLAMA_ROOT = _p(os.path.join(RUNTIMES_DEDICADOS, "ollama-run"), "ollama")
# Los pesos son DATOS y viven en el almacén de datos: `entorno_ollama` toma este valor tal cual.
OLLAMA_MODELS = _p(os.path.join(NVME, "ollama", "models"), os.path.join(OLLAMA_ROOT, "models"))
OLLAMA_HOME = os.path.join(OLLAMA_ROOT, "home")
OLLAMA_TMP = os.path.join(OLLAMA_ROOT, "tmp")
OLLAMA_SMOKE = _p(os.path.join(NVME, "ollama", "smoke"), os.path.join(OLLAMA_ROOT, "smoke"))
# oMLX: base, modelos servidos, temporales y caché KV paginada son ESTADO DEL RUNTIME, así que viven con él (disco
# del Mac con troncal de red), no en el volumen de datos: sobre SMB la caché sería lentísima. El humo conserva su
# carpeta de datos. En pruebas, todo se redirige a GESTOR_PRUEBA.
OMLX_ROOT = _p(os.path.join(RUNTIMES_DEDICADOS, "omlx-run"), "omlx")
OMLX_BASE = os.path.join(OMLX_ROOT, "base")
OMLX_SERVE = os.path.join(OMLX_ROOT, "servir")
OMLX_SSD_CACHE = os.path.join(OMLX_ROOT, "ssd-cache")
OMLX_TMP = os.path.join(OMLX_ROOT, "tmp")
OMLX_SMOKE = _p(os.path.join(NVME, "omlx", "gestor", "smoke"), os.path.join(OMLX_ROOT, "smoke"))
# Tope de la caché KV paginada de oMLX: 20 GB por defecto, configurable, para que no crezca sin control en el disco
# interno. La limpieza la purga y el inventario de limpieza la declara. Se lee de `BRIDA_OMLX_CACHE_MAX` (un tamaño
# que entienda oMLX: 20GB, 512MB, 4GiB…); un valor inválido cae al de fábrica.
OMLX_CACHE_MAX_PREDETERMINADO = "20GB"
OMLX_CACHE_MAX = os.environ.get("BRIDA_OMLX_CACHE_MAX") or OMLX_CACHE_MAX_PREDETERMINADO
# MOTOR-SUSHI: Sushi escribe y lee su estado en `$HOME/.sushi` (`pull`, `serve`, avisos de versión y ajustes de
# modelo). Nunca bajo `~`: el servidor arranca con este HOME, y el pack y la carpeta de publicación viven al lado.
SUSHI_ROOT = _p(os.path.join(NVME, "sushi"), "sushi")
SUSHI_HOME = os.path.join(SUSHI_ROOT, "home")
SUSHI_SERVE = os.path.join(SUSHI_ROOT, "servir")
SUSHI_SMOKE = os.path.join(SUSHI_ROOT, "smoke")
# HOME propio de uzu (su caché y sus registros) y carpetas que publica como registro local. Es estado del runtime y
# va con él, como oMLX; los pesos siguen en el almacén de datos.
UZU_ROOT = _p(os.path.join(RUNTIMES_DEDICADOS, "uzu-run"), "uzu")
UZU_HOME = os.path.join(UZU_ROOT, "home")
UZU_SERVE = os.path.join(UZU_ROOT, "servir")
LOGS_SERVICIOS = _p(f"{H}/.config/modelos-locales/servicios", "servicios-logs")
# Logs de los automatismos (splash automático, comparativa de motores): dentro del estado, aislados.
LOG_SPLASH = _p(ruta_propia("splash-automatico.log"), "splash-automatico.log")
LOG_COMPARATIVA = _p(ruta_propia("comparativa-motores.log"), "comparativa-motores.log")
# Pesos: siempre en el almacenamiento configurado, también en pruebas (nunca en el disco del Mac salvo elección expresa).
IMAGEN = os.path.join(_base_nvme_pruebas(), "imagen") if PRUEBA else f"{NVME}/imagen"
# Salidas de las generaciones (con su sidecar) y la base de trabajo de ComfyUI (nodos, usuario, temporales y
# cachés): siempre en el almacenamiento configurado, nunca bajo ~.
COMFYUI = os.path.join(_base_nvme_pruebas(), "comfyui") if PRUEBA else f"{NVME}/comfyui"
# Lo que se lee del sistema real en los dos modos.
# En pruebas, estas dos raíces de datos van al sandbox: no se leen ni escriben las reales.
INSTANCIAS = _p(f"{H}/.config/modelos-locales/instancias.json", "modelos-locales/instancias.json")
USO = _p(f"{H}/.config/modelos-locales/uso", "modelos-locales/uso")
# El import no crea directorios (antes se hacía en modo prueba y rompía la consulta de solo lectura del
# CLI); la carpeta de INSTANCIAS la crea perezosamente quien la escribe. Constante única del auxiliar con
# acceso a volúmenes de almacenamiento (el resto la importa o la recibe).
ACCESO_NOMBRE_APP = "Acceso almacenamiento"
ACCESO_BUNDLE_ID = f"{identidad.POR_OMISION}.acceso-almacenamiento"
ACCESO_EJECUTABLE = "acceso-almacenamiento"
# El identificador que puede llevar uno ya instalado: rehacerlo con el nuevo perdería su permiso de macOS.
ACCESO_BUNDLE_ID_ANTERIOR = identidad.anterior("acceso_identificador")
# Auxiliar de versiones anteriores: sigue valiendo, con su permiso ya concedido, hasta que se migre.
ACCESO_APP_ANTERIOR = identidad.anterior("acceso_app")
ACCESO_EJECUTABLE_ANTERIOR = identidad.anterior("acceso_ejecutable")


def acceso(home: str | None = None) -> str:
    """Ruta del ejecutable del auxiliar «Acceso almacenamiento.app»."""
    base = os.path.expanduser(home) if home is not None else H
    return os.path.join(base, "Applications", f"{ACCESO_NOMBRE_APP}.app", "Contents", "MacOS", ACCESO_EJECUTABLE)


def acceso_anterior(home: str | None = None) -> str | None:
    """Ruta del ejecutable del auxiliar de versiones anteriores, si tuvieron uno con otro nombre."""
    if not ACCESO_APP_ANTERIOR or not ACCESO_EJECUTABLE_ANTERIOR:
        return None
    base = os.path.expanduser(home) if home is not None else H
    return os.path.join(base, "Applications", ACCESO_APP_ANTERIOR, "Contents", "MacOS", ACCESO_EJECUTABLE_ANTERIOR)


def dato_del_acceso(ejecutable: str, clave: str) -> str | None:
    """Un texto del `Info.plist` del auxiliar."""
    import plistlib
    try:
        with open(os.path.join(os.path.dirname(os.path.dirname(ejecutable)), "Info.plist"), "rb") as f:
            datos = plistlib.load(f)
    except (OSError, ValueError, plistlib.InvalidFileException):
        return None
    valor = datos.get(clave) if isinstance(datos, dict) else None
    return valor if isinstance(valor, str) and valor else None


def instalacion_del_acceso(ejecutable: str) -> str | None:
    """De qué Brida se fía el auxiliar: la carpeta de su backend, «firma» si es la de su mismo equipo, o `None` si es de
    los que abrían cualquier programa."""
    return dato_del_acceso(ejecutable, "BridaInstalacion")


def instalacion_de_la_app() -> list | None:
    """Distingue esta copia de Brida de otra puesta después en el mismo sitio, aunque sea la misma versión."""
    try:
        datos = os.stat(app_contenedora() or "")
    except OSError:
        return None
    return [datos.st_dev, datos.st_ino]


def marca_acceso_rechazado() -> str:
    """Guarda qué copia de Brida no quiso abrir el auxiliar (`acceso_almacenamiento.comprobar_apertura`)."""
    return _p(f"{H}/.config/modelos-locales/acceso-rechazado.json", "modelos-locales/acceso-rechazado.json")


def acceso_rechazado() -> bool:
    """El auxiliar exige que Brida.app esté entera: si le falta o le ha cambiado un archivo, no abre ninguna tarea."""
    marca = util.leer_json(marca_acceso_rechazado())
    return isinstance(marca, dict) and marca.get("instalacion") is not None \
        and marca["instalacion"] == instalacion_de_la_app()


def acceso_admite_esta_brida(ejecutable: str) -> bool:
    instalacion = instalacion_del_acceso(ejecutable)
    if instalacion == "firma":
        return BACKEND.endswith(".app/Contents/Resources/backend") and not acceso_rechazado()
    return instalacion is None or os.path.realpath(instalacion) == BACKEND


def argumento_ajeno(argumentos: list[str]) -> str | None:
    """Con el permiso de «Acceso almacenamiento», lo que un argumento manda ejecutar tiene que ser de Brida: el binario de
    una prueba sale de sus motores y la spec, de su estado. Devuelve el que no lo es."""
    if os.environ.get("BRIDA_ACCESO") != "1":
        return None
    propias = {"--binario": (RUNTIMES, RUNTIMES_DEDICADOS, os.path.join(H, "AI", "runtimes"), BACKEND),
               "--probar-spec": (os.path.dirname(estado("x")),)}
    for opcion, valor in zip(argumentos, [*argumentos[1:], ""]):
        if opcion not in propias:
            continue
        real = os.path.realpath(valor)
        # Una ruta con `~` o relativa se abriría en otro sitio del que aquí se comprueba.
        if not os.path.isabs(valor) or not any(real.startswith(os.path.realpath(c) + os.sep) for c in propias[opcion]):
            return f"{opcion} {valor}"
    return None


def acceso_instalado(home: str | None = None) -> str:
    """El auxiliar que hay que usar: el vigente o, si aún no se ha migrado, el anterior que ya funciona. Vacío si el que hay
    es de otra Brida: rechazaría las órdenes de esta."""
    vigente, anterior = acceso(home), acceso_anterior(home)
    if not os.path.isfile(vigente):
        return anterior if anterior and os.access(anterior, os.X_OK) else vigente
    return vigente if acceso_admite_esta_brida(vigente) else ""


BACKEND = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
ACCESO = acceso_instalado()


def recargar(config_path: str | None = None, *, forzar: bool = False) -> dict[str, str]:
    """Vuelve a resolver las raíces derivadas de la configuración de almacenamiento de Brida.

    Se llama cuando el almacenamiento cambia en Brida (sin reiniciar el proceso) para actualizar
    al instante las rutas de lectura y descarga (`NVME`, `HF_HUB`, `IMAGEN`, `COMFYUI`,
    `GENERACIONES`, `OLLAMA_MODELS`…). En modo prueba aislado no sobrescribe el sandbox salvo que
    se pida `forzar=True` (para pruebas explícitas de recarga sobre rutas temporales).
    """
    global RAICES_ERROR, ESTADO_PARTIDO, _RAICES_EXCEPCION, _RAICES_INICIALIZADAS
    if PRUEBA and not forzar:
        return {
            "nvme": NVME,
            "estado": ESTADO,
            "runtimes": RUNTIMES,
            "hf_hub": HF_HUB,
            "generaciones": GENERACIONES,
        }
    RAICES_ERROR = None
    ESTADO_PARTIDO = None
    _RAICES_EXCEPCION = None
    try:
        nuevas = _resolver_raices_efectivas(config_path=config_path, aislar_estado=home_ajeno())
    except RaicesInvalidas as exc:
        RAICES_ERROR = str(exc)
        _RAICES_EXCEPCION = exc
        if isinstance(exc, EstadoPartido):
            ESTADO_PARTIDO = str(exc)
        _RAICES_INICIALIZADAS = True
        raise
    _aplicar_raices(nuevas)
    _RAICES_INICIALIZADAS = True
    return dict(nuevas)
PATH_COMPLETO = f"{H}/.local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
# Lanza Python con el intérprete del control: el que viaja en la app o, desde el repositorio, el de desarrollo.
PYTHON_CONTROL = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "python-control")
# Desde el repositorio, el Python con huggingface_hub (uv tool); la app ya lo trae en su intérprete.
PYTHON_HF = f"{H}/.local/share/uv/tools/huggingface-hub/bin/python"
# Prefijo de los ítems del Llavero; las pruebas usan otro para no tocar las claves reales.
IDENTIFICADOR_APP = identidad.identificador(app_contenedora())
LLAVERO = f"{IDENTIFICADOR_APP}-prueba" if PRUEBA else IDENTIFICADOR_APP
# Donde pudieron guardarse las claves antes: se leen si no están en el vigente.
_APP_ANTERIOR = identidad.anterior("aplicacion")
LLAVERO_ANTERIOR = None if PRUEBA or _APP_ANTERIOR == LLAVERO else _APP_ANTERIOR


# Paradas deliberadas de servicios: cuando el usuario para un servicio a propósito, la marca vive
# en el estado de Brida y la autorreparación no lo revive hasta que el usuario lo vuelva a
# arrancar. En pruebas va al sandbox, como INSTANCIAS.
PARADAS_DELIBERADAS = _p(f"{H}/.config/modelos-locales/paradas-deliberadas.json",
                         "modelos-locales/paradas-deliberadas.json")


def _paradas_o_fallo() -> tuple[dict, str | None]:
    """(marcas, motivo): las paradas deliberadas (etiqueta → hora), o ({}, motivo) si el
    fichero existe pero no se puede leer. Un fichero ausente no es fallo: son «sin marcas»
    (la primera marca crea el fichero)."""
    try:
        with open(PARADAS_DELIBERADAS, encoding="utf-8") as fh:
            datos = json.load(fh)
    except FileNotFoundError:
        return {}, None
    except (OSError, ValueError) as fallo:
        return {}, f"no se pueden leer las paradas deliberadas ({fallo})"
    if not isinstance(datos, dict):
        return {}, "el fichero de paradas deliberadas no es un objeto JSON"
    return datos, None


def _leer_paradas() -> dict:
    """Marcas de parada deliberada (etiqueta → hora de la parada), o {} si no hay ninguna."""
    datos, _fallo = _paradas_o_fallo()
    return datos


def _ruta_cerrojo_paradas() -> str:
    """Cerrojo de las marcas de parada deliberada."""
    return os.path.join(os.path.dirname(PARADAS_DELIBERADAS), "paradas-deliberadas.lock")


@contextlib.contextmanager
def _cerrojo_paradas():
    """Lectura-modificación-escritura atómica de las marcas: dos escritores concurrentes
    (el servidor y el sincronizador) no pueden pisarse ni perder una marca."""
    os.makedirs(os.path.dirname(PARADAS_DELIBERADAS), exist_ok=True)
    with open(_ruta_cerrojo_paradas(), "a+", encoding="utf-8") as fh:
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)


class MarcasIlegibles(Exception):
    """El fichero de paradas deliberadas existe pero no se puede leer: no se
    sobrescribe, para no perder las marcas que contiene."""


def _escribir_paradas(datos: dict) -> None:
    """Escritura atómica de las marcas: a un .tmp y os.replace; un proceso que muere a mitad
    de la escritura nunca deja el fichero anterior truncado o roto."""
    temporal = PARADAS_DELIBERADAS + ".tmp"
    with open(temporal, "w", encoding="utf-8") as fh:
        json.dump(datos, fh, indent=2, ensure_ascii=False)
    os.replace(temporal, PARADAS_DELIBERADAS)


def marcar_parada_deliberada(etiqueta: str) -> None:
    """Registra que el usuario paró este servicio a propósito: la autorreparación no lo revive
    hasta que el usuario lo vuelva a arrancar.

    Si el fichero existente no se puede leer, no se sobrescribe: lanza `MarcasIlegibles` en
    vez de perder todas las marcas que contiene."""
    with _cerrojo_paradas():
        datos, fallo = _paradas_o_fallo()
        if fallo is not None:
            raise MarcasIlegibles(fallo)
        datos[etiqueta] = time.time()
        _escribir_paradas(datos)


def hay_parada_deliberada(etiqueta: str) -> bool:
    """True si el usuario paró este servicio a propósito y nadie lo ha vuelto a arrancar."""
    return etiqueta in _leer_paradas()


def olvidar_parada_deliberada(etiqueta: str) -> None:
    """Olvida la marca de parada deliberada: el usuario ha vuelto a arrancar el servicio.

    Todo arranque pedido por el usuario o por el uso real la olvida y va bajo el mismo
    cerrojo que marcar."""
    with _cerrojo_paradas():
        datos = _leer_paradas()
        if etiqueta not in datos:
            return
        datos.pop(etiqueta)
        if datos:
            _escribir_paradas(datos)
        else:
            try:
                os.remove(PARADAS_DELIBERADAS)
            except OSError:
                pass


class ServicioEnCurso(Exception):
    """El cerrojo del ciclo de un servicio no quedó libre dentro del plazo."""


# Plazos del cerrojo por servicio: el sincronizador y la autorreparación aplazan o saltan con
# un plazo corto; un arranque pedido espera a que termine una recarga corta antes de arrancar.
CERROJO_SERVICIO_S = 3.0
CERROJO_ARRANQUE_S = 30.0


def ruta_cerrojo_servicio(etiqueta: str) -> str:
    """Cerrojo del ciclo launchd de un servicio de modelo: lo toman los arranques pedidos y la
    recarga verificada; el sincronizador lo toma antes de cualquier bootout, para no tumbar un
    servicio que está arrancando. Vive junto al estado de los servicios."""
    return os.path.join(LOGS_SERVICIOS, f"servicio-{etiqueta}.lock")


@contextlib.contextmanager
def cerrojo_servicio(etiqueta: str, plazo: float = CERROJO_SERVICIO_S):
    """Sección crítica del ciclo launchd de un servicio. Lanza `ServicioEnCurso` si otro
    arranque o una recarga ya están en curso cuando vence el plazo."""
    ruta = ruta_cerrojo_servicio(etiqueta)
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "a+", encoding="utf-8") as fh:
        fin = time.monotonic() + plazo
        while True:
            try:
                fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= fin:
                    raise ServicioEnCurso(f"el servicio {etiqueta} está arrancando o recargándose") from None
                time.sleep(0.05)
        try:
            yield
        finally:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)


def es_marcador_no_montado(ruta: str) -> bool:
    """True si la ruta cuelga del marcador que `_detectar_nvme` devuelve cuando no hay volumen de datos."""
    return NVME_NO_MONTADO in os.path.abspath(ruta).split(os.sep)


def volumen_caido(ruta: str) -> str | None:
    """Por qué no se puede usar `ruta` ahora, con un texto para la persona; `None` si su volumen está disponible.

    No toca un recurso que no contesta (sonda con plazo) y distingue «desmontado» de «no está el archivo»: con el
    volumen fuera, macOS resuelve la ruta al disco del Mac y una lectura parecería un archivo que no existe. Tampoco
    vale otro disco montado en el sitio del configurado. Un volumen que nadie ha declarado no tiene con qué compararse y
    se usa."""
    from . import idioma
    from .almacenamiento_config import COLGADO, CONFLICTO, DESCONECTADO, identidad_raiz, nombre_visible, sin_elegir
    if es_marcador_no_montado(ruta):
        if sin_elegir():
            return idioma.texto("almacen.sin_elegir")
        return idioma.texto("volumen_no_conectado", nombre=nombre_visible("inicio"))
    if not responde(ruta) or inaccesible(ruta):
        return idioma.texto("volumen_no_responde", nombre=nombre_visible("inicio"))
    identidad = identidad_raiz(ruta)
    nombre = identidad.get("volumen") or nombre_visible("inicio")
    if identidad.get("confianza") == DESCONECTADO:
        return idioma.texto("volumen_no_conectado", nombre=nombre)
    if identidad.get("confianza") == COLGADO:
        return idioma.texto("volumen_no_responde", nombre=nombre)
    if identidad.get("confianza") == CONFLICTO and identidad.get("declarado"):
        return idioma.texto("volumen_otro_disco", nombre=nombre)
    return None


def exigir_volumen(ruta: str) -> None:
    """Lanza `VolumenCaido` con la causa si el volumen de `ruta` no está disponible."""
    causa = volumen_caido(ruta)
    if causa:
        raise VolumenCaido(causa)


def descarga_sin_almacen(raiz: str | None = None) -> str:
    """Por qué no se puede descargar sin el almacén y qué hacer para seguir, en el idioma de la orden."""
    from . import idioma
    from .almacenamiento_config import sin_elegir
    clave = "descarga_sin_carpeta" if almacen_en_este_mac(raiz or NVME) else "descarga_sin_elegir" if sin_elegir() else "descarga_sin_disco"
    return idioma.texto(clave, aviso=aviso_sin_almacen(raiz))


def exigir_nvme(*, ignorar_estado_partido: bool = False) -> None:
    """Las descargas y las altas paran si el almacenamiento configurado no está montado: nada de pesos fuera del volumen elegido.

    Sin la raíz configurada (o detectada) montada, la operación se detiene con un error accionable; nunca se escribe en el
    disco interno. Configurar «nvme» en raices.json debe ser un volumen de datos: una raíz bajo HOME está rechazada al
    importar (RaicesInvalidas).
    """
    _asegurar_raices()
    # El migrador es el remedio del estado partido: con `ignorar_estado_partido` solo exige el volumen (su destino).
    if ESTADO_PARTIDO and not ignorar_estado_partido:
        raise SinNvme(ESTADO_PARTIDO)
    if RAICES_ERROR and not ESTADO_PARTIDO:
        raise SinNvme("La configuración de la biblioteca no es válida: corrígela desde el asistente antes de continuar.")
    if es_marcador_no_montado(NVME) or (not ESTADO_PARTIDO and es_marcador_no_montado(ESTADO)):
        # Aunque alguien (root) creara esa carpeta, es el marcador de «sin volumen»: nunca es un destino.
        raise SinNvme(descarga_sin_almacen())
    if inaccesible(NVME):
        from . import idioma
        from .almacenamiento_config import nombre_visible
        raise SinNvme(idioma.texto("descarga_disco_no_responde", nombre=nombre_visible("inicio")))
    if not os.path.isdir(NVME):
        raise SinNvme(descarga_sin_almacen(NVME))
    exigir_volumen(NVME)


def carpeta_firmas() -> str:
    """Carpeta real de secretos: nunca el volumen ni una copia heredada."""
    return ESTADO_FIRMAS


def estado_firmas(nombre: str) -> str:
    """Ruta de un registro público de firma compartido o de un secreto local según su clasificación.

    Los registros públicos viven en el estado compartido del almacenamiento configurado. Los secretos viven siempre en
    `ESTADO_FIRMAS` (el HOME en producción, la carpeta privada del sandbox en modo prueba): la migración no los
    mueve ni deja copias suyas en `.heredado` o en el volumen. Sin certificado (`firma_local`), todo es privado.
    """
    _asegurar_raices()
    if nombre.startswith("firma-") and firma_local():
        return os.path.join(ESTADO_FIRMAS, CARPETA_FIRMA_LOCAL, nombre)
    if _registro_firma_compartido(nombre):
        return os.path.join(ESTADO, nombre)
    # En modo prueba los secretos sintéticos viven y mueren con el sandbox (nunca cuelgan de H, sea cual sea HOME).
    carpeta = FIRMAS_PRUEBA if PRUEBA else ESTADO_FIRMAS
    return os.path.join(carpeta, nombre)


def _en_sandbox_privado(ruta: str) -> bool:
    """En modo prueba: la propia carpeta privada del sandbox o algo dentro de ella."""
    return bool(FIRMAS_PRUEBA) and os.path.commonpath((FIRMAS_PRUEBA, ruta)) == FIRMAS_PRUEBA


def _dentro_de_home(ruta: str) -> bool:
    """Ruta privada con comprobación de propietario: bajo el HOME o, en modo prueba, bajo la carpeta privada del sandbox."""
    ruta = os.path.abspath(ruta)
    home = os.path.abspath(H)
    return (os.path.commonpath((home, ruta)) == home and ruta != home) or _en_sandbox_privado(ruta)


def es_ruta_privada_home(ruta: str) -> bool:
    """Indica si una ruta segura requiere comprobar propietario como secreto privado del HOME."""
    return _dentro_de_home(ruta)


def _abrir_directorio_absoluto_seguro(
    destino: str, *, crear: bool = False, modo: int = 0o700
) -> int:
    """Abre HOME canónico, el almacenamiento configurado o (en modo prueba) la carpeta privada del sandbox y recorre cada componente
    sin seguir enlaces. En el HOME y en el sandbox comprueba además el propietario de cada componente."""
    _asegurar_raices()
    import stat

    destino = os.path.abspath(destino)
    home = os.path.abspath(H)
    bajo_home = os.path.commonpath((home, destino)) == home and destino != home
    bajo_sandbox = _en_sandbox_privado(destino)
    estado = os.path.abspath(ESTADO)
    bajo_estado = os.path.commonpath((estado, destino)) == estado
    prueba = os.path.abspath(PRUEBA) if PRUEBA else ""
    bajo_estado_prueba = bool(prueba) and bajo_estado and os.path.commonpath((prueba, destino)) == prueba
    if not bajo_home and not bajo_sandbox and not bajo_estado:
        raise OSError("la ruta sensible queda fuera del HOME y del estado compartido")

    if bajo_home:
        if os.path.islink(home):
            raise OSError(f"{home} es un enlace simbólico; no escribo secretos")
        raiz = os.path.realpath(H)
        partes = os.path.relpath(destino, home).split(os.sep)
        fd = os.open(raiz, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
        actual = raiz
    elif bajo_sandbox:
        # Modo prueba: se ancla en el sandbox (ya canónico, existente y validado) y baja sin seguir enlaces.
        raiz = PRUEBA
        partes = os.path.relpath(destino, raiz).split(os.sep)
        fd = os.open(raiz, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
        actual = raiz
    elif bajo_estado_prueba:
        # El estado compartido también se redirige al sandbox; leerlo no debe sondear el volumen real.
        raiz = prueba
        partes = os.path.relpath(destino, raiz).split(os.sep)
        fd = os.open(raiz, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
        actual = raiz
    else:
        # La raíz compartida debe estar montada antes de abrir o crear cualquier componente.
        exigir_nvme()
        raiz = os.sep
        partes = [parte for parte in destino.split(os.sep) if parte]
        fd = os.open(
            os.sep, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
        )
        actual = os.sep

    try:
        for parte in partes:
            actual = os.path.join(actual, parte)
            try:
                siguiente = os.open(
                    parte,
                    os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC,
                    dir_fd=fd,
                )
            except FileNotFoundError:
                if not crear:
                    raise
                try:
                    os.mkdir(parte, modo, dir_fd=fd)
                except FileExistsError:
                    pass
                siguiente = os.open(
                    parte,
                    os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC,
                    dir_fd=fd,
                )
            except OSError as exc:
                if exc.errno in (errno.ELOOP, errno.ENOTDIR):
                    raise OSError(
                        f"{actual} es un enlace simbólico o no es directorio; no escribo datos sensibles"
                    ) from exc
                raise
            info = os.fstat(siguiente)
            if not stat.S_ISDIR(info.st_mode):
                os.close(siguiente)
                raise OSError(
                    f"{actual} no es un directorio para almacenar datos sensibles"
                )
            if (bajo_home or bajo_sandbox or bajo_estado_prueba) and info.st_uid != os.getuid():
                os.close(siguiente)
                raise OSError(f"{actual} no pertenece al usuario actual")
            os.close(fd)
            fd = siguiente
        if bajo_home or bajo_sandbox:
            # Al abrir la carpeta privada se corrige el modo, aunque ya exista con permisos más
            # abiertos. El archivo sigue siendo 0600; la carpeta no queda con los permisos
            # heredados de su creación.
            privado = FIRMAS_PRUEBA if bajo_sandbox else ESTADO_FIRMAS
            if os.path.normpath(destino) == os.path.normpath(privado):
                os.fchmod(fd, 0o700)
        return fd
    except BaseException:
        os.close(fd)
        raise


def _abrir_padre_sensible(ruta: str, *, crear: bool = True) -> tuple[int, str]:
    ruta = os.path.abspath(ruta)
    nombre = os.path.basename(ruta)
    if not nombre or nombre in (".", ".."):
        raise OSError("nombre de archivo sensible no válido")
    return _abrir_directorio_absoluto_seguro(os.path.dirname(ruta), crear=crear), nombre


def asegurar_firmas(
    *, crear: bool = True, corregir_modo: bool = True, nombre: str | None = None
) -> str:
    """Asegura el directorio privado del HOME o el compartido según el nombre del archivo."""
    carpeta = os.path.dirname(estado_firmas(nombre or "cursor.key"))
    fd = _abrir_directorio_absoluto_seguro(carpeta, crear=crear)
    try:
        info = os.fstat(fd)
        es_privada = _dentro_de_home(carpeta)
        if es_privada and info.st_uid != os.getuid():
            raise OSError("la carpeta de secretos no pertenece al usuario actual")
        # Solo la carpeta de secretos se fuerza a 0700. El estado compartido puede ser precisamente el objetivo de un
        # diagnóstico de permisos, también cuando está en el HOME: escribir una firma no debe cambiarlo por detrás.
        secretos = os.path.abspath(ESTADO_FIRMAS)
        if corregir_modo and es_privada and os.path.commonpath((secretos, os.path.abspath(carpeta))) == secretos:
            os.fchmod(fd, 0o700)
    finally:
        os.close(fd)
    return os.path.abspath(carpeta)


def escribir_sensible(ruta: str, contenido: str | bytes, modo: int = 0o600) -> None:
    """Único escritor de datos sensibles: recorrido no-follow, temporal 0600 y publicación atómica."""
    import secrets
    import stat

    fd_dir, nombre = _abrir_padre_sensible(ruta)
    temporal = f".{nombre}.{os.getpid()}.{secrets.token_hex(8)}.tmp"
    fd = None
    try:
        try:
            info = os.stat(nombre, dir_fd=fd_dir, follow_symlinks=False)
        except FileNotFoundError:
            info = None
        if info is not None:
            if stat.S_ISLNK(info.st_mode):
                raise OSError(
                    f"{os.path.abspath(ruta)} es un enlace simbólico; no escribo secretos a través de él"
                )
            if not stat.S_ISREG(info.st_mode):
                raise OSError(
                    f"{os.path.abspath(ruta)} no es un archivo regular para almacenar secretos"
                )
            if _dentro_de_home(ruta) and info.st_uid != os.getuid():
                raise OSError(f"{os.path.abspath(ruta)} no pertenece al usuario actual")
        fd = os.open(
            temporal,
            os.O_WRONLY
            | os.O_CREAT
            | os.O_TRUNC
            | os.O_NOFOLLOW
            | os.O_EXCL
            | os.O_CLOEXEC,
            0o600,
            dir_fd=fd_dir,
        )
        datos = (
            contenido.encode("utf-8")
            if isinstance(contenido, str)
            else bytes(contenido)
        )
        with os.fdopen(fd, "wb", closefd=True) as archivo:
            fd = None
            os.fchmod(archivo.fileno(), modo)
            archivo.write(datos)
            archivo.flush()
            os.fsync(archivo.fileno())
        try:
            info = os.stat(nombre, dir_fd=fd_dir, follow_symlinks=False)
        except FileNotFoundError:
            info = None
        if info is not None and stat.S_ISLNK(info.st_mode):
            raise OSError(
                f"{os.path.abspath(ruta)} es un enlace simbólico; no escribo secretos a través de él"
            )
        os.replace(temporal, nombre, src_dir_fd=fd_dir, dst_dir_fd=fd_dir)
        os.fsync(fd_dir)
    finally:
        if fd is not None:
            os.close(fd)
        try:
            os.unlink(temporal, dir_fd=fd_dir)
        except FileNotFoundError:
            pass
        os.close(fd_dir)


def abrir_cerrojo_sensible(ruta: str) -> int:
    """Crea/abre un lock estable usando descriptores de directorio validados sin seguir enlaces."""
    import stat

    fd_dir, nombre = _abrir_padre_sensible(ruta)
    try:
        fd = os.open(
            nombre,
            os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC,
            0o600,
            dir_fd=fd_dir,
        )
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or (
            _dentro_de_home(ruta) and info.st_uid != os.getuid()
        ):
            os.close(fd)
            raise OSError(f"{os.path.abspath(ruta)} no es un lock regular propio")
        os.fchmod(fd, 0o600)
        return fd
    finally:
        os.close(fd_dir)


def reemplazar_sensible(origen: str, destino: str) -> None:
    """Publica un temporal sensible dentro del mismo directorio sin seguir enlaces."""
    import stat

    padre_origen = os.path.dirname(os.path.abspath(origen))
    padre_destino = os.path.dirname(os.path.abspath(destino))
    if padre_origen != padre_destino:
        raise OSError("el temporal y el destino sensible deben compartir directorio")
    fd_dir, nombre_origen = _abrir_padre_sensible(origen, crear=False)
    try:
        nombre_destino = os.path.basename(os.path.abspath(destino))
        origen_info = os.stat(nombre_origen, dir_fd=fd_dir, follow_symlinks=False)
        if not stat.S_ISREG(origen_info.st_mode):
            raise OSError(
                f"{os.path.abspath(origen)} no es un archivo temporal regular"
            )
        try:
            destino_info = os.stat(nombre_destino, dir_fd=fd_dir, follow_symlinks=False)
        except FileNotFoundError:
            destino_info = None
        if destino_info is not None and stat.S_ISLNK(destino_info.st_mode):
            raise OSError(
                f"{os.path.abspath(destino)} es un enlace simbólico; no publico datos sensibles"
            )
        os.replace(nombre_origen, nombre_destino, src_dir_fd=fd_dir, dst_dir_fd=fd_dir)
        os.fsync(fd_dir)
    finally:
        os.close(fd_dir)


def eliminar_temporal_sensible(ruta: str) -> None:
    """Retira solo el nombre temporal indicado, anclado a su directorio no-follow."""
    fd_dir, nombre = _abrir_padre_sensible(ruta, crear=False)
    try:
        try:
            os.unlink(nombre, dir_fd=fd_dir)
        except FileNotFoundError:
            return
        os.fsync(fd_dir)
    finally:
        os.close(fd_dir)


def leer_sensible(ruta: str) -> bytes:
    """Lee un archivo sensible regular y propio sin seguir enlaces."""
    import stat

    fd_dir, nombre = _abrir_padre_sensible(ruta, crear=False)
    try:
        fd = os.open(nombre, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC, dir_fd=fd_dir)
        try:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or (
                _dentro_de_home(ruta) and info.st_uid != os.getuid()
            ):
                raise OSError(
                    f"{os.path.abspath(ruta)} no es un archivo regular propio"
                )
            with os.fdopen(fd, "rb", closefd=True) as archivo:
                fd = -1
                return archivo.read()
        finally:
            if fd >= 0:
                os.close(fd)
    except OSError as exc:
        if getattr(exc, "errno", None) == errno.ELOOP:
            raise OSError(
                f"{os.path.abspath(ruta)} es un enlace simbólico; no leo secretos a través de él"
            ) from exc
        raise
    finally:
        os.close(fd_dir)


def validar_archivos_sensibles() -> None:
    """Rechaza enlaces finales en la carpeta privada antes de iniciar una migración al volumen."""
    import stat

    carpeta = asegurar_firmas()
    fd_dir = _abrir_directorio_absoluto_seguro(carpeta, crear=False)
    try:
        for nombre in os.listdir(fd_dir):
            if not es_sensible(nombre):
                continue
            info = os.stat(nombre, dir_fd=fd_dir, follow_symlinks=False)
            if stat.S_ISLNK(info.st_mode):
                raise OSError(
                    f"{os.path.join(carpeta, nombre)} es un enlace simbólico; no migro ni escribo secretos"
                )
            if stat.S_ISREG(info.st_mode):
                leer_sensible(os.path.join(carpeta, nombre))
    finally:
        os.close(fd_dir)


def estado(nombre: str) -> str:
    """Ruta de un archivo del estado. No crea nada ni falla al importar.

    Los secretos clasificados por `es_sensible` quedan en HOME; los registros de firma compartidos y el resto
    del estado van a `ESTADO`: la raíz que resuelve `estado_por_defecto` al importar (la declarada en `raices.json`,
    el estado del HOME si ya tiene contenido, o el volumen). Si resuelve al volumen y no está montado, la ruta
    cuelga del placeholder no montado, que no se puede crear: cualquier escritura falla con un error del sistema.
    Quien escribe y necesita un mensaje claro llama a `exigir_nvme()` antes (como las descargas y las altas).
    """
    _asegurar_raices()
    if es_sensible(nombre) or _registro_firma_compartido(nombre):
        return estado_firmas(nombre)
    return os.path.join(ESTADO, nombre)


def estado_real(nombre: str) -> str:
    """Como `estado()`, pero con la raíz del estado REAL aunque la ejecución sea aislada (`GESTOR_PRUEBA`).

    Solo para lo que gobierna el Mac entero y no es estado de prueba (el turno de pruebas reales): aislarlo haría
    invisible una prueba real en marcha frente a otra. Sin `GESTOR_PRUEBA` es exactamente `estado()`.
    """
    if not PRUEBA:
        return estado(nombre)
    if es_sensible(nombre) or _registro_firma_compartido(nombre):
        return estado_firmas(nombre)
    try:
        raiz = raices_efectivas(aislar_estado=home_ajeno())["estado"]
    except EstadoPartido:
        raise
    except RaicesInvalidas:
        raiz = estado_heredado()
    return os.path.join(raiz, nombre)


def estado_heredado() -> str:
    """Ruta antigua del estado, en el HOME (`~/.local/state/modelos-motores`).

    Tras la migración sigue siendo una carpeta real del HOME que solo guarda los secretos y enlaces de
    compatibilidad hacia el estado público del volumen (`migracion_estado`); el estado público antiguo queda en
    `.heredado`. Se deriva de `H`, nunca de la cuenta canónica.
    """
    return os.path.join(H, ".local", "state", "modelos-motores")


# Ajustes del usuario para el gestor (archivo opcional; sin él, los valores por defecto).
AJUSTES = _p(f"{H}/.config/modelos-locales/gestor.json", "gestor.json")
AJUSTES_DEFECTO = {
    # De momento los modelos de imagen solo se descargan (a la estructura de carpetas de ComfyUI, para Pixel
    # Spirit Studio); sin instalar motor ni crear servicio. Con True se usa la cadena completa (sd.cpp, prueba
    # con una imagen real y servicio propio).
    "imagen_alta_automatica": False,
    # Un modelo con un archivo dañado se repara solo (se vuelve a bajar ese archivo). Con False, Brida avisa y espera
    # a que la persona pulse «Arreglar».
    "reparar_modelos_solo": True,
    # Comparativa con otras apps: métricas Prometheus desactivadas por defecto. «archivo» escribe metricas.prom en
    # cada pasada del vigilante; «http» además lo sirve en /metrics de cada gestor (solo loopback).
    "prometheus_archivo": False,
    "prometheus_http": False,
    # Transferencia de descargas. Sin espejo ni proxies por defecto; 0 = sin límite de caudal.
    "descarga_limite_mib_s": 0,
    "puertos_rango": [8810, 8889],
    "hf_endpoint": "https://huggingface.co",
    # La clave HF solo se envía al espejo si la persona lo confirma expresamente en Ajustes/Descargas.
    "espejo_confiable": False,
    "proxy_http": "",
    "proxy_https": "",
}

# Claves que la app puede cambiar desde Ajustes/Descargas: un archivo manipulado no activa otras.
AJUSTES_ESCRIBIBLES = frozenset(AJUSTES_DEFECTO)


def host_publico(host: str, permitidos=()) -> bool:
    """True si `host` es una IP global o un nombre cuyas resoluciones son todas globales.

    Usa `is_global` (que también rechaza CGNAT 100.64/10) y decide los literales antes de
    consultar el DNS: un `raise ValueError` de `ip_address` no puede caer en la rama de nombres.
    `permitidos` añade hosts que el llamante autoriza expresamente (dobles de las pruebas).
    """
    import ipaddress
    import socket

    host = (host or "").lower().rstrip(".")
    if not host:
        return False
    if host in {str(h).lower() for h in (permitidos or ())}:
        return True
    try:
        return ipaddress.ip_address(host).is_global
    except ValueError:
        pass
    # Un nombre solo se acepta si resuelve y todas sus resoluciones son globales. Un nombre que
    # no resuelve (o sin ninguna dirección legible) cuenta como no público: falla cerrado, porque
    # al conectar podría resolver a la red interna.
    try:
        resueltas = socket.getaddrinfo(host, None)
    except (OSError, UnicodeError):
        return False
    vistas = 0
    for datos in resueltas:
        try:
            ip = ipaddress.ip_address(datos[4][0])
        except (IndexError, ValueError):
            continue
        if not ip.is_global:
            return False
        vistas += 1
    return vistas > 0


def destino_publico(url: str, permitidos=()) -> bool:
    """True si el host de `url` es público (o autorizado), cualquiera sea su esquema/puerto."""
    import urllib.parse

    return host_publico(urllib.parse.urlsplit(url).hostname or "", permitidos)


class EspejoSinResolver(ValueError):
    """El nombre del espejo no resuelve (normalmente, sin red): no se guarda ni se usa."""


def validar_espejo(valor: str) -> str:
    """Normaliza el espejo HF: solo https y un host público, sin credenciales, ruta ni puerto."""
    import urllib.parse

    if not isinstance(valor, str):
        raise ValueError("el espejo debe ser una URL")
    u = urllib.parse.urlsplit(valor)
    try:
        puerto = u.port
    except ValueError:
        raise ValueError("el espejo tiene un puerto no válido") from None
    if (u.scheme != "https" or not u.hostname or u.username or u.password
            or u.path not in ("", "/") or u.query or u.fragment
            or puerto not in (None, 443)):
        raise ValueError("el espejo debe ser https://servidor sin ruta, credenciales ni puerto")
    host = u.hostname.lower()
    if host == "huggingface.co":
        # El Hub oficial no pasa por el DNS: sin red no resolvería y `host_publico` falla cerrado,
        # lo que daría «espejo no válido» en vez de un fallo de red. Su dirección se comprueba al
        # conectar (`hf._comprobar_par`), que además cierra el DNS rebinding.
        return "https://huggingface.co"
    if not host_publico(host):
        import ipaddress
        import socket

        try:
            ipaddress.ip_address(host)
        except ValueError:
            try:
                socket.getaddrinfo(host, None)
            except (OSError, UnicodeError):
                raise EspejoSinResolver(
                    f"no se pudo resolver el nombre del espejo ({host}); inténtalo de nuevo con conexión a la red"
                ) from None
        raise ValueError("el espejo debe ser un host público")
    # urlsplit quita los corchetes del IPv6: hay que ponerlos para no generar `https://::1`.
    return f"https://[{host}]" if ":" in host else f"https://{host}"


def _validar_ajuste(clave: str, valor):
    """Devuelve el valor normalizado o lanza ValueError sin repetir secretos."""
    import urllib.parse

    if clave not in AJUSTES_ESCRIBIBLES:
        raise ValueError("ajuste desconocido")
    if clave in ("imagen_alta_automatica", "reparar_modelos_solo", "prometheus_archivo", "prometheus_http", "espejo_confiable"):
        if not isinstance(valor, bool):
            raise ValueError("el ajuste debe ser verdadero o falso")
        return valor
    if clave == "descarga_limite_mib_s":
        if isinstance(valor, bool) or not isinstance(valor, int) or not 0 <= valor <= 1024:
            raise ValueError("el límite debe estar entre 0 y 1024 MB/s (0 = sin límite)")
        return valor
    if clave == "puertos_rango":
        from . import registro_puertos
        if not isinstance(valor, (list, tuple)) or len(valor) != 2:
            raise ValueError("el rango de puertos necesita inicio y fin")
        return list(registro_puertos.validar_rango(*valor))
    if clave == "hf_endpoint":
        return validar_espejo(valor)
    if clave in ("proxy_http", "proxy_https"):
        if not isinstance(valor, str):
            raise ValueError("el proxy debe ser una URL")
        if not valor:
            from . import credenciales
            credenciales.borrar_proxy(clave.split("_", 1)[1])
            return ""
        u = urllib.parse.urlsplit(valor)
        if u.scheme not in ("http", "https") or not u.hostname or u.path not in ("", "/"):
            raise ValueError("el proxy debe ser http(s)://servidor[:puerto], sin ruta")
        if u.query or u.fragment:
            raise ValueError("el proxy no admite consulta ni fragmento")
        # La credencial viaja al Llavero (credenciales.py); en el JSON queda solo la URL.
        from . import credenciales
        if u.username or u.password:
            credenciales.guardar_proxy(valor.rstrip("/"), clave.split("_", 1)[1])
        else:
            credenciales.borrar_proxy(clave.split("_", 1)[1])
        return f"{u.scheme}://{u.netloc.rsplit('@', 1)[-1]}".rstrip("/")
    raise ValueError("ajuste desconocido")


def guardar_ajuste(clave: str, valor) -> None:
    """Escribe UN ajuste validado, preservando los demás; nunca guarda claves arbitrarias."""
    import json
    from . import util

    valor = _validar_ajuste(clave, valor)
    actuales = dict(AJUSTES_DEFECTO)
    try:
        with open(AJUSTES, encoding="utf-8") as f:
            leidos = json.load(f)
        if isinstance(leidos, dict):
            actuales.update({k: v for k, v in leidos.items() if k in AJUSTES_ESCRIBIBLES})
    except (OSError, ValueError):
        pass
    # La confianza para recibir la cuenta se da a un servidor concreto: el siguiente no la hereda.
    if clave == "hf_endpoint" and valor != actuales[clave]:
        actuales["espejo_confiable"] = False
    actuales[clave] = valor
    util.guardar_json(AJUSTES, actuales)


def ajuste(clave: str):
    import json
    import logging
    try:
        with open(AJUSTES, encoding="utf-8") as f:
            datos = json.load(f)
    except (OSError, ValueError):
        return AJUSTES_DEFECTO.get(clave)
    if not isinstance(datos, dict):
        logging.getLogger(__name__).warning("gestor.json no es un objeto: ignoro sus ajustes")
        return AJUSTES_DEFECTO.get(clave)
    return {**AJUSTES_DEFECTO, **datos}.get(clave)


class _ModuloRutasPerecederas(types.ModuleType):
    """Resuelve las raíces al primer acceso a una ruta de almacenamiento, no al importar el módulo."""

    _atributos_raices = frozenset({
        "_RAICES", "NVME", "ESTADO", "RUNTIMES", "HF_HUB", "GENERACIONES",
        "IMAGEN", "COMFYUI", "RUNTIMES_DEDICADOS", "DEDICADOS_EN_MAC", "RAICES_ERROR", "ESTADO_PARTIDO",
        "OLLAMA_ROOT", "OLLAMA_MODELS", "OLLAMA_HOME", "OLLAMA_TMP", "OLLAMA_SMOKE",
        "OMLX_ROOT", "OMLX_BASE", "OMLX_SERVE", "OMLX_SSD_CACHE", "OMLX_TMP", "OMLX_SMOKE",
        "SUSHI_ROOT", "SUSHI_HOME", "SUSHI_SERVE", "SUSHI_SMOKE", "UZU_ROOT", "UZU_HOME", "UZU_SERVE",
        "carpeta_models", "dentro_nvme", "exigir_nvme", "estado_firmas", "estado",
        "_abrir_directorio_absoluto_seguro",
    })

    def __getattribute__(self, nombre: str):
        if nombre in type(self)._atributos_raices:
            espacio = types.ModuleType.__getattribute__(self, "__dict__")
            if not espacio.get("_RAICES_INICIALIZADAS", False):
                types.ModuleType.__getattribute__(self, "_asegurar_raices")()
        return types.ModuleType.__getattribute__(self, nombre)


sys.modules[__name__].__class__ = _ModuloRutasPerecederas

claves_motor.instalar_autorizacion()
