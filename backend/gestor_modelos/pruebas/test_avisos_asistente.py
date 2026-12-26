"""Regresiones; ejecutadas en un sandbox GESTOR_PRUEBA."""
import contextlib
import importlib.util
import io
import os
import json
import shutil
import sys
import tempfile
import unittest
import urllib.error
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest import mock

from gestor_modelos import avisos, comparativa_motores as cm
from gestor_modelos import pruebas_pesadas as pp


class TestIntentosAplazados(unittest.TestCase):
    def test_un_aplazamiento_no_consume_intento(self):
        with tempfile.TemporaryDirectory(prefix="a1-aplazado-") as temporal:
            estado = os.path.join(temporal, "pruebas-pesadas.json")
            resultados = os.path.join(temporal, "resultados.jsonl")
            pp.guardar(estado, {"hechos": {"h3video": {"estado": "fallido", "intentos": 1}}})
            with mock.patch.multiple(pp, ESTADO=estado, RESULTADOS=resultados):
                pp.registrar("h3video", {"resultado": "aplazado", "motivo": "apareció trabajo ajeno"})
            guardado = pp.leer(estado, {})["hechos"]["h3video"]
            self.assertEqual(guardado["intentos"], 1)
            self.assertEqual(guardado["estado"], "aplazado")

    def test_aplazado_se_reintenta_en_la_siguiente_ventana_sin_espera_de_fallo(self):
        estado = {"hechos": {"h3video": {"estado": "aplazado", "intentos": 1, "ultimo": 1000},
                             **{caso: {"estado": "medido"} for caso in pp.ORDEN if caso != "h3video"}}}
        self.assertEqual(pp.elegir(estado, ahora=1001), ["h3video"])


class TestAvisosEnClaro(unittest.TestCase):
    """Lo que ve la persona en Inicio: qué pasa, si le afecta y qué hacer, sin jerga interna."""

    def test_el_nombre_del_modelo_sale_sin_sus_etiquetas(self):
        aviso = avisos.clasificar("integridad:m", {"texto": "Pesos de Modelo 7B (local, visión, INT4, 512K): falla"})
        self.assertEqual(aviso["texto"], "Pesos de Modelo 7B: falla")
        self.assertEqual(avisos.sin_etiquetas("Modelo 7B (local, visión, ISTA GSQ-RCO, 512K) falla"), "Modelo 7B falla")
        self.assertEqual(avisos.sin_etiquetas("Modelo 7B (local, sin censura, 512K) falla"), "Modelo 7B sin censura falla")
        self.assertEqual(avisos.sin_etiquetas("Modelo (edición de prueba)"), "Modelo (edición de prueba)")


class TestCausasDeEntorno(unittest.TestCase):
    def test_fallo_propio_que_menciona_un_worker_consume_intento(self):
        with tempfile.TemporaryDirectory(prefix="a1-worker-oom-") as temporal:
            estado = os.path.join(temporal, "pruebas-pesadas.json")
            resultados = os.path.join(temporal, "resultados.jsonl")
            pp.guardar(estado, {"hechos": {"h3video": {"estado": "fallido", "intentos": 1}}})
            with mock.patch.multiple(pp, ESTADO=estado, RESULTADOS=resultados):
                pp.registrar("h3video", {"resultado": "fallido", "motivo": "el worker del motor murió por OOM"})
            guardado = pp.leer(estado, {})["hechos"]["h3video"]
            self.assertEqual(guardado["intentos"], 2)
            self.assertEqual(guardado["estado"], "fallido")

    def test_textos_reales_de_entorno_se_clasifican_y_los_propios_no(self):
        reales = [
            pp.ventana({}, agentes=2)["motivo"],                       # «hay 2 proceso(s) de agente trabajando»
            pp.ventana({}, montado=False)["motivo"],                   # «… no está conectado»
            pp.debe_cancelar({"limite_s": 100, "subida_gib": 1, "margen_gib": 1},
                             {"segundos": 1, "presion": 2})[1],        # «presión de memoria 2»
            "wan14b: cancelado, apareció trabajo ajeno (agente o worker): se libera la máquina",
            # Texto literal de comparativa_motores.ejecutar_caso (motivo «aplazada: …»).
            "inkling-2-mini: aplazada: un chat volvió a cargarse (inkling-2-mini)",
        ]
        for texto in reales:
            with self.subTest(texto=texto):
                self.assertTrue(avisos.es_causa_de_entorno(texto))
        propios = [
            "el worker del motor murió por OOM",
            "aplazada: el motor se cerró sin salida",
            pp.debe_cancelar({"limite_s": 100, "subida_gib": 1, "margen_gib": 1},
                             {"segundos": 1, "base_gib": 0, "wired_gib": 9})[1],   # memoria por encima del plan
        ]
        for texto in propios:
            with self.subTest(texto=texto):
                self.assertFalse(avisos.es_causa_de_entorno(texto))


