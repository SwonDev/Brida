"""Tope de bytes durante la descarga de Civitai.

`_transferir` escribía en el `.part` todo lo que el servidor enviara mientras no hubiera
`Content-Length`: un CDN comprometido podía llenar el volumen de datos antes de que se
comprobara el SHA-256. Estas pruebas usan un servidor doble local (`127.0.0.1`, sin red real)
que responde sin `Content-Length` o con una cabecera que miente, y comprueban que la descarga
se corta con un error claro y sin dejar parcial.

    cd backend && PYTHONDONTWRITEBYTECODE=1 /opt/homebrew/bin/python3.12 \
        gestor_modelos/suite_pruebas.py --archivos civitai_tope
"""
from __future__ import annotations

import hashlib
import os
import socket
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import civitai, rutas  # noqa: E402

BLOQUE_DOBLE = 64 * 1024
MIB = 1024 * 1024


def sha(datos: bytes) -> str:
    return hashlib.sha256(datos).hexdigest()


class ServidorCrudo:
    """Servidor HTTP mínimo sobre un socket local que escribe una respuesta a mano.

    `cuerpo` es un iterable de bloques: permite servir un flujo que no cabe en memoria y contar
    cuántos bytes llegó a aceptar el socket, para demostrar que el cliente cortó la descarga.
    Sin `Content-Length` en la cabecera, la respuesta termina cuando se cierra la conexión."""

    def __init__(self, cabecera: bytes, cuerpo):
        self.cabecera = cabecera
        self.cuerpo = cuerpo
        self.enviado = 0
        self.peticiones: list[str] = []
        self.sock = socket.socket()
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(("127.0.0.1", 0))
        self.sock.listen(4)
        self.puerto = self.sock.getsockname()[1]
        threading.Thread(target=self._aceptar, daemon=True).start()

    def _aceptar(self):
        try:
            while True:
                conexion, _ = self.sock.accept()
                threading.Thread(target=self._servir, args=(conexion,), daemon=True).start()
        except OSError:
            pass

    def _servir(self, conexion):
        try:
            recibido = b""
            while b"\r\n\r\n" not in recibido:
                trozo = conexion.recv(4096)
                if not trozo:
                    return
                recibido += trozo
            self.peticiones.append(recibido.split(b"\r\n", 1)[0].decode("latin-1"))
            conexion.sendall(self.cabecera)
            for bloque in self.cuerpo:
                conexion.sendall(bloque)
                self.enviado += len(bloque)
        except OSError:
            pass                                   # el cliente cerró al cortar: es lo esperado
        finally:
            try:
                conexion.close()
            except OSError:
                pass

    def url(self) -> str:
        return f"http://127.0.0.1:{self.puerto}/descarga"

    def cerrar(self):
        try:
            self.sock.close()
        except OSError:
            pass


def flujo(total: int, bloque: bytes = b"x" * BLOQUE_DOBLE):
    """Iterable perezoso de `total` bytes: la memoria no depende del tamaño servido."""
    restante = total
    while restante > 0:
        trozo = bloque[: min(len(bloque), restante)]
        restante -= len(trozo)
        yield trozo


