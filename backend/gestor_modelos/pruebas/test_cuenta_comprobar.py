"""`cuenta comprobar <proveedor> --json`: valida la clave guardada sin reemplazarla.

Los resultados usan dobles de Llavero y de identidad, sin red. Solo la prueba de `hf.abrir` habla con
un servidor local efímero. Se comprueba que la clave no sale en la salida, que no se escribe ni se
desvincula nada, que cada resultado llega con su estado cerrado y que el plazo es un único intento.

    cd ~/.local/lib && python3.12 -m unittest discover -s gestor_modelos/pruebas -t.
"""
from __future__ import annotations

import http.server
import json
import os
import sys
import threading
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import app_api, hf  # noqa: E402

CLAVE_HF = "hf_" + "Q" * 34
CLAVE_CIVITAI = "c" * 32


class CredencialesDoble:
    """Imita credenciales.leer/estado; cualquier escritura o borrado hace fallar el test."""

    def __init__(self, clave=None, estado=None):
        self.clave = clave
        self._estado = estado or {}
        self.escrituras = []

    def leer(self, cual):
        return self.clave

    def estado(self):
        return self._estado

    def guardar(self, *a, **k):
        self.escrituras.append("guardar")
        raise AssertionError("comprobar no debe guardar la clave")

    def vincular(self, *a, **k):
        self.escrituras.append("vincular")
        raise AssertionError("comprobar no debe vincular")

    def desvincular(self, *a, **k):
        self.escrituras.append("desvincular")
        raise AssertionError("comprobar no debe desvincular")

    def borrar(self, *a, **k):
        self.escrituras.append("borrar")
        raise AssertionError("comprobar no debe borrar")


def _hf(whoami=None):
    doble = mock.Mock()
    doble.whoami = mock.Mock(side_effect=whoami, return_value={"usuario": "persona", "alcance": "read"})
    return doble


def _civitai(me=None):
    doble = mock.Mock()
    doble.me = mock.Mock(side_effect=me, return_value={"usuario": "ana", "nivel": "free"})
    return doble


ESTADO_VINCULADA = {"hf": {"vinculada": True, "usuario": "persona", "fecha": "2026-11-24 10:00:00"}}


class TestComprobarCuenta(unittest.TestCase):

    def _llamar(self, proveedor, cred, hf_mod=None, civitai_mod=None):
        return app_api.cuenta_json(["cuenta", "comprobar", proveedor, "--json"],
                                   credenciales=cred, hf=hf_mod or _hf(), civitai=civitai_mod or _civitai())

    def test_valida_informa_usuario_y_alcance_sin_tocar_la_cuenta(self):
        cred = CredencialesDoble(CLAVE_HF, ESTADO_VINCULADA)
        hf_mod = _hf()
        sal = self._llamar("hf", cred, hf_mod)
        self.assertIsNone(sal["error"])
        self.assertEqual(sal["comprobacion"]["estado"], "valida")
        self.assertEqual(sal["comprobacion"]["usuario"], "persona")
        self.assertEqual(sal["comprobacion"]["alcance"], "read")
        self.assertTrue(sal["comprobacion"]["comprobado"])
        self.assertTrue(sal["vinculada"])
        self.assertEqual(sal["usuario"], "persona")
        self.assertEqual(cred.escrituras, [])
        hf_mod.whoami.assert_called_once_with(CLAVE_HF, timeout=app_api.PLAZO_COMPROBAR_CUENTA, max_reintentos=0)

    def test_civitai_informa_el_nivel_de_la_cuenta(self):
        cred = CredencialesDoble(CLAVE_CIVITAI)
        sal = self._llamar("civitai", cred)
        self.assertEqual(sal["comprobacion"]["estado"], "valida")
        self.assertEqual(sal["comprobacion"]["usuario"], "ana")
        self.assertEqual(sal["comprobacion"]["alcance"], "free")

    def test_clave_rechazada_se_informa_como_caducada_o_invalida(self):
        cred = CredencialesDoble(CLAVE_HF, ESTADO_VINCULADA)
        sal = self._llamar("hf", cred, _hf(whoami=ValueError("la clave de Hugging Face no es válida")))
        self.assertIsNone(sal["error"])
        self.assertEqual(sal["comprobacion"]["estado"], "caducada_o_invalida")
        self.assertIsNone(sal["comprobacion"]["usuario"])
        self.assertEqual(cred.escrituras, [])

    def test_sin_red_no_desvincula_ni_cambia_la_cuenta(self):
        cred = CredencialesDoble(CLAVE_HF, ESTADO_VINCULADA)
        sal = self._llamar("hf", cred, _hf(whoami=hf.ErrorRed("no se pudo conectar con Hugging Face")))
        self.assertEqual(sal["comprobacion"]["estado"], "sin_red")
        self.assertTrue(sal["vinculada"])
        self.assertEqual(cred.escrituras, [])

    def test_sin_clave_guardada_no_llama_al_servicio(self):
        cred = CredencialesDoble(None)
        hf_mod = _hf()
        sal = self._llamar("hf", cred, hf_mod)
        self.assertEqual(sal["comprobacion"]["estado"], "sin_clave")
        self.assertFalse(sal["red"]["usa"])
        hf_mod.whoami.assert_not_called()

    def test_fallo_inesperado_no_filtra_el_texto_del_error(self):
        cred = CredencialesDoble(CLAVE_HF)
        sal = self._llamar("hf", cred, _hf(whoami=RuntimeError(f"fallo con {CLAVE_HF}")))
        self.assertEqual(sal["comprobacion"]["estado"], "error_servicio")
        self.assertNotIn(CLAVE_HF, json.dumps(sal, ensure_ascii=False))

    def test_la_clave_nunca_aparece_en_la_salida(self):
        cred = CredencialesDoble(CLAVE_HF, ESTADO_VINCULADA)
        for efecto in (None, ValueError("x"), hf.ErrorRed("y"), RuntimeError("z")):
            sal = self._llamar("hf", cred, _hf(whoami=efecto))
            self.assertNotIn(CLAVE_HF, json.dumps(sal, ensure_ascii=False))

    def test_forma_incompleta_es_formato(self):
        cred = CredencialesDoble(CLAVE_HF)
        for argv in (["cuenta", "comprobar", "hf"], ["cuenta", "comprobar", "otro", "--json"],
                     ["cuenta", "comprobar", "hf", "--json-stdin"]):
            sal = app_api.cuenta_json(argv, credenciales=cred, hf=_hf(), civitai=_civitai())
            self.assertEqual(sal["error"]["codigo"], "formato", argv)
            self.assertIsNone(sal["comprobacion"], argv)


