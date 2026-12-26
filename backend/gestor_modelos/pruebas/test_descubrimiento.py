"""Contratos: catálogo curado, destinos X seguros y radar por base."""
from __future__ import annotations

import os
import unittest
from unittest.mock import patch

from gestor_modelos import catalogo_motores, mantenimiento_app, novedades, recomendaciones, rutas


class DescubrimientoR407Tests(unittest.TestCase):
    def setUp(self):
        self.assertTrue(os.environ.get("GESTOR_PRUEBA"))
        self.assertTrue(rutas.aislado())

    def test_catalogo_declara_madurez_licencia_y_alerta_archivada(self):
        catalogo = catalogo_motores.listar([])
        diffkit = next(item for item in catalogo if item["id"] == "diffusionkit")

        self.assertEqual(catalogo_motores.VERSION_CATALOGO, 1)
        self.assertEqual(diffkit["madurez"], "Archivado")
        self.assertEqual(diffkit["licencia"], "MIT")
        self.assertTrue(diffkit["alerta_archivado"])
        self.assertEqual(next(item["licencia"] for item in catalogo if item["id"] == "ltx-2-mlx"), "MIT")
        self.assertEqual(next(item["licencia"] for item in catalogo if item["id"] == "parakeet-mlx"), "Apache-2.0")
        self.assertEqual(next(item["tipo"] for item in catalogo if item["id"] == "heartmula"), "motor")
        ltx_curada = next(item for item in catalogo if item["id"] == "ltx-2-mlx")
        self.assertEqual(ltx_curada["modalidades"], ["video", "audio_voz"])

    def test_descubrimiento_dinamico_no_inventa_licencia_y_deduplica_repo(self):
        novedades_cache = [{
            "nombre": "ltx-2-mlx", "repo": "dgrauet/ltx-2-mlx",
            "enlace": "https://github.com/dgrauet/ltx-2-mlx", "categoria": "motor_video",
            "modalidades": ["motor_video"], "resumen": "Adaptador de vídeo.",
        }, {
            "nombre": "nodo nuevo", "repo": "otra/ComfyUI-Nodo-Nuevo",
            "enlace": "https://github.com/otra/ComfyUI-Nodo-Nuevo", "categoria": "otro",
            "topics": ["comfyui", "custom-node"], "resumen": "Nodo de ComfyUI.",
        }]

        catalogo = catalogo_motores.listar(novedades_cache)
        ltx = [item for item in catalogo if item.get("repo") == "dgrauet/ltx-2-mlx"]
        nodo = next(item for item in catalogo if item.get("repo") == "otra/ComfyUI-Nodo-Nuevo")

        self.assertEqual(len(ltx), 1)
        self.assertEqual(ltx[0]["licencia"], "MIT")
        self.assertEqual(nodo["tipo"], "nodo")
        self.assertEqual(nodo["licencia"], "No verificada")
        self.assertEqual(nodo["madurez"], "En vigilancia")

    def test_catalogo_publica_modalidades_normalizadas_sin_claves_de_clasificador(self):
        fichas = catalogo_motores.listar([{
            "nombre": "motor nuevo", "repo": "otra/motor-nuevo",
            "enlace": "https://github.com/otra/motor-nuevo", "categoria": "motor_video",
            "modalidades": ["motor_video", "motor_audio", "video"], "resumen": "Motor nuevo.",
        }])
        ficha = next(item for item in fichas if item["repo"] == "otra/motor-nuevo")

        self.assertEqual(ficha["modalidades"], ["video", "audio_voz"])
        self.assertFalse(any(valor.startswith("motor_") for valor in ficha["modalidades"]))

    def test_x_usa_modalidad_declarada_y_no_confunde_tipo_modelo_con_modalidad(self):
        item = novedades._item_x(
            {"url": "https://x.com/autor/status/123", "text": "Nuevo modelo https://huggingface.co/org/modelo"},
            {"tipo": "modelo", "tema": "tema futuro", "modalidad": "texto", "consulta": "nuevo modelo"},
            1_798_000_000,
        )
        ambiguo = novedades._item_x(
            {"url": "https://x.com/autor/status/124", "text": "Motor nuevo"},
            {"tipo": "motor", "tema": "MLX", "consulta": "nuevo motor"}, 1_798_000_000,
        )

        self.assertEqual(item["modalidad"], "texto")
        self.assertIsNone(ambiguo["modalidad"])

    def test_fichas_x_accionables_quedan_en_el_tramo_visible(self):
        items = [{
            "tipo": "modelo", "nombre": "Tema sin destino", "enlace": f"https://x.com/a/status/{i}",
            "resumen": "Sin repositorio.", "fecha": f"2026-11-{i + 1:02d}T00:00:00+00:00",
        } for i in range(15)]
        items.extend({
            "tipo": "modelo", "nombre": "Qwen", "enlace": f"https://x.com/b/status/{i}",
            "resumen": f"Pesos: https://huggingface.co/org/modelo-{i}", "fecha": "2026-11-01T00:00:00+00:00",
        } for i in range(6))
        config = {"consultas": [], "archivo": "config", "valido": False}
        with patch.object(novedades.util, "leer_json", return_value={"estado": "ok", "items": items}), \
             patch.object(novedades, "consultas_x", return_value=config), \
             patch.object(novedades, "catalogo_motores_cache", return_value=[]):
            respuesta = novedades.novedades_x(ahora=1_798_000_000)

        visibles = respuesta["items"][:12]
        self.assertEqual(sum(item["destino"] is not None for item in visibles), 6)
        self.assertEqual(respuesta["destinos"]["con_ficha"], 6)
        self.assertTrue(all(item["modalidad"] == "texto" for item in visibles[:6]))

    def test_destino_x_solo_admite_fichas_conocidas_y_planificables(self):
        hf = novedades._destino_recurso("Modelo: https://huggingface.co/org/modelo, listo")
        cv = novedades._destino_recurso("https://civitai.com/models/12345?modelVersionId=678")
        externo = novedades._destino_recurso("https://sitio-malicioso.invalid/modelo")
        ruta_interna = novedades._destino_recurso("https://huggingface.co/org/modelo/resolve/main/weights.safetensors")

        self.assertEqual(hf["proveedor"], "hf")
        self.assertEqual(hf["identificador"], "org/modelo")
        self.assertEqual(cv["proveedor"], "civitai")
        self.assertEqual(cv["identificador"], "12345")
        self.assertEqual(cv["version"], "678")
        self.assertIsNone(externo)
        self.assertIsNone(ruta_interna)

    def test_item_x_conserva_destino_tipado_sin_incluir_urls_arbitrarias(self):
        item = novedades._item_x(
            {"url": "https://x.com/autor/status/123", "text": "Nuevo modelo https://huggingface.co/org/modelo"},
            {"tipo": "modelo", "tema": "modelo local", "consulta": "nuevo modelo"}, 1_798_000_000,
        )

        self.assertEqual(item["destino"]["proveedor"], "hf")
        self.assertNotIn("huggingface.co", item["resumen"])
        self.assertEqual(item["enlace"], "https://x.com/autor/status/123")

    def test_lectura_x_publica_catalogo_cacheado_sin_activar_recogida(self):
        fichas = catalogo_motores.listar([])
        config = {"consultas": [{"consulta": "modelo nuevo"}], "archivo": "privado", "valido": True}
        with patch.object(novedades.util, "leer_json", return_value={}), \
             patch.object(novedades, "consultas_x", return_value=config), \
             patch.object(novedades, "catalogo_motores_cache", return_value=fichas):
            respuesta = novedades.novedades_x(ahora=1_798_000_000)

        self.assertEqual(respuesta["catalogo_motores"], fichas)
        self.assertEqual(respuesta["catalogo_version"], catalogo_motores.VERSION_CATALOGO)
        self.assertFalse(respuesta["red"]["usa"])
        self.assertEqual(respuesta["red"]["peticiones_estimadas"], 0)

    def test_entrada_antigua_sin_destino_se_resuelve_al_leer_sin_escribir_la_cache(self):
        cache = {"estado": "ok", "items": [
            {"tipo": "motor", "nombre": "oMLX", "enlace": "https://x.com/i/status/1", "resumen": "Servidor local."},
            {"tipo": "modelo", "nombre": "Org", "enlace": "https://x.com/i/status/2",
             "resumen": "Pesos en https://huggingface.co/org/modelo-nuevo para probar."},
            {"tipo": "modelo", "nombre": "Otro", "enlace": "https://x.com/i/status/3",
             "resumen": "Prueba incoai/Inkling-2-Mini-DFlash2 y tokens/sec."},
            {"tipo": "modelo", "nombre": "Sin enlace", "enlace": "https://x.com/i/status/4", "resumen": "Nada."},
        ]}
        config = {"consultas": [{"consulta": "modelo nuevo"}], "archivo": "privado", "valido": True}
        with patch.object(novedades.util, "leer_json", return_value=cache), \
             patch.object(novedades.util, "guardar_json") as guardar, \
             patch.object(novedades, "consultas_x", return_value=config):
            respuesta = novedades.novedades_x(ahora=1_798_000_000)

        items = respuesta["items"]
        self.assertEqual(items[0]["destino"]["proveedor"], "github")
        self.assertEqual(items[0]["destino"]["identificador"], "jundot/omlx")
        self.assertEqual(items[1]["destino"]["proveedor"], "hf")
        self.assertIsNone(items[2]["destino"])
        self.assertEqual(items[2]["destino_motivo"], "repo_sin_verificar")
        self.assertEqual(items[3]["destino_motivo"], "enlace_no_guardado")
        self.assertEqual(respuesta["destinos"], {"total": 4, "con_ficha": 2,
                                                 "motivos": {"repo_sin_verificar": 1, "enlace_no_guardado": 1}})
        guardar.assert_not_called()

    def test_radar_loras_envia_solo_bases_instaladas_y_descarta_respuestas_fuera_de_filtro(self):
        llamadas = []

        def buscar(filtros):
            llamadas.append(filtros)
            return {"estado": "ok", "items": [
                {"id": "123", "nombre": "LoRA FLUX", "revision": "456",
                 "base_models": ["FLUX.1 D"], "descargas": 42, "permisos_civitai": {"allow_derivatives": True}},
                {"id": "789", "nombre": "LoRA ajena", "revision": "900",
                 "base_models": ["SDXL 1.0"], "descargas": 999},
            ]}

        radar = recomendaciones.radar_loras(["FLUX.1 D"], explorar_fn=buscar)

        self.assertEqual(llamadas[0]["filtros_civitai"]["types"], ["LORA"])
        self.assertEqual(llamadas[0]["filtros_civitai"]["base_models"], ["FLUX.1 D"])
        self.assertEqual([item["id"] for item in radar["items"]], ["123"])
        self.assertEqual(radar["bases_instaladas"], ["FLUX.1 D"])

    def test_radar_sin_bases_no_consulta_civitai(self):
        radar = recomendaciones.radar_loras([], explorar_fn=lambda _: self.fail("no debe consultar"))

        self.assertEqual(radar["estado"], "sin_bases")
        self.assertEqual(radar["items"], [])

    def test_declaracion_solo_anuncia_civitai_si_se_solicita_y_hay_bases(self):
        with patch.object(recomendaciones, "bases_lora_instaladas", side_effect=AssertionError("sin petición")):
            sin_peticion = mantenimiento_app._declaracion("refrescar_recomendaciones")
        self.assertNotIn("civitai", sin_peticion["red"].get("proveedores", []))

        with patch.object(recomendaciones, "bases_lora_instaladas", return_value=[]):
            sin_bases = mantenimiento_app._declaracion(
                "refrescar_recomendaciones", incluir_radar_loras=True
            )
        self.assertEqual(sin_bases["red"]["proveedores"], ["huggingface"])
        self.assertEqual(sin_bases["red"]["peticiones_estimadas"], 55)

        with patch.object(recomendaciones, "bases_lora_instaladas", return_value=["SDXL 1.0"]):
            con_bases = mantenimiento_app._declaracion(
                "refrescar_recomendaciones", incluir_radar_loras=True
            )
        self.assertEqual(con_bases["red"]["proveedores"], ["huggingface", "civitai"])
        self.assertEqual(con_bases["red"]["peticiones_estimadas"], 57)

    def test_refresco_con_radar_no_altera_benchmark_ni_su_contexto(self):
        with patch.object(recomendaciones, "bases_lora_instaladas", return_value=["SDXL 1.0"]):
            decl = mantenimiento_app._declaracion("benchmark", incluir_radar_loras=True)
        self.assertEqual(decl["red"], mantenimiento_app.DECLARACION["benchmark"]["red"])
        self.assertEqual(mantenimiento_app._opciones_benchmark({"contexto": 4096}), {"contexto": 4096})
        with self.assertRaises(ValueError):
            mantenimiento_app._opciones_benchmark({"contexto": 10})