class TestMigracion(unittest.TestCase):
    def test_estado_vacio_migra_una_vez_y_crea_un_solo_respaldo(self):
        with tempfile.TemporaryDirectory(prefix="a1-migracion-vacio-") as temporal:
            ruta_estado = os.path.join(temporal, "vigilante.json")
            ruta_pruebas = os.path.join(temporal, "pruebas-pesadas.json")
            with open(ruta_estado, "w", encoding="utf-8") as f:
                json.dump({}, f)
            with open(ruta_pruebas, "w", encoding="utf-8") as f:
                json.dump({"hechos": {}}, f)
            estado = {}

            self.assertTrue(avisos.migrar_heredados(estado, ruta_estado, ruta_pruebas, ahora=1796019000))
            cantidad_historial = len(estado["historial_avisos"])
            self.assertEqual(estado["avisos"], {})
            self.assertEqual(cantidad_historial, 0)
            self.assertFalse(avisos.migrar_heredados(estado, ruta_estado, ruta_pruebas, ahora=1796019060))
            self.assertEqual(len(estado["historial_avisos"]), cantidad_historial)
            self.assertEqual(len([nombre for nombre in os.listdir(temporal) if nombre.endswith(".bak")]), 2)

    def test_migracion_respalda_pruebas_antes_del_primer_rearme(self):
        with tempfile.TemporaryDirectory(prefix="a1-respaldo-pruebas-") as temporal:
            ruta_estado = os.path.join(temporal, "vigilante.json")
            ruta_pruebas = os.path.join(temporal, "pruebas-pesadas.json")
            avisos_previos = {"pruebas_pesadas:agotado:wan14b": {
                "texto": "«Wan» no se completó tras 2 intentos (apareció trabajo ajeno (agente o worker))",
                "desde": 1000}}
            with open(ruta_estado, "w", encoding="utf-8") as f:
                json.dump({"avisos": avisos_previos}, f)
            with open(ruta_pruebas, "w", encoding="utf-8") as f:
                json.dump({"hechos": {"wan14b": {"estado": "fallido", "intentos": 2, "ultimo": 1000}}}, f)
            estado = json.load(open(ruta_estado, encoding="utf-8"))

            self.assertTrue(avisos.migrar_heredados(estado, ruta_estado, ruta_pruebas, ahora=1795865905))
            with open(ruta_pruebas, encoding="utf-8") as f:
                vivo = json.load(f)["hechos"]["wan14b"]
            self.assertEqual((vivo["estado"], vivo["intentos"]), ("pendiente", 0))
            respaldos = sorted(n for n in os.listdir(temporal)
                               if n.startswith("pruebas-pesadas.json.") and n.endswith(".bak"))
            self.assertEqual(len(respaldos), 1)
            with open(os.path.join(temporal, respaldos[0]), encoding="utf-8") as f:
                self.assertEqual(json.load(f)["hechos"]["wan14b"]["intentos"], 2)

    def test_fixture_migra_avisos_respalda_y_reintenta_sin_duplicar(self):
        fixture = os.path.join(os.path.dirname(os.path.dirname(__file__)), "fixtures_prueba", "vigilante-antes.json")
        with tempfile.TemporaryDirectory(prefix="a1-migracion-") as temporal:
            ruta_estado = os.path.join(temporal, "vigilante.json")
            ruta_pruebas = os.path.join(temporal, "pruebas-pesadas.json")
            shutil.copyfile(fixture, ruta_estado)
            with open(ruta_estado, encoding="utf-8") as f:
                estado = json.load(f)
            casos = ("magnitude", "wan14b", "h3video", "comparativa:inkling-2-mini")
            pruebas = {"hechos": {caso: {"estado": "fallido", "intentos": 2, "ultimo": 1000}
                                  for caso in casos}}
            with open(ruta_pruebas, "w", encoding="utf-8") as f:
                json.dump(pruebas, f)

            self.assertTrue(avisos.migrar_heredados(estado, ruta_estado, ruta_pruebas, ahora=1795865905))
            historial = estado["historial_avisos"]
            self.assertEqual(estado["avisos"], {})
            self.assertTrue(any(x["tipo"] == "resultado" for x in historial))
            self.assertTrue(any(x["tipo"] == "sesion" for x in historial))
            resultado_hy4 = next(x for x in historial if x["tipo"] == "resultado" and "hy4-flash" in x["texto"])
            self.assertIn("no concluyente", resultado_hy4["texto"])
            self.assertNotIn("sin cambio", resultado_hy4["texto"])
            programadas = [x for x in historial if x["tipo"] == "programada"]
            self.assertEqual(len({tuple(x.get("grupo") or []) for x in programadas}), len(programadas))
            with open(ruta_pruebas, encoding="utf-8") as f:
                hechos = json.load(f)["hechos"]
            for caso in casos:
                self.assertEqual((hechos[caso]["estado"], hechos[caso]["intentos"], hechos[caso]["ultimo"]),
                                 ("pendiente", 0, 0))
            respaldos = [nombre for nombre in os.listdir(temporal) if nombre.endswith(".bak")]
            self.assertEqual(len(respaldos), 2)
            cantidad_historial = len(historial)
            self.assertFalse(avisos.migrar_heredados(estado, ruta_estado, ruta_pruebas, ahora=1795866005))
            self.assertEqual(len(estado["historial_avisos"]), cantidad_historial)
            self.assertEqual(len([nombre for nombre in os.listdir(temporal) if nombre.endswith(".bak")]), 2)


