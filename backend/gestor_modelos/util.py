"""Lectura y escritura de JSON de estado (escritura atómica: nunca queda un archivo a medias)."""
from __future__ import annotations

import datetime
import hashlib
import json
import os
import re
import struct
import threading
import time
from collections.abc import Callable

from .relojes import reciente  # noqa: F401 — se usa como `util.reciente`


def en_vuelo_dedicado(salud, ident: str) -> int:
    """Chats en curso hacia `ident` por su servidor dedicado, según el `/health` de una instancia.

    El gestor en Rust atiende cada modelo con servidor dedicado en su puerto sin cambiar el modelo de
    la instancia, y lo declara en `/health` como `"dedicados_en_vuelo": {"<id>": n}`, presente solo
    cuando hay alguno. Si la instancia tiene `ident` como modelo activo ya lo cuenta su `en_vuelo`,
    así que aquí vale 0 para no contarlo dos veces; sin el campo (el gestor original no lo emite) o
    con un valor que no es un entero, también 0.
    """
    if not isinstance(salud, dict) or salud.get("modelo") == ident:
        return 0
    dedicados = salud.get("dedicados_en_vuelo")
    valor = dedicados.get(ident) if isinstance(dedicados, dict) else None
    if isinstance(valor, bool) or not isinstance(valor, int):
        return 0
    return max(valor, 0)


def respuestas_de(salud, ident: str) -> int:
    """Lo que una instancia está respondiendo ahora con `ident`, según su `/health`.

    `en_vuelo` cuenta todas sus peticiones, también las que esperan a que se encienda otro modelo: tomarlas por respuestas
    del que tenía antes hacía que dos gestores se esperasen uno a otro. `respuestas` dice cuántas hay de cada modelo; un
    gestor anterior no lo trae."""
    if not isinstance(salud, dict):
        return 0
    respuestas = salud.get("respuestas")
    if isinstance(respuestas, dict):
        valor = respuestas.get(ident)
        return max(valor, 0) if isinstance(valor, int) and not isinstance(valor, bool) else 0
    if salud.get("modelo") == ident:
        return int(salud.get("en_vuelo") or 0)
    return en_vuelo_dedicado(salud, ident)


_RE_FECHA_ISO = re.compile(r"(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(Z|[+-]\d\d:?\d\d)$")
_RE_FECHA_LOCAL = re.compile(r"(\d{4})-(\d\d)-(\d\d)[ T](\d\d):(\d\d):(\d\d)$")


def instante_de_fecha(texto) -> float | None:
    """La época en segundos de una fecha del backend, o None si no se reconoce.

    Acepta las dos formas que escriben los motores: hora local antigua sin zona (`2026-12-24 19:09:18`)
    y UTC ISO con zona (`2026-12-24T19:09:18Z`, también con `+HH:MM`/`-HHMM`). Una hora local se
    interpreta en el huso de este Mac, como se leyó siempre.
    """
    if not isinstance(texto, str):
        return None
    texto = texto.strip()
    if m := _RE_FECHA_ISO.fullmatch(texto):
        anio, mes, dia, hora, minuto, segundo = (int(x) for x in m.groups()[:6])
        zona = m.group(7)
        try:
            if zona == "Z":
                huso = datetime.timezone.utc
            else:
                signo = 1 if zona[0] == "+" else -1
                cifras = zona[1:].replace(":", "")
                huso = datetime.timezone(datetime.timedelta(
                    seconds=signo * (int(cifras[:2]) * 3600 + int(cifras[2:]) * 60)))
            return datetime.datetime(anio, mes, dia, hora, minuto, segundo, tzinfo=huso).timestamp()
        except (ValueError, OverflowError, OSError):
            return None
    if _RE_FECHA_LOCAL.fullmatch(texto):
        formato = "%Y-%m-%d %H:%M:%S" if texto[10] == " " else "%Y-%m-%dT%H:%M:%S"
        try:
            return time.mktime(time.strptime(texto, formato))
        except (ValueError, OverflowError, OSError):
            return None
    return None


def leer_json(ruta: str, defecto=None):
    """Lo que hay en `ruta` o `defecto` si falta o está a medio escribir. Con un `defecto` que es objeto o lista, lo que
    no tenga esa forma (`null`, un formato anterior) también cuenta como que no hay nada: quien lo pide va a recorrerlo."""
    try:
        with open(ruta, encoding="utf-8") as f:
            datos = json.load(f)
    except (OSError, ValueError, RecursionError):   # lo último, un anidamiento que nadie escribe a mano
        return defecto
    return defecto if isinstance(defecto, (dict, list)) and not isinstance(datos, type(defecto)) else datos


