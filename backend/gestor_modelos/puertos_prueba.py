"""Bloques de puertos para las pruebas del backend.

Las pruebas no usan puertos fijos: el bloque sale de GESTOR_PUERTOS_PRUEBA_BASE (por defecto 8890) y ocupa
TAMANO puertos consecutivos. La suite reserva un bloque con un candado por bloque (flock) en una carpeta de
candados COMPARTIDA por toda la máquina, con independencia de su HOME, su TMPDIR, su BRIDA_TMP y del checkout
desde el que se ejecute. Antes de entregar el bloque se comprueba con un bind de prueba que todos sus puertos
están libres (y, si el bind estricto falla, se distingue un puerto en TIME_WAIT de un servicio vivo). El bloque
reservado se pasa a los subprocesos en la misma variable. Si el proceso que reservó muere, el sistema suelta el
candado. La base debe ser múltiplo de TAMANO: el candado es por base de bloque, y dos grupos desalineados
podrían solapar puertos sin compartir candado (se valida al calcular los bloques).

Carpeta de candados — un solo candado para toda la máquina, porque un borrador, el árbol vivo y el paquete
instalado usan las mismas bases de puertos y deben excluirse entre sí:
  1. `BRIDA_PUERTO_LOCK_DIR`, si el arnés o el wrapper la fija y es local (si es de red: error claro).
  2. `/private/tmp/brida-puertos`, compartida y local siempre. Se crea con modo 0700 y, si ya existe, se exige
     que sea un directorio real del usuario actual con modo 0700. La ruta se inspecciona con `lstat` sin
     canonicalizar antes: cualquier componente que sea un enlace simbólico se rechaza.

Si la ruta elegida está en un volumen de red (`statfs` sin `MNT_LOCAL`) no se usa nunca: la suite falla con un
mensaje claro y pide `BRIDA_PUERTO_LOCK_DIR` en el disco local. La carpeta antigua `Brida/tmp/puertos-prueba`
(candados de la versión anterior) se ignora; los candados son efímeros, no hay estado que migrar.
"""
# La carpeta global no se borra nunca desde el purgador: `carpeta_purgable()` se lo impide, y también impide
# borrar cualquier carpeta con un `.lock` que tenga titular vivo. Ver scripts/limpiar-brida-tmp.sh.

from __future__ import annotations

import contextlib
import ctypes
import errno
import fcntl
import os
import socket
import stat
import sys
import tempfile
import time

from pathlib import Path


TAMANO = 10
PUERTO_MINIMO = 1024
PUERTO_MAXIMO = 65535
BASE_DEFECTO = 8890
BLOQUES_DEFECTO = 3  # suites que pueden correr a la vez (un bloque cada una)
ESPERA_S_DEFECTO = 7200.0
INTERVALO_REINTENTO_S = 0.25
ESPERA_SONDEO_S = 0.25
PROFUNDIDAD_CANDADOS = 3  # niveles que revisa el purgador dentro de una carpeta

# Un solo candado para toda la máquina; local siempre.
CARPETA_CANDADOS_COMPARTIDA = "/private/tmp/brida-puertos"


class ErrorConfiguracionPuertos(ValueError):
    """Configuración de bloques que produciría puertos fuera del intervalo TCP legal."""


def _error_puerto_fuera_de_rango(puerto: int) -> ErrorConfiguracionPuertos:
    return ErrorConfiguracionPuertos(
        f"configuración de puertos: el puerto {puerto} está fuera del rango legal {PUERTO_MINIMO}–{PUERTO_MAXIMO}"
    )


def _leer_configuracion() -> tuple[int, int]:
    """Lee y valida en un solo punto la base y todos los bloques completos derivados."""
    crudo = os.environ.get("GESTOR_PUERTOS_PRUEBA_BASE", "").strip()
    b = int(crudo) if crudo else BASE_DEFECTO
    n = int(os.environ.get("GESTOR_PUERTOS_PRUEBA_BLOQUES") or BLOQUES_DEFECTO)

    if b < PUERTO_MINIMO or b > PUERTO_MAXIMO:
        raise _error_puerto_fuera_de_rango(b)
    if b % TAMANO:
        raise ErrorConfiguracionPuertos(
            f"configuración de puertos: la base {b} debe ser múltiplo de {TAMANO} para no solapar bloques"
        )
    if n < 1:
        raise ErrorConfiguracionPuertos(
            f"el número de bloques debe ser al menos 1: {n}"
        )

    ultimo_representable = sys.maxsize
    if n > (ultimo_representable - b + 1) // TAMANO:
        ultimo = ultimo_representable
    else:
        ultimo = b + TAMANO * n - 1
    if ultimo > PUERTO_MAXIMO:
        raise _error_puerto_fuera_de_rango(ultimo)
    return b, n


