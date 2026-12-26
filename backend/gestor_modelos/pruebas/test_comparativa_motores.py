"""Comparativa automática de motores de chat.

Todo con datos simulados: ni se arranca un motor, ni se mide de verdad, ni se escribe fuera del directorio
temporal. Comprueba la detección de versiones cambiadas, los motores candidatos, la matriz de celdas y su
filtro por memoria, la lectura del streaming, la puntuación y la decisión (margen, estabilidad, visión,
contexto), la cola idempotente, la aplicación con vuelta atrás y el gancho del mantenedor.
"""

from __future__ import annotations

import contextlib
import os
import shutil
import sys
import tempfile
import time
import unittest
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos import comparativa_motores as cm  # noqa: E402
from gestor_modelos import pruebas_pesadas as pp  # noqa: E402


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="comparativa-", dir=rutas.NVME_PRUEBAS)
        rutas_fake = {"DIR": self.tmp, "COLA": f"{self.tmp}/cola.json", "VERSIONES": f"{self.tmp}/versiones.json",
                 "CAMBIOS": f"{self.tmp}/cambios.json", "AUDIT": f"{self.tmp}/audit.jsonl",
                 "AVISOS": f"{self.tmp}/avisos.json", "LOG": f"{self.tmp}/log.txt",
                 "OMLX_MODELOS": f"{self.tmp}/omlx-settings.json"}
        self.parches = [mock.patch.object(cm, k, v) for k, v in rutas_fake.items()]
        for p in self.parches:
            p.start()
        self.addCleanup(self._soltar)
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def _soltar(self):
        for p in reversed(self.parches):
            p.stop()


BIN = os.path.abspath(__file__)


def spec_dos_motores(*, vision=True, pesos=(18.8, 17.5)):
    return {
        "motor": "mtplx", "motor_elegido": "mtplx", "vision": vision, "contexto": 262144,
        "pesos_gib": pesos[0], "kv_kib_por_token": 192,
        "motores": {
            "mtplx": {"motor": "mtplx", "binario": BIN, "ruta": "/pesos/inkling",
                      "pesos_gib": pesos[0], "kv_kib_por_token": 192},
            "omlx": {"motor": "omlx", "binario": BIN, "ruta": "/pesos/inkling",
                     "pesos_gib": pesos[1], "kv_kib_por_token": 192},
        },
    }


def engine(decode4=100, decode128=50, prefill128=2000, conc2=150, conc8=180, ctx=262144,
           estable=True, vision=True, estado="medido", motivo=""):
    celdas = {"prefill@4096": {"prefill_tok_s": prefill128 * 2, "disponible_gib": 60, "contexto": 4096},
              "decode@4096": {"decode_tok_s": decode4, "disponible_gib": 60, "contexto": 4096},
              "prefill@16384": {"prefill_tok_s": prefill128 * 1.5, "disponible_gib": 55, "contexto": 16384},
              "decode@16384": {"decode_tok_s": decode4 * 0.8, "disponible_gib": 55, "contexto": 16384},
              "prefill@131072": {"prefill_tok_s": prefill128, "disponible_gib": 40, "contexto": 131072},
              "decode@131072": {"decode_tok_s": decode128, "disponible_gib": 40, "contexto": 131072},
              "prefill@262144": {"prefill_tok_s": prefill128 * 0.8, "disponible_gib": 20, "contexto": 262144},
              "decode@262144": {"decode_tok_s": decode128 * 0.8, "disponible_gib": 20, "contexto": 262144},
              "conc2@16384": {"decode_tok_s": conc2, "disponible_gib": 40, "contexto": 16384},
              "conc8@16384": {"decode_tok_s": conc8, "disponible_gib": 30, "contexto": 16384}}
    for clave in [k for k in celdas if k.startswith("prefill@") or k.startswith("decode@")]:
        if int(clave.split("@")[1]) > ctx:
            celdas.pop(clave)
    return {"motor": "x", "estado": estado, "estable": estable, "motivo": motivo, "celdas": celdas,
            "memoria": {"por_contexto": {str(ctx): {"rss_gib": 40, "disponible_gib": 20}}},
            "vision": {"estado": "apto" if vision else "no_apto", "aciertos": 24 if vision else 3, "total": 24}}


