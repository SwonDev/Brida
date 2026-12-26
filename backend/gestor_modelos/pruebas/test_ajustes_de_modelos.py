"""Los ajustes por modelo tienen un solo archivo: lo que escribe el alta es lo que aplica el catálogo.

Todo ocurre en una carpeta personal temporal, sin `GESTOR_PRUEBA`: con ella los dos lados comparten siempre archivo y un
desacuerdo no se vería. No se ejecuta `launchctl` ni ninguna orden que lo use.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import rutas

BACKEND = Path(__file__).resolve().parents[2]


class TestUnirAjustes(unittest.TestCase):
    """Reunir en un archivo lo que quedó repartido entre los dos almacenes."""

    def setUp(self):
        base = tempfile.mkdtemp(prefix="ajustes-modelos-")
        self.addCleanup(shutil.rmtree, base, True)
        self.propio, self.heredado = Path(base, "propio"), Path(base, "heredado")
        for atributo, valor in (("PRUEBA", ""), ("DIR_PROPIO", str(self.propio)), ("DIR_HEREDADO", str(self.heredado))):
            parche = mock.patch.object(rutas, atributo, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def escribir(self, carpeta: Path, contenido) -> bytes:
        carpeta.mkdir(exist_ok=True)
        crudo = (contenido if isinstance(contenido, str) else json.dumps(contenido)).encode()
        (carpeta / rutas.AJUSTES_DE_MODELOS).write_bytes(crudo)
        return crudo

    def unidos(self) -> dict:
        return json.loads(Path(rutas.ruta_ajustes_de_modelos()).read_text(encoding="utf-8"))

    def test_conserva_lo_de_los_dos_y_ante_un_choque_vale_lo_que_aplicaba_el_catalogo(self):
        antes = self.escribir(self.heredado, {"en-uso": {"contexto": 8192, "motor": "x", "motores": {"x": {"tope": "40G"}}},
                                              "solo-heredado": {"ruta": "/h"}})
        nuevo = {"en-uso": {"contexto": 4096, "notas": "n", "motor_elegido": "y", "motores": {"x": {"tope": "auto"}, "y": {}}},
                 "descargado": {"ruta": "/d"}}
        self.escribir(self.propio, nuevo)
        self.assertEqual(self.unidos(), {
            "en-uso": {"contexto": 8192, "motor": "x", "notas": "n", "motores": {"x": {"tope": "40G"}, "y": {}}},
            "solo-heredado": {"ruta": "/h"}, "descargado": {"ruta": "/d"}})
        self.assertEqual((self.heredado / rutas.AJUSTES_DE_MODELOS).read_bytes(), antes)
        copia = self.propio / (rutas.AJUSTES_DE_MODELOS + ".antes-de-unir")
        self.assertEqual(json.loads(copia.read_text(encoding="utf-8")), nuevo)

    def test_solo_se_une_una_vez(self):
        """Repetir la unión devolvería un modelo que la persona ya quitó, o un ajuste que ya cambió."""
        self.escribir(self.heredado, {"a": {"contexto": 1}, "b": {"contexto": 1}})
        self.assertEqual(set(self.unidos()), {"a", "b"})
        self.escribir(self.propio, {"a": {"contexto": 2}})
        self.assertEqual(self.unidos(), {"a": {"contexto": 2}})

    def test_si_un_archivo_no_se_puede_leer_no_se_cambia_ninguno(self):
        for heredado, propio in (("{", {"a": {}}), ({"a": {}}, "[")):
            with self.subTest(heredado=heredado, propio=propio):
                crudos = self.escribir(self.heredado, heredado), self.escribir(self.propio, propio)
                rutas.ruta_ajustes_de_modelos()
                self.assertEqual(tuple((c / rutas.AJUSTES_DE_MODELOS).read_bytes() for c in (self.heredado, self.propio)),
                                 crudos)
                self.assertFalse(list(self.propio.glob("*antes-de-unir*")))

    def test_un_corte_a_medias_se_termina_en_la_siguiente_pasada(self):
        self.escribir(self.heredado, {"h": {"contexto": 1}})
        self.escribir(self.propio, {"p": {"contexto": 1}})
        with mock.patch.object(rutas.os, "replace", side_effect=OSError("corte")):
            rutas.ruta_ajustes_de_modelos()
        real = os.replace
        with mock.patch.object(rutas.os, "replace",
                               lambda a, b: (_ for _ in ()).throw(OSError()) if b.endswith(".antes-de-unir") else real(a, b)):
            self.assertEqual(set(self.unidos()), {"h", "p"})
        self.assertEqual(set(self.unidos()), {"h", "p"})
        copia = self.propio / (rutas.AJUSTES_DE_MODELOS + ".antes-de-unir")
        self.assertEqual(json.loads(copia.read_text(encoding="utf-8")), {"p": {"contexto": 1}})


class TestMacNuevo(unittest.TestCase):
    """Con la carpeta personal vacía y sin `models/`, un modelo dado de alta llega al catálogo."""

    def setUp(self):
        self.casa = Path(tempfile.mkdtemp(prefix="ajustes-mac-nuevo-"))
        self.addCleanup(shutil.rmtree, self.casa, True)
        self.biblioteca = self.casa / "Brida" / "AI"
        self.biblioteca.mkdir(parents=True)
        configuracion = self.casa / ".config" / "brida"
        configuracion.mkdir(parents=True)
        (configuracion / "raices.json").write_text(json.dumps({"nvme": str(self.biblioteca)}), encoding="utf-8")
        self.pesos = self.casa / "pesos.gguf"
        self.pesos.write_bytes(b"GGUF" + b"\0" * 64)
        self.entorno = {k: v for k, v in os.environ.items()
                        if not k.startswith(("GESTOR_", "MODELOS_", "BRIDA_", "HF_"))}
        self.entorno |= {"HOME": str(self.casa), "BRIDA_CONFIG_DIR": str(configuracion), "PYTHONDONTWRITEBYTECODE": "1",
                         "BRIDA_TMP": str(self.casa / "tmp"), "LMSTUDIO_HOME": str(self.casa / "sin-lmstudio")}

    def ejecutar(self, *orden, **entorno) -> str:
        hecho = subprocess.run([str(x) for x in orden], env={**self.entorno, **entorno}, capture_output=True, text=True,
                               timeout=120, check=False)
        self.assertEqual(hecho.returncode, 0, hecho.stderr)
        return hecho.stdout

    def alta(self, ident: str = "recien-descargado") -> None:
        self.ejecutar(sys.executable, "-c", "import json, sys; sys.path.insert(0, sys.argv[1])\n"
                      "from gestor_modelos import alta; alta.escribir_override(sys.argv[2], json.loads(sys.argv[3]))",
                      BACKEND, ident, json.dumps({"motor": "llamacpp", "pesos": str(self.pesos), "contexto": 4096}))

    def catalogo(self) -> dict:
        return json.loads((self.casa / ".minimax" / "modelos-locales.json").read_text(encoding="utf-8"))

    def test_el_catalogo_y_el_menu_leen_lo_que_escribe_el_alta(self):
        self.alta()
        self.ejecutar(sys.executable, BACKEND / "bin" / "mcode-catalogo")
        self.assertIn("recien-descargado", self.catalogo())
        self.ejecutar(sys.executable, "-c", "import importlib.machinery, importlib.util, subprocess, sys\n"
                      "cargador = importlib.machinery.SourceFileLoader('orden_control', sys.argv[1])\n"
                      "control = importlib.util.module_from_spec(importlib.util.spec_from_loader('orden_control', cargador))\n"
                      "cargador.exec_module(control)\n"
                      "control.subprocess.run = lambda *a, **k: None\n"
                      "control.fijar_razonamiento('recien-descargado', forzar=True)", BACKEND / "bin" / "modelos-control")
        self.ejecutar(sys.executable, BACKEND / "bin" / "mcode-catalogo")
        self.assertTrue(self.catalogo()["recien-descargado"]["razonamiento_forzar"])

    def test_la_sincronizacion_no_necesita_la_carpeta_models(self):
        ordenes = self.casa / "ordenes"
        ordenes.mkdir()
        for nombre in ("mcode-catalogo", "modelos-servicios", "mcode-config", "omp-modelos", "gentle-shell-config",
                       "programar-modelos", "modelos-harness-extra", "modelos-panel"):
            doble = ordenes / nombre
            doble.write_text(f"#!/bin/sh\necho hecho: {nombre}\n", encoding="utf-8")
            doble.chmod(0o755)
        orden = BACKEND / "bin" / "modelos-sincronizar"
        self.assertFalse((self.biblioteca / "models").exists())
        salida = self.ejecutar(orden, GESTOR_BIN=str(ordenes))
        self.assertIn("hecho: mcode-catalogo", salida)
        self.assertIn("hecho: modelos-servicios", salida)
        # Sin la biblioteca (un disco desconectado) no se rehace nada: el catálogo perdería sus modelos.
        self.biblioteca.rmdir()
        salida = self.ejecutar(orden, GESTOR_BIN=str(ordenes))
        self.assertIn("sin modelos que catalogar", salida)
        self.assertNotIn("hecho:", salida)


if __name__ == "__main__":
    unittest.main()
