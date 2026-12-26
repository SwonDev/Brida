# portabilidad: fixture sintético — tamaños de memoria de varios Mac y rutas inventadas de programas
"""La memoria para modelos es una sola cuenta, con el tope real de cada Mac, y cuenta también lo que no abrió Brida."""
from __future__ import annotations

import unittest
from unittest import mock

from gestor_modelos import convivencia, hardware, idioma, memoria, perfil_rendimiento, programas_ajenos, recomendaciones
from gestor_modelos.servidor import contexto

PERFILES = ("economico", "equilibrado", "maximo")
# (RAM, tope de la gráfica que da Metal, lo que macOS tiene fijado sin modelos)
MACS = {16: (11.8, 3.0), 24: (17.7, 3.0), 32: (24.0, 3.2), 64: (53.8, 3.2), 128: (107.5, 3.2)}
QWEN = GLIMMER = 36.0
MISTRAL = 53.92


def en_un_mac(ram, tope=None, reposo=None):
    datos = {"ram_gib": float(ram), "tope_gpu_gib": tope or MACS[ram][0], "wired_reposo_gib": reposo or MACS[ram][1]}
    return mock.patch.object(hardware, "perfil", lambda *_a, **_k: datos)


class Presupuesto(unittest.TestCase):
    def test_en_ningun_mac_se_promete_mas_de_lo_que_admite_su_grafica_ni_la_guardia(self):
        for ram, (tope, reposo) in MACS.items():
            with self.subTest(ram=ram), en_un_mac(ram):
                techo, _ = hardware.techos(ram, tope, reposo)
                for perfil in PERFILES:
                    para_modelos = memoria.presupuesto_gib(ram, perfil)
                    self.assertGreater(para_modelos, 0)
                    self.assertLess(para_modelos, tope)
                    self.assertLessEqual(para_modelos + reposo, techo)

    def test_los_tres_perfiles_son_distintos_en_todos_los_mac(self):
        for ram in MACS:
            with self.subTest(ram=ram), en_un_mac(ram):
                economico, equilibrado, maximo = (round(memoria.presupuesto_gib(ram, p)) for p in PERFILES)
                self.assertLess(economico, equilibrado)
                self.assertLess(equilibrado, maximo)

    def test_en_128_gb_caben_dos_modelos_grandes_y_no_los_tres(self):
        with en_un_mac(128):
            para_modelos = memoria.presupuesto_gib(128, "equilibrado")
        for pareja in ((QWEN, GLIMMER), (MISTRAL, QWEN), (MISTRAL, GLIMMER)):
            self.assertLessEqual(sum(pareja), para_modelos)
        self.assertGreater(QWEN + GLIMMER + MISTRAL, para_modelos)

    def test_manda_la_grafica_si_admite_menos(self):
        with en_un_mac(128, tope=60.0):
            self.assertEqual(memoria.presupuesto_gib(128, "equilibrado"), 60.0 - 8.0)

    def test_cabe_quiere_decir_lo_mismo_en_el_catalogo_y_en_rendimiento(self):
        from gestor_modelos import encaje
        for ram, (tope, reposo) in MACS.items():
            with self.subTest(ram=ram), en_un_mac(ram):
                techo, previo = hardware.techos(ram, tope, reposo)
                medido = {**hardware.perfil(), "techo_wired_gib": techo, "techo_wired_actual_gib": previo}
                with mock.patch.object(hardware, "perfil", lambda: medido):
                    self.assertAlmostEqual(encaje.tope_gib(memoria.perfil_para_modelos()), memoria.presupuesto_gib(ram))

    def test_el_limite_que_se_pone_a_mano_en_la_grafica_vale_sin_rehacer_el_perfil(self):
        with (mock.patch.dict("os.environ"), mock.patch.object(hardware.procesos, "sysctl_u64", lambda _n: 61440)):
            hardware.os.environ.pop(hardware.GPU_FIJA, None)
            self.assertEqual(hardware.tope_gpu_gib({"tope_gpu_gib": 107.5}), 60.0)

    def test_el_perfil_la_app_y_el_contexto_automatico_dan_la_misma_cifra(self):
        with en_un_mac(64), mock.patch.object(programas_ajenos, "ahora", lambda: []):
            esperado = round(memoria.presupuesto_gib(64), 1)
            informe = perfil_rendimiento.informe(ram_gib=64.0, catalogo={}, overrides={}, medida=lambda *_a: None)
            activo = next(p for p in informe["perfiles"] if p["id"] == informe["activo"])
            self.assertEqual(activo["presupuesto_gib"], esperado)
            self.assertEqual(informe["convivencia"]["presupuesto_gib"], esperado)
            spec = {"pesos_gib": 10.0, "kv_kib_por_token": 1024.0, "contexto": 4096, "contexto_max": 1048576}
            tokens, *_ = contexto.contexto_y_slots_que_caben(spec, 0, 1)
            base = memoria.estimado(spec)["base_gib"]
            self.assertLessEqual(base + tokens * 1024 / 1048576, memoria.presupuesto_gib(64))
            self.assertGreater(base + (tokens + 4096) * 1024 / 1048576, memoria.presupuesto_gib(64))