class TestVersiones(Base):
    def test_solo_cuenta_lo_que_cambio(self):
        self.assertEqual(cm.cambios({"omlx": "0.8.3", "mtplx": "2.13.3"},
                                    {"omlx": "0.8.4", "mtplx": "2.13.3", "llamacpp": "b12777"}),
                         {"omlx": "0.8.4", "llamacpp": "b12777"})
        self.assertEqual(cm.cambios({"omlx": "0.8.4"}, {"omlx": "0.8.4"}), {})

    def test_los_enlaces_mandan_sobre_el_estado(self):
        estado = {"omlx": {"instalada": "0.8.4"}, "ollama": {"instalada": "v0.40.18"}}
        v = cm.versiones_actuales(estado, enlaces_fn=lambda: {"omlx": "0.8.3", "llamacpp": "b12777"})
        self.assertEqual(v["omlx"], "0.8.3")          # el enlace es lo que se ejecuta
        self.assertEqual(v["llamacpp"], "b12777")
        self.assertEqual(v["ollama"], "v0.40.18")

    def test_primera_pasada_es_linea_base(self):
        actuales = {"omlx": "0.8.4", "mtplx": "2.13.3"}
        self.assertEqual(cm.registrar_versiones(actuales, f"{self.tmp}/v.json"), {})
        self.assertEqual(cm.registrar_versiones({"omlx": "0.8.5"}, f"{self.tmp}/v.json")["omlx"], "0.8.4")


class TestCandidatos(unittest.TestCase):
    def test_filtra_bloqueados_experimentales_y_sin_binario(self):
        spec = {"motor_elegido": "omlx", "motores": {
            "omlx": {"binario": "/bin/omlx", "ruta": "/p"},
            "splash": {"binario": "/bin/splash", "ruta": "/p", "bloqueo": "https://issue"},
            "atomic": {"binario": "/bin/atomic", "pesos": "/p", "experimental": True},
            "mtplx": {"binario": "/bin/mtplx", "ruta": "/p"},
            "ollama": {"binario": "/bin/ollama", "modelo_ollama": "inkling"},
            "llamacpp": {"binario": "/bin/ausente", "pesos": "/p"},
        }}
        self.assertEqual(cm.motores_candidatos(spec, existe=lambda p: p != "/bin/ausente"),
                         ["omlx", "mtplx", "ollama"])

    def test_el_actual_va_primero(self):
        spec = spec_dos_motores()
        spec["motor_elegido"] = "omlx"
        self.assertEqual(cm.motores_candidatos(spec, existe=lambda p: True)[0], "omlx")


class TestMatriz(Base):
    def test_celdas_de_la_matriz(self):
        celdas = cm.celdas(spec_dos_motores(), disponible_gib=200)
        claves = {c["clave"] for c in celdas}
        self.assertEqual(len(celdas), 10)
        for ctx in (4096, 16384, 131072, 262144):
            self.assertIn(f"prefill@{ctx}", claves)
            self.assertIn(f"decode@{ctx}", claves)
        self.assertIn("conc2@16384", claves)
        self.assertIn("conc8@16384", claves)
        self.assertTrue(all(c["cabe"] for c in celdas))

    def test_filtra_por_memoria(self):
        celdas = {c["clave"]: c for c in cm.celdas(spec_dos_motores(), disponible_gib=45)}
        self.assertFalse(celdas["prefill@262144"]["cabe"])
        self.assertTrue(celdas["decode@4096"]["cabe"])

    def test_la_ventana_pide_lo_del_peor_motor(self):
        memoria = cm.memoria_caso(spec_dos_motores(pesos=(20.0, 8.0)))
        esperado = round(20.0 + 262144 * 192 / 2 ** 20 + 4.0, 1)
        self.assertEqual(memoria["subida_gib"], esperado)
        self.assertGreaterEqual(memoria["margen_gib"], 8.0)


