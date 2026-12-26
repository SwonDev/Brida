"""Fish Realtime1-Mini como segunda opción de la conversación en vivo: arranque, registro y sesión. Sin mlx-audio ni pesos:
el motor y `FishSession` son dobles. La parte de audio necesita numpy; sin él en este Python se usa el de un motor."""
# portabilidad: fixture sintético — rutas y contenidos de pesos inventados dentro del entorno aislado
from __future__ import annotations

import array
import asyncio
import json
import os
import re
import shutil
import sys
import tempfile
import unittest
from unittest import mock

from gestor_modelos import (autopiloto, conversacion_banco, fish_conversacion, generar, haru_servicio, haru_servicio_ejecutor, motores,
                            rutas)
from gestor_modelos.pruebas import _parches_motores as parches_motores

try:
    import numpy as np
    from gestor_modelos import fish_sesion
except ImportError:
    np = fish_sesion = None

WAV = b"RIFF\x24\x00\x00\x00WAVEfmt " + b"\x00" * 40


class TestArranque(unittest.TestCase):
    def setUp(self):
        self.assertTrue(rutas.aislado(), "esta prueba solo corre en el entorno aislado")
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="fish-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.binario = os.path.join(self.raiz, "venv", "bin", "mlx_audio.tts.generate")
        os.makedirs(os.path.dirname(self.binario))
        for nombre in ("mlx_audio.tts.generate", "python"):
            open(os.path.join(os.path.dirname(self.binario), nombre), "w").close()
        self.pedidos = []

        def pesos(ident, carpetas=(), papeles=None):
            self.pedidos.append((ident, papeles))
            return {p: os.path.join(self.raiz, p) for p in papeles}
        for objetivo, nombre, valor in ((rutas, "GENERACIONES", os.path.join(self.raiz, "gen")),
                                        (motores, "binario", lambda ident: self.binario),
                                        (generar, "_pesos_motor", pesos)):
            parche = parches_motores.parchear(objetivo, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)
        self.referencia = os.path.join(rutas.GENERACIONES, "entradas", "voz.wav")
        os.makedirs(os.path.dirname(self.referencia))
        with open(self.referencia, "wb") as f:
            f.write(WAV)

    def iniciar(self, memoria=lambda b: (True, ""), **cambios):
        datos = {"version_contrato": 1, "referencia": self.referencia, "consentimiento": "propia", "modelo": "fish",
                 "texto_referencia": "This is my voice.", **cambios}
        vistos = {}

        def lanzar(python, conf, env):
            vistos.update(python=python, conf=conf)
            return 999999
        with mock.patch("gestor_modelos.procesos.escucha", lambda p, espera=0.05: False):
            sal = haru_servicio.iniciar(datos, lanzar=lanzar, memoria=memoria)
        self.addCleanup(haru_servicio.parar)
        return sal, vistos

    def test_arranca_con_el_python_y_el_turno_de_mlx_audio(self):
        necesita = []
        sal, vistos = self.iniciar(memoria=lambda b: (necesita.append(b) or True, ""))
        self.assertEqual((sal["estado"], sal["modelo"]), ("activo", "fishaudio/realtime1-mini-thinker"), sal["error"])
        self.assertEqual(vistos["python"], os.path.join(os.path.dirname(self.binario), "python"))
        conf = vistos["conf"]
        self.assertEqual((conf["conversador"], conf["bits"], conf["texto_referencia"]), ("fish", 8, "This is my voice."))
        self.assertEqual([os.path.basename(conf[c]) for c in ("modelo", "atd", "voz")],
                         ["fish-thinker", "fish-atd", "fish-voz"])
        self.assertEqual(conf["cerrojo"], generar._cerrojo_motor("mlx-audio"))
        self.assertTrue(conf["exclusiones"]["palabras"])
        self.assertGreaterEqual(necesita[0], 61 * 10 ** 9)

    def test_pide_el_texto_de_la_grabacion(self):
        for texto in ("", "   ", "x" * 2001):
            sal, vistos = self.iniciar(texto_referencia=texto)
            self.assertEqual((sal["estado"], sal["error"]["codigo"], vistos), ("parado", "entrada", {}), texto[:5])

    def test_el_texto_de_la_grabacion_pasa_por_las_exclusiones(self):
        sal, vistos = self.iniciar(texto_referencia="Let us talk about sex now.")
        self.assertEqual((sal["estado"], sal["error"]["codigo"], vistos), ("parado", "contenido", {}))

    def test_sin_memoria_o_sin_pesos_no_arranca(self):
        sal, vistos = self.iniciar(memoria=lambda b: (False, "poca memoria"))
        self.assertEqual((sal["estado"], vistos), ("aplazado", {}))
        with mock.patch.object(generar, "_pesos_motor", side_effect=RuntimeError("falta un peso")):
            sal, vistos = self.iniciar()
        self.assertEqual((sal["estado"], sal["error"]["codigo"], vistos), ("parado", "recurso", {}))
        self.assertIn("93", sal["error"]["mensaje"])

    def test_sin_elegirlo_conversa_haru(self):
        with mock.patch.object(generar, "_pesos_motor", side_effect=RuntimeError("falta Haru")) as pesos:
            haru_servicio.iniciar({"version_contrato": 1, "referencia": self.referencia, "consentimiento": "propia"})
        self.assertEqual(pesos.call_args.args, ("haru-mlx",))
        sal, _ = self.iniciar(modelo="otro")
        self.assertEqual(sal["error"]["codigo"], "entrada")


