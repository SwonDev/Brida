"""Pruebas del descargador reanudable por rangos. Servidor HTTP local que respeta Range y cuenta los bytes
servidos: al reanudar solo se piden los trozos que faltaban. Sin red ni DiscoTrabajo (caché en un temporal)."""
from __future__ import annotations

import hashlib
import http.server
import os
import re
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import rutas  # noqa: E402
from gestor_modelos import hf, rangos, util  # noqa: E402

DATOS = os.urandom(5 * 1024 * 1024 + 12345)   # 5 trozos de 1 MiB y uno corto
SHA = hashlib.sha256(DATOS).hexdigest()
COMMIT = "a" * 40
NVME_PRUEBAS = rutas.NVME_PRUEBAS


class _Servidor(http.server.BaseHTTPRequestHandler):
    servidos = 0
    ignorar_rango = False
    de_mas = False
    total_incorrecto = False
    demora = 0.0

    def log_message(self, *a):
        pass

    def do_GET(self):
        if _Servidor.demora:
            time.sleep(_Servidor.demora)
        m = re.match(r"bytes=(\d+)-(\d+)", self.headers.get("Range") or "")
        if not m or _Servidor.ignorar_rango:
            self.send_response(200)
            self.send_header("Content-Length", str(len(DATOS)))
            self.end_headers()
            self.wfile.write(DATOS)
            return
        a, b = int(m.group(1)), int(m.group(2))
        trozo = DATOS[a:b + 1] + (b"BASURA" * 1000 if _Servidor.de_mas else b"")
        self.send_response(206)
        total = len(DATOS) + 1 if _Servidor.total_incorrecto else len(DATOS)
        self.send_header("Content-Range", f"bytes {a}-{b}/{total}")
        self.send_header("Content-Length", str(len(trozo)))
        self.end_headers()
        self.wfile.write(trozo)
        _Servidor.servidos += len(trozo)