class TestCicloAvisos(unittest.TestCase):
    def test_programadas_se_deduplican_y_se_retiran_al_terminar_o_aplazarse(self):
        estado = {"avisos": {}, "historial_avisos": []}
        textos = (
            "Comparativa programada para hy4-flash, qwen: llamacpp b1.",
            "Comparativa programada para hy4-flash, qwen: llamacpp b2.",
        )
        for fecha, texto in enumerate(textos, 100):
            avisos.importar(estado, f"comparativa:programada:llamacpp:{fecha}",
                            {"texto": texto, "desde": fecha}, ahora=1000)
        self.assertEqual(estado["avisos"], {})
        programadas = [x for x in estado["historial_avisos"] if x["tipo"] == "programada"]
        self.assertEqual(len(programadas), 1)
        self.assertEqual(programadas[0]["severidad"], "info")
        self.assertIn("llamacpp b2", programadas[0]["texto"])

        avisos.importar(estado, "comparativa:resultado:comparativa:hy4-flash:200",
                        {"texto": "hy4-flash: no concluyente", "desde": 1000}, ahora=1000)
        self.assertFalse(any(x["tipo"] == "programada" for x in estado["historial_avisos"]))

    def test_avisos_aplazados_y_recarga_se_resuelven_por_estado(self):
        estado = {"avisos": {
            "pruebas_pesadas:aplazada:h3video:1": {"desde": 1000, "caduca": 90000},
            "comparativa:aplazada:comparativa:hy4-flash:1": {"desde": 1000, "caduca": 90000},
            "pruebas_pesadas:recarga:inkling-2-mini": {"desde": 1000},
        }}
        avisos.reconciliar(estado, {"h3video": {"estado": "en_curso"}},
                           recargas={"inkling-2-mini": {"ok": True}},
                           casos_en_curso={"comparativa:hy4-flash"}, ahora=1001)
        self.assertEqual(estado["avisos"], {})

    def test_programada_desaparece_si_ya_no_hay_casos_pendientes(self):
        estado = {"historial_avisos": [{"id": "comparativa:programada:x", "tipo": "programada",
                                         "grupo": ["hy4-flash"]}]}
        avisos.reconciliar_programadas(estado, {"comparativa:hy4-flash": {"modelo": "hy4-flash",
                                                                           "estado": "hecho"}})
        self.assertEqual(estado["historial_avisos"], [])

    def test_programada_se_retira_si_se_descarta_un_modelo_del_conjunto(self):
        estado = {"historial_avisos": [{"id": "comparativa:programada:x", "tipo": "programada",
                                         "grupo": ["hy4-flash", "qwen"]}]}
        avisos.reconciliar_programadas(estado, {"hy4": {"modelo": "hy4-flash", "estado": "descartado"},
                                                "qwen": {"modelo": "qwen", "estado": "pendiente"}})
        self.assertEqual(estado["historial_avisos"], [])