class TestRegistro(unittest.TestCase):
    def test_los_tres_modelos_estan_fijados_con_licencia(self):
        motor = motores.registro()["mlx-audio"]
        bloques = {b["papel"]: b for b in motor["pesos"] if b.get("papel") in fish_conversacion.PAPELES}
        self.assertEqual(set(bloques), set(fish_conversacion.PAPELES))
        self.assertEqual(bloques["fish-thinker"]["repo"], fish_conversacion.MODELO)
        fichas = {f["repo"]: f for f in motor["modelos_conocidos"]}
        for bloque in bloques.values():
            self.assertRegex(bloque["commit"], r"^[0-9a-f]{40}$")
            self.assertTrue(bloque["licencia"] and bloque["licencia_url"].startswith("https://huggingface.co/"))
            self.assertEqual(fichas[bloque["repo"]]["revision"], bloque["commit"])
            self.assertEqual(set(fichas[bloque["repo"]]["descripcion"]), {"es", "en", "zh"})
            for archivo in bloque["archivos"]:
                self.assertNotEqual(bool(archivo.get("sha256")), bool(archivo.get("git_oid")), archivo["ruta"])
                self.assertTrue(archivo["ruta"].endswith((".json", ".jinja", ".safetensors")), archivo["ruta"])
        self.assertIn("no español", fichas[fish_conversacion.MODELO]["descripcion"]["es"])

    def test_instalar_mlx_audio_no_descarga_modelos_del_catalogo(self):
        """93 GB de Fish y las voces de Phonon se eligen: ni el plan del motor los incluye ni su falta lo da por roto."""
        motor = motores.registro()["mlx-audio"]
        self.assertEqual(motores.componentes(motor), [])
        self.assertTrue(motores.componentes(motores.registro()["haru-mlx"]))
        grafo = autopiloto.grafo({"tipo": "motor", "id": "mlx-audio"},
                                 b9=lambda ident: {"estado": "error", "error": {"codigo": "x", "mensaje": "sin red"}})
        self.assertEqual([e["id"] for e in grafo["elementos"] if e["tipo"] == "componente"], [])


class TestBanco(unittest.TestCase):
    """El cliente de la medida contra un servicio simulado que contesta y calla cuando se le habla encima."""

    class Servicio:
        def __init__(self, hasta_callar=2):
            self.ahora, self.cola = 0.0, []
            self.habla, self.pendiente, self.queda, self.hasta_callar = False, 0, 0, hasta_callar

        def reloj(self):
            return self.ahora

        def send(self, datos):
            con_voz = max(array.array("f", datos)) > 0.01
            if con_voz and self.queda:                       # le hablan encima: calla al cabo de unas tramas
                self.queda = min(self.queda, self.hasta_callar)
            elif con_voz:
                self.pendiente = 3
            elif self.pendiente:                             # contesta tres tramas después de la pregunta
                self.pendiente -= 1
                if not self.pendiente:
                    self.queda = 40
                    self.cola.append(json.dumps({"tipo": "texto", "texto": "Claro. "}))
            suena = self.queda > 0 and not self.pendiente
            self.queda -= suena
            self.cola.append(array.array("f", [0.5 if suena else 0.0] * 3200).tobytes())

        def recv(self, timeout):
            if self.cola:
                return self.cola.pop(0)
            self.ahora += timeout
            raise TimeoutError

    def test_mide_la_espera_y_el_corte(self):
        servicio = self.Servicio()
        cliente = conversacion_banco.Cliente(servicio, reloj=servicio.reloj)
        voz = [array.array("f", [0.3] * 3200).tobytes()] * 5
        sal = conversacion_banco.conversar(cliente, [voz, voz], voz)
        self.assertEqual((sal["fallos"], sal["contestado"]), (0, "Claro. Claro. Claro."))
        self.assertAlmostEqual(sal["respuesta_s"], 3 * conversacion_banco.TRAMA_S, delta=0.01)
        self.assertAlmostEqual(sal["corte_s"], 2 * conversacion_banco.TRAMA_S, delta=0.14)

    def test_sin_respuesta_es_un_fallo(self):
        servicio = self.Servicio()
        servicio.send = lambda datos: servicio.cola.append(bytes(3200 * 4))
        sal = conversacion_banco.conversar(conversacion_banco.Cliente(servicio, reloj=servicio.reloj),
                                           [[bytes(3200 * 4)]], [bytes(3200 * 4)])
        self.assertEqual((sal["fallos"], sal["respuesta_s"], sal["corte_s"]), (2, None, None))