def leer_jsonl(ruta: str) -> list[dict]:
    """Los objetos de un registro por líneas. Una línea a medias o de otra forma se salta; las demás cuentan."""
    filas = []
    try:
        with open(ruta, encoding="utf-8", errors="replace") as f:
            for linea in f:
                try:
                    fila = json.loads(linea)
                except (ValueError, RecursionError):
                    continue
                if isinstance(fila, dict):
                    filas.append(fila)
    except OSError:
        pass
    return filas


def guardar_json(ruta: str, datos, modo: int | None = None) -> None:
    """Escritura atómica con un temporal ÚNICO (mkstemp): dos hilos del mismo proceso no comparten temporal."""
    import tempfile
    carpeta = os.path.dirname(ruta) or "."
    os.makedirs(carpeta, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=os.path.basename(ruta) + ".", suffix=".tmp", dir=carpeta)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(datos, f, ensure_ascii=False, indent=1)
            f.write("\n")
        os.chmod(tmp, modo if modo is not None else 0o600)   # Privado salvo que se pida otra cosa
        os.replace(tmp, ruta)
    except BaseException as e:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        if isinstance(e, OSError) and e.errno is not None:
            raise type(e)(e.errno, e.strerror, ruta) from None
        raise


class _Turno:
    """Exclusión local por ruta. Un solo descriptor abierto por ruta evita la semántica de SMB."""

    def __init__(self):
        self.cerrojo = threading.Lock()
        self.usuarios = 0


_TURNOS: dict[object, _Turno] = {}
_GUARDA_TURNOS = threading.Lock()
_CERROJOS_PROPIOS = threading.local()
_CERROJOS_TOMADOS = threading.local()


def _reiniciar_turnos() -> None:
    """Un hijo de `fork` no hereda los hilos que tenían un turno: sin esto esperaría para siempre."""
    global _GUARDA_TURNOS
    _GUARDA_TURNOS = threading.Lock()
    _TURNOS.clear()
    _CERROJOS_PROPIOS.rutas = {}
    _CERROJOS_TOMADOS.rutas = set()


os.register_at_fork(after_in_child=_reiniciar_turnos)


class ErrorAperturaCerrojo(OSError):
    """La ruta del cerrojo no se pudo abrir después de tomar el turno local."""

    def __init__(self, causa: OSError):
        if causa.errno is None:
            super().__init__(*causa.args)
        else:
            super().__init__(causa.errno, causa.strerror, causa.filename)
        self.causa = causa


