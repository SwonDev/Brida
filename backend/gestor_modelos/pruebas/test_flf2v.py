"""Contrato FLF2V (primer y último fotograma).

Pruebas focales, sin motores ni red: cargan las dos plantillas nuevas, validan peticiones
válidas y comprueban los rechazos tipados (fotograma ausente, tamaños distintos, fps fuera
de rango, fps del usuario, modelo sin FLF2V, parámetros incompatibles). También comprueban
que el grafo usa los nodos oficiales `MiniMaxH3ImageToVideo`/`WanFirstLastFrameToVideo` y que
`generar.grafo_comfyui` rellena `$imagen` e `$imagen_final`.
"""

from __future__ import annotations

import copy
import os
import struct
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import flf2v, generar, generar_validacion


def _jpeg_con_app(ancho=832, alto=480, segmentos=2, bytes_app=40000):
    """JPEG de cabecera: SOI + APP2 grandes + SOF0; no necesita ser decodificable."""
    app = b"\xff\xe2" + struct.pack(">H", bytes_app + 2) + b"x" * bytes_app
    sof = (b"\xff\xc0" + struct.pack(">H", 17) + b"\x08" + struct.pack(">HH", alto, ancho)
           + b"\x03" + b"\x01\x11\x00" + b"\x02\x11\x00" + b"\x03\x11\x00")
    return b"\xff\xd8" + app * segmentos + sof + b"\xff\xd9"


def _entradas(ancho=832, alto=480, final=True):
    e = [{"rol": "imagen", "ruta": "/x/inicio.png", "ancho": ancho, "alto": alto, "mime": "image/png"}]
    if final:
        e.append({"rol": "imagen_final", "ruta": "/x/fin.png", "ancho": ancho, "alto": alto, "mime": "image/png"})
    return e