class FishFalsa:
    """Lo que `SesionFish` usa de `FishSession`: turnos por paquetes de 320 ms y una respuesta en frases."""

    class Atd:
        samples_needed = 5120

    def __init__(self, altavoz, hz, frases, turno_en=2, corte_en=None):
        self.altavoz, self.hz, self.guion = altavoz, hz, list(frases)
        self.atd, self.turno_en, self.corte_en = self.Atd(), turno_en, corte_en
        self.paquetes, self.speech, self.current_phrase = 0, None, ""
        self.playing = self.cerrada = False
        self.sonado = None

    def feed(self, pcm):
        assert len(pcm) == 5120
        self.paquetes += 1
        if self.paquetes == self.turno_en:
            self.playing = True
            self.altavoz.commit()
        elif self.paquetes == self.corte_en:
            self.sonado, self.playing, self.speech, self.guion = self.altavoz.reset(), False, None, []

    def advance(self):
        print("lo que se dice no debe llegar al registro")
        if self.altavoz.sealed or (not self.playing and not self.guion):
            return False
        if self.speech is not None:
            if self.altavoz.buffered:
                return False
            trozo = next(self.speech, None)
            if trozo is None:
                self.speech = None
            else:
                self.altavoz.enqueue(trozo)
            return True
        if self.guion:
            self.current_phrase = self.guion.pop(0)
            self.speech = iter([np.full(self.hz // 4, 0.5, np.float32)] * 4)   # un segundo de voz por frase
        else:
            self.altavoz.seal()
        return True

    def close(self):
        self.cerrada = True


@unittest.skipUnless(np, "este Python no tiene numpy")
class TestSesion(unittest.TestCase):
    HZ = 44100

    def sesion(self, frases=("Hello there.", " How are you?"), **k):
        return fish_sesion.SesionFish(lambda altavoz: FishFalsa(altavoz, self.HZ, frases, **k), self.HZ)

    def conversar(self, sesion, tramas):
        salida = [sesion.start()]
        for _ in range(tramas):
            sesion.feed(np.zeros(3200, np.float32))
            while sesion.frames_ready:
                salida.append(sesion.step())
        return salida

    def test_remuestreo_continuo_y_sin_perder_nivel(self):
        for origen, destino in ((24000, 16000), (44100, 24000)):
            with self.subTest(origen=origen):
                tono = np.sin(2 * np.pi * 440 * np.arange(origen) / origen).astype(np.float32)
                entero = fish_sesion.Remuestreo(origen, destino)(tono)
                self.assertEqual(len(entero), destino)
                troceado, r = [], fish_sesion.Remuestreo(origen, destino)
                for desde in range(0, len(tono), 777):
                    troceado.append(r(tono[desde:desde + 777]))
                np.testing.assert_allclose(np.concatenate(troceado), entero, atol=1e-6)
                centro = entero[2000:-2000]
                self.assertAlmostEqual(float(np.sqrt(np.mean(centro ** 2))), 2 ** -0.5, delta=0.01)
                agudo = np.sin(2 * np.pi * 11500 * np.arange(origen) / origen).astype(np.float32)
                if destino == 16000:   # por encima de lo que cabe a 16 kHz: se filtra en vez de volver como otro tono
                    self.assertLess(float(np.abs(fish_sesion.Remuestreo(origen, destino)(agudo)[2000:-2000]).max()), 0.02)

    def test_cada_trama_de_entrada_da_una_de_salida(self):
        tramas = self.conversar(self.sesion(), 30)
        self.assertEqual(len(tramas), 31)
        self.assertEqual({len(t.audio) for t in tramas}, {3200})

    def test_calla_hasta_que_se_confirma_el_turno_y_el_texto_va_con_su_audio(self):
        tramas = self.conversar(self.sesion(), 40)
        con_voz = [i for i, t in enumerate(tramas) if float(np.abs(t.audio).max()) > 0.1]
        con_texto = [i for i, t in enumerate(tramas) if t.text]
        self.assertGreaterEqual(con_voz[0], 5)                  # el turno se cierra con el segundo paquete de 320 ms
        self.assertEqual([tramas[i].text for i in con_texto], ["Hello there. ", "How are you? "])
        self.assertLessEqual(con_texto[0], con_voz[0])
        self.assertAlmostEqual(con_texto[1] - con_texto[0], 24000 / 3200, delta=1)   # un segundo después
        self.assertAlmostEqual(len(con_voz), 2 * 24000 / 3200, delta=2)

    def test_al_interrumpir_calla_y_sabe_cuanto_sono(self):
        sesion = self.sesion(frases=("Uno.", "Dos.", "Tres."), corte_en=5)
        tramas = self.conversar(sesion, 40)
        con_voz = [i for i, t in enumerate(tramas) if float(np.abs(t.audio).max()) > 0.1]
        self.assertLess(con_voz[-1], 14)                        # el quinto paquete llega en la trama 12
        self.assertGreater(sesion.sesion.sonado, 0)
        self.assertNotIn("Tres.", "".join(t.text for t in tramas))

    def test_lo_dicho_no_llega_al_registro(self):
        with mock.patch("sys.stdout") as salida:
            self.conversar(self.sesion(), 10)
        salida.write.assert_not_called()

    def filtrar(self, frases):
        """Una conversación completa con el filtro puesto: la sesión y lo que recibió la app."""
        enviados = []
        sesion = self.sesion(frases=frases)

        class Ws:
            def __init__(self):
                self.entrada = iter([np.zeros(3200, "<f4").tobytes()] * 40)

            def __aiter__(self):
                return self

            async def __anext__(self):
                trozo = next(self.entrada, None)
                if trozo is None:
                    raise StopAsyncIteration
                return trozo

            async def send(self, m):
                enviados.append(m)

            async def close(self):
                enviados.append("cerrado")

        excl = generar.patrones_sexuales()
        asyncio.run(haru_servicio_ejecutor._conversar(
            Ws(), cerrojo_ruta=None, estado={"abiertas": 0, "ultima": 0}, cerrojo_unico=asyncio.Lock(),
            sesion_factory=lambda: sesion, palabras=[re.compile(p, re.I) for p in excl["palabras"]],
            subcadenas=[re.compile(p) for p in excl["subcadenas"]],
            audio_a_bytes=lambda a: np.asarray(a, "<f4").tobytes(), bytes_a_trama_audio=lambda b: np.frombuffer(b, "<f4"),
            connection_closed=ConnectionError))
        return sesion, enviados

    def test_el_filtro_corta_antes_de_que_suene_la_frase(self):
        for caso, frase in (("en medio", " Let us talk about sex now."), ("última palabra sin punto", " Let us talk about sex"),
                            ("frase más larga que la ventana", " Sex" + " and so on" * 60 + ".")):
            with self.subTest(caso):
                sesion, enviados = self.filtrar(("Hello there.", frase))
                textos = "".join(m for m in enviados if isinstance(m, str))
                self.assertIn("Hello there.", textos)
                self.assertNotIn("sex", textos.lower())
                self.assertIn('"codigo": "contenido"', textos)
                self.assertEqual(enviados[-1], "cerrado")
                voz = sum(float(np.abs(np.frombuffer(m, "<f4")).max()) > 0.1 for m in enviados if isinstance(m, bytes))
                self.assertLessEqual(voz, 24000 / 3200)     # solo la primera frase, de un segundo
                self.assertTrue(sesion.sesion.cerrada)


@unittest.skipIf(np, "este Python ya tiene numpy")
class TestSesionConPythonDeMotor(unittest.TestCase):
    def test_en_un_python_con_numpy(self):
        import subprocess
        candidatos = [os.path.join(rutas.NVME, "runtimes", m, "actual", ".venv", "bin", "python")
                      for m in ("mlx-audio", "haru-mlx", "comfyui")]
        python = next((c for c in [os.environ.get("BRIDA_PYTHON_NUMPY", ""), *candidatos] if os.path.isfile(c)), None)
        if python is None:
            self.skipTest("ningún motor instalado trae numpy")
        r = subprocess.run([python, "-m", "unittest", "gestor_modelos.pruebas.test_fish_conversacion.TestSesion"],
                           cwd=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
                           capture_output=True, text=True, env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])


if __name__ == "__main__":
    sys.exit(unittest.main())
