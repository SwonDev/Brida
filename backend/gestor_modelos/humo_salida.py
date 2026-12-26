"""Validación semántica de la salida del humo y guardia de red local.

El humo de un motor no debe dar «ok» solo porque el proceso arranca o un endpoint responde:
tiene que comprobar que la salida es del tipo esperado, que no está vacía y, cuando aplica, que
sus dimensiones o su duración son las declaradas por la fixture. Además, el humo solo puede
hablar con loopback: cualquier petición a otra máquina falla cerrada (nada de `pull` ni de
descargas durante la prueba).

Sin dependencias externas: las cabeceras PNG/JPEG/WAV/FLAC/MP4 se leen con `struct`.
"""

from __future__ import annotations

import json
import os
import struct
import urllib.parse
import urllib.request

from . import claves_motor

HOSTS_LOCALES = frozenset({"127.0.0.1", "localhost", "::1"})


class SalidaInvalida(ValueError):
    """La salida del humo es vacía, corrupta o no es del tipo declarado."""


class ModeloDistinto(SalidaInvalida):
    """La petición o la respuesta usan un modelo distinto al de la fixture."""


class RedProhibida(RuntimeError):
    """El humo intentó hablar con algo que no es loopback."""


def exigir_loopback(url: str) -> str:
    """Valida que `url` sea HTTP(S) contra loopback y devuelve su host. Lanza RedProhibida."""
    if not isinstance(url, str) or not url:
        raise RedProhibida(f"URL de humo no válida: {url!r}")
    partes = urllib.parse.urlsplit(url)
    if partes.scheme not in ("http", "https"):
        raise RedProhibida(f"el humo no admite el esquema {partes.scheme!r} ({url})")
    try:
        host = (partes.hostname or "").lower()
    except ValueError as error:
        raise RedProhibida(f"URL de humo no válida ({type(error).__name__})") from None
    if host not in HOSTS_LOCALES:
        raise RedProhibida(f"el humo no puede salir de loopback: {host or url}")
    if partes.username or partes.password:
        raise RedProhibida("la URL de humo no puede llevar credenciales")
    return host


def abrir_local(
    url: str, *, data: bytes | None = None, headers: dict | None = None, timeout: float = 5, method: str | None = None
):
    """Abre una petición solo a loopback, ignorando proxies del entorno."""
    exigir_loopback(url)
    peticion = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    return claves_motor.abrir(peticion, timeout)


def json_local(url: str, *, timeout: float = 5, headers: dict | None = None):
    with abrir_local(url, timeout=timeout, headers=headers) as respuesta:
        return json.load(respuesta)


def validar_peticion_modelo(cuerpo: dict, esperado: str) -> str:
    """La petición de humo tiene que pedir exactamente el modelo de la fixture."""
    if not isinstance(cuerpo, dict):
        raise ModeloDistinto("la petición del humo no es un objeto")
    pedido = cuerpo.get("model")
    if not isinstance(pedido, str) or not pedido.strip():
        raise ModeloDistinto("la petición del humo no declara modelo")
    if pedido != esperado:
        raise ModeloDistinto(f"la petición pide «{pedido}» y la fixture es «{esperado}»")
    return pedido


def validar_texto(datos, *, min_bytes: int = 1, max_bytes: int = 1_000_000) -> str:
    """Texto no vacío, UTF-8 válido y sin NUL; devuelve el texto limpio."""
    if isinstance(datos, str):
        crudo = datos.encode("utf-8")
        texto = datos
    elif isinstance(datos, (bytes, bytearray)):
        crudo = bytes(datos)
        try:
            texto = crudo.decode("utf-8")
        except UnicodeDecodeError as error:
            raise SalidaInvalida(f"la salida de texto no es UTF-8 válida ({error.start})") from None
    else:
        raise SalidaInvalida("la salida de texto no es texto ni bytes")
    if not crudo or not texto.strip():
        raise SalidaInvalida("la salida de texto está vacía")
    if b"\x00" in crudo:
        raise SalidaInvalida("la salida de texto contiene un byte NUL")
    if len(crudo) < min_bytes:
        raise SalidaInvalida(f"la salida de texto tiene {len(crudo)} bytes y se esperaban al menos {min_bytes}")
    if len(crudo) > max_bytes:
        raise SalidaInvalida(f"la salida de texto tiene {len(crudo)} bytes y el máximo es {max_bytes}")
    return texto