class TestStreaming(unittest.TestCase):
    def test_ttft_tokens_y_texto(self):
        lineas = [b'data: {"choices":[{"delta":{"content":"Hola"}}]}\n',
                  b'data: {"choices":[{"delta":{"content":" mundo"}}]}\n',
                  b'data: {"usage":{"prompt_tokens":2048,"completion_tokens":2}}\n',
                  b"data: [DONE]\n"]
        reloj = iter([0.0, 0.5, 1.5, 2.0])
        r = cm.leer_stream(lineas, reloj=lambda: next(reloj))
        self.assertEqual(r["ttft_s"], 0.5)          # primera llamada al reloj (0,5) menos t0 (0,0)
        self.assertEqual(r["completion_tokens"], 2)
        self.assertEqual(r["prompt_tokens"], 2048)
        self.assertEqual(r["texto"], "Hola mundo")


class TestPuntuacion(unittest.TestCase):
    def resultado(self, **motores):
        actual = motores.pop("actual", "mtplx")
        return {"modelo": "inkling-2-mini", "actual": actual, "vision_requerida": True,
                "motores": {m: engine(**kw) for m, kw in motores.items()} | {
                    actual: engine(**motores.get(actual, {})) if actual not in motores else engine()}}

    def test_gana_el_mejor_con_margen(self):
        r = {"modelo": "inkling", "actual": "mtplx", "vision_requerida": True, "motores": {
            "mtplx": engine(decode4=80, decode128=40, prefill128=1500, conc2=100, conc8=120),
            "omlx": engine(decode4=120, decode128=70, prefill128=3000, conc2=180, conc8=220)}}
        d = cm.puntuar(r, "mtplx")
        self.assertEqual(d["ganador"], "omlx")
        self.assertEqual(d["contexto"], 262144)
        self.assertIn("omlx", d["motivo"])

    def test_sin_margen_no_se_cambia(self):
        r = {"modelo": "inkling", "actual": "mtplx", "motores": {
            "mtplx": engine(), "omlx": engine(decode4=101, decode128=50.5, prefill128=2020)}}
        self.assertIsNone(cm.puntuar(r, "mtplx")["ganador"])

    def test_la_inestabilidad_descalifica(self):
        r = {"modelo": "inkling", "actual": "mtplx", "motores": {
            "mtplx": engine(), "omlx": engine(decode4=300, decode128=200, prefill128=5000,
                                              estable=False, motivo="memoria")}}
        d = cm.puntuar(r, "mtplx")
        self.assertIsNone(d["ganador"])
        self.assertIn("inestable", d["motivo"])

    def test_no_se_pierde_la_vision(self):
        r = {"modelo": "inkling", "actual": "mtplx", "vision_requerida": True, "motores": {
            "mtplx": engine(vision=True), "omlx": engine(decode4=300, decode128=200, prefill128=5000, vision=False)}}
        d = cm.puntuar(r, "mtplx")
        self.assertIsNone(d["ganador"])
        self.assertIn("acertó 3 de 24", d["motivo"])

    def test_contexto_insuficiente(self):
        r = {"modelo": "inkling", "actual": "mtplx", "motores": {
            "mtplx": engine(ctx=262144), "omlx": engine(decode4=300, decode128=200, prefill128=5000, ctx=65536)}}
        self.assertIsNone(cm.puntuar(r, "mtplx")["ganador"])

    def test_si_gana_el_actual_no_hay_cambio(self):
        r = {"modelo": "inkling", "actual": "omlx", "motores": {"mtplx": engine(decode4=80), "omlx": engine()}}
        d = cm.puntuar(r, "omlx")
        self.assertIsNone(d["ganador"])
        self.assertIn("sigue siendo el mejor", d["motivo"])

    def test_falta_128k_descalifica(self):
        datos = engine()
        datos["celdas"].pop("decode@131072")
        datos["celdas"].pop("prefill@131072")
        r = {"modelo": "inkling", "actual": "mtplx", "motores": {"mtplx": engine(), "omlx": datos}}
        self.assertIsNone(cm.puntuar(r, "mtplx")["ganador"])


