"""Contratos MTPLX 3: cachés confinadas, estado /health y S-Mode optativo."""

from __future__ import annotations

import json
import os
import tempfile
import unittest
from unittest import mock

from gestor_modelos import ajustes_motores, lanzador_mtplx, rutas


LIMITES = {
    "contexto_min": 1024,
    "contexto_max": 262144,
    "paralelismo_min": 1,
    "paralelismo_max": 8,
    "ttl_min_s": 30,
    "ttl_max_s": 86400,
    "puerto_min": 8890,
    "puerto_max": 8899,
    "puerto_editable": True,
}


class TestMtplxV3Runtime(unittest.TestCase):
    def setUp(self) -> None:
        if not rutas.aislado():
            self.fail("MTPLX V3 solo se prueba con las rutas aisladas de GESTOR_PRUEBA")
        os.makedirs(rutas.NVME_PRUEBAS, mode=0o700, exist_ok=True)

    def test_s_mode_esta_apagado_por_defecto_y_solo_admite_opciones_conocidas(self):
        self.assertEqual(lanzador_mtplx.argumentos_s_mode(None), [])
        self.assertEqual(lanzador_mtplx.argumentos_s_mode("off"), [])
        self.assertEqual(lanzador_mtplx.argumentos_s_mode("standard"), ["--s-mode"])
        self.assertEqual(lanzador_mtplx.argumentos_s_mode("extreme"), ["--s-mode=extreme"])
        with self.assertRaisesRegex(ValueError, "S-Mode MTPLX no válido"):
            lanzador_mtplx.argumentos_s_mode("adaptive")

    def test_arguments_legacy_no_sobrescriben_defaults_v3(self):
        self.assertEqual(
            lanzador_mtplx.filtrar_argumentos_gestionados([
                "--kv-quant", "q8", "--speculation=off", "--s-mode", "--temperature", "0.2",
                "--paged-kv-quantization", "q4", "--no-s-mode",
            ]),
            ["--temperature", "0.2"],
        )
        self.assertEqual(
            lanzador_mtplx.filtrar_argumentos_gestionados(["--speculation", "--temperature", "0.2"]),
            ["--temperature", "0.2"],
        )

    def test_filtro_extra_args_c3_retira_expuestos_y_abreviaturas(self):
        # Las cinco opciones con nombre, en forma --x valor y --x=valor, y su abreviatura.
        avisos: list[str] = []
        caso = ["--host", "0.0.0.0", "--port=9999", "--model", "/x", "--model-id", "y",
                "--no-auth", "--hos", "1.2.3.4", "--temperature", "0.2"]
        self.assertEqual(
            lanzador_mtplx.filtrar_argumentos_gestionados(caso, avisar=avisos.append),
            ["--temperature", "0.2"],
        )
        self.assertEqual(
            avisos,
            ["--host", "--port", "--model", "--model-id", "--no-auth", "--hos"],
        )
        # Opciones añadidas por la revisión: exponen, desactivan o cambian el registro.
        avisos.clear()
        caso = ["--trust-network", "--open-browser", "--api-key", "k", "--rate-limit", "5",
                "--unsafe-force-unverified", "--retrieval-trust-remote-code", "--yes",
                "--allow-swap", "--download", "--json", "--output", "/z", "--no-stats-footer",
                "--cache-dir", "/c", "--project-root", "/p", "--offline", "--top-k", "5"]
        self.assertEqual(
            lanzador_mtplx.filtrar_argumentos_gestionados(caso, avisar=avisos.append),
            ["--top-k", "5"],
        )
        # Las opciones legítimas de serve se conservan, incluidas --ssd-session-cache*.
        legitimas = ["--context-window", "65536", "--fan-mode", "default",
                     "--ssd-session-cache", "on", "--ssd-session-cache-dir", "/s",
                     "--temperature", "0.2"]
        self.assertEqual(
            lanzador_mtplx.filtrar_argumentos_gestionados(legitimas, avisar=avisos.append),
            legitimas,
        )
        # Filtro reutilizable para otros motores.
        self.assertEqual(
            lanzador_mtplx.filtrar_argumentos_gestionados(
                ["--verbosity", "3", "--keep"],
                gestionados=["--verbosity"], con_valor=["--verbosity"], avisar=avisos.append,
            ),
            ["--keep"],
        )

    def test_entorno_crea_las_sesiones_y_un_fallo_es_value_error_como_las_caches(self):
        with tempfile.TemporaryDirectory(prefix="mtplx-v3-sesiones-", dir=rutas.NVME_PRUEBAS) as temporal:
            hub = os.path.join(temporal, "hub")
            sesiones = os.path.join(temporal, "sesiones", "ident")
            with mock.patch.object(lanzador_mtplx.rutas, "HF_HUB", hub), \
                    mock.patch.object(lanzador_mtplx.rutas, "BRIDA_TMP", temporal):
                entorno = lanzador_mtplx.entorno_servidor({"HOME": temporal}, sesiones=sesiones)
            self.assertTrue(os.path.isdir(sesiones), "la carpeta de sesiones se crea al arrancar")
            self.assertEqual(entorno["HF_HOME"], os.path.join(temporal, "mtplx", "hf-home"))

            no_carpeta = os.path.join(temporal, "archivo-sesiones")
            with open(no_carpeta, "w", encoding="utf-8") as archivo:
                archivo.write("x")
            with mock.patch.object(lanzador_mtplx.rutas, "HF_HUB", hub), \
                    mock.patch.object(lanzador_mtplx.rutas, "BRIDA_TMP", temporal):
                with self.assertRaisesRegex(ValueError, "sesiones de MTPLX"):
                    lanzador_mtplx.entorno_servidor({"HOME": temporal}, sesiones=no_carpeta)

    def test_entorno_confina_cache_hub_a_brida_y_el_resto_al_temporal(self):
        with tempfile.TemporaryDirectory(prefix="mtplx-v3-", dir=rutas.NVME_PRUEBAS) as temporal:
            hub = os.path.join(temporal, "hub")
            with mock.patch.object(lanzador_mtplx.rutas, "HF_HUB", hub), \
                    mock.patch.object(lanzador_mtplx.rutas, "BRIDA_TMP", temporal):
                entorno = lanzador_mtplx.entorno_servidor({
                    "HOME": os.path.join(temporal, "home"),
                    "HF_HOME": os.path.join(temporal, "cache-heredada"),
                    "HF_HUB_CACHE": os.path.join(temporal, "hub-heredado"),
                    "HF_HUB_OFFLINE": "1",
                    "XDG_CACHE_HOME": os.path.join(temporal, "xdg-heredado"),
                    "TMPDIR": os.path.join(temporal, "tmp-heredado"),
                })

            self.assertEqual(entorno["HF_HOME"], os.path.join(temporal, "mtplx", "hf-home"))
            self.assertEqual(entorno["HF_HUB_CACHE"], hub)
            self.assertEqual(entorno["HUGGINGFACE_HUB_CACHE"], hub)
            for variable in ("HF_XET_CACHE", "HF_ASSETS_CACHE", "XDG_CACHE_HOME", "TMPDIR", "TMP", "TEMP"):
                self.assertEqual(os.path.commonpath((temporal, entorno[variable])), temporal, variable)
                self.assertTrue(os.path.isdir(entorno[variable]), variable)
            self.assertNotIn("HF_HUB_OFFLINE", entorno)

    def test_entorno_admite_una_cache_temporal_para_el_humo_sin_modelo(self):
        with tempfile.TemporaryDirectory(prefix="mtplx-v3-smoke-", dir=rutas.NVME_PRUEBAS) as temporal:
            entorno = lanzador_mtplx.entorno_servidor(
                {"HOME": temporal}, raiz_cache=temporal, raiz_temporal=temporal)
            self.assertEqual(entorno["HF_HOME"], os.path.join(temporal, "mtplx", "hf-home"))
            self.assertEqual(entorno["HF_HUB_CACHE"], temporal)
            self.assertTrue(os.path.isdir(os.path.join(temporal, "mtplx", "hf-xet")))
            self.assertNotIn("HF_HUB_OFFLINE", entorno)

    def test_entorno_rechaza_enlace_de_cache_que_sale_del_temporal(self):
        with tempfile.TemporaryDirectory(prefix="mtplx-v3-enlace-", dir=rutas.NVME_PRUEBAS) as temporal:
            fuera = os.path.join(temporal, "fuera")
            directorio = os.path.join(temporal, "mtplx")
            os.makedirs(directorio)
            os.symlink(fuera, os.path.join(directorio, "tmp"))
            with mock.patch.object(lanzador_mtplx.rutas, "BRIDA_TMP", temporal):
                with self.assertRaisesRegex(ValueError, "temporal de la unidad"):
                    lanzador_mtplx.entorno_servidor({"HOME": os.path.join(temporal, "home")})
            self.assertFalse(os.path.exists(fuera))

    def test_entorno_rechaza_enlace_de_cache_que_apunta_dentro_del_temporal(self):
        with tempfile.TemporaryDirectory(prefix="mtplx-v3-enlace-interno-", dir=rutas.NVME_PRUEBAS) as temporal:
            directorio = os.path.join(temporal, "mtplx")
            destino = os.path.join(temporal, "otro")
            os.makedirs(directorio)
            os.makedirs(destino)
            os.symlink(destino, os.path.join(directorio, "tmp"))
            with mock.patch.object(lanzador_mtplx.rutas, "BRIDA_TMP", temporal):
                with self.assertRaisesRegex(ValueError, "temporal de la unidad"):
                    lanzador_mtplx.entorno_servidor({"HOME": os.path.join(temporal, "home")})

    def test_ruta_hf_invalida_refs_main_en_lugar_de_pasarlo_a_mtplx(self):
        with tempfile.TemporaryDirectory(prefix="mtplx-v3-ref-invalida-", dir=rutas.NVME_PRUEBAS) as temporal:
            raiz_hf = os.path.join(temporal, "models--org--modelo")
            referencia = os.path.join(raiz_hf, "refs", "main")
            os.makedirs(os.path.dirname(referencia))
            with open(referencia, "w", encoding="ascii") as archivo:
                archivo.write("revision-no-valida\n")

            with self.assertRaisesRegex(ValueError, "refs/main"):
                lanzador_mtplx.resolver_ruta_modelo(raiz_hf)

    def test_refs_main_lee_como_mucho_256_bytes(self):
        with tempfile.TemporaryDirectory(prefix="mtplx-v3-ref-tope-", dir=rutas.NVME_PRUEBAS) as temporal:
            raiz_hf = os.path.join(temporal, "models--org--modelo")
            revision = "a7c3f271bac2facd612acce4235035114755eb3b"
            snapshot = os.path.join(raiz_hf, "snapshots", revision)
            os.makedirs(snapshot)
            with open(os.path.join(snapshot, "config.json"), "w", encoding="utf-8") as archivo:
                archivo.write("{}\n")
            referencia = os.path.join(raiz_hf, "refs", "main")
            os.makedirs(os.path.dirname(referencia))
            with open(referencia, "wb") as archivo:
                archivo.write((revision + " " * 216).encode("ascii"))
            self.assertEqual(lanzador_mtplx.resolver_ruta_modelo(raiz_hf), os.path.realpath(snapshot))

            with open(referencia, "wb") as archivo:
                archivo.write((revision + " " * 217).encode("ascii"))
            with self.assertRaisesRegex(ValueError, "refs/main"):
                lanzador_mtplx.resolver_ruta_modelo(raiz_hf)

    def test_ruta_hf_rechaza_configuracion_del_snapshot_fuera_de_la_cache(self):
        with tempfile.TemporaryDirectory(prefix="mtplx-v3-config-externa-", dir=rutas.NVME_PRUEBAS) as temporal:
            raiz_hf = os.path.join(temporal, "models--org--modelo")
            revision = "a7c3f271bac2facd612acce4235035114755eb3b"
            snapshot = os.path.join(raiz_hf, "snapshots", revision)
            os.makedirs(snapshot)
            referencia = os.path.join(raiz_hf, "refs", "main")
            os.makedirs(os.path.dirname(referencia))
            with open(referencia, "w", encoding="ascii") as archivo:
                archivo.write(revision + "\n")
            config_externa = os.path.join(temporal, "config.json")
            with open(config_externa, "w", encoding="utf-8") as archivo:
                archivo.write('{"model_type":"qwen4_moe"}\n')
            os.symlink(config_externa, os.path.join(snapshot, "config.json"))

            with self.assertRaisesRegex(ValueError, "sale de su caché"):
                lanzador_mtplx.resolver_ruta_modelo(raiz_hf)

    def test_raiz_hf_sin_refs_main_no_se_entrega_a_mtplx(self):
        with tempfile.TemporaryDirectory(prefix="mtplx-v3-ref-ausente-", dir=rutas.NVME_PRUEBAS) as temporal:
            raiz_hf = os.path.join(temporal, "models--org--modelo")
            os.makedirs(os.path.join(raiz_hf, "snapshots"))

            with self.assertRaisesRegex(ValueError, "refs/main"):
                lanzador_mtplx.resolver_ruta_modelo(raiz_hf)

    def test_ruta_modelo_local_con_configuracion_se_conserva(self):
        with tempfile.TemporaryDirectory(prefix="mtplx-v3-ruta-local-", dir=rutas.NVME_PRUEBAS) as temporal:
            with open(os.path.join(temporal, "config.json"), "w", encoding="utf-8") as archivo:
                archivo.write('{"model_type":"qwen4_moe"}\n')

            self.assertEqual(lanzador_mtplx.resolver_ruta_modelo(temporal), temporal)

    def test_health_v3_publica_estado_nativo_cobertura_drafter_y_vuelta_atras(self):
        health = lanzador_mtplx.normalizar_health({
            "native_engine_active": True,
            "native_engine_version": "0.6.4",
            "native_round_pct": 92.5,
            "generation_mode": "mtp",
            "top_decline_reason": "presupuesto de memoria",
            "smode_runtime": {
                "block_drafter_active": True,
                "block_drafter_unavailable_reason": "",
            },
        })

        self.assertEqual(health["estado"], "degradado")
        self.assertTrue(health["motor_nativo"])
        self.assertEqual(health["version_motor_nativo"], "0.6.4")
        self.assertEqual(health["cobertura_rondas_pct"], 92.5)
        self.assertEqual(health["modo_generacion"], "MTP")
        self.assertTrue(health["drafter_activo"])
        self.assertEqual(health["motivo_vuelta_atras"], "presupuesto de memoria")

    def test_health_motivos_de_ciclo_de_vida_no_son_vuelta_atras_ni_degradan(self):
        for motivo in ("warming", "key_new", "recording", "verifying"):
            with self.subTest(motivo=motivo):
                health = lanzador_mtplx.normalizar_health({
                    "native_engine_active": True,
                    "native_engine_version": "0.7.0",
                    "native_round_pct": 80.0,
                    "generation_mode": "mtp",
                    "top_decline_reason": motivo,
                    "smode_runtime": {"block_drafter_active": True},
                })
                self.assertEqual(health["estado"], "correcto")
                self.assertIsNone(health["motivo"])
                self.assertIsNone(health["motivo_vuelta_atras"])

    def test_motivo_vuelta_atras_traduce_cada_codigo_block_draft_conocido(self):
        esperados = {
            "block_draft_propose_compiled": "MTPLX rechazó la propuesta del borrador especulativo compilado y volvió a la generación nativa.",
            "block_draft_propose_eager": "MTPLX rechazó la propuesta del borrador especulativo eager y volvió a la generación nativa.",
            "block_draft_verify_compiled": "MTPLX rechazó la verificación del borrador especulativo compilado y volvió a la generación nativa.",
            "block_draft_verify_eager": "MTPLX rechazó la verificación del borrador especulativo eager y volvió a la generación nativa.",
        }
        for codigo, texto in esperados.items():
            with self.subTest(codigo=codigo):
                health = lanzador_mtplx.normalizar_health({
                    "native_engine_active": True,
                    "native_engine_version": "0.7.0",
                    "native_round_pct": 0.0,
                    "generation_mode": "mtp",
                    "top_decline_reason": codigo,
                    "smode_runtime": {"block_drafter_active": True},
                })
                self.assertEqual(health["estado"], "degradado")
                self.assertEqual(health["motivo_vuelta_atras"], texto)
                self.assertEqual(health["motivo"], texto)

    def test_motivo_vuelta_atras_desconocido_da_envoltorio_generico(self):
        health = lanzador_mtplx.normalizar_health({
            "native_engine_active": True,
            "native_engine_version": "0.7.0",
            "native_round_pct": 0.0,
            "generation_mode": "mtp",
            "top_decline_reason": "block_draft_zona_sin_traducir",
            "smode_runtime": {"block_drafter_active": True},
        })
        self.assertEqual(health["estado"], "degradado")
        self.assertEqual(health["motivo_vuelta_atras"],
                         "Vuelta atrás de MTPLX (código block_draft_zona_sin_traducir)")

    def test_health_real_de_mtplex_3_con_drafter_ausente_se_marca_degradado(self):
        health = lanzador_mtplx.normalizar_health({
            "generation_mode": "mtp",
            "native_engine_active": True,
            "native_engine_version": "0.7.0",
            "native_round_pct": 0.0,
            "top_decline_reason": None,
            "smode_runtime": {
                "mode": "lossless",
                "block_drafter_unavailable_reason": "drafter_not_installed",
            },
        })

        self.assertEqual(health["estado"], "degradado")
        self.assertTrue(health["motor_nativo"])
        self.assertEqual(health["version_motor_nativo"], "0.7.0")
        self.assertEqual(health["cobertura_rondas_pct"], 0.0)
        self.assertEqual(health["modo_generacion"], "MTP")
        self.assertFalse(health["drafter_activo"])
        self.assertEqual(health["motivo_drafter_no_disponible"], "El drafter auxiliar no está instalado.")
        self.assertIsNone(health["motivo_vuelta_atras"])

    def test_json_incompleto_no_se_marca_como_salud_correcta(self):
        health = lanzador_mtplx.normalizar_health({"status": "ok"})
        self.assertEqual(health["estado"], "desconocido")
        self.assertIn("faltan datos", health["motivo"])
        self.assertIsNone(health["motor_nativo"])

    def test_drafter_inactivo_se_muestra_degradado_con_motivo(self):
        health = lanzador_mtplx.normalizar_health({
            "native_engine_active": True,
            "native_engine_version": "0.6.4",
            "native_round_pct": 92.5,
            "generation_mode": "mtp",
            "top_decline_reason": None,
            "smode_runtime": {
                "block_drafter_active": False,
                "block_drafter_unavailable_reason": None,
            },
        })
        self.assertEqual(health["estado"], "degradado")
        self.assertEqual(health["motivo"], "MTPLX informa que el drafter no está activo.")
        self.assertFalse(health["drafter_activo"])

    def test_health_con_cobertura_no_numerica_o_sin_motivo_de_vuelta_es_desconocido(self):
        base = {"native_engine_active": True, "native_engine_version": "0.6.4", "native_round_pct": True,
                "generation_mode": "mtp", "top_decline_reason": None,
                "smode_runtime": {"block_drafter_active": True}}
        self.assertEqual(lanzador_mtplx.normalizar_health(base)["estado"], "desconocido")
        base["native_round_pct"] = 92.5
        base.pop("top_decline_reason")
        self.assertEqual(lanzador_mtplx.normalizar_health(base)["estado"], "desconocido")

    def test_consulta_health_solo_usa_loopback_y_estado_degradado_llega(self):
        cuerpo = json.dumps({
            "native_engine_active": True,
            "native_engine_version": "0.6.4",
            "native_round_pct": 91.25,
            "generation_mode": "mtp",
            "top_decline_reason": "presupuesto de memoria",
            "smode_runtime": {"block_drafter_active": True},
        }).encode()
        with mock.patch.object(lanzador_mtplx.http.client, "HTTPConnection") as abrir:
            respuesta = abrir.return_value.getresponse.return_value
            respuesta.status = 200
            respuesta.read.return_value = cuerpo
            salud = lanzador_mtplx.consultar_health(18765)
        abrir.assert_called_once_with("127.0.0.1", 18765, timeout=1.5)
        abrir.return_value.request.assert_called_once_with("GET", "/health", headers={"Connection": "close"})
        respuesta.read.assert_called_once_with(65537)
        abrir.return_value.close.assert_called_once()
        self.assertEqual(salud["estado"], "degradado")
        self.assertEqual(salud["motivo_vuelta_atras"], "presupuesto de memoria")
        self.assertEqual(salud["cobertura_rondas_pct"], 91.25)

    def test_consulta_health_rechaza_respuestas_mayores_de_64_kib(self):
        with mock.patch.object(lanzador_mtplx.http.client, "HTTPConnection") as abrir:
            respuesta = abrir.return_value.getresponse.return_value
            respuesta.status = 200
            respuesta.read.return_value = b" " * 65537
            salud = lanzador_mtplx.consultar_health(18765)
        respuesta.read.assert_called_once_with(65537)
        self.assertEqual(salud["estado"], "desconocido")
        self.assertIn("límite", salud["motivo"])

    def test_health_no_sigue_redirecciones_fuera_del_loopback(self):
        with mock.patch.object(lanzador_mtplx.http.client, "HTTPConnection") as abrir:
            abrir.return_value.getresponse.return_value.status = 302
            salud = lanzador_mtplx.consultar_health(18765)
        abrir.assert_called_once_with("127.0.0.1", 18765, timeout=1.5)
        abrir.return_value.request.assert_called_once_with("GET", "/health", headers={"Connection": "close"})
        abrir.return_value.getresponse.return_value.read.assert_not_called()
        self.assertEqual(salud["estado"], "desconocido")
        self.assertIn("HTTP 302", salud["motivo"])

    def test_puerto_invalido_no_abre_conexion(self):
        with mock.patch.object(lanzador_mtplx.http.client, "HTTPConnection") as abrir:
            salud = lanzador_mtplx.consultar_health(True)
        abrir.assert_not_called()
        self.assertEqual(salud["estado"], "desconocido")

    def test_ajustes_usan_off_por_defecto_y_persisten_solo_un_valor_valido(self):
        normalizados = ajustes_motores.normalizar({}, limites_motor=LIMITES, puerto_actual=8890)
        self.assertEqual(normalizados["mtplx_s_mode"], "off")
        for modo in ("standard", "extreme"):
            self.assertEqual(
                ajustes_motores.normalizar({"mtplx_s_mode": modo}, limites_motor=LIMITES,
                                           puerto_actual=8890)["mtplx_s_mode"],
                modo,
            )
        with self.assertRaisesRegex(ajustes_motores.AjustesInvalidos, "mtplx_s_mode"):
            ajustes_motores.normalizar({"mtplx_s_mode": "adaptive"}, limites_motor=LIMITES, puerto_actual=8890)

    def test_ajustes_efectivos_no_olvida_el_modo_guardado(self):
        with tempfile.TemporaryDirectory(prefix="ajustes-mtplx-", dir=rutas.NVME_PRUEBAS) as temporal:
            estado = os.path.join(temporal, "ajustes-motores.json")
            with open(estado, "w", encoding="utf-8") as archivo:
                json.dump({"version_esquema": 1,
                           "instancias": {"mcode": {"ajustes": {"mtplx_s_mode": "standard"}}}}, archivo)
            with mock.patch.object(ajustes_motores, "ruta_estado", return_value=estado):
                self.assertEqual(ajustes_motores.ajustes_efectivos("mcode")["mtplx_s_mode"], "standard")


if __name__ == "__main__":
    unittest.main()
