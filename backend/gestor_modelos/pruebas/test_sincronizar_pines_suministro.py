"""Pruebas aisladas del sincronizador de pines de suministro."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


BACKEND = Path(__file__).resolve().parents[2]
SCRIPT = BACKEND / "rust/herramientas/sincronizar-pines-suministro.py"
ESPEC = importlib.util.spec_from_file_location("sincronizar_pines_suministro", SCRIPT)
if ESPEC is None or ESPEC.loader is None:
    raise RuntimeError("no se pudo cargar el sincronizador de pines")
SINCRONIZADOR = importlib.util.module_from_spec(ESPEC)
ESPEC.loader.exec_module(SINCRONIZADOR)


def crear_raiz(raiz: Path) -> None:
    manifiestos = raiz / "datos/suministro/manifiestos"
    manifiestos.mkdir(parents=True)
    catalogo = {}
    for indice, ident in enumerate(SINCRONIZADOR.IDS, start=1):
        version = f"1.{indice}.0"
        commit = f"{indice:040x}"
        catalogo[ident] = {
            "origen": {"suministro": {"version": "0.0.0", "commit": "0" * 40}}
        }
        (manifiestos / f"{ident}.json").write_text(
            json.dumps({"resolver": {"version": version, "commit": commit}}),
            encoding="utf-8",
        )
    ruta_catalogo = raiz / "backend/gestor_modelos/motores.json"
    ruta_catalogo.parent.mkdir(parents=True)
    ruta_catalogo.write_text(json.dumps(catalogo, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


class SincronizarPinesSuministroTests(unittest.TestCase):
    def setUp(self) -> None:
        brida_tmp = os.environ.get("BRIDA_TMP")
        if not brida_tmp:
            self.fail("BRIDA_TMP debe apuntar al temporal aislado de la prueba")
        Path(brida_tmp).mkdir(parents=True, exist_ok=True)
        temporal = tempfile.TemporaryDirectory(prefix="pines-suministro-", dir=brida_tmp)
        self.addCleanup(temporal.cleanup)
        self.raiz = Path(temporal.name)
        crear_raiz(self.raiz)

    def test_restaura_pines_desde_manifiestos(self) -> None:
        self.assertEqual(SINCRONIZADOR.sincronizar(self.raiz), SINCRONIZADOR.IDS)
        catalogo = json.loads((self.raiz / "backend/gestor_modelos/motores.json").read_text(encoding="utf-8"))
        for indice, ident in enumerate(SINCRONIZADOR.IDS, start=1):
            esperado = {"version": f"1.{indice}.0", "commit": f"{indice:040x}"}
            self.assertEqual(catalogo[ident]["origen"]["suministro"], esperado)

    def test_es_idempotente(self) -> None:
        SINCRONIZADOR.sincronizar(self.raiz)
        ruta_catalogo = self.raiz / "backend/gestor_modelos/motores.json"
        antes = ruta_catalogo.read_bytes()
        SINCRONIZADOR.sincronizar(self.raiz)
        self.assertEqual(ruta_catalogo.read_bytes(), antes)

    def test_rechaza_una_raiz_inexistente(self) -> None:
        inexistente = self.raiz / "raiz-inexistente"
        stderr = io.StringIO()
        with mock.patch.object(sys, "argv", [str(SCRIPT), "--root", str(inexistente)]):
            with contextlib.redirect_stderr(stderr), self.assertRaises(SystemExit) as salida:
                SINCRONIZADOR.main()
        self.assertEqual(salida.exception.code, 2)
        self.assertIn("raiz-inexistente", stderr.getvalue())
        self.assertFalse(inexistente.exists())


if __name__ == "__main__":
    unittest.main()