def validar_chat(datos: dict, *, modelo: str) -> str:
    """Valida una respuesta OpenAI-compatible (Rapid, Ollama): forma, modelo y texto no vacío."""
    if not isinstance(datos, dict):
        raise SalidaInvalida("la respuesta de chat no es un objeto JSON")
    devuelto = datos.get("model")
    if isinstance(devuelto, str) and devuelto and devuelto != modelo:
        raise ModeloDistinto(f"la respuesta es del modelo «{devuelto}» y se pidió «{modelo}»")
    opciones = datos.get("choices")
    if not isinstance(opciones, list) or not opciones:
        raise SalidaInvalida("la respuesta de chat no trae opciones")
    primera = opciones[0]
    if not isinstance(primera, dict):
        raise SalidaInvalida("la primera opción del chat no es un objeto")
    mensaje = primera.get("message")
    if not isinstance(mensaje, dict):
        raise SalidaInvalida("la primera opción del chat no trae mensaje")
    contenido = mensaje.get("content")
    if not isinstance(contenido, str):
        raise SalidaInvalida("el mensaje del chat no trae contenido de texto")
    return validar_texto(contenido)


def _firma(ruta: str, n: int = 12) -> bytes:
    try:
        with open(ruta, "rb") as f:
            return f.read(n)
    except OSError as error:
        raise SalidaInvalida(f"no se pudo leer la salida ({type(error).__name__})") from None


def _png_dimensiones(datos: bytes) -> tuple[int, int]:
    if len(datos) < 24 or datos[:8] != b"\x89PNG\r\n\x1a\n" or datos[12:16] != b"IHDR":
        raise SalidaInvalida("el PNG no tiene cabecera IHDR válida")
    ancho, alto = struct.unpack(">II", datos[16:24])
    return int(ancho), int(alto)


def _jpeg_dimensiones(ruta: str) -> tuple[int, int]:
    with open(ruta, "rb") as f:
        if f.read(2) != b"\xff\xd8":
            raise SalidaInvalida("el JPEG no empieza con SOI")
        while True:
            byte = f.read(1)
            if not byte:
                break
            if byte != b"\xff":
                continue
            marcador = f.read(1)
            while marcador == b"\xff":
                marcador = f.read(1)
            if not marcador:
                break
            codigo = marcador[0]
            if codigo in (0xD8, 0xD9) or 0xD0 <= codigo <= 0xD7:
                continue
            crudo = f.read(2)
            if len(crudo) < 2:
                break
            largo = int.from_bytes(crudo, "big")
            if largo < 2:
                break
            if codigo in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
                datos = f.read(5)
                if len(datos) < 5:
                    break
                alto, ancho = int.from_bytes(datos[1:3], "big"), int.from_bytes(datos[3:5], "big")
                return ancho, alto
            f.seek(largo - 2, 1)
    raise SalidaInvalida("el JPEG no declara dimensiones")


