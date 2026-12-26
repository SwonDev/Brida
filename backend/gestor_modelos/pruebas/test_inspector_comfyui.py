"""Inspector ComfyUI accionable: lista curada y guardado de plantillas.

Pruebas por la vía real del módulo (sin runtime de ComfyUI): la lista curada sale de las plantillas
del backend (simuladas aquí con sus nodos), y el guardado escribe en una raíz temporal que hace de
la biblioteca. Comprueban el rechazo de nodos fuera de la lista, el modo 0600, la no sobrescritura y el
fallo cerrado cuando el volumen no está montado.
"""

from __future__ import annotations

import json
import os
import stat
import tempfile
import unittest
from unittest import mock

from gestor_modelos import inspector_comfyui as ins
from gestor_modelos import rutas

NODOS_CURADOS = ["CheckpointLoaderSimple", "CLIPTextEncode", "KSampler", "VAEDecode"]
WORKFLOW_UI = {"nodes": [{"id": 1, "type": "KSampler"}, {"id": 2, "type": "VAEDecode"}], "links": []}
WORKFLOW_API = {
    "1": {"class_type": "CheckpointLoaderSimple", "inputs": {}},
    "2": {"class_type": "CLIPTextEncode", "inputs": {}},
}


class ListaCuradaTest(unittest.TestCase):
    def test_lista_curada_devuelve_nodos_de_las_plantillas_comfyui(self):
        plantillas = {
            ("sdxl", 1): {"id": "sdxl", "version": 1, "motor": "comfyui"},
            ("gguf", 2): {"id": "gguf", "version": 2, "motor": "mflux"},
        }
        with mock.patch("gestor_modelos.generar.nodos_comfyui", return_value=NODOS_CURADOS), \
                mock.patch("gestor_modelos.generar.plantillas", return_value=plantillas):
            respuesta = ins.lista_curada()
        self.assertIsNone(respuesta["error"])
        self.assertEqual(respuesta["nodos"], NODOS_CURADOS)
        self.assertEqual(respuesta["plantillas"], ["sdxl@1"])


class ClasesDeWorkflowTest(unittest.TestCase):
    def test_formato_ui_y_api(self):
        self.assertEqual(ins.clases_de_workflow(WORKFLOW_UI), ["KSampler", "VAEDecode"])
        self.assertEqual(ins.clases_de_workflow(WORKFLOW_API), ["CLIPTextEncode", "CheckpointLoaderSimple"])

    def test_sin_nodos_falla_con_codigo_estructura(self):
        with self.assertRaises(ins.ErrorPlantilla) as ctx:
            ins.clases_de_workflow({"version": 0.4})
        self.assertEqual(ctx.exception.codigo, "estructura")


class GuardarPlantillaTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.nvme = self._tmp.name
        self._parches = [
            mock.patch("gestor_modelos.generar.nodos_comfyui", return_value=NODOS_CURADOS),
            mock.patch.object(rutas, "NVME", self.nvme),
        ]
        for p in self._parches:
            p.start()

    def tearDown(self):
        for p in self._parches:
            p.stop()
        self._tmp.cleanup()

    def test_guarda_un_archivo_nuevo_con_modo_0600_y_sha256(self):
        respuesta = ins.guardar_plantilla({"nombre": "Retrato — SDXL", "workflow": WORKFLOW_UI})
        self.assertIsNone(respuesta["error"])
        self.assertFalse(respuesta["ya_existia"])
        carpeta = os.path.join(self.nvme, "plantillas-usuario", "comfyui")
        archivos = os.listdir(carpeta)
        self.assertEqual(len(archivos), 1)
        self.assertTrue(archivos[0].startswith("retrato-sdxl-"))
        ruta = os.path.join(carpeta, archivos[0])
        self.assertEqual(stat.S_IMODE(os.stat(ruta).st_mode), 0o600)
        with open(ruta, encoding="utf-8") as f:
            self.assertEqual(json.load(f), WORKFLOW_UI)
        self.assertEqual(len(respuesta["sha256"]), 64)

    def test_el_flujo_tambien_vale_como_texto(self):
        objeto = ins.guardar_plantilla({"nombre": "Igual", "workflow": WORKFLOW_UI})
        texto = ins.guardar_plantilla({"nombre": "Igual", "workflow": json.dumps(WORKFLOW_UI)})
        self.assertEqual((texto["error"], texto["ya_existia"], texto["sha256"]), (None, True, objeto["sha256"]))
        for roto in ("esto no es JSON", "[1]", "[" * 90_000):
            self.assertEqual(ins.guardar_plantilla({"nombre": "Roto", "workflow": roto})["error"]["codigo"], "estructura")

    def test_segunda_vez_no_sobrescribe(self):
        ins.guardar_plantilla({"nombre": "Igual", "workflow": WORKFLOW_UI})
        otra = ins.guardar_plantilla({"nombre": "Igual", "workflow": WORKFLOW_UI})
        self.assertIsNone(otra["error"])
        self.assertTrue(otra["ya_existia"])

    def test_rechaza_nodos_fuera_de_la_lista_curada_sin_escribir(self):
        malo = {"nodes": [{"id": 1, "type": "NodoPersonalizado"}]}
        respuesta = ins.guardar_plantilla({"nombre": "Malo", "workflow": malo})
        self.assertEqual(respuesta["error"]["codigo"], "fuera_de_lista")
        self.assertIn("NodoPersonalizado", respuesta["error"]["mensaje"])
        self.assertFalse(os.path.exists(os.path.join(self.nvme, "plantillas-usuario")))

    def test_nombre_vacio_o_largo_se_rechaza(self):
        self.assertEqual(ins.guardar_plantilla({"nombre": "  ", "workflow": WORKFLOW_UI})["error"]["codigo"], "nombre")
        largo = "x" * (ins.MAX_NOMBRE + 1)
        self.assertEqual(ins.guardar_plantilla({"nombre": largo, "workflow": WORKFLOW_UI})["error"]["codigo"], "nombre")

    def test_sin_nvme_falla_antes_de_crear_nada(self):
        with mock.patch.object(rutas, "NVME", rutas.NVME_NO_MONTADO):
            respuesta = ins.guardar_plantilla({"nombre": "X", "workflow": WORKFLOW_UI})
        self.assertEqual(respuesta["error"]["codigo"], "nvme")
        self.assertFalse(os.path.exists(os.path.join(self.nvme, "plantillas-usuario")))


class SlugTest(unittest.TestCase):
    def test_quita_tildes_y_signos(self):
        self.assertEqual(ins.slug_nombre("Árbol / Niño 2!"), "arbol-nino-2")
        self.assertEqual(ins.slug_nombre("¡¡"), "plantilla")


if __name__ == "__main__":
    unittest.main()