class cerrojo:
    """`with cerrojo(ruta):` — exclusión entre procesos e hilos sobre un archivo de cerrojo propio.

    `flock` excluye a otros procesos, pero no basta entre los hilos de uno: en un volumen SMB lo concede a cada
    descriptor del mismo proceso y cerrar cualquiera de ellos lo libera. Por eso el turno de hilos se toma antes de
    abrir el archivo y se suelta después de cerrarlo: el proceso nunca tiene dos descriptores de una ruta a la vez.
    `abridor` permite conservar una apertura segura específica del llamador, pero solo se invoca después del turno.
    `crear=False` y `solo_lectura=True` sirven para inspeccionar locks existentes sin crearlos.
    Por defecto no admite reentrada; `reentrante=True` la habilita para los pocos usos que la necesitan.
    """

    def __init__(self, ruta: str | os.PathLike, *, no_bloqueante: bool = False,
                 no_seguir: bool = False, reentrante: bool = False, plazo_s: float | None = None,
                 crear: bool = True, solo_lectura: bool = False, abridor: Callable[[], int] | None = None):
        self.ruta = os.fspath(ruta)
        self.no_bloqueante = no_bloqueante
        self.no_seguir = no_seguir
        self.reentrante = reentrante
        self.plazo_s = plazo_s
        self.crear = crear
        self.solo_lectura = solo_lectura
        self.abridor = abridor
        self.adquirido = False
        self._delegado = None
        self.descriptor = None

    def __enter__(self):
        import fcntl
        self._clave = os.path.abspath(self.ruta) if self.no_seguir else os.path.realpath(self.ruta)
        propios = getattr(_CERROJOS_PROPIOS, "rutas", None)
        if self.reentrante and propios and self._clave in propios:
            self._delegado = propios[self._clave]
            self._delegado._profundidad += 1
            self.adquirido = True
            return self
        flags = None
        if self.abridor is None:
            flags = os.O_RDONLY if self.solo_lectura else os.O_RDWR
            if self.crear:
                flags |= os.O_CREAT
                os.makedirs(os.path.dirname(self.ruta) or ".", exist_ok=True)
            if self.no_seguir:
                flags |= getattr(os, "O_NOFOLLOW", 0)
        limite = (time.monotonic() + max(0.0, self.plazo_s)
                  if self.plazo_s is not None else None)
        if not self._tomar_turno(limite):
            return self
        try:
            # La apertura ocurre después del turno: en SMB nunca hay dos descriptores del proceso
            # abiertos a la vez para la misma ruta, ni siquiera en lectores de solo lectura.
            try:
                fd = self.abridor() if self.abridor is not None else os.open(self.ruta, flags, 0o600)
            except OSError as error:
                raise ErrorAperturaCerrojo(error) from error
            self.descriptor = fd
            try:
                operacion = fcntl.LOCK_EX
                if self.no_bloqueante:
                    operacion |= fcntl.LOCK_NB
                if limite is None:
                    try:
                        fcntl.flock(fd, operacion)
                    except BlockingIOError:
                        os.close(fd)
                        self.descriptor = None
                        self._soltar_turno()
                        return self
                else:
                    while True:
                        try:
                            fcntl.flock(fd, operacion | fcntl.LOCK_NB)
                            break
                        except BlockingIOError:
                            if time.monotonic() >= limite:
                                os.close(fd)
                                self.descriptor = None
                                self._soltar_turno()
                                return self
                            time.sleep(min(0.05, max(0.0, limite - time.monotonic())))
            except BaseException:
                os.close(fd)
                self.descriptor = None
                raise
            self.adquirido = True
            if self.reentrante:
                if propios is None:
                    propios = _CERROJOS_PROPIOS.rutas = {}
                self._profundidad = 1
                propios[self._clave] = self
        except BaseException:
            self._soltar_turno()
            raise
        return self

    def __exit__(self, *_):
        if not self.adquirido:
            return False
        if self._delegado is not None:
            self._delegado._profundidad -= 1
            self.adquirido = False
            return False
        if self.reentrante:
            self._profundidad -= 1
            if self._profundidad:
                self.adquirido = False
                return False
            propios = getattr(_CERROJOS_PROPIOS, "rutas", {})
            propios.pop(self._clave, None)
        try:
            os.close(self.descriptor)
        finally:
            self.descriptor = None
            self.adquirido = False
            self._soltar_turno()
        return False

    def _tomar_turno(self, limite: float | None = None) -> bool:
        tomados = getattr(_CERROJOS_TOMADOS, "rutas", None)
        if self.no_bloqueante and tomados and self._clave in tomados:
            return False
        with _GUARDA_TURNOS:
            turno = _TURNOS.get(self._clave)
            if turno is None:
                turno = _TURNOS[self._clave] = _Turno()
            turno.usuarios += 1
        self._turno = turno
        try:
            # Incluso un cerrojo no bloqueante espera a los hilos locales para no abrir descriptores SMB
            # simultáneos. Si hay plazo, ese mismo presupuesto limita también la cola de hilos.
            if limite is None:
                turno.cerrojo.acquire()
            elif not turno.cerrojo.acquire(timeout=max(0.0, limite - time.monotonic())):
                self._dejar_turno()
                return False
            if tomados is None:
                tomados = _CERROJOS_TOMADOS.rutas = set()
            tomados.add(self._clave)
            return True
        except BaseException:
            self._dejar_turno()
            raise

    def _soltar_turno(self) -> None:
        tomados = getattr(_CERROJOS_TOMADOS, "rutas", None)
        if tomados is not None:
            tomados.discard(self._clave)
        self._turno.cerrojo.release()
        self._dejar_turno()

    def _dejar_turno(self) -> None:
        with _GUARDA_TURNOS:
            self._turno.usuarios -= 1
            if not self._turno.usuarios and _TURNOS.get(self._clave) is self._turno:
                del _TURNOS[self._clave]


def candado(nombre: str) -> cerrojo:
    """El cerrojo de Brida sobre el candado propio `nombre` de una pasada (los actualizadores de motores).

    Alias fino de `cerrojo`, no un cerrojo nuevo: el mismo cerrojo — turno de hilos y seguro en SMB — sobre el
    archivo de candado del estado local de esta máquina (`~/.local/state/modelos-motores/candados/`), que es
    donde debe serializarse una pasada de este Mac.
    """
    return cerrojo(os.path.join(os.path.expanduser("~"), ".local", "state", "modelos-motores", "candados",
                                f"{nombre}.lock"))


