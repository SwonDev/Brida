"""El catálogo usa la raíz única de modelos y no compone la suya.

Casos:
- Un `AI/models/x/pesos.gguf` creado en un volumen falso elegido como biblioteca (vía `raices.json`)
  aparece publicado por la vía real: el `mcode-catalogo` del árbol, con HOME y estado aislados.
- Con el montaje colgado simulado (la sonda tri-estado dice «inaccesible»), `mcode-catalogo` no bloquea,
  responde en su plazo y no reescribe el catálogo (fallo cerrado).
- `MODELOS_LOCALES` del entorno no sustituye a la raíz de la biblioteca.
"""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
BIN = (Path(LIB).parent / "bin") if (Path(LIB).parent / "bin").is_dir() else (Path(LIB) / "bin")
CATALOGO = BIN / "mcode-catalogo"
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import casos_deteccion as banco  # noqa: E402

PLAZO_ALMAC_03_S = 5.0


def _raiz_tmp() -> str:
    os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
    return rutas.NVME_PRUEBAS


def _cargar(archivo: Path, nombre: str):
    """Carga un script sin extensión .py como módulo, sin ejecutar su `main`."""
    cargador = importlib.machinery.SourceFileLoader(nombre, str(archivo))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(nombre, cargador))
    cargador.exec_module(modulo)
    return modulo


class TestRaizUnica(unittest.TestCase):
    def test_la_raiz_de_modelos_es_la_de_la_biblioteca(self):
        with mock.patch.object(rutas, "NVME", "/Volumes/falso/AI"):
            self.assertEqual(rutas.carpeta_models(), "/Volumes/falso/AI/models")

    def test_el_catalogo_no_compone_la_raiz(self):
        """Por texto: `mcode-catalogo` y `modelos-sincronizar` no unen `models` a una raíz propia."""
        fuente = CATALOGO.read_text(encoding="utf-8")
        self.assertIn("rutas_gestor.carpeta_models()", fuente)
        for literal in ('f"{H}/AI/models"', "'/AI/models'", '"/AI/models"', "join(rutas.NVME, 'models')"):
            self.assertNotIn(literal, fuente, literal)
        sincronizar = (BIN / "modelos-sincronizar").read_text(encoding="utf-8")
        self.assertIn("rutas.carpeta_models()", sincronizar)
        self.assertNotIn("'~/AI/models'", sincronizar)

    def test_modelos_locales_del_entorno_no_sustituye_la_raiz(self):
        cat = _cargar(CATALOGO, "mcode_catalogo_r2_raiz")
        with mock.patch.object(rutas, "NVME", "/Volumes/biblioteca/AI"), \
                mock.patch.dict(os.environ, {"MODELOS_LOCALES": "/Volumes/heredado/AI/models"}):
            self.assertEqual(cat._raiz_de_modelos(), "/Volumes/biblioteca/AI/models")


class TestVolumenFalsoPublica(unittest.TestCase):
    def test_un_pesos_gguf_en_el_volumen_falso_aparece_en_el_catalogo(self):
        """`AI/models/x/pesos.gguf` creado en un volumen falso elegido como biblioteca se publica."""
        if not CATALOGO.is_file():
            self.skipTest(f"no está {CATALOGO}")
        raiz = tempfile.mkdtemp(prefix="r2-catalogo-", dir=_raiz_tmp())
        self.addCleanup(shutil.rmtree, raiz, True)
        biblioteca = Path(raiz, "volumen-falso", "AI")
        modelo = biblioteca / "models" / "modelo-de-prueba"
        modelo.mkdir(parents=True)
        (modelo / "pesos.gguf").write_bytes(banco.gguf())
        casa = Path(raiz, "casa")
        (casa / ".config" / "brida").mkdir(parents=True)
        (casa / ".config" / "brida" / "raices.json").write_text(
            json.dumps({"nvme": str(biblioteca)}), encoding="utf-8")
        salida = casa / "catalogo.json"
        entorno = {k: v for k, v in os.environ.items()
                   if not k.startswith(("GESTOR_", "MODELOS_", "BRIDA_"))}
        entorno.update({
            "HOME": str(casa),
            "BRIDA_CONFIG_DIR": str(casa / ".config" / "brida"),
            "MODELOS_CATALOGO_SALIDA": str(salida),
            "MODELOS_OVERRIDES": str(casa / "sin-overrides.json"),
            "MODELOS_SERVICIOS": str(casa / "sin-servicios.json"),
            "PYTHONDONTWRITEBYTECODE": "1",
        })
        for clave in ("BRIDA_TMP", "BRIDA_DATA_ROOT", "BRIDA_PROJECT_ROOT", "GESTOR_PRUEBA",
                      "GESTOR_TEST_INTERNO", "GESTOR_TMP_PRUEBAS", "MODELOS_LOCALES"):
            entorno.pop(clave, None)
        proceso = subprocess.run([sys.executable, str(CATALOGO)], env=entorno,
                                 capture_output=True, text=True, timeout=120)
        self.assertEqual(proceso.returncode, 0, proceso.stderr)
        self.assertTrue(salida.is_file(), proceso.stderr)
        catalogo = json.loads(salida.read_text(encoding="utf-8"))
        self.assertIn("modelo-de-prueba", catalogo, proceso.stderr)
        pesos = catalogo["modelo-de-prueba"]["pesos"]
        self.assertIn(str(modelo / "pesos.gguf"), pesos)


class TestCatalogoConMontajeColgado(unittest.TestCase):
    def test_no_reescribe_ni_bloquea_con_el_almacenamiento_colgado(self):
        """El catálogo: colgado → responde en el plazo y no reescribe nada."""
        cat = _cargar(CATALOGO, "mcode_catalogo_r2_colgado")
        salida = Path(tempfile.mkdtemp(prefix="r2-cat-colgado-", dir=_raiz_tmp()), "catalogo.json")
        self.addCleanup(shutil.rmtree, str(salida.parent), True)
        salida.write_text('{"previo": {"motor": "llamacpp"}}', encoding="utf-8")
        inicio = time.monotonic()
        with mock.patch.object(cat, "MODELOS", "/Volumes/colgado/AI/models"), \
                mock.patch.object(cat, "SALIDA", str(salida)), \
                mock.patch.object(cat, "SIN_RESPUESTA", []), \
                mock.patch.object(cat, "construir", lambda: {}), \
                mock.patch.object(cat, "no_responde", lambda ruta: True), \
                mock.patch.object(sys, "argv", ["mcode-catalogo"]):
            codigo = cat.main()
        self.assertLess(time.monotonic() - inicio, PLAZO_ALMAC_03_S)
        self.assertEqual(codigo, 0)
        self.assertEqual(salida.read_text(encoding="utf-8"), '{"previo": {"motor": "llamacpp"}}')


if __name__ == "__main__":
    unittest.main()