def _config(capas, cabezas_kv, dim, contexto=131072):
    return {"num_hidden_layers": capas, "num_key_value_heads": cabezas_kv, "head_dim": dim, "hidden_size": 4096,
            "num_attention_heads": 32, "intermediate_size": 11008, "vocab_size": 128000, "max_position_embeddings": contexto}


# Modelos muy usados en Q4: lo que pesan (GiB) y la forma de su atención, de su `config.json`. Gemma solo guarda entera una de
# cada seis capas.
CONOCIDOS = {"Llama 3.2 3B": (1.88, _config(28, 8, 128)), "Llama 3.1 8B": (4.58, _config(32, 8, 128)),
             "Gemma 3 12B": (6.8, _config(8, 8, 256)), "gpt-oss-20b": (11.3, _config(12, 8, 64)),
             "Gemma 3 27B": (15.4, _config(10, 16, 128)), "Qwen3 30B-A3B": (17.28, _config(48, 4, 128)),
             "Llama 3.3 70B": (39.6, _config(80, 8, 128)), "gpt-oss-120b": (58.5, _config(18, 8, 64)),
             "Llama 3.1 405B": (227.0, _config(126, 8, 128))}
# Lo que se sabe que pasa con cada uno: `cabe`, `justo` (solo, quitándole sitio a las apps) o `no_cabe`.
SE_SABE = {16: {"Llama 3.2 3B": "cabe", "Llama 3.1 8B": "justo", "Gemma 3 12B": "justo", "gpt-oss-20b": "no_cabe"},
           24: {"Llama 3.1 8B": "cabe", "gpt-oss-20b": "justo", "Qwen3 30B-A3B": "no_cabe"},
           32: {"Gemma 3 12B": "cabe", "gpt-oss-20b": "cabe", "Gemma 3 27B": "justo", "Qwen3 30B-A3B": "justo",
                "Llama 3.3 70B": "no_cabe"},
           64: {"Qwen3 30B-A3B": "cabe", "Llama 3.3 70B": "justo", "gpt-oss-120b": "no_cabe"},
           128: {"Llama 3.3 70B": "cabe", "gpt-oss-120b": "cabe", "Llama 3.1 405B": "no_cabe"}}


