"""Firma Ed25519 (RFC 8032) de las decisiones de confirmación: el servidor solo verifica.

La clave pública de la app se fija aquí al empaquetar; la privada vive en el Llavero de la app con
ACL de la app. Ningún fichero del directorio de datos contiene secreto alguno: un proceso del
usuario puede leerlo y escribirlo todo, pero sin la clave privada no produce una decisión válida.
Sin clave pública fijada, ninguna decisión se acepta (cierre por defecto).
"""

import hashlib

P = 2**255 - 19
L = 2**252 + 27742317777372353535851937790883648493
D = -121665 * pow(121666, P - 2, P) % P
RAIZ_CUADRADA_DE_MENOS_UNO = pow(2, (P - 1) // 4, P)

CLAVE_PUBLICA_APP: bytes | None = None


def mensaje_decision(cid: str, herramienta: str, huella: str, expira_ms: int,
                     decision: str) -> bytes:
    """Texto firmado (v2): liga la decisión a la confirmación, a la herramienta, a sus argumentos y
    a su caducidad.

    `herramienta`, `huella` y `expira_ms` son los que el usuario vio al aprobar; el servidor los
    contrasta con la invocación real y con el pendiente. Sin herramienta ni huella, un fichero de
    pendientes manipulado convertiría una aprobación benigna en otra acción; sin la caducidad
    firmada, reescribir el pendiente alargaría la vida de una aprobación. La caducidad va en
    milisegundos enteros para que Python y Swift firmen exactamente los mismos bytes.
    Las decisiones v1 (sin herramienta ni huella) ya no se aceptan.
    """
    return (f"brida-decision/v2|{cid}|{herramienta}|{huella}|{expira_ms}|{decision}"
            .encode("utf-8"))


def _inversa(x: int) -> int:
    return pow(x, P - 2, P)


def _recuperar_x(y: int, signo: int) -> int | None:
    if y >= P:
        return None
    x2 = (y * y - 1) * _inversa(D * y * y + 1) % P
    if x2 == 0:
        return None if signo else 0
    x = pow(x2, (P + 3) // 8, P)
    if (x * x - x2) % P != 0:
        x = x * RAIZ_CUADRADA_DE_MENOS_UNO % P
    if (x * x - x2) % P != 0:
        return None
    if (x & 1) != signo:
        x = P - x
    return x


# Punto base en coordenadas extendidas (X, Y, Z, T).
_Y_BASE = 4 * _inversa(5) % P
_X_BASE = _recuperar_x(_Y_BASE, 0)
B = (_X_BASE, _Y_BASE, 1, _X_BASE * _Y_BASE % P)


def sumar(p: tuple, q: tuple) -> tuple:
    x1, y1, z1, t1 = p
    x2, y2, z2, t2 = q
    a = (y1 - x1) * (y2 - x2) % P
    b = (y1 + x1) * (y2 + x2) % P
    c = t1 * 2 * D * t2 % P
    d = z1 * 2 * z2 % P
    e, f, g, h = b - a, d - c, d + c, b + a
    return (e * f % P, g * h % P, f * g % P, e * h % P)


def multiplicar(p: tuple, escalar: int) -> tuple:
    q = (0, 1, 1, 0)
    while escalar > 0:
        if escalar & 1:
            q = sumar(q, p)
        p = sumar(p, p)
        escalar >>= 1
    return q


def codificar(p: tuple) -> bytes:
    x, y, z, _ = p
    zi = _inversa(z)
    x, y = x * zi % P, y * zi % P
    return (y | ((x & 1) << 255)).to_bytes(32, "little")


def decodificar(valor: bytes) -> tuple | None:
    if len(valor) != 32:
        return None
    entero = int.from_bytes(valor, "little")
    y = entero & ((1 << 255) - 1)
    x = _recuperar_x(y, entero >> 255)
    if x is None:
        return None
    return (x, y, 1, x * y % P)


def verificar(clave_publica: bytes, mensaje: bytes, firma: bytes) -> bool:
    """True solo si `firma` es la firma Ed25519 de `mensaje` con la clave privada de `clave_publica`."""
    if len(clave_publica) != 32 or len(firma) != 64:
        return False
    punto_a = decodificar(clave_publica)
    punto_r = decodificar(firma[:32])
    if punto_a is None or punto_r is None:
        return False
    s = int.from_bytes(firma[32:], "little")
    if s >= L:
        return False
    k = int.from_bytes(hashlib.sha512(firma[:32] + clave_publica + mensaje).digest(), "little") % L
    return codificar(multiplicar(B, s)) == codificar(sumar(punto_r, multiplicar(punto_a, k)))
