# portabilidad: fixture sintético — modelos, medidas y audios inventados; nada llega a un motor ni a un modelo real
"""La voz y el dictado se eligen por medida: orden de elección, sesión de dictado por relectura, banco y servicio."""
from __future__ import annotations

import array
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
MODULO = "gestor_modelos.pruebas.test_voz_eleccion_banco"


def recurso(familia: str, repo: str, gb: float, *, idiomas=(), voces=()) -> dict:
    return {"id": f"hf:{repo}@{'a' * 40}", "nombre": repo, "motor": "mlx-audio", "familia": familia,
            "bytes": int(gb * 10 ** 9), "idiomas": list(idiomas), "voces": list(voces)}


QWEN = recurso("qwen3_tts_custom", "mlx-community/Qwen3-TTS", 4.5, idiomas=("auto", "spanish", "english", "chinese"),
               voces=("ryan", "aiden", "serena"))
PHONON_EN = recurso("gradium_phonon_tts", "gradium/phonon-en", 1.0, idiomas=("en",), voces=("Tilly",))
PHONON_ES = recurso("gradium_phonon_tts", "gradium/phonon-es", 1.0, idiomas=("es",), voces=("default",))
KOKORO = recurso("kokoro", "mlx-community/Kokoro", 0.3, idiomas=("e", "f"), voces=("af_heart", "ef_dora", "em_alex"))
ASR = recurso("qwen3_asr", "mlx-community/Qwen3-ASR", 2.5)
VOXTRAL = recurso("voxtral_realtime", "mlx-community/Voxtral", 8.0)