class ModelosConocidos(unittest.TestCase):
    def _juicio(self, ram, nombre):
        from gestor_modelos import encaje
        pesos, config = CONOCIDOS[nombre]
        tope, reposo = MACS[ram]
        techo, previo = hardware.techos(ram, tope, reposo)
        medido = {"ram_gib": float(ram), "techo_wired_gib": techo, "techo_wired_actual_gib": previo, "wired_reposo_gib": reposo}
        perfil = memoria.perfil_para_modelos(medido)
        cuenta = encaje.cuenta_chat(config, {"context_length": 131072}, pesos, "llamacpp", encaje.evaluador(perfil))
        return encaje._al_conversar(int(pesos * 1024**3), cuenta, perfil), cuenta

    def test_en_cada_mac_se_dice_lo_que_se_sabe_que_pasa(self):
        for ram, casos in SE_SABE.items():
            for nombre, razon in casos.items():
                with self.subTest(ram=ram, modelo=nombre):
                    juicio, _ = self._juicio(ram, nombre)
                    self.assertEqual(juicio["razon"], razon, juicio)
                    self.assertIs(juicio["cabe"], {"cabe": True, "justo": None, "no_cabe": False}[razon])

    def test_lo_que_necesita_y_lo_que_hay_no_se_contradicen(self):
        """«No cabe: necesita 95 y el tope es 96» se leía así porque el tope llevaba dentro lo que ya usa el sistema."""
        for ram, casos in SE_SABE.items():
            for nombre, razon in casos.items():
                juicio, cuenta = self._juicio(ram, nombre)
                with self.subTest(ram=ram, modelo=nombre):
                    self.assertEqual(juicio["memoria_gib"] <= juicio["tope_gib"], razon == "cabe")
                    self.assertAlmostEqual(juicio["tope_gib"], self._para_modelos(ram), places=1)
                    if cuenta["falta"]:
                        self.assertGreater(cuenta["falta"]["necesita_gib"], cuenta["falta"]["tope_gib"])
                        self.assertEqual(cuenta["falta"]["tope_gib"], juicio["tope_gib"])

    def _para_modelos(self, ram):
        with en_un_mac(ram):
            return memoria.presupuesto_gib(ram)

    def test_entre_dos_versiones_va_antes_la_que_deja_contexto_para_trabajar(self):
        from gestor_modelos import encaje, hf
        gib = 1024**3
        repo = {"repo": "org/m-GGUF", "tags": ["gguf"], "gguf": {"context_length": 131072}, "config": _config(80, 8, 128),
                "archivos": [{"ruta": f"m-{q}.gguf", "tam": int(t * gib), "sha256": None} for q, t in (("Q6_K", 22), ("Q4_K_M", 14))]}
        perfil = {"ram_gib": 64.0, "techo_wired_gib": 34.0, "wired_reposo_gib": 4.0}
        plan, juicio, cuenta = encaje.elegir(repo, {"formato": "gguf", "tipo": "chat"}, "texto", perfil, encaje.evaluador(perfil))
        self.assertEqual((plan["cuantizacion"], juicio["cabe"], cuenta["contexto"]), ("Q4_K_M", True, 32768))
        elegida, politica = recomendaciones.elegir_gguf(repo, repo["config"], 131072, "llamacpp", perfil, None)
        self.assertEqual((elegida["cuantizacion"], politica), ("Q4_K_M", "cabe"))
        poca = {**perfil, "techo_wired_gib": 23.0}   # solo entra la pequeña, y con menos contexto
        self.assertEqual(encaje.elegir(repo, {"formato": "gguf", "tipo": "chat"}, "texto", poca, encaje.evaluador(poca))[2]["contexto"], 8192)
        self.assertTrue(hf.planes_gguf(repo))

    def test_lo_que_queda_para_las_apps_es_lo_que_no_se_llevan_los_modelos(self):
        with en_un_mac(128), mock.patch.object(programas_ajenos, "ahora", lambda: []):
            informe = perfil_rendimiento.informe(ram_gib=128.0, catalogo={}, overrides={}, medida=lambda *_a: None)
        for perfil in informe["perfiles"]:
            self.assertAlmostEqual(perfil["para_apps_gib"] + perfil["presupuesto_gib"], 128.0, places=1)


class LoQueReservaUnModelo(unittest.TestCase):
    def test_el_contexto_que_comparten_las_peticiones_no_se_cuenta_por_cada_una(self):
        """Mistral salía a 83,9 GB en el plan y a 53,9 en la guardia: sus cuatro peticiones comparten el contexto."""
        spec = {"motor": "llamacpp", "pesos_gib": 40.4, "kv_kib_por_token": 10, "contexto": 1048576, "contexto_max": 1048576,
                "parallel_slots": 4}
        with en_un_mac(128):
            comparten = perfil_rendimiento.plan_modelo("m", spec, "equilibrado", ram_gib=128.0, fijados=set(), medida=lambda *_a: None)
            aparte = perfil_rendimiento.plan_modelo("m", {**spec, "contexto_por_peticion": True}, "equilibrado", ram_gib=128.0,
                                                    fijados=set(), medida=lambda *_a: None)
        self.assertEqual((comparten["memoria_gib"], comparten["memoria_actual_gib"]), (53.92, 53.92))
        self.assertEqual(aparte["memoria_gib"], 83.92)


