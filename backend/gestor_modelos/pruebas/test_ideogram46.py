"""Ideogram 4.6 por ComfyUI: texto a imagen, edición en varias vueltas y descarga con su licencia a la vista. Sin red."""
# portabilidad: fixture sintético — pesos e imágenes inventados dentro del entorno aislado
from __future__ import annotations

import hashlib
import json
import os
import shutil
import struct
import unittest
import zlib
from unittest import mock

from gestor_modelos import componentes, generar, lotes, rutas
from gestor_modelos.pruebas import casos_deteccion as banco

FIXTURES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures")
MODELO = "ideogram_4.6_int8_convrot.safetensors"
PIEZAS = (("text_encoders", "qwen3vl_8b_int8_convrot.safetensors", "Comfy-Org/Qwen3-VL"), ("vae", "flux2-vae.safetensors", "Comfy-Org/flux2-dev"),
          ("loras", "qwen3vl_8b_ideogram_4.6_magic_prompt_lora_bf16.safetensors", "ideogram-ai/Ideogram-4.6-dev-Comfy"))
MAPA = {"comfyui": "v0", "plantillas_oficiales": "0", "flujos": [{"flujo": "image_ideogram_4_6_image_edit", "principales": [], "componentes": [
    {"nombre": n, "carpeta": c, "repo": r, "ruta": f"{c}/{n}", "rama": "main"} for c, n, r in PIEZAS]}]}


def png(ancho, alto):
    def trozo(tipo, datos):
        return struct.pack(">I", len(datos)) + tipo + datos + struct.pack(">I", zlib.crc32(tipo + datos))
    return (b"\x89PNG\r\n\x1a\n" + trozo(b"IHDR", struct.pack(">IIBBBBB", ancho, alto, 8, 0, 0, 0, 0))
            + trozo(b"IDAT", zlib.compress(b"\0" * (ancho + 1) * alto)) + trozo(b"IEND", b""))


