"""El alta lee el muestreo recomendado del autor (generation_config.json, metadatos GGUF o la ficha) y dice su origen.

Archivos sintéticos bajo el aislamiento de pruebas: nunca en el volumen de modelos.
"""
from __future__ import annotations

import json
import os
import struct
import sys
import tempfile
import unittest
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import alta, perfiles, rutas  # noqa: E402

PERFIL = {"ram_gib": 64, "techo_wired_gib": 60.0}


def _cadena(s: str) -> bytes:
    b = s.encode()
    return struct.pack("<Q", len(b)) + b


def _kv(clave: str, tipo: int, carga: bytes) -> bytes:
    return _cadena(clave) + struct.pack("<I", tipo) + carga


def _gguf(ruta: str, con_muestreo: bool) -> None:
    pares = [
        _kv("general.architecture", 8, _cadena("qwen3")),
        _kv("qwen3.context_length", 4, struct.pack("<I", 32768)),
    ]
    if con_muestreo:
        pares += [
            _kv("general.sampling.temp", 6, struct.pack("<f", 0.7)),
            _kv("general.sampling.top_p", 6, struct.pack("<f", 0.8)),
            _kv("general.sampling.top_k", 4, struct.pack("<I", 40)),
        ]
    with open(ruta, "wb") as fh:
        fh.write(b"GGUF" + struct.pack("<IQQ", 3, 0, len(pares)) + b"".join(pares))


class TestAltaMuestreo(unittest.TestCase):
    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(dir=rutas.NVME_PRUEBAS)

    def tearDown(self):
        self.tmp.cleanup()

    def _comunes(self, con_muestreo: bool = True, generation: dict | None = None) -> dict:
        _gguf(os.path.join(self.tmp.name, "modelo.gguf"), con_muestreo)
        if generation is not None:
            with open(os.path.join(self.tmp.name, "generation_config.json"), "w", encoding="utf-8") as fh:
                json.dump(generation, fh)
        return alta.comunes("m", "gguf", self.tmp.name, {"gguf": "modelo.gguf"}, False, PERFIL)

    def test_lee_los_metadatos_gguf_y_dice_que_vienen_de_ahi(self):
        c = self._comunes()
        self.assertEqual(c["sampling"], {"temperature": 0.7, "top_p": 0.8, "top_k": 40})
        self.assertEqual(c["sampling_fuente"], "gguf")
        self.assertEqual(perfiles.del_autor_fuente(c), "gguf")

    def test_generation_config_manda_sobre_los_metadatos(self):
        c = self._comunes(generation={"temperature": 0.3, "top_p": 0.9})
        self.assertEqual(c["sampling"], {"temperature": 0.3, "top_p": 0.9})
        self.assertEqual(c["sampling_fuente"], "generation_config")

    def test_sin_muestreo_en_la_cabecera_no_se_inventa_nada(self):
        c = self._comunes(con_muestreo=False)
        self.assertNotIn("sampling", c)
        self.assertNotIn("sampling_fuente", c)

    def test_una_ficha_o_una_plantilla_sin_permiso_no_impiden_el_alta(self):
        for nombre in ("README.md", "chat_template.jinja"):
            ruta = os.path.join(self.tmp.name, nombre)
            Path(ruta).write_text("temperature 0.7")
            os.chmod(ruta, 0)
        self.assertNotIn("sampling_fuente", self._comunes(con_muestreo=False))


if __name__ == "__main__":
    unittest.main()
