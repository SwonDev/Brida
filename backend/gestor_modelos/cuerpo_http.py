"""Lee el cuerpo de una petición HTTP, venga con su largo (`Content-Length`) o por trozos (`Transfer-Encoding: chunked`).

`BaseHTTPRequestHandler` no lo hace: quien solo mira `Content-Length` toma un cuerpo por trozos por vacío y lee sus trozos
como la petición siguiente. Lo usan el gestor y el puente de los motores. Lo que no se puede leer entero se contesta con su
motivo, cerrando la conexión, y no llega a ningún motor. Su gemelo en Rust es `cuerpo_http.rs`.
"""
from __future__ import annotations

from . import idioma
from .acceso_local import cabecera_entera

# Las imágenes y el audio llegan dentro del cuerpo: 512 MiB cubre un archivo grande sin dejar que un cuerpo sin fin agote
# la memoria. En un cuerpo por trozos cuentan también las líneas que los separan.
MAX_CUERPO_BYTES = 512 * 1024 * 1024
# Lo que se espera a que siga llegando el cuerpo en un servidor que no tiene plazo propio.
PLAZO_CUERPO_S = 30.0
_LINEA_MAXIMA = 65536
_HEXADECIMALES = frozenset(b"0123456789abcdefABCDEF")


class _Rechazado(Exception):
    def __init__(self, codigo: int, clave: str):
        super().__init__(clave)
        self.codigo, self.clave = codigo, clave


def leer(manejador) -> bytes | None:
    """El cuerpo de la petición, o None si no se puede leer: ya se ha contestado y la conexión se cierra.

    `manejador` es un `BaseHTTPRequestHandler` con `acceso_local.SoloEsteMac` delante."""
    conexion = manejador.connection
    anterior = conexion.gettimeout()
    try:
        if anterior is None:
            conexion.settimeout(PLAZO_CUERPO_S)
        if "Transfer-Encoding" in manejador.headers and "Content-Length" in manejador.headers:
            manejador.close_connection = True   # dos finales posibles: quien esté en medio puede haber entendido el otro
        return _leer(manejador.headers, manejador.rfile)
    except _Rechazado as rechazo:
        codigo, clave = rechazo.codigo, rechazo.clave
    except OSError:   # venció el plazo o se fue el cliente
        codigo, clave = 400, "cuerpo_incompleto"
    finally:
        try:
            conexion.settimeout(anterior)   # el plazo no alcanza a la respuesta, que puede tardar
        except OSError:
            pass
    manejador.rechazar(codigo, idioma.texto(clave))
    return None


def _leer(cabeceras, entrada) -> bytes:
    transferencia = cabecera_entera(cabeceras, "Transfer-Encoding").lower()
    if transferencia == "chunked":
        return _por_trozos(entrada)
    if transferencia:
        raise _Rechazado(501, "cuerpo_transferencia")
    largo = cabecera_entera(cabeceras, "Content-Length")
    if not largo:
        return b""
    if not (largo.isascii() and largo.isdigit()):
        raise _Rechazado(400, "cuerpo_largo")
    cifras = largo.lstrip("0") or "0"
    # `int` se niega a leer miles de cifras: con más de veinte ya sobra.
    if len(cifras) > 20 or int(cifras) > MAX_CUERPO_BYTES:
        raise _Rechazado(413, "cuerpo_grande")
    return _exacto(entrada, int(cifras))


def _exacto(entrada, largo: int) -> bytes:
    datos = entrada.read(largo) if largo else b""
    if len(datos) != largo:
        raise _Rechazado(400, "cuerpo_incompleto")
    return datos


def _por_trozos(entrada) -> bytes:
    cuerpo = bytearray()
    queda = MAX_CUERPO_BYTES

    def linea(final: bytes) -> bytes:
        nonlocal queda
        leida = entrada.readline(_LINEA_MAXIMA)
        if not leida.endswith(final):
            raise _Rechazado(400, "cuerpo_incompleto")
        queda -= len(leida)
        if queda < 0:
            raise _Rechazado(413, "cuerpo_grande")
        return leida

    while True:
        tamano = linea(b"\r\n").split(b";", 1)[0].strip(b" \t\r\n")
        if not tamano or not _HEXADECIMALES.issuperset(tamano):
            raise _Rechazado(400, "cuerpo_incompleto")
        largo = int(tamano, 16)
        if largo == 0:
            while linea(b"\n") not in (b"\r\n", b"\n"):   # el tráiler acaba en una línea vacía
                pass
            return bytes(cuerpo)
        if largo > queda:
            raise _Rechazado(413, "cuerpo_grande")
        cuerpo += _exacto(entrada, largo)
        if _exacto(entrada, 2) != b"\r\n":
            raise _Rechazado(400, "cuerpo_incompleto")
        queda -= largo + 2
