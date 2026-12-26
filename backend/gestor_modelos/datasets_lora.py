"""Contrato del dataset de pares imagen/texto para LoRA.

Este módulo es SOLO la preparación del dataset: define el manifiesto v1, lo valida, calcula su identidad y lo
importa a un destino verificado del almacenamiento de datos. No entrena, no instala el entrenador, no carga
`pickle`, no ejecuta scripts del dataset y no escribe pesos del modelo base (eso es del entrenamiento).

Decisiones que no son obvias:

- **Un solo tipo de tarea en v1**: `texto_a_imagen`, con cada imagen emparejada con un `caption` UTF-8 en texto
  plano y el mismo nombre base, que es la forma que documenta mflux. Imagen-a-imagen/edit tiene otra semántica y
  queda para otra versión del esquema.
- **Identidad = JCS + SHA-256, y la fecha queda fuera.** El `digest` se calcula sobre el manifiesto normalizado
  *sin* `creado` ni `digest` y con las muestras ordenadas por `id`, así que el orden de enumeración del sistema de
  archivos no cambia la identidad y un cambio de prompt, licencia, procedencia o revisión base sí. El esquema no
  admite números de coma flotante ni `NaN`/`Infinity`, que es lo único de RFC 8785 que este contrato no necesita.
- **Licencia y derechos son obligatorios y se declaran por muestra.** Cada muestra lleva su licencia, su
  `rights_basis` y su `procedencia` (origen y referencia no personal): el dataset no replica un único valor a
  todas. `LicenseRef-*` exige el documento que define la licencia dentro del paquete (`licenses/<nombre>`), con
  su hash, así que una referencia sin documento se rechaza. Licencia ausente, desconocida o contradictoria con la
  del dataset se rechaza: «está en Internet» no autoriza entrenar.
- **La copia importada se sanea (EXIF y metadatos) antes de calcular sus hashes** y el original no se toca. Se
  retiran *todos* los segmentos identificables: en JPEG, cualquier APPn salvo JFIF y Adobe, y los comentarios
  (incluye APP1/EXIF/XMP, APP2/ICC, APP13/IPTC); en PNG, los chunks de texto, EXIF, fecha y `iCCP`, porque un
  perfil ICC lleva etiquetas de texto (`desc`, `cprt`). El hash es de los bytes saneados.
- **Destino**: la raíz asignada *explícitamente* al tipo `datasets` de `almacenamiento.json`, resuelta con
  `almacenamiento_config` (la misma que usa la app), con volumen conectado, identidad válida y sin ser la raíz del
  disco del sistema. No hay reserva automática del troncal, del disco interno, del HOME ni de los temporales: sin
  asignación válida se falla cerrado antes de copiar.
- **Promoción sin reemplazo.** El destino final se reserva con `mkdir` exclusivo (una sola operación atómica que
  falla si otro trabajo publicó ese hueco) y solo después se mueven los archivos, con el manifiesto al final. No se
  renombra un directorio sobre el destino: en macOS un `rename` podría sustituir un directorio vacío ajeno.
- **Marca de reserva firmada.** Dentro del destino reservado se escribe `.reserva-brida` con la huella de la
  máquina (hash del IOPlatformUUID), el PID, su hora de arranque y un nonce, firmados con HMAC-SHA256 sobre el
  destino relativo con una clave local de 32 bytes (`~/.config/brida/reservas.clave`, `0600`). Solo una marca que
  verifica con esa clave, de este Mac y cuyo proceso ya no existe (o cuyo PID es ahora otro proceso, con otra hora
  de arranque) se reclama; la reclamación renombra el destino (`RENAME_EXCL`) a un nombre único y vuelve a
  comprobar inodo, ausencia de manifiesto y bytes de la marca.
- **La recuperación nunca borra.** Lo reclamado se mueve (`RENAME_EXCL`) a `<raíz>/.cuarentena-brida/<id>`, con una
  marca HMAC propia que firma la hora de entrada. Una purga aparte, al inicio de cada importación y con tope de
  entradas, retira solo entradas propias con más de 24 h y sin `manifest.json`; con manifiesto se informan como
  incompletas para revisión y no se tocan. Para la identidad se ejecutan `ioreg` y `ps` con argumentos fijos, sin
  shell y con tope de tiempo; nada del dataset se ejecuta.
- **Diagnósticos redactados y sin rutas.** Ninguna respuesta devuelve rutas absolutas: la importación informa de
  `dataset_id`, `digest`, trabajo y conteos, y el estado informa de identificadores y categorías. Ningún mensaje
  reproduce un caption, un nombre de archivo, una ruta personal ni un literal sensible.

Uso por CLI (vía real, sin tocar la allowlist app↔CLI de `modelos-control`):

    python3.12 -m gestor_modelos.datasets_lora validar <carpeta> --json
    python3.12 -m gestor_modelos.datasets_lora importar --json-stdin
    python3.12 -m gestor_modelos.datasets_lora estado --json
"""
from __future__ import annotations

import argparse
import contextlib
import ctypes
import errno
import hashlib
import hmac
import json
import os
import re
import secrets
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time
import unicodedata
import uuid

from . import almacenamiento_config, espacio, util
from .tabla_procesos import salida_ps_pid

VERSION_ESQUEMA = "lora-dataset/1"
TAREA = "texto_a_imagen"
ESQUEMAS_CONOCIDOS = (VERSION_ESQUEMA,)
MAX_STDIN = 64 * 1024

