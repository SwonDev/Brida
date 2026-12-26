"""Regresiones del aislamiento de las guardas MTPLX en la suite."""
from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

GESTOR_PRUEBA_ORIGINAL = os.environ.get("GESTOR_PRUEBA")

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
import sys
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import fixture_mtplx  # noqa: E402
from gestor_modelos import suite_pruebas as suite  # noqa: E402


class _RutaCanonicaProhibida:
    def __fspath__(self):
        raise AssertionError("la rama aislada consultó rutas.H_CANONICO")

    def __str__(self):
        raise AssertionError("la rama aislada convirtió rutas.H_CANONICO a texto")


class TestSuiteMtplxGuardia(unittest.TestCase):
    def test_suite_aislada_no_autodetecta_desde_el_home_canonico(self):
        if not GESTOR_PRUEBA_ORIGINAL:
            self.fail("la suite debe asignar GESTOR_PRUEBA antes de ejecutar este archivo")
        fuente_suite = Path(suite.__file__).read_text(encoding="utf-8")
        self.assertNotIn(
            "H_CANONICO",
            fuente_suite,
            "la rama aislada no debe consultar el HOME canónico para descubrir runtimes",
        )

    def test_fixture_de_privacidad_se_copia_en_sandbox_sin_consultar_home_canonico(self):
        if not GESTOR_PRUEBA_ORIGINAL:
            self.fail("la suite debe asignar GESTOR_PRUEBA antes de ejecutar este archivo")
        from gestor_modelos.pruebas import test_privacidad

        with tempfile.TemporaryDirectory(prefix="suite-mtplx-fixture-", dir=GESTOR_PRUEBA_ORIGINAL) as sandbox:
            fuente = Path(__file__).parent / "fixtures" / "mtplx-runtime"
            destino = Path(sandbox) / "runtime"
            fixture_mtplx.copiar_arbol_sin_enlaces(fuente, destino, sandbox)
            with mock.patch.object(suite.rutas, "H_CANONICO", _RutaCanonicaProhibida()), \
                    mock.patch.dict(os.environ, {
                        "GESTOR_PRUEBA": sandbox,
                        "MTPLX_RUNTIME_READONLY_ROOT": str(destino),
                    }, clear=False):
                with test_privacidad._runtimes_mtplx_para_prueba() as raiz:
                    self.assertIsNotNone(raiz)
                    self.assertEqual(os.path.realpath(raiz), os.path.realpath(destino))
                    self.assertTrue((Path(raiz) / "mtplx/3.0.0/venv/lib/python3.13/site-packages/mtplx").is_dir())

    def test_ruta_externa_se_rechaza_sin_resolverla(self):
        if not GESTOR_PRUEBA_ORIGINAL:
            self.fail("la suite debe asignar GESTOR_PRUEBA antes de ejecutar este archivo")
        with tempfile.TemporaryDirectory(prefix="suite-mtplx-", dir=GESTOR_PRUEBA_ORIGINAL) as sandbox:
            externa = "/ruta-canonica-que-no-se-debe-consultar/mtplx"
            resolve_original = Path.resolve
            resueltas: list[str] = []

            def registrar_resolve(ruta: Path, *args, **kwargs):
                resueltas.append(os.path.abspath(os.fspath(ruta)))
                if os.path.abspath(os.fspath(ruta)) == os.path.abspath(externa):
                    raise AssertionError("se intentó resolver una ruta externa al sandbox")
                return resolve_original(ruta, *args, **kwargs)

            with mock.patch.object(fixture_mtplx.Path, "resolve", registrar_resolve):
                raiz, motivo = fixture_mtplx.resolver_en_gestor_prueba(externa, sandbox)
            self.assertIsNone(raiz)
            self.assertIn("fuera de GESTOR_PRUEBA", motivo or "")
            self.assertNotIn(os.path.abspath(externa), resueltas)

    def test_enlace_a_otro_directorio_del_scratch_se_omite(self):
        if not GESTOR_PRUEBA_ORIGINAL:
            self.fail("la suite debe asignar GESTOR_PRUEBA antes de ejecutar este archivo")
        with tempfile.TemporaryDirectory(prefix="suite-mtplx-", dir=GESTOR_PRUEBA_ORIGINAL) as temporal:
            raiz_prueba = Path(temporal)
            sandbox = raiz_prueba / "sandbox"
            fuera = raiz_prueba / "fuera"
            sandbox.mkdir()
            fuera.mkdir()
            (sandbox / "runtime").symlink_to(fuera, target_is_directory=True)
            raiz, motivo = fixture_mtplx.resolver_en_gestor_prueba(str(sandbox / "runtime"), str(sandbox))
            self.assertIsNone(raiz)
            self.assertIn("enlace simbólico", motivo or "")


if __name__ == "__main__":
    unittest.main()