def validar_imagen(
    ruta: str, *, ancho: int | None = None, alto: int | None = None, tipo: str | None = None, min_bytes: int = 64
) -> dict:
    """PNG/JPEG/WebP no vacío, con las dimensiones declaradas si se piden."""
    if not os.path.isfile(ruta):
        raise SalidaInvalida("no existe la imagen de salida")
    bytes_totales = os.path.getsize(ruta)
    if bytes_totales < min_bytes:
        raise SalidaInvalida(f"la imagen tiene {bytes_totales} bytes y se esperaban al menos {min_bytes}")
    firma = _firma(ruta)
    if firma.startswith(b"\x89PNG\r\n\x1a\n"):
        real, dimensiones = "image/png", _png_dimensiones(_leer(ruta, 24))
    elif firma.startswith(b"\xff\xd8\xff"):
        real, dimensiones = "image/jpeg", _jpeg_dimensiones(ruta)
    elif firma[:4] == b"RIFF" and firma[8:12] == b"WEBP":
        real, dimensiones = "image/webp", _webp_dimensiones(ruta)
    else:
        raise SalidaInvalida("la salida no es PNG, JPEG ni WebP")
    if tipo and tipo != real:
        raise SalidaInvalida(f"la imagen es {real} y se esperaba {tipo}")
    if ancho is not None and dimensiones[0] != ancho:
        raise SalidaInvalida(f"la imagen mide {dimensiones[0]} de ancho y se esperaban {ancho}")
    if alto is not None and dimensiones[1] != alto:
        raise SalidaInvalida(f"la imagen mide {dimensiones[1]} de alto y se esperaban {alto}")
    return {"tipo": real, "ancho": dimensiones[0], "alto": dimensiones[1], "bytes": bytes_totales}


def _leer(ruta: str, n: int) -> bytes:
    with open(ruta, "rb") as f:
        return f.read(n)


def _webp_dimensiones(ruta: str) -> tuple[int, int]:
    with open(ruta, "rb") as f:
        f.seek(12)
        cabecera = f.read(30)
    if len(cabecera) < 18:
        raise SalidaInvalida("el WebP está truncado")
    if cabecera[:4] == b"VP8X":
        # 12: fourcc, 4: tamaño, 4: flags, 3: ancho-1, 3: alto-1.
        ancho = 1 + int.from_bytes(cabecera[12:15], "little")
        alto = 1 + int.from_bytes(cabecera[15:18], "little")
        return ancho, alto
    if cabecera[:4] == b"VP8 " and len(cabecera) >= 18:
        # 8: etiqueta de fotograma, 3: código de arranque, 2: ancho, 2: alto.
        ancho = int.from_bytes(cabecera[14:16], "little") & 0x3FFF
        alto = int.from_bytes(cabecera[16:18], "little") & 0x3FFF
        return ancho, alto
    raise SalidaInvalida("el WebP no declara dimensiones")


def _wav_info(ruta: str) -> dict:
    with open(ruta, "rb") as f:
        cabecera = f.read(12)
        if len(cabecera) < 12 or cabecera[:4] != b"RIFF" or cabecera[8:12] != b"WAVE":
            raise SalidaInvalida("el WAV no tiene cabecera RIFF/WAVE")
        canales = hz = bits = byte_rate = None
        datos = None
        while True:
            bloque = f.read(8)
            if len(bloque) < 8:
                break
            ident, tamano = bloque[:4], int.from_bytes(bloque[4:8], "little")
            if ident == b"fmt ":
                fmt = f.read(tamano)
                if len(fmt) < 16:
                    raise SalidaInvalida("el WAV tiene un bloque fmt truncado")
                canales = int.from_bytes(fmt[2:4], "little")
                hz = int.from_bytes(fmt[4:8], "little")
                byte_rate = int.from_bytes(fmt[8:12], "little")
                bits = int.from_bytes(fmt[14:16], "little")
            elif ident == b"data":
                datos = tamano
                f.seek(tamano, 1)
            else:
                f.seek(tamano, 1)
            if tamano % 2:
                f.seek(1, 1)
        if not canales or not hz or not byte_rate or datos is None:
            raise SalidaInvalida("el WAV no declara formato o datos")
        return {
            "hz": hz,
            "canales": canales,
            "bits": bits,
            "bytes_pcm": datos,
            "duracion_s": round(datos / byte_rate, 3) if byte_rate else None,
        }


