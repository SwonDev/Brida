"""El proyector de visión de `qwen3.8-flash-next` es un componente del modelo.

Strata lo nombra en su configuración de lanzamiento para servir visión; el catálogo tiene que nombrarlo
también para que la propuesta de limpieza no lo trate como huérfano. Solo lectura: nada de borrar ni mover.

Las pruebas ejercitan el código de producto: `mcode-catalogo` (`construir`) publica el modelo a partir del
override que declara su motor, y `limpieza`/`almacenamiento` deciden si el proyector está en uso. Los dobles
están solo en el borde (el árbol de datos y el catálogo de LM Studio, que es integración externa); ningún
paso depende de la instalación real, que ya no existe.
"""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

MODELO = "qwen3.8-flash-next"
CATALOGO_BIN = Path(entorno.binarios(LIB)) / "mcode-catalogo"


def _cargar_catalogo():
    """Carga `mcode-catalogo` como módulo sin ejecutar su `main` (no tiene extensión `.py`)."""
    nombre = "mcode_catalogo_proyector_strata"
    cargador = importlib.machinery.SourceFileLoader(nombre, str(CATALOGO_BIN))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(nombre, cargador))
    cargador.exec_module(modulo)
    return modulo


class TestProyectorStrata(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("la prueba escribe fixtures: solo con GESTOR_PRUEBA")
        self.assertTrue(CATALOGO_BIN.is_file(), f"no está el generador del catálogo: {CATALOGO_BIN}")
        self.tmp = tempfile.mkdtemp(prefix="proyector-strata-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(__import__("shutil").rmtree, self.tmp, True)
        # Raíz de datos sintética del sandbox (doble en el borde: el disco). `limpieza.escanear` exige un volumen
        # y que el proyector viva dentro, como en la instalación real.
        self.volumen = os.path.join(self.tmp, "volumen")
        self.modelos = os.path.join(self.volumen, "models")
        os.makedirs(self.modelos, exist_ok=True)
        parche = mock.patch.object(rutas, "NVME", self.volumen)
        parche.start()
        self.addCleanup(parche.stop)
        self.mmproj = os.path.join(self.modelos, "mmproj-Qwen3.8-Flash-Next-BF16.gguf")
        with open(self.mmproj, "wb") as f:
            f.write("fixture del proyector de visión".encode("utf-8"))
        self.lanzamiento = os.path.join(self.tmp, "launch", f"{MODELO}-64k.json")
        self._escribir(self.lanzamiento, {
            "vision": {"mmproj": self.mmproj, "gpu": True},
            "args": ["--vision"],
        })
        self.catalogo = os.path.join(self.tmp, "modelos-locales.json")
        self.overrides = os.path.join(self.tmp, "modelos-locales.overrides.json")
        self.servicios = os.path.join(self.tmp, "servicios.json")
        self.perfiles = os.path.join(self.tmp, "perfiles")
        os.makedirs(self.perfiles, exist_ok=True)
        # El override de la instalación real: el motor elegido es Strata y su bloque trae el proyector. Es lo
        # que `mcode-catalogo` sube al modelo como componente.
        self._escribir(self.overrides, {
            MODELO: {
                "ruta": self.lanzamiento, "motor_elegido": "strata", "vision": True,
                "motores": {"strata": {"mmproj": self.mmproj}},
            }
        })

    def _escribir(self, ruta, datos):
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "w", encoding="utf-8") as f:
            json.dump(datos, f, ensure_ascii=False)

    def _construir(self):
        """Corre `mcode-catalogo.construir` de verdad, con el árbol de datos del sandbox en lugar del real."""
        cat = _cargar_catalogo()
        # Doble en el borde (disco): el escaneo mira el árbol del sandbox y escribe en él, nunca en ~.
        cat.MODELOS = self.modelos
        cat.OVERRIDES = self.overrides
        cat.SERVICIOS = self.servicios
        cat.PERFILES = self.perfiles
        cat.SALIDA = self.catalogo
        cat.SIN_RESPUESTA = []
        # Doble en el borde (integración externa): LM Studio es una app ajena; aquí no se pregunta por ella.
        cat.lmstudio_externo = None
        return cat.construir()

    def test_strata_publica_el_modelo_con_vision_y_su_perfil_de_lanzamiento(self):
        publicado = self._construir()[MODELO]
        self.assertEqual(publicado.get("motor_elegido"), "strata")
        self.assertTrue(publicado.get("vision"))
        self.assertEqual(publicado.get("ruta"), self.lanzamiento)

    def test_el_catalogo_registra_el_proyector_como_componente(self):
        publicado = self._construir()[MODELO]
        # `mcode-catalogo` sube al modelo lo que trae el motor elegido (como en hy4-flash/llamacpp): así el
        # proyector queda registrado como componente del modelo y no como un archivo suelto.
        self.assertEqual(publicado.get("mmproj"), self.mmproj)
        self.assertTrue(os.path.isfile(self.mmproj))  # registrado y en su sitio: no se ha movido ni borrado

    def test_limpieza_no_lo_da_por_huerfano(self):
        from gestor_modelos import almacenamiento, limpieza

        textos = self._textos_config()
        motivo = limpieza.en_uso(self.mmproj, textos)
        self.assertIsNotNone(motivo)
        self.assertIn("catálogo", motivo)

        nombre = os.path.basename(self.mmproj)
        # `almacenamiento` resolvió sus catálogos al importarse; se le dan los fixtures de la prueba.
        with mock.patch.object(almacenamiento, "CATALOGOS", [self.overrides]):
            usos = almacenamiento._uso(
                self.mmproj,
                [nombre, os.path.splitext(nombre)[0]],
                almacenamiento._rutas_del_catalogo(),
                [],
            )
        # `_carpetas_de` marca `huerfano = not usado`: con este uso no entra en la propuesta.
        self.assertIn({"modelo": MODELO, "motor": "strata", "campo": "mmproj"}, usos)

        # Y si aun así llegara como elemento suelto, la guardia de `escanear` lo deja fuera de toda selección.
        elementos = limpieza.escanear(
            tipos=["blob_sin_repo"],
            propuesta=lambda: [{"tipo": "blob_sin_repo", "ruta": self.mmproj, "bytes": 1}],
            sin_uso=lambda dias: [],
            anteriores=lambda: [],
            duplicados=lambda: [],
            textos=textos,
            descarga_viva=lambda: False,
        )
        self.assertEqual(len(elementos), 1)
        self.assertFalse(elementos[0]["ejecutable"])
        self.assertIn("catálogo", elementos[0]["motivo_no_ejecutable"])

    def _textos_config(self):
        with open(self.overrides, encoding="utf-8") as f:
            return [f.read()]


if __name__ == "__main__":
    unittest.main()
