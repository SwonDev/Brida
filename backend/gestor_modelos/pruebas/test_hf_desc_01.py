"""Plan de una cuantización, destino con espacio y errores tipados.

Sin red: el plan usa una API falsa y `_bytes_disponibles` lee un directorio del sandbox.
"""

from __future__ import annotations

import os
import unittest
from unittest import mock

from gestor_modelos import app_api, app_api_planificacion, hf, rutas


class ApiFalsa:
    def __init__(self, destino: str, bytes_: int = 314_572_800):
        self.destino = destino
        self.bytes = bytes_

    def preparar(self, entrada):
        return {
            "origen": "hf",
            "repo": "bartowski/SmolLM2-135M-Instruct-GGUF",
            "sha": "6dd44a1f5c0b7c6d5e4f3a2b1c0d9e8f7a6b5c4d",
            "clasificacion": {"tipo": "chat", "formato": "gguf", "motor": "llamacpp"},
            "plan": {
                "patrones": ["*.gguf"],
                "archivos": ["smollm2-q4_k_m-00001-of-00003.gguf"],
                "bytes": self.bytes,
                "gguf": "smollm2-q4_k_m-00001-of-00003.gguf",
                "mmproj": None,
                "cuantizacion": "Q4_K_M",
            },
            "archivos_info": [
                {
                    "ruta": "smollm2-q4_k_m-00001-of-00003.gguf",
                    "tam": 314_572_800,
                    "sha256": "a" * 64,
                    "formato": "gguf",
                    "cuantizacion": "Q4_K_M",
                },
            ],
            "bytes": self.bytes,
            "destino": self.destino,
            "licencia": "apache-2.0",
            "gated": False,
            "con_token": False,
            "config": {},
            "modalidad": "texto",
        }

    def evaluar(self, config, gib, contexto, motor, perfil, calibra, **kwargs):
        return {
            "cabe": True,
            "motivo": "Cabe en este Mac",
            "memoria_gib": 1.2,
            "contexto": contexto,
            "kv_fuente": "prueba",
        }


class TestPlanCuantizacion(unittest.TestCase):
    def test_plan_publica_espacio_disponible_y_archivo_fijado(self):
        import tempfile

        with tempfile.TemporaryDirectory() as base:
            destino = os.path.join(base, "hub")
            os.makedirs(destino)
            salida = app_api.planificar(
                {"origen": "hf", "repo": "bartowski/SmolLM2-135M-Instruct-GGUF"},
                api=ApiFalsa(destino),
            )
        self.assertEqual(salida["estado"], "listo")
        self.assertEqual(salida["destino"]["bytes_necesarios"], 314_572_800)
        self.assertIsInstance(salida["destino"]["bytes_disponibles"], int)
        self.assertGreater(salida["destino"]["bytes_disponibles"], 0)
        self.assertEqual(
            salida["referencia"]["hf"]["archivo"], "smollm2-q4_k_m-00001-of-00003.gguf"
        )
        self.assertEqual(
            salida["referencia"]["hf"]["revision"],
            "6dd44a1f5c0b7c6d5e4f3a2b1c0d9e8f7a6b5c4d",
        )


class TestBytesDisponibles(unittest.TestCase):
    def test_sin_ruta_o_sin_directorio_no_inventa(self):
        self.assertIsNone(app_api._bytes_disponibles(None))
        self.assertIsNone(app_api._bytes_disponibles(""))
        self.assertIsNone(
            app_api._bytes_disponibles("/ruta/que/no/existe/en/absoluto/x")
        )

    def test_volumen_externo_sin_montar_no_mide_el_disco_interno(self):
        # Un volumen externo inexistente no puede subir hasta /Volumes y devolver el espacio del disco del Mac.
        sin_montar = f"/Volumes/DiscoExterno_NO_MONTADO_{os.getpid()}/AI"
        destino = os.path.join(sin_montar, "huggingface", "hub")
        self.assertFalse(os.path.exists(sin_montar))
        with mock.patch.object(rutas, "NVME", sin_montar):
            self.assertIsNone(app_api._bytes_disponibles(destino))
            self.assertIsNone(app_api._bytes_disponibles(sin_montar))

    def test_directorio_real_devuelve_cifra(self):
        import tempfile

        with tempfile.TemporaryDirectory() as base:
            self.assertGreater(app_api._bytes_disponibles(base), 0)


class TestSinEspacio(unittest.TestCase):
    def test_sin_espacio_es_estado_propio_y_no_guarda_plan(self):
        import tempfile

        with tempfile.TemporaryDirectory() as base:
            destino = os.path.join(base, "hub")
            os.makedirs(destino)
            # Sin depender del disco real: el espacio se inyecta y siempre es menor
            # que el plan, también en una máquina con más de 1 TiB libres.
            with mock.patch.object(app_api_planificacion, "_bytes_disponibles", return_value=1024):
                salida = app_api.planificar(
                    {"origen": "hf", "repo": "bartowski/SmolLM2-135M-Instruct-GGUF"},
                    api=ApiFalsa(destino, bytes_=1 << 40),
                )
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "espacio")
        self.assertIn("necesita 1,1 TB y solo quedan 1 KB libres", salida["error"]["mensaje"])
        self.assertEqual(salida["destino"]["bytes_disponibles"], 1024)
        self.assertIsNone(salida["plan_id"])
        self.assertIsNone(salida["expira_en"])
        self.assertNotIn("huella", salida)
        self.assertLess(
            salida["destino"]["bytes_disponibles"],
            salida["destino"]["bytes_necesarios"],
        )


class TestErroresTipados(unittest.TestCase):
    def test_error_de_red_es_su_propio_codigo(self):
        codigo, mensaje = app_api._clasificar_error(hf.ErrorRed("no se pudo conectar"))
        self.assertEqual(codigo, "red")
        self.assertIn("conectar", mensaje)

    def test_licencia_y_error_del_hub_no_se_confunden(self):
        codigo, mensaje = app_api._clasificar_error(
            hf.AccesoDenegado("el recurso exige aceptar condiciones", 403)
        )
        self.assertEqual(codigo, "cuenta")
        self.assertIn("licencia", mensaje)
        codigo, _ = app_api._clasificar_error(hf.ErrorHf("respuesta inesperada", 500))
        self.assertEqual(codigo, "hf")

    def test_entrada_no_se_confunde_con_red(self):
        codigo, _ = app_api._clasificar_error(
            ValueError("el modelo no está disponible")
        )
        self.assertEqual(codigo, "entrada")