def _puerto_en_rango(puerto: int) -> bool:
    """True si el puerto cabe en el intervalo que acepta el socket del sistema."""
    return PUERTO_MINIMO <= puerto <= PUERTO_MAXIMO


def _uid_actual() -> int:
    """UID del proceso; las pruebas la sustituyen para simular un propietario ajeno sin privilegios."""
    return os.getuid()


def _exigir_carpeta_privada(carpeta: str) -> None:
    """Exige que `carpeta` ya exista como directorio real del usuario actual y con modo exacto 0700.

    No corrige permisos en silencio: una carpeta más abierta podría dejar los candados a la vista de otros
    usuarios. Falla con `RuntimeError`.
    """
    try:
        info = os.lstat(carpeta)
    except OSError as e:
        raise RuntimeError(f"no se pudo comprobar la carpeta de candados {carpeta}: {e}") from e
    if not stat.S_ISDIR(info.st_mode):
        raise RuntimeError(f"la carpeta de candados {carpeta} existe pero no es un directorio")
    if info.st_uid != _uid_actual():
        raise RuntimeError(
            f"la carpeta de candados {carpeta} pertenece a otro usuario (uid {info.st_uid}); por seguridad no se usa"
        )
    modo = stat.S_IMODE(info.st_mode)
    if modo != 0o700:
        raise RuntimeError(f"la carpeta de candados {carpeta} tiene permisos {modo:04o}; por seguridad debe ser 0700")


def _comprobar_componentes_sin_enlaces(carpeta: str) -> None:
    """Rechaza `carpeta` si algún componente de su ruta es un enlace simbólico.

    Se inspecciona con `lstat` **sin canonicalizar antes**: resolver el enlace ocultaría justo lo que hay que
    rechazar. Los componentes que aún no existen se crean después; basta con validar los existentes.
    """
    ruta = Path(carpeta)
    if not ruta.is_absolute():
        ruta = Path.cwd() / ruta
    parcial = Path(ruta.parts[0])
    for parte in ruta.parts[1:]:
        parcial = parcial / parte
        try:
            info = os.lstat(parcial)
        except FileNotFoundError:
            return
        except OSError as e:
            raise RuntimeError(f"no se pudo comprobar la carpeta de candados {carpeta}: {e}") from e
        if stat.S_ISLNK(info.st_mode):
            raise RuntimeError(
                f"la carpeta de candados {carpeta} pasa por el enlace simbólico {parcial}; por seguridad no se usa"
            )
        if not stat.S_ISDIR(info.st_mode):
            raise RuntimeError(
                f"la carpeta de candados {carpeta} tiene un componente que no es un directorio: {parcial}"
            )


def _antes_de_crear(carpeta: str) -> None:
    """Costura de pruebas: se llama con la carpeta preparada y todavía sin publicar en `carpeta`.

    En producción no hace nada. Las pruebas la sustituyen para simular a otro proceso que crea la ruta en la
    carrera, sin esperas ni sleeps.
    """


_RENAME_EXCL = 0x00000004  # `sys/stdio.h` de macOS


def _publicar_carpeta_privada(carpeta: str) -> None:
    """Publica en `carpeta` un directorio que ya es 0700, sea cual sea el umask.

    Se crea al lado con `mkdtemp`, se fija el modo con `chmod` y se renombra con `RENAME_EXCL`. Así la ruta nunca
    existe con otro modo (ni siquiera un instante, que otro proceso rechazaría) y lo que ya esté ahí no se
    sustituye (`os.rename` sí pisaría un directorio vacío ajeno): lo juzga después la validación estricta.
    """
    destino = os.path.normpath(carpeta)
    padre = os.path.dirname(destino)
    os.makedirs(padre, exist_ok=True)
    temporal = tempfile.mkdtemp(prefix=f"{os.path.basename(destino)}.nueva-", dir=padre)
    try:
        os.chmod(temporal, 0o700)
        _antes_de_crear(carpeta)
        libc = ctypes.CDLL(None, use_errno=True)
        libc.renamex_np.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
        if libc.renamex_np(os.fsencode(temporal), os.fsencode(destino), _RENAME_EXCL) != 0:
            causa = ctypes.get_errno()
            if causa != errno.EEXIST:
                raise OSError(causa, os.strerror(causa), destino)
    finally:
        with contextlib.suppress(FileNotFoundError):  # tras publicarla ya no existe
            os.rmdir(temporal)