class TestCola(Base):
    def test_programar_es_idempotente(self):
        catalog = {"inkling-2-mini": spec_dos_motores()}
        uno = cm.programar("inkling-2-mini", "omlx 0.8.4", catalog=catalog)
        dos = cm.programar("inkling-2-mini", "omlx 0.8.4", catalog=catalog)
        self.assertEqual(uno["clave"], dos["clave"])
        self.assertEqual(list(cm.casos()), ["comparativa:inkling-2-mini"])
        self.assertEqual(cm.casos()["comparativa:inkling-2-mini"]["motores"], ["mtplx", "omlx"])
        self.assertGreaterEqual(cm.casos()["comparativa:inkling-2-mini"]["subida_gib"], 60)
        cm.consumir(cm.casos()["comparativa:inkling-2-mini"], {"resumen": "ok"})
        self.assertEqual(cm.casos(), {})

    def test_sin_dos_motores_no_se_programa(self):
        catalog = {"uno": {"motores": {"omlx": {"binario": "/bin/omlx", "ruta": "/p"}}}}
        self.assertIsNone(cm.programar("uno", "motivo", catalog=catalog))

    def test_lo_que_esta_en_curso_no_se_pisa(self):
        cm.guardar(cm.COLA, {"casos": {"comparativa:x": {"clave": "comparativa:x", "estado": "en_curso",
                                                         "motores": ["a", "b"]}}})
        caso = cm.programar("x", "nuevo", catalog={"x": spec_dos_motores()})
        self.assertEqual(caso["estado"], "en_curso")


class TestMantenedor(Base):
    def test_tras_una_actualizacion_programa_y_avisa(self):
        catalog = {"inkling-2-mini": spec_dos_motores()}
        avisos = []
        with mock.patch.object(cm, "versiones_actuales", return_value={"omlx": "0.8.3", "mtplx": "2.13.3"}):
            r = cm.tras_actualizaciones(catalog=catalog, guardar_fn=lambda c, t: avisos.append(t))
        self.assertEqual(r["programadas"], [])
        self.assertIn("línea base", r["motivo"])
        with mock.patch.object(cm, "versiones_actuales", return_value={"omlx": "0.8.4", "mtplx": "2.13.3"}):
            r = cm.tras_actualizaciones(catalog=catalog, guardar_fn=lambda c, t: avisos.append(t))
        self.assertEqual(r["programadas"], ["comparativa:inkling-2-mini"])
        self.assertIn("omlx", r["cambiados"])
        self.assertIn("Comparativa programada", avisos[-1])
        with mock.patch.object(cm, "versiones_actuales", return_value={"omlx": "0.8.4", "mtplx": "2.13.3"}):
            r = cm.tras_actualizaciones(catalog=catalog, guardar_fn=lambda c, t: avisos.append(t))
        self.assertEqual(r["programadas"], [])