class TestAccionesCaso(unittest.TestCase):
    def test_reintentar_rearma_el_caso_y_descartar_lo_retira(self):
        with tempfile.TemporaryDirectory(prefix="a1-acciones-") as temporal:
            estado = os.path.join(temporal, "pruebas-pesadas.json")
            pendientes = os.path.join(temporal, "avisos.json")
            pp.guardar(estado, {"hechos": {"h3video": {"estado": "fallido", "intentos": 2, "ultimo": 123}}})
            pp.guardar(pendientes, {"agotado:h3video": {"texto": "agotado"}})
            self.assertTrue(pp.reintentar("h3video", ruta=estado, ruta_avisos=pendientes))
            hecho = pp.leer(estado, {})["hechos"]["h3video"]
            self.assertEqual((hecho["estado"], hecho["intentos"], hecho["ultimo"]), ("pendiente", 0, 0))
            self.assertEqual(pp.leer(pendientes, {}), {})
            hecho.update(estado="fallido", intentos=2)
            pp.guardar(estado, {"hechos": {"h3video": hecho}})
            self.assertTrue(pp.descartar("h3video", ruta=estado, ruta_avisos=pendientes))
            descartado = pp.leer(estado, {})
            self.assertEqual(pp.elegir(descartado, ahora=999999, plan={"h3video": {}}), [])
            self.assertEqual(pp.agotados(descartado, plan={"h3video": {}}), [])


class TestRecargaConReintentos(unittest.TestCase):
    SERVICIO = {"id": "inkling-2-mini", "puerto": 8811, "servicio": "s.inkling"}

    def _mc(self, *_args, **_kw):
        return {"modelos": [{"id": self.SERVICIO["id"], "contexto_configurado": pp.CONTEXTO,
                             "cargado": True}]}

    def test_reintenta_la_peticion_hasta_que_el_chat_responde(self):
        with tempfile.TemporaryDirectory(prefix="a1-recarga-") as temporal:
            estado = os.path.join(temporal, "pruebas-pesadas.json")
            pendientes = os.path.join(temporal, "avisos.json")
            pp.guardar(estado, {})
            pp.guardar(pendientes, {})
            llamadas = []

            def responder(_puerto, _modelo):
                llamadas.append(True)
                return {"responde": len(llamadas) == 3}

            with mock.patch.multiple(pp, ESTADO=estado, AVISOS=pendientes), mock.patch.object(pp, "log"):
                resultado = pp.recargar_chats(parados=[self.SERVICIO], get=lambda *_a, **_k: {},
                                              ejecutar=lambda *_a, **_k: None, mc_fn=self._mc,
                                              dormir=lambda _s: None, responder=responder)
            self.assertTrue(resultado["ok"], resultado)
            self.assertEqual(len(llamadas), 3)
            self.assertEqual(pp.leer(estado, {})["recargas"][self.SERVICIO["id"]]["ok"], True)

    def test_texto_del_fallo_cuenta_las_comprobaciones_pedidas(self):
        with tempfile.TemporaryDirectory(prefix="a1-recarga-texto-") as temporal:
            estado = os.path.join(temporal, "pruebas-pesadas.json")
            pendientes = os.path.join(temporal, "avisos.json")
            pp.guardar(estado, {})
            pp.guardar(pendientes, {})
            def sin_salud(*_a, **_k):
                raise OSError("sin salud")

            with mock.patch.multiple(pp, ESTADO=estado, AVISOS=pendientes), mock.patch.object(pp, "log"):
                resultado = pp.recargar_chats(parados=[self.SERVICIO], get=sin_salud,
                                              ejecutar=lambda *_a, **_k: None, mc_fn=self._mc,
                                              dormir=lambda _s: None, responder=lambda *_a: {"responde": False},
                                              reintentos=2)
            # 2 comprobaciones x ESPERA_SALUD_RECARGA (20 s) + 1 pausa de PAUSA_RECARGA (2 s)
            self.assertEqual(resultado["chats"][0]["estado"], "no respondió tras 2 comprobaciones (≈42 s)")

    def test_fallo_final_nombra_el_chat_y_deja_la_accion_de_recarga(self):
        with tempfile.TemporaryDirectory(prefix="a1-recarga-falla-") as temporal:
            estado = os.path.join(temporal, "pruebas-pesadas.json")
            pendientes = os.path.join(temporal, "avisos.json")
            pp.guardar(estado, {})
            pp.guardar(pendientes, {})

            def responder(_puerto, _modelo):
                raise TimeoutError("timeout simulado")

            with mock.patch.multiple(pp, ESTADO=estado, AVISOS=pendientes), mock.patch.object(pp, "log"):
                resultado = pp.recargar_chats(parados=[self.SERVICIO], get=lambda *_a, **_k: {},
                                              ejecutar=lambda *_a, **_k: None, mc_fn=self._mc,
                                              dormir=lambda _s: None, responder=responder, reintentos=2)
            self.assertFalse(resultado["ok"])
            self.assertIn("inkling-2-mini", resultado["motivo"])
            self.assertIn("/v1/chat/completions", resultado["motivo"])
            aviso = pp.leer(pendientes, {})["recarga:inkling-2-mini"]
            self.assertIn("Recargar", aviso["texto"])