def abrir_privado(ruta: str, modo: str = "a"):
    """Como open(ruta, modo, encoding="utf-8") para escribir ("a" o "w"), pero el fichero queda 0600 desde su
    creación y también si ya existía con otros permisos."""
    flags = os.O_WRONLY | os.O_CREAT | (os.O_APPEND if modo == "a" else os.O_TRUNC)
    fd = os.open(ruta, flags, 0o600)
    try:
        os.fchmod(fd, 0o600)
    except OSError:
        pass
    return os.fdopen(fd, modo, encoding="utf-8")


def anexar_jsonl(ruta: str, datos: dict) -> None:
    os.makedirs(os.path.dirname(ruta) or ".", exist_ok=True)
    with abrir_privado(ruta, "a") as f:
        f.write(json.dumps({"fecha": time.strftime("%F %T"), **datos}, ensure_ascii=False) + "\n")


def dimensiones_imagen(ruta):
    """(ancho, alto) por cabecera: PNG, GIF, WebP o JPEG.

    El JPEG se recorre segmento a segmento, así que una cabecera con APP/XMP/ICC
    de más de 64 KiB no impide encontrar el SOF. Devuelve None si no se reconoce.
    """
    try:
        with open(ruta, "rb") as f:
            cab = f.read(30)
            if len(cab) >= 24 and cab[:8] == b"\x89PNG\r\n\x1a\n" and cab[12:16] == b"IHDR":
                return struct.unpack(">II", cab[16:24])
            if len(cab) >= 10 and cab[:6] in (b"GIF87a", b"GIF89a"):
                return struct.unpack("<HH", cab[6:10])
            if len(cab) >= 30 and cab[:4] == b"RIFF" and cab[8:12] == b"WEBP":
                trozo = cab[12:16]
                if trozo == b"VP8X":
                    return 1 + int.from_bytes(cab[24:27], "little"), 1 + int.from_bytes(cab[27:30], "little")
                if trozo == b"VP8 " and cab[23:26] == b"\x9d\x01\x2a":
                    ancho, alto = struct.unpack("<HH", cab[26:30])
                    return ancho & 0x3FFF, alto & 0x3FFF
                if trozo == b"VP8L" and cab[20] == 0x2F:
                    bits = struct.unpack("<I", cab[21:25])[0]
                    return (bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1
            if len(cab) >= 2 and cab[:2] == b"\xff\xd8":
                return _dimensiones_jpeg(f)
    except OSError:
        return None
    return None


def _dimensiones_jpeg(f):
    """SOF de un JPEG, segmento a segmento; sin tope de 64 KiB para APP/XMP/ICC."""
    f.seek(2)
    while True:
        byte = f.read(1)
        while byte and byte != b"\xff":
            byte = f.read(1)
        if not byte:
            return None
        marca = f.read(1)
        while marca == b"\xff":
            marca = f.read(1)
        if not marca:
            return None
        codigo = marca[0]
        if codigo == 0xD9:
            return None
        if codigo in (0xD8, 0x01) or 0xD0 <= codigo <= 0xD7:
            continue
        largo_b = f.read(2)
        if len(largo_b) != 2:
            return None
        largo = struct.unpack(">H", largo_b)[0]
        if largo < 2:
            return None
        if codigo in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
            datos = f.read(5)
            if len(datos) != 5:
                return None
            alto, ancho = struct.unpack(">HH", datos[1:5])
            return (ancho, alto) if ancho and alto else None
        if codigo == 0xDA:
            return None
        f.seek(largo - 2, 1)


def blob_git(ruta: str) -> bytes:
    """El identificador que git da al contenido de un archivo; de un enlace simbólico, al de su destino."""
    if os.path.islink(ruta):
        destino = os.fsencode(os.readlink(ruta))
        return hashlib.sha1(b"blob %d\0" % len(destino) + destino, usedforsecurity=False).digest()
    with open(ruta, "rb") as f:
        h = hashlib.sha1(b"blob %d\0" % os.fstat(f.fileno()).st_size, usedforsecurity=False)
        while bloque := f.read(1 << 20):
            h.update(bloque)
    return h.digest()


def tarda(error: Exception) -> bool:
    """Si alguien escucha ahí y no contestó a tiempo, o la conexión se cortó a medias. No dice que esté libre: con el Mac
    cargado, un servidor que está respondiendo pasa de su plazo."""
    import http.client
    causa = getattr(error, "reason", error)
    return isinstance(causa, TimeoutError | http.client.IncompleteRead) or (
        isinstance(causa, ConnectionError) and not isinstance(causa, ConnectionRefusedError))