class ProgramasAjenos(unittest.TestCase):
    PROGRAMA = {"pid": 7, "ram_gib": 51.0, "programa": "llama-server", "modelo": "grande.gguf", "puertos": [18931],
                "de_brida": False}

    def test_ocupan_sitio_en_el_reparto_y_el_motivo_dice_que_no_son_de_brida(self):
        with mock.patch.object(programas_ajenos, "ahora", lambda: [self.PROGRAMA]):
            otros = convivencia.otros_ocupantes()
        spec = {"motor": "llamacpp", "contexto": 1000, "parallel_slots": 1}
        with mock.patch.object(idioma, "resolver", lambda *_a, **_k: "es"):
            otros = [{**o, "id": convivencia.nombre_de_otro(self.PROGRAMA)} for o in otros]
            entra = convivencia.repartir("nuevo", spec, presupuesto=92.8, ocupantes=otros, fijados=set(), ram_gib=128,
                                         prevision=lambda _s: 40.0)
            espera = convivencia.repartir("nuevo", spec, presupuesto=92.8, ocupantes=otros, fijados=set(), ram_gib=128,
                                          prevision=lambda _s: 54.0)
        self.assertEqual((entra["estado"], entra["suma_gib"]), ("cabe", 91.0))
        self.assertEqual(espera["estado"], "espera")
        self.assertIn("llama-server (grande.gguf), abierto fuera de Brida", espera["motivo"])
        self.assertEqual(espera["puertos"], {otros[0]["id"]: 18931})

    def test_el_informe_los_suma_y_los_nombra(self):
        with en_un_mac(128), mock.patch.object(programas_ajenos, "ahora", lambda: [self.PROGRAMA]), \
                mock.patch.object(convivencia, "_leer", lambda: {"cargas": {}, "esperas": {}}):
            informe = convivencia.informe(128.0)
        self.assertEqual((informe["suma_gib"], informe["presupuesto_gib"], informe["cabe"]), (51.0, 92.8, True))
        self.assertEqual(informe["otros_programas"], [self.PROGRAMA])

    def test_de_la_orden_sale_el_nombre_del_modelo_y_nada_mas(self):
        orden = ["/opt/x/llama-server", "-m", "/Users/alguien/privado/Grande-Q4.gguf", "--api-key", "secreto"]
        self.assertEqual(programas_ajenos.modelo_de(orden), "Grande-Q4.gguf")
        self.assertEqual(programas_ajenos.modelo_de(["x", "--model=/a/b/"]), "b")
        self.assertIsNone(programas_ajenos.modelo_de(["x"], ["/c/blobs/" + "a" * 64]))
        self.assertEqual(programas_ajenos.programa_de("/opt/x/llama-server", orden), "llama-server")
        self.assertEqual(programas_ajenos.programa_de("/Applications/LM Studio.app/Contents/MacOS/x", ["x"]), "LM Studio")
        self.assertEqual(programas_ajenos.programa_de("/x/Python.app/Contents/MacOS/Python", ["Python", "/a/entrena.py"]), "entrena.py")
        self.assertEqual(programas_ajenos.programa_de("/x/bin/python3", ["python3", "-c", "clave = 'secreta'"]), "python3")

    def test_un_guion_que_solo_nombra_a_un_motor_no_es_un_motor(self):
        self.assertTrue(programas_ajenos._es_motor(["/x/llama-server", "-m", "a"]))
        self.assertTrue(programas_ajenos._es_motor(["/x/python3", "-m", "mlx_lm.server"]))
        self.assertTrue(programas_ajenos._es_motor(["/x/ollama", "runner", "--port", "1"]))
        self.assertFalse(programas_ajenos._es_motor(["python3", "guardia.py", "prueba", "--", "/x/llama-server"]))


if __name__ == "__main__":
    unittest.main()
