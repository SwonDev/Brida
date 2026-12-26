"""Muralla de carga y fallo cerrado de la reserva de memoria.

Estado simulado, sin cargar ningún modelo: doble de `generar.en_uso()` y dobles de los
lecturas de `memoria`. La muralla: no se carga con generación, migración, voz o conversación
con Haru en marcha (y no se carga si no se puede saber, fallo cerrado). La reserva: nunca
queda en 0 cuando `modelo()` falla o no da base — reserva conservadora desde los pesos y el
motivo registrado en el detalle.
"""
from __future__ import annotations

import os
import subprocess
import shutil
import tempfile
import sys
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402

from gestor_modelos import rutas  # noqa: E402
SANBOX_DIR = rutas.NVME_PRUEBAS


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
        tmp = tempfile.mkdtemp(prefix="gestor-guard02-", dir=SANBOX_DIR)
        self.addCleanup(shutil.rmtree, tmp, True)
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_guard02_carga", "-v"],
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


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMurallaDeCarga(unittest.TestCase):
    def setUp(self):
        exigir_aislado()
        from gestor_modelos import carga

        self.carga = carga
        self._diag = carga.diagnostico
        self.addCleanup(setattr, carga, "diagnostico", self._diag)

    def preparar(self, *args, diag=None, en_uso=None, **kwargs):
        self.carga.diagnostico = lambda ident, contexto=None: diag or diagnostico_falso()
        with mock.patch("gestor_modelos.generar.en_uso",
                        return_value=en_uso if en_uso is not None else []):
            return self.carga.preparar(*args, **kwargs)

    def test_cargar_con_generacion_en_curso_no_se_prepara(self):
        llamadas = []
        with mock.patch("gestor_modelos.generar.en_uso",
                        return_value=["generación con comfyui"]):
            self.carga.diagnostico = lambda ident, contexto=None: diagnostico_falso()
            sal = self.carga.preparar("cargar", "qwen2.5-0.5b-instruct-4bit",
                                      ejecutar=lambda *a: llamadas.append(a))
        self.assertEqual(sal["estado"], "fallo")
        self.assertEqual(sal["error"]["codigo"], "ocupado")
        self.assertIn("generación con comfyui", sal["error"]["mensaje"])
        self.assertEqual(llamadas, [])
        from gestor_modelos import trabajos
        self.assertEqual([t["id"] for t in trabajos.listar()
                          if t.get("tipo") == "carga_modelo"], [])

    def test_reiniciar_con_voz_en_curso_no_se_prepara(self):
        llamadas = []
        with mock.patch("gestor_modelos.generar.en_uso",
                        return_value=["servicio de voz"]):
            self.carga.diagnostico = lambda ident, contexto=None, **_: diagnostico_falso(cargado=True)
            sal = self.carga.preparar("reiniciar", "qwen2.5-0.5b-instruct-4bit",
                                      ejecutar=lambda *a: llamadas.append(a))
        self.assertEqual(sal["estado"], "fallo")
        self.assertEqual(sal["error"]["codigo"], "ocupado")
        self.assertIn("servicio de voz", sal["error"]["mensaje"])
        self.assertEqual(llamadas, [])

    def test_liberar_no_se_bloquea_por_la_muralla(self):
        with mock.patch("gestor_modelos.generar.en_uso",
                        return_value=["generación con comfyui"]):
            self.carga.diagnostico = lambda ident, contexto=None, **_: diagnostico_falso(cargado=True)
            sal = self.carga.preparar("liberar", "qwen2.5-0.5b-instruct-4bit")
        self.assertEqual(sal["estado"], "preparado")
        self.assertIsNone(sal["error"])

    def test_en_uso_ilegible_no_se_carga_por_seguridad(self):
        with mock.patch("gestor_modelos.generar.en_uso", side_effect=RuntimeError("boom")):
            self.carga.diagnostico = lambda ident, contexto=None: diagnostico_falso()
            sal = self.carga.preparar("cargar", "qwen2.5-0.5b-instruct-4bit",
                                      ejecutar=lambda *a: None)
        self.assertEqual(sal["estado"], "fallo")
        self.assertEqual(sal["error"]["codigo"], "ocupado")
        self.assertIn("seguridad", sal["error"]["mensaje"])

    def test_sin_trabajos_se_prepara(self):
        sal = self.preparar("cargar", "qwen2.5-0.5b-instruct-4bit")
        self.assertEqual(sal["estado"], "preparado")
        self.assertIsNone(sal["error"])

    def test_la_muralla_bloquea_al_revalidar_en_el_hijo(self):
        from gestor_modelos import carga as mc, trabajos

        meta = {"accion": "cargar", "modelo": "qwen2.5-0.5b-instruct-4bit",
                "contexto": 32768, "contexto_configurado": 32768}
        t = trabajos.registrar("carga_modelo", meta)
        jid = t["id"]
        diag_real, cargar_real, activo_real = mc.diagnostico, mc._cargar, mc._activo
        try:
            mc.diagnostico = lambda ident, contexto=None: diagnostico_falso()
            mc._cargar = lambda ident, d, paso: {"estado": "aplicado", "accion": "cargar",
                                                 "modelo": ident, "cargado": True, "efectos": []}
            mc._activo = lambda ident: {"activo": False, "propio": False, "puerto": None,
                                        "servicio": None, "salud": None, "usuarios": [], "en_vuelo": 0,
                                        "trabajando": False}
            with mock.patch("gestor_modelos.generar.en_uso",
                            return_value=["migración de runtimes en curso"]):
                salida = mc.ejecutar_trabajo(jid)
        finally:
            mc.diagnostico, mc._cargar, mc._activo = diag_real, cargar_real, activo_real
        self.assertEqual(salida["estado"], "fallido")
        job = trabajos.leer(jid)
        self.assertEqual(job["estado"], "fallido")
        error = (job.get("meta") or {}).get("error") or {}
        self.assertEqual(error.get("codigo"), "ocupado")
        self.assertIn("migración de runtimes en curso", error.get("mensaje") or "")

    def test_generacion_que_empieza_durante_liberar_aborta_antes_de_cargar(self):
        """Carrera determinista: una generación que empieza dentro de _liberar no debe cargar.

        La barrera fuerza a que la generación arranque mientras _liberar está en marcha; el padre
        debe revalidar la muralla después de _liberar y abortar antes de _cargar. En el código
        anterior esto falla: la única revalidación ocurre antes de _liberar, así que la
        generación pasa desapercibida y _cargar se ejecuta.
        """
        import threading

        from gestor_modelos import carga as mc, trabajos

        meta = {"accion": "reiniciar", "modelo": "qwen2.5-0.5b-instruct-4bit",
                "contexto": 32768, "contexto_configurado": 32768}
        t = trabajos.registrar("carga_modelo", meta)
        jid = t["id"]
        en_curso: list[str] = []
        en_liberar = threading.Event()
        barrera = threading.Barrier(2)
        llamadas_cargar: list[str] = []

        def falso_liberar(ident, d, paso, **_):
            en_liberar.set()
            barrera.wait(timeout=5)   # no devuelve hasta que la generación ya se arrancó
            return {"estado": "aplicado", "accion": "liberar", "modelo": ident, "cargado": False,
                    "efectos": [f"«{d.get('nombre') or ident}» parado"]}

        def hilo_generacion():
            en_liberar.wait(timeout=5)   # la generación empieza dentro de _liberar
            en_curso.append("generación con comfyui")
            barrera.wait(timeout=5)

        def cargar_falso(ident, d, paso):
            llamadas_cargar.append(ident)
            return {"estado": "aplicado", "accion": "cargar", "modelo": ident,
                    "cargado": True, "efectos": []}

        hilos = threading.Thread(target=hilo_generacion, daemon=True)
        hilos.start()
        diag_real, liberar_real, cargar_real, activo_real = (
            mc.diagnostico, mc._liberar, mc._cargar, mc._activo)
        try:
            mc.diagnostico = lambda ident, contexto=None: diagnostico_falso(cargado=True)
            mc._liberar = falso_liberar
            mc._cargar = cargar_falso
            mc._activo = lambda ident: {"activo": False, "propio": False, "puerto": None,
                                        "servicio": None, "salud": None, "usuarios": [], "en_vuelo": 0,
                                        "trabajando": False}
            with mock.patch("gestor_modelos.generar.en_uso",
                            side_effect=lambda ignorar=frozenset(), solo_trabajo=False: list(en_curso)):
                salida = mc.ejecutar_trabajo(jid)
        finally:
            mc.diagnostico, mc._liberar, mc._cargar, mc._activo = diag_real, liberar_real, cargar_real, activo_real
            hilos.join(timeout=5)
        self.assertEqual(salida["estado"], "fallido")
        job = trabajos.leer(jid)
        self.assertEqual(job["estado"], "fallido")
        error = (job.get("meta") or {}).get("error") or {}
        self.assertEqual(error.get("codigo"), "ocupado")
        self.assertIn("generación con comfyui", error.get("mensaje") or "")
        self.assertEqual(llamadas_cargar, [])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestReservaChatsFalloCerrado(unittest.TestCase):
    CAT = {
        "inkling-2-mini": {
            "nombre": "Inkling 2 Mini", "motor": "mtplx", "motor_elegido": "mtplx",
            "pesos_gib": 18.8, "kv_kib_por_token": 192, "contexto": 262144, "contexto_max": 1048576,
        },
    }

    def setUp(self):
        exigir_aislado()
        from gestor_modelos import memoria

        self.m = memoria

    def vivo(self, huella=None):
        return {
            "total_gib": 128, "wired_gib": 62.2, "libre_gib": 65.8, "presion": 1,
            "modelos": {"inkling-2-mini": {"huella_gib": huella, "trabajando": False,
                                           "kv_en_uso": {"n_ctx": 262144, "prefill_tokens": None}}},
        }

    def test_reserva_nunca_queda_en_cero_si_modelo_falla_sin_huella(self):
        with mock.patch.object(self.m, "catalogo", return_value=dict(self.CAT)), \
             mock.patch.object(self.m, "modelo", side_effect=RuntimeError("boom")):
            r = self.m.reserva_chats(self.vivo())
        self.assertGreater(r["reserva_gib"], 0.0)
        self.assertEqual(r["detalle"][0]["id"], "inkling-2-mini")
        self.assertGreaterEqual(r["detalle"][0]["ocupa_gib"], 18.8)

    def test_reserva_conserva_pesos_y_registra_el_motivo(self):
        with mock.patch.object(self.m, "catalogo", return_value=dict(self.CAT)), \
             mock.patch.object(self.m, "modelo", side_effect=RuntimeError("boom")):
            r = self.m.reserva_chats(self.vivo())
        detalle = r["detalle"][0]
        self.assertIn("motivo", detalle)
        self.assertTrue(detalle["motivo"])

    def test_reserva_con_huella_llega_al_error_y_a_la_huella(self):
        with mock.patch.object(self.m, "catalogo", return_value=dict(self.CAT)), \
             mock.patch.object(self.m, "modelo", side_effect=RuntimeError("boom")):
            r = self.m.reserva_chats(self.vivo(huella=61.2))
        self.assertEqual(r["detalle"][0]["ocupa_gib"], 61.2)
        self.assertTrue(r["detalle"][0]["motivo"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestReservaGeneracion(unittest.TestCase):
    """Reserva atómica de carga: cerrojos de todos los motores desde antes de _liberar hasta después
    de _cargar. Sin motores reales: dobles de _cargar/_liberar/_activo y cerrojos reales tomados
    desde la prueba con fcntl, con barreras (sin sleeps)."""

    def setUp(self):
        exigir_aislado()
        from gestor_modelos import carga

        self.carga = carga

    def _trabajo(self, accion="cargar"):
        from gestor_modelos import trabajos

        meta = {"accion": accion, "modelo": "qwen2.5-0.5b-instruct-4bit",
                "contexto": 32768, "contexto_configurado": 32768}
        t = trabajos.registrar("carga_modelo", meta)
        return t["id"]

    def _diag(self, **kwargs):
        return lambda ident, contexto=None: diagnostico_falso(**kwargs)

    def _activo(self):
        return lambda ident: {"activo": False, "propio": False, "puerto": None,
                               "servicio": None, "salud": None, "usuarios": [], "en_vuelo": 0,
                               "trabajando": False}

    def _dobles(self, *, llamadas_cargar=None, llamadas_liberar=None,
                falso_cargar=None, falso_liberar=None):
        from gestor_modelos import carga as mc

        diag_real, cargar_real, liberar_real, activo_real, espera_real = (
            mc.diagnostico, mc._cargar, mc._liberar, mc._activo, mc.RESERVA_ESPERA_S)

        def aplicar():
            mc.diagnostico = self._diag()
            if falso_cargar is not None:
                mc._cargar = falso_cargar
            elif llamadas_cargar is not None:
                mc._cargar = lambda ident, d, paso: (
                    llamadas_cargar.append(ident),
                    {"estado": "aplicado", "accion": "cargar", "modelo": ident,
                     "cargado": True, "efectos": []})[1]
            if falso_liberar is not None:
                mc._liberar = falso_liberar
            elif llamadas_liberar is not None:
                mc._liberar = lambda ident, d, paso, **_: (
                    llamadas_liberar.append(ident),
                    {"estado": "aplicado", "accion": "liberar", "modelo": ident,
                     "cargado": False, "efectos": []})[1]
            mc._activo = self._activo()
            mc.RESERVA_ESPERA_S = 0.0

        def restaurar():
            mc.diagnostico = diag_real
            mc._cargar = cargar_real
            mc._liberar = liberar_real
            mc._activo = activo_real
            mc.RESERVA_ESPERA_S = espera_real

        return aplicar, restaurar

    def test_reserva_aborta_con_cerrojo_tomado_aunque_muralla_ve_vacio(self):
        """Carrera de la reserva: el cerrojo está tomado cuando la reserva lo toma; la muralla
        pudo ver vacío antes de que el hijo empiece. Sin _cargar."""
        import fcntl
        from gestor_modelos import generar, trabajos

        jid = self._trabajo("cargar")
        ruta = generar._cerrojo_motor("comfyui")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        fd = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        llamadas = []
        aplicar, restaurar = self._dobles(llamadas_cargar=llamadas)
        aplicar()
        try:
            # La muralla ve vacío (la generación llegó durante la preparación del trabajo):
            # solo la reserva puede detectar la carrera.
            with mock.patch("gestor_modelos.generar.en_uso", return_value=[]):
                salida = self.carga.ejecutar_trabajo(jid)
        finally:
            restaurar()
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)
        self.assertEqual(salida["estado"], "fallido")
        job = trabajos.leer(jid)
        self.assertEqual(job["estado"], "fallido")
        error = (job.get("meta") or {}).get("error") or {}
        self.assertEqual(error.get("codigo"), "ocupado")
        self.assertIn("comfyui", error.get("mensaje") or "")
        self.assertEqual(llamadas, [])

    def test_reserva_aborta_reiniciar_sin_liberar_ni_cargar(self):
        """Misma carrera para reiniciar: la reserva frena ANTES de _liberar y de _cargar."""
        import fcntl
        from gestor_modelos import generar, trabajos

        jid = self._trabajo("reiniciar")
        ruta = generar._cerrojo_motor("mflux")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        fd = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        llamadas_cargar, llamadas_liberar = [], []
        aplicar, restaurar = self._dobles(llamadas_cargar=llamadas_cargar,
                                          llamadas_liberar=llamadas_liberar)
        aplicar()
        try:
            with mock.patch("gestor_modelos.generar.en_uso", return_value=[]):
                salida = self.carga.ejecutar_trabajo(jid)
        finally:
            restaurar()
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)
        self.assertEqual(salida["estado"], "fallido")
        job = trabajos.leer(jid)
        self.assertEqual(job["estado"], "fallido")
        error = (job.get("meta") or {}).get("error") or {}
        self.assertEqual(error.get("codigo"), "ocupado")
        self.assertIn("mflux", error.get("mensaje") or "")
        self.assertEqual(llamadas_cargar, [])
        self.assertEqual(llamadas_liberar, [])

    def test_preparar_con_cerrojo_tomado_no_se_prepara(self):
        """preparar con el cerrojo real tomado (en_uso real): no se prepara, sin trabajo registrado."""
        import fcntl
        from gestor_modelos import generar, trabajos

        ruta = generar._cerrojo_motor("seed-vc")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        fd = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        diag_real = self.carga.diagnostico
        self.carga.diagnostico = self._diag()
        jobs_before = {t["id"] for t in trabajos.listar()}
        try:
            sal = self.carga.preparar("cargar", "qwen2.5-0.5b-instruct-4bit")
        finally:
            self.carga.diagnostico = diag_real
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)
        self.assertEqual(sal["estado"], "fallo")
        self.assertEqual(sal["error"]["codigo"], "ocupado")
        self.assertIn("seed-vc", sal["error"]["mensaje"])
        self.assertEqual({t["id"] for t in trabajos.listar()} - jobs_before, set())

    def test_carga_en_curso_tiene_la_reserva_de_todos_los_motores(self):
        """Con _cargar bloqueado en una barrera, la reserva tiene los cerrojos de TODOS los
        motores; al soltar la barrera, se sueltan. Sin sleeps: barreras y eventos."""
        import threading
        from gestor_modelos import generar

        jid = self._trabajo("cargar")
        barrera = threading.Barrier(2)
        en_cargar = threading.Event()
        salida_hilo: dict = {}

        def falso_cargar(ident, d, paso):
            en_cargar.set()
            barrera.wait(timeout=5)
            return {"estado": "aplicado", "accion": "cargar", "modelo": ident,
                    "cargado": True, "efectos": []}

        def hilo():
            try:
                salida_hilo["salida"] = self.carga.ejecutar_trabajo(jid)
            except Exception as e:  # noqa: BLE001
                salida_hilo["error"] = e

        aplicar, restaurar = self._dobles(falso_cargar=falso_cargar)
        aplicar()
        t = threading.Thread(target=hilo, daemon=True)
        try:
            t.start()
            self.assertTrue(en_cargar.wait(timeout=5), "la carga no llegó a _cargar")
            for motor in generar.MOTORES:   # el que no carga pesos no estorba a un modelo: se queda fuera
                self.assertEqual(generar.motor_ocupado(motor), motor not in generar.SIN_PESOS,
                                 f"motor_ocupado({motor!r}): la carga reserva los que cargan pesos, y solo esos")
            barrera.wait(timeout=5)
            t.join(timeout=10)
            for motor in generar.MOTORES:
                self.assertFalse(generar.motor_ocupado(motor),
                                 f"motor_ocupado({motor!r}) es True: la reserva no se soltó")
        finally:
            restaurar()
            t.join(timeout=5)
        self.assertIsNone(salida_hilo.get("error"), salida_hilo.get("error"))
        self.assertEqual((salida_hilo.get("salida") or {}).get("estado"), "completado")

    def test_muralla_segunda_no_bloquea_por_voz_ociosa_durante_liberar(self):
        """Una voz que aparece DENTRO de _liberar NO bloquea la muralla segunda. Decisión de producto: la muralla de
        carga solo delata generación, migración y carga en curso; un servicio de voz o de Haru ocioso no bloquea
        otra carga, y la reserva de cerrojos sigue cubriendo la voz real. Antes la muralla delataba la voz; este
        cambio es intencionado y la prueba fija el contrato: la muralla pide `solo_trabajo=True` y la carga
        continúa. Sin sleeps: la voz se registra de forma síncrona."""

        jid = self._trabajo("reiniciar")
        ocupado = []
        llamadas_liberar, llamadas_cargar, solo_trabajo_visto = [], [], []

        def falso_liberar(ident, d, paso, **_):
            llamadas_liberar.append(ident)
            ocupado.append("voz con mic")
            return {"estado": "aplicado", "accion": "liberar", "modelo": ident,
                    "cargado": False, "efectos": []}

        def falso_en_uso(ignorar=frozenset(), solo_trabajo=False):
            solo_trabajo_visto.append(solo_trabajo)
            if solo_trabajo:   # como en la realidad: la muralla de carga omite voz y Haru
                return []
            return [x for x in ocupado
                    if not x.startswith("generación con ") or x.split(" ", 2)[2] not in ignorar]

        aplicar, restaurar = self._dobles(falso_liberar=falso_liberar,
                                          llamadas_cargar=llamadas_cargar)
        aplicar()
        try:
            with mock.patch("gestor_modelos.generar.en_uso", side_effect=falso_en_uso):
                salida = self.carga.ejecutar_trabajo(jid)
        finally:
            restaurar()
        self.assertEqual(salida["estado"], "completado", salida)
        self.assertEqual(llamadas_liberar, ["qwen2.5-0.5b-instruct-4bit"])   # la liberación se ejecutó
        self.assertEqual(llamadas_cargar, ["qwen2.5-0.5b-instruct-4bit"])   # y la voz ociosa no frena la carga
        self.assertIn(True, solo_trabajo_visto)   # la muralla pide solo trabajo en curso

    def test_generacion_que_intenta_empezar_durante_cargar_no_entra(self):
        """Durante _cargar (reserva tomada), generar._turno aplaza la generación que intenta
        empezar; al soltar la reserva, la generación pasa. Sin sleeps: barreras."""
        import threading
        from gestor_modelos import generar

        jid = self._trabajo("reiniciar")
        barrera = threading.Barrier(2)
        en_cargar = threading.Event()
        salida_hilo: dict = {}

        def falso_cargar(ident, d, paso):
            en_cargar.set()
            barrera.wait(timeout=5)
            return {"estado": "aplicado", "accion": "cargar", "modelo": ident,
                    "cargado": True, "efectos": []}

        def falso_liberar(ident, d, paso, **_):
            return {"estado": "aplicado", "accion": "liberar", "modelo": ident,
                    "cargado": False, "efectos": []}

        def hilo():
            try:
                salida_hilo["salida"] = self.carga.ejecutar_trabajo(jid)
            except Exception as e:  # noqa: BLE001
                salida_hilo["error"] = e

        aplicar, restaurar = self._dobles(falso_cargar=falso_cargar, falso_liberar=falso_liberar)
        aplicar()
        t = threading.Thread(target=hilo, daemon=True)
        try:
            t.start()
            self.assertTrue(en_cargar.wait(timeout=5), "la carga no llegó a _cargar")
            trabajo_generacion = generar._Trabajo(__import__("gestor_modelos.trabajos", fromlist=["x"]),
                                                  "trabajo-generacion-de-prueba")
            with generar._turno(trabajo_generacion, "comfyui", 0, espera=0,
                                memoria=lambda b: (True, ""), dormir=lambda s: None) as sitio:
                self.assertIsNone(sitio)   # aplazado: la carga tiene el cerrojo
            barrera.wait(timeout=5)
            t.join(timeout=10)
            with generar._turno(trabajo_generacion, "comfyui", 0, espera=0,
                                memoria=lambda b: (True, ""), dormir=lambda s: None) as sitio:
                self.assertEqual(sitio, "")   # tras soltar la reserva, la generación pasa
        finally:
            restaurar()
            t.join(timeout=5)
        self.assertIsNone(salida_hilo.get("error"), salida_hilo.get("error"))
        self.assertEqual((salida_hilo.get("salida") or {}).get("estado"), "completado")

if __name__ == "__main__":
    unittest.main()
