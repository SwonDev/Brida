"""Valores de carga por modelo (Flash Attention y capas en la GPU) de llama.cpp.

Recorrido real: el CLI `modelos-control flash|capas` corre como proceso aparte bajo el sandbox de
`GESTOR_PRUEBA` y con un HOME propio. Escribe el override; después OTRO proceso lo relee. El catálogo
es el aislado del sandbox y el sincronizador es un doble que no hace nada: ninguna prueba toca el
estado real ni arranca un servicio.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import ejecutar_plan, estado_sistema, operaciones, rutas, util  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

CATALOGO = {
    "modelos": {
        "r630-llama": {"motor": "llamacpp", "flash_attn": "off", "n_gpu_layers": 12},
        "r630-llama-sin": {"motor": "llamacpp"},
        "r630-mlx": {"motor": "mlx"},
    }
}


def _control() -> str | None:
    ruta = entorno.binario_repositorio("modelos-control")
    return ruta if os.path.isfile(ruta) else None


def _aislado() -> bool:
    return bool(os.environ.get("GESTOR_PRUEBA")) and rutas.aislado()


class CliReal(unittest.TestCase):
    """Escribir con un proceso y releer con otro."""

    def setUp(self):
        if not _aislado():
            self.skipTest("el CLI real solo corre con GESTOR_PRUEBA")
        self.control = _control()
        if not self.control:
            self.skipTest("no está modelos-control")
        self.casa = tempfile.mkdtemp(prefix="r630-casa-")
        self.addCleanup(shutil.rmtree, self.casa, True)
        self.ordenes = os.path.join(self.casa, "ordenes")
        os.makedirs(self.ordenes)
        doble = os.path.join(self.ordenes, "modelos-sincronizar")
        with open(doble, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(doble, os.stat(doble).st_mode | stat.S_IXUSR)
        # El CLI usa el catálogo y los ajustes del espacio de pruebas (`rutas.CATALOGO` y `rutas.OVERRIDES`).
        self.overrides = rutas.OVERRIDES
        for ruta, contenido in ((rutas.CATALOGO, CATALOGO), (self.overrides, {})):
            self.addCleanup(self._reponer, ruta, util.leer_json(ruta))
            util.guardar_json(ruta, contenido)

    @staticmethod
    def _reponer(ruta: str, previo) -> None:
        if previo is not None:
            util.guardar_json(ruta, previo)
        elif os.path.exists(ruta):
            os.unlink(ruta)

    def _cli(self, *args: str) -> subprocess.CompletedProcess:
        env = dict(os.environ, HOME=self.casa, GESTOR_LIB=LIB, GESTOR_BIN=self.ordenes)
        return subprocess.run([sys.executable, self.control, *args], capture_output=True, text=True,
                              timeout=120, env=env)

    def _leer(self) -> dict:
        with open(self.overrides, encoding="utf-8") as f:
            return json.load(f)

    def test_flash_se_escribe_y_otro_proceso_lo_relee(self):
        r = self._cli("flash", "r630-llama", "on")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertEqual(self._leer()["r630-llama"]["flash_attn"], "on")
        # Segundo proceso: el valor vigente sale del archivo, no de memoria.
        r2 = self._cli("flash", "r630-llama", "auto")
        self.assertEqual(r2.returncode, 0, r2.stderr + r2.stdout)
        self.assertEqual(self._leer()["r630-llama"]["flash_attn"], "auto")

    def test_capas_se_escriben_como_entero_y_se_conservan_otras_claves(self):
        with open(self.overrides, "w", encoding="utf-8") as f:
            json.dump({"r630-llama": {"contexto": 8192}, "otro": {"x": 1}}, f)
        r = self._cli("capas", "r630-llama", "24")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        datos = self._leer()
        self.assertEqual(datos["r630-llama"], {"contexto": 8192, "n_gpu_layers": 24})
        self.assertIs(type(datos["r630-llama"]["n_gpu_layers"]), int)
        self.assertEqual(datos["otro"], {"x": 1})
        self.assertEqual(self._cli("capas", "r630-llama", "0").returncode, 0)
        self.assertEqual(self._leer()["r630-llama"]["n_gpu_layers"], 0)

    def test_motor_distinto_de_llamacpp_se_rechaza_sin_escribir(self):
        antes = self._leer()
        for orden in (("flash", "r630-mlx", "on"), ("capas", "r630-mlx", "8")):
            r = self._cli(*orden)
            self.assertNotEqual(r.returncode, 0, orden)
            self.assertIn("llama.cpp", r.stderr + r.stdout)
        self.assertEqual(self._leer(), antes)

    def test_modelo_desconocido_y_valores_invalidos_no_escriben(self):
        antes = self._leer()
        for orden in (("flash", "no-existe", "on"), ("flash", "r630-llama", "turbo"),
                      ("capas", "r630-llama", "1000"), ("capas", "r630-llama", "-1"),
                      ("capas", "r630-llama", "muchas")):
            r = self._cli(*orden)
            self.assertNotEqual(r.returncode, 0, orden)
        self.assertEqual(self._leer(), antes)


class AccionAjusteCarga(unittest.TestCase):
    def _preparar(self, nombre, parametros, catalogo=CATALOGO["modelos"]):
        with mock.patch.object(estado_sistema, "_catalogo", return_value=catalogo):
            return ejecutar_plan.accion_ajuste(nombre, parametros)

    def test_llamacpp_prepara_con_huella_ligada_al_valor(self):
        a = self._preparar("flash", {"ident": "r630-llama", "valor": "on"})
        b = self._preparar("flash", {"ident": "r630-llama", "valor": "off"})
        self.assertEqual(a["estado"], "preparado", a)
        self.assertTrue(a["confirmacion"]["huella"])
        self.assertNotEqual(a["confirmacion"]["huella"], b["confirmacion"]["huella"])
        c = self._preparar("capas", {"ident": "r630-llama", "valor": "24"})
        self.assertEqual(c["estado"], "preparado", c)

    def test_otros_motores_y_modelos_inexistentes_dan_error_accionable(self):
        mlx = self._preparar("flash", {"ident": "r630-mlx", "valor": "on"})
        self.assertEqual((mlx["estado"], mlx["error"]["codigo"]), ("error", "motor_sin_soporte"))
        self.assertIsNone(mlx["confirmacion"]["huella"])
        nada = self._preparar("capas", {"ident": "fantasma", "valor": "8"})
        self.assertEqual((nada["estado"], nada["error"]["codigo"]), ("error", "modelo"))

    def test_parametros_invalidos_se_rechazan_antes_de_nada(self):
        for nombre, valor in (("flash", "turbo"), ("flash", ""), ("capas", "1000"), ("capas", "-3"),
                              ("capas", "4.5")):
            r = self._preparar(nombre, {"ident": "r630-llama", "valor": valor})
            self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "parametros"), (nombre, valor))

    def test_la_firma_conoce_las_dos_acciones(self):
        from gestor_modelos import firmas
        for accion in ("ajuste.flash", "ajuste.capas"):
            self.assertIn(accion, firmas.ACCIONES)

    def test_valor_vigente_y_reversibilidad(self):
        with mock.patch.object(estado_sistema, "_catalogo", return_value=CATALOGO["modelos"]):
            self.assertEqual(operaciones.valor_actual("flash", "r630-llama"), "off")
            self.assertEqual(operaciones.valor_actual("capas", "r630-llama"), "12")
            self.assertIsNone(operaciones.valor_actual("flash", "r630-llama-sin"))
            self.assertIsNone(operaciones.valor_actual("capas", "r630-llama-sin"))
        self.assertIn("cambio_carga", operaciones.TIPOS)
        self.assertEqual(operaciones.TIPO_AJUSTE["flash"], "cambio_carga")
        self.assertEqual(operaciones.TIPO_AJUSTE["capas"], "cambio_carga")


class AllowlistDelCli(unittest.TestCase):
    def test_las_cuatro_formas_estan_en_la_tabla_de_ordenes_de_la_app(self):
        control = _control()
        if not control:
            self.skipTest("no está modelos-control")
        texto = Path(control).read_text(encoding="utf-8")
        for forma in ("ajuste flash <id> <valor> --json-stdin", "ajuste flash <id> <valor> --json",
                      "ajuste capas <id> <n> --json-stdin", "ajuste capas <id> <n> --json"):
            self.assertRegex(texto, re.escape(forma))


if __name__ == "__main__":
    unittest.main()
