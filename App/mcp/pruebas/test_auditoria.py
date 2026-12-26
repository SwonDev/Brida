"""Auditoría del Asistente: conserva cinco generaciones tras rotar por tamaño."""

import json
import unittest
from pathlib import Path

from brida_mcp.auditoria import Auditoria

from .ayudas import directorio_temporal


class RotacionAuditoria(unittest.TestCase):
    def setUp(self):
        self._tmp = directorio_temporal()
        self.dir = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def test_sin_limite_superado_no_rota(self):
        ruta = self.dir / "asistente-auditoria.jsonl"
        auditoria = Auditoria(ruta, limite_bytes=10 * 1024 * 1024)
        auditoria.registrar(herramienta="estado", nivel="lectura", argumentos={}, estado="ejecutada")
        self.assertFalse((self.dir / "asistente-auditoria.jsonl.1").exists())
        self.assertEqual(len(auditoria.leer()), 1)

    def test_al_superar_el_limite_el_fichero_pasa_a_uno_y_el_nuevo_empieza_vacio(self):
        ruta = self.dir / "asistente-auditoria.jsonl"
        auditoria = Auditoria(ruta, limite_bytes=200)
        for indice in range(5):
            auditoria.registrar(herramienta="estado", nivel="lectura", argumentos={"n": indice},
                                estado="ejecutada")
        copia = self.dir / "asistente-auditoria.jsonl.1"
        self.assertTrue(copia.exists())
        self.assertLess(len(auditoria.leer()), 5)
        lineas_copia = [json.loads(linea) for linea in copia.read_text(encoding="utf-8").splitlines()]
        actuales = auditoria.leer()
        # La copia tiene lo anterior a la rotación y el fichero actual lo posterior: nada se pierde en el corte.
        self.assertLess(lineas_copia[-1]["argumentos"]["n"], actuales[0]["argumentos"]["n"])
        self.assertEqual(actuales[-1]["argumentos"]["n"], 4)

    def test_la_rotacion_conserva_hasta_cinco_generaciones(self):
        ruta = self.dir / "asistente-auditoria.jsonl"
        auditoria = Auditoria(ruta, limite_bytes=1)
        for indice in range(3):
            auditoria.registrar(herramienta="estado", nivel="lectura", argumentos={"n": indice},
                                estado="ejecutada")
        self.assertEqual(sorted(p.name for p in self.dir.iterdir()),
                         ["asistente-auditoria.jsonl", "asistente-auditoria.jsonl.1",
                          "asistente-auditoria.jsonl.2"])
