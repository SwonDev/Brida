"""CRED-AVISO: los tres orígenes de la clave y el aviso al desvincular con respaldo activo.

El archivo de secretos es sintético y vive dentro del sandbox de la suite. Ninguna salida puede
contener su valor: solo el origen, la ruta del archivo y los metadatos de la cuenta.
"""

from __future__ import annotations

import json
import os
import shutil
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import credenciales, estado_sistema, rutas
from gestor_modelos.pruebas import entorno

TOKEN = "hf_TOKEN_SINTETICO_NO_DEBE_SALIR_1234567890"
META = {
    "hf": {"vinculada": True, "usuario": "u", "fecha": "2026-12-08 10:00:00"},
    "civitai": {"vinculada": True, "usuario": "v", "fecha": "2026-12-08 10:00:00"},
}


class CredAvisoTests(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.skipTest("GESTOR_PRUEBA aislado requerido")
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.dir = tempfile.mkdtemp(prefix="cred-aviso-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.archivo = Path(self.dir) / "secrets.env"
        self.archivo.write_text(f"HF_TOKEN={TOKEN}\nCIVITAI_API_KEY=otra-clave-sintetica\n", encoding="utf-8")
        os.chmod(self.archivo, 0o600)
        anterior = os.environ.get("GESTOR_SECRETS_ENV")
        os.environ["GESTOR_SECRETS_ENV"] = str(self.archivo)

        def restaurar():
            if anterior is None:
                os.environ.pop("GESTOR_SECRETS_ENV", None)
            else:
                os.environ["GESTOR_SECRETS_ENV"] = anterior

        self.addCleanup(restaurar)

    def test_tres_origenes_sin_devolver_la_clave(self):
        self.assertEqual(credenciales.origen("hf", llavero=lambda _: None), "archivo")
        self.assertEqual(credenciales.origen("hf", llavero=lambda _: "hf_de_llavero"), "llavero")
        os.unlink(self.archivo)
        self.assertEqual(credenciales.origen("hf", llavero=lambda _: None), "sin_clave")

    def test_cuentas_distingue_llavero_archivo_y_sin_clave(self):
        os.unlink(self.archivo)
        with mock.patch.object(credenciales, "_leer_llavero", return_value="hf_de_llavero"):
            salida = estado_sistema.cuentas(estado=lambda: META)
        self.assertEqual(
            salida["hf"],
            {"vinculada": True, "usuario": "u", "fecha": "2026-12-08 10:00:00", "origen": "llavero"},
        )
        self.archivo.write_text(f"HF_TOKEN={TOKEN}\nCIVITAI_API_KEY=otra-clave-sintetica\n", encoding="utf-8")
        os.chmod(self.archivo, 0o600)

        with mock.patch.object(credenciales, "_leer_llavero", return_value=None):
            salida = estado_sistema.cuentas(estado=lambda: META)
        self.assertEqual(salida["hf"]["origen"], "archivo")
        self.assertTrue(salida["hf"]["respaldo_activo"])
        self.assertEqual(salida["hf"]["archivo_secretos"], str(self.archivo))
        self.assertFalse(salida["hf"]["vinculada"])

        os.unlink(self.archivo)
        with mock.patch.object(credenciales, "_leer_llavero", return_value=None):
            salida = estado_sistema.cuentas(estado=lambda: {})
        # Sin clave: los dos proveedores conocidos siguen presentes, cada uno con «sin_clave».
        self.assertEqual(set(salida), {"hf", "civitai", "error"})
        for proveedor in ("hf", "civitai"):
            self.assertEqual(
                salida[proveedor],
                {"vinculada": False, "usuario": None, "fecha": None, "origen": "sin_clave"},
            )

    def test_cuentas_no_filtra_el_valor_del_archivo(self):
        with mock.patch.object(credenciales, "_leer_llavero", return_value=None):
            salida = estado_sistema.cuentas(estado=lambda: META)
        texto = json.dumps(salida, ensure_ascii=False)
        self.assertNotIn(TOKEN, texto)
        self.assertNotIn("otra-clave-sintetica", texto)

    def test_desvincular_avisa_del_respaldo_y_no_toca_el_archivo(self):
        antes = self.archivo.read_bytes()
        salida = estado_sistema.cuenta_desvincular(
            "hf",
            borrar=lambda _: None,
            existe=lambda _: False,
            estado=lambda: dict(META),
            guardar=lambda _: None,
            origen=lambda _: "archivo",
            respaldo=lambda _: True,
            archivo=lambda: str(self.archivo),
        )
        self.assertIsNone(salida["error"])
        self.assertEqual(salida["origen"], "archivo")
        self.assertTrue(salida["respaldo_activo"])
        self.assertEqual(salida["archivo_secretos"], str(self.archivo))
        self.assertEqual(self.archivo.read_bytes(), antes)
        with mock.patch.object(credenciales, "_leer_llavero", return_value=None):
            self.assertEqual(credenciales.leer("hf"), TOKEN)

    def test_desvincular_sin_respaldo_conserva_la_forma_anterior(self):
        salida = estado_sistema.cuenta_desvincular(
            "hf",
            borrar=lambda _: None,
            existe=lambda _: False,
            estado=lambda: {},
            guardar=lambda _: None,
            origen=lambda _: "sin_clave",
            respaldo=lambda _: False,
            archivo=lambda: "",
        )
        self.assertEqual(set(salida), {"version_contrato", "proveedor", "vinculada", "error"})

    def test_ruta_sintetica_fuera_del_sandbox_se_ignora(self):
        os.environ["GESTOR_SECRETS_ENV"] = "/etc/passwd"
        self.assertEqual(credenciales.ruta_respaldo(), "")
        self.assertIsNone(credenciales.secreto_local("HF_TOKEN"))

    def test_verbo_cuentas_del_cli_lleva_origenes_sin_la_clave(self):
        """CRED-AVISO · La app lee el verbo heredado `cuentas`: debe llevar los tres orígenes
        y nunca el valor de la clave. Cubre el cableado real del CLI del borrador."""
        import importlib.machinery
        import importlib.util
        import io
        import sys

        cli = Path(entorno.binarios(str(Path(__file__).resolve().parents[2]))) / "modelos-control"
        cargador = importlib.machinery.SourceFileLoader("modelos_control_cred_aviso", str(cli))
        spec = importlib.util.spec_from_loader(cargador.name, cargador)
        modulo = importlib.util.module_from_spec(spec)
        cargador.exec_module(modulo)

        def ejecutar(argv):
            salida = io.StringIO()
            with mock.patch.object(sys, "argv", [str(cli), *argv]), \
                    mock.patch.object(sys, "stdout", salida):
                codigo = modulo.main()
            self.assertEqual(codigo, 0, salida.getvalue())
            return json.loads(salida.getvalue())

        # Archivo de secretos: fila con origen, respaldo vivo y ruta; ningún valor.
        with mock.patch.object(credenciales, "_leer_llavero", return_value=None):
            sal = ejecutar(["cuentas"])
        self.assertEqual(sal["hf"]["origen"], "archivo")
        self.assertTrue(sal["hf"]["respaldo_activo"])
        self.assertEqual(sal["hf"]["archivo_secretos"], str(self.archivo))
        self.assertFalse(sal["hf"]["vinculada"])
        self.assertNotIn(TOKEN, json.dumps(sal))
        self.assertNotIn("otra-clave-sintetica", json.dumps(sal))

        # Llavero: manda sobre el archivo y sigue declarando el respaldo activo.
        with mock.patch.object(credenciales, "_leer_llavero", return_value="hf_de_llavero"):
            sal = ejecutar(["cuentas"])
        self.assertEqual(sal["hf"]["origen"], "llavero")
        self.assertTrue(sal["hf"]["vinculada"])
        self.assertTrue(sal["hf"]["respaldo_activo"])

        # Sin clave: la app recibe igualmente las dos filas, cada una con su origen «sin_clave».
        os.unlink(self.archivo)
        with mock.patch.object(credenciales, "_leer_llavero", return_value=None):
            sal = ejecutar(["cuentas"])
        self.assertEqual(set(sal), {"hf", "civitai"})
        for proveedor in ("hf", "civitai"):
            self.assertEqual(
                sal[proveedor],
                {"vinculada": False, "usuario": None, "fecha": None, "origen": "sin_clave"},
            )

    def test_desvincular_por_json_ayisa_del_respaldo_sin_tocar_el_archivo(self):
        """CRED-AVISO · La vía que usa la app (`cuenta desvincular --json`) declara el
        respaldo vivo y no edita ni borra el archivo de secretos."""
        from gestor_modelos import app_api

        class CredencialesDoble:
            def __init__(self):
                self.visto = None

            def desvincular(self, cual, preguntar=True):
                self.visto = {"cual": cual, "preguntar": preguntar}

        cred = CredencialesDoble()
        antes = self.archivo.read_bytes()
        sal = app_api.cuenta_json(["cuenta", "desvincular", "hf", "--json"], credenciales=cred)
        self.assertIsNone(sal["error"])
        self.assertEqual(cred.visto, {"cual": "hf", "preguntar": False})
        self.assertFalse(sal["red"]["usa"])
        self.assertEqual(sal["origen"], "archivo")
        self.assertTrue(sal["respaldo_activo"])
        self.assertEqual(sal["archivo_secretos"], str(self.archivo))
        self.assertNotIn(TOKEN, json.dumps(sal))
        self.assertEqual(self.archivo.read_bytes(), antes)


if __name__ == "__main__":
    unittest.main()
