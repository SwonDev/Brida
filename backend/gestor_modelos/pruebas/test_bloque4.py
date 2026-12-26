"""Memoria dinámica, comparativas GGUF y espacio por volumen."""
from __future__ import annotations

import json
import os
import tempfile
import unittest
from types import SimpleNamespace
from unittest import mock

from gestor_modelos import (app_api, catalogo_magnitude, disco, espacio, gguf_locales, hf, memoria,
                            procesos, recomendaciones, rutas)
from gestor_modelos.pruebas import _parches_motores as parches_motores

PERFIL = {"ancho_banda_gbs": 614.0, "techo_wired_gib": 115.0, "wired_reposo_gib": 6.0}
G = 1024**3
NVME_PRUEBAS = rutas.NVME_PRUEBAS


class TestMargenDinamico(unittest.TestCase):
    def test_la_reserva_crece_con_la_presion(self):
        self.assertEqual([memoria.margen_sistema_gib(p) for p in (1, 2, 4, None, 3)],
                         [8.0, 12.0, 20.0, 8.0, 12.0])

    def test_un_mac_pequeno_reserva_la_misma_proporcion(self):
        self.assertEqual([memoria.margen_sistema_gib(1, ram) for ram in (16, 24, 40, 128)], [3.2, 4.8, 8.0, 8.0])

    def test_capacidad_publica_el_techo_ajustado(self):
        with mock.patch.object(memoria, "en_vivo", return_value={"total_gib": 128, "wired_gib": 20,
                                                                    "libre_gib": 108, "presion": 4,
                                                                    "modelos": {}}), \
                mock.patch.object(memoria, "_techos", return_value={"techo_gib": 104.0,
                                                                      "techo_actual_gib": 90.0,
                                                                      "wired_reposo_gib": 4.0}), \
                mock.patch.object(memoria, "reservas_generacion", return_value={m: None for m in memoria.MODALIDADES}), \
                mock.patch.object(memoria, "catalogo", return_value={}), \
                mock.patch.object(memoria, "_leer", return_value={}):
            r = memoria.capacidad()
        self.assertEqual(r["margen_memoria"], {"presion": 4, "sistema_gib": 20.0, "techo_seguro_gib": 84.0})
        self.assertEqual(r["memoria"]["reservas"]["sistema_gib"], 20.0)


class TestEspacio(unittest.TestCase):
    def test_comprueba_el_volumen_del_destino_y_conserva_el_margen(self):
        with tempfile.TemporaryDirectory(dir=NVME_PRUEBAS) as d, mock.patch.object(
                espacio.shutil, "disk_usage", return_value=SimpleNamespace(free=40 * G)) as uso:
            r = espacio.comprobar(os.path.join(d, "blob.gguf"), 10 * G)
        uso.assert_called_once()
        self.assertEqual(r["disponible_bytes"], 40 * G)
        self.assertEqual(r["necesario_bytes"], 31 * G)

    def test_falla_si_no_cabe_en_ese_volumen(self):
        with tempfile.TemporaryDirectory(dir=NVME_PRUEBAS) as d, mock.patch.object(
                espacio.shutil, "disk_usage", return_value=SimpleNamespace(free=1 * G)):
            with self.assertRaisesRegex(RuntimeError, "volumen de destino"):
                espacio.comprobar(d, 10 * G)