class TestAplicar(Base):
    def test_aplica_y_deja_el_cambio_activo(self):
        comandos, avisos = [], []
        with (mock.patch.object(cm, "sprint", side_effect=lambda cmd, timeout=900: (comandos.append(cmd), (True, ""))[1]),
              mock.patch.object(cm, "asegurar_omlx"),
              mock.patch.object(cm, "avisar", side_effect=lambda c, t: avisos.append(t))):
            r = cm.aplicar("inkling-2-mini", "omlx", 262144,
                           {"motor": "mtplx", "contexto": 262144}, responder=lambda ident: {"ok": True})
        self.assertEqual(r["estado"], "aplicado")
        # El fallback llama al CLI con el contrato «motor <id> <nuevo> <esperado> <origen>» (len 5). Aquí se
        # comprueba el CONTRATO que `aplicar` entrega al CLI (sprint está doblado); el COMPORTAMIENTO (el
        # compare-and-swap rechaza un esperado distinto y un pin de usuario no se pisa) se prueba punta a
        # punta contra el CLI real en test_fallback_hardware.py::TestPuntaAPuntaCLI.
        self.assertEqual([c[1] for c in comandos], ["motor", "contexto", "cargar"])
        contrato = comandos[0]
        self.assertEqual(contrato[:3], [cm.CONTROL, "motor", "inkling-2-mini"])
        self.assertEqual(contrato[3], "omlx")     # el motor nuevo
        self.assertEqual(contrato[4], "mtplx")    # compare-and-swap: el motor de origen
        self.assertEqual(contrato[5], "auto")     # origen: lo eligió Brida, no el usuario
        self.assertEqual(cm.cambio_activo("inkling-2-mini")["motor"], "omlx")
        # «Cambio:» deja de notificar por su cuenta; el aviso que ve el usuario es «fallback:<id>».
        self.assertEqual(avisos, [])

    def test_si_no_responde_vuelve_atras(self):
        comandos, reversiones = [], []

        def sprint(cmd, timeout=900):
            comandos.append(cmd)
            return True, ""

        with (mock.patch.object(cm, "sprint", side_effect=sprint),
              mock.patch.object(cm, "asegurar_omlx"),
              mock.patch.object(cm, "revertir", side_effect=lambda *a: reversiones.append(a) or {"estado": "revertido"}),
              mock.patch.object(cm, "avisar")):
            r = cm.aplicar("inkling-2-mini", "omlx", 262144,
                           {"motor": "mtplx", "contexto": 131072}, responder=lambda ident: {"ok": False})
        self.assertEqual(r["estado"], "revertido")
        self.assertEqual(reversiones[0][1], {"motor": "mtplx", "contexto": 131072})

    def test_el_vigilante_revierte_si_el_servicio_no_responde(self):
        cm.guardar(cm.CAMBIOS, {"inkling-2-mini": {
            "motor": "omlx", "contexto": 262144, "estado": "activo", "hasta": time.time() + 600,
            "anterior": {"motor": "mtplx", "contexto": 131072}}})
        avisos = []
        with (mock.patch.object(cm, "avisar", side_effect=lambda *a: avisos.append(a)),
              mock.patch.object(cm, "revertir", return_value={"estado": "revertido", "ok": True}) as rev):
            salida = cm.vigilar_cambios(responder=lambda ident: {"ok": False})
        self.assertEqual(salida[0]["estado"], "revertido")
        self.assertIn("vuelto a mtplx", avisos[0][1])
        rev.assert_called_once()

    def test_el_vigilante_no_anuncia_una_vuelta_ya_aplicada(self):
        cm.guardar(cm.CAMBIOS, {"inkling-2-mini": {
            "motor": "omlx", "contexto": 262144, "estado": "activo", "hasta": time.time() + 600,
            "anterior": {"motor": "mtplx", "contexto": 131072}}})
        avisos = []
        with (mock.patch.object(cm, "avisar", side_effect=lambda *a: avisos.append(a)),
              mock.patch.object(cm, "revertir", return_value={
                  "estado": "revertido", "ok": True, "sin_cambio": True}) as rev):
            salida = cm.vigilar_cambios(responder=lambda ident: {"ok": False})
        self.assertTrue(salida[0]["sin_cambio"])
        self.assertEqual(len(avisos), 1)
        self.assertIn("ya estaba aplicada", avisos[0][1])
        self.assertNotIn("vuelto a", avisos[0][1])
        rev.assert_called_once()

    def test_el_vigilante_no_anuncia_vuelta_confirmada_si_cas_falla(self):
        cm.guardar(cm.CAMBIOS, {"inkling-2-mini": {
            "motor": "omlx", "contexto": 262144, "estado": "activo", "hasta": time.time() + 600,
            "anterior": {"motor": "mtplx", "contexto": 131072}}})
        avisos = []
        with (mock.patch.object(cm, "avisar", side_effect=lambda *a: avisos.append(a)),
              mock.patch.object(cm, "revertir", return_value={"estado": "revertido", "ok": False})):
            salida = cm.vigilar_cambios(responder=lambda ident: {"ok": False})
        self.assertFalse(salida[0]["ok"])
        self.assertIn("no se pudo confirmar la vuelta a mtplx", avisos[0][1])
        self.assertNotIn("vuelto a", avisos[0][1])

    def test_el_vigilante_confirma_al_final_de_la_ventana(self):
        cm.guardar(cm.CAMBIOS, {"inkling-2-mini": {
            "motor": "omlx", "contexto": 262144, "estado": "activo", "hasta": time.time() - 1,
            "anterior": {"motor": "mtplx", "contexto": 262144}}})
        with mock.patch.object(cm, "avisar"):
            salida = cm.vigilar_cambios(responder=lambda ident: {"ok": True})
        self.assertEqual(salida[0]["estado"], "confirmado")
        self.assertIsNone(cm.cambio_activo("inkling-2-mini"))