class TestIdeogram46(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        for nombre, valor in (("mapa_en_cache", lambda: MAPA), ("detectar", lambda rs, **k: {r: {"clase": "X"} for r in rs})):
            p = mock.patch.object(componentes, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        self.addCleanup(self.vaciar)
        self.vaciar()

    @staticmethod
    def vaciar():
        for c in ("diffusion_models", "text_encoders", "vae", "loras"):
            shutil.rmtree(os.path.join(rutas.IMAGEN, c), ignore_errors=True)

    @staticmethod
    def escribir(ruta, datos=b"x"):
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(banco.pesos(ruta, datos) if ruta.endswith(".safetensors") else datos)
        return ruta

    def instalar(self):
        for c, n in (("diffusion_models", MODELO), *[(c, n) for c, n, _ in PIEZAS]):
            self.escribir(os.path.join(rutas.IMAGEN, c, n))

    def validar(self, plantilla, imagen=None, **parametros):
        entradas = []
        if imagen:
            ruta = self.escribir(os.path.join(rutas.GENERACIONES, "entradas", "ideogram.png"), png(*imagen))
            self.addCleanup(lambda: os.path.exists(ruta) and os.unlink(ruta))
            entradas = [{"rol": "imagen", "ruta": ruta}]
        p = generar.plantillas()[(plantilla, 1)]
        return generar.validar({"version_contrato": 1, "tipo": "imagen", "modo": p["modo"], "motor_id": "comfyui",
                                "plantilla": {"id": plantilla, "version": 1}, "prompt": "un cartel que diga «Abierto»",
                                "modelo": {"id": f"diffusion_models/{MODELO}", "sha256": hashlib.sha256(banco.pesos(MODELO)).hexdigest()},
                                "entradas": entradas, "parametros": parametros})[:2]

    def test_los_nodos_y_entradas_existen_en_comfyui(self):
        with open(os.path.join(FIXTURES, "object_info_comfyui_0493_ideogram.json"), encoding="utf-8") as f:
            info = json.load(f)
        self.assertEqual([x for x in generar.problemas_de_plantillas(info) if x.startswith("ideogram46")], [])

    def test_texto_a_imagen_redacta_con_la_lora_y_lee_sin_ella(self):
        self.instalar()
        receta, plantilla = self.validar("ideogram46-txt2img", ancho=1024, alto=768, seed=7)
        g = generar.grafo_comfyui(plantilla, receta, "p")
        self.assertEqual(g["4"]["inputs"]["lora_name"], PIEZAS[2][1])
        self.assertEqual((g["5"]["inputs"]["clip"], g["7"]["inputs"]["clip"]), (["4", 1], ["2", 0]))
        self.assertIs(g["6"]["inputs"]["switch"], True)
        apagado, _ = self.validar("ideogram46-txt2img", redactar=False)
        self.assertIs(generar.grafo_comfyui(plantilla, apagado, "p")["6"]["inputs"]["switch"], False)
        for malo in ({"redactar": "sí"}, {"redactar": 1}, {"ancho": 1000}):
            with self.assertRaises(generar.ErrorEntrada, msg=str(malo)):
                self.validar("ideogram46-txt2img", **malo)

    def test_editar_mide_la_imagen_y_no_deja_elegir_el_tamano(self):
        self.instalar()
        for lados, esperado in (((1184, 896), 1184 * 896 / 2 ** 20), ((896, 1184), 1184 * 896 / 2 ** 20),
                                ((64, 64), 0.25), ((4000, 3000), 2.25)):
            receta, plantilla = self.validar("ideogram46-edicion", imagen=lados)
            self.assertEqual(receta["parametros"]["megapixeles"], esperado, lados)
        g = generar.grafo_comfyui(plantilla, receta, "p", {"imagen": "t/imagen.png"})
        self.assertEqual(g["17"]["inputs"]["megapixels"], 2.25)
        # Lo que no cambia sale de la misma imagen que se edita: así se puede volver a editar el resultado.
        self.assertEqual((g["20"]["inputs"]["reference"], g["19"]["inputs"]["images.image0"]), (["17", 0], ["17", 0]))
        with self.assertRaises(generar.ErrorEntrada):
            self.validar("ideogram46-edicion", imagen=(64, 64), megapixeles=16.0)
        with self.assertRaises(generar.ErrorEntrada):
            self.validar("ideogram46-edicion")

    def test_editar_reserva_memoria_para_la_imagen_y_su_resultado(self):
        self.instalar()
        grande, chica = (generar.necesidad_bytes(self.validar("ideogram46-edicion", imagen=(l, l))[0]) for l in (1536, 512))
        self.assertEqual(round((grande - chica) / 1024 ** 3, 2), round(6 * 2 * (1536 ** 2 - 512 ** 2) / 1e6, 2))

    def test_descarga_conjunta_con_su_licencia(self):
        def pedir():
            return componentes.componentes({"version_contrato": 1, "lote": "plantilla:ideogram46-txt2img@v1"}, planificar=planificar)
        pedidos = []

        def planificar(entrada):
            pedidos.append(entrada)
            return {"estado": "listo", "plan_id": f"p{len(pedidos)}", "huella": "h", "archivos": [{"sha256": "d" * 64}],
                    "destino": {"bytes_necesarios": 5, "bytes_disponibles": 10_000}}
        r = pedir()
        self.assertEqual((r["estado"], r["titulo"], r["bytes"]), ("preparado", "Ideogram 4.6", 20))
        self.assertEqual([p["componente_comfyui"] for p in pedidos], ["diffusion_models", "text_encoders", "vae", "loras"])
        self.assertEqual({p.get("revision") for p in pedidos if "ideogram" in p["repo"]}, {"d93b2476272e07ca999f8931ed950b7d8691c2ac"})
        self.assertEqual([(c["uso_comercial"], c["acceso"]) for c in r["condiciones"]], [("no", True)])
        self.instalar()
        r = pedir()
        self.assertEqual((r["estado"], r["grupo_id"], len(pedidos)), ("completo", None, 4))
        self.assertEqual(r["condiciones"][0]["uso_comercial"], "no")   # instalado, la licencia sigue a la vista
        for lote in ("plantilla:sdxl-txt2img@v1", "plantilla:nada@v1", "plantilla:ideogram46-txt2img"):
            r = componentes.componentes({"version_contrato": 1, "lote": lote})
            self.assertEqual(r["error"]["codigo"], "entrada", lote)

    def test_el_inventario_publica_el_modelo_antes_de_tenerlo(self):
        plantillas = {p["id"]: p for p in generar.recursos_contrato()["plantillas"]}
        self.assertEqual(plantillas["ideogram46-edicion"]["modelo_oficial"]["licencia"]["uso_comercial"], "no")
        self.assertNotIn("repo", plantillas["sdxl-txt2img"]["modelo_oficial"])   # tiene nombre, pero no se ofrece
        self.instalar()
        recursos = {r["id"]: r for r in generar.recursos_contrato()["recursos"]}
        self.assertEqual(recursos[f"diffusion_models/{MODELO}"]["plantillas"], ["ideogram46-edicion@v1", "ideogram46-txt2img@v1"])
        self.assertEqual(recursos[f"loras/{PIEZAS[2][1]}"]["plantillas"], [])


if __name__ == "__main__":
    unittest.main()
