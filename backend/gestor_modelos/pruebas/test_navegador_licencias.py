"""Contrato de destinos canónicos de licencia, sin red ni credenciales."""
from __future__ import annotations

import unittest
import json
import os
from pathlib import Path
import subprocess
import tempfile

from gestor_modelos import app_api, navegador_licencias


class NavegadorLicenciasTests(unittest.TestCase):
    def test_destinos_canonicos_por_proveedor(self):
        hf = navegador_licencias.abrir("huggingface", "grupo/modelo")
        civitai = navegador_licencias.abrir("civitai", "481516")
        self.assertEqual(hf["url"], "https://huggingface.co/grupo/modelo")
        self.assertEqual(civitai["url"], "https://civitai.com/models/481516")
        self.assertNotIn("?", hf["url"])
        self.assertNotIn("#", civitai["url"])

    def test_rechaza_host_url_tokens_y_recursos_malformados(self):
        for proveedor, recurso in (
            ("huggingface", "https://huggingface.co/grupo/modelo?token=secreto"),
            ("huggingface", "grupo/../modelo"),
            ("civitai", "models/481516?token=secreto"),
            ("otro", "grupo/modelo"),
        ):
            respuesta = navegador_licencias.abrir(proveedor, recurso)
            self.assertEqual(respuesta["estado"], "error")
            self.assertNotIn("secreto", str(respuesta))

    def test_app_api_despacha_la_operacion_de_licencias(self):
        respuesta = app_api.despachar([
            "navegador-licencias", "abrir", "huggingface", "grupo/modelo", "--json"
        ])
        self.assertEqual(respuesta["url"], "https://huggingface.co/grupo/modelo")
        self.assertEqual(respuesta["estado"], "ok")

    def test_binario_navegador_licencias_en_home_aislado(self):
        raiz_backend = Path(__file__).resolve().parents[2]
        binario = raiz_backend / "bin" / "modelos-control"
        with tempfile.TemporaryDirectory(prefix="nav01-cli-") as temporal:
            raiz = Path(temporal)
            casa = raiz / "home"
            temporal_brida = raiz / "brida-tmp"
            prueba = temporal_brida / "pruebas-gestor" / "nav01"
            for carpeta in (casa, prueba, temporal_brida):
                carpeta.mkdir(parents=True, exist_ok=True)
            entorno = os.environ.copy()
            entorno.update({
                "HOME": str(casa), "GESTOR_PRUEBA": str(prueba),
                "BRIDA_TMP": str(temporal_brida),
                "BRIDA_PUERTO_LOCK_DIR": str(raiz / "puertos"),
                "GESTOR_LIB": str(raiz_backend), "GESTOR_CONTROL": str(binario),
            })
            entorno.pop("GESTOR_PRUEBA_RAIZ", None)
            for nombre in ("GH_TOKEN", "GITHUB_TOKEN", "GITHUB_PERSONAL_ACCESS_TOKEN"):
                entorno.pop(nombre, None)
            resultado = subprocess.run(
                [str(binario), "navegador-licencias", "abrir", "huggingface", "grupo/modelo", "--json"],
                cwd=raiz_backend, env=entorno, text=True, capture_output=True, timeout=20,
                check=False,
            )
            self.assertEqual(resultado.returncode, 0, resultado.stderr)
            respuesta = json.loads(resultado.stdout)
            self.assertEqual(respuesta["estado"], "ok")
            self.assertEqual(respuesta["url"], "https://huggingface.co/grupo/modelo")
            self.assertIsNone(respuesta["error"])

if __name__ == "__main__":
    unittest.main()