class ContratoFLF2VTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.plantillas = generar.plantillas()
        cls.h3 = cls.plantillas[("h3-fl2va", 1)]
        cls.wan = cls.plantillas[("wan22-14b-flf2v", 1)]
        cls.modelo_h3 = {"familia": "h3", "id": "diffusion_models/minimax_h3_fl2va_pruned_int8_convrot.safetensors"}
        cls.modelo_wan = {"familia": "wan22_i2v_alto", "id": "wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors"}

    def test_las_dos_plantillas_cargan_y_declaran_el_contrato(self):
        self.assertEqual(generar.TIPOS_ETAPA["video"], ("txt2vid", "img2vid", "flf2vid"))
        self.assertIn("imagen_final", generar.ROLES_ENTRADA)
        for plantilla, fps in ((self.h3, 24.0), (self.wan, 16.0)):
            self.assertEqual(plantilla["modo"], "flf2vid")
            self.assertEqual(plantilla["entradas_requeridas"], ["imagen", "imagen_final"])
            self.assertEqual(generar.fps_de_plantilla(plantilla), fps)

    def test_h3_valido_toma_fps_y_parametros_de_la_plantilla(self):
        contrato = flf2v.validar(
            {"parametros": {"ancho": 832, "alto": 480, "fotogramas": 124, "pasos": 8}},
            self.h3,
            _entradas(),
            self.modelo_h3,
        )
        self.assertEqual((contrato.fps, contrato.ancho, contrato.alto, contrato.fotogramas), (24.0, 832, 480, 124))
        self.assertEqual((contrato.inicial.rol, contrato.final.rol), ("imagen", "imagen_final"))

    def test_wan_valido_toma_fps_y_parametros_de_la_plantilla(self):
        contrato = flf2v.validar(
            {"parametros": {"ancho": 832, "alto": 480, "fotogramas": 81, "pasos": 20, "pasos_alto": 10, "guia": 4.0}},
            self.wan,
            _entradas(),
            self.modelo_wan,
        )
        self.assertEqual((contrato.fps, contrato.ancho, contrato.alto, contrato.fotogramas), (16.0, 832, 480, 81))

    def test_falta_el_fotograma_final(self):
        with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
            flf2v.validar({"parametros": {}}, self.h3, _entradas(final=False), self.modelo_h3)
        self.assertEqual(ctx.exception.codigo, "entrada")
        self.assertIn("imagen_final", ctx.exception.mensaje)

    def test_falta_el_fotograma_inicial(self):
        with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
            flf2v.validar({"parametros": {}}, self.h3, [_entradas()[1]], self.modelo_h3)
        self.assertEqual(ctx.exception.codigo, "entrada")
        self.assertIn("imagen", ctx.exception.mensaje)

    def test_tamanos_distintos(self):
        entradas = _entradas()
        entradas[1]["ancho"] = 640
        with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
            flf2v.validar({"parametros": {}}, self.h3, entradas, self.modelo_h3)
        self.assertEqual(ctx.exception.codigo, "entrada")
        self.assertIn("medir lo mismo", ctx.exception.mensaje)

    def test_fps_fuera_de_rango(self):
        for valor in (0, 999):
            plantilla = copy.deepcopy(self.h3)
            plantilla["fps"] = valor
            with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
                flf2v.validar({"parametros": {}}, plantilla, _entradas(), self.modelo_h3)
            self.assertEqual(ctx.exception.codigo, "plantilla", valor)

    def test_fps_del_usuario_se_rechaza(self):
        with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
            flf2v.validar({"parametros": {"fps": 24}}, self.h3, _entradas(), self.modelo_h3)
        self.assertEqual(ctx.exception.codigo, "entrada")
        self.assertIn("plantilla", ctx.exception.mensaje)

    def test_fps_de_create_video_tiene_que_coincidir(self):
        plantilla = copy.deepcopy(self.h3)
        plantilla["grafo"]["13"]["inputs"]["fps"] = 25.0
        with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
            flf2v.validar({"parametros": {}}, plantilla, _entradas(), self.modelo_h3)
        self.assertEqual(ctx.exception.codigo, "plantilla")

    def test_modelo_sin_soporte_flf2v(self):
        with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
            flf2v.validar(
                {"parametros": {}}, self.h3, _entradas(), {"familia": "h3", "id": "minimax_h3_t2v_pruned.safetensors"}
            )
        self.assertEqual(ctx.exception.codigo, "modelo")
        with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
            flf2v.validar({"parametros": {}}, self.wan, _entradas(), {"familia": "flux", "id": "flux-dev.safetensors"})
        self.assertEqual(ctx.exception.codigo, "modelo")

    def test_pasos_alto_no_menor_que_pasos(self):
        with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
            flf2v.validar({"parametros": {"pasos": 20, "pasos_alto": 20}}, self.wan, _entradas(), self.modelo_wan)
        self.assertEqual(ctx.exception.codigo, "entrada")

    def test_parametros_incompatibles_con_la_plantilla(self):
        with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
            flf2v.validar({"parametros": {"ancho": 830}}, self.wan, _entradas(), self.modelo_wan)
        self.assertEqual(ctx.exception.codigo, "entrada")
        with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
            flf2v.validar({"parametros": {"fotogramas": 125}}, self.h3, _entradas(), self.modelo_h3)
        self.assertEqual(ctx.exception.codigo, "entrada")

    def test_entrada_que_no_es_imagen(self):
        entradas = _entradas()
        entradas[0]["mime"] = "video/mp4"
        with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
            flf2v.validar({"parametros": {}}, self.h3, entradas, self.modelo_h3)
        self.assertEqual(ctx.exception.codigo, "entrada")

    def test_rol_repetido(self):
        entradas = _entradas()
        entradas[1]["rol"] = "imagen"
        with self.assertRaises(flf2v.ErrorFLF2V) as ctx:
            flf2v.validar({"parametros": {}}, self.h3, entradas, self.modelo_h3)
        self.assertEqual(ctx.exception.codigo, "entrada")

    def test_dimensiones_desde_la_cabecera_png(self):
        with tempfile.TemporaryDirectory() as tmp:
            ruta = os.path.join(tmp, "fotograma.png")
            cabecera = (
                b"\x89PNG\r\n\x1a\n"
                + struct.pack(">I", 13)
                + b"IHDR"
                + struct.pack(">II", 2, 3)
                + b"\x08\x02\x00\x00\x00"
            )
            with open(ruta, "wb") as f:
                f.write(cabecera)
            self.assertEqual(flf2v.dimensiones(ruta), (2, 3))
            entradas = [
                {"rol": "imagen", "ruta": ruta, "mime": "image/png"},
                {"rol": "imagen_final", "ruta": ruta, "mime": "image/png"},
            ]
            contrato = flf2v.validar(
                {"parametros": {"ancho": 832, "alto": 480, "fotogramas": 124, "pasos": 8}},
                self.h3,
                entradas,
                self.modelo_h3,
            )
            self.assertEqual((contrato.inicial.ancho, contrato.inicial.alto), (2, 3))

    def test_lector_unico_y_jpeg_con_app_grande(self):
        from gestor_modelos import artefactos_busqueda, util
        with tempfile.TemporaryDirectory() as tmp:
            ruta = os.path.join(tmp, "grande.jpg")
            with open(ruta, "wb") as f:
                f.write(_jpeg_con_app())
            self.assertEqual(flf2v.dimensiones(ruta), (832, 480))
            self.assertEqual(util.dimensiones_imagen(ruta), (832, 480))
            self.assertEqual(artefactos_busqueda._dimensiones_imagen(ruta), (832, 480))
            self.assertEqual(generar.dimensiones_png(ruta), "832x480")

    def test_el_modo_distinto_no_entra_en_el_contrato(self):
        self.assertIsNone(flf2v.validar({}, self.plantillas[("h3-i2v", 1)], _entradas(), self.modelo_h3))

    def test_grafo_h3_usa_first_y_last_frame(self):
        nodo = next(n for n in self.h3["grafo"].values() if n.get("class_type") == "MiniMaxH3ImageToVideo")
        self.assertEqual(nodo["inputs"]["first_frame"], ["15", 0])
        self.assertEqual(nodo["inputs"]["last_frame"], ["16", 0])
        self.assertEqual(self.h3["grafo"]["16"]["inputs"]["image"], "$imagen_final")

    def test_grafo_wan_usa_start_y_end_image(self):
        nodo = next(n for n in self.wan["grafo"].values() if n.get("class_type") == "WanFirstLastFrameToVideo")
        self.assertEqual((nodo["inputs"]["start_image"], nodo["inputs"]["end_image"]), (["15", 0], ["16", 0]))
        self.assertEqual(self.wan["grafo"]["16"]["inputs"]["image"], "$imagen_final")

    def test_grafo_comfyui_rellena_los_dos_nombres(self):
        receta = {
            "prompt": "un paseo",
            "negativo": "",
            "parametros": {
                "ancho": 832,
                "alto": 480,
                "fotogramas": 81,
                "pasos": 20,
                "pasos_alto": 10,
                "guia": 4.0,
                "seed": 1,
            },
            "modelo": {"id": "wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors"},
            "componentes": {
                "modelo_bajo": {"id": "wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors"},
                "codificador": {"id": "umt5_xxl_fp8_e4m3fn_scaled.safetensors"},
                "vae": {"id": "wan_2.1_vae.safetensors"},
            },
            "loras": [],
        }
        g = generar.grafo_comfyui(
            self.wan, receta, "video/job", {"imagen": "job/imagen.png", "imagen_final": "job/imagen_final.png"}
        )
        nodo = next(n for n in g.values() if n.get("class_type") == "WanFirstLastFrameToVideo")
        self.assertEqual(
            (g["15"]["inputs"]["image"], g["16"]["inputs"]["image"]), ("job/imagen.png", "job/imagen_final.png")
        )
        self.assertEqual((nodo["inputs"]["width"], nodo["inputs"]["height"], nodo["inputs"]["length"]), (832, 480, 81))
        self.assertEqual(g["13"]["inputs"]["fps"], 16.0)


