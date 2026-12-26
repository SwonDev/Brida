import ast
import base64
import binascii
import hashlib
import os
import re
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock


JPEG = base64.b64decode(
    b"/9j/4AAQSkZJRgABAQAASABIAAD/wAARCAACAAMDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QA"
    b"tRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6"
    b"Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJ"
    b"ytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQD"
    b"BAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK"
    b"U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX"
    b"2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9sAQwACAgICAgIDAgIDBQMDAwUGBQUFBQYIBgYGBgYICggICAgICAoKCgoKCgoKDAwMDAwM"
    b"Dg4ODg4PDw8PDw8PDw8P/9sAQwECAgIEBAQHBAQHEAsJCxAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQ"
    b"EBAQEBAQEBAQ/90ABAAB/9oADAMBAAIRAxEAPwD8x/jR/wAj/P8A9eGk/wDput68rr1T40f8j/P/ANeGk/8Aput68rr/AGd+j3/y"
    b"QPD/AP2B4b/0zA/O81/3qr/il+bP/9k="
)


def segmento(marca, datos):
    return bytes((0xFF, marca)) + (len(datos) + 2).to_bytes(2, "big") + datos


def jpeg_con_orientacion(orientacion, com=0):
    tiff = (
        b"II"
        + (42).to_bytes(2, "little")
        + (8).to_bytes(4, "little")
        + (1).to_bytes(2, "little")
        + (0x0112).to_bytes(2, "little")
        + (3).to_bytes(2, "little")
        + (1).to_bytes(4, "little")
        + orientacion.to_bytes(2, "little")
        + b"\x00\x00"
        + (0).to_bytes(4, "little")
    )
    exif = b"Exif\x00\x00" + tiff
    extra = b"".join(segmento(0xFE, bytes((i,)) * 50000) for i in range(com)) + segmento(0xE1, exif)
    i = 2
    while i + 4 <= len(JPEG) and JPEG[i + 1] != 0xDA:
        i += 2 + int.from_bytes(JPEG[i + 2:i + 4], "big")
    if i + 4 > len(JPEG):
        raise ValueError("el JPEG de prueba no contiene SOS")
    return JPEG[:i] + extra + JPEG[i:]


def peticion(mime, datos):
    return (
        b'{"url":"data:image/'
        + mime
        + b";base64,"
        + base64.b64encode(datos)
        + b'"}'
    )


def datos_de(cuerpo):
    marca = re.search(rb"base64,([A-Za-z0-9+/=]+)", cuerpo)
    if marca is None:
        raise AssertionError("la petición no contiene una imagen base64")
    return base64.b64decode(marca.group(1))