class TestComparativa(unittest.TestCase):
    def test_publica_peldanos_evaluados_sin_descargar(self):
        info = {"archivos": [
            {"ruta": "Q8_0/model-Q8_0.gguf", "tam": 60 * G},
            {"ruta": "Q4_K_M/model-Q4_K_M.gguf", "tam": 30 * G},
            {"ruta": "Q3_K_M/model-Q3_K_M.gguf", "tam": 22 * G},
        ]}
        plan = hf.elegir_archivos(info, "gguf", preferido="Q4_K_M/model-Q4_K_M.gguf")
        with mock.patch.object(disco, "carga_s", side_effect=lambda tam, *_: tam / G):
            filas = recomendaciones.comparar_cuantizaciones(info, plan, {}, 32768, "llamacpp",
                                                              PERFIL, {"llamacpp": 0.55})
        self.assertEqual({f["cuantizacion"] for f in filas}, {"Q8_0", "Q4_K_M", "Q3_K_M"})
        self.assertTrue(next(f for f in filas if f["cuantizacion"] == "Q4_K_M")["seleccionada"])
        self.assertTrue(all("tok_s_ref" in f and "carga_s" in f for f in filas))

    def test_calcular_usa_contexto_de_cabecera_antes_de_elegir(self):
        repo = "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF"
        info = {"repo": repo, "sha": "ed59f92082b1e93c0e96d60a8b11aab089b52f09", "archivos": [
            {"ruta": "Q2_0/Qwen3.8-Flash-Next-GSQ-RCO-Q2_0-00001-of-00002.gguf", "tam": 4 * G,
             "sha256": "1" * 64},
            {"ruta": "Q2_0/Qwen3.8-Flash-Next-GSQ-RCO-Q2_0-00002-of-00002.gguf", "tam": 2 * G,
             "sha256": "2" * 64},
        ], "config": {"num_hidden_layers": 4, "num_attention_heads": 4, "hidden_size": 256}, "gguf": None, "descargas": 1, "likes": 1, "licencia": "apache-2.0",
           "safetensors_total": 1_000_000_000}
        perfil = {**PERFIL, "chip": "fixture", "ram_gib": 128}
        elegidos = []

        def elegir(*args):
            elegidos.append(args[2])
            return ({"bytes": 4 * G, "cuantizacion": "Q2_0", "archivos": [info["archivos"][0]["ruta"]]}, "objetivo")

        evaluacion = {"cabe": True, "motivo": "cabe", "memoria_gib": 5.0, "tok_s": 12.0,
                      "tok_s_ref": 12.0, "profundidad_ref": 8192, "contexto": 8192, "activos": 1_000_000_000, "kv_kib": 1.0}
        with mock.patch.object(recomendaciones.hardware, "perfil", return_value=perfil), \
                mock.patch.object(procesos, "presion_memoria", return_value=4), \
                mock.patch.object(recomendaciones.ajuste, "calibracion", return_value={"llamacpp": 0.55}), \
                mock.patch.object(recomendaciones, "instalados", return_value=set()), \
                mock.patch.object(hf, "listar", return_value=[{"repo": repo, "gated": False}]), \
                mock.patch.object(hf, "info_modelo", return_value=info), \
                mock.patch.object(hf, "clasificar", return_value={"tipo": "chat", "formato": "gguf",
                                                                    "vision": False}), \
                parches_motores.parchear(recomendaciones.motores, "candidatos", return_value=[("llamacpp", "llama.cpp", True)]), \
                mock.patch("gestor_modelos.gguf_cabecera.leer", return_value={"estado": "verificada",
                                                                               "contexto_maximo": 8192}), \
                mock.patch.object(recomendaciones, "elegir_gguf", side_effect=elegir), \
                mock.patch.object(recomendaciones, "alternativa_menor", return_value=None), \
                mock.patch.object(recomendaciones, "comparar_cuantizaciones", return_value=[]), \
                mock.patch.object(recomendaciones.ajuste, "evaluar", return_value=evaluacion), \
                mock.patch.object(recomendaciones.disco, "leer", return_value={"lectura_gbs": 1.0}), \
                mock.patch.object(recomendaciones.disco, "carga_s", return_value=4.0), \
                mock.patch.object(recomendaciones.origen_modelo, "lo_que_tengo", return_value={}), \
                mock.patch.object(recomendaciones, "evaluaciones", return_value=None), \
                mock.patch.object(recomendaciones.util, "guardar_json"):
            r = recomendaciones.calcular(token="sin-uso")
        self.assertEqual(elegidos, [8192])
        self.assertEqual(r["margen_memoria"], {"presion": 4, "sistema_gib": 20.0, "techo_seguro_gib": 107.0},
                         "la lista dura horas: lo que cabe no sale de la presión de este momento")
        self.assertEqual(r["candidatos"][0]["gguf_cabecera"]["contexto_maximo"], 8192)
        self.assertEqual(r["candidatos"][0]["catalogo_magnitude_id"], "qwen3.8-flash-next")


