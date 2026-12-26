"""Voz y Haru toman el cerrojo de turno del motor, como una generación.

Los dos servicios (voz con mlx-audio y conversación con Haru con haru-mlx) toman el mismo cerrojo de turno que
`generar._turno`: el gestor lo cubre durante el arranque y, después, la voz lo toma por carga del modelo y Haru por
conversación, de modo que la reserva de carga —que toma los cerrojos de todos
los motores y el de haru-mlx— los excluye: una voz o una conversación que intenten empezar durante `_cargar` se
aplazan o se rechazan y nunca amenazan la memoria de una carga o un reinicio. Sin motores reales ni servicios:
dobles de `_cargar`/`_liberar`/`_activo`/`_elegidos`/binario/pesos y cerrojos reales con
`fcntl` y barreras (sin sleeps).
"""
from __future__ import annotations

import contextlib
import fcntl
import io
import json
import os
import asyncio
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

def exigir_aislado():
    from gestor_modelos import rutas

    if not rutas.aislado():
        raise AssertionError("prueba sin GESTOR_PRUEBA: se escribiría el estado real")


def diagnostico_falso(*, ident="qwen2.5-0.5b-instruct-4bit", cargado=False, en_vuelo=0, cabe=True,
                      contexto=32768, max_ahora=32768, max_absoluto=32768, motivo=None, liberables=None,
                      bloqueos=None, avisos=None, usuarios=None):
    return {
        "modelo": ident, "en_catalogo": True, "nombre": ident, "motor": "omlx",
        "servicio": f"org.ejemplo.modelo.{ident}", "puerto": 8817,
        "cargado": cargado, "usuarios": list(usuarios or []), "en_vuelo": en_vuelo,
        "contexto_configurado": contexto, "contexto_maximo_modelo": max_ahora,
        "contexto_max_ahora": max_ahora, "contexto_max_absoluto": max_absoluto,
        "contexto": contexto, "contexto_origen": "elegido", "necesita_gib": 2.69,
        "cabe_ahora": cabe, "motivo": motivo, "memoria": {"total_gib": 128, "wired_gib": 5.2},
        "liberables": list(liberables or []), "bloqueos": list(bloqueos or []),
        "avisos": list(avisos or []), "error": None,
    }


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        from gestor_modelos import rutas

        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        tmp = tempfile.mkdtemp(prefix="gestor-guard03-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, tmp, True)
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_guard03_voz_haru", "-v"],
            cwd=LIB, capture_output=True, text=True,
            env=entorno.entorno_aislado(sandbox=tmp, GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"),
        )
        self.assertEqual(r.returncode, 0, r.stderr[-4000:] + r.stdout[-4000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


def _activos_limpios():
    """Limpia los registros de servicios y sus tokens: cada prueba parte de cero. El cerrojo en sí es del
    sistema (flock) y no queda heredado entre pruebas."""
    from gestor_modelos import rutas
    for nombre in ("voz-servicio.json", "voz-servicio.token", "haru-servicio.json", "haru-servicio.token"):
        ruta = rutas.estado(nombre)
        try:
            os.unlink(ruta)
        except FileNotFoundError:
            pass


def _carpeta_tmp() -> str:
    from gestor_modelos import rutas

    base = rutas.NVME_PRUEBAS
    os.makedirs(base, exist_ok=True)
    return tempfile.mkdtemp(prefix="guard03-", dir=base)


def _dobles_carga():
    from gestor_modelos import carga

    diag_real, cargar_real, liberar_real, activo_real, espera_real = (
        carga.diagnostico, carga._cargar, carga._liberar, carga._activo, carga.RESERVA_ESPERA_S)

    class D:
        llamadas_cargar: list = []
        llamadas_liberar: list = []

        def aplicar(self, falso_cargar=None, falso_liberar=None):
            carga.diagnostico = lambda ident, contexto=None: diagnostico_falso()
            if falso_cargar is not None:
                carga._cargar = falso_cargar
            else:
                carga._cargar = lambda ident, d, paso: (
                    self.llamadas_cargar.append(ident),
                    {"estado": "aplicado", "accion": "cargar", "modelo": ident,
                     "cargado": True, "efectos": []})[1]
            if falso_liberar is not None:
                carga._liberar = falso_liberar
            else:
                carga._liberar = lambda ident, d, paso, **_: (
                    self.llamadas_liberar.append(ident),
                    {"estado": "aplicado", "accion": "liberar", "modelo": ident,
                     "cargado": False, "efectos": []})[1]
            carga._activo = lambda ident: {"activo": False, "propio": False, "puerto": None,
                                           "servicio": None, "salud": None, "usuarios": [], "en_vuelo": 0,
                                           "trabajando": False}
            carga.RESERVA_ESPERA_S = 0.0

        def restaurar(self):
            carga.diagnostico = diag_real
            carga._cargar = cargar_real
            carga._liberar = liberar_real
            carga._activo = activo_real
            carga.RESERVA_ESPERA_S = espera_real

    return D()


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCargaExcluyeServicios(unittest.TestCase):
    """La reserva de carga incluye haru-mlx y lo vincula con el servicio de voz (mlx-audio): carga con voz o
    Haru en marcha no entra, y su mensaje nombra al motor ocupado."""

    def setUp(self):
        exigir_aislado()
        from gestor_modelos import carga

        self.carga = carga
        _activos_limpios()

    def test_reserva_incluye_haru_mlx(self):
        """Carga con el cerrojo de haru-mlx tomado desde fuera: no entra, el mensaje nombra haru-mlx y no queda
        ningún cerrojo propio de la reserva abierto."""
        from gestor_modelos import generar, trabajos

        ruta = generar._cerrojo_motor("haru-mlx")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        fd = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        jid = trabajos.registrar("carga_modelo", {"accion": "cargar",
                                                  "modelo": "qwen2.5-0.5b-instruct-4bit",
                                                  "contexto": 32768, "contexto_configurado": 32768})["id"]
        dobles = _dobles_carga()
        dobles.aplicar()
        try:
            with mock.patch("gestor_modelos.generar.en_uso", return_value=[]):
                salida = self.carga.ejecutar_trabajo(jid)
            self.assertEqual(salida["estado"], "fallido")
            job = trabajos.leer(jid)
            error = (job.get("meta") or {}).get("error") or {}
            self.assertEqual(error.get("codigo"), "ocupado")
            self.assertIn("haru-mlx", error.get("mensaje") or "")
            self.assertEqual(dobles.llamadas_cargar, [])
            self.assertTrue(generar.motor_ocupado("haru-mlx"), "el cerrojo de la prueba sigue tomado")
            for motor in generar.MOTORES:
                self.assertFalse(generar.motor_ocupado(motor), f"{motor} debe quedar libre tras la reserva")
        finally:
            dobles.restaurar()
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)

    def test_reserva_incluye_voz_mlx_audio(self):
        """Carga con el cerrojo de voz (mlx-audio) tomado desde fuera: no entra; nombra mlx-audio."""
        from gestor_modelos import generar, trabajos

        ruta = generar._cerrojo_motor("mlx-audio")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        fd = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        jid = trabajos.registrar("carga_modelo", {"accion": "cargar",
                                                  "modelo": "qwen2.5-0.5b-instruct-4bit",
                                                  "contexto": 32768, "contexto_configurado": 32768})["id"]
        dobles = _dobles_carga()
        dobles.aplicar()
        try:
            with mock.patch("gestor_modelos.generar.en_uso", return_value=[]):
                salida = self.carga.ejecutar_trabajo(jid)
            self.assertEqual(salida["estado"], "fallido")
            error = (trabajos.leer(jid).get("meta") or {}).get("error") or {}
            self.assertIn("mlx-audio", error.get("mensaje") or "")
            self.assertEqual(dobles.llamadas_cargar, [])
            self.assertTrue(generar.motor_ocupado("mlx-audio"), "el cerrojo de la prueba sigue tomado")
            for motor in generar.MOTORES:
                if motor != "mlx-audio":
                    self.assertFalse(generar.motor_ocupado(motor), f"{motor} debe quedar libre tras la reserva")
        finally:
            dobles.restaurar()
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestVozCerrojo(unittest.TestCase):
    """El servicio de voz toma el cerrojo de mlx-audio durante su arranque (mismo que una generación): no arranca
    mientras la carga lo tenga en la reserva y, solo si la carga termina, arranca y lo suelta al retornar."""

    def setUp(self):
        exigir_aislado()
        from gestor_modelos import motores, rutas, voz_servicio

        _activos_limpios()
        self.v = voz_servicio
        self.aislado_tmp = _carpeta_tmp()
        p = mock.patch.object(rutas, "GENERACIONES", self.aislado_tmp)
        p.start()
        self.addCleanup(p.stop)
        self.addCleanup(shutil.rmtree, self.aislado_tmp, True)
        venv = os.path.join(self.aislado_tmp, ".venv", "bin")
        os.makedirs(venv)
        open(os.path.join(venv, "python"), "w").close()
        p2 = parches_motores.parchear(motores, "binario", lambda m: os.path.join(venv, "binario"))
        p2.start()
        self.addCleanup(p2.stop)
        self.modelo_voxtral = {"id": "hf:mlx-community/Voxtral-Mini-4B-Realtime-2602-fp16@" + "a" * 40,
                               "bytes": 8 * 1024 ** 3, "motor": "mlx-audio", "familia": "voxtral_realtime"}
        ficha = self.v.voz_eleccion.ficha(self.modelo_voxtral)
        p3 = mock.patch.object(self.v, "_elegidos", lambda solo_tts: (ficha, None))
        p3.start()
        self.addCleanup(p3.stop)

    def test_voz_durante_carga_se_aplaza(self):
        """Carga bloqueada en una barrera dentro de _cargar: la voz intenta arrancar y no entra (se rechaza
        por el cerrojo); al terminar la carga, arranca. Sin esos cerrojos reales no sería posible saber que la
        carga tiene la reserva."""
        from gestor_modelos import carga, generar_turno, trabajos

        _activos_limpios()
        espera_real = generar_turno.SERVICIO_TURNO_ESPERA_S
        generar_turno.SERVICIO_TURNO_ESPERA_S = 0.0
        en_cargar = threading.Event()
        barrera = threading.Barrier(2)
        salida_hilo: dict = {}

        def falso_cargar(ident, d, paso):
            en_cargar.set()
            barrera.wait(timeout=5)
            return {"estado": "aplicado", "accion": "cargar", "modelo": ident,
                    "cargado": True, "efectos": []}

        jid = trabajos.registrar("carga_modelo", {"accion": "cargar",
                                                  "modelo": "qwen2.5-0.5b-instruct-4bit",
                                                  "contexto": 32768, "contexto_configurado": 32768})["id"]
        dobles = _dobles_carga()
        dobles.aplicar(falso_cargar=falso_cargar)

        lanzado = []

        def lanzar(python, conf, env):
            lanzado.append(True)
            return os.getpid()

        def hilo():
            try:
                salida_hilo["salida"] = carga.ejecutar_trabajo(jid)
            except Exception as e:  # noqa: BLE001
                salida_hilo["error"] = e

        t = threading.Thread(target=hilo, daemon=True)
        t.start()
        try:
            self.assertTrue(en_cargar.wait(timeout=5), "la carga no llegó a _cargar")
            with mock.patch("gestor_modelos.generar.en_uso", return_value=[]):
                sal = self.v.iniciar(lanzar=lanzar, memoria=lambda b: (True, ""))
            self.assertEqual(sal["estado"], "aplazado", sal)
            self.assertIn("mlx-audio", sal.get("aplazado", {}).get("motivo", ""), sal)
            self.assertEqual(lanzado, [], "la voz no debe lanzarse mientras la carga mantiene la reserva")
            barrera.wait(timeout=5)
            t.join(timeout=10)
        finally:
            dobles.restaurar()
            generar_turno.SERVICIO_TURNO_ESPERA_S = espera_real
            t.join(timeout=5)
        self.assertIsNone(salida_hilo.get("error"), salida_hilo.get("error"))
        self.assertEqual((salida_hilo.get("salida") or {}).get("estado"), "completado")

        # Al terminar la carga, el servicio arranca (la reserva ha soltado el cerrojo).
        sal = self.v.iniciar(lanzar=lanzar, memoria=lambda b: (True, ""))
        self.assertEqual(sal["estado"], "activo", sal)
        self.assertTrue(lanzado, "el servicio debe lanzar al terminar la carga")

    def test_voz_espera_a_que_termine_la_carga(self):
        """Voz con espera total larga durante _cargar: debe seguir esperando y solo arrancar tras la carga."""
        from gestor_modelos import carga, generar_turno, trabajos

        _activos_limpios()
        espera_real = generar_turno.SERVICIO_TURNO_ESPERA_S
        generar_turno.SERVICIO_TURNO_ESPERA_S = 10.0
        en_cargar = threading.Event()
        barrera = threading.Barrier(2)
        salida_hilo: dict = {}
        servicio: dict = {}

        def falso_cargar(ident, d, paso):
            en_cargar.set()
            barrera.wait(timeout=5)
            return {"estado": "aplicado", "accion": "cargar", "modelo": ident,
                    "cargado": True, "efectos": []}

        jid = trabajos.registrar("carga_modelo", {"accion": "cargar",
                                                  "modelo": "qwen2.5-0.5b-instruct-4bit",
                                                  "contexto": 32768, "contexto_configurado": 32768})["id"]
        dobles = _dobles_carga()
        dobles.aplicar(falso_cargar=falso_cargar)

        lanzado = threading.Event()

        def lanzar(python, conf, env):
            lanzado.set()
            return os.getpid()

        def hilo():
            try:
                salida_hilo["salida"] = carga.ejecutar_trabajo(jid)
            except Exception as e:  # noqa: BLE001
                salida_hilo["error"] = e

        def hilo_voz():
            try:
                servicio["salida"] = self.v.iniciar(lanzar=lanzar, memoria=lambda b: (True, ""))
            except Exception as e:  # noqa: BLE001
                servicio["error"] = e

        t = threading.Thread(target=hilo, daemon=True)
        t.start()
        t_voz = threading.Thread(target=hilo_voz, daemon=True)
        try:
            self.assertTrue(en_cargar.wait(timeout=5), "la carga no llegó a _cargar")
            t_voz.start()
            self.assertFalse(lanzado.is_set(), "la voz debe quedar esperando mientras la carga tiene la reserva")
            barrera.wait(timeout=5)
            t.join(timeout=10)
            t_voz.join(timeout=10)
        finally:
            dobles.restaurar()
            generar_turno.SERVICIO_TURNO_ESPERA_S = espera_real
            t.join(timeout=5)
            t_voz.join(timeout=5)
        self.assertIsNone(salida_hilo.get("error"), salida_hilo.get("error"))
        self.assertEqual((salida_hilo.get("salida") or {}).get("estado"), "completado")
        self.assertIsNone(servicio.get("error"), servicio.get("error"))
        self.assertEqual((servicio.get("salida") or {}).get("estado"), "activo")
        self.assertTrue(lanzado.is_set())

    def test_voz_mantiene_cerrojo_durante_arranque(self):
        """Mientras el arranque ocurre, la voz tiene el cerrojo de mlx-audio tomado; tras retornar, se suelta."""
        from gestor_modelos import generar

        vistas = {}

        def lanzar(python, conf, env):
            vistas["ocupado"] = generar.motor_ocupado("mlx-audio")
            return os.getpid()

        sal = self.v.iniciar(lanzar=lanzar, memoria=lambda b: (True, ""))
        self.assertEqual(sal["estado"], "activo", sal)
        self.assertTrue(vistas.get("ocupado"), "la voz debe tener el cerrojo de turno tomado durante el arranque")
        self.assertFalse(generar.motor_ocupado("mlx-audio"),
                         "tras retornar, el cerrojo debe quedar libre (el hijo real conserva su propia copia del fd)")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestHaruCerrojo(unittest.TestCase):
    """El servicio de Haru toma el cerrojo de haru-mlx durante su arranque (mismo que una generación): no arranca
    mientras la carga lo mantenga y arranca tras la carga; el cerrojo se suelta al retornar."""

    def setUp(self):
        exigir_aislado()
        from gestor_modelos import haru_servicio, motores, rutas

        _activos_limpios()
        self.h = haru_servicio
        self.raiz = tempfile.mkdtemp(prefix="haru-guard03-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        p = mock.patch.object(rutas, "GENERACIONES", os.path.join(self.raiz, "gen"))
        p.start()
        self.addCleanup(p.stop)
        bin_ = os.path.join(self.raiz, "rt", "actual", ".venv", "bin")
        os.makedirs(bin_)
        with open(os.path.join(bin_, "python"), "w"):
            pass
        pesos = os.path.join(self.raiz, "pesos")
        os.makedirs(pesos)
        with open(os.path.join(pesos, "model.safetensors"), "wb") as f:
            f.write(b"x" * 10)
        p1 = parches_motores.parchear(motores, "binario", lambda m: os.path.join(bin_, "python"))
        p2 = mock.patch.object(haru_servicio_futuro(), "_pesos_motor", lambda i, carpetas=(): {"haru": pesos})
        for x in (p1, p2):
            x.start()
            self.addCleanup(x.stop)

        ref = os.path.join(self.raiz, "gen", "voz.wav")
        os.makedirs(os.path.dirname(ref))
        with open(ref, "wb") as f:
            f.write(self.WAV)
        self.ref = ref

    WAV = b"RIFF\x24\x00\x00\x00WAVEfmt " + b"\x00" * 40

    def _datos(self, **c):
        d = {"version_contrato": 1, "referencia": self.ref, "consentimiento": "propia",
             "sistema": "Eres un asistente amable."}
        d.update(c)
        return d

    def test_haru_durante_carga_se_aplaza(self):
        """Carga bloqueada en _cargar, con el cerrojo de haru-mlx implicado en la reserva: la conversación no
        arranca (se rechaza); al terminar la carga, arranca y lo mantiene."""
        from gestor_modelos import carga, generar_turno, trabajos

        _activos_limpios()
        espera_real = generar_turno.SERVICIO_TURNO_ESPERA_S
        generar_turno.SERVICIO_TURNO_ESPERA_S = 0.0
        en_cargar = threading.Event()
        barrera = threading.Barrier(2)
        salida_hilo: dict = {}

        def falso_cargar(ident, d, paso):
            en_cargar.set()
            barrera.wait(timeout=5)
            return {"estado": "aplicado", "accion": "cargar", "modelo": ident,
                    "cargado": True, "efectos": []}

        jid = trabajos.registrar("carga_modelo", {"accion": "cargar",
                                                  "modelo": "qwen2.5-0.5b-instruct-4bit",
                                                  "contexto": 32768, "contexto_configurado": 32768})["id"]
        dobles = _dobles_carga()
        dobles.aplicar(falso_cargar=falso_cargar)
        lanzado = []

        def lanzar(binario, conf, env):
            lanzado.append(True)
            return os.getpid()

        def hilo():
            try:
                salida_hilo["salida"] = carga.ejecutar_trabajo(jid)
            except Exception as e:  # noqa: BLE001
                salida_hilo["error"] = e

        t = threading.Thread(target=hilo, daemon=True)
        t.start()
        try:
            self.assertTrue(en_cargar.wait(timeout=5), "la carga no llegó a _cargar")
            with mock.patch("gestor_modelos.generar.en_uso", return_value=[]):
                sal = self.h.iniciar(self._datos(), lanzar=lanzar, memoria=lambda b: (True, ""))
            self.assertEqual(sal["estado"], "aplazado", sal)
            self.assertIn("haru-mlx", sal.get("aplazado", {}).get("motivo", ""), sal)
            self.assertEqual(lanzado, [], "Haru no debe lanzar mientras la carga mantiene la reserva")
            barrera.wait(timeout=5)
            t.join(timeout=10)
        finally:
            dobles.restaurar()
            generar_turno.SERVICIO_TURNO_ESPERA_S = espera_real
            t.join(timeout=5)
        self.assertIsNone(salida_hilo.get("error"), salida_hilo.get("error"))
        self.assertEqual((salida_hilo.get("salida") or {}).get("estado"), "completado")

        sal = self.h.iniciar(self._datos(), lanzar=lanzar, memoria=lambda b: (True, ""))
        self.assertEqual(sal["estado"], "activo", sal)
        self.assertTrue(lanzado, "Haru debe lanzar al terminar la carga")

    def test_haru_mantiene_cerrojo_durante_arranque(self):
        from gestor_modelos import generar

        vistas = {}

        def lanzar(binario, conf, env):
            vistas["ocupado"] = generar.motor_ocupado("haru-mlx")
            return os.getpid()

        sal = self.h.iniciar(self._datos(), lanzar=lanzar, memoria=lambda b: (True, ""))
        self.assertEqual(sal["estado"], "activo", sal)
        self.assertTrue(vistas.get("ocupado"), "Haru debe tener el cerrojo de turno tomado durante el arranque")
        self.assertFalse(generar.motor_ocupado("haru-mlx"),
                         "tras retornar, el cerrojo debe quedar libre (el hijo real conserva su propia copia del fd)")


def haru_servicio_futuro():
    # Reparto de responsabilidad: los dobles de generar._pesos_motor viven aquí para no depender del nombre
    # del módulo importado más de una vez en setUp.
    from gestor_modelos import generar

    return generar



@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestRotuloEnUso(unittest.TestCase):
    """El rótulo de `en_uso` lista ambas cosas cuando el cerrojo de mlx-audio lo toma una generación y la voz
    está activa: «servicio de voz» Y «generación con mlx-audio». Cerrojo libre con voz activa: solo
    «servicio de voz». Estado ilegible: el fail-closed se dice tal cual."""

    def _cerrojo_tomado(self):
        from gestor_modelos import generar
        ruta = generar._cerrojo_motor("mlx-audio")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        fd = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return fd

    def test_voz_activa_con_generacion_lista_ambas_rotulos(self):
        from gestor_modelos import generar, voz_servicio
        fd = self._cerrojo_tomado()
        try:
            with mock.patch.object(voz_servicio, "estado", lambda: {"estado": "activo"}):
                textos = [str(x) for x in generar.en_uso()]
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)
        self.assertTrue(any("servicio de voz" in t for t in textos), textos)
        self.assertTrue(any("generación con mlx-audio" in t for t in textos), textos)

    def test_voz_activa_ociosa_lista_solo_servicio(self):
        from gestor_modelos import generar, voz_servicio
        with mock.patch.object(voz_servicio, "estado", lambda: {"estado": "activo"}):
            textos = [str(x) for x in generar.en_uso()]
        self.assertTrue(any("servicio de voz" in t for t in textos), textos)
        self.assertFalse(any("generación con mlx-audio" in t for t in textos), textos)

    def test_voz_ilegible_falla_cerrado(self):
        from gestor_modelos import generar, voz_servicio
        with mock.patch.object(voz_servicio, "estado", side_effect=RuntimeError("ilegible")):
            textos = [str(x) for x in generar.en_uso()]
        self.assertTrue(any("estado ilegible" in t for t in textos), textos)


HIJO_SERVICIO_VOZ = """import json
import os
import socket
import sys
import time

conf = json.loads(sys.stdin.read())

# Escucha en el puerto: el gestor espera esto para declarar el servicio activo.
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(conf["puerto"])))
s.listen(1)

# El hijo espera a que el padre escriba el señalador (el padre ya cerró su copia del fd): entonces
# demuestra la herencia del fd con pass_fds (el cerrojo sigue tomado por el hijo) y, al cerrar su
# propia copia heredada, que queda libre.
import fcntl
ruta_cerrojo = conf.get("cerrojo")
fd_heredado = conf.get("cerrojo_fd")
while not os.path.exists("check-now"):
    time.sleep(0.05)

evidencia = {}
if ruta_cerrojo:
    descripcion = os.open(ruta_cerrojo, os.O_RDWR)
    try:
        fcntl.flock(descripcion, fcntl.LOCK_EX | fcntl.LOCK_NB)
        evidencia["herencia"] = "libre"
    except OSError:
        evidencia["herencia"] = "tomado"
    os.close(descripcion)

# Como el ejecutor real, el hijo cierra su propia copia del fd de arranque justo antes de servir.
if fd_heredado is not None:
    try:
        os.close(int(fd_heredado))
    except OSError:
        pass

if ruta_cerrojo:
    descripcion = os.open(ruta_cerrojo, os.O_RDWR)
    try:
        fcntl.flock(descripcion, fcntl.LOCK_EX | fcntl.LOCK_NB)
        evidencia["liberacion"] = "libre"
    except OSError:
        evidencia["liberacion"] = "tomado"
    os.close(descripcion)

with open("marker.json", "w") as fichero:
    fichero.write(json.dumps(evidencia))

while True:
    time.sleep(0.5)
"""


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestHijoReal(unittest.TestCase):
    """El arranque del servicio de voz con hijo real (Popen real, Python real, sin motores): el gestor pasa el fd
    del cerrojo al hijo con pass_fds, el hijo lo hereda y lo cierra justo antes de servir; el finally del gestor
    libera la última seña. Un camino por cada parte del contrato: la herencia y el finally."""

    def setUp(self):
        exigir_aislado()
        from gestor_modelos import motores, rutas, voz_servicio

        _activos_limpios()
        self.v = voz_servicio
        self.aislado_tmp = _carpeta_tmp()
        p = mock.patch.object(rutas, "GENERACIONES", self.aislado_tmp)
        p.start()
        self.addCleanup(p.stop)
        self.addCleanup(shutil.rmtree, self.aislado_tmp, True)
        venv = os.path.join(self.aislado_tmp, ".venv", "bin")
        os.makedirs(venv)
        # El hijo real necesita un intérprete real: un symlink al binario que corre el subproceso.
        os.symlink(sys.executable, os.path.join(venv, "python"))
        p2 = parches_motores.parchear(motores, "binario", lambda m: os.path.join(venv, "binario"))
        p2.start()
        self.addCleanup(p2.stop)
        self.modelo_voxtral = {"id": "hf:mlx-community/Voxtral-Mini-4B-Realtime-2602-fp16@" + "a" * 40,
                               "bytes": 8 * 1024 ** 3, "motor": "mlx-audio", "familia": "voxtral_realtime"}
        ficha = self.v.voz_eleccion.ficha(self.modelo_voxtral)
        p3 = mock.patch.object(self.v, "_elegidos", lambda solo_tts: (ficha, None))
        p3.start()
        self.addCleanup(p3.stop)
        self.addCleanup(_activos_limpios)

    def test_herencia_fd_y_finally(self):
        from gestor_modelos import generar

        hijo = os.path.join(self.aislado_tmp, "hijo.py")
        with open(hijo, "w") as f:
            f.write(HIJO_SERVICIO_VOZ)
        # La guardia de memoria se inyecta: esta prueba verifica la herencia del fd y el finally, no la RAM
        # del equipo (con descargas o un modelo cargado, la guardia real aplaza el arranque y la prueba fallaba).
        with mock.patch.object(self.v, "EJECUTOR", hijo):
            sal = self.v.iniciar(memoria=lambda b: (True, ""))
        pid = sal.get("pid")
        if pid:
            self.addCleanup(lambda: os.kill(pid, signal.SIGTERM))
        self.assertEqual(sal["estado"], "activo", sal)
        # El padre cerró su copia del fd (finally de iniciar): el hijo sigue con la suya heredada,
        # así que el cerrojo está tomado durante el arranque.
        self.assertTrue(generar.motor_ocupado("mlx-audio"),
                        "tras retornar, el hijo todavía tiene el cerrojo heredado tomado")
        marker = os.path.join(self.aislado_tmp, ".mlx-audio", "tmp", "marker.json")
        trigger = os.path.join(self.aislado_tmp, ".mlx-audio", "tmp", "check-now")
        with open(trigger, "w"):
            pass
        plazo = time.monotonic() + 10
        evidencia = None
        while evidencia is None:                 # el archivo existe un momento antes de tener dentro lo que escribe el hijo
            self.assertLess(time.monotonic(), plazo, "el hijo no escribió la evidencia de herencia del fd")
            time.sleep(0.05)
            with contextlib.suppress(OSError, ValueError), open(marker) as f:
                evidencia = json.load(f)
        self.assertEqual(evidencia.get("herencia"), "tomado",
                         "mientras el hijo hereda el fd, el cerrojo debe estar tomado")
        self.assertEqual(evidencia.get("liberacion"), "libre",
                         "tras cerrar su copia heredada, el cerrojo queda libre")
        self.assertFalse(generar.motor_ocupado("mlx-audio"),
                         "tras cerrar su copia heredada, el cerrojo queda libre")

    def test_finally_en_error_de_arranque(self):
        from gestor_modelos import generar

        hijo_falla = os.path.join(self.aislado_tmp, "hijo_falla.py")
        with open(hijo_falla, "w") as f:
            f.write("import sys; sys.exit(1)\n")
        with mock.patch.object(self.v, "EJECUTOR", hijo_falla):
            sal = self.v.iniciar(memoria=lambda b: (True, ""))
        self.assertEqual(sal["estado"], "parado", sal)
        self.assertFalse(generar.motor_ocupado("mlx-audio"),
                         "tras el fallo de arranque, el finally del gestor libera el cerrojo")


class _FakeProvider:
    """El doble del provider de mlx-audio: cache por ruta (como el proveedor real)."""

    def __init__(self):
        self.models = {}
        self.cargas = []

    def load_model(self, ruta):
        self.cargas.append(ruta)
        return self.models.setdefault(ruta, {"ruta": ruta})


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCerrojoCarga(unittest.TestCase):
    """Cerrojo por carga del modelo en el ejecutor: toma y suelta el flock durante la carga; libera ante
    excepción; sirve caliente sin huella de cerrojo; falla si el cerrojo sigue tomado (plazo acotado)."""

    def setUp(self):
        exigir_aislado()
        from gestor_modelos import voz_servicio_ejecutor

        self.voze = voz_servicio_ejecutor
        _activos_limpios()
        self.tmp = _carpeta_tmp()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.ruta = os.path.join(self.tmp, "cerrojo.lock")

    def test_carga_toma_y_suelta(self):
        with self.voze._CerrojoCarga(self.ruta, espera_s=0.5):
            # mientras la carga está en curso, el cerrojo está tomado
            descripcion = os.open(self.ruta, os.O_RDWR)
            try:
                with self.assertRaises(BlockingIOError):
                    fcntl.flock(descripcion, fcntl.LOCK_EX | fcntl.LOCK_NB)
            finally:
                os.close(descripcion)
        # tras la carga, el cerrojo queda libre
        descripcion = os.open(self.ruta, os.O_RDWR)
        try:
            fcntl.flock(descripcion, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.flock(descripcion, fcntl.LOCK_UN)
        finally:
            os.close(descripcion)

    def test_carga_libera_en_excepcion(self):
        with self.assertRaises(RuntimeError):
            with self.voze._CerrojoCarga(self.ruta, espera_s=0.5):
                raise RuntimeError("fallo simulado")
        descripcion = os.open(self.ruta, os.O_RDWR)
        try:
            fcntl.flock(descripcion, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.flock(descripcion, fcntl.LOCK_UN)
        finally:
            os.close(descripcion)

    def test_carga_falla_si_sigue_tomado(self):
        fd = os.open(self.ruta, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            with self.assertRaises(ValueError):
                with self.voze._CerrojoCarga(self.ruta, espera_s=0.1):
                    pass
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)

    def test_caliente_sin_tipo_se_sirve_sin_cerrojo(self):
        """Alias sin tipo cacheado por ruta — se sirve sin huella de cerrojo."""
        provider = _FakeProvider()
        provider.models["/instancia/voxtral"] = {"ruta": "/instancia/voxtral"}
        fd = os.open(self.ruta, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            self.voze.limitar_modelos(provider, {"voxtral-realtime": "/instancia/voxtral"},
                                      cerrojo_ruta=self.ruta)
            # el alias caliente responde sin pasar por el cerrojo (ni por la carga)
            modelo = provider.load_model("voxtral-realtime")
            self.assertEqual(modelo, provider.models["/instancia/voxtral"])
            self.assertEqual(provider.cargas, [], "el caliente no debe volver a cargar")
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)

    def test_frio_con_cerrojo_tomado_falla_cerrado(self):
        """Alias sin tipo frío con el cerrojo tomado — carga real falla cerrado."""
        provider = _FakeProvider()
        fd = os.open(self.ruta, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            self.voze.limitar_modelos(provider, {"voxtral-realtime": "/instancia/voxtral"},
                                      cerrojo_ruta=self.ruta)
            with self.assertRaises(ValueError):
                provider.load_model("voxtral-realtime")
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestConversacionCerrojo(unittest.TestCase):
    """Cerrojo por conversación (haru-mlx): lo toma al empezar la conversación, lo suelta en finally
    (incluida la excepción), proyecta listo/fin y falla cerrado cuando el cerrojo sigue tomado."""

    def setUp(self):
        exigir_aislado()
        from gestor_modelos import haru_servicio_ejecutor

        self.he = haru_servicio_ejecutor
        _activos_limpios()
        self.tmp = _carpeta_tmp()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.ruta = os.path.join(self.tmp, "cerrojo.lock")

    class _Sesion:
        frame_samples = 3200

        def __init__(self, tramas=None, trama_factory=None):
            self._tramas = list(tramas or [])
            self._trama_factory = trama_factory

        def start(self):
            if self._trama_factory is not None:
                return self._trama_factory()
            class _Trama:
                def __init__(self, text="", audio=b"\x00\x00\x00\x00", done=False):
                    self.text, self.audio, self.done = text, audio, done
            return _Trama(text="hola", audio=b"\x00\x00\x00\x00")

        @property
        def frames_ready(self):
            return bool(self._tramas)

        def feed(self, _audio):
            pass

        def step(self):
            return self._tramas.pop(0)

    class _Ws:
        def __init__(self, mensajes=None):
            self.mensajes = list(mensajes or [])
            self.enviados = []
            self.cerrado = False

        def __aiter__(self):
            async def iterador():
                for m in self.mensajes:
                    yield m
            return iterador()

        async def send(self, mensaje):
            self.enviados.append(mensaje)

        async def close(self):
            self.cerrado = True
            return self

    def _parametros(self, estado=None, sesion=None, cerrojo_ruta=None):
        return dict(cerrojo_ruta=self.ruta if cerrojo_ruta is None else cerrojo_ruta,
                    estado=estado if estado is not None else {"ultima": time.monotonic(), "abiertas": 0},
                    cerrojo_unico=asyncio.Lock(),
                    sesion_factory=lambda: sesion if sesion is not None else self._Sesion(),
                    palabras=[], subcadenas=[],
                    audio_a_bytes=lambda audio: bytes(audio),
                    bytes_a_trama_audio=lambda data: data,
                    connection_closed=Exception)

    def test_conversacion_toma_suelta_y_proyecta(self):
        estado = {"ultima": time.monotonic(), "abiertas": 0}
        ws = self._Ws([json.dumps({"tipo": "fin"})])

        async def main_():
            await self.he._conversar(ws, **self._parametros(estado=estado))

        asyncio.run(main_())
        enviados = [str(m) for m in ws.enviados]
        self.assertTrue(any("listo" in m for m in enviados), enviados)
        self.assertTrue(any("fin" in m for m in enviados), enviados)
        self.assertEqual(estado["abiertas"], 0)
        # el cerrojo quedó libre tras la conversación
        descripcion = os.open(self.ruta, os.O_RDWR)
        try:
            fcntl.flock(descripcion, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.flock(descripcion, fcntl.LOCK_UN)
        finally:
            os.close(descripcion)

    def test_conversacion_libera_en_excepcion(self):
        estado = {"ultima": time.monotonic(), "abiertas": 0}

        class _SesionFalla(self._Sesion):
            def start(self):
                raise RuntimeError("fallo simulado")

        ws = self._Ws([])

        async def main_():
            try:
                await self.he._conversar(ws, **self._parametros(estado=estado, sesion=_SesionFalla()))
            except RuntimeError:
                pass

        asyncio.run(main_())
        self.assertEqual(estado["abiertas"], 0)
        descripcion = os.open(self.ruta, os.O_RDWR)
        try:
            fcntl.flock(descripcion, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.flock(descripcion, fcntl.LOCK_UN)
        finally:
            os.close(descripcion)

    def test_conversacion_falla_cerrado_con_cerrojo_tomado(self):
        fd = os.open(self.ruta, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            ws = self._Ws([])

            async def main_():
                await self.he._conversar(ws, **self._parametros(estado={"ultima": time.monotonic(), "abiertas": 0}))

            asyncio.run(main_())
            enviados = [str(m) for m in ws.enviados]
            self.assertTrue(any("ocupado" in m for m in enviados), enviados)
            self.assertTrue(ws.cerrado)
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMurallaVozOcioso(unittest.TestCase):
    """La muralla de carga solo bloquea con una generación o una carga EN CURSO: el servicio de voz o de
    Haru vivo pero ocioso no bloquea la carga de otro modelo."""

    def setUp(self):
        exigir_aislado()
        from gestor_modelos import carga

        self.carga = carga
        _activos_limpios()

    def test_voz_ociosa_no_bloquea_la_muralla(self):
        """Servicio de voz vivo y ocioso: la muralla no bloquea (solo generación/migración/carga en curso)."""
        from gestor_modelos import generar, trabajos, voz_servicio

        with mock.patch.object(voz_servicio, "estado", lambda: {"estado": "activo"}), \
                mock.patch.object(generar, "en_uso", return_value=[]), \
                mock.patch.object(trabajos, "listar", return_value=[]):
            self.assertIsNone(self.carga._muralla_carga())

    def test_generacion_bloquea_la_muralla(self):
        from gestor_modelos import generar
        with mock.patch.object(generar, "en_uso", return_value=["generación con mlx-audio"]):
            bloqueo = self.carga._muralla_carga()
        self.assertIsNotNone(bloqueo)
        self.assertIn("generación con mlx-audio", bloqueo["mensaje"])

    def test_carga_en_curso_bloquea_la_muralla(self):
        import gestor_modelos.trabajos as trabajos_mod

        with mock.patch.object(trabajos_mod, "vivo", lambda t: True), \
                mock.patch.object(trabajos_mod, "listar",
                                  return_value=[{"tipo": "carga_modelo", "id": "otra", "pid": 1, "inicio": "x"}]):
            bloqueo = self.carga._muralla_carga(trabajo_actual="actual")
        self.assertIsNotNone(bloqueo)
        self.assertIn("carga de un modelo en curso", bloqueo["mensaje"])

    def test_carga_actual_no_se_delata_a_si_misma(self):
        from gestor_modelos import trabajos

        with mock.patch.object(trabajos, "vivo", lambda t: True), \
                mock.patch.object(trabajos, "listar",
                                  return_value=[{"tipo": "carga_modelo", "id": "actual", "pid": 1, "inicio": "x"}]):
            self.assertIsNone(self.carga._muralla_carga(trabajo_actual="actual"))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCableadoMain(unittest.TestCase):
    """Cableado de producción del cerrojo de turno: `main()` de cada ejecutor debe pasar `conf["cerrojo"]` hasta el
    consumidor (la carga del modelo en la voz; la conversación en Haru). Se ejecuta `main()` real con dobles de sus
    dependencias pesadas (`uvicorn`, `mlx_audio`, `numpy`, `websockets`, `haru_mlx`) y el cerrojo tomado desde fuera.
    Si `main()` pasara `cerrojo_ruta=None` (MUT3b, MUT4b), estas pruebas fallan. Sin motores ni servicios reales."""

    def setUp(self):
        exigir_aislado()
        _activos_limpios()
        self.tmp = _carpeta_tmp()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.ruta = os.path.join(self.tmp, "cerrojo-turno.lock")

    def _tomar_desde_fuera(self):
        """Toma el flock del cerrojo de turno desde otro descriptor: queda ocupado para el gestor."""
        fd = os.open(self.ruta, os.O_CREAT | os.O_RDWR, 0o600)
        self.addCleanup(os.close, fd)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_voz_main_pasa_el_cerrojo_a_la_carga(self):
        from gestor_modelos import voz_servicio_ejecutor as voz

        class Proveedor:
            def __init__(self):
                self.models = {}

            def load_model(self, ruta):
                return ("original", ruta)

        proveedor = Proveedor()
        srv = types.ModuleType("mlx_audio.server")
        srv.model_provider, srv.app = proveedor, object()
        paquete = types.ModuleType("mlx_audio")
        paquete.server = srv
        uvicorn = types.ModuleType("uvicorn")
        fd_hijo = os.open(self.ruta, os.O_CREAT | os.O_RDWR, 0o600)   # el fd que el gestor pasa al hijo con pass_fds
        cerrados = []

        def run(*args, **kwargs):   # al servir, el fd heredado ya debe estar cerrado
            try:
                os.fstat(fd_hijo)
            except OSError:
                cerrados.append(True)
        uvicorn.run = run
        conf = {"puerto": 1, "token": "t", "modelos": {"voxtral-realtime": "/snap/voxtral"},
                "cerrojo": self.ruta, "cerrojo_fd": fd_hijo, "reposo_s": 1e9}
        self._tomar_desde_fuera()
        with mock.patch.dict(sys.modules, {"mlx_audio": paquete, "mlx_audio.server": srv, "uvicorn": uvicorn}), \
                mock.patch.object(sys, "stdin", io.StringIO(json.dumps(conf))), \
                mock.patch.object(voz, "CERROJO_CARGA_ESPERA_S", 0.2):
            self.assertEqual(voz.main(), 0)
            # alias sin tipo en frío con el cerrojo de turno tomado: la carga debe fallar cerrado, no cargar
            with self.assertRaises(ValueError):
                proveedor.load_model("voxtral-realtime")
        self.assertEqual(cerrados, [True], "main() debe cerrar el fd heredado antes de servir")

    def test_haru_main_pasa_el_cerrojo_a_la_conversacion(self):
        from gestor_modelos import haru_servicio_ejecutor as haru

        capturado, sesiones = {}, []

        class Parar(Exception):
            """Corta `main()` al registrar el manejador, antes de servir de verdad."""

        class Servidor:   # doble de websockets.asyncio.server.serve
            def __init__(self, manejador):
                capturado["manejador"] = manejador

            async def __aenter__(self):
                raise Parar()

            async def __aexit__(self, *args):
                return False

        class SesionFalsa:   # si se llega aquí, el cerrojo de turno no ha frenado la conversación
            def __init__(self, *args, **kwargs):
                sesiones.append(True)
                raise RuntimeError("sesión creada con el cerrojo de turno tomado")

        class Ws:
            def __init__(self):
                self.enviados = []

            async def send(self, mensaje):
                self.enviados.append(mensaje)

            async def close(self):
                return None

        websockets = types.ModuleType("websockets")
        ws_asyncio = types.ModuleType("websockets.asyncio")
        ws_servidor = types.ModuleType("websockets.asyncio.server")
        ws_servidor.serve = lambda manejador, host, puerto, **kwargs: Servidor(manejador)
        ws_excepciones = types.ModuleType("websockets.exceptions")
        ws_excepciones.ConnectionClosed = type("ConnectionClosed", (Exception,), {})
        haru_mlx = types.ModuleType("haru_mlx")
        haru_mlx.DuplexConfig = lambda **kwargs: None
        haru_mlx.DuplexSession = SesionFalsa
        haru_mlx.HaruModel = types.SimpleNamespace(from_pretrained=lambda ruta: object())
        audio = types.ModuleType("haru_mlx.audio")
        audio.load_audio = lambda ruta: ruta
        audio.prepare_reference = lambda entrada: entrada
        modulos = {"numpy": types.ModuleType("numpy"), "websockets": websockets,
                   "websockets.asyncio": ws_asyncio, "websockets.asyncio.server": ws_servidor,
                   "websockets.exceptions": ws_excepciones, "haru_mlx": haru_mlx, "haru_mlx.audio": audio}
        conf = {"puerto": 1, "token": "t", "modelo": "m", "referencia": "r", "sistema": "", "reposo_s": 1e9,
                "codigo": self.tmp, "exclusiones": {"palabras": ["x"], "subcadenas": []},
                "cerrojo": self.ruta}
        self._tomar_desde_fuera()
        ws = Ws()
        with mock.patch.dict(sys.modules, modulos), mock.patch.object(sys, "path", list(sys.path)), \
                mock.patch.object(sys, "stdin", io.StringIO(json.dumps(conf))), \
                mock.patch.object(haru, "CERROJO_ESPERA_S", 0.2):
            with self.assertRaises(Parar):
                haru.main()
            try:
                asyncio.run(capturado["manejador"](ws))
            except Exception:   # con la mutación la sesión se intenta crear: se comprueba abajo
                pass
        self.assertEqual(sesiones, [], "la conversación no debe abrir sesión con el cerrojo de turno tomado")
        self.assertTrue(any('"ocupado"' in m for m in ws.enviados), ws.enviados)


if __name__ == "__main__":
    unittest.main()