class LlaveroQueFalla(CredencialesDoble):
    """Llavero que no puede leerse o cuyos metadatos no se pueden leer."""

    def __init__(self, leer_error=None, estado_error=None):
        super().__init__(CLAVE_HF, ESTADO_VINCULADA)
        self._leer_error = leer_error
        self._estado_error = estado_error

    def leer(self, cual):
        if self._leer_error is not None:
            raise self._leer_error
        return self.clave

    def estado(self):
        if self._estado_error is not None:
            raise self._estado_error
        return self._estado


class TestComprobarLlaveroYPlazo(unittest.TestCase):

    def _llamar(self, cred, hf_mod=None, civitai_mod=None):
        return app_api.cuenta_json(["cuenta", "comprobar", "hf", "--json"],
                                   credenciales=cred, hf=hf_mod or _hf(), civitai=civitai_mod or _civitai())

    def test_leer_que_falla_es_error_servicio_sin_red_ni_texto_crudo(self):
        for error in (RuntimeError(f"llavero bloqueado {CLAVE_HF}"), ValueError("cuenta desconocida")):
            hf_mod = _hf()
            sal = self._llamar(LlaveroQueFalla(leer_error=error), hf_mod)
            self.assertIsNone(sal["error"])
            self.assertEqual(sal["comprobacion"]["estado"], "error_servicio")
            self.assertFalse(sal["red"]["usa"])
            hf_mod.whoami.assert_not_called()
            self.assertNotIn(CLAVE_HF, json.dumps(sal, ensure_ascii=False))

    def test_estado_que_falla_tambien_es_error_servicio(self):
        hf_mod = _hf()
        sal = self._llamar(LlaveroQueFalla(estado_error=RuntimeError("metadatos ilegibles")), hf_mod)
        self.assertEqual(sal["comprobacion"]["estado"], "error_servicio")
        hf_mod.whoami.assert_not_called()

    def test_plazo_de_un_intento_en_civitai(self):
        civitai_mod = _civitai()
        app_api.cuenta_json(["cuenta", "comprobar", "civitai", "--json"],
                            credenciales=CredencialesDoble(CLAVE_CIVITAI), hf=_hf(), civitai=civitai_mod)
        civitai_mod.me.assert_called_once_with(CLAVE_CIVITAI, timeout=app_api.PLAZO_COMPROBAR_CUENTA,
                                               max_reintentos=0)

    def test_un_429_del_hub_no_espera_ni_reintenta(self):
        """Con el plazo de «Comprobar» el 429 termina en un intento: sin Retry-After ni segunda petición."""
        peticiones = []

        class Hub(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                peticiones.append(self.path)
                self.send_response(429)
                self.send_header("Retry-After", "60")
                self.send_header("Content-Length", "0")
                self.end_headers()

            def log_message(self, *args):
                pass

        servidor = http.server.HTTPServer(("127.0.0.1", 0), Hub)
        hilo = threading.Thread(target=servidor.serve_forever, daemon=True)
        hilo.start()
        try:
            direccion = f"http://127.0.0.1:{servidor.server_address[1]}/api/whoami-v2"
            with mock.patch.object(hf, "url", return_value=direccion), mock.patch.object(hf, "_dormir") as dormir:
                sal = self._llamar(CredencialesDoble(CLAVE_HF), hf_mod=hf)
        finally:
            servidor.shutdown()
            servidor.server_close()
        self.assertEqual(sal["comprobacion"]["estado"], "error_servicio")
        self.assertEqual(len(peticiones), 1)
        dormir.assert_not_called()
        self.assertNotIn(CLAVE_HF, json.dumps(sal, ensure_ascii=False))


if __name__ == "__main__":
    unittest.main()