class TestContrato(unittest.TestCase):
    def test_comandos_json_de_catalogo_y_descubrimiento(self):
        with mock.patch.object(gguf_locales, "explorar", return_value={"estado": "ok", "modelos": []}):
            r = app_api.despachar(["gguf-locales", "--json"])
        self.assertEqual((r["estado"], r["modelos"]), ("ok", []))
        catalogo = app_api.despachar(["catalogo-recomendados", "--json"])
        self.assertEqual(catalogo["estado"], "ok")
        self.assertTrue(catalogo["modelos"])
        self.assertEqual(app_api.despachar(["gguf-locales"]) ["error"]["codigo"], "orden")

    def test_preflight_magnitude_usa_solo_models_show(self):
        with mock.patch.object(catalogo_magnitude, "preflight", return_value={
                "version_contrato": 1, "estado": "pendiente", "modelo_id": "qwen3.8-flash-next",
                "repositorio": "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF",
                "cuantizaciones": [], "variante_elegida": None, "detalle": "servicio no disponible"}) as preflight:
            r = app_api.despachar(["magnitude-preflight", "qwen3.8-flash-next", "--json"])
        preflight.assert_called_once_with("qwen3.8-flash-next")
        self.assertEqual(r["estado"], "pendiente")
        self.assertEqual(app_api.despachar(["magnitude-preflight", "../arbitrario", "--json"]) 
                         ["error"]["codigo"], "orden")


class TestPreflightMagnitude(unittest.TestCase):
    def test_elige_solo_la_variante_fits_de_la_recomendacion_del_cli(self):
        salida = {
            "inspection": {"versions": [
                {"label": "Q2_0", "sizeBytes": 66_423_878_624, "recommended": True,
                 "assessment": {"_tag": "Fits", "memory": {"totalRequiredBytes": 82_000_000_000}}},
                {"label": "IQ3_S", "sizeBytes": 83_600_000_000, "recommended": False,
                 "assessment": {"_tag": "DoesNotFit", "memory": {"totalRequiredBytes": 100_000_000_000}}},
            ]}
        }
        with mock.patch.object(catalogo_magnitude.subprocess, "run", return_value=SimpleNamespace(
                returncode=0, stdout=json.dumps(salida), stderr="")) as ejecutar:
            r = catalogo_magnitude.preflight("qwen3.8-flash-next")
        self.assertEqual(r["estado"], "ok")
        self.assertEqual(r["variante_elegida"], "Q2_0")
        self.assertEqual([q["formato"] for q in r["cuantizaciones"]], ["Q2_0", "IQ3_S"])
        self.assertTrue(r["cuantizaciones"][0]["seleccionada"])
        self.assertFalse(r["cuantizaciones"][1]["cabe"])
        argv = ejecutar.call_args.args[0]
        self.assertEqual(argv[1:4], ["models", "show", "--json"])
        self.assertNotIn("serve", argv)
        self.assertNotIn("load", argv)
        self.assertNotIn("MAGNITUDE_API_KEY", ejecutar.call_args.kwargs["env"])

    def test_servicio_ausente_no_inicia_magnitude_ni_selecciona_variante(self):
        with mock.patch.object(catalogo_magnitude.subprocess, "run", return_value=SimpleNamespace(
                returncode=1, stdout="", stderr="no_service_running")) as ejecutar:
            r = catalogo_magnitude.preflight("qwen3.8-flash-next")
        self.assertEqual(r["estado"], "pendiente")
        self.assertIsNone(r["variante_elegida"])
        self.assertEqual(r["cuantizaciones"], [])
        self.assertEqual(ejecutar.call_args.args[0][1:4], ["models", "show", "--json"])
        self.assertNotIn("serve", ejecutar.call_args.args[0])
        self.assertNotIn("load", ejecutar.call_args.args[0])

    def test_no_elige_entre_dos_variantes_fits_ambiguas(self):
        salida = {"inspection": {"versions": [
            {"label": "Q2_0", "assessment": {"_tag": "Fits"}},
            {"label": "IQ3_S", "assessment": {"_tag": "Fits"}},
        ]}}
        with mock.patch.object(catalogo_magnitude.subprocess, "run", return_value=SimpleNamespace(
                returncode=0, stdout=json.dumps(salida), stderr="")):
            r = catalogo_magnitude.preflight("qwen3.8-flash-next")
        self.assertIsNone(r["variante_elegida"])
        self.assertFalse(any(q["seleccionada"] for q in r["cuantizaciones"]))


