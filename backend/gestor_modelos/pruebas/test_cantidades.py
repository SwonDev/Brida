"""Cómo se escriben las cantidades: disco de 1.000 en 1.000 y memoria de 1.024 en 1.024."""

import unittest

from gestor_modelos import cantidades


class TestCantidades(unittest.TestCase):
    def test_disco_cuenta_de_mil_y_memoria_de_1024(self):
        """Los mismos casos que `cantidades.rs` y `FormatoNumerosTests`."""
        for bytes_, escrito in ((0, "0 B"), (999, "999 B"), (32_768, "33 KB"), (999_600, "1 MB"), (270_000_000, "270 MB"),
                                (35_700_000_000, "35,7 GB"), (16 * 1024 ** 3, "17,2 GB"), (1_995_218_165_760, "2 TB"),
                                (7_890_000_000_000, "7,89 TB")):
            self.assertEqual(cantidades.disco(bytes_), escrito)
        self.assertEqual(cantidades.disco(35_700_000_000, "en"), "35.7 GB")
        self.assertEqual((cantidades.memoria(128), cantidades.memoria(65.84), cantidades.memoria(65.84, "en")),
                         ("128 GB", "65,8 GB", "65.8 GB"))
        self.assertEqual((cantidades.cifra(100.0), cantidades.disco(None), cantidades.memoria(None)), ("100", "0 B", "0 GB"))


if __name__ == "__main__":
    unittest.main()