class TestReferenciaYModalidad(unittest.TestCase):
    def test_matriz_y_referencia_respetan_el_contexto_maximo(self):
        spec = {"contexto": 32768, "contexto_max": 32768, "pesos_gib": 0.6,
                "kv_kib_por_token": 12, "motores": {}}
        celdas = cm.celdas(spec, disponible_gib=200)
        self.assertTrue(all(celda["contexto"] <= 32768 for celda in celdas))
        self.assertIn("prefill@16384", {celda["clave"] for celda in celdas})
        self.assertEqual(cm.contexto_referencia(spec), 16384)
        pesos = cm._pesos_modelo(32768)
        self.assertEqual(pesos[("prefill", 16384)], 3.0)
        self.assertEqual(pesos[("decode", 16384)], 3.0)
        self.assertNotIn(("prefill", 131072), pesos)

    def test_metricas_128k_fallidas_son_no_concluyentes_con_su_causa(self):
        resultado = {"actual": "omlx", "contexto_max": 262144, "motores": {
            "omlx": {"estado": "medido", "estable": True, "celdas": {
                "prefill@131072": {"ok": False, "error": "URLError"},
                "decode@131072": {"ok": False, "error": "URLError"}}},
            "llamacpp": {"estado": "medido", "estable": True, "celdas": {
                "prefill@131072": {"ok": False, "error": "HTTPError"},
                "decode@131072": {"ok": False, "error": "HTTPError"}}},
        }}
        decision = cm.puntuar(resultado)
        self.assertEqual(decision["estado"], "no_concluyente")
        self.assertIn("URLError", decision["motivo"])
        self.assertIn("HTTPError", decision["motivo"])
        self.assertNotIn("sin cambio", decision["motivo"])

    def test_error_de_medicion_conserva_codigo_sin_cuerpo_ni_url(self):
        http = urllib.error.HTTPError("http://127.0.0.1/token", 503, "fallo", {}, None)
        red = urllib.error.URLError(ConnectionRefusedError(61, "fallo"))
        self.assertEqual(cm.detalle_error_medida(http), "HTTPError 503")
        self.assertEqual(cm.detalle_error_medida(red), "URLError (ConnectionRefusedError errno 61)")
        http.close()

    def test_actualizacion_de_acestep_solo_programa_modalidad_musica(self):
        catalogo = {
            "chat": {"modalidad": "texto", "motores": {
                "acestep": {"modalidad": "musica"}, "llamacpp": {"modalidad": "texto"}}},
            "musica": {"modalidad": "musica", "motores": {
                "acestep": {"modalidad": "musica"}, "llamacpp": {"modalidad": "texto"}}},
        }
        programadas = []
        with tempfile.TemporaryDirectory(prefix="a1-modalidad-") as temporal:
            with mock.patch.object(cm, "versiones_actuales", return_value={"acestep": "2"}), \
                 mock.patch.object(cm, "registrar_versiones", return_value={"acestep": "1"}), \
                 mock.patch.object(cm, "cambios", return_value={"acestep": "2"}), \
                 mock.patch.object(cm, "motores_candidatos", return_value=["acestep", "llamacpp"]), \
                 mock.patch.object(cm, "programar", side_effect=lambda ident, *a, **k:
                                   programadas.append(ident) or {"clave": f"comparativa:{ident}"}), \
                 mock.patch.object(cm, "avisar"), mock.patch.object(cm, "log"):
                cm.tras_actualizaciones(ruta_versiones=os.path.join(temporal, "versiones.json"),
                                        ruta_cola=os.path.join(temporal, "cola.json"), catalog=catalogo)
        self.assertEqual(programadas, ["musica"])