class TestCatalogo(unittest.TestCase):
    def test_modelos_tienen_commit_y_acelerador_tipado(self):
        qwen = catalogo_magnitude.modelo("qwen3.8-flash-next")
        self.assertEqual(qwen["commit"], "ed59f92082b1e93c0e96d60a8b11aab089b52f09")
        self.assertEqual([q["formato"] for q in qwen["cuantizaciones"]], ["Q2_0", "IQ3_S"])
        self.assertEqual(catalogo_magnitude.aceleradores("hy4-flash", "omlx")[0]["estado"], "activo")

    def test_modelo_retirado_exige_sustituto_soportado(self):
        modelo = catalogo_magnitude.modelo("qwen3.8-flash-next")
        sustituto = dict(modelo, id="qwen3.8-flash-next-v2", estado="supported", sustituto=None)
        retirado = dict(modelo, id="qwen3.8-flash-next-v1", estado="deprecated",
                         sustituto="qwen3.8-flash-next-v2")
        self.assertEqual(len(catalogo_magnitude.validar({"version": 1, "modelos": [retirado, sustituto]})["modelos"]), 2)
        retirado["sustituto"] = None
        with self.assertRaisesRegex(ValueError, "sustituto"):
            catalogo_magnitude.validar({"version": 1, "modelos": [retirado, sustituto]})

    def test_peldano_retirado_exige_sustituto(self):
        modelo = catalogo_magnitude.modelo("qwen3.8-flash-next")
        modelo["cuantizaciones"][0]["estado"] = "disabled"
        with self.assertRaisesRegex(ValueError, "peldaño"):
            catalogo_magnitude.validar({"version": 1, "modelos": [modelo]})

    def test_sustituto_de_peldano_debe_existir_y_tener_formato(self):
        modelo = catalogo_magnitude.modelo("qwen3.8-flash-next")
        modelo["cuantizaciones"] = [
            {"formato": "Q2_0", "estado": "deprecated", "sustituto": "Q4_K_M", "archivos": []},
            {"formato": "Q4_K_M", "estado": "supported", "archivos": []},
        ]
        self.assertEqual(len(catalogo_magnitude.validar({"version": 1, "modelos": [modelo]})["modelos"]), 1)
        modelo["cuantizaciones"][0]["sustituto"] = "Q5_K_M"
        with self.assertRaisesRegex(ValueError, "peldaño"):
            catalogo_magnitude.validar({"version": 1, "modelos": [modelo]})
        del modelo["cuantizaciones"][0]["formato"]
        with self.assertRaisesRegex(ValueError, "peldaño"):
            catalogo_magnitude.validar({"version": 1, "modelos": [modelo]})


if __name__ == "__main__":
    unittest.main()