def _preparar_carpeta(carpeta: str) -> None:
    """Crea `carpeta` con modo 0700 si falta; si existe, exige directorio real del usuario con modo 0700.

    Otro usuario, un enlace o permisos más abiertos podrían redirigir o exponer los candados. Falla con
    `RuntimeError` y no corrige en silencio una carpeta existente.
    """
    try:
        os.lstat(carpeta)
    except FileNotFoundError:
        try:
            _publicar_carpeta_privada(carpeta)
        except OSError as e:
            raise RuntimeError(f"no se pudo preparar la carpeta de candados {carpeta}: {e}") from e
    except OSError as e:
        raise RuntimeError(f"no se pudo comprobar la carpeta de candados {carpeta}: {e}") from e
    _exigir_carpeta_privada(carpeta)


def base() -> int:
    return _leer_configuracion()[0]


def rango() -> range:
    """Puertos del bloque en uso (el reservado por la suite, o el de la base si no hay suite)."""
    b = base()
    return range(max(b, PUERTO_MINIMO), min(b + TAMANO, PUERTO_MAXIMO + 1))


def bloques() -> list[int]:
    """Bases de los bloques del grupo: GESTOR_PUERTOS_PRUEBA_BLOQUES bloques consecutivos desde la base.

    La base tiene que ser múltiplo de TAMANO: con una base desalineada, dos grupos podrían usar los mismos
    puertos con candados de nombres distintos y dejar de excluirse.
    """
    b0, n = _leer_configuracion()
    return [b0 + TAMANO * k for k in range(n)]


def _carpeta_configurada() -> tuple[str, str]:
    """(origen, ruta absoluta) de la carpeta de candados que toca usar, sin comprobarla ni crearla."""
    indicada = os.environ.get("BRIDA_PUERTO_LOCK_DIR")
    if indicada:
        origen, carpeta = "BRIDA_PUERTO_LOCK_DIR", indicada
    else:
        origen, carpeta = "carpeta compartida de candados", CARPETA_CANDADOS_COMPARTIDA
    return origen, carpeta if os.path.isabs(carpeta) else os.path.join(os.getcwd(), carpeta)


def carpeta_candados() -> str:
    """Carpeta de candados compartida; falla con un mensaje claro si la ruta no sirve.

    Orden: `BRIDA_PUERTO_LOCK_DIR` si es local → `/private/tmp/brida-puertos`. Una ruta en un volumen de red
    se rechaza antes de crearla; un `statfs` que no responde tampoco se usa, pero se informa como tal.
    """
    # Se importa aquí: el purgador carga este módulo sin el resto del paquete y solo usa `carpeta_purgable`.
    from . import almacenamiento_config

    origen, carpeta = _carpeta_configurada()
    # Primero el enlace: canonicalizar aquí ocultaría el componente simbólico que hay que rechazar.
    _comprobar_componentes_sin_enlaces(carpeta)
    estado = almacenamiento_config.localidad(carpeta)
    if estado == almacenamiento_config.RED:
        raise RuntimeError(
            f"la carpeta de candados {carpeta} (de {origen}) está en un volumen de red; "
            "usa BRIDA_PUERTO_LOCK_DIR en el disco local"
        )
    if estado == almacenamiento_config.INDETERMINADA:
        raise RuntimeError(
            f"no se pudo comprobar si la carpeta de candados {carpeta} (de {origen}) está en un volumen "
            "local: `statfs` no respondió; usa BRIDA_PUERTO_LOCK_DIR en el disco local"
        )
    _preparar_carpeta(carpeta)
    return carpeta


def candado_ocupado(ruta: str) -> bool:
    """True si el archivo de candado tiene un flock tomado por un proceso vivo.

    Se prueba un flock exclusivo no bloqueante y, si se consigue, se suelta en el acto: la consulta no reserva.
    Si el archivo no se puede abrir se responde False (no existe o no es un candado); si no se puede comprobar,
    True (falla cerrado: mejor no borrar).
    """
    from . import util

    try:
        with util.cerrojo(ruta, crear=False, no_bloqueante=True, plazo_s=0.05) as candado:
            return not candado.adquirido
    except util.ErrorAperturaCerrojo:
        return False
    except OSError:
        return True


def carpeta_purgable(carpeta: str) -> bool:
    """False si la carpeta es la global (o un ancestro) o alberga un `.lock` con titular vivo.

    La usa `scripts/limpiar-brida-tmp.sh` antes de borrar una carpeta de temporales: borrar la carpeta de
    candados mientras un proceso la tiene tomada permitiría dos titulares del mismo bloque. Revisa hasta
    PROFUNDIDAD_CANDADOS niveles; si no puede leer una carpeta, responde False. Solo usa la biblioteca estándar
    y no crea la carpeta de candados: preguntar qué se puede borrar no debe depender de poder reservar.
    """
    real = os.path.realpath(carpeta)
    global_real = os.path.realpath(_carpeta_configurada()[1])
    if real == global_real or global_real.startswith(real.rstrip(os.sep) + os.sep):
        return False
    pendientes = [(real, 0)]
    while pendientes:
        actual, nivel = pendientes.pop()
        try:
            with os.scandir(actual) as entradas:
                for entrada in entradas:
                    if entrada.name.endswith(".lock") and entrada.is_file(follow_symlinks=False):
                        if candado_ocupado(entrada.path):
                            return False
                    elif nivel < PROFUNDIDAD_CANDADOS and entrada.is_dir(follow_symlinks=False):
                        pendientes.append((entrada.path, nivel + 1))
        except OSError:
            return False
    return True