class TestActividadAvisos(unittest.TestCase):
    def test_api_expone_el_id_estable_y_la_severidad_real(self):
        from gestor_modelos import app_api, estado_sistema

        datos = {"avisos": {
            "pruebas_pesadas:agotado:h3video": {
                "texto": "MiniMax H3 necesita reintento", "desde": 1796000000,
                "severidad": "error", "origen": "pruebas_pesadas", "accion": "reintentar:h3video"}},
            "historial_avisos": [{"id": "comparativa:resultado:qwen:1", "texto": "Comparativa medida",
                                  "desde": 1795999990, "severidad": "info", "origen": "comparativa",
                                  "tipo": "resultado"}],
        }
        with mock.patch.object(estado_sistema.util, "leer_json", side_effect=lambda ruta, defecto: datos if ruta.endswith("vigilante.json") else {}):
            respuesta = app_api._despachar_sistema(["actividad", "--json"])
        eventos = {evento["id"]: evento for evento in respuesta["eventos"]}
        self.assertEqual(eventos["pruebas_pesadas:agotado:h3video"]["severidad"], "error")
        self.assertEqual(eventos["comparativa:resultado:qwen:1"]["severidad"], "info")


class TestControlAcciones(unittest.TestCase):
    def _control(self):
        ruta = next(c for c in (Path(__file__).resolve().parents[i] / "bin" / "modelos-control" for i in (3, 2)) if c.exists())
        loader = SourceFileLoader("modelos_control_a1", str(ruta))
        spec = importlib.util.spec_from_loader(loader.name, loader)
        modulo = importlib.util.module_from_spec(spec)
        loader.exec_module(modulo)
        return modulo

    def _main(self, control, argv):
        anterior = sys.argv
        try:
            sys.argv = ["modelos-control", *argv]
            return control.main()
        finally:
            sys.argv = anterior

    def test_reintentar_es_una_orden_tipada(self):
        control = self._control()
        with mock.patch("gestor_modelos.pruebas_pesadas.reintentar", return_value=True) as reintentar, \
             mock.patch.object(control, "_retirar_aviso_vigilante"):
            self.assertEqual(self._main(control, ["avisos", "reintentar", "h3video"]), 0)
        reintentar.assert_called_once_with("h3video")

    def test_el_id_que_ensena_la_actividad_tambien_vale(self):
        from gestor_modelos import estado_sistema

        clave = "pruebas_pesadas:agotado:comparativa:" + "m" * 90
        evento = estado_sistema.actividad(fuentes=lambda: [{"id": clave, "resumen": "agotada", "ahora": True}])["eventos"][0]
        self.assertEqual(evento["id"], clave, "un id cortado no serviría para resolver el aviso")
        control = self._control()
        with mock.patch("gestor_modelos.pruebas_pesadas.descartar", return_value=True) as descartar, \
             mock.patch("gestor_modelos.comparativa_motores.descartar_caso"), \
             mock.patch.object(control, "_retirar_aviso_vigilante") as retirar:
            self.assertEqual(self._main(control, ["avisos", "descartar", evento["id"]]), 0)
        descartar.assert_called_once_with(clave.removeprefix("pruebas_pesadas:agotado:"))
        retirar.assert_called_once_with(clave)

    def test_recargar_es_tipada_y_el_fallo_nombra_el_chat(self):
        control = self._control()
        resultado = {"ok": False, "motivo": "inkling-2-mini: no volvió a responder (HTTP 503)"}
        salida = io.StringIO()
        with mock.patch("gestor_modelos.pruebas_pesadas.recargar_chat", return_value=resultado) as recargar, \
             contextlib.redirect_stdout(salida):
            self.assertEqual(self._main(control, ["avisos", "recargar", "inkling-2-mini"]), 0)
        recargar.assert_called_once_with("inkling-2-mini")
        self.assertIn("inkling-2-mini", salida.getvalue())
        self.assertIn("HTTP 503", salida.getvalue())

    def test_descartar_comparativa_actualiza_su_cola(self):
        with tempfile.TemporaryDirectory(prefix="a1-descartar-comparativa-") as temporal:
            cola = os.path.join(temporal, "comparativas.json")
            cm.guardar(cola, {"casos": {"comparativa:hy4-flash": {
                "clave": "comparativa:hy4-flash", "clase": "comparativa", "modelo": "hy4-flash",
                "estado": "pendiente"}}})
            self.assertTrue(cm.descartar_caso("comparativa:hy4-flash", ruta=cola))
            self.assertEqual(cm.leer(cola, {})["casos"]["comparativa:hy4-flash"]["estado"], "descartado")

    def test_control_descartar_comparativa_la_retira_de_la_cola(self):
        control = self._control()
        with mock.patch("gestor_modelos.pruebas_pesadas.descartar", return_value=True), \
             mock.patch("gestor_modelos.comparativa_motores.descartar_caso", return_value=True) as descartar, \
             mock.patch.object(control, "_retirar_aviso_vigilante"), \
             contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(self._main(control, ["avisos", "descartar", "comparativa:hy4-flash"]), 0)
        descartar.assert_called_once_with("comparativa:hy4-flash")

    def test_reintentar_comparativa_la_devuelve_a_pendiente(self):
        with tempfile.TemporaryDirectory(prefix="a1-reintentar-comparativa-") as temporal:
            cola = os.path.join(temporal, "comparativas.json")
            clave = "comparativa:hy4-flash"
            cm.guardar(cola, {"casos": {clave: {"clave": clave, "clase": "comparativa", "modelo": "hy4-flash",
                                                "motores": ["llamacpp", "omlx"], "estado": "descartado",
                                                "terminado": 1000}}})
            self.assertTrue(cm.reintentar_caso(clave, ruta=cola))
            self.assertIn(clave, cm.casos(ruta=cola))
            self.assertNotIn("terminado", cm.leer(cola, {})["casos"][clave])

    def test_reintentar_comparativa_en_curso_no_se_toca(self):
        with tempfile.TemporaryDirectory(prefix="a1-reintentar-curso-") as temporal:
            cola = os.path.join(temporal, "comparativas.json")
            clave = "comparativa:hy4-flash"
            cm.guardar(cola, {"casos": {clave: {"clave": clave, "clase": "comparativa", "modelo": "hy4-flash",
                                                "motores": ["llamacpp", "omlx"], "estado": "en_curso"}}})
            self.assertFalse(cm.reintentar_caso(clave, ruta=cola))
            self.assertEqual(cm.leer(cola, {})["casos"][clave]["estado"], "en_curso")

    def test_control_reintentar_comparativa_reabre_su_cola(self):
        control = self._control()
        with mock.patch("gestor_modelos.pruebas_pesadas.reintentar", return_value=True), \
             mock.patch.object(control, "_retirar_aviso_vigilante"), \
             mock.patch("gestor_modelos.comparativa_motores.reintentar_caso", return_value=True) as reabrir, \
             mock.patch("gestor_modelos.comparativa_motores.descartar_caso") as descartar, \
             contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(self._main(control, ["avisos", "reintentar", "comparativa:hy4-flash"]), 0)
        reabrir.assert_called_once_with("comparativa:hy4-flash")
        descartar.assert_not_called()

    def test_control_reintentar_caso_que_no_es_comparativa_no_toca_la_cola(self):
        control = self._control()
        with mock.patch("gestor_modelos.pruebas_pesadas.reintentar", return_value=True), \
             mock.patch.object(control, "_retirar_aviso_vigilante"), \
             mock.patch("gestor_modelos.comparativa_motores.reintentar_caso") as reabrir, \
             contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(self._main(control, ["avisos", "reintentar", "h3video"]), 0)
        reabrir.assert_not_called()


if __name__ == "__main__":
    unittest.main(verbosity=2)