def _flac_info(ruta: str) -> dict:
    with open(ruta, "rb") as f:
        if f.read(4) != b"fLaC":
            raise SalidaInvalida("el FLAC no empieza con fLaC")
        f.read(4)  # último bloque + tipo STREAMINFO
        info = f.read(34)
    if len(info) < 34:
        raise SalidaInvalida("el FLAC está truncado")
    x = int.from_bytes(info[10:18], "big")
    hz, canales, total = x >> 44, ((x >> 41) & 0x7) + 1, x & ((1 << 36) - 1)
    if not hz:
        raise SalidaInvalida("el FLAC no declara muestreo")
    return {
        "hz": hz,
        "canales": canales,
        "bits": None,
        "bytes_pcm": None,
        "duracion_s": round(total / hz, 3),
        "muestras": total,
    }


def validar_audio(
    ruta: str,
    *,
    duracion_s: float | None = None,
    hz: int | None = None,
    canales: int | None = None,
    tolerancia_s: float = 0.1,
    min_bytes: int = 64,
) -> dict:
    """WAV o FLAC no vacío; comprueba duración, muestreo y canales si se declaran."""
    if not os.path.isfile(ruta):
        raise SalidaInvalida("no existe el audio de salida")
    total = os.path.getsize(ruta)
    if total < min_bytes:
        raise SalidaInvalida(f"el audio tiene {total} bytes y se esperaban al menos {min_bytes}")
    firma = _firma(ruta, 12)
    if firma[:4] == b"RIFF" and firma[8:12] == b"WAVE":
        info, tipo = _wav_info(ruta), "audio/wav"
    elif firma[:4] == b"fLaC":
        info, tipo = _flac_info(ruta), "audio/flac"
    elif firma[:3] == b"ID3" or (len(firma) > 1 and firma[0] == 0xFF and (firma[1] & 0xE0) == 0xE0):
        raise SalidaInvalida("el MP3 no declara duración verificable sin decodificar; usa WAV o FLAC")
    else:
        raise SalidaInvalida("la salida no es WAV ni FLAC")
    medido = info.get("duracion_s")
    if duracion_s is not None:
        if medido is None:
            raise SalidaInvalida("no se pudo medir la duración del audio")
        if abs(medido - float(duracion_s)) > tolerancia_s:
            raise SalidaInvalida(f"el audio dura {medido} s y se esperaban {duracion_s} s")
    if hz is not None and info.get("hz") != hz:
        raise SalidaInvalida(f"el audio muestrea a {info.get('hz')} Hz y se esperaban {hz} Hz")
    if canales is not None and info.get("canales") != canales:
        raise SalidaInvalida(f"el audio tiene {info.get('canales')} canales y se esperaban {canales}")
    return {"tipo": tipo, "duracion_s": medido, "hz": info.get("hz"), "canales": info.get("canales"), "bytes": total}


def _cajas(datos: bytes, inicio: int = 0, fin: int | None = None):
    fin = len(datos) if fin is None else fin
    i = inicio
    while i + 8 <= fin:
        tamano = int.from_bytes(datos[i : i + 4], "big")
        tipo = datos[i + 4 : i + 8].decode("latin-1")
        cabecera = 8
        if tamano == 1:
            if i + 16 > fin:
                return
            tamano = int.from_bytes(datos[i + 8 : i + 16], "big")
            cabecera = 16
        elif tamano == 0:
            tamano = fin - i
        if tamano < cabecera or i + tamano > fin:
            return
        yield tipo, i + cabecera, i + tamano
        i += tamano