class TestRangos(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        class _Silencioso(http.server.ThreadingHTTPServer):
            def handle_error(self, *a):   # el cliente corta a propósito al cancelar: no es un fallo
                pass
        cls.srv = _Silencioso(("127.0.0.1", 0), _Servidor)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        cls.srv.server_close()

    def setUp(self):
        self.cache = tempfile.mkdtemp(prefix="gestor-rangos-", dir=NVME_PRUEBAS)
        _Servidor.servidos, _Servidor.ignorar_rango, _Servidor.total_incorrecto, _Servidor.demora = 0, False, False, 0.0
        for nombre, valor in (("HOST", f"http://127.0.0.1:{self.srv.server_address[1]}"),):
            p = mock.patch.object(hf, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        for p in (mock.patch.object(rangos, "TROZO", 1024 * 1024), mock.patch.object(hf, "INTERVALO_PROGRESO", 0.05)):
            p.start()
            self.addCleanup(p.stop)

    def _bajar(self, **k):
        return rangos.descargar_archivo("org/modelo", COMMIT, "pesos.gguf", SHA, len(DATOS), self.cache, **k)

    def test_descarga_completa_en_la_cache_estandar(self):
        ruta = self._bajar()
        self.assertTrue(ruta.endswith(f"models--org--modelo/snapshots/{COMMIT}/pesos.gguf"))
        self.assertTrue(os.path.islink(ruta))
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), DATOS)
        self.assertTrue(os.path.realpath(ruta).endswith(f"/blobs/{SHA}"))
        self.assertEqual(_Servidor.servidos, len(DATOS))

    def test_cortada_y_reanudada_no_repite_lo_hecho(self):
        def cortar():
            return len((util.leer_json(rangos.estado(os.path.join(
                self.cache, "models--org--modelo", "blobs", SHA)), {}) or {}).get("hechos") or []) >= 2

        with self.assertRaises(hf.Cancelado):
            self._bajar(al_progreso=cortar, conexiones=1)
        primera = _Servidor.servidos
        self.assertGreaterEqual(primera, 2 * 1024 * 1024)
        _Servidor.servidos = 0
        ruta = self._bajar(conexiones=2)
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), DATOS)
        # Solo lo que faltaba (como mucho un trozo que iba a medias al cortar).
        self.assertLessEqual(_Servidor.servidos, len(DATOS) - primera + 1024 * 1024)
        self.assertFalse([f for f in os.listdir(os.path.join(self.cache, "models--org--modelo", "blobs"))
                          if ".parcial" in f])

    def test_reanudacion_revalida_sha256_de_cada_trozo(self):
        _Servidor.demora = 0.06
        self.addCleanup(setattr, _Servidor, "demora", 0.0)

        def cortar():
            return len((util.leer_json(rangos.estado(os.path.join(
                self.cache, "models--org--modelo", "blobs", SHA)), {}) or {}).get("hechos") or []) >= 2

        with self.assertRaises(hf.Cancelado):
            self._bajar(al_progreso=cortar, conexiones=1)
        blob = os.path.join(self.cache, "models--org--modelo", "blobs", SHA)
        sidecar = util.leer_json(rangos.estado(blob), {})
        self.assertEqual(sidecar["version"], 2)
        self.assertEqual(set(sidecar["hashes"]), {str(i) for i in sidecar["hechos"]})
        guardados = set(sidecar["hechos"])
        with open(rangos.parcial(blob), "r+b") as f:
            original = f.read(1)
            f.seek(0)
            f.write(bytes([original[0] ^ 0xFF]))
        _Servidor.servidos = 0
        ruta = self._bajar(conexiones=1)
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), DATOS)
        rehacer = sum(min(1024 * 1024, len(DATOS) - i * 1024 * 1024)
                      for i in range((len(DATOS) + 1024 * 1024 - 1) // (1024 * 1024))
                      if i not in guardados or i == 0)
        self.assertEqual(_Servidor.servidos, rehacer)

    def test_sidecar_invalido_no_interrumpe_la_descarga(self):
        blob = os.path.join(self.cache, "models--org--modelo", "blobs", SHA)
        os.makedirs(os.path.dirname(blob), exist_ok=True)
        with open(rangos.parcial(blob), "wb") as f:
            f.truncate(len(DATOS))
        util.guardar_json(rangos.estado(blob), [])
        ruta = self._bajar()
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), DATOS)
        self.assertEqual(_Servidor.servidos, len(DATOS))

    def test_servidor_que_manda_de_mas_no_corrompe(self):
        _Servidor.de_mas = True
        self.addCleanup(setattr, _Servidor, "de_mas", False)
        ruta = self._bajar()
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), DATOS)

    def test_sha_no_hexadecimal_se_rechaza(self):
        with self.assertRaises(ValueError):
            rangos.descargar_archivo("org/modelo", COMMIT, "pesos.gguf", "../" * 21 + "x", len(DATOS), self.cache)

    def test_sha_distinto_descarta_lo_parcial(self):
        with self.assertRaises(hf.ErrorIntegridad):
            rangos.descargar_archivo("org/modelo", COMMIT, "pesos.gguf", "0" * 64, len(DATOS), self.cache)
        self.assertFalse(os.listdir(os.path.join(self.cache, "models--org--modelo", "blobs")))

    def test_servidor_sin_rangos_da_error_claro(self):
        _Servidor.ignorar_rango = True
        with self.assertRaises(hf.ErrorHf) as e:
            self._bajar()
        self.assertIn("rangos", str(e.exception))

    def test_total_content_range_debe_coincidir_con_el_tamano_publicado(self):
        _Servidor.total_incorrecto = True
        enlace = os.path.join(self.cache, "models--org--modelo", "snapshots", COMMIT, "pesos.gguf")
        with self.assertRaises(hf.ErrorHf):
            self._bajar(conexiones=1)
        self.assertFalse(os.path.lexists(enlace))

    def test_progreso_cuenta_trozos_hechos_y_no_el_hueco(self):
        blobs = os.path.join(self.cache, "models--org--modelo", "blobs")
        os.makedirs(blobs)
        with open(os.path.join(blobs, SHA + ".parcial"), "wb") as f:
            f.truncate(len(DATOS))   # archivo con huecos de tamaño final
        util.guardar_json(os.path.join(blobs, SHA + ".parcial.json"),
                             {"tam": len(DATOS), "trozo": 1024 * 1024, "hechos": [0, 3]})
        self.assertEqual(hf.bytes_descargados(self.cache, "org/modelo"), 2 * 1024 * 1024)


if __name__ == "__main__":
    unittest.main()
