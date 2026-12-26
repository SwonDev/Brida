"""El ejecutor VLM nunca pasa `None` a mlx-vlm y publica el tope de salida.

Regresión del TypeError «el modelo falló»: `top_k`/`min_p` a 0 se convertían en
`None` y mlx-vlm los comparaba. Sin mlx: las funciones son puras.
"""
from __future__ import annotations

import http.server
import threading
import unittest

from gestor_modelos import vlm_servicio, vlm_servicio_ejecutor as ej

PERFIL_NEUTRO = {
    "top_p": 0.9, "top_k": 0, "min_p": 0.0, "repeticion": 1.0,
    "presencia": 0.0, "frecuencia": 0.0, "semilla": -1,
}


def generar_con_kwargs(model, processor, prompt, image=None, *, max_tokens=512,
                       temperature=0.0, top_p=1.0, top_k=None, min_p=None, **kwargs):
    """Firma como la de mlx-vlm: acepta **kwargs, así que recibe lo que se le pase."""


def generar_sin_kwargs(model, processor, prompt, image=None, *, max_tokens=512,
                       temperature=0.0, top_p=1.0, top_k=None, min_p=None):
    """Firma sin **kwargs: solo recibe los argumentos que conoce."""


class OpcionesGeneracionTest(unittest.TestCase):
    def test_top_k_y_min_p_neutros_se_omiten_y_nunca_llegan_como_none(self):
        opciones = ej.opciones_generacion(generar_con_kwargs, PERFIL_NEUTRO)
        self.assertNotIn("top_k", opciones)
        self.assertNotIn("min_p", opciones)
        self.assertNotIn(None, opciones.values())

    def test_firma_sin_kwargs_tampoco_recibe_none(self):
        opciones = ej.opciones_generacion(generar_sin_kwargs, PERFIL_NEUTRO)
        self.assertEqual(opciones, {"top_p": 0.9})

    def test_valores_activos_se_pasan(self):
        perfil = dict(PERFIL_NEUTRO, top_k=40, min_p=0.05, semilla=7)
        opciones = ej.opciones_generacion(generar_con_kwargs, perfil)
        self.assertEqual(opciones["top_k"], 40)
        self.assertEqual(opciones["min_p"], 0.05)
        self.assertEqual(opciones["seed"], 7)

    def test_opciones_con_none_se_descartan_aunque_la_firma_acepte_kwargs(self):
        opciones = ej._opciones(generar_con_kwargs, {"top_k": None, "min_p": None, "top_p": 0.8})
        self.assertEqual(opciones, {"top_p": 0.8})


class TopeSalidaTest(unittest.TestCase):
    def test_sin_contexto_conocido_el_tope_es_2048(self):
        self.assertEqual(ej.tope_salida(None), 2048)

    def test_el_contexto_del_modelo_manda(self):
        self.assertEqual(ej.tope_salida(4096), 4096)

    def test_nunca_supera_el_maximo_de_la_tabla_de_limites(self):
        self.assertEqual(ej.tope_salida(10**9), ej.LIMITES["max_tokens"][1])

    def test_validar_rechaza_por_encima_del_tope_y_lo_dice(self):
        cuerpo = {"mensajes": [{"rol": "usuario", "texto": "hola"}], "max_tokens": 4096}
        with self.assertRaisesRegex(ValueError, r"max_tokens: 1\.\.2048"):
            ej.validar(cuerpo, contexto=None)

    def test_validar_acepta_el_maximo_declarado_por_el_modelo(self):
        cuerpo = {"mensajes": [{"rol": "usuario", "texto": "hola"}], "max_tokens": 4096}
        self.assertEqual(ej.validar(cuerpo, contexto=4096)["max_tokens"], 4096)


class _SaludFalsa(http.server.BaseHTTPRequestHandler):
    respuesta = b"{}"
    cabecera = None

    def do_GET(self):
        type(self).cabecera = self.headers.get("X-Gestor-Token")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(type(self).respuesta)

    def log_message(self, *args):
        pass


class TopeDeclaradoTest(unittest.TestCase):
    def _servidor(self, respuesta: bytes):
        _SaludFalsa.respuesta = respuesta
        servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _SaludFalsa)
        hilo = threading.Thread(target=servidor.serve_forever, daemon=True)
        hilo.start()
        self.addCleanup(servidor.server_close)
        self.addCleanup(servidor.shutdown)
        return servidor.server_address[1]

    def test_lee_el_tope_que_publica_salud_con_el_token(self):
        puerto = self._servidor(b'{"listo": true, "max_tokens": 2048}')
        self.assertEqual(vlm_servicio._tope_declarado(puerto, "tok"), 2048)
        self.assertEqual(_SaludFalsa.cabecera, "tok")

    def test_sin_tope_publicado_devuelve_none(self):
        puerto = self._servidor(b'{"listo": true}')
        self.assertIsNone(vlm_servicio._tope_declarado(puerto, "tok"))

    def test_un_tope_no_valido_se_ignora(self):
        puerto = self._servidor(b'{"max_tokens": true}')
        self.assertIsNone(vlm_servicio._tope_declarado(puerto, "tok"))

    def test_servicio_caido_devuelve_none(self):
        servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _SaludFalsa)
        puerto = servidor.server_address[1]
        servidor.server_close()
        self.assertIsNone(vlm_servicio._tope_declarado(puerto, "tok"))


if __name__ == "__main__":
    unittest.main()
