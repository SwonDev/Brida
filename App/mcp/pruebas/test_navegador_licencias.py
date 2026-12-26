"""La herramienta de Asistente/MCP llama la misma operación por ID que App y CLI."""
from __future__ import annotations

import unittest
from unittest.mock import patch

from brida_mcp.herramientas import construir_catalogo
from brida_mcp.modelos_control import ModelosControl
from .ayudas import catalogo_backend


class NavegadorLicenciasMCPTests(unittest.TestCase):
    def test_herramienta_resuelve_destino_canonico_sin_transportar_url(self):
        control = ModelosControl("modelos-control", entorno_padre={})
        abrir = lambda _url: None
        catalogo = catalogo_backend()
        herramienta = next(h for h in construir_catalogo(control, abrir, catalogo=catalogo)
                           if h.nombre == "licencia_preparar")
        respuesta = {"estado": "ok", "url": "https://huggingface.co/grupo/modelo",
                     "recurso": "grupo/modelo", "error": None}
        with patch.object(control, "_json", return_value=respuesta) as ejecutar:
            resultado = herramienta.ejecutar({"proveedor": "huggingface", "recurso": "grupo/modelo"})
        ejecutar.assert_called_once()
        self.assertEqual(ejecutar.call_args.args, ([
            "navegador-licencias", "abrir", "huggingface", "grupo/modelo", "--json"],))
        self.assertEqual(resultado["url"], respuesta["url"])
        self.assertNotIn("token", str(resultado))


if __name__ == "__main__":
    unittest.main()