def _mp4_info(ruta: str) -> dict:
    with open(ruta, "rb") as f:
        datos = f.read()
    if len(datos) < 16 or datos[4:8] != b"ftyp":
        raise SalidaInvalida("el MP4 no empieza con ftyp")
    duracion = None
    ancho = alto = None
    for tipo, inicio, fin in _cajas(datos):
        if tipo != "moov":
            continue
        for hijo, i2, f2 in _cajas(datos, inicio, fin):
            if hijo == "mvhd" and f2 - i2 >= 20:
                version = datos[i2]
                if version == 1 and f2 - i2 >= 32:
                    escala = int.from_bytes(datos[i2 + 20 : i2 + 24], "big")
                    unidades = int.from_bytes(datos[i2 + 24 : i2 + 32], "big")
                else:
                    escala = int.from_bytes(datos[i2 + 12 : i2 + 16], "big")
                    unidades = int.from_bytes(datos[i2 + 16 : i2 + 20], "big")
                if escala:
                    duracion = round(unidades / escala, 3)
            elif hijo == "trak":
                for nieto, i3, f3 in _cajas(datos, i2, f2):
                    if nieto != "tkhd" or f3 - i3 < 84:
                        continue
                    version = datos[i3]
                    base = i3 + (88 if version == 1 else 76)
                    if base + 8 <= f3:
                        ancho = int.from_bytes(datos[base : base + 4], "big") >> 16
                        alto = int.from_bytes(datos[base + 4 : base + 8], "big") >> 16
    if duracion is None:
        raise SalidaInvalida("el MP4 no declara duración")
    return {"duracion_s": duracion, "ancho": ancho, "alto": alto, "bytes": len(datos)}


def validar_video(
    ruta: str,
    *,
    duracion_s: float | None = None,
    ancho: int | None = None,
    alto: int | None = None,
    tolerancia_s: float = 0.2,
    min_bytes: int = 1024,
) -> dict:
    """MP4 no vacío; comprueba duración y dimensiones si se declaran."""
    if not os.path.isfile(ruta):
        raise SalidaInvalida("no existe el vídeo de salida")
    total = os.path.getsize(ruta)
    if total < min_bytes:
        raise SalidaInvalida(f"el vídeo tiene {total} bytes y se esperaban al menos {min_bytes}")
    info = _mp4_info(ruta)
    if duracion_s is not None and abs(info["duracion_s"] - float(duracion_s)) > tolerancia_s:
        raise SalidaInvalida(f"el vídeo dura {info['duracion_s']} s y se esperaban {duracion_s} s")
    if ancho is not None and info["ancho"] != ancho:
        raise SalidaInvalida(f"el vídeo mide {info['ancho']} de ancho y se esperaban {ancho}")
    if alto is not None and info["alto"] != alto:
        raise SalidaInvalida(f"el vídeo mide {info['alto']} de alto y se esperaban {alto}")
    return {"tipo": "video/mp4", **info}


def validar_salida(declaracion: dict, ruta: str) -> dict:
    """Valida la salida según la declaración de la fixture/manifiesto."""
    if not isinstance(declaracion, dict):
        raise SalidaInvalida("la declaración de salida no es un objeto")
    tipo = str(declaracion.get("tipo") or "").strip().lower()
    if not os.path.isfile(ruta):
        raise SalidaInvalida("no existe la salida que se quiere validar")
    if tipo == "texto":
        with open(ruta, "rb") as f:
            crudo = f.read()
        return {
            "tipo": "texto",
            "bytes": len(crudo),
            "texto": validar_texto(
                crudo,
                min_bytes=int(declaracion.get("min_bytes") or 1),
                max_bytes=int(declaracion.get("max_bytes") or 1_000_000),
            ),
        }
    if tipo == "imagen":
        return validar_imagen(
            ruta,
            ancho=declaracion.get("ancho"),
            alto=declaracion.get("alto"),
            tipo=declaracion.get("formato"),
            min_bytes=int(declaracion.get("min_bytes") or 64),
        )
    if tipo == "audio":
        return validar_audio(
            ruta,
            duracion_s=declaracion.get("duracion_s"),
            hz=declaracion.get("hz"),
            canales=declaracion.get("canales"),
            tolerancia_s=float(declaracion.get("tolerancia_s") or 0.1),
            min_bytes=int(declaracion.get("min_bytes") or 64),
        )
    if tipo == "video":
        return validar_video(
            ruta,
            duracion_s=declaracion.get("duracion_s"),
            ancho=declaracion.get("ancho"),
            alto=declaracion.get("alto"),
            tolerancia_s=float(declaracion.get("tolerancia_s") or 0.2),
            min_bytes=int(declaracion.get("min_bytes") or 1024),
        )
    raise SalidaInvalida(f"tipo de salida no soportado: {tipo!r}")
