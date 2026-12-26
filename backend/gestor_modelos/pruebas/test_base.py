"""Pruebas: modo aislado, cifras del sistema sin procesos y cliente HTTP de loopback.

    cd ~/.local/lib && python3.12 -m unittest discover -s gestor_modelos/pruebas -t.
"""
from __future__ import annotations

import http.server
import json
import os
import socket
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import procesos, rutas  # noqa: E402


class _Manejador(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        cuerpo = json.dumps({"ok": True, "ruta": self.path}).encode()
        if self.path == "/trozos":
            self.send_response(200)
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            for i in range(0, len(cuerpo), 5):
                trozo = cuerpo[i:i + 5]
                self.wfile.write(b"%x\r\n%s\r\n" % (len(trozo), trozo))
            self.wfile.write(b"0\r\n\r\n")
        elif self.path == "/error":
            self.send_response(503)
            self.end_headers()
        else:
            self.send_response(200)
            self.send_header("Content-Length", str(len(cuerpo)))
            self.end_headers()
            self.wfile.write(cuerpo)


class TestProcesos(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Manejador)
        cls.puerto = cls.srv.server_address[1]
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        cls.srv.server_close()

    def test_http_json_normal_y_chunked(self):
        self.assertEqual(procesos.http_json(self.puerto, "/health"), {"ok": True, "ruta": "/health"})
        self.assertEqual(procesos.http_json(self.puerto, "/trozos"), {"ok": True, "ruta": "/trozos"})

    def test_http_json_error_y_cerrado(self):
        self.assertIsNone(procesos.http_json(self.puerto, "/error"))
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            libre = s.getsockname()[1]
        self.assertIsNone(procesos.http_json(libre, "/health", 0.5))
        self.assertFalse(procesos.escucha(libre))
        self.assertTrue(procesos.escucha(self.puerto))

    def test_memoria_del_propio_proceso(self):
        self.assertGreater(procesos.huella_gib(os.getpid()) or 0, -1)
        self.assertIsNotNone(procesos.inicio(os.getpid()))
        self.assertIsNone(procesos.huella_gib(999999))
        self.assertGreater(procesos.ram_total_gib(), 0)
        self.assertIsNotNone(procesos.wired_gib())

    def test_pid_en_escucha(self):
        self.assertEqual(procesos.pids_en_escucha([self.puerto]).get(self.puerto), os.getpid())


class TestRutas(unittest.TestCase):
    def _rutas(self, entorno):
        codigo = ("import json,sys; sys.path.insert(0, %r); from gestor_modelos import rutas as r; "
                  "print(json.dumps([r.OVERRIDES, r.CATALOGO, r.HF_HUB, r.LLAVERO, r.aislado(), "
                  "r.RUNTIMES, r.RUNTIMES_DEDICADOS, r.IMAGEN, r.GENERACIONES, r.COMFYUI]))" % LIB)
        # El subproceso que pide rutas REALES no debe heredar GESTOR_TEST_INTERNO: esa
        # marca exige una carpeta aislada (la guardia de aislamiento aborta si falta).
        # Una clave con valor None se ELIMINA del entorno heredado (variable ausente).
        env = {k: v for k, v in os.environ.items() if k not in ("GESTOR_TEST_INTERNO", "GESTOR_PRUEBA_RAIZ")}
        for k, v in entorno.items():
            if v is None:
                env.pop(k, None)
            else:
                env[k] = v
        if not env.get("GESTOR_PRUEBA"):
            # Sin GESTOR_PRUEBA el subproceso resuelve raíces de producción: un raices.json en un
            # BRIDA_CONFIG_DIR temporal, con su biblioteca dentro del temporal, evita enumerar
            # /Volumes y tocar el volumen del usuario sin cambiar el modo real de la prueba.
            with tempfile.TemporaryDirectory(prefix="base-config-") as cfg, \
                    tempfile.TemporaryDirectory(prefix="base-volumen-") as vol:
                biblioteca = os.path.join(vol, "AI")
                raices = {"nvme": biblioteca, "hf_hub": os.path.join(biblioteca, "huggingface", "hub"),
                          "runtimes": os.path.join(biblioteca, "runtimes"),
                          "generaciones": os.path.join(biblioteca, "generaciones"),
                          "estado": os.path.join(biblioteca, "estado")}
                for ruta in raices.values():
                    os.makedirs(ruta, exist_ok=True)
                with open(os.path.join(cfg, "raices.json"), "w", encoding="utf-8") as f:
                    json.dump(raices, f)
                out = subprocess.run([sys.executable, "-c", codigo], capture_output=True, text=True,
                                     env={**env, "BRIDA_CONFIG_DIR": cfg}).stdout
        else:
            out = subprocess.run([sys.executable, "-c", codigo], capture_output=True, text=True,
                                 env=env).stdout
        return json.loads(out)

    def test_modo_aislado_no_toca_lo_real(self):
        real = self._rutas({"GESTOR_PRUEBA": None})
        raiz_pruebas = os.path.realpath(rutas.NVME_PRUEBAS)
        home = os.path.realpath(os.path.expanduser("~"))
        # El espacio reservado vive en el volumen reservado, nunca bajo el disco interno.
        self.assertFalse(raiz_pruebas.startswith(home + os.sep),
                         "el espacio reservado de pruebas no debe estar bajo ~")
        os.makedirs(raiz_pruebas, exist_ok=True)
        ruta_prueba = tempfile.mkdtemp(dir=raiz_pruebas)
        self.addCleanup(lambda: self.assertFalse(os.path.exists(ruta_prueba), "la prueba dejó la carpeta temporal"))
        self.addCleanup(shutil.rmtree, ruta_prueba, True)
        prueba = self._rutas({"GESTOR_PRUEBA": ruta_prueba})
        self.assertTrue(real[0].endswith("/.gestor-modelos-app/modelos-locales.overrides.json"))
        self.assertEqual(prueba[0], os.path.join(ruta_prueba, "overrides.json"))
        self.assertTrue(prueba[2].startswith(raiz_pruebas + os.sep))   # datos de prueba en el espacio reservado
        self.assertNotEqual(real[3], prueba[3])   # otro prefijo del Llavero
        self.assertEqual((real[4], prueba[4]), (False, True))
        self.assertTrue(all(r.startswith(raiz_pruebas + os.sep) for r in prueba[5:]))


    def test_guardia_definida_vacia_aborta_sin_interno(self):
        # GESTOR_PRUEBA definida pero vacía: aborta SIEMPRE, sin GESTOR_TEST_INTERNO.
        codigo = "from gestor_modelos import rutas"
        env = {k: v for k, v in os.environ.items() if k not in ("GESTOR_TEST_INTERNO", "GESTOR_PRUEBA_RAIZ")}
        out = subprocess.run([sys.executable, "-c", codigo], capture_output=True, text=True,
                             env={**env, "GESTOR_PRUEBA": ""})
        self.assertNotEqual(out.returncode, 0)
        self.assertIn("GESTOR_PRUEBA", out.stderr)

    def test_guardia_definida_vacia_aborta_con_interno(self):
        # Y con GESTOR_TEST_INTERNO=1 también aborta: la guardia no depende de esa marca.
        codigo = "from gestor_modelos import rutas"
        env = {k: v for k, v in os.environ.items() if k != "GESTOR_PRUEBA_RAIZ"}
        out = subprocess.run([sys.executable, "-c", codigo], capture_output=True, text=True,
                             env={**env, "GESTOR_TEST_INTERNO": "1", "GESTOR_PRUEBA": ""})
        self.assertNotEqual(out.returncode, 0)
        self.assertIn("GESTOR_PRUEBA", out.stderr)

    def test_guardia_carpeta_inexistente_aborta_sin_interno(self):
        # GESTOR_PRUEBA apuntando a una ruta que no existe: aborta sin GESTOR_TEST_INTERNO.
        codigo = "from gestor_modelos import rutas"
        env = {k: v for k, v in os.environ.items() if k not in ("GESTOR_TEST_INTERNO", "GESTOR_PRUEBA_RAIZ")}
        out = subprocess.run([sys.executable, "-c", codigo], capture_output=True, text=True,
                             env={**env, "GESTOR_PRUEBA": "/nonexistent-path-xyz/rutas-test"})
        self.assertNotEqual(out.returncode, 0)
        self.assertIn("no apunta a una carpeta existente", out.stderr)

    def test_guardia_carpeta_inexistente_aborta(self):
        # GESTOR_PRUEBA apuntando a una ruta que no existe: aborta (no crea estados falsos).
        codigo = "from gestor_modelos import rutas"
        env = {k: v for k, v in os.environ.items() if k != "GESTOR_PRUEBA_RAIZ"}
        out = subprocess.run([sys.executable, "-c", codigo], capture_output=True, text=True,
                             env={**env, "GESTOR_TEST_INTERNO": "1",
                                  "GESTOR_PRUEBA": "/nonexistent-path-xyz/rutas-test"})
        self.assertNotEqual(out.returncode, 0)
        self.assertIn("no apunta a una carpeta existente", out.stderr)


if __name__ == "__main__":
    unittest.main()