# Extensiones admitidas y su tipo real: la cabecera tiene que coincidir con la extensión.
EXTENSIONES = {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg"}
# Perfiles del entrenador (mflux 0.24.0, familia FLUX.2 Klein Base 4B). Los límites vienen del perfil, nunca
# del fichero que llega.
PERFILES = {
    ("mflux", "0.24.0"): {
        "perfil": "flux2-klein-base-4b",
        "max_muestras": 5000,
        "max_bytes_imagen": 40 * 1024 ** 3 // 1024,   # 40 MiB por imagen
        "min_lado": 64,
        "max_lado": 4096,
        "max_bytes_caption": 2000,
        "max_bytes_licencia": 64 * 1024,
    },
}
# mflux 0.24.0 también entrena Krea 2 Raw (base técnica). Los límites del dataset guardan los ficheros de
# entrada y no dependen de la base, así que el perfil de Krea comparte los de la misma versión de entrenador y
# sólo cambia la etiqueta. PERFILES conserva su entrada tal cual.
PERFILES_ADICIONALES = {
    ("mflux", "0.24.0", "krea-2-raw"): {**PERFILES[("mflux", "0.24.0")], "perfil": "krea-2-raw"},
}


def _perfil_admitido(nombre: str, version: str, perfil: str) -> dict | None:
    """Perfil de entrenador admitido para esa versión y ese perfil, o None si la combinación no está en la
    allowlist. Una versión puede entrenar más de una base: los perfiles adicionales se consultan primero y, si
    no hay, el perfil de la versión manda cuando coincide su etiqueta."""
    conf = PERFILES_ADICIONALES.get((nombre, version, perfil))
    if conf is not None:
        return conf
    base = PERFILES.get((nombre, version))
    if base is not None and perfil == base["perfil"]:
        return base
    return None


# Licencias de datos admitidas (SPDX reconocida) o `LicenseRef-<documento>`, que además exige el documento. No es
# una lista de conveniencia: lo que no esté aquí se rechaza en vez de aceptarse por defecto.
LICENCIAS = frozenset({
    "CC0-1.0", "CC-BY-4.0", "CC-BY-SA-4.0", "CC-BY-NC-4.0", "CC-BY-ND-4.0", "MIT", "Apache-2.0", "BSD-3-Clause",
    "PDDL-1.0", "ODbL-1.0",
})
# Bases de derechos admitidas; es un vocabulario cerrado, no texto libre.
DERECHOS = ("propiedad", "permiso_explicito", "dominio_publico", "licencia_abierta")
# Procedencia declarada por muestra (cada muestra conserva la suya). Vocabulario cerrado y una referencia corta y
# no personal.
ORIGENES = ("propia", "encargo", "cesion", "licencia", "banco")
FORMATOS_BASE = ("safetensors",)
RE_LICENCIA_REF = re.compile(r"LicenseRef-[A-Za-z0-9][A-Za-z0-9.-]{1,80}")
RE_SLUG = re.compile(r"[a-z0-9][a-z0-9_-]{1,60}")
RE_VERSION = re.compile(r"\d+\.\d+\.\d+")
RE_REVISION = re.compile(r"(?:[0-9a-f]{40}|[0-9a-f]{64})")
RE_SHA = re.compile(r"sha256:[0-9a-f]{64}")
RE_FECHA = re.compile(r"\d{4}-\d{2}-\d{2}")

RAIZ_DATASETS = "datasets"
SUBDIR_DATASETS = "lora"
NOMBRE_MANIFIESTO = "manifest.json"
NOMBRE_PROCEDENCIA = "procedencia.json"
CARPETA_MUESTRAS = "samples"
CARPETA_LICENCIAS = "licenses"
# Marca de reserva del destino final: la escribe el trabajo que hizo el `mkdir` exclusivo y la retira al terminar.
# Si un corte duro (pánico, apagado) deja el destino sin manifiesto, la marca permite reclamarlo solo cuando es de
# este mismo Mac y su proceso ya no vive; la de otro Mac (el volumen de datos se comparte por SMB) nunca se reclama.
NOMBRE_RESERVA = ".reserva-brida"


class ErrorDataset(ValueError):
    """Un paquete, un manifiesto o un destino no cumplen el contrato.

    `codigo` es estable y `campo` señala dónde (siempre una categoría del esquema, nunca un nombre bruto de
    archivo ni una ruta); el mensaje NUNCA replica el literal del usuario, solo la categoría.
    """

    def __init__(self, codigo: str, campo: str, detalle: str = ""):
        self.codigo = codigo
        self.campo = campo
        self.detalle = detalle
        super().__init__(f"{campo}: {detalle}" if detalle else campo)

    def como_dict(self) -> dict:
        return {"codigo": self.codigo, "campo": self.campo, "mensaje": self.detalle or self.campo}


# ── Identidad: normalización y canonicalización ──────────────────────────────────────────────────────────────────
def normalizar_texto(texto: str) -> str:
    """NFC, sin caracteres de control salvo salto de línea y tabulador, sin espacios en los extremos."""
    if not isinstance(texto, str):
        raise ErrorDataset("tipo", "texto", "se esperaba una cadena")
    limpio = unicodedata.normalize("NFC", texto)
    if any(ord(c) < 32 and c not in "\n\t" for c in limpio):
        raise ErrorDataset("control", "texto", "hay caracteres de control no permitidos")
    return limpio.strip()


def _canonico(valor, *, ruta: str = "$") -> str:
    """JSON canónico mínimo (RFC 8785 en lo que este contrato usa): claves ordenadas, sin espacios, UTF-8.

    El esquema prohíbe números de coma flotante, así que no hay que resolver la serialización de `double` de JCS
    ni los casos de `-0`; `NaN`/`Infinity` se rechazan en vez de serializarse.
    """
    if valor is None:
        return "null"
    if isinstance(valor, bool):
        return "true" if valor else "false"
    if isinstance(valor, int):
        return str(valor)
    if isinstance(valor, float):
        raise ErrorDataset("tipo", ruta, "el contrato no admite números de coma flotante")
    if isinstance(valor, str):
        return json.dumps(normalizar_texto(valor), ensure_ascii=False, separators=(",", ":"))
    if isinstance(valor, (list, tuple)):
        return "[" + ",".join(_canonico(v, ruta=ruta) for v in valor) + "]"
    if isinstance(valor, dict):
        for clave in valor:
            if not isinstance(clave, str):
                raise ErrorDataset("tipo", ruta, "las claves del JSON tienen que ser cadenas")
        # El campo del error es siempre la categoría `ruta`: una clave del usuario nunca llega al diagnóstico.
        partes = [f"{json.dumps(normalizar_texto(k), ensure_ascii=False)}:{_canonico(valor[k], ruta=ruta)}"
                  for k in sorted(valor)]
        return "{" + ",".join(partes) + "}"
    raise ErrorDataset("tipo", ruta, f"tipo no permitido: {type(valor).__name__}")


def sha256_bytes(datos: bytes) -> str:
    return "sha256:" + hashlib.sha256(datos).hexdigest()


def sha256_json(valor) -> str:
    return sha256_bytes(_canonico(valor).encode("utf-8"))


def objeto_de_identidad(manifiesto: dict) -> dict:
    """Lo que entra en el digest: el manifiesto sin fecha ni digest, con las muestras ordenadas por `id`."""
    cuerpo = {k: v for k, v in manifiesto.items() if k not in ("creado", "digest")}
    if isinstance(cuerpo.get("muestras"), list):
        cuerpo["muestras"] = sorted(cuerpo["muestras"], key=lambda m: str((m or {}).get("id") or ""))
    return cuerpo


def digest_de(manifiesto: dict) -> str:
    return sha256_json(objeto_de_identidad(manifiesto))


# ── Lectura de imágenes: tipo real, dimensiones y saneado de metadatos ──────────────────────────────────────────
_PNG_FIRMA = b"\x89PNG\r\n\x1a\n"
# Chunks de PNG que se conservan: los críticos y los de color sin texto. Todo lo demás (eXIf, tEXt, iTXt, zTXt,
# tIME, iCCP…) es metadato identificable y sale de la copia. `iCCP` lleva un perfil ICC cuyas etiquetas `desc` y
# `cprt` son texto libre del autor; `sRGB`/`gAMA`/`cHRM` cubren el color habitual.
_PNG_CONSERVADOS = frozenset({b"IHDR", b"PLTE", b"IDAT", b"IEND", b"tRNS", b"sRGB", b"gAMA", b"cHRM"})
# Segmentos APP de JPEG que se conservan: JFIF (APP0) y Adobe (APP14, necesario para el color CMYK). Cualquier
# otro APPn es metadato del autor: EXIF/XMP (APP1), ICC (APP2), IPTC/Photoshop (APP13), MPF, etc.
_JPEG_APP_CONSERVADOS = frozenset({0xE0, 0xEE})


def _png_dimensiones(datos: bytes) -> tuple[int, int]:
    if len(datos) < 33 or datos[:8] != _PNG_FIRMA or datos[12:16] != b"IHDR":
        raise ErrorDataset("cabecera", "imagen", "no es un PNG válido")
    ancho, alto = struct.unpack(">II", datos[16:24])
    return int(ancho), int(alto)


def _png_saneado(datos: bytes) -> bytes:
    """Recorre los chunks y descarta los de metadatos. No recomprime IDAT: los píxeles no cambian."""
    salida = bytearray(_PNG_FIRMA)
    posicion = 8
    while posicion + 12 <= len(datos):
        largo = struct.unpack(">I", datos[posicion:posicion + 4])[0]
        tipo = datos[posicion + 4:posicion + 8]
        fin = posicion + 12 + largo
        if fin > len(datos):
            raise ErrorDataset("corrupta", "imagen", "chunk truncado")
        if tipo in _PNG_CONSERVADOS:
            salida += datos[posicion:fin]
        posicion = fin
        if tipo == b"IEND":
            return bytes(salida)
    raise ErrorDataset("corrupta", "imagen", "falta el final del PNG")


def _jpeg_dimensiones(datos: bytes) -> tuple[int, int]:
    if len(datos) < 4 or datos[:2] != b"\xff\xd8":
        raise ErrorDataset("cabecera", "imagen", "no es un JPEG válido")
    posicion = 2
    while posicion + 4 <= len(datos):
        if datos[posicion] != 0xFF:
            raise ErrorDataset("corrupta", "imagen", "estructura de JPEG no válida")
        marcador = datos[posicion + 1]
        if marcador in (0xD8, 0x01) or 0xD0 <= marcador <= 0xD7:
            posicion += 2
            continue
        largo = struct.unpack(">H", datos[posicion + 2:posicion + 4])[0]
        if largo < 2 or posicion + 2 + largo > len(datos):
            raise ErrorDataset("corrupta", "imagen", "segmento truncado")
        if marcador in (0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF):
            if posicion + 9 > len(datos):
                raise ErrorDataset("corrupta", "imagen", "cabecera de imagen truncada")
            alto, ancho = struct.unpack(">HH", datos[posicion + 5:posicion + 9])
            return int(ancho), int(alto)
        posicion += 2 + largo
    raise ErrorDataset("corrupta", "imagen", "no se encontró la cabecera de la imagen")


def _jpeg_segmento_conservado(marcador: int, segmento: bytes) -> bool:
    """¿Se conserva este segmento? Fuera los comentarios y todo APPn salvo JFIF sin miniatura y Adobe.

    Un APP0 JFIF de 16 bytes no lleva miniatura; si la lleva (o es JFXX) es una copia de la imagen original con
    su propio contenido, así que sale igual que el EXIF.
    """
    if marcador == 0xFE:
        return False
    if 0xE0 <= marcador <= 0xEF:
        if marcador not in _JPEG_APP_CONSERVADOS:
            return False
        if marcador == 0xE0:
            return len(segmento) == 18 and segmento[4:9] == b"JFIF\x00" and segmento[16:18] == b"\x00\x00"
    return True


def _jpeg_saneado(datos: bytes) -> bytes:
    """Reconstruye el JPEG segmento a segmento: descarta todo APPn no esencial (EXIF/XMP, ICC, IPTC/Photoshop…) y
    los comentarios, también entre escaneos de un JPEG progresivo, y lo que venga después del fin de imagen (EOI),
    donde se puede esconder otro archivo. Los datos entrópicos se copian sin recomprimir."""
    if len(datos) < 4 or datos[:2] != b"\xff\xd8":
        raise ErrorDataset("cabecera", "imagen", "no es un JPEG válido")
    salida = bytearray(b"\xff\xd8")
    posicion, total = 2, len(datos)
    while posicion < total:
        if datos[posicion] != 0xFF:
            raise ErrorDataset("corrupta", "imagen", "estructura de JPEG no válida")
        while posicion + 1 < total and datos[posicion + 1] == 0xFF:   # bytes de relleno antes de un marcador
            posicion += 1
        if posicion + 1 >= total:
            break
        marcador = datos[posicion + 1]
        if marcador == 0xD9:                       # fin de imagen: lo que haya detrás no se copia
            salida += b"\xff\xd9"
            return bytes(salida)
        if marcador == 0x01 or 0xD0 <= marcador <= 0xD7:
            salida += datos[posicion:posicion + 2]
            posicion += 2
            continue
        if posicion + 4 > total:
            break
        largo = struct.unpack(">H", datos[posicion + 2:posicion + 4])[0]
        fin = posicion + 2 + largo
        if largo < 2 or fin > total:
            raise ErrorDataset("corrupta", "imagen", "segmento truncado")
        if _jpeg_segmento_conservado(marcador, datos[posicion:fin]):
            salida += datos[posicion:fin]
        posicion = fin
        if marcador == 0xDA:
            # Datos entrópicos: llegan hasta el primer 0xFF que no sea relleno (FF00), reinicio (RSTn) ni otro 0xFF.
            inicio = posicion
            while posicion + 1 < total:
                siguiente = datos[posicion + 1]
                if datos[posicion] == 0xFF and siguiente not in (0x00, 0xFF) and not 0xD0 <= siguiente <= 0xD7:
                    break
                posicion += 1
            else:
                raise ErrorDataset("corrupta", "imagen", "JPEG sin fin de imagen")
            salida += datos[inicio:posicion]
    raise ErrorDataset("corrupta", "imagen", "JPEG sin fin de imagen")


def _leer_regular(ruta: str, limite: int, campo: str) -> bytes:
    """Lee hasta `limite` bytes de un archivo regular sin seguir un enlace en el último tramo.

    `islink` antes de `open` deja una ventana: si alguien cambia el archivo por un enlace entre las dos llamadas,
    `open` lo seguiría. Con `O_NOFOLLOW` el propio `open` falla con un enlace, y `fstat` sobre el descriptor ya
    abierto confirma que es un archivo regular (`O_NONBLOCK` evita quedarse esperando en una FIFO).
    """
    try:
        fd = os.open(ruta, os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_NONBLOCK", 0))
    except OSError as error:
        if error.errno == errno.ELOOP:
            raise ErrorDataset("enlace", campo, "los enlaces simbólicos no forman parte del paquete") from None
        raise ErrorDataset("falta", campo, "no se puede leer el archivo") from None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            raise ErrorDataset("especial", campo, "solo archivos regulares")
        if info.st_size > limite:
            raise ErrorDataset("tamano", campo, "supera el máximo del perfil")
        partes, restante = [], limite + 1
        while restante > 0:
            bloque = os.read(fd, min(restante, 1024 * 1024))
            if not bloque:
                break
            partes.append(bloque)
            restante -= len(bloque)
    finally:
        os.close(fd)
    datos = b"".join(partes)
    if len(datos) > limite:
        raise ErrorDataset("tamano", campo, "supera el máximo del perfil")
    return datos


def inspeccionar_imagen(ruta: str, extension: str, perfil: dict) -> dict:
    """Valida tipo real, cabecera, tamaño y dimensiones; devuelve los bytes saneados y sus datos."""
    if os.path.islink(ruta):
        raise ErrorDataset("enlace", "imagen", "los enlaces simbólicos no forman parte del paquete")
    if not os.path.isfile(ruta):
        raise ErrorDataset("falta", "imagen", "no es un archivo regular")
    datos = _leer_regular(ruta, perfil["max_bytes_imagen"], "imagen")
    tipo = EXTENSIONES[extension]
    if tipo == "image/png":
        ancho, alto = _png_dimensiones(datos)
        saneado = _png_saneado(datos)
    else:
        ancho, alto = _jpeg_dimensiones(datos)
        saneado = _jpeg_saneado(datos)
    for lado in (ancho, alto):
        if lado < perfil["min_lado"] or lado > perfil["max_lado"]:
            raise ErrorDataset("dimensiones", "imagen", "fuera de los límites del perfil")
    return {"ancho": ancho, "alto": alto, "bytes_saneados": saneado, "sha256": sha256_bytes(saneado)}


# ── Privacidad: secretos y rutas personales, siempre redactado ────────────────────────────────────────────────
_SECRETO = re.compile(
    r"(?:sk-[A-Za-z0-9]{16,}|hf_[A-Za-z0-9]{20,}|ghp_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|"
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----|xox[baprs]-[A-Za-z0-9-]{10,}|api[_-]?key\s*[:=]\s*\S)", re.I)
_RUTA_PERSONAL = re.compile(r"(?:/Users/[A-Za-z0-9._-]+|/home/[A-Za-z0-9._-]+|[A-Za-z]:\\\\Users\\\\[^\\\\\s]+)")
_CORREO = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
_ESQUEMA_REMOTO = re.compile(r"(?:https?|ftp|s3|gs)://", re.I)


def categoria_sensible(texto: str) -> str | None:
    """Categoría del problema de privacidad, o None. Solo la categoría: nunca el valor que la disparó."""
    if not isinstance(texto, str) or not texto:
        return None
    if _SECRETO.search(texto):
        return "secreto"
    if _RUTA_PERSONAL.search(texto):
        return "ruta_personal"
    if _CORREO.search(texto):
        return "cuenta"
    if _ESQUEMA_REMOTO.search(texto):
        return "referencia_remota"
    return None


def _revisar_texto(valor, campo: str) -> str:
    limpio = normalizar_texto(valor)
    categoria = categoria_sensible(limpio)
    if categoria:
        raise ErrorDataset(categoria, campo, f"el campo parece contener {categoria.replace('_', ' ')}")
    return limpio


# ── Validación del manifiesto ───────────────────────────────────────────────────────────────────────────────────
_CLAVES_MANIFIESTO = ("schema_version", "dataset_id", "task_type", "creado", "entrenador", "modelo_base",
                      "licencia", "muestras", "digest")
_CLAVES_MUESTRA = ("id", "imagen", "caption", "sha256_imagen", "sha256_caption", "licencia", "rights_basis",
                   "procedencia")
_CLAVES_ENTRENADOR = ("nombre", "version", "perfil")
_CLAVES_BASE = ("id", "revision", "formato", "licencia")
_CLAVES_LICENCIA = ("spdx", "rights_basis", "documento")
_CLAVES_PROCEDENCIA = ("origen", "referencia")
_CLAVES_DOCUMENTO = ("ruta", "sha256")


def _exigir_claves(objeto, permitidas, campo: str, requeridas=None) -> None:
    """Exige un objeto con las claves requeridas y sin sobrantes. El nombre de un sobrante no se publica: podría
    ser un secreto del usuario, así que el campo es la categoría `adicional`."""
    if not isinstance(objeto, dict):
        raise ErrorDataset("tipo", campo, "se esperaba un objeto")
    if set(objeto) - set(permitidas):
        raise ErrorDataset("adicional", f"{campo}.adicional", "propiedad no permitida")
    exigidas = permitidas if requeridas is None else requeridas
    faltan = sorted(set(exigidas) - set(objeto))
    if faltan:
        raise ErrorDataset("requerida", f"{campo}.{faltan[0]}", "propiedad requerida ausente")


def _licencia_valida(valor, campo: str) -> str:
    if not isinstance(valor, str):
        raise ErrorDataset("tipo", campo, "se esperaba una cadena")
    limpio = valor.strip()
    if limpio in LICENCIAS or RE_LICENCIA_REF.fullmatch(limpio):
        return limpio
    raise ErrorDataset("licencia", campo, "licencia ausente o desconocida")


def _derechos_validos(valor, campo: str) -> str:
    if valor not in DERECHOS:
        raise ErrorDataset("derechos", campo, "base de derechos ausente o no admitida")
    return valor


def _es_licencia_ref(licencia: str) -> bool:
    return bool(RE_LICENCIA_REF.fullmatch(licencia))


def _ruta_de_licencia(valor, campo: str) -> str:
    """`licenses/<nombre>`: un nombre relativo, dentro del paquete, sin traversal ni ocultos."""
    if not isinstance(valor, str):
        raise ErrorDataset("tipo", campo, "se esperaba una cadena")
    if os.path.isabs(valor) or "\\" in valor or ".." in valor.split("/"):
        raise ErrorDataset("ruta", campo, "solo se admiten nombres relativos al paquete")
    if not valor.startswith(CARPETA_LICENCIAS + "/") or valor.count("/") != 1:
        raise ErrorDataset("ruta", campo, "el documento de licencia tiene que estar en licenses/")
    if os.path.basename(valor).startswith("."):
        raise ErrorDataset("oculto", campo, "archivo oculto no permitido")
    return valor


def _documento_de_licencia(valor, campo: str) -> dict:
    _exigir_claves(valor, _CLAVES_DOCUMENTO, campo)
    ruta = _ruta_de_licencia(valor["ruta"], f"{campo}.ruta")
    if not isinstance(valor["sha256"], str) or not RE_SHA.fullmatch(valor["sha256"]):
        raise ErrorDataset("hash", f"{campo}.sha256", "hash del documento ausente o mal formado")
    return {"ruta": ruta, "sha256": valor["sha256"]}


def _licencia_del_dataset(valor, campo: str) -> dict:
    """Licencia del dataset: `spdx` y `rights_basis` siempre; `documento` solo (y obligatorio) con `LicenseRef`."""
    _exigir_claves(valor, _CLAVES_LICENCIA, campo, requeridas=("spdx", "rights_basis"))
    spdx = _licencia_valida(valor["spdx"], f"{campo}.spdx")
    derechos = _derechos_validos(valor["rights_basis"], f"{campo}.rights_basis")
    if _es_licencia_ref(spdx):
        if "documento" not in valor:
            raise ErrorDataset("licencia", f"{campo}.documento",
                               "una licencia LicenseRef exige el documento que la define")
        return {"spdx": spdx, "rights_basis": derechos,
                "documento": _documento_de_licencia(valor["documento"], f"{campo}.documento")}
    if "documento" in valor:
        raise ErrorDataset("licencia", f"{campo}.documento", "solo las licencias LicenseRef llevan documento")
    return {"spdx": spdx, "rights_basis": derechos}


def _procedencia_valida(valor, campo: str) -> dict:
    """Procedencia por muestra: un origen del vocabulario y una referencia corta, opcional y no personal."""
    _exigir_claves(valor, _CLAVES_PROCEDENCIA, campo)
    origen = valor["origen"]
    if origen not in ORIGENES:
        raise ErrorDataset("procedencia", f"{campo}.origen", "origen de la muestra no admitido")
    referencia = valor["referencia"]
    if referencia is not None:
        referencia = _revisar_texto(referencia, f"{campo}.referencia")
        if not RE_SLUG.fullmatch(referencia) or categoria_sensible(referencia):
            raise ErrorDataset("procedencia", f"{campo}.referencia", "referencia no válida")
    return {"origen": origen, "referencia": referencia}


def validar_manifiesto(manifiesto, *, hashes: dict | None = None) -> dict:
    """Valida el manifiesto contra el esquema v1; si se dan `hashes`, comprueba también la identidad global."""
    _exigir_claves(manifiesto, _CLAVES_MANIFIESTO, "manifest")
    esquema = manifiesto["schema_version"]
    if esquema not in ESQUEMAS_CONOCIDOS:
        raise ErrorDataset("esquema", "manifest.schema_version", "versión de esquema desconocida; no se migra sola")
    if not isinstance(manifiesto["dataset_id"], str) or not RE_SLUG.fullmatch(manifiesto["dataset_id"]):
        raise ErrorDataset("identificador", "manifest.dataset_id", "identificador no válido (minúsculas y guion)")
    if manifiesto["task_type"] != TAREA:
        raise ErrorDataset("tarea", "manifest.task_type", f"solo se admite «{TAREA}» en el esquema v1")
    if not isinstance(manifiesto["creado"], str) or not RE_FECHA.fullmatch(manifiesto["creado"]):
        raise ErrorDataset("fecha", "manifest.creado", "fecha de creación no válida")
    entrenador = manifiesto["entrenador"]
    _exigir_claves(entrenador, _CLAVES_ENTRENADOR, "manifest.entrenador")
    perfil = _perfil_admitido(entrenador["nombre"], entrenador["version"], entrenador["perfil"])
    if perfil is None:
        if (entrenador["nombre"], entrenador["version"]) in PERFILES:
            raise ErrorDataset("entrenador", "manifest.entrenador.perfil", "perfil no compatible con esa versión")
        raise ErrorDataset("entrenador", "manifest.entrenador", "entrenador o versión fuera de la allowlist")
    base = manifiesto["modelo_base"]
    _exigir_claves(base, _CLAVES_BASE, "manifest.modelo_base")
    _revisar_texto(base["id"], "manifest.modelo_base.id")
    if not isinstance(base["revision"], str) or not RE_REVISION.fullmatch(base["revision"]):
        raise ErrorDataset("revision", "manifest.modelo_base.revision", "revisión o digest no válido")
    if base["formato"] not in FORMATOS_BASE:
        raise ErrorDataset("formato", "manifest.modelo_base.formato", "formato de pesos no admitido")
    _licencia_valida(base["licencia"], "manifest.modelo_base.licencia")
    licencia = _licencia_del_dataset(manifiesto["licencia"], "manifest.licencia")
    muestras = manifiesto["muestras"]
    if not isinstance(muestras, list) or not muestras:
        raise ErrorDataset("muestras", "manifest.muestras", "el dataset no tiene muestras")
    if len(muestras) > perfil["max_muestras"]:
        raise ErrorDataset("muestras", "manifest.muestras", "supera el máximo del perfil")
    vistos_id, vistos_nombre = set(), set()
    for posicion, muestra in enumerate(muestras):
        campo = f"manifest.muestras[{posicion}]"
        _exigir_claves(muestra, _CLAVES_MUESTRA, campo)
        ident = muestra["id"]
        if not isinstance(ident, str) or not RE_SLUG.fullmatch(ident):
            raise ErrorDataset("identificador", f"{campo}.id", "identificador no válido")
        if ident in vistos_id:
            raise ErrorDataset("duplicado", f"{campo}.id", "identificador repetido")
        vistos_id.add(ident)
        for clave_nombre in ("imagen", "caption"):
            relativo = muestra[clave_nombre]
            if not isinstance(relativo, str):
                raise ErrorDataset("tipo", f"{campo}.{clave_nombre}", "se esperaba una cadena")
            if os.path.isabs(relativo) or ".." in relativo.split("/") or "\\" in relativo:
                raise ErrorDataset("ruta", f"{campo}.{clave_nombre}", "solo se admiten nombres relativos al paquete")
            if os.path.basename(relativo).startswith("."):
                raise ErrorDataset("oculto", f"{campo}.{clave_nombre}", "archivo oculto no permitido")
            if not relativo.startswith(CARPETA_MUESTRAS + "/") or relativo.count("/") != 1:
                raise ErrorDataset("ruta", f"{campo}.{clave_nombre}", "la muestra tiene que estar en samples/")
            if relativo in vistos_nombre:
                raise ErrorDataset("duplicado", f"{campo}.{clave_nombre}", "archivo repetido en el paquete")
            vistos_nombre.add(relativo)
        esperado_caption = f"{CARPETA_MUESTRAS}/{ident}.txt"
        if muestra["caption"] != esperado_caption:
            raise ErrorDataset("pareja", f"{campo}.caption", "el caption no comparte el nombre base de la muestra")
        extension = os.path.splitext(muestra["imagen"])[1].lower()
        if extension not in EXTENSIONES:
            raise ErrorDataset("extension", f"{campo}.imagen", "extensión no permitida")
        if muestra["imagen"] != f"{CARPETA_MUESTRAS}/{ident}{extension}":
            raise ErrorDataset("pareja", f"{campo}.imagen", "la imagen no comparte el nombre base de la muestra")
        for clave_hash in ("sha256_imagen", "sha256_caption"):
            if not isinstance(muestra[clave_hash], str) or not RE_SHA.fullmatch(muestra[clave_hash]):
                raise ErrorDataset("hash", f"{campo}.{clave_hash}", "hash ausente, truncado o mal formado")
        licencia_muestra = _licencia_valida(muestra["licencia"], f"{campo}.licencia")
        if licencia_muestra not in (licencia["spdx"], "CC0-1.0"):
            raise ErrorDataset("licencia", f"{campo}.licencia", "licencia de la muestra contradictoria con la del dataset")
        _derechos_validos(muestra["rights_basis"], f"{campo}.rights_basis")
        _procedencia_valida(muestra["procedencia"], f"{campo}.procedencia")
    if not isinstance(manifiesto["digest"], str) or not RE_SHA.fullmatch(manifiesto["digest"]):
        raise ErrorDataset("hash", "manifest.digest", "hash global ausente o mal formado")
    calculado = digest_de(manifiesto)
    if manifiesto["digest"] != calculado:
        raise ErrorDataset("hash", "manifest.digest", "el digest no coincide con el contenido canónico")
    if hashes is not None:
        documento = licencia.get("documento")
        if documento and hashes.get(documento["ruta"]) != documento["sha256"]:
            raise ErrorDataset("hash", "manifest.licencia.documento.sha256",
                               "el documento de licencia no coincide con su hash")
        for posicion, muestra in enumerate(muestras):
            if hashes.get(muestra["imagen"]) != muestra["sha256_imagen"]:
                raise ErrorDataset("hash", f"manifest.muestras[{posicion}].sha256_imagen",
                                   "el hash no coincide con los bytes saneados")
            if hashes.get(muestra["caption"]) != muestra["sha256_caption"]:
                raise ErrorDataset("hash", f"manifest.muestras[{posicion}].sha256_caption",
                                   "el hash no coincide con el caption del paquete")
    return manifiesto


# ── Paquete: lectura, saneado y manifiesto generado ────────────────────────────────────────────────────────────
def _leer_caption(ruta: str, perfil: dict) -> str:
    if os.path.islink(ruta):
        raise ErrorDataset("enlace", "caption", "los enlaces simbólicos no forman parte del paquete")
    if not os.path.isfile(ruta):
        raise ErrorDataset("pareja", "caption", "caption sin imagen o sin archivo")
    crudo = _leer_regular(ruta, perfil["max_bytes_caption"], "caption")
    try:
        texto = crudo.decode("utf-8")
    except UnicodeDecodeError:
        raise ErrorDataset("utf8", "caption", "el caption no es UTF-8 válido") from None
    limpio = _revisar_texto(texto, "caption")
    if not limpio.strip():
        raise ErrorDataset("vacio", "caption", "el caption está vacío")
    return limpio


def _muestras_del_directorio(carpeta: str) -> tuple[list[str], list[str]]:
    """(imágenes, captions) de `samples/`, sin seguir enlaces; rechaza ocultos, especiales y bases repetidas.

    Los diagnósticos usan categorías (`samples.oculto`, `samples.enlace`…), nunca el nombre del archivo.
    """
    muestras = os.path.join(carpeta, CARPETA_MUESTRAS)
    if os.path.islink(muestras) or not os.path.isdir(muestras):
        raise ErrorDataset("falta", CARPETA_MUESTRAS, "el paquete no tiene samples/")
    imagenes, captions, vistas = [], [], set()
    for nombre in sorted(os.listdir(muestras)):
        ruta = os.path.join(muestras, nombre)
        if nombre.startswith("."):
            raise ErrorDataset("oculto", "samples.oculto", "archivo oculto no permitido")
        if os.path.islink(ruta):
            raise ErrorDataset("enlace", "samples.enlace", "los enlaces no forman parte del paquete")
        if not os.path.isfile(ruta):
            raise ErrorDataset("especial", "samples.especial", "solo archivos regulares")
        base, extension = os.path.splitext(nombre)
        if extension.lower() in EXTENSIONES:
            if base in vistas:
                raise ErrorDataset("duplicado", "samples.duplicado", "dos imágenes comparten el mismo nombre base")
            vistas.add(base)
            imagenes.append(base)
        elif extension.lower() == ".txt":
            captions.append(base)
        else:
            raise ErrorDataset("extension", "samples.extension", "extensión no permitida")
    return imagenes, captions


def _documento_del_paquete(carpeta: str, ruta_relativa: str, perfil: dict) -> str:
    """Hash del documento de licencia que ya está en el paquete; sin seguir enlaces."""
    ruta = os.path.join(carpeta, ruta_relativa)
    if os.path.islink(ruta):
        raise ErrorDataset("enlace", "licencia.documento", "los enlaces no forman parte del paquete")
    if not os.path.isfile(ruta):
        raise ErrorDataset("falta", "licencia.documento", "el documento de licencia no está en el paquete")
    return sha256_bytes(_leer_regular(ruta, perfil["max_bytes_licencia"], "licencia.documento"))


def crear_manifiesto(carpeta: str, procedencia: dict) -> dict:
    """Construye y valida el manifiesto de un paquete de pares ya presente en `carpeta`.

    `procedencia` declara lo que el paquete no puede saber solo: identificador, licencia y derechos del dataset,
    procedencia por muestra, entrenador y modelo base. Las parejas se emparejan por nombre base y el hash es de
    los bytes saneados. La procedencia global sirve de valor por defecto; el mapa `muestras` permite declarar
    licencia, derechos y procedencia distintos para cada una.
    """
    _exigir_claves(procedencia, ("dataset_id", "licencia", "rights_basis", "entrenador", "modelo_base", "creado",
                                 "procedencia", "muestras", "licencia_documento"), "procedencia",
                   requeridas=("dataset_id", "licencia", "rights_basis", "entrenador", "modelo_base", "creado",
                               "procedencia"))
    if not isinstance(procedencia["dataset_id"], str) or not RE_SLUG.fullmatch(procedencia["dataset_id"]):
        raise ErrorDataset("identificador", "procedencia.dataset_id", "identificador no válido (minúsculas y guion)")
    if not isinstance(procedencia["creado"], str) or not RE_FECHA.fullmatch(procedencia["creado"]):
        raise ErrorDataset("fecha", "procedencia.creado", "fecha de creación no válida")
    spdx = _licencia_valida(procedencia["licencia"], "procedencia.licencia")
    derechos = _derechos_validos(procedencia["rights_basis"], "procedencia.rights_basis")
    licencia = {"spdx": spdx, "rights_basis": derechos}
    if _es_licencia_ref(spdx):
        if "licencia_documento" not in procedencia:
            raise ErrorDataset("licencia", "procedencia.licencia_documento",
                               "una licencia LicenseRef exige el documento que la define")
        licencia["documento"] = {"ruta": _ruta_de_licencia(procedencia["licencia_documento"],
                                                          "procedencia.licencia_documento"),
                                 "sha256": ""}
    elif "licencia_documento" in procedencia:
        raise ErrorDataset("licencia", "procedencia.licencia_documento",
                           "solo las licencias LicenseRef llevan documento")
    procedencia_global = _procedencia_valida(procedencia["procedencia"], "procedencia.procedencia")
    declaradas = procedencia.get("muestras") or {}
    if not isinstance(declaradas, dict):
        raise ErrorDataset("tipo", "procedencia.muestras", "se esperaba un mapa por identificador")
    entrenador = procedencia["entrenador"]
    _exigir_claves(entrenador, _CLAVES_ENTRENADOR, "procedencia.entrenador")
    perfil = PERFILES.get((entrenador["nombre"], entrenador["version"]))
    if perfil is None:
        raise ErrorDataset("entrenador", "procedencia.entrenador", "entrenador o versión fuera de la allowlist")
    # Las claves del modelo base se exigen antes de calcular el digest: una clave sobrante del usuario no puede
    # llegar a la canonicalización ni, por tanto, a un diagnóstico.
    _exigir_claves(procedencia["modelo_base"], _CLAVES_BASE, "procedencia.modelo_base")
    # La procedencia se comprueba ANTES de leer los archivos: sin derechos ni licencia no se valida nada más.
    imagenes, captions = _muestras_del_directorio(carpeta)
    if not imagenes:
        raise ErrorDataset("muestras", CARPETA_MUESTRAS, "el paquete no tiene imágenes")
    if set(imagenes) != set(captions):
        faltan_caption = sorted(set(imagenes) - set(captions))
        campo = "caption" if faltan_caption else "imagen"
        raise ErrorDataset("pareja", campo, "hay imágenes sin caption o captions sin imagen")
    if set(declaradas) - set(imagenes):
        raise ErrorDataset("adicional", "procedencia.muestras", "declara muestras que no están en el paquete")
    muestras = []
    for ident in sorted(imagenes):
        if not RE_SLUG.fullmatch(ident):
            raise ErrorDataset("identificador", CARPETA_MUESTRAS, "identificador no válido (minúsculas y guion)")
        entrada = declaradas.get(ident) or {}
        _exigir_claves(entrada, ("licencia", "rights_basis", "procedencia"), f"procedencia.muestras.{ident}",
                       requeridas=())
        licencia_muestra = _licencia_valida(entrada.get("licencia", spdx),
                                            f"procedencia.muestras.{ident}.licencia")
        derechos_muestra = _derechos_validos(entrada.get("rights_basis", derechos),
                                             f"procedencia.muestras.{ident}.rights_basis")
        if licencia_muestra not in (spdx, "CC0-1.0"):
            raise ErrorDataset("licencia", f"procedencia.muestras.{ident}.licencia",
                               "licencia de la muestra contradictoria con la del dataset")
        procedencia_muestra = _procedencia_valida(entrada.get("procedencia", procedencia_global),
                                                  f"procedencia.muestras.{ident}.procedencia")
        extension = next(e for e in EXTENSIONES
                         if os.path.isfile(os.path.join(carpeta, CARPETA_MUESTRAS, ident + e)))
        datos = inspeccionar_imagen(os.path.join(carpeta, CARPETA_MUESTRAS, ident + extension),
                                    extension.lower(), perfil)
        caption = _leer_caption(os.path.join(carpeta, CARPETA_MUESTRAS, ident + ".txt"), perfil)
        muestras.append({"id": ident, "imagen": f"{CARPETA_MUESTRAS}/{ident}{extension}",
                         "caption": f"{CARPETA_MUESTRAS}/{ident}.txt",
                         "sha256_imagen": datos["sha256"],
                         "sha256_caption": sha256_bytes(caption.encode("utf-8")),
                         "licencia": licencia_muestra, "rights_basis": derechos_muestra,
                         "procedencia": procedencia_muestra})
    if "documento" in licencia:
        licencia["documento"]["sha256"] = _documento_del_paquete(carpeta, licencia["documento"]["ruta"], perfil)
    manifiesto = {
        "schema_version": VERSION_ESQUEMA,
        "dataset_id": procedencia["dataset_id"],
        "task_type": TAREA,
        "creado": procedencia["creado"],
        "entrenador": {"nombre": entrenador["nombre"], "version": entrenador["version"],
                       "perfil": entrenador.get("perfil") or perfil["perfil"]},
        "modelo_base": procedencia["modelo_base"],
        "licencia": licencia,
        "muestras": muestras,
        "digest": "",
    }
    manifiesto["digest"] = digest_de(manifiesto)
    return validar_manifiesto(manifiesto)


def _hashes_del_paquete(carpeta: str, manifiesto: dict) -> dict:
    """Hashes de los bytes saneados de imagen, de los captions y del documento de licencia, como están en `carpeta`."""
    perfil = PERFILES[(manifiesto["entrenador"]["nombre"], manifiesto["entrenador"]["version"])]
    hashes = {}
    for muestra in manifiesto["muestras"]:
        ruta_imagen = os.path.join(carpeta, muestra["imagen"])
        hashes[muestra["imagen"]] = inspeccionar_imagen(
            ruta_imagen, os.path.splitext(muestra["imagen"])[1].lower(), perfil)["sha256"]
        caption = _leer_caption(os.path.join(carpeta, muestra["caption"]), perfil)
        hashes[muestra["caption"]] = sha256_bytes(caption.encode("utf-8"))
    documento = manifiesto["licencia"].get("documento")
    if documento:
        hashes[documento["ruta"]] = _documento_del_paquete(carpeta, documento["ruta"], perfil)
    return hashes


def validar_paquete(carpeta: str) -> dict:
    """Valida un paquete completo: manifiesto, parejas, hashes y digest. Devuelve el manifiesto validado."""
    if not isinstance(carpeta, str) or not os.path.isdir(carpeta):
        raise ErrorDataset("falta", "paquete", "la carpeta del paquete no existe")
    ruta = os.path.join(carpeta, NOMBRE_MANIFIESTO)
    if os.path.islink(ruta) or not os.path.isfile(ruta):
        raise ErrorDataset("falta", NOMBRE_MANIFIESTO, "el paquete no tiene manifiesto")
    try:
        with open(ruta, encoding="utf-8") as f:
            manifiesto = json.load(f)
    except (OSError, ValueError):
        raise ErrorDataset("json", NOMBRE_MANIFIESTO, "JSON inválido en el manifiesto") from None
    validar_manifiesto(manifiesto)
    imagenes, captions = _muestras_del_directorio(carpeta)
    declaradas = {os.path.basename(m["imagen"]).rsplit(".", 1)[0] for m in manifiesto["muestras"]}
    if set(imagenes) != declaradas or set(captions) != declaradas:
        raise ErrorDataset("pareja", CARPETA_MUESTRAS, "el manifiesto y los archivos no coinciden")
    hashes = _hashes_del_paquete(carpeta, manifiesto)
    validar_manifiesto(manifiesto, hashes=hashes)
    return manifiesto


# ── Destino: la raíz asignada a `datasets`, verificada antes de escribir ────────────────────────────────────────
def _asignacion_datasets() -> dict | None:
    """Volumen asignado *explícitamente* al tipo `datasets`.

    No se cae al troncal: un troncal sin asignación de `datasets` puede ser el disco del sistema, y el contrato
    prohíbe que el dataset acabe en el disco interno o en el HOME por una derivación automática.
    """
    config = almacenamiento_config.cargar()
    for adicional in config.get("adicionales") or []:
        if isinstance(adicional, dict) and "datasets" in (adicional.get("tipos") or []):
            return adicional.get("volumen")
    return None


# Carpetas que nunca guardan un dataset aunque una asignación acabe derivando a ellas: la carpeta personal y los
# temporales del sistema (los de `$BRIDA_TMP` cuelgan del repo, que está en la carpeta personal).
_TEMPORALES = ("/tmp", "/private/tmp", "/var/folders", "/private/var/folders", "/var/tmp", "/private/var/tmp")


def _bajo(ruta: str, raiz: str) -> bool:
    try:
        return os.path.commonpath([ruta, raiz]) == raiz
    except ValueError:
        return False


def _en_disco_interno_o_temporal(base: str, punto: str) -> bool:
    """True si el destino cae en el disco del Mac, en la carpeta personal o en un temporal. Falla cerrado.

    `verificar_volumen` da por bueno un montaje distinto de `/`, pero en macOS el volumen de datos del sistema
    (`/System/Volumes/Data`, donde viven el HOME y los temporales) es un montaje distinto de `/`, el sellado, y su
    `st_dev` no coincide con el de `/`. Por eso se compara el dispositivo del punto verificado con el de `/`, el de
    la carpeta personal y el del temporal del sistema; si no se puede leer, cuenta como interno.
    """
    punto_normal = os.path.normpath(punto)
    if punto_normal in (os.sep, "/System/Volumes/Data"):
        return True
    normalizada = os.path.normpath(base)
    personal = os.path.normpath(str(almacenamiento_config.carpeta_personal()))
    for prohibida in (personal, os.path.normpath(tempfile.gettempdir())) + _TEMPORALES:
        if _bajo(normalizada, prohibida):
            return True
    try:
        dispositivo = os.stat(punto_normal).st_dev
    except OSError:
        return True
    for interna in (os.sep, personal, tempfile.gettempdir()):
        try:
            if os.stat(interna).st_dev == dispositivo:
                return True
        except OSError:
            continue
    return False


def raiz_de_datasets() -> str:
    """Raíz efectiva para `datasets`, exigiendo asignación explícita, volumen conectado e identidad válida.

    Falla cerrado: sin asignación de `datasets`, desmontado, colgado, con otro volumen en su punto, sin identidad
    o derivando al disco del sistema no hay destino y no se busca uno de reserva (ni el troncal, ni el disco
    interno, ni el HOME, ni los temporales). El disco del Mac solo vale si la persona se lo asignó a los datasets, y
    sin la protección que lo impide.
    """
    asignacion = _asignacion_datasets()
    if not isinstance(asignacion, dict):
        raise ErrorDataset("destino", "almacenamiento",
                           "no hay un volumen asignado a los datasets; no hay destino de reserva")
    veredicto = almacenamiento_config.verificar_volumen(asignacion)
    if veredicto["estado"] != almacenamiento_config.CONECTADO:
        motivo = veredicto.get("motivo") or "no está conectado"
        raise ErrorDataset("destino", "almacenamiento",
                           f"el almacenamiento de datasets no está disponible ({motivo}); no hay destino de reserva")
    punto = str(veredicto.get("punto") or veredicto.get("raiz") or "")
    if not punto:
        raise ErrorDataset("destino", "almacenamiento", "no se sabe en qué disco está el almacenamiento de datasets")
    raiz = almacenamiento_config.raiz_modelos_biblioteca("datasets")
    if raiz is None:
        raise ErrorDataset("destino", "almacenamiento", "no se puede derivar la raíz de datasets del volumen")
    base = os.path.join(str(raiz), RAIZ_DATASETS, SUBDIR_DATASETS)
    en_este_mac = os.path.normpath(punto) == os.sep and _bajo(base, str(almacenamiento_config.raiz_modelos(os.sep)))
    if not en_este_mac and _en_disco_interno_o_temporal(base, punto):
        raise ErrorDataset("destino", "almacenamiento",
                           "la raíz de datasets caería en el disco del Mac, el HOME o un temporal; no hay destino")
    if not _cuelga_del_punto(base, veredicto):
        raise ErrorDataset("destino", "almacenamiento", "la raíz de datasets no cuelga del volumen verificado")
    return base


def _cuelga_del_punto(base: str, veredicto: dict) -> bool:
    """¿`base` cuelga del punto que `verificar_volumen` dio por bueno? Con la sonda tri-estado, sin colgarse.

    `verificar_volumen` ya comprobó identidad y respuesta del volumen; aquí solo se compara el prefijo de la raíz
    derivada con su punto, resolviendo cada tramo con `estado_ruta` (nunca `realpath` sobre un montaje mudo).
    """
    punto = str(veredicto.get("punto") or veredicto.get("raiz") or "")
    if not punto:
        return False
    estado_base, real_base = almacenamiento_config.estado_ruta(base)
    if estado_base == almacenamiento_config.INACCESIBLE:
        return False
    estado_punto, real_punto = almacenamiento_config.estado_ruta(punto)
    if estado_punto == almacenamiento_config.INACCESIBLE:
        return False
    raiz = real_punto or punto
    candidata = real_base or base
    try:
        return os.path.commonpath([candidata, raiz]) == raiz
    except ValueError:      # volúmenes distintos: no comparten prefijo
        return False


def destino_de(dataset_id: str, digest: str) -> str:
    """`<raíz de datasets>/lora/<dataset_id>/<digest sin el prefijo>`."""
    if not isinstance(dataset_id, str) or not RE_SLUG.fullmatch(dataset_id):
        raise ErrorDataset("identificador", "dataset_id", "identificador no válido")
    if not isinstance(digest, str) or not RE_SHA.fullmatch(digest):
        raise ErrorDataset("hash", "digest", "digest no válido")
    return os.path.join(raiz_de_datasets(), dataset_id, digest.split(":", 1)[1])


def destino_relativo(dataset_id: str, digest: str) -> str:
    """Identificador estable del destino, sin raíz: `datasets/lora/<dataset_id>/<digest>`. Es lo que se publica."""
    if not isinstance(dataset_id, str) or not RE_SLUG.fullmatch(dataset_id):
        raise ErrorDataset("identificador", "dataset_id", "identificador no válido")
    if not isinstance(digest, str) or not RE_SHA.fullmatch(digest):
        raise ErrorDataset("hash", "digest", "digest no válido")
    return "/".join((RAIZ_DATASETS, SUBDIR_DATASETS, dataset_id, digest.split(":", 1)[1]))


# ── Importación: staging hermano, reserva exclusiva del destino y promoción ────────────────────────────────────
def _copiar_saneado(origen: str, destino: str, extension: str, perfil: dict, cancelar) -> str:
    """Copia la imagen sin metadatos y devuelve su hash; `cancelar` puede abortar antes de escribir."""
    datos = inspeccionar_imagen(origen, extension, perfil)["bytes_saneados"]
    if cancelar is not None:
        cancelar("antes_de_copiar")
    os.makedirs(os.path.dirname(destino), exist_ok=True)
    fd = os.open(destino, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(datos)
        if cancelar is not None:
            cancelar("despues_de_copiar")
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(destino)
        raise
    return sha256_bytes(datos)


def _manifiesto_del_origen(origen: str) -> dict:
    """Manifiesto validado del origen: el que trae el paquete, o el que se crea desde `procedencia.json`."""
    if os.path.isfile(os.path.join(origen, NOMBRE_MANIFIESTO)):
        return validar_paquete(origen)
    procedencia = os.path.join(origen, NOMBRE_PROCEDENCIA)
    if not os.path.isfile(procedencia):
        raise ErrorDataset("falta", NOMBRE_PROCEDENCIA, "el origen no declara procedencia ni trae manifiesto")
    try:
        with open(procedencia, encoding="utf-8") as f:
            datos = json.load(f)
    except (OSError, ValueError):
        raise ErrorDataset("json", NOMBRE_PROCEDENCIA, "JSON inválido en la procedencia") from None
    return crear_manifiesto(origen, datos)


# ── Reserva del destino: marca firmada, identidad de proceso y reclamación atómica ─────────────────────────
VERSION_RESERVA = 3
LARGO_CLAVE = 32
_SUBPROCESO_ENV = {"LC_ALL": "C", "TZ": "UTC", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}
_id_maquina_cache: list = []


def _ruta_clave() -> str:
    """Clave local de las reservas: `~/.config/brida/reservas.clave`. Nunca en el volumen de datos ni en el repo.

    `raiz_de_datasets` rechaza cualquier raíz bajo la carpeta personal, así que la clave y los datasets nunca
    comparten volumen lógico: quien solo puede escribir en el volumen compartido no puede leerla.
    """
    return os.path.join(os.path.expanduser("~"), ".config", "brida", "reservas.clave")


def _leer_clave(ruta: str) -> bytes | None:
    """La clave solo vale si es un archivo regular propio, `0600`, sin enlaces y de 32 bytes exactos."""
    try:
        fd = os.open(ruta, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError:
        return None
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or stat.S_IMODE(info.st_mode) != 0o600 or info.st_size != LARGO_CLAVE):
            return None
        datos = os.read(fd, LARGO_CLAVE + 1)
    finally:
        os.close(fd)
    return datos if len(datos) == LARGO_CLAVE else None


def _clave_local(*, crear: bool) -> bytes | None:
    """Lee la clave local; con `crear`, la crea en exclusiva si no existe.

    La creación escribe primero un temporal propio y lo publica con `link`, que falla si ya existe: quien pierde la
    carrera lee la clave completa del ganador, nunca un archivo a medio escribir.
    """
    ruta = _ruta_clave()
    clave = _leer_clave(ruta)
    if clave is not None or not crear or os.path.lexists(ruta):
        return clave
    carpeta = os.path.dirname(ruta)
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    temporal = os.path.join(carpeta, f".reservas.clave.{uuid.uuid4().hex}")
    fd = os.open(temporal, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(secrets.token_bytes(LARGO_CLAVE))
            f.flush()
            os.fsync(f.fileno())
        with contextlib.suppress(FileExistsError):
            os.link(temporal, ruta)
    finally:
        with contextlib.suppress(OSError):
            os.unlink(temporal)
    return _leer_clave(ruta)


def _ejecutar(argv: list[str]) -> str | None:
    """Ejecuta una herramienta del sistema con argumentos fijos, sin shell, con entorno mínimo y tope de 5 s."""
    try:
        salida = subprocess.run(argv, capture_output=True, timeout=5, env=_SUBPROCESO_ENV, check=False)
    except (OSError, subprocess.SubprocessError):
        return None
    if salida.returncode != 0:
        return None
    return salida.stdout.decode("utf-8", "replace")


def _id_maquina() -> str | None:
    """IOPlatformUUID de este Mac (`ioreg`), o None si no se puede leer. Se guarda en memoria, nunca en disco."""
    if not _id_maquina_cache:
        texto = _ejecutar(["/usr/sbin/ioreg", "-rd1", "-c", "IOPlatformExpertDevice"]) or ""
        encontrado = re.search(r'"IOPlatformUUID"\s*=\s*"([0-9A-Fa-f-]{36})"', texto)
        _id_maquina_cache.append(encontrado.group(1).upper() if encontrado else None)
    return _id_maquina_cache[0]


def _huella_de_host() -> str | None:
    """Huella de este Mac en la marca: hash del IOPlatformUUID, nunca el identificador en claro."""
    maquina = _id_maquina()
    return sha256_bytes(f"brida-reserva:{maquina}".encode("utf-8")) if maquina else None


def _hora_arranque(pid: int) -> str | None:
    """Hora de arranque del proceso (`ps -o lstart=`, en UTC), o None si no se puede determinar."""
    try:
        texto = salida_ps_pid(pid, "lstart=", ejecutable="/bin/ps", env=_SUBPROCESO_ENV, timeout=5)
    except (OSError, subprocess.SubprocessError, ValueError):
        return None
    normalizado = " ".join(texto.split())
    return normalizado or None


def _firma_de_reserva(clave: bytes, campos: dict) -> str:
    return hmac.new(clave, _canonico(campos).encode("utf-8"), hashlib.sha256).hexdigest()


def _campos_firmados(relativo: str, reserva: dict) -> dict:
    return {"version": reserva["version"], "destino": relativo, "host": reserva["host"], "pid": reserva["pid"],
            "arranque": reserva["arranque"], "nonce": reserva["nonce"]}


def _marca_de_reserva(relativo: str, clave: bytes, *, pid: int, arranque: str | None) -> bytes:
    reserva = {"version": VERSION_RESERVA, "host": _huella_de_host(), "pid": pid, "arranque": arranque,
               "nonce": secrets.token_hex(16)}
    reserva["mac"] = _firma_de_reserva(clave, _campos_firmados(relativo, reserva))
    return json.dumps(reserva, sort_keys=True).encode("utf-8")


def _escribir_reserva(final: str, relativo: str, clave: bytes) -> None:
    marca = _marca_de_reserva(relativo, clave, pid=os.getpid(), arranque=_hora_arranque(os.getpid()))
    fd = os.open(os.path.join(final, NOMBRE_RESERVA), os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(marca)


def _reserva_abandonada(final: str, relativo: str) -> bytes | None:
    """Devuelve los bytes de la marca si es una reserva propia y abandonada; None ante cualquier duda.

    Propia: la firma HMAC verifica con la clave local sobre (destino relativo, huella de máquina, PID, hora de
    arranque, nonce). Una marca copiada de otro destino, fabricada o de otro Mac no verifica: es ajena.
    Abandonada: el PID no existe, o existe pero su hora de arranque es otra (PID reutilizado). Si la hora no se
    puede determinar con el PID vivo, no se reclama.
    """
    clave = _clave_local(crear=False)
    if clave is None:
        return None
    try:
        marca = _leer_regular(os.path.join(final, NOMBRE_RESERVA), 4096, "reserva")
        reserva = json.loads(marca.decode("utf-8"))
    except (ErrorDataset, ValueError):
        return None
    if (not isinstance(reserva, dict)
            or set(reserva) != {"version", "host", "pid", "arranque", "nonce", "mac"}
            or reserva["version"] != VERSION_RESERVA or not isinstance(reserva["mac"], str)):
        return None
    host = _huella_de_host()
    if host is None or reserva["host"] != host:
        return None
    try:
        esperada = _firma_de_reserva(clave, _campos_firmados(relativo, reserva))
    except ErrorDataset:
        return None
    if not hmac.compare_digest(esperada, reserva["mac"]):
        return None
    pid, arranque = reserva["pid"], reserva["arranque"]
    if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0:
        return None
    if not (arranque is None or isinstance(arranque, str)):
        return None
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return marca
    except PermissionError:
        pass            # existe, de otro usuario: decide la hora de arranque
    except OSError:
        return None
    actual = _hora_arranque(pid)
    if actual is None or arranque is None:
        return None
    return marca if actual != arranque else None


def _entre_decision_y_reclamacion(final: str, reclamo: str) -> None:
    """Gancho vacío: las pruebas intercalan aquí a otro recuperador de forma determinista."""


def _entre_verificacion_y_cuarentena(reclamo: str) -> None:
    """Gancho vacío: las pruebas publican aquí un manifiesto tras la última comprobación (ventana)."""


_RENAME_EXCL = 0x00000004


def _renombrar_sin_reemplazo(origen: str, destino: str) -> bool:
    """`renamex_np(RENAME_EXCL)`: no sustituye nada en el destino. False si falla o no está disponible."""
    try:
        libc = ctypes.CDLL(None, use_errno=True)
        funcion = libc.renamex_np
    except (OSError, AttributeError):
        return False
    funcion.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
    funcion.restype = ctypes.c_int
    return funcion(os.fsencode(origen), os.fsencode(destino), _RENAME_EXCL) == 0


# ── Cuarentena: la recuperación nunca borra; aparta lo reclamado y una purga aparte lo retira a las 24 h ────
CARPETA_CUARENTENA = ".cuarentena-brida"
NOMBRE_MARCA_CUARENTENA = "marca-cuarentena"
CONTENIDO_CUARENTENA = "contenido"
VERSION_CUARENTENA = 1
ESPERA_CUARENTENA = 24 * 3600
MAX_PURGA_POR_LLAMADA = 16
RE_ENTRADA_CUARENTENA = re.compile(r"[0-9a-f]{32}")


def _ahora() -> int:
    return int(time.time())


def _campos_de_cuarentena(entrada: dict) -> dict:
    return {"tipo": "cuarentena", "version": entrada["version"], "entrada": entrada["entrada"],
            "desde": entrada["desde"], "nonce": entrada["nonce"]}


def _carpeta_de_cuarentena(raiz: str) -> str | None:
    """`<raíz de datasets>/.cuarentena-brida`, creada si falta; None si existe y no es un directorio real."""
    carpeta = os.path.join(raiz, CARPETA_CUARENTENA)
    with contextlib.suppress(FileExistsError):
        os.mkdir(carpeta, 0o700)
    try:
        info = os.lstat(carpeta)
    except OSError:
        return None
    return carpeta if stat.S_ISDIR(info.st_mode) else None


def _preparar_entrada_de_cuarentena(raiz: str, clave: bytes) -> str | None:
    """Crea en exclusiva `<cuarentena>/<id>` con su marca firmada (hora de entrada incluida). Ruta o None."""
    carpeta = _carpeta_de_cuarentena(raiz)
    if carpeta is None:
        return None
    ident = uuid.uuid4().hex
    entrada = os.path.join(carpeta, ident)
    try:
        os.mkdir(entrada, 0o700)
    except OSError:
        return None
    datos = {"version": VERSION_CUARENTENA, "entrada": ident, "desde": _ahora(), "nonce": secrets.token_hex(16)}
    datos["mac"] = _firma_de_reserva(clave, _campos_de_cuarentena(datos))
    try:
        fd = os.open(os.path.join(entrada, NOMBRE_MARCA_CUARENTENA),
                     os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "wb") as f:
            f.write(json.dumps(datos, sort_keys=True).encode("utf-8"))
    except OSError:
        _retirar_entrada_vacia(entrada)
        return None
    return entrada


def _retirar_entrada_vacia(entrada: str) -> None:
    """Retira una entrada de cuarentena propia que no llegó a recibir contenido (solo su marca)."""
    with contextlib.suppress(OSError):
        os.unlink(os.path.join(entrada, NOMBRE_MARCA_CUARENTENA))
    with contextlib.suppress(OSError):
        os.rmdir(entrada)


def _desde_de_entrada(entrada: str, ident: str, clave: bytes) -> int | None:
    """Hora firmada de entrada en cuarentena, o None si la marca no es propia o no verifica (HMAC)."""
    try:
        datos = json.loads(_leer_regular(os.path.join(entrada, NOMBRE_MARCA_CUARENTENA), 4096,
                                         "cuarentena").decode("utf-8"))
    except (ErrorDataset, ValueError):
        return None
    if (not isinstance(datos, dict) or set(datos) != {"version", "entrada", "desde", "nonce", "mac"}
            or datos["version"] != VERSION_CUARENTENA or datos["entrada"] != ident
            or not isinstance(datos["mac"], str) or not isinstance(datos["desde"], int)
            or isinstance(datos["desde"], bool)):
        return None
    try:
        esperada = _firma_de_reserva(clave, _campos_de_cuarentena(datos))
    except ErrorDataset:
        return None
    return datos["desde"] if hmac.compare_digest(esperada, datos["mac"]) else None


def _purgar_cuarentena(raiz: str, *, maximo: int = MAX_PURGA_POR_LLAMADA) -> dict:
    """Paso aparte de la recuperación: retira entradas de cuarentena con más de 24 h y sin manifiesto.

    Examina como mucho `maximo` entradas por llamada. No borra nunca una entrada cuya marca no verifica con la clave
    local (`ajenas`), una de menos de 24 h (`pendientes`) ni una con `manifest.json` en su contenido
    (`incompletas`: se informa para revisión). Nunca falla: un error en una entrada la deja como está.
    """
    resumen = {"purgadas": 0, "pendientes": 0, "incompletas": 0, "ajenas": 0}
    carpeta = os.path.join(raiz, CARPETA_CUARENTENA)
    try:
        info = os.lstat(carpeta)
        if not stat.S_ISDIR(info.st_mode):
            return resumen
        nombres = sorted(os.listdir(carpeta))
    except OSError:
        return resumen
    clave = _clave_local(crear=False)
    for ident in nombres[:maximo]:
        entrada = os.path.join(carpeta, ident)
        try:
            if not RE_ENTRADA_CUARENTENA.fullmatch(ident) or not stat.S_ISDIR(os.lstat(entrada).st_mode):
                resumen["ajenas"] += 1
                continue
            desde = _desde_de_entrada(entrada, ident, clave) if clave is not None else None
            if desde is None:
                resumen["ajenas"] += 1
                continue
            if os.path.lexists(os.path.join(entrada, CONTENIDO_CUARENTENA, NOMBRE_MANIFIESTO)):
                resumen["incompletas"] += 1
                continue
            # reloj: sin saber su edad no se borra
            if _ahora() - desde < ESPERA_CUARENTENA:
                resumen["pendientes"] += 1
                continue
            shutil.rmtree(entrada)
            resumen["purgadas"] += 1
        except OSError:
            resumen["pendientes"] += 1
    return resumen


def _reclamar_reserva(final: str, relativo: str, trabajo: str) -> bool:
    """Aparta una reserva propia abandonada con una reclamación atómica. True si el destino quedó libre.

    1. Decide con la marca firmada y anota `(st_dev, st_ino)` del destino y los bytes de la marca.
    2. Prepara una entrada de cuarentena propia (`<raíz>/.cuarentena-brida/<id>`, marca HMAC con la hora).
    3. Renombra el destino a `.<digest>.<trabajo>.reclamo` con `RENAME_EXCL`: no sustituye nada que ya exista con
       ese nombre, y de varios reclamantes solo uno encuentra el nombre original.
    4. Comprueba que el inodo y el dispositivo son los observados, que sigue sin manifiesto y que la marca tiene
       los mismos bytes. Si algo no cuadra, lo devuelve a su nombre sin reemplazar nada (`RENAME_EXCL`); si ni eso
       se puede, lo deja con el nombre de reclamación.
    5. Lo mueve (`RENAME_EXCL`) a `<entrada>/contenido`. **No se borra nada aquí**: si un manifiesto apareció tras
       la comprobación, viaja con el directorio a la cuarentena y la purga nunca lo retira.
    """
    try:
        observado = os.lstat(final)
    except OSError:
        return False
    if not stat.S_ISDIR(observado.st_mode) or os.path.lexists(os.path.join(final, NOMBRE_MANIFIESTO)):
        return False
    marca = _reserva_abandonada(final, relativo)
    if marca is None:
        return False
    clave = _clave_local(crear=False)
    if clave is None:
        return False
    reclamo = os.path.join(os.path.dirname(final), f".{os.path.basename(final)[:16]}.{trabajo}.reclamo")
    _entre_decision_y_reclamacion(final, reclamo)
    raiz = os.path.dirname(os.path.dirname(final))
    entrada = _preparar_entrada_de_cuarentena(raiz, clave)
    if entrada is None:
        return False
    if not _renombrar_sin_reemplazo(final, reclamo):
        _retirar_entrada_vacia(entrada)
        return False        # otro reclamante ganó, el nombre de reclamación está ocupado o el destino cambió
    try:
        ahora = os.lstat(reclamo)
        coincide = ((ahora.st_dev, ahora.st_ino) == (observado.st_dev, observado.st_ino)
                    and stat.S_ISDIR(ahora.st_mode)
                    and not os.path.lexists(os.path.join(reclamo, NOMBRE_MANIFIESTO))
                    and _leer_regular(os.path.join(reclamo, NOMBRE_RESERVA), 4096, "reserva") == marca)
    except (OSError, ErrorDataset):
        coincide = False
    if not coincide:
        _renombrar_sin_reemplazo(reclamo, final)
        _retirar_entrada_vacia(entrada)
        return False
    _entre_verificacion_y_cuarentena(reclamo)
    if not _renombrar_sin_reemplazo(reclamo, os.path.join(entrada, CONTENIDO_CUARENTENA)):
        _renombrar_sin_reemplazo(reclamo, final)
        _retirar_entrada_vacia(entrada)
        return False
    return True


def _resultado_ya_importado(manifiesto: dict, trabajo: str) -> dict:
    return {"estado": "ya_importado", "trabajo": trabajo,
            "dataset_id": manifiesto["dataset_id"], "digest": manifiesto["digest"],
            "destino": destino_relativo(manifiesto["dataset_id"], manifiesto["digest"]),
            "muestras": len(manifiesto["muestras"])}


def _ya_importado_o_conflicto(final: str, manifiesto: dict, trabajo: str) -> dict | None:
    """Un dataset existente no se sobrescribe: si su contenido coincide, ya está; si no, es un conflicto.

    Un destino sin manifiesto es una importación sin terminar. Si su reserva es propia (firma válida con la clave
    local) y está abandonada, se reclama de forma atómica (`_reclamar_reserva`) y se devuelve None para reintentar;
    si no, se informa `incompleto` y no se toca: puede ser un trabajo vivo, de otro Mac o una marca ajena.
    """
    if (not os.path.islink(final) and os.path.isdir(final)
            and not os.path.lexists(os.path.join(final, NOMBRE_MANIFIESTO))):
        relativo = destino_relativo(manifiesto["dataset_id"], manifiesto["digest"])
        if _reclamar_reserva(final, relativo, trabajo):
            return None
        raise ErrorDataset("incompleto", "destino",
                           "hay una importación sin terminar en ese destino; no se toca")
    try:
        if validar_paquete(final)["digest"] == manifiesto["digest"]:
            return _resultado_ya_importado(manifiesto, trabajo)
    except ErrorDataset:
        pass
    raise ErrorDataset("existe", "destino", "ya hay un dataset en ese destino y no coincide")


def _bytes_del_origen(origen: str, manifiesto: dict) -> int:
    total = 0
    for muestra in manifiesto["muestras"]:
        try:
            total += os.path.getsize(os.path.join(origen, muestra["imagen"]))
        except OSError:
            raise ErrorDataset("falta", "imagen", "no se puede medir una imagen del origen") from None
    return total


def _copiar_al_staging(origen: str, staging: str, manifiesto: dict, perfil: dict, cancelar) -> None:
    """Copia las parejas saneadas al staging y verifica cada hash contra el manifiesto."""
    for muestra in manifiesto["muestras"]:
        extension = os.path.splitext(muestra["imagen"])[1].lower()
        copiado = _copiar_saneado(os.path.join(origen, muestra["imagen"]),
                                  os.path.join(staging, muestra["imagen"]), extension, perfil, cancelar)
        if copiado != muestra["sha256_imagen"]:
            raise ErrorDataset("hash", "imagen", "el hash cambió al copiar")
        caption = _leer_caption(os.path.join(origen, muestra["caption"]), perfil)
        with open(os.path.join(staging, muestra["caption"]), "wb") as f:
            f.write(caption.encode("utf-8"))
        if sha256_bytes(caption.encode("utf-8")) != muestra["sha256_caption"]:
            raise ErrorDataset("hash", "caption", "el caption cambió al copiar")
    documento = manifiesto["licencia"].get("documento")
    if documento:
        datos = inspeccionar_documento(origen, documento, perfil)
        os.makedirs(os.path.dirname(os.path.join(staging, documento["ruta"])), exist_ok=True)
        with open(os.path.join(staging, documento["ruta"]), "wb") as f:
            f.write(datos)


def inspeccionar_documento(carpeta: str, documento: dict, perfil: dict) -> bytes:
    """Bytes del documento de licencia del origen, con su hash comprobado y sin seguir enlaces."""
    ruta = os.path.join(carpeta, documento["ruta"])
    if os.path.islink(ruta):
        raise ErrorDataset("enlace", "licencia.documento", "los enlaces no forman parte del paquete")
    if not os.path.isfile(ruta):
        raise ErrorDataset("falta", "licencia.documento", "el documento de licencia no está en el paquete")
    datos = _leer_regular(ruta, perfil["max_bytes_licencia"], "licencia.documento")
    if sha256_bytes(datos) != documento["sha256"]:
        raise ErrorDataset("hash", "licencia.documento", "el documento de licencia no coincide con su hash")
    return datos


def _promover(staging: str, final: str) -> None:
    """Mueve el contenido del staging al destino ya reservado, con el manifiesto al final.

    El destino lo reservó este trabajo con `mkdir` exclusivo, así que nadie más escribe dentro: el estado
    intermedio no valida (no hay manifiesto) y el final solo aparece cuando están todas las piezas.
    """
    nombres = sorted(os.listdir(staging), key=lambda n: (n == NOMBRE_MANIFIESTO, n))
    for nombre in nombres:
        os.rename(os.path.join(staging, nombre), os.path.join(final, nombre))
    with contextlib.suppress(OSError):
        os.rmdir(staging)


def importar(origen: str, *, cancelar=None) -> dict:
    """Importa un paquete de pares al almacenamiento de datos, con staging y reserva exclusiva del destino.

    - Valida el origen (`manifest.json`, o lo crea desde `procedencia.json`).
    - Exige el volumen asignado a `datasets` antes de copiar: sin asignación, desmontado, colgado, sin identidad o
      sin espacio ⇒ no se escribe nada. No hay parámetro para inyectar una raíz: la vía de pruebas dobla el
      almacenamiento, nunca la API.
    - Copia en `.<id>.<trabajo>.staging` junto al destino final, sanea las imágenes, verifica cada hash y escribe
      el manifiesto al final; reserva el destino con `mkdir` exclusivo y solo entonces mueve el contenido.
    - Si algo falla o se cancela, retira solo lo que este trabajo creó. El origen no se toca nunca.
    """
    trabajo = uuid.uuid4().hex[:16]
    if not isinstance(origen, str) or not os.path.isdir(origen):
        raise ErrorDataset("falta", "origen", "la carpeta de origen no existe")
    manifiesto = _manifiesto_del_origen(origen)
    perfil = PERFILES[(manifiesto["entrenador"]["nombre"], manifiesto["entrenador"]["version"])]
    final = destino_de(manifiesto["dataset_id"], manifiesto["digest"])
    # Purga de la cuarentena, paso aparte de la recuperación y acotado por llamada; nunca falla.
    cuarentena = _purgar_cuarentena(os.path.dirname(os.path.dirname(final)))
    if os.path.lexists(final):
        previo = _ya_importado_o_conflicto(final, manifiesto, trabajo)
        if previo is not None:
            return previo
    # La clave local firma la marca de reserva; sin ella no se reserva nada (antes de escribir en el volumen).
    try:
        clave = _clave_local(crear=True)
    except OSError:
        clave = None
    if clave is None:
        raise ErrorDataset("reserva", "clave", "no se puede preparar la clave local de reservas")
    bytes_imagen = _bytes_del_origen(origen, manifiesto)
    try:
        espacio.comprobar(final, bytes_imagen, margen_gib=1)
    except (RuntimeError, OSError):
        raise ErrorDataset("espacio", "destino",
                           "no hay espacio suficiente en el almacenamiento de datos") from None
    if cancelar is not None:
        cancelar("antes_de_empezar")
    padre = os.path.dirname(final)
    staging = os.path.join(padre, f".{manifiesto['dataset_id']}.{trabajo}.staging")
    reservado = False
    ganador_ajeno = False
    try:
        # Dentro del `try`: si la creación falla a medias, el staging propio también se retira.
        os.makedirs(os.path.join(staging, CARPETA_MUESTRAS), mode=0o700)
        _copiar_al_staging(origen, staging, manifiesto, perfil, cancelar)
        if cancelar is not None:
            cancelar("antes_del_manifiesto")
        util.guardar_json(os.path.join(staging, NOMBRE_MANIFIESTO), manifiesto, 0o600)
        validar_paquete(staging)
        os.makedirs(padre, exist_ok=True)
        try:
            os.mkdir(final, 0o700)      # reserva atómica y exclusiva: no reemplaza nada
        except FileExistsError:
            ganador_ajeno = True
        if ganador_ajeno:
            # Otro trabajo reservó el destino mientras se copiaba. Si ya publicó el mismo contenido, está
            # importado; si no, es suyo y no se toca.
            try:
                if validar_paquete(final)["digest"] == manifiesto["digest"]:
                    shutil.rmtree(staging, ignore_errors=True)
                    return _resultado_ya_importado(manifiesto, trabajo)
            except ErrorDataset:
                pass
            raise ErrorDataset("existe", "destino", "otro trabajo publicó ese destino mientras se copiaba")
        reservado = True
        _escribir_reserva(final, destino_relativo(manifiesto["dataset_id"], manifiesto["digest"]), clave)
        _promover(staging, final)
        try:
            validar_paquete(final)
        except ErrorDataset:
            raise ErrorDataset("promocion", "destino", "el destino promovido no valida") from None
        os.unlink(os.path.join(final, NOMBRE_RESERVA))
    except BaseException as error:
        if reservado:
            shutil.rmtree(final, ignore_errors=True)
        shutil.rmtree(staging, ignore_errors=True)
        if isinstance(error, OSError):
            # Un error del sistema de archivos lleva la ruta absoluta en su texto: se traduce a una categoría.
            raise ErrorDataset("escritura", "destino",
                               "no se pudo escribir en el almacenamiento de datos") from None
        raise
    return {"estado": "importado", "trabajo": trabajo, "dataset_id": manifiesto["dataset_id"],
            "digest": manifiesto["digest"],
            "destino": destino_relativo(manifiesto["dataset_id"], manifiesto["digest"]),
            "muestras": len(manifiesto["muestras"]), "bytes": _tamano(final), "cuarentena": cuarentena}


def _tamano(carpeta: str) -> int:
    total = 0
    for raiz, _, ficheros in os.walk(carpeta):
        for nombre in ficheros:
            with contextlib.suppress(OSError):
                total += os.path.getsize(os.path.join(raiz, nombre))
    return total


def estado() -> dict:
    """Resumen del almacenamiento de datasets: disponibilidad y datasets importados.

    Sin rutas: informa del estado y de los identificadores. Un paquete inválido se marca como tal sin replicar su
    contenido.
    """
    try:
        raiz = raiz_de_datasets()
    except ErrorDataset as error:
        return {"version_contrato": 1, "estado": "error", "error": error.como_dict(), "datasets": []}
    salida = []
    if os.path.isdir(raiz):
        for ident in sorted(os.listdir(raiz)):
            carpeta = os.path.join(raiz, ident)
            # Solo nombres con forma de identificador: un nombre arbitrario del disco no se publica.
            if not RE_SLUG.fullmatch(ident) or os.path.islink(carpeta) or not os.path.isdir(carpeta):
                continue
            for digest in sorted(os.listdir(carpeta)):
                if not re.fullmatch(r"[0-9a-f]{64}", digest):
                    continue
                try:
                    manifiesto = validar_paquete(os.path.join(carpeta, digest))
                except ErrorDataset as error:
                    salida.append({"dataset_id": ident, "digest": digest, "estado": "invalido",
                                   "error": error.como_dict()})
                    continue
                salida.append({"dataset_id": ident, "digest": manifiesto["digest"], "estado": "valido",
                               "muestras": len(manifiesto["muestras"]),
                               "licencia": manifiesto["licencia"]["spdx"]})
    return {"version_contrato": 1, "estado": "ok", "almacenamiento": "verificado", "datasets": salida}


# ── CLI (vía real del contrato, fuera de la allowlist app↔CLI) ─────────────────────────────────────────────────
def _leer_json(stdin, limite: int = MAX_STDIN):
    datos = stdin.read(limite + 1) if stdin is not None else ""
    if isinstance(datos, bytes):
        datos = datos.decode("utf-8", "replace")
    if len(datos) > limite:
        raise ErrorDataset("entrada", "stdin", "la entrada supera el límite")
    try:
        return json.loads(datos or "{}")
    except ValueError:
        raise ErrorDataset("entrada", "stdin", "JSON inválido en la entrada") from None


def main(argv: list[str], stdin=None) -> int:
    parser = argparse.ArgumentParser(prog="datasets_lora", description="Contrato del dataset de LoRA")
    sub = parser.add_subparsers(dest="orden", required=True)
    p_validar = sub.add_parser("validar", help="valida un paquete ya escrito")
    p_validar.add_argument("carpeta")
    p_validar.add_argument("--json", action="store_true")
    p_importar = sub.add_parser("importar", help="importa un paquete al almacenamiento de datos")
    p_importar.add_argument("--json-stdin", action="store_true", required=True)
    p_estado = sub.add_parser("estado", help="resumen del almacenamiento de datasets")
    p_estado.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    try:
        if args.orden == "validar":
            manifiesto = validar_paquete(args.carpeta)
            salida = {"version_contrato": 1, "estado": "ok", "dataset_id": manifiesto["dataset_id"],
                      "digest": manifiesto["digest"], "muestras": len(manifiesto["muestras"])}
        elif args.orden == "importar":
            datos = _leer_json(stdin)
            if not isinstance(datos, dict) or set(datos) - {"origen"} or not datos.get("origen"):
                raise ErrorDataset("entrada", "stdin", "se esperaba {\"origen\": \"<carpeta>\"}")
            salida = {"version_contrato": 1, **importar(datos["origen"])}
        else:
            salida = estado()
    except ErrorDataset as error:
        salida = {"version_contrato": 1, "estado": "error", "error": error.como_dict()}
        print(json.dumps(salida, ensure_ascii=False))
        return 1
    print(json.dumps(salida, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], sys.stdin))