def dimensiones_jpeg(datos):
    with tempfile.TemporaryDirectory(prefix="brida-prueba-") as carpeta:
        ruta = Path(carpeta) / "salida.jpg"
        ruta.write_bytes(datos)
        resultado = subprocess.run(
            ["/usr/bin/sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "format", str(ruta)],
            check=True,
            capture_output=True,
            text=True,
            timeout=30,
        )
    valores = {}
    for linea in resultado.stdout.splitlines():
        clave, separador, valor = linea.strip().partition(": ")
        if separador:
            valores[clave] = valor
    return int(valores["pixelWidth"]), int(valores["pixelHeight"]), valores["format"]


def cargar_chat():
    ruta = Path(__file__).resolve().parents[1] / "servidor" / "handler.py"
    ruta_peticiones = Path(__file__).resolve().parents[1] / "servidor" / "peticiones.py"
    arbol = ast.parse(ruta.read_text(encoding="utf-8"), filename=str(ruta))
    arbol_peticiones = ast.parse(ruta_peticiones.read_text(encoding="utf-8"), filename=str(ruta_peticiones))
    nombres = {
        "IMAGEN_EN_JSON",
        "TOPE_IMAGENES_LISTAS",
        "_imagenes_listas",
        "_cerrojo_imagenes",
        "GIROS_EXIF",
        "orientacion_exif",
        "_imagen_compatible",
        "_sips",
        "_enderezar",
        "preparar_imagenes",
    }
    nodos = []
    for nodo in arbol_peticiones.body:
        if isinstance(nodo, (ast.Assign, ast.AnnAssign)):
            destinos = nodo.targets if isinstance(nodo, ast.Assign) else [nodo.target]
            if any(isinstance(d, ast.Name) and d.id in nombres for d in destinos):
                nodos.append(nodo)
        elif isinstance(nodo, ast.FunctionDef) and nodo.name in nombres:
            nodos.append(nodo)
    for nodo in arbol.body:
        if isinstance(nodo, ast.ClassDef) and nodo.name == "Handler":
            nodos.extend(
                item
                for item in nodo.body
                if isinstance(item, ast.FunctionDef) and item.name == "_chat"
            )
    espacio = {
        "base64": base64,
        "binascii": binascii,
        "hashlib": hashlib,
        "os": os,
        "re": re,
        "subprocess": subprocess,
        "tempfile": tempfile,
        "threading": threading,
        "log": lambda *_: None,
    }
    exec(compile(ast.Module(body=nodos, type_ignores=[]), str(ruta), "exec"), espacio)
    espacio.setdefault("preparar_imagenes", lambda crudo: crudo)
    return espacio


class JsonDoble:
    def __init__(self):
        self.cuerpo = None

    def loads(self, crudo):
        self.cuerpo = crudo
        raise ValueError("fin de la focal")


class HandlerDoble:
    def __init__(self, _chat, crudo):
        self._chat = lambda: _chat(self, crudo)
        self.respuestas = []

    def _json(self, cuerpo, codigo):
        self.respuestas.append((cuerpo, codigo))


class PrepararImagenesChatTests(unittest.TestCase):
    def ejecutar_chat(self, crudo, salida=None, real=False):
        espacio = cargar_chat()
        json_doble = JsonDoble()
        espacio["json"] = json_doble
        llamadas = []

        def sips_falso(orden, **_kwargs):
            llamadas.append(orden)
            salida_ruta = Path(orden[orden.index("--out") + 1])
            entrada_ruta = Path(orden[orden.index("--out") - 1])
            datos = entrada_ruta.read_bytes()
            salida_ruta.write_bytes(salida(datos, orden) if salida else JPEG)
            return subprocess.CompletedProcess(orden, 0)

        handler = HandlerDoble(espacio["_chat"], crudo)
        if real:
            handler._chat()
        else:
            with mock.patch.object(subprocess, "run", side_effect=sips_falso):
                handler._chat()
        self.assertEqual(handler.respuestas[0][1], 400)
        return json_doble.cuerpo, llamadas

    def test_jpeg_valido_pasa_intacto(self):
        original = peticion(b"jpeg", JPEG)
        cuerpo, llamadas = self.ejecutar_chat(original)
        self.assertEqual(cuerpo, original)
        self.assertEqual(llamadas, [])

    def test_jpeg_exif_se_endereza_en_el_chat(self):
        original = jpeg_con_orientacion(6)
        cuerpo, llamadas = self.ejecutar_chat(
            peticion(b"jpeg", original), salida=lambda datos, _orden: datos
        )
        self.assertEqual(len(llamadas), 1)
        self.assertIn("-r", llamadas[0])
        self.assertIn("90", llamadas[0])
        preparado = datos_de(cuerpo)
        self.assertNotEqual(preparado, original)
        self.assertIn(b"\x12\x01\x03\x00\x01\x00\x00\x00\x01\x00", preparado)

    def test_exif_despues_de_mas_de_128_kib_se_endereza_en_el_chat(self):
        original = jpeg_con_orientacion(6, com=3)
        self.assertGreater(original.index(b"Exif\x00\x00"), 128 * 1024)
        cuerpo, _llamadas = self.ejecutar_chat(peticion(b"jpeg", original), real=True)
        preparado = datos_de(cuerpo)
        self.assertNotEqual(preparado, original)
        self.assertEqual(dimensiones_jpeg(preparado), (2, 3, "jpeg"))

    def test_heic_avif_y_tiff_se_convirten_en_el_chat(self):
        casos = (
            (b"heic", b"\x00\x00\x00\x18ftypheic"),
            (b"avif", b"\x00\x00\x00\x18ftypavif"),
            (b"tiff", b"II*\x00\x08\x00\x00\x00"),
        )
        for mime, original in casos:
            with self.subTest(mime=mime):
                cuerpo, llamadas = self.ejecutar_chat(peticion(mime, original))
                self.assertIn(b'"data:image/jpeg;base64,', cuerpo)
                self.assertEqual(datos_de(cuerpo), JPEG)
                self.assertEqual(len(llamadas), 1)


if __name__ == "__main__":
    unittest.main()
