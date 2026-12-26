"""Adaptador de Magnitude: el id con que se sirve el modelo.

Un `hf:` de los archivos de un modelo del catálogo de Magnitude se atribuye a ese modelo (`qwen3.8-flash-next:gguf:q2`);
el adaptador tiene que reconocerlo como cargado y reenviar las peticiones con ese id, no esperar 30 min al `hf:`."""
import json
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock

from gestor_modelos import adaptador_magnitude as ad


class _Falso(BaseHTTPRequestHandler):
    ids: list = []

    def log_message(self, *x):
        pass

    def do_GET(self):
        cuerpo = json.dumps({"data": [{"id": i} for i in self.ids]}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)


class TestServido(unittest.TestCase):
    def setUp(self):
        self.srv = ThreadingHTTPServer(("127.0.0.1", 0), _Falso)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.parche = mock.patch.object(ad, "PUERTO_MAGNITUDE", self.srv.server_address[1])
        self.parche.start()

    def tearDown(self):
        self.parche.stop()
        self.srv.shutdown()
        self.srv.server_close()

    def test_id_pedido_o_el_del_catalogo(self):
        _Falso.ids = []
        self.assertIsNone(ad._servido("qwen3.8-flash-next:gguf:q2"))   # aún cargando
        _Falso.ids = ["qwen3.8-flash-next:gguf:q2"]
        self.assertEqual(ad._servido("qwen3.8-flash-next:gguf:q2"), "qwen3.8-flash-next:gguf:q2")
        hf = "hf:ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF/Q2_0/Qwen3.8-Flash-Next-GSQ-RCO-Q2_0-00001-of-00002.gguf"
        self.assertEqual(ad._servido(hf), "qwen3.8-flash-next:gguf:q2")   # resuelto al modelo del catálogo
        _Falso.ids = ["a", "b"]
        self.assertIsNone(ad._servido(hf))   # con dos servidos no se adivina

    def test_sin_servicio(self):
        self.parche.stop()
        with mock.patch.object(ad, "PUERTO_MAGNITUDE", 9):   # puerto cerrado
            self.assertIsNone(ad._servido("x"))
        self.parche.start()


if __name__ == "__main__":
    unittest.main()