class TestIntegracion(Base):
    def test_el_plan_vivo_anade_las_comparativas(self):
        caso = {"clave": "comparativa:inkling-2-mini", "clase": "comparativa", "modelo": "inkling-2-mini",
                "nombre": "Comparativa", "motores": ["mtplx", "omlx"], "subida_gib": 70.0,
                "margen_gib": 8.0, "pico_gib": 70.0, "limite_s": 3600, "estado": "pendiente"}
        with mock.patch.object(cm, "casos", return_value={"comparativa:inkling-2-mini": caso}):
            plan = pp.plan_vivo()
        self.assertIn("magnitude", plan)
        self.assertIn("comparativa:inkling-2-mini", plan)
        self.assertEqual(pp.elegir({}, plan=plan),
                         ["magnitude", "wan14b", "wan5b", "h3video", "idol3d", "comparativa:inkling-2-mini"])
        self.assertEqual(pp.ventana({"total_gib": 128, "wired_gib": 4, "disponible_gib": 120,
                                     "margen_gib": 8, "presion": 1},
                                    casos=["comparativa:inkling-2-mini"], plan=plan)["ok"], True)

    def test_ejecutar_caso_mide_decide_aplica_y_consume(self):
        caso = cm.programar("inkling-2-mini", "omlx 0.8.4", catalog={"inkling-2-mini": spec_dos_motores()})
        medidos = {"mtplx": engine(decode4=80, decode128=40, prefill128=1500),
                   "omlx": engine(decode4=140, decode128=90, prefill128=3500)}
        aplicados, avisos = [], []
        with (mock.patch.object(cm, "medir_motor", side_effect=lambda ident, spec, motor: medidos[motor]),
              mock.patch.object(cm, "aplicar", side_effect=lambda *a: aplicados.append(a) or {"estado": "aplicado"}),
              mock.patch.object(cm.evidencia_motores, "identidad", return_value={"binario": "b", "modelo": "m"}),
              mock.patch.object(cm, "avisar", side_effect=lambda c, t: avisos.append(t)),
              # ejecutar_caso valida el contexto antes de aplicar; la guardia de memoria
              # (--prever) es la frontera externa: aquí admite todos los contextos candidatos.
              mock.patch.object(cm, "_prever_memoria",
                                side_effect=lambda entrada: {"estado": "ok", "evaluaciones": [
                                    {"contexto": c, "veredicto": "cabe"} for c in entrada["contextos"]]})):
            r = cm.ejecutar_caso(caso, catalog={"inkling-2-mini": spec_dos_motores()},
                                 chats_fn=lambda: [])
        self.assertEqual(r["resultado"], "medido")
        self.assertEqual(aplicados[0][1], "omlx")
        self.assertEqual(cm.casos(), {})            # consumida
        self.assertIn("omlx", avisos[-1])

    def comparar(self, medidas, ocupado=lambda n: None, motores=None, candidatos=("mtplx", "omlx")):
        """Ejecuta una comparativa: qué motores mide, cómo acaba, a cuál cambia y si sigue en la cola."""
        spec = spec_dos_motores(vision=False)
        caso = cm.programar("inkling-2-mini", "prueba", catalog={"inkling-2-mini": spec}, pedida=True)
        caso["motores"] = motores or caso["motores"]
        vueltas, medidos, aplicar = [], [], mock.Mock(return_value={"estado": "aplicado"})

        @contextlib.contextmanager
        def turno():
            vueltas.append(1)
            yield ocupado(len(vueltas))

        with mock.patch.object(cm.motores_prueba, "turno", turno), \
                mock.patch.object(cm.evidencia_motores, "identidad", return_value={"binario": "b", "modelo": "m"}), \
                mock.patch.object(cm, "motores_candidatos", lambda *a, **k: list(candidatos)):
            r = cm.ejecutar_caso(caso, catalog={"inkling-2-mini": spec}, chats_fn=lambda: [], avisar_fn=lambda *a: None,
                                 medir_fn=lambda _i, _s, motor: medidos.append(motor) or medidas[motor],
                                 aplicar_fn=aplicar, contexto_fn=lambda *a: 131072)
        return medidos, r["resultado"], [ll.args[1] for ll in aplicar.call_args_list], bool(cm.casos())

    def test_sin_medir_el_motor_en_uso_no_se_cambia(self):
        lento, rapido = engine(decode4=80, decode128=40, prefill128=1500), engine(decode4=140, decode128=90, prefill128=3500)
        medidas = {"mtplx": lento, "omlx": rapido}
        self.assertEqual(self.comparar(medidas), (["mtplx", "omlx"], "medido", ["omlx"], False))
        aplazada = lambda *medidos: (list(medidos), "aplazado", [], True)  # noqa: E731
        self.assertEqual(self.comparar(medidas, lambda n: "hay otra prueba" if n == 1 else None), aplazada())
        self.assertEqual(self.comparar(medidas, lambda n: "hay otra prueba" if n == 2 else None), aplazada("mtplx"))
        sin_memoria = {"estado": "fallo", "ajeno": True, "motivo": "no cabe ninguna celda"}
        self.assertEqual(self.comparar({**medidas, "mtplx": sin_memoria}), aplazada("mtplx"))
        # Encolada cuando se usaba otro motor: el de ahora entra el primero o, si no se puede medir, no se cambia.
        self.assertEqual(self.comparar(medidas, motores=["omlx"]), (["mtplx", "omlx"], "medido", ["omlx"], False))
        self.assertEqual(self.comparar(medidas, motores=["omlx"], candidatos=("omlx", "otro"))[1:], ("medido", [], False))

    def test_almacenamiento_no_conectado_no_inicia_medicion(self):
        arrancar = mock.Mock()
        medir = mock.Mock()
        r = cm.medir_motor("inkling-2-mini", spec_dos_motores(vision=False), "mtplx",
                           almacenamiento_conectado_fn=lambda: False,
                           arrancar=arrancar, medir=medir)
        self.assertEqual(r["estado"], "fallo")
        self.assertIn("No encuentro la carpeta de modelos en este Mac", r["motivo"])
        arrancar.assert_not_called()
        medir.assert_not_called()

    def test_anota_b28_lo_medido_por_motor(self):
        class Proc:
            pid = 1234

            def poll(self):
                return None

        anotados = []
        muestras = {"n": 0}

        def huella(_pid, _motor):
            muestras["n"] += 1
            return 20.0 if muestras["n"] == 1 else 22.0

        with (mock.patch.object(cm, "_get", return_value={"data": [{"id": "x"}]}),
              mock.patch.object(cm.causas_ajenas, "puerto_libre", return_value=8899),
              mock.patch.object(cm.causas_ajenas.Vigia, "atiende", return_value=True)):
            r = cm.medir_motor("inkling-2-mini", spec_dos_motores(vision=False), "mtplx",
                               arrancar=lambda *a: Proc(),
                               parar=lambda p: None, dormir=lambda s: None,
                               medir=lambda *a: {"decode_tok_s": 50, "prefill_tok_s": 1000},
                               memoria_fn=lambda: {"disponible_gib": 60}, rss_fn=lambda pid: 40.0,
                               huella_fn=huella, anotar_fn=lambda *a: anotados.append(a),
                               almacenamiento_conectado_fn=lambda: True)
        self.assertEqual(r["estado"], "medido")
        self.assertEqual(len(anotados), 1)
        ident, motor, spec_motor, carga, huellas = anotados[0]
        self.assertEqual((ident, motor), ("inkling-2-mini", "mtplx"))
        self.assertEqual(spec_motor["contexto"], 262144)     # la capacidad va por contexto configurado
        self.assertEqual(carga, 20.0)
        self.assertTrue(all(h == 22.0 for h in huellas))

    def test_un_chat_cargado_aplaza_sin_consumir(self):
        caso = cm.programar("inkling-2-mini", "prueba", catalog={"inkling-2-mini": spec_dos_motores()})
        medidos = []
        with (mock.patch.object(cm, "medir_motor", side_effect=lambda *a: medidos.append(a) or engine()),
              mock.patch.object(cm, "aplicar", side_effect=lambda *a: self.fail("no se aplica")),
              mock.patch.object(cm, "avisar")):
            r = cm.ejecutar_caso(caso, catalog={"inkling-2-mini": spec_dos_motores()},
                                 chats_fn=lambda: ["inkling-2-mini"])
        self.assertEqual(r["resultado"], "aplazado")
        self.assertEqual(medidos, [])
        self.assertIn("comparativa:inkling-2-mini", cm.casos())   # sigue en la cola para otra ventana


if __name__ == "__main__":
    unittest.main()