class TopeDuranteLaDescarga(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.nvme = os.path.join(self.tmp.name, "NVME")
        self.imagen = os.path.join(self.nvme, "imagen")
        os.makedirs(self.imagen)
        for parche in (mock.patch.object(rutas, "NVME", self.nvme),
                       mock.patch.object(rutas, "IMAGEN", self.imagen),
                       # La ficha se completa sola consultando la API: aquí no hace falta.
                       mock.patch.object(civitai, "_metadatos", lambda *a, **k: (None, None, None))):
            parche.start()
            self.addCleanup(parche.stop)
        self.destino = os.path.join(self.imagen, "checkpoints", "Illustrious", "modelo.safetensors")

    def servidor(self, cabecera: bytes, cuerpo) -> ServidorCrudo:
        srv = ServidorCrudo(cabecera, cuerpo)
        self.addCleanup(srv.cerrar)
        return srv

    def sin_parcial(self):
        self.assertFalse(os.path.exists(self.destino), "quedó el archivo de destino")
        self.assertFalse(os.path.exists(self.destino + ".part"), "quedó el parcial .part")

    def test_sin_content_length_corta_al_superar_el_tope(self):
        """Sin `Content-Length`, el servidor puede enviar sin fin: se corta en el tope."""
        srv = self.servidor(b"HTTP/1.0 200 OK\r\nContent-Type: application/octet-stream\r\n\r\n",
                            flujo(64 * MIB))
        with mock.patch.object(civitai, "BLOQUE", BLOQUE_DOBLE):
            with self.assertRaises(civitai.ErrorCivitai) as cm:
                civitai.descargar(srv.url(), self.destino, sha(b"otro"), None, max_bytes=1 * MIB)
        self.assertIn("tope", str(cm.exception))
        self.assertIn("bytes", str(cm.exception))
        self.sin_parcial()
        self.assertLess(srv.enviado, 64 * MIB, "el servidor llegó a enviar el flujo entero")
        self.assertLessEqual(srv.enviado, 8 * MIB, f"se leyó demasiado antes de cortar ({srv.enviado} B)")

    def test_content_range_que_miente_corta_igual(self):
        """Un 206 con `Content-Range: 0-99/100` y un cuerpo de 8 MiB miente: se corta."""
        srv = self.servidor(
            b"HTTP/1.0 206 Partial Content\r\nContent-Type: application/octet-stream\r\n"
            b"Content-Range: bytes 0-99/100\r\n\r\n",
            flujo(8 * MIB))
        with mock.patch.object(civitai, "BLOQUE", BLOQUE_DOBLE):
            with self.assertRaises(civitai.ErrorCivitai) as cm:
                civitai.descargar(srv.url(), self.destino, sha(b"otro"), None)
        self.assertIn("100", str(cm.exception))
        self.sin_parcial()
        self.assertLess(srv.enviado, 8 * MIB, "el servidor llegó a enviar el flujo entero")

    def test_content_length_que_se_queda_corto_no_llena_el_disco(self):
        """Un 200 que anuncia 100 bytes y luego sigue enviando: el cliente no lee más de 100 y no
        deja parcial, así que el exceso del servidor no llega al disco."""
        srv = self.servidor(
            b"HTTP/1.0 200 OK\r\nContent-Type: application/octet-stream\r\n"
            b"Content-Length: 100\r\n\r\n",
            flujo(8 * MIB))
        with mock.patch.object(civitai, "BLOQUE", BLOQUE_DOBLE):
            with self.assertRaises(civitai.ErrorIntegridad):
                civitai.descargar(srv.url(), self.destino, sha(b"otro"), None)
        self.sin_parcial()

    def test_tamano_declarado_por_civitai_con_margen(self):
        """`archivo["sizeKB"]` acota la descarga aunque falte `Content-Length` (con margen)."""
        srv = self.servidor(b"HTTP/1.0 200 OK\r\nContent-Type: application/octet-stream\r\n\r\n",
                            flujo(8 * MIB))
        with mock.patch.object(civitai, "BLOQUE", BLOQUE_DOBLE):
            with self.assertRaises(civitai.ErrorCivitai):
                civitai.descargar(srv.url(), self.destino, sha(b"otro"), None,
                                  archivo={"sizeKB": 300.0, "name": "m.safetensors"})
        self.sin_parcial()

    def test_techo_absoluto_sin_cabeceras_ni_metadatos(self):
        """Sin `Content-Length` ni tamaño declarado rige el techo absoluto del módulo."""
        srv = self.servidor(b"HTTP/1.0 200 OK\r\nContent-Type: application/octet-stream\r\n\r\n",
                            flujo(8 * MIB))
        with mock.patch.object(civitai, "BLOQUE", BLOQUE_DOBLE), \
                mock.patch.object(civitai, "TOPE_BYTES", 1 * MIB):
            with self.assertRaises(civitai.ErrorCivitai) as cm:
                civitai.descargar(srv.url(), self.destino, sha(b"otro"), None)
        self.assertIn("tope", str(cm.exception))
        self.sin_parcial()

    def test_un_parte_previo_que_ya_supera_el_tope_se_descarta(self):
        srv = self.servidor(
            b"HTTP/1.0 206 Partial Content\r\nContent-Type: application/octet-stream\r\n"
            b"Content-Range: bytes 2097152-4194303/4194304\r\n\r\n", flujo(0))
        parte = self.destino + ".part"
        os.makedirs(os.path.dirname(self.destino))
        with open(parte, "wb") as f:
            f.write(b"p" * (2 * MIB))
        with self.assertRaises(civitai.ErrorCivitai) as cm:
            civitai.descargar(srv.url(), self.destino, sha(b"otro"), None, max_bytes=1 * MIB)
        self.assertIn("tope", str(cm.exception))
        self.sin_parcial()

    def test_una_descarga_correcta_no_se_ve_afectada(self):
        contenido = os.urandom(2 * MIB)
        srv = self.servidor(
            f"HTTP/1.0 200 OK\r\nContent-Type: application/octet-stream\r\n"
            f"Content-Length: {len(contenido)}\r\n\r\n".encode(), [contenido])
        ruta = civitai.descargar(srv.url(), self.destino, sha(contenido), None,
                                 archivo={"sizeKB": len(contenido) / 1024})
        self.assertEqual(ruta, self.destino)
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), contenido)
        self.assertFalse(os.path.exists(self.destino + ".part"))

    def test_un_tope_invalido_se_rechaza(self):
        for malo in (0, -1, True, "1024"):
            with self.subTest(malo=malo):
                with self.assertRaises(ValueError):
                    civitai.descargar("http://127.0.0.1:1/x", self.destino, sha(b"x"), None, max_bytes=malo)

    def test_sizekb_debe_ser_entero_positivo_acotado_y_fallar_con_mensaje(self):
        """Los metadatos inválidos se rechazan antes de conectar, también si el entero desborda."""
        valores = (
            ("cero", 0),
            ("negativo", -1),
            ("negativo-fraccionario", -0.5),
            ("sobre-limite", civitai.TOPE_SIZE_KB + 1),
            ("nan", float("nan")),
            ("infinito", float("inf")),
            ("menos-infinito", float("-inf")),
            ("float-enorme-finito", 1e308),
            ("entero-enorme", 10 ** 1000),
            ("texto", "1024"),
            ("booleano", True),
        )
        srv = self.servidor(b"HTTP/1.0 200 OK\r\nContent-Type: application/octet-stream\r\n\r\n", [])
        for nombre, valor in valores:
            with self.subTest(caso=nombre):
                with self.assertRaises(ValueError) as cm:
                    civitai.descargar(srv.url(), self.destino, sha(b"x"), None,
                                      archivo={"sizeKB": valor, "name": "m.safetensors"})
                self.assertIn("sizeKB", str(cm.exception))
                self.sin_parcial()
        self.assertEqual(srv.peticiones, [], "se conectó antes de validar sizeKB")

    def test_sizekb_fraccionario_se_redondea_a_kib_entero_hacia_arriba(self):
        self.assertEqual(civitai._tamano_declarado({"sizeKB": 1.25}), 2 * 1024)
        self.assertEqual(civitai._tamano_declarado({"sizeKB": civitai.TOPE_SIZE_KB}), civitai.TOPE_BYTES)

    def test_el_bloque_que_excede_el_tope_no_llega_a_escribirse(self):
        """El exceso se detecta antes de escribir el bloque: el `.part` nunca pasa del tope."""
        tamanos = []
        original = civitai._descartar_parcial

        def espia(fichero, parte, mensaje):
            try:
                fichero.flush()
                tamanos.append(os.path.getsize(parte))
            except OSError:
                tamanos.append(None)
            return original(fichero, parte, mensaje)

        srv = self.servidor(b"HTTP/1.0 200 OK\r\nContent-Type: application/octet-stream\r\n\r\n",
                            flujo(8 * MIB))
        with mock.patch.object(civitai, "BLOQUE", BLOQUE_DOBLE), \
                mock.patch.object(civitai, "_descartar_parcial", espia):
            with self.assertRaises(civitai.ErrorCivitai):
                civitai.descargar(srv.url(), self.destino, sha(b"otro"), None, max_bytes=BLOQUE_DOBLE - 1)
        self.assertEqual(tamanos, [0], f"se escribió antes de cortar: {tamanos}")
        self.sin_parcial()


if __name__ == "__main__":
    unittest.main()
