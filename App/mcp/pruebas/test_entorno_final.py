"""Clave pública por entorno (fallo cerrado) y ruta final de la auditoría del Asistente."""

import tempfile
import unittest
from pathlib import Path
from unittest import mock

from brida_mcp.__main__ import (VARIABLE_CLAVE_PUBLICA, clave_publica_efectiva, ruta_auditoria)


class ClaveYAuditoriaFinales(unittest.TestCase):
    def test_sin_variable_vale_la_clave_fijada(self):
        self.assertEqual(clave_publica_efectiva({}, b"x" * 32), b"x" * 32)

    def test_variable_valida_manda_sobre_la_fijada(self):
        self.assertEqual(clave_publica_efectiva({VARIABLE_CLAVE_PUBLICA: "ab" * 32}, b"y" * 32),
                         bytes.fromhex("ab" * 32))

    def test_variable_mal_formada_no_acepta_ninguna_decision(self):
        self.assertIsNone(clave_publica_efectiva({VARIABLE_CLAVE_PUBLICA: "zz"}, b"y" * 32))
        self.assertIsNone(clave_publica_efectiva({VARIABLE_CLAVE_PUBLICA: "ab" * 31}, b"y" * 32))

    def test_auditoria_en_la_ruta_final_del_usuario(self):
        with tempfile.TemporaryDirectory() as casa, mock.patch("pathlib.Path.home", return_value=Path(casa)):
            self.assertEqual(ruta_auditoria({}),
                             Path(casa) / ".local/state/modelos-motores/asistente-auditoria.jsonl")

    def test_directorio_de_pruebas_redirige_la_auditoria(self):
        self.assertEqual(ruta_auditoria({"BRIDA_ASISTENTE_DIR": "/t"}), Path("/t/asistente-auditoria.jsonl"))