@unittest.skipIf(INTERNO, "ya estamos dentro")
class TestEnSubproceso(unittest.TestCase):
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", MODULO], cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-voces-"), "GESTOR_TEST_INTERNO": "1",
                                "PYTHONDONTWRITEBYTECODE": "1", "BRIDA_IDIOMA_ORDEN": "es"})
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-4000:])
        corridas = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        self.assertGreater(int(corridas.group(1)) if corridas else 0, 10, r.stderr[-2000:])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class Base(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import rutas, util, voz_banco, voz_eleccion, voz_servicio
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.rutas, self.util = rutas, util
        self.e, self.b, self.v = voz_eleccion, voz_banco, voz_servicio
        for nombre in (voz_eleccion.ELECCION, voz_eleccion.MEDIDAS, "voz-servicio.json"):
            if os.path.exists(rutas.estado(nombre)):
                os.unlink(rutas.estado(nombre))
        self.parchear(voz_eleccion, "_version_motor", lambda: "0.6.12")

    def parchear(self, objeto, nombre, valor):
        p = parches_motores.parchear(objeto, nombre, valor)
        p.start()
        self.addCleanup(p.stop)

    def medir(self, version="0.6.12", **filas):
        """`filas`: nombre → (uso, recurso, error, espera_s) en español."""
        self.util.guardar_json(self.rutas.estado(self.e.MEDIDAS), {
            "medido": "2026-12-22 10:00:00", "motor_version": version,
            "modelos": [{"uso": uso, "modelo": r["id"], "idiomas": {"es": {"error": error, "espera_s": espera}}}
                        for uso, r, error, espera in filas.values()]})


class TestEleccion(Base):
    def elegir(self, uso, *recursos, idioma="es"):
        return self.e.elegir(uso, recursos=list(recursos), idioma=idioma)

    def test_la_partida_es_qwen_en_voz_y_en_dictado(self):
        voz = self.elegir("tts", KOKORO, PHONON_ES, QWEN)
        self.assertEqual((voz["alias"], voz["voz"], voz["idioma"], voz["motivo"]),
                         ("qwen3-tts", "serena", "auto", "partida"))
        dictado = self.elegir("dictado", VOXTRAL, ASR)
        self.assertEqual((dictado["alias"], dictado["motivo"]), ("qwen3-asr", "partida"))
        self.assertIsNone(self.elegir("dictado"))

    def test_kokoro_no_gana_por_rapido(self):
        self.medir(q=("tts", QWEN, 0.05, 1.4), k=("tts", KOKORO, 0.01, 0.1))
        self.assertEqual(self.elegir("tts", KOKORO, QWEN)["alias"], "qwen3-tts")

    def test_kokoro_solo_sin_otra_voz_o_si_se_elige(self):
        self.assertEqual(self.elegir("tts", KOKORO)["motivo"], "reserva")
        self.assertEqual(self.elegir("tts", KOKORO)["voces"], ["ef_dora", "em_alex"])
        self.assertEqual(self.elegir("tts", KOKORO, PHONON_EN)["alias"], "kokoro", "Phonon en inglés no habla español")
        self.assertEqual(self.elegir("tts", KOKORO, PHONON_EN, idioma="en")["alias"], "phonon")
        self.e.guardar({"version_contrato": 1, "uso": "tts", "modelo": KOKORO["id"], "voz": "em_alex"},
                       recursos=[KOKORO, QWEN])
        elegida = self.elegir("tts", KOKORO, QWEN)
        self.assertEqual((elegida["alias"], elegida["voz"], elegida["motivo"]), ("kokoro", "em_alex", "persona"))
        self.assertEqual(self.elegir("tts", QWEN)["motivo"], "partida", "la elegida ya no está instalada")

    def test_una_medida_mejor_desplaza_a_la_partida(self):
        self.medir(q=("tts", QWEN, 0.12, 1.0), p=("tts", PHONON_ES, 0.03, 0.9))
        elegida = self.elegir("tts", QWEN, PHONON_ES)
        self.assertEqual((elegida["alias"], elegida["motivo"]), ("phonon", "medida"))

    def test_empate_de_error_lo_decide_la_espera(self):
        self.medir(q=("tts", QWEN, 0.04, 1.6), p=("tts", PHONON_ES, 0.05, 0.4))
        self.assertEqual(self.elegir("tts", QWEN, PHONON_ES)["alias"], "phonon")

    def test_sin_medir_la_partida_o_con_medida_caducada_no_se_mueve(self):
        self.medir(p=("tts", PHONON_ES, 0.0, 0.1))
        self.assertEqual(self.elegir("tts", QWEN, PHONON_ES)["motivo"], "partida")
        self.medir("0.6.10", q=("tts", QWEN, 0.12, 1.0), p=("tts", PHONON_ES, 0.03, 0.9))
        self.assertEqual(self.elegir("tts", QWEN, PHONON_ES)["motivo"], "partida")
        self.medir(q=("tts", QWEN, 0.12, 1.0), p=("tts", PHONON_ES, 0.03, 9.0))
        self.assertEqual(self.elegir("tts", QWEN, PHONON_ES)["alias"], "qwen3-tts", "nueve segundos de espera no valen")

    def test_guardar_rechaza_lo_que_no_esta(self):
        for datos in (None, {"version_contrato": 1, "uso": "tts"}, {"version_contrato": 1, "uso": "x", "modelo": None}):
            self.assertEqual(self.e.guardar(datos, recursos=[QWEN])["error"]["codigo"], "entrada")
        for modelo, voz in ((KOKORO["id"], None), (ASR["id"], None), (QWEN["id"], "inventada")):
            sal = self.e.guardar({"version_contrato": 1, "uso": "tts", "modelo": modelo, "voz": voz}, recursos=[QWEN, ASR])
            self.assertIsNotNone(sal["error"])
        sal = self.e.guardar({"version_contrato": 1, "uso": "tts", "modelo": QWEN["id"], "voz": "ryan"}, recursos=[QWEN])
        self.assertEqual((sal["tts"]["elegido"]["voz"], sal["tts"]["automatico"]), ("ryan", False))
        self.assertEqual(os.stat(self.rutas.estado(self.e.ELECCION)).st_mode & 0o777, 0o600)
        sal = self.e.guardar({"version_contrato": 1, "uso": "tts", "modelo": None}, recursos=[QWEN])
        self.assertTrue(sal["tts"]["automatico"])

    def test_opciones_explica_y_ensena_medidas(self):
        self.medir(q=("tts", QWEN, 0.05, 1.4))
        sal = self.e.opciones(recursos=[QWEN, KOKORO, ASR])
        self.assertTrue(sal["medidas_vigentes"])
        self.assertEqual([f["alias"] for f in sal["tts"]["instalados"]], ["qwen3-tts", "kokoro"])
        self.assertEqual(sal["tts"]["instalados"][0]["medidas"]["es"]["espera_s"], 1.4)
        self.assertTrue(sal["tts"]["instalados"][1]["reserva"])
        self.assertTrue(sal["dictado"]["elegido"]["motivo_texto"])


class ConServicio(Base):
    def setUp(self):
        super().setUp()
        from gestor_modelos import generar, motores
        raiz = tempfile.mkdtemp(prefix="voces-", dir=self.rutas.NVME_PRUEBAS)
        self.addCleanup(__import__("shutil").rmtree, raiz, True)
        self.parchear(self.rutas, "GENERACIONES", os.path.join(raiz, "gen"))
        venv = os.path.join(raiz, "mlx-audio", ".venv", "bin")
        os.makedirs(venv)
        open(os.path.join(venv, "python"), "w").close()
        self.parchear(motores, "binario", lambda m: os.path.join(venv, "mlx_audio.server"))
        self.instalados = [QWEN, KOKORO, ASR, VOXTRAL]
        self.parchear(generar, "recursos", lambda: self.instalados)
        self.parchear(self.v, "_vivo", lambda reg: bool(reg.get("pid")))
        self.confs, self.pedidos, self.paradas = [], [], []

        def parar():   # nunca la real: mandaría SIGTERM al grupo de esta prueba
            self.paradas.append(True)
            os.unlink(self.v._estado_ruta())
            return self.v._salida("parado")
        self.parchear(self.v, "parar", parar)
        self.g = generar

    def opciones(self):
        return {"lanzar": lambda python, conf, env: self.confs.append(conf) or os.getpid(),
                "memoria": lambda b: self.pedidos.append(b) or (True, "")}


class TestServicioElegido(ConServicio):
    def test_sirve_lo_elegido_y_mide_los_dos_modelos(self):
        sal = self.v.iniciar(**self.opciones())
        self.assertEqual((sal["dictado"]["alias"], sal["tts"]["alias"], sal["tts"]["voz"]),
                         ("qwen3-asr", "qwen3-tts", "serena"))
        self.assertEqual(self.confs[0]["tiempo_real"], "qwen3-asr")
        self.assertEqual(self.confs[0]["tipos"], {"qwen3-tts": "qwen3_tts"})
        self.assertEqual(self.pedidos, [self.g.necesidad_bytes(
            {"tipo": "audio_voz", "modelo": {"bytes": ASR["bytes"] + QWEN["bytes"]}})])
        self.assertEqual(self.v.bytes_residentes(), ASR["bytes"] + QWEN["bytes"])

    def test_cambiar_de_voz_rehace_el_servicio(self):
        self.v.iniciar_tts(**self.opciones())
        self.v.iniciar_tts(**self.opciones())
        self.assertEqual((len(self.confs), len(self.paradas)), (1, 0), "con la misma elección se reutiliza")
        self.e.guardar({"version_contrato": 1, "uso": "tts", "modelo": KOKORO["id"]})
        sal = self.v.iniciar_tts(**self.opciones())
        self.assertEqual((sal["modelo_tts"], len(self.confs), len(self.paradas)), ("kokoro", 2, 1))

    def test_mientras_se_mide_nadie_corta_la_medida(self):
        from gestor_modelos import trabajos
        t = trabajos.registrar(self.b.TIPO, {})
        from gestor_modelos import procesos
        trabajos.iniciar(t["id"], pid=os.getpid(), inicio=procesos.inicio(os.getpid()))
        self.v.iniciar_banco(t["id"], self.e.ficha(ASR), None, **self.opciones())
        self.assertEqual(self.v.iniciar_tts(**self.opciones())["estado"], "aplazado")
        self.assertEqual(self.paradas, [])
        trabajos.actualizar(t["id"], estado="fallido")
        self.assertEqual(self.v.iniciar_tts(**self.opciones())["estado"], "activo", "una medida muerta no bloquea")

    def test_dictar_mientras_el_banco_arranca_dice_que_se_esta_midiendo(self):
        import threading

        from gestor_modelos import procesos, trabajos
        t = trabajos.registrar(self.b.TIPO, {})
        trabajos.iniciar(t["id"], pid=os.getpid(), inicio=procesos.inicio(os.getpid()))
        respuestas = []

        def lanzar(*_):   # el banco tiene el cerrojo y aún no ha registrado su servicio
            hilo = threading.Thread(target=lambda: respuestas.append(self.v.iniciar(**self.opciones())))
            hilo.start()
            hilo.join(10)
            return os.getpid()
        self.v.iniciar_banco(t["id"], self.e.ficha(ASR), None, **{**self.opciones(), "lanzar": lanzar})
        self.assertEqual((respuestas[0]["estado"], respuestas[0]["error"]), ("aplazado", None))
        self.assertIn("midiendo las voces", respuestas[0]["aplazado"]["motivo"])

    def test_el_banco_no_corta_a_quien_habla(self):
        self.v.iniciar(**self.opciones())
        self.assertEqual(self.v.iniciar_banco("j", self.e.ficha(ASR), None, **self.opciones())["estado"], "aplazado")
        self.assertEqual(self.paradas, [])

    def test_el_banco_espera_a_quien_esta_arrancando_la_voz(self):
        import threading

        from gestor_modelos import migracion
        tomado, soltar = threading.Event(), threading.Event()

        def arrancando():
            with migracion.cerrojo_de_arranque():
                tomado.set()
                soltar.wait(10)
        hilo = threading.Thread(target=arrancando)
        hilo.start()
        self.assertTrue(tomado.wait(10))
        threading.Timer(0.3, soltar.set).start()
        sal = self.v.iniciar_banco("j", self.e.ficha(ASR), None, **self.opciones())
        hilo.join()
        self.assertEqual((sal["estado"], sal["error"]), ("activo", None))


class TestSesionDelBanco(ConServicio):
    """La sesión de medida completa, con el servicio y el ejecutor de mentira."""

    def setUp(self):
        super().setUp()
        from gestor_modelos import procesos, trabajos
        self.t = trabajos.registrar(self.b.TIPO, {})
        trabajos.iniciar(self.t["id"], pid=os.getpid(), inicio=procesos.inicio(os.getpid()))
        self.trabajos, self.trabajo = trabajos, self.g._Trabajo(trabajos, self.t["id"])
        self.sesion = {"dictado": self.e.ficha(ASR), "medir_dictado": True, "voz": None, "idiomas_voz": []}
        real = self.v.iniciar_banco
        self.parchear(self.v, "iniciar_banco", lambda *a: real(*a, **self.opciones()))
        self.medidos = []
        self.durante = lambda: None

        def lanzar(trabajo, *_, **__):
            self.medidos.append(self.registro().get("banco"))
            trabajo.metricas_motor = {"dictado": {}}
            self.durante()
        self.parchear(self.g, "_lanzar_ejecutor", lanzar)
        self.esperas = []

    def registro(self) -> dict:
        return self.util.leer_json(self.v._estado_ruta(), None) or {}

    def medir_sesion(self, *, al_esperar=lambda: None):
        def dormir(_):
            self.esperas.append(self.trabajos.leer(self.t["id"])["meta"].get("aplazado"))
            al_esperar()
        with mock.patch.object(self.b.time, "sleep", dormir):
            return self.b._medir_sesion(self.trabajo, self.sesion, {}, 1, "/nada")

    def test_espera_a_que_la_persona_termine_y_mide_despues(self):
        self.v.iniciar(**self.opciones())
        propio = self.registro()

        def al_esperar():
            self.assertEqual((self.registro(), self.paradas, self.medidos), (propio, [], []), "su servicio sigue igual")
            if len(self.esperas) == 3:
                os.unlink(self.v._estado_ruta())   # se apagó solo
        self.medir_sesion(al_esperar=al_esperar)
        self.assertEqual(len(self.esperas), 3)
        self.assertIn("en uso", self.esperas[0]["motivo"])
        self.assertIsNone(self.trabajos.leer(self.t["id"])["meta"]["aplazado"], "al medir ya no espera")
        self.assertEqual((self.medidos, len(self.paradas)), ([self.t["id"]], 1), "solo para el suyo")

    def test_agotada_la_espera_deja_la_voz_encendida(self):
        self.v.iniciar(**self.opciones())
        propio = self.registro()
        with mock.patch.object(self.b, "ESPERA_VOZ_S", 0.0), self.assertRaises(self.b.VozEnUso):
            self.medir_sesion()
        self.assertEqual((self.registro(), self.paradas, self.medidos), (propio, [], []))

    def test_cancelar_mientras_espera_deja_la_voz_encendida(self):
        self.v.iniciar(**self.opciones())
        propio = self.registro()
        with self.assertRaises(self.g.Cancelado):
            self.medir_sesion(al_esperar=lambda: self.b.cancelar(self.t["id"]))
        self.assertEqual((self.registro(), self.paradas), (propio, []))

    def test_si_su_servicio_murio_no_para_el_que_arranco_la_persona(self):
        def durante():
            os.unlink(self.v._estado_ruta())   # el del banco murió a mitad
            self.v.iniciar(**self.opciones())
        self.durante = durante
        self.medir_sesion()
        self.assertEqual(self.paradas, [])
        self.assertIsNone(self.registro()["banco"])


class TestRelectura(unittest.TestCase):
    """`SesionPorRelectura`: dictado en vivo con un modelo que solo transcribe audios enteros."""

    def setUp(self):
        from gestor_modelos import voz_servicio_ejecutor
        self.ej = voz_servicio_ejecutor

    def sesion(self, lecturas, coste=0.0):
        self.reloj, self.leidos = [0.0], []
        pendientes = iter(lecturas)

        def transcribir(audio):
            self.leidos.append(len(audio))
            self.reloj[0] += coste
            return next(pendientes)

        def unir(trozos):
            return array.array("f", (x for t in trozos for x in t))
        return self.ej.SesionPorRelectura(transcribir, reloj=lambda: self.reloj[0], unir=unir)

    def hablar(self, sesion, segundos, nivel=0.1):
        deltas = []
        for _ in range(round(segundos * 10)):
            sesion.feed(array.array("f", [nivel] * 1600))
            self.reloj[0] += 0.1
            deltas += sesion.step(max_decode_tokens=8)
        return deltas

    def cerrar(self, sesion):
        sesion.close()
        deltas = []
        while not sesion.done:
            deltas += sesion.step(max_decode_tokens=16)
        return deltas

    def test_emite_solo_lo_confirmado_y_termina_con_el_texto_final(self):
        s = self.sesion(["Abre el", "Abre el proyecto de", "Abre el proyecto de la cocina", "Abre el proyecto de la cocina."])
        vivo = self.hablar(s, 2.4)
        self.assertEqual("".join(vivo), "Abre el proyecto de")
        self.assertEqual("".join(vivo + self.cerrar(s)), "Abre el proyecto de la cocina.")
        self.assertEqual(s.step(), [])

    def test_chino_se_confirma_por_caracteres(self):
        s = self.sesion(["打开厨", "打开厨房项", "打开厨房项目。"])
        vivo = self.hablar(s, 1.6)
        self.assertEqual("".join(vivo), "打开厨")
        self.assertEqual("".join(vivo + self.cerrar(s)), "打开厨房项目。")

    def test_una_correccion_final_no_repite_lo_enviado(self):
        self.assertEqual(self.ej.resto_por_emitir("Abre el proyecto", "Abre un proyecto nuevo"), " nuevo")
        self.assertEqual(self.ej.resto_por_emitir("Abre el", "Abre el."), ".")
        self.assertEqual(self.ej.resto_por_emitir("Abre el proyecto", "Abre"), "")

    def test_en_silencio_no_se_lee_ni_se_inventa(self):
        s = self.sesion([])
        self.assertEqual(self.hablar(s, 3, nivel=0.0005) + self.cerrar(s), [])
        self.assertEqual(self.leidos, [])

    def test_leer_no_ocupa_mas_de_un_quinto_del_tiempo(self):
        s = self.sesion(["uno"] * 50, coste=1.0)
        self.hablar(s, 20)
        self.assertLessEqual(len(self.leidos), 5)

    def test_un_turno_largo_se_cierra_en_la_pausa_y_sigue(self):
        lecturas = ["primera parte"] * 28 + ["segunda parte"] * 20
        s = self.sesion(lecturas)
        vivo = self.hablar(s, 22) + self.hablar(s, 0.1, nivel=0.01) + self.hablar(s, 3)
        self.assertLess(s._muestras, 5 * 16000, "el tramo cerrado sale de la memoria")
        s._transcribir = lambda audio: "segunda parte"
        self.assertEqual("".join(vivo + self.cerrar(s)), "primera parte segunda parte")

    def test_solo_se_adapta_quien_no_trae_sesion(self):
        class Entero:
            def generate(self, audio, *, verbose, max_tokens):
                return type("R", (), {"text": f"{max_tokens}"})()

        class Propio(Entero):
            def create_streaming_session(self, temperature=0.0):
                return "propia"
        self.assertEqual(self.ej.con_sesion(Propio()).create_streaming_session(), "propia")
        s = self.ej.con_sesion(Entero()).create_streaming_session(temperature=0.0)
        self.assertEqual(s._transcribir([0.0] * 32000), "94", "el tope de texto crece con la duración")


class TestBanco(Base):
    def corpus(self, carpeta, idiomas):
        return {i: [{"ruta": f"{carpeta}/{i}-{n}.wav", "texto": t}
                    for n, t in enumerate(self.b.FRASES[i])] for i in idiomas if i != "zh"}, {"zh": "falta la voz"}

    def resultado(self, uso, codigo, espera, oidos=None):
        frases = self.b.FRASES[codigo]
        return {"espera_s": espera, "interrupcion_s": 0.3, "fallos": 0, "peticiones": 3,
                "textos": [{"esperado": f, "oido": o} for f, o in zip(frases, oidos or frases)]}

    def test_error_de_palabras_y_de_caracteres(self):
        self.assertEqual(self.b.error_de("es", "abre el río", "Abre el rio."), 0.0)
        self.assertEqual(self.b.error_de("en", "turn it down", "turn down"), 0.3333)
        self.assertEqual(self.b.error_de("zh", "打开厨房", "打开厨师。"), 0.25)
        fila = self.b.resumir({"es": {"textos": [{"esperado": "hola", "oido": "hola"}], "espera_s": 1.0}})["es"]
        self.assertEqual((fila["error"], fila["metrica"]), (0.6667, "wer"), "dos frases perdidas cuentan como error")

    def test_todas_las_voces_las_escucha_el_mismo_dictado(self):
        sesiones = self.b.planificar([QWEN, PHONON_EN, KOKORO, ASR, VOXTRAL], self.b.IDIOMAS)
        self.assertEqual([(s["dictado"]["alias"], (s["voz"] or {}).get("alias"), s["medir_dictado"]) for s in sesiones],
                         [("qwen3-asr", "qwen3-tts", True), ("qwen3-asr", "phonon", False), ("qwen3-asr", "kokoro", False),
                          ("voxtral-realtime", None, True)])
        self.assertEqual([s["idiomas_voz"] for s in sesiones[:3]], [["es", "en", "zh"], ["en"], ["es"]])

    def test_el_trabajo_guarda_medidas_que_cambian_la_eleccion(self):
        from gestor_modelos import trabajos
        instalados = [QWEN, PHONON_ES, ASR]
        aceptado = self.b.iniciar({"version_contrato": 1}, lanzar=lambda jid: None, recursos=instalados)
        self.assertEqual(aceptado["estado"], "aceptado")

        def medir(trabajo, sesion, audios, repeticiones, carpeta):
            self.assertEqual((list(audios), repeticiones), (["es", "en"], 3))
            lento = sesion["voz"]["alias"] == "qwen3-tts"
            return {"dictado": {"es": self.resultado("dictado", "es", 0.2)} if sesion["medir_dictado"] else None,
                    "voz": {"es": self.resultado("tts", "es", 1.5 if lento else 0.5)}}
        sal = self.b.ejecutar_trabajo(aceptado["job_id"], recursos=instalados, medir=medir, corpus=self.corpus)
        self.assertEqual(sal["estado"], "completado", self.b.estado(aceptado["job_id"]))
        elegida = self.e.elegir("tts", recursos=instalados, idioma="es")
        self.assertEqual((elegida["alias"], elegida["motivo"]), ("phonon", "medida"))
        medidas = self.e.leer_medidas()
        self.assertEqual(medidas["modelos"][0]["idiomas"]["zh"]["no_medido"], "falta la voz")
        self.assertEqual(self.b.estado(aceptado["job_id"])["estado"], "completado")
        self.assertIsNone(self.b.estado(trabajos.registrar("generar", {})["id"]))

    def test_un_modelo_que_no_cabe_no_anula_a_los_demas(self):
        aceptado = self.b.iniciar({"version_contrato": 1, "repeticiones": 1}, lanzar=lambda jid: None, recursos=[QWEN, KOKORO, ASR])

        def medir(trabajo, sesion, *_):
            if sesion["voz"]["alias"] == "qwen3-tts":
                raise RuntimeError("no cabe en memoria")
            return {"dictado": None, "voz": {"es": self.resultado("tts", "es", 0.2)}}
        self.b.ejecutar_trabajo(aceptado["job_id"], recursos=[QWEN, KOKORO, ASR], medir=medir, corpus=self.corpus)
        estado = self.b.estado(aceptado["job_id"])
        self.assertEqual((estado["estado"], estado["saltados"][0]["motivo"]), ("completado", "no cabe en memoria"))
        self.assertEqual([m["familia"] for m in self.e.leer_medidas()["modelos"]], ["kokoro"])

    def repetir(self, *, entre=lambda: None, corpus=None, error=RuntimeError):
        """Mide todo, hace `entre` y vuelve a medir sin que Qwen3-TTS llegue a medirse. Devuelve las medidas finales."""
        def pasada(caido):
            self.pedidas = []

            def medir(trabajo, sesion, *_):
                self.pedidas.append(sesion["voz"]["alias"])
                if sesion["voz"]["alias"] == caido:
                    trabajo.publicar(aplazado={"motivo": "la voz está en uso"})
                    raise error("la voz está en uso")
                rapido = 0.1 if sesion["voz"]["alias"] == "qwen3-tts" else 0.9
                return {"dictado": {"es": self.resultado("dictado", "es", 0.2)} if sesion["medir_dictado"] else None,
                        "voz": {"es": self.resultado("tts", "es", rapido)}}
            jid = self.b.iniciar({"version_contrato": 1}, lanzar=lambda j: None, recursos=[QWEN, KOKORO, ASR])["job_id"]
            self.b.ejecutar_trabajo(jid, recursos=[QWEN, KOKORO, ASR], medir=medir, corpus=corpus or self.corpus)
            return self.b.estado(jid)
        pasada(None)
        entre()
        self.ultima = pasada("qwen3-tts")
        return self.e.leer_medidas()

    def test_medir_a_medias_conserva_lo_ya_medido(self):
        medidas = self.repetir()
        self.assertEqual({(m["uso"], m["familia"]) for m in medidas["modelos"]},
                         {("tts", "qwen3_tts_custom"), ("dictado", "qwen3_asr"), ("tts", "kokoro")})
        elegida = self.e.elegir("tts", recursos=[QWEN, KOKORO, ASR], idioma="es")
        self.assertEqual((elegida["alias"], elegida["motivo"]), ("qwen3-tts", "medida"))

    def test_el_audio_del_sistema_puede_salir_distinto_sin_perder_lo_medido(self):
        def decir(voz, texto, destino):
            Path(destino).write_bytes(os.urandom(16))
        medidas = self.repetir(corpus=lambda carpeta, idiomas: self.b.preparar_corpus(
            carpeta, idiomas, voces=set(self.b.VOZ_SISTEMA.values()), decir=decir))
        self.assertEqual(len(medidas["modelos"]), 3)

    def solo_queda_lo_nuevo(self, objeto, nombre, valor):
        medidas = self.repetir(entre=lambda: self.parchear(objeto, nombre, valor))
        self.assertEqual([m["familia"] for m in medidas["modelos"]], ["kokoro"])

    def test_lo_medido_con_otro_motor_no_se_conserva(self):
        self.solo_queda_lo_nuevo(self.e, "_version_motor", lambda: "0.7.0")

    def test_lo_medido_con_otras_frases_no_se_conserva(self):
        self.solo_queda_lo_nuevo(self.b, "FRASES", {**self.b.FRASES, "es": ("Uno.", "Dos.", "Tres.")})

    def test_lo_medido_con_otra_voz_del_sistema_no_se_conserva(self):
        self.solo_queda_lo_nuevo(self.b, "VOZ_SISTEMA", {**self.b.VOZ_SISTEMA, "es": "Paulina"})

    def test_lo_medido_con_otro_macos_no_se_conserva(self):
        from gestor_modelos import benchmark_multimedia
        self.solo_queda_lo_nuevo(benchmark_multimedia, "_hardware", lambda: {"macos": "99.0"})

    def test_si_la_voz_no_queda_libre_no_se_espera_por_cada_modelo(self):
        self.repetir(error=self.b.VozEnUso)
        self.assertEqual((self.ultima["estado"], self.ultima["error"]["mensaje"]), ("fallido", "la voz está en uso"))
        self.assertEqual(self.pedidas, ["qwen3-tts"])
        self.assertIsNone(self.ultima["aplazado"], "terminado ya no espera")
        self.assertEqual(len(self.e.leer_medidas()["modelos"]), 3, "una pasada sin medidas no toca las anteriores")

    def test_cancelar_y_rechazos(self):
        self.assertEqual(self.b.iniciar({"version_contrato": 2}, recursos=[ASR])["error"]["codigo"], "entrada")
        self.assertEqual(self.b.iniciar({"version_contrato": 1, "repeticiones": True}, recursos=[ASR])["error"]["codigo"], "entrada")
        self.assertEqual(self.b.iniciar({"version_contrato": 1}, recursos=[QWEN])["error"]["codigo"], "recurso")
        jid = self.b.iniciar({"version_contrato": 1}, lanzar=lambda j: None, recursos=[ASR])["job_id"]
        self.assertEqual(self.e.opciones(recursos=[ASR])["midiendo"], jid, "la app lo recupera al volver")
        self.assertEqual(self.b.iniciar({"version_contrato": 1}, recursos=[ASR])["error"]["codigo"], "ocupado")
        with mock.patch.object(self.b, "ARRANQUE_S", 0.0):
            self.assertIsNone(self.b.activo(), "una medida que nunca arrancó no bloquea la siguiente")
        self.assertEqual(self.b.cancelar(jid)["estado"], "cancelado")
        self.assertEqual(self.b.ejecutar_trabajo(jid, recursos=[ASR])["estado"], "ignorado")
        self.assertEqual(self.b.cancelar(jid)["error"]["codigo"], "terminal")

    def test_ordenes(self):
        from gestor_modelos import app_api
        with mock.patch("gestor_modelos.generar.recursos", lambda: [QWEN, ASR]):
            self.assertEqual(app_api.despachar(["voz-servicio", "opciones", "--json"])["tts"]["elegido"]["alias"], "qwen3-tts")


class _WS:
    """Un `/v1/realtime` de mentira: contesta un parcial a mitad y el final al cerrar el turno."""

    def __init__(self, reloj):
        self.reloj, self.cola, self.enviados = reloj, [], []

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def send(self, texto):
        mensaje = json.loads(texto)
        self.enviados.append(mensaje["type"])
        if self.enviados.count("input_audio_buffer.append") == 5 and not self.cola:
            self.cola.append({"type": "conversation.item.input_audio_transcription.delta", "delta": "hola"})
        if mensaje["type"] == "input_audio_buffer.commit":
            self.reloj[0] += 0.25
            self.cola.append({"type": "conversation.item.input_audio_transcription.completed", "transcript": " hola "})

    def recv(self, timeout):
        if self.cola:
            return json.dumps(self.cola.pop(0))
        self.reloj[0] += timeout
        raise TimeoutError


class TestClienteDelBanco(unittest.TestCase):
    def test_un_turno_entra_a_ritmo_real_y_se_cierra(self):
        from gestor_modelos import voz_banco_ejecutor as c
        reloj = [0.0]
        ws = _WS(reloj)
        turno = c.Dictado({"dictado": {"alias": "x"}}, conectar=lambda: ws, reloj=lambda: reloj[0]).turno(
            b"\0\0" * 16000, 16000, tiempo_real=True)
        self.assertEqual(turno["texto"], "hola")
        self.assertAlmostEqual(turno["primer_texto_s"], 0.4, places=2)
        self.assertAlmostEqual(turno["texto_final_s"], 0.25, places=2)
        self.assertEqual((ws.enviados.count("input_audio_buffer.append"), ws.enviados[-1]), (10, "input_audio_buffer.commit"))

    def test_el_token_no_sale_del_servicio_local(self):
        import http.server
        import threading
        import urllib.error
        import urllib.request
        from gestor_modelos import voz_banco_ejecutor as c
        vistos = []

        class Servicio(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                vistos.append((self.path, self.headers.get("X-Gestor-Token")))
                self.send_response(302)
                self.send_header("Location", "/otro")
                self.end_headers()
            do_GET = do_POST

            def log_message(self, *_):
                pass
        servidor = http.server.HTTPServer(("127.0.0.1", 0), Servicio)
        threading.Thread(target=servidor.serve_forever, daemon=True).start()
        self.addCleanup(servidor.server_close)
        self.addCleanup(servidor.shutdown)
        voz = c.Voz({"url_http": f"http://127.0.0.1:{servidor.server_port}", "cabecera": "X-Gestor-Token", "token": "t",
                     "voz": {"alias": "x"}})
        with mock.patch.dict(os.environ, {"http_proxy": "http://127.0.0.1:1", "no_proxy": ""}), \
                mock.patch.object(urllib.request, "_opener", None), self.assertRaises(urllib.error.HTTPError) as e:
            voz.frase("hola")
        e.exception.close()
        self.assertEqual((e.exception.code, vistos), (302, [("/v1/audio/speech", "t")]))

    def test_un_fallo_cuenta_y_no_corta_el_banco(self):
        from gestor_modelos import voz_banco_ejecutor as c

        class Rota:
            ficha = {"frases": {"es": ["una", "dos"]}, "larga": {"es": "larga"}}

            def frase(self, texto):
                raise OSError("cerrado")
        sal = c.medir_voz(Rota(), None, 2, lambda: None)["es"]
        self.assertEqual((sal["fallos"], sal["peticiones"], sal["espera_s"], sal["textos"]), (4, 4, None, []))


if __name__ == "__main__":
    unittest.main()
