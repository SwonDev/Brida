"""Lector de cabeceras GGUF de mcode-catalogo: tipos de valor de la especificación GGUF (ggml/docs/gguf.md).

Regresión: la tabla trataba 10 como un «mapa» (no existe en GGUF) y desplazaba 11 y 12; el alta de
Qwen3.8-Flash-Next-GSQ-RCO (claves UINT64) se desalineaba y fallaba con «tipo GGUF desconocido: 3943618441». Los
archivos de prueba van a una carpeta temporal del aislamiento de pruebas (BRIDA_TMP), nunca a los datos reales."""
import importlib.machinery
import importlib.util
import os
import struct
import tempfile
import unittest

from gestor_modelos import rutas  # noqa: E402

NVME_PRUEBAS = rutas.NVME_PRUEBAS
from gestor_modelos.pruebas import entorno   # noqa: E402


def _catalogo():
    cargador = importlib.machinery.SourceFileLoader(
        "mcode_catalogo_prueba", entorno.binario_repositorio("mcode-catalogo")
    )
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
    cargador.exec_module(modulo)
    return modulo


def _cadena(s: str) -> bytes:
    b = s.encode()
    return struct.pack("<Q", len(b)) + b


def _kv(clave: str, tipo: int, carga: bytes) -> bytes:
    return _cadena(clave) + struct.pack("<I", tipo) + carga


class TestCabeceraGGUF(unittest.TestCase):
    def setUp(self):
        # Los archivos de prueba viven bajo el aislamiento de pruebas (BRIDA_TMP), no bajo el volumen de
        # modelos: la prueba corre igual con o sin él montado.
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(dir=NVME_PRUEBAS)

    def tearDown(self):
        self.tmp.cleanup()

    def test_tipos_de_64_bits_y_listas(self):
        pares = [
            _kv("general.architecture", 8, _cadena("qwen3next")),
            _kv("x.u64", 10, struct.pack("<Q", 2**40 + 5)),
            _kv("x.i64", 11, struct.pack("<q", -7)),
            _kv("x.f64", 12, struct.pack("<d", 0.5)),
            _kv("x.lista_u64", 9, struct.pack("<IQ", 10, 2) + struct.pack("<QQ", 1, 2)),
            _kv("qwen3next.context_length", 4, struct.pack("<I", 262144)),
        ]
        ruta = os.path.join(self.tmp.name, "m.gguf")
        with open(ruta, "wb") as f:
            f.write(b"GGUF" + struct.pack("<IQQ", 3, 0, len(pares)) + b"".join(pares))
        meta = _catalogo()._cabecera_gguf(ruta)
        self.assertEqual(meta["general.architecture"], "qwen3next")
        self.assertEqual(meta["x.u64"], 2**40 + 5)
        self.assertEqual(meta["x.i64"], -7)
        self.assertEqual(meta["x.f64"], 0.5)
        self.assertEqual(meta["x.lista_u64"], [1, 2])
        self.assertEqual(meta["qwen3next.context_length"], 262144)

    def test_tipo_desconocido_falla_con_mensaje(self):
        ruta = os.path.join(self.tmp.name, "malo.gguf")
        with open(ruta, "wb") as f:
            f.write(b"GGUF" + struct.pack("<IQQ", 3, 0, 1) + _kv("x", 13, b"\0" * 8))
        with self.assertRaisesRegex(ValueError, "tipo GGUF desconocido: 13"):
            _catalogo()._cabecera_gguf(ruta)


if __name__ == "__main__":
    unittest.main()
