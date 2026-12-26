"""Pruebas de T4: perfil de hardware y estimador de ajuste. Sin red; el estado va a una carpeta temporal.

    python3.12 -m unittest gestor_modelos.pruebas.test_ajuste -v

El registro de calibración se prueba con datos sintéticos en un directorio temporal.
"""
from __future__ import annotations

import json
import os
import sys
import tempfile
import time
import unittest
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import ajuste, hardware, rutas  # noqa: E402

FIXTURES = os.path.join(os.path.dirname(__file__), "fixtures")


def fixture(nombre: str) -> dict:
    with open(os.path.join(FIXTURES, nombre), encoding="utf-8") as f:
        return json.load(f)


# El perfil de un M5 Max de 128 GiB, sin tocar la caché real.
PERFIL = {"chip": "Apple M5 Max", "ram_gib": 128.0, "gpu_nucleos": 40, "ancho_banda_gbs": 614.0,
          "techo_wired_gib": 104.0, "techo_wired_actual_gib": 85.3, "wired_reposo_gib": 6.0}


def kv_activar_detectado(cfg: dict) -> int:
    """Copia literal del cálculo de `activar_detectado` de `modelos-control` (líneas 706-712)."""
    tc = cfg.get("text_config") or cfg
    tipos = tc.get("layer_types") or []
    capas = sum(1 for x in tipos if "full" in x) if tipos else int(tc.get("num_hidden_layers") or 32)
    cabezas = int(tc.get("num_key_value_heads") or tc.get("num_attention_heads") or 8)
    dim = int(tc.get("head_dim") or (int(tc.get("hidden_size") or 4096) // int(tc.get("num_attention_heads") or 32)))
    return round(capas * 2 * cabezas * dim * 2 / 1024)


class PerfilHardware(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        parche = mock.patch.object(rutas, "ESTADO", self.tmp.name)
        parche.start()
        self.addCleanup(parche.stop)

    def test_ancho_de_banda_apple(self):
        for chip, gbs in (("Apple M5 Max", 614.0), ("Apple M5 Pro", 307.0), ("Apple M5", 153.6),
                          ("Apple M4 Max", 546.0), ("Apple M4 Ultra", 819.0), ("Apple M3 Ultra", 800.0),
                          ("Apple M2 Pro", 200.0), ("Apple M1", 68.0)):
            self.assertEqual(hardware.ancho_banda_gbs(chip), gbs, chip)
        self.assertIsNone(hardware.ancho_banda_gbs("Intel(R) Core(TM) i9"))
        self.assertIsNone(hardware.ancho_banda_gbs(None))

    def test_techos_de_la_guardia(self):
        self.assertEqual(hardware.techos(128.0), (104.0, 85.3))
        self.assertEqual(hardware.techos(24.0), (19.5, 16.0))   # el Mac donde se midieron

    def test_perfil_real_de_este_mac_y_cache(self):
        p = hardware.perfil()
        self.assertTrue(os.path.exists(rutas.estado("hardware.json")))
        for clave in ("chip", "ram_gib", "gpu_nucleos", "ancho_banda_gbs", "techo_wired_gib",
                      "techo_wired_actual_gib", "wired_reposo_gib", "macos"):
            self.assertIn(clave, p)
        self.assertEqual(p["techo_wired_gib"], round(p["ram_gib"] * 19.5 / 24, 1))
        self.assertEqual(p["techo_wired_actual_gib"], round(p["ram_gib"] * 16 / 24, 1))
        self.assertEqual(p["wired_reposo_gib"], 6.0)

    def test_cache_no_relanza_procesos_hasta_refrescar_o_caducar(self):
        hardware.perfil()
        with mock.patch.object(hardware, "_ejecutar", side_effect=AssertionError("no debe lanzar procesos")):
            hardware.perfil()                                           # vigente: sale de la caché
        with mock.patch.object(hardware, "_nucleos_gpu", return_value=7) as gpu:
            self.assertEqual(hardware.perfil(refrescar=True)["gpu_nucleos"], 7)
            self.assertEqual(gpu.call_count, 1)
        datos = hardware.perfil()
        datos["generado"] = time.time() - 25 * 3600                     # más de 24 h
        hardware.util.guardar_json(rutas.estado("hardware.json"), datos)
        with mock.patch.object(hardware, "_nucleos_gpu", return_value=9):
            self.assertEqual(hardware.perfil()["gpu_nucleos"], 9)

    def test_cambia_la_ram_y_se_rehace(self):
        hardware.perfil()
        with mock.patch.object(hardware, "_ram_gib", return_value=64.0):
            p = hardware.perfil()
        self.assertEqual((p["ram_gib"], p["techo_wired_gib"], p["techo_wired_actual_gib"]), (64.0, 52.0, 42.7))

    def test_system_profiler_falla_sin_bloquear(self):
        with mock.patch.object(hardware, "_nucleos_gpu", return_value=None):
            p = hardware.perfil(refrescar=True)
        self.assertIsNone(p["gpu_nucleos"])
        self.assertEqual(p["ancho_banda_gbs"], hardware.ancho_banda_gbs(p["chip"]))
        # El mismo chip conserva el dato anterior si system_profiler falla al rehacer.
        with mock.patch.object(hardware, "_nucleos_gpu", return_value=40):
            hardware.perfil(refrescar=True)
        with mock.patch.object(hardware, "_nucleos_gpu", return_value=None):
            self.assertEqual(hardware.perfil(refrescar=True)["gpu_nucleos"], 40)

    def test_nucleos_gpu_con_salida_invalida(self):
        for salida in ("", "no es json", '{"SPDisplaysDataType": []}', '{"SPDisplaysDataType": [{"_name": "x"}]}'):
            with mock.patch.object(hardware, "_salida_gpu", return_value=salida):
                self.assertIsNone(hardware._nucleos_gpu())
        with mock.patch.object(hardware, "_salida_gpu", return_value='{"SPDisplaysDataType": [{"sppci_cores": "40"}]}'):
            self.assertEqual(hardware._nucleos_gpu(), 40)

    def test_wired_reposo_guarda_el_menor_y_sobrevive_a_rehacer(self):
        self.assertEqual(hardware.perfil()["wired_reposo_gib"], 6.0)
        self.assertEqual(hardware.anotar_wired_reposo(8.2)["wired_reposo_gib"], 8.2)   # el primero sustituye al defecto
        self.assertEqual(hardware.anotar_wired_reposo(9.9)["wired_reposo_gib"], 8.2)
        self.assertEqual(hardware.anotar_wired_reposo(5.4)["wired_reposo_gib"], 5.4)
        self.assertEqual(hardware.anotar_wired_reposo(-1)["wired_reposo_gib"], 5.4)
        self.assertEqual(hardware.anotar_wired_reposo("basura")["wired_reposo_gib"], 5.4)
        self.assertEqual(hardware.perfil(refrescar=True)["wired_reposo_gib"], 5.4)


class KvPorToken(unittest.TestCase):
    def test_config_estandar_coincide_con_activar_detectado(self):
        llama = {"num_hidden_layers": 32, "hidden_size": 4096, "num_attention_heads": 32, "num_key_value_heads": 8}
        con_head_dim = {"text_config": {"num_hidden_layers": 40, "num_attention_heads": 16, "num_key_value_heads": 4,
                                        "head_dim": 128, "hidden_size": 2048}}
        sin_kv = {"num_hidden_layers": 24, "hidden_size": 2048, "num_attention_heads": 16}   # atención multi-cabeza
        for cfg in (llama, con_head_dim, sin_kv, fixture("qwen3.5-0.8b.json")):
            self.assertEqual(ajuste.kv_kib_por_token(cfg)[0], kv_activar_detectado(cfg), cfg)
        self.assertEqual(ajuste.kv_kib_por_token(llama)[0], 128.0)

    def test_hibrido_cuenta_solo_las_capas_de_atencion_completa(self):
        kv, fuente = ajuste.kv_kib_por_token(fixture("qwen3.5-0.8b.json"))
        self.assertEqual(kv, 12.0)    # 6 capas completas × 2 × 2 cabezas × 256 × 2 B
        self.assertIn("6 globales de 24", fuente)

    def test_intervalo_de_atencion_completa_sin_layer_types(self):
        cfg = {"num_hidden_layers": 48, "num_attention_heads": 16, "num_key_value_heads": 2, "head_dim": 128,
               "full_attention_interval": 4}
        self.assertEqual(ajuste.kv_kib_por_token(cfg)[0], 12 * 2 * 2 * 128 * 2 / 1024)

    def test_mla_y_ventana_en_hy4(self):
        kv, fuente = ajuste.kv_kib_por_token(fixture("hy4-flash.json"))
        self.assertEqual(kv, 12 * (512 + 64) * 2 / 1024)           # 13,5 KiB: 12 capas MLA, sin factor 2
        self.assertIn("MLA", fuente)
        # Con contexto, las 30 capas de ventana de 512 aportan algo, pero poco frente a los 13,5.
        con_ventana, _ = ajuste.kv_kib_por_token(fixture("hy4-flash.json"), contexto=262144)
        self.assertGreater(con_ventana, kv)
        self.assertLess(con_ventana, kv + 0.5)

    def test_hy4_nunca_da_cero_aunque_ningun_layer_type_diga_full(self):
        self.assertGreater(ajuste.kv_kib_por_token(fixture("hy4-flash.json"))[0], 0)

    def test_inkling_en_bucle_da_los_192_medidos(self):
        kv, fuente = ajuste.kv_kib_por_token(fixture("inkling-2-mini.json"))
        self.assertEqual(kv, 192.0)                                # 24 capas × 2 pasadas × 4 KiB (oMLX 0.8.2)
        self.assertIn("48 pasadas", fuente)
        self.assertEqual(kv_activar_detectado(fixture("inkling-2-mini.json")), 96)   # sin bucle sería la mitad

    def test_bits_de_la_kv(self):
        cfg = {"num_hidden_layers": 32, "hidden_size": 4096, "num_attention_heads": 32, "num_key_value_heads": 8}
        self.assertEqual(ajuste.kv_kib_por_token(cfg, bits=8)[0], 64.0)

    def test_sin_datos_no_finge_cero_silencioso(self):
        for cfg in ({}, {"num_hidden_layers": 12}, {"model_type": "whisper"}):
            kv, fuente = ajuste.kv_kib_por_token(cfg)
            self.assertEqual(kv, 0.0)
            self.assertTrue(fuente.startswith(ajuste.SIN_DATOS), cfg)

    def test_configuraciones_fixture_conservan_las_estimaciones_declaradas(self):
        """Los fixtures versionados conservan las comprobaciones sin leer la caché real."""
        fixtures = {"inkling-2-mini": "inkling-2-mini.json", "hy4-flash": "hy4-flash.json",
                    "qwen3.5-0.8b": "qwen3.5-0.8b.json"}
        for nombre, archivo in fixtures.items():
            cfg = fixture(archivo)
            frente = {"inkling-2-mini": 192.0, "hy4-flash": 13.5, "qwen3.5-0.8b": 12.0}[nombre]
            self.assertEqual(ajuste.kv_kib_por_token(cfg)[0], frente, nombre)


class MemoriaYContexto(unittest.TestCase):
    def test_criterio_1_inkling_262144(self):
        # 18,8 + 192 × 262144 / 1048576 (= 48) + 1,5 + 0,05 × 18,8 (= 0,94)
        self.assertAlmostEqual(ajuste.memoria_gib(18.8, 192, 262144), 69.24, places=6)
        self.assertLessEqual(6.0 + ajuste.memoria_gib(18.8, 192, 262144), PERFIL["techo_wired_gib"])
        self.assertEqual(ajuste.contexto_que_cabe(18.8, 192, 262144, PERFIL, 6.0), 262144)

    def test_inkling_con_1m_de_contexto_de_modelo_se_queda_en_256k(self):
        self.assertEqual(ajuste.contexto_que_cabe(18.8, 192, 1048576, PERFIL), 262144)
        self.assertGreater(6.0 + ajuste.memoria_gib(18.8, 192, 524288), 104.0)   # 512K: 117 GiB, no cabe

    def test_criterio_2_hy4_omlx_no_cabe_a_256k(self):
        mem = ajuste.memoria_gib(87.0, 25, 262144)
        self.assertAlmostEqual(mem, 87.0 + 6.25 + 1.5 + 4.35, places=6)
        self.assertGreater(6.0 + mem, 104.0)                       # 105,1 GiB: la guardia lo rechazaría
        self.assertEqual(ajuste.contexto_que_cabe(87.0, 25, 262144, PERFIL, 6.0), 131072)
        self.assertEqual(ajuste.contexto_que_cabe(87.0, 25, 1048576, PERFIL, 6.0), 131072)
        self.assertLessEqual(6.0 + ajuste.memoria_gib(87.0, 25, 131072), 104.0)   # 101,98 GiB

    def test_coherente_con_la_guardia_para_toda_la_escalera(self):
        """Lo que `contexto_que_cabe` da por bueno lo acepta `cabe_ahora` (la misma comparación que `motivo_no_cabe`),
        y el siguiente escalón lo rechaza."""
        for pesos, kv in ((18.8, 192), (87.0, 25), (51.0, 19), (7.4, 8), (78.9, 48)):
            ctx = ajuste.contexto_que_cabe(pesos, kv, 1048576, PERFIL, 6.0)
            self.assertIsNotNone(ctx, (pesos, kv))
            self.assertTrue(ajuste.cabe_ahora(ajuste.memoria_gib(pesos, kv, ctx), 6.0, PERFIL)[0], (pesos, kv))
            if ctx < 1048576:
                self.assertFalse(ajuste.cabe_ahora(ajuste.memoria_gib(pesos, kv, ctx * 2), 6.0, PERFIL)[0], (pesos, kv))

    def test_no_cabe_ni_con_el_minimo(self):
        self.assertIsNone(ajuste.contexto_que_cabe(120.0, 25, 1048576, PERFIL, 6.0))
        self.assertIsNone(ajuste.contexto_que_cabe(18.8, 192, 0, PERFIL))
        self.assertIsNone(ajuste.contexto_que_cabe(10.0, 8, 262144, PERFIL, 90.0))   # wired por encima del techo actual

    def test_modelo_de_menos_de_32k(self):
        self.assertEqual(ajuste.contexto_que_cabe(1.0, 8, 8192, PERFIL), 8192)
        self.assertIsNone(ajuste.contexto_que_cabe(150.0, 8, 8192, PERFIL))

    def test_wired_base_por_defecto_es_el_del_perfil(self):
        justo = {**PERFIL, "wired_reposo_gib": 40.0}
        self.assertEqual(ajuste.contexto_que_cabe(87.0, 25, 262144, justo), None)
        self.assertEqual(ajuste.contexto_que_cabe(55.0, 25, 262144, justo), 131072)

    def test_cabe_ahora_mensajes_de_la_guardia(self):
        self.assertEqual(ajuste.cabe_ahora(69.24, 6.0, PERFIL), (True, ""))
        cabe, motivo = ajuste.cabe_ahora(69.24, 90.0, PERFIL, ident="inkling-2-mini")
        self.assertFalse(cabe)
        self.assertIn("ya hay 90 GB de memoria ocupados", motivo)
        self.assertIn("el límite seguro es 85,3", motivo)
        self.assertIn("«inkling-2-mini»", motivo)
        self.assertIn("podría bloquearse", motivo)
        cabe, motivo = ajuste.cabe_ahora(99.1, 20.0, PERFIL)
        self.assertFalse(cabe)
        self.assertIn("necesita unos 99,1 GB", motivo)
        self.assertIn("llegaría a 119,1 GB", motivo)
        self.assertIn("límite seguro de 104", motivo)
        self.assertEqual(ajuste.cabe_ahora(10.0, 6.0, PERFIL, hay_exclusivo=True), (False, "hay un modelo exclusivo encendido"))
        cabe, motivo = ajuste.cabe_ahora(10.0, None, PERFIL)
        self.assertFalse(cabe)
        self.assertIn("no se puede medir la memoria", motivo)
        self.assertEqual(ajuste.cabe_ahora(0, 6.0, PERFIL), (True, ""))   # sin estimación solo manda el wired actual


class Parametros(unittest.TestCase):
    def test_criterio_4_inkling_activos_dentro_del_30_por_ciento(self):
        cfg = fixture("inkling-2-mini.json")
        for total in (26_400_000_000, None):
            activos = ajuste.parametros_activos(cfg, total)
            self.assertLess(abs(activos - 3.4e9) / 3.4e9, 0.30, (total, activos))
        # Con el total oficial queda en 3,47 B: total − 24 capas × 120 expertos inactivos × 3 × 2304 × 1152.
        self.assertEqual(ajuste.parametros_activos(cfg, 26_400_000_000), 26_400_000_000 - 24 * 120 * 3 * 2304 * 1152)

    def test_total_estimado_de_inkling_cerca_de_26_4b(self):
        self.assertLess(abs(ajuste.parametros_totales(fixture("inkling-2-mini.json")) - 26.4e9) / 26.4e9, 0.05)

    def test_denso_devuelve_el_total(self):
        self.assertEqual(ajuste.parametros_activos({"num_hidden_layers": 32, "hidden_size": 4096}, 8_000_000_000), 8_000_000_000)
        self.assertEqual(ajuste.parametros_activos(fixture("qwen3.5-0.8b.json"), 800_000_000), 800_000_000)
        self.assertIsNone(ajuste.parametros_activos({}, None))

    def test_capas_densas_y_compartidos_siempre_cuentan(self):
        base = {"num_hidden_layers": 10, "hidden_size": 100, "n_routed_experts": 8, "num_experts_per_tok": 2,
                "moe_intermediate_size": 50, "intermediate_size": 400, "vocab_size": 1000}
        cada = 3 * 100 * 50
        total = 10_000_000
        todas = ajuste.parametros_activos(base, total)
        self.assertEqual(todas, total - 10 * 6 * cada)
        con_densas = ajuste.parametros_activos({**base, "first_k_dense_replace": 2, "mlp_only_layers": [5]}, total)
        self.assertEqual(con_densas, total - 7 * 6 * cada)         # 10 − 2 − 1 capas MoE
        por_tipos = ajuste.parametros_activos({**base, "mlp_layer_types": ["dense"] + ["sparse"] * 9}, total)
        self.assertEqual(por_tipos, total - 9 * 6 * cada)

    def test_total_incoherente_no_da_cero(self):
        # Con 220 B, los expertos de 3 matrices de Hy4 sumarían 288 B: se reparte en proporción, sin salirse de 0..total.
        activos = ajuste.parametros_activos(fixture("hy4-flash.json"), 220_000_000_000)
        self.assertGreater(activos, 220e9 * 16 / 512)
        self.assertLess(activos, 220e9 * 0.2)


class BytesYVelocidad(unittest.TestCase):
    def test_tabla_de_llmfit(self):
        for nombre, bpp in (("Q4_K_M", 0.58), ("q8_0", 1.05), ("Q6_K", 0.80), ("BF16", 2.0), ("F16", 2.0), ("fp8", 1.0),
                            ("mlx-4bit", 0.55), ("mlx-8bit", 1.0), ("MXFP4", 0.55), ("nvfp4", 0.55), ("UD-Q4_K_XL", 0.58),
                            ("UD-Q2_K_XL", 0.37), ("UD-Q8_K_XL", 1.05), ("4bit", 0.55), ("IQ2_S", 0.31),
                            ("AWQ-4bit", 0.5), ("desconocida", 0.58)):
            self.assertEqual(ajuste.bytes_por_parametro(nombre), bpp, nombre)
        self.assertEqual(ajuste.bytes_por_parametro(None, 16), 2.0)
        self.assertEqual(ajuste.bytes_por_parametro(None, 4), 0.55)
        self.assertEqual(ajuste.bytes_por_parametro(None), 0.58)

    def test_tok_s_unidades(self):
        # 614 GB/s × 0,55 / (2,5 GiB = 2,684 GB) = 125,8 tok/s
        self.assertAlmostEqual(ajuste.tok_s(2.5, PERFIL), 614 * 0.55 / (2.5 * 1.073741824), places=6)
        self.assertAlmostEqual(ajuste.tok_s(2.5, PERFIL, 0.2), 614 * 0.2 / (2.5 * 1.073741824), places=6)
        self.assertIsNone(ajuste.tok_s(2.5, {**PERFIL, "ancho_banda_gbs": None}))
        self.assertIsNone(ajuste.tok_s(0, PERFIL))


class Calibracion(unittest.TestCase):
    """Calibración con un registro y un catálogo sintéticos escritos en una carpeta temporal."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        d = self.tmp.name
        os.makedirs(os.path.join(d, "inkling"))
        with open(os.path.join(d, "inkling", "config.json"), "w", encoding="utf-8") as f:
            json.dump(fixture("inkling-2-mini.json"), f)
        os.symlink(os.path.join(d, "inkling"), os.path.join(d, "enlace"))   # como el de mlx-serve en ~/.minimax/modelos-mlx
        self.pruebas = os.path.join(d, "pruebas.jsonl")
        self.catalogo_ruta = os.path.join(d, "catalogo.json")
        self.catalogo = {"inkling": {"pesos_gib": 18.8, "ruta": os.path.join(d, "inkling"), "motores": {
            "mtplx": {"pesos_gib": 18.8, "ruta": os.path.join(d, "inkling")},
            "mlx-serve": {"pesos_gib": 18.8, "ruta": os.path.join(d, "enlace")},
            "omlx": {"pesos_gib": 18.8, "ruta": os.path.join(d, "inkling")}}},
            "gguf": {"pesos_gib": 51.0, "ruta": os.path.join(d, "no-existe", "modelo.gguf"),
                     "motores": {"strata": {"pesos_gib": 51.0, "ruta": os.path.join(d, "no-existe", "x.json")}}}}

    def escribir(self, filas, catalogo=None):
        with open(self.pruebas, "w", encoding="utf-8") as f:
            for fila in filas:
                f.write((fila if isinstance(fila, str) else json.dumps(fila)) + "\n")
        with open(self.catalogo_ruta, "w", encoding="utf-8") as f:
            json.dump(catalogo or self.catalogo, f)

    def calibrar(self, ruta_pruebas=None, ruta_catalogo=None):
        return ajuste.calibracion_detalle(ruta_pruebas or self.pruebas, ruta_catalogo or self.catalogo_ruta, PERFIL)

    def test_sin_datos_es_vacio(self):
        self.assertEqual(self.calibrar(os.path.join(self.tmp.name, "nada.jsonl"))[0], {})
        self.escribir([])
        self.assertEqual(self.calibrar()[0], {})

    def test_eficiencia_por_motor_y_estimador_reproduce_lo_medido(self):
        self.escribir([
            {"motor": "mtplx", "modelo": "inkling", "estado": "ok", "tok_s": 54.8},
            {"motor": "mtplx", "modelo": "inkling", "estado": "ok", "tok_s": 55.1},
            {"motor": "mtplx", "modelo": "inkling", "estado": "aplazada"},
            {"motor": "mlx-serve", "modelo": "inkling", "estado": "ok", "tok_s": 73.9},
            {"motor": "omlx", "modelo": "inkling", "estado": "fallo", "tok_s": 99},
            "esto no es json",
        ])
        calibra, detalle = self.calibrar()
        self.assertEqual(sorted(calibra), ["mlx-serve", "mtplx"])
        cfg = fixture("inkling-2-mini.json")
        for motor, medido in (("mtplx", 55.1), ("mlx-serve", 73.9)):
            est = ajuste.evaluar(cfg, 18.8, 262144, motor, PERFIL, calibra, 26_400_000_000, kv_kib=192)["tok_s"]
            self.assertLess(abs(est - medido) / medido, 0.25, motor)
        self.assertEqual(len([f for f in detalle if f["motor"] == "mtplx"]), 1)   # una fila por pareja motor-modelo

    def test_descarta_pruebas_atipicas_y_recorta_la_mediana(self):
        self.escribir([
            {"motor": "omlx", "modelo": "inkling", "estado": "ok", "tok_s": 2.0},                 # tras un 507: no vale
            {"motor": "mtplx", "modelo": "inkling", "estado": "ok", "tok_s": 55.0},
            {"motor": "mlx-serve", "modelo": "inkling", "estado": "ok", "tok_s": 5000.0},         # imposible: recorta
        ], {**self.catalogo, "otro": {**self.catalogo["inkling"], "motores": {"omlx": {
            "pesos_gib": 17.5, "ruta": os.path.join(self.tmp.name, "inkling")}}}})
        with open(self.pruebas, "a", encoding="utf-8") as f:
            f.write(json.dumps({"motor": "omlx", "modelo": "otro", "estado": "ok", "tok_s": 40.6}) + "\n")
        calibra, detalle = self.calibrar()
        self.assertEqual(calibra["mlx-serve"], 1.5)
        self.assertEqual(calibra["omlx"], 0.15)                   # solo vale la de 40,6 tok/s (0,14 → recortada a 0,15)
        self.assertTrue(any(f.get("omitida", "").startswith("eficiencia") and f["tok_s_medido"] == 2.0 for f in detalle))

    def test_omite_lo_que_no_tiene_config_legible(self):
        self.escribir([{"motor": "strata", "modelo": "gguf", "estado": "ok", "tok_s": 58.2}])
        calibra, detalle = self.calibrar()
        self.assertEqual(calibra, {})
        self.assertIn("omitida", detalle[0])

    def test_tok_s_medido_estructurado_en_el_catalogo(self):
        cat = json.loads(json.dumps(self.catalogo))
        cat["inkling"]["motores"]["mtplx"]["tok_s_medido"] = 84
        self.escribir([{"motor": "mtplx", "modelo": "inkling", "estado": "ok", "tok_s": 55.1}], cat)
        calibra, _ = self.calibrar()
        est = ajuste.evaluar(fixture("inkling-2-mini.json"), 18.8, 262144, "mtplx", PERFIL, calibra, 26_400_000_000,
                             kv_kib=192)["tok_s"]
        self.assertLess(abs(est - 84) / 84, 0.25)

    def test_registro_sintetico_produce_eficiencias_acotadas(self):
        """La calibración acepta registros y catálogos aislados, sin leer estado del HOME."""
        self.escribir([{"motor": "mtplx", "modelo": "inkling", "estado": "ok", "tok_s": 55.1}])
        with mock.patch.object(hardware, "perfil", return_value={"ancho_banda_gbs": None}):
            calibra, _ = self.calibrar()
        self.assertIn("mtplx", calibra)
        for motor, eficiencia in calibra.items():
            self.assertTrue(0.15 <= eficiencia <= 1.5, (motor, eficiencia))


class Evaluar(unittest.TestCase):
    def test_inkling_mini_criterio_1(self):
        r = ajuste.evaluar(fixture("inkling-2-mini.json"), 18.8, 1048576, "mtplx", PERFIL, {"mtplx": 0.2},
                           total_params=26_400_000_000)
        self.assertEqual((r["contexto"], r["cabe"], r["kv_kib"]), (262144, True, 192.0))
        self.assertAlmostEqual(r["memoria_gib"], 69.24, places=2)
        self.assertTrue(r["tok_s"] > 0)
        self.assertLess(abs(r["activos"] - 3.4e9) / 3.4e9, 0.30)
        self.assertIn("cabe con 262144", r["motivo"])
        self.assertIsNone(r["falta"])

    def test_si_no_cabe_las_cifras_van_en_su_campo(self):
        r = ajuste.evaluar(fixture("inkling-2-mini.json"), 400.0, 1048576, "mtplx", PERFIL, kv_kib=192)
        self.assertFalse(r["cabe"])
        self.assertEqual(r["falta"], {"contexto": 8192, "necesita_gib": r["memoria_gib"], "tope_gib": 98.0},
                         "lo que hay para modelos, sin lo que ya usa el sistema")
        self.assertIsNone(ajuste.evaluar({}, 400.0, 1048576, "mtplx", PERFIL)["falta"], "sin el KV no se sabe si cabe")

    def test_el_kv_medido_manda_sobre_el_del_config(self):
        cfg = fixture("inkling-2-mini.json")
        con_config = ajuste.evaluar(cfg, 18.8, 1048576, "omlx", PERFIL)
        medio = ajuste.evaluar(cfg, 18.8, 1048576, "omlx", PERFIL, kv_kib=96)     # KV de la fórmula estándar sin bucle
        self.assertEqual(con_config["contexto"], 262144)
        self.assertEqual(medio["contexto"], 524288)                              # la guardia (192) no lo aceptaría
        self.assertEqual(medio["kv_kib"], 96)

    def test_hy4_oomlx_con_su_kv_declarado(self):
        r = ajuste.evaluar(fixture("hy4-flash.json"), 87.0, 262144, "omlx", PERFIL, kv_kib=25, wired_base=6.0)
        self.assertEqual((r["contexto"], r["cabe"]), (131072, True))
        self.assertAlmostEqual(r["memoria_gib"], 87.0 + 3.125 + 1.5 + 4.35, places=2)

    def test_no_cabe(self):
        r = ajuste.evaluar(fixture("hy4-flash.json"), 130.0, 262144, "omlx", PERFIL, kv_kib=25)
        self.assertEqual((r["contexto"], r["cabe"]), (None, False))
        self.assertIn("no cabe", r["motivo"])
        self.assertGreater(r["memoria_gib"], 130)

    def test_sin_config_no_adivina_el_kv_y_no_cabe(self):
        r = ajuste.evaluar(None, 51.0, 262144, "strata", PERFIL)
        self.assertFalse(r["cabe"])
        self.assertIn("no se puede calcular el KV", r["motivo"])
        con_kv = ajuste.evaluar(None, 51.0, 262144, "strata", PERFIL, kv_kib=19)
        self.assertTrue(con_kv["cabe"])
        self.assertIsNone(con_kv["activos"])
        self.assertIn("denso", con_kv["motivo"])

    def test_motor_sin_calibracion_usa_055(self):
        r = ajuste.evaluar(fixture("qwen3.5-0.8b.json"), 1.6, 262144, "desconocido", PERFIL, {"otro": 0.3})
        self.assertEqual(r["eficiencia"], 0.55)
        self.assertAlmostEqual(r["tok_s"], 614 * 0.55 / (1.6 * 1.073741824), delta=0.1)

    def test_sin_ancho_de_banda_no_hay_tok_s(self):
        r = ajuste.evaluar(fixture("qwen3.5-0.8b.json"), 1.6, 262144, "mlx", {**PERFIL, "ancho_banda_gbs": None})
        self.assertIsNone(r["tok_s"])
        self.assertTrue(r["cabe"])


if __name__ == "__main__":
    unittest.main()