from gestor_modelos.pruebas.test_generar import Base as _BaseGenerar


class IntegracionConGenerar(_BaseGenerar):
    """La vía real: `generar.validar` acepta FLF2V y el contrato rechaza antes de congelar la receta."""

    def setUp(self):
        super().setUp()
        self.dit = self.modelo("diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors",
                               sha="1" * 64, nombre="H3 fl2va")
        self.te = self.modelo("text_encoders/huggingface/qwen3vl_32b_minimax_h3_int8_convrot.safetensors", sha="2" * 64)
        self.vv = self.modelo("vae/huggingface/minimax_h3_video_vae_fp16.safetensors", sha="3" * 64)
        self.va = self.modelo("vae/huggingface/minimax_h3_audio_vae_fp32.safetensors", sha="4" * 64)

    def _escribir_png(self, ruta, ancho=2, alto=3):
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(b"\x89PNG\r\n\x1a\n" + struct.pack(">I", 13) + b"IHDR" + struct.pack(">II", ancho, alto)
                    + b"\x08\x02\x00\x00\x00")
        return ruta

    def _png(self, nombre, ancho=2, alto=3):
        return self._escribir_png(os.path.join(self.rutas.GENERACIONES, "entradas", nombre), ancho, alto)

    def _datos(self, **cambios):
        inicio = self._png("inicio.png")
        final = self._png("fin.png")
        d = self.datos(
            tipo="video", modo="flf2vid", plantilla={"id": "h3-fl2va", "version": 1},
            modelo={"id": self.dit, "sha256": "1" * 64},
            parametros={"ancho": 832, "alto": 480, "fotogramas": 124, "pasos": 8, "seed": 3},
            entradas=[{"rol": "imagen", "ruta": inicio}, {"rol": "imagen_final", "ruta": final}],
        )
        d.update(cambios)
        return d

    def test_generar_validar_acepta_flf2v_y_congela_las_dos_entradas(self):
        receta, plantilla, _ = self.g.validar(self._datos())
        self.assertEqual((receta["modo"], plantilla["id"]), ("flf2vid", "h3-fl2va"))
        self.assertEqual([e["rol"] for e in receta["entradas"]], ["imagen", "imagen_final"])
        self.assertEqual(receta["parametros"]["fotogramas"], 124)

    def test_generar_validar_rechaza_tamanos_distintos(self):
        datos = self._datos()
        self._png("fin.png", alto=4)   # el mismo archivo que ya referencian las entradas, con otra altura
        with self.assertRaises(self.g.ErrorEntrada) as ctx:
            self.g.validar(datos)
        self.assertEqual(ctx.exception.codigo, "entrada")

    def test_generar_validar_rechaza_ruta_fuera_de_generaciones(self):
        fuera = self._escribir_png(os.path.join(self.raiz, "fuera.png"))
        datos = self._datos(entradas=[{"rol": "imagen", "ruta": fuera},
                                      {"rol": "imagen_final", "ruta": self._png("fin.png")}])
        with self.assertRaises(self.g.ErrorEntrada) as ctx:
            self.g.validar(datos)
        self.assertEqual(ctx.exception.codigo, "entrada")

    def test_generar_validar_rechaza_enlace_simbolico(self):
        real = self._png("real.png")
        enlace = os.path.join(self.rutas.GENERACIONES, "entradas", "enlace.png")
        if os.path.lexists(enlace):
            os.unlink(enlace)
        os.symlink(real, enlace)
        datos = self._datos(entradas=[{"rol": "imagen", "ruta": enlace},
                                      {"rol": "imagen_final", "ruta": self._png("fin.png")}])
        with self.assertRaises(self.g.ErrorEntrada) as ctx:
            self.g.validar(datos)
        self.assertEqual(ctx.exception.codigo, "entrada")

    def test_generar_validar_rechaza_archivo_que_no_es_imagen(self):
        ruta = os.path.join(self.rutas.GENERACIONES, "entradas", "texto.png")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(b"no es una imagen")
        datos = self._datos(entradas=[{"rol": "imagen", "ruta": ruta},
                                      {"rol": "imagen_final", "ruta": self._png("fin.png")}])
        with self.assertRaises(self.g.ErrorEntrada) as ctx:
            self.g.validar(datos)
        self.assertEqual(ctx.exception.codigo, "entrada")

    def test_generar_validar_rechaza_fps_del_usuario(self):
        datos = self._datos(parametros={"ancho": 832, "alto": 480, "fotogramas": 124,
                                        "pasos": 8, "seed": 3, "fps": 24})
        with self.assertRaises(self.g.ErrorEntrada) as ctx:
            self.g.validar(datos)
        self.assertEqual(ctx.exception.codigo, "entrada")

    def test_generar_validar_acepta_jpeg_con_app_grande(self):
        inicio = os.path.join(self.rutas.GENERACIONES, "entradas", "grande-inicio.jpg")
        final = os.path.join(self.rutas.GENERACIONES, "entradas", "grande-fin.jpg")
        for ruta in (inicio, final):
            os.makedirs(os.path.dirname(ruta), exist_ok=True)
            with open(ruta, "wb") as f:
                f.write(_jpeg_con_app())
        receta, _, _ = self.g.validar(self._datos(entradas=[
            {"rol": "imagen", "ruta": inicio}, {"rol": "imagen_final", "ruta": final}]))
        self.assertEqual([e["rol"] for e in receta["entradas"]], ["imagen", "imagen_final"])

    def test_generar_validar_acepta_wan_flf2v(self):
        alto = self.modelo("diffusion_models/huggingface/wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors",
                           base="Wan Video 2.2 I2V-A14B", sha="6" * 64)
        self.modelo("diffusion_models/huggingface/wan2.2_i2v_low_noise_14B_fp8_scaled.safetensors",
                    base="Wan Video 2.2 I2V-A14B", sha="7" * 64)
        self.modelo("text_encoders/huggingface/umt5_xxl_fp8_e4m3fn_scaled.safetensors", base="Wan", sha="8" * 64)
        self.modelo("vae/huggingface/wan_2.1_vae.safetensors", base="Wan", sha="9" * 64)
        datos = self.datos(
            tipo="video", modo="flf2vid", plantilla={"id": "wan22-14b-flf2v", "version": 1},
            modelo={"id": alto, "sha256": "6" * 64},
            parametros={"ancho": 832, "alto": 480, "fotogramas": 81, "pasos": 20,
                        "pasos_alto": 10, "guia": 4.0, "seed": 3},
            entradas=[{"rol": "imagen", "ruta": self._png("winicio.png")},
                      {"rol": "imagen_final", "ruta": self._png("wfin.png")}])
        receta, plantilla, _ = self.g.validar(datos)
        self.assertEqual((receta["modo"], plantilla["id"]), ("flf2vid", "wan22-14b-flf2v"))

    def test_generar_validar_valida_los_fotogramas_antes_de_tocar_el_modelo(self):
        datos = self._datos()
        self._png("fin.png", alto=4)
        with mock.patch.object(generar_validacion, "_enlazar_cache", side_effect=AssertionError("enlace antes de tiempo")), \
             mock.patch.object(generar_validacion, "_sha_cacheado", side_effect=AssertionError("sha antes de tiempo")):
            with self.assertRaises(self.g.ErrorEntrada) as ctx:
                self.g.validar(datos)
        self.assertEqual(ctx.exception.codigo, "entrada")

    def test_generar_validar_valida_la_variante_antes_de_enlazar(self):
        otro = self.modelo("diffusion_models/huggingface/minimax_h3_t2v_pruned.safetensors", sha="5" * 64)
        with mock.patch.object(generar_validacion, "_enlazar_cache", side_effect=AssertionError("enlace antes de tiempo")), \
             mock.patch.object(generar_validacion, "_sha_cacheado", side_effect=AssertionError("sha antes de tiempo")):
            with self.assertRaises(self.g.ErrorEntrada) as ctx:
                self.g.validar(self._datos(modelo={"id": otro, "sha256": "5" * 64}))
        self.assertEqual(ctx.exception.codigo, "modelo")

    def test_generar_validar_rechaza_modelo_sin_fl2va(self):
        otro = self.modelo("diffusion_models/huggingface/minimax_h3_t2v_pruned.safetensors", sha="5" * 64)
        with self.assertRaises(self.g.ErrorEntrada) as ctx:
            self.g.validar(self._datos(modelo={"id": otro, "sha256": "5" * 64}))
        self.assertEqual(ctx.exception.codigo, "modelo")


if __name__ == "__main__":
    unittest.main()