def _puerto_libre(puerto: int) -> bool:
    """Ningún servicio vivo ocupa 127.0.0.1:<puerto>.

    Primero un bind de prueba estricto (sin SO_REUSEADDR). Si falla, se distingue TIME_WAIT de un servicio vivo:
    SO_REUSEADDR permite reutilizar un puerto en TIME_WAIT; con ese bind aceptado, un connect rechazado confirma
    que ya no hay quien escuche, y uno aceptado delata un servicio escuchando en cualquier dirección.
    """
    if not _puerto_en_rango(puerto):
        return False
    sonda = socket.socket()
    try:
        sonda.bind(("127.0.0.1", puerto))
        return True
    except OSError:
        pass
    finally:
        sonda.close()
    reutilizable = socket.socket()
    try:
        reutilizable.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        reutilizable.bind(("127.0.0.1", puerto))
    except OSError:
        return False
    finally:
        reutilizable.close()
    conexion = socket.socket()
    conexion.settimeout(ESPERA_SONDEO_S)
    try:
        conexion.connect(("127.0.0.1", puerto))
    except ConnectionRefusedError:
        return True  # TIME_WAIT: el puerto se puede reutilizar, nadie escucha
    except OSError:
        return False  # sin respuesta clara: el bloque se descarta
    else:
        return False  # hay un servicio vivo escuchando
    finally:
        conexion.close()


def _bloque_libre(b: int) -> bool:
    """Todos los puertos del bloque se pueden enlazar en 127.0.0.1 (ninguno lo ocupa un servicio vivo)."""
    if b < PUERTO_MINIMO or b + TAMANO - 1 > PUERTO_MAXIMO:
        return False
    return all(_puerto_libre(puerto) for puerto in range(b, min(b + TAMANO, PUERTO_MAXIMO + 1)))


def _tomar_candado(carpeta: str, b: int):
    """Toma no bloqueante del candado del bloque; None si otro proceso lo tiene o el archivo se sustituyó."""
    from . import util
    ruta = os.path.join(carpeta, f"bloque-{b}.lock")
    try:
        candado = util.cerrojo(ruta, no_bloqueante=True, plazo_s=0.05)
        candado.__enter__()
    except OSError:
        return None
    if not candado.adquirido:
        return None
    # Si el archivo de la ruta ya no es el del descriptor (lo retiró el purgador y otro lo recreó), este candado
    # no protege a nadie: se descarta y se reintenta con el archivo vigente. El purgador, además, no borra la
    # carpeta global ni un candado con titular vivo (carpeta_purgable).
    try:
        en_ruta = os.stat(ruta)
        abierto = os.fstat(candado.descriptor)
    except OSError:
        candado.__exit__(None, None, None)
        return None
    if (en_ruta.st_dev, en_ruta.st_ino) != (abierto.st_dev, abierto.st_ino):
        candado.__exit__(None, None, None)
        return None
    return candado


def reservar(espera_s: float = ESPERA_S_DEFECTO) -> tuple[int, object]:
    """Reserva un bloque libre y devuelve (base, candado adquirido). Espera si todos están ocupados.

    El candado es un flock no bloqueante por bloque: la comprobación y la toma son una sola operación
    atómica del sistema, y todos los procesos usan la misma carpeta global. Liberar el descriptor (o morir
    el proceso) suelta el bloque."""
    limite = time.monotonic() + espera_s
    while True:
        carpeta = carpeta_candados()
        for b in bloques():
            candado = _tomar_candado(carpeta, b)
            if candado is None:
                continue
            if not _bloque_libre(b):
                candado.__exit__(None, None, None)
                continue
            try:
                os.ftruncate(candado.descriptor, 0)
                os.write(candado.descriptor, f"{os.getpid()} {b}\n".encode())
            except BaseException:
                candado.__exit__(None, None, None)
                raise
            return b, candado
        restante = limite - time.monotonic()
        if restante <= 0:
            raise TimeoutError(f"ningún bloque de puertos libre entre {bloques()} tras {espera_s:.0f} s")
        time.sleep(min(INTERVALO_REINTENTO_S, restante))


def liberar(candado) -> None:
    """Libera una reserva sin separar el descriptor de su turno local por ruta."""
    candado.__exit__(None, None, None)
