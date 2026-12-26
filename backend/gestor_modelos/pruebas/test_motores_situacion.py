"""La situación de un motor es una de cinco, y el porqué es una frase; lo que anota el actualizador no se enseña."""
from __future__ import annotations

import json
import os
import re
import sys
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import estado_sistema, idioma, motores_situacion as ms  # noqa: E402

CASOS = json.loads((Path(LIB) / "gestor_modelos/fixtures_prueba/situacion_motores.json").read_text(encoding="utf-8"))


class TestSituacion(unittest.TestCase):
    def test_cada_motor_en_una_palabra(self):   # los mismos casos que en Rust
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}):
            for c in CASOS:
                with self.subTest(c["resultado"]):
                    self.assertEqual(ms.de(c["instalada"], c["en_disco"], c["pendiente"], c["resultado"], c.get("programa", "instalado")),
                                     (c["situacion"], c["detalle"]))

    def test_ningun_porque_habla_como_el_registro(self):
        self.assertLessEqual({c["situacion"] for c in CASOS},
                             {ms.EN_USO, ms.INSTALADO, ms.ACTUALIZACION, ms.NO_INSTALADO, ms.PROBLEMA})
        for clave, textos in idioma._TEXTOS.items():
            if clave.startswith("situacion_"):
                self.assertNotRegex(textos["es"].lower(), re.compile("veta|reprob|humo|bloquead|activar|runtime"))
                self.assertTrue(all(textos[c].strip() for c in idioma.IDIOMAS))

    def test_llega_a_la_orden_que_leen_la_app_y_el_asistente(self):
        fila = estado_sistema.motores(
            registro=lambda: {"ollama": {"nombre": "Ollama"}}, versiones=dict, instalados=dict, catalogo=dict, bloqueados=dict,
            estados=lambda: {"ollama": {"resultado": "reprobada y desvetada 0.40.25"}}, version_instalada=lambda i: "0.40.25",
            leer_origen=lambda s, v: None, registro_runtimes=list, lmstudio=lambda: None)["motores"][0]
        self.assertEqual((fila["situacion"], fila["situacion_detalle"]),
                         ("instalado", idioma.texto("situacion_probada_otra_vez", version="0.40.25")))


if __name__ == "__main__":
    unittest.main()
