# portabilidad: fixture sintético — modelos, puertos y rutas inventados dentro de una carpeta temporal
"""Los modelos cargados a la vez comparten el presupuesto de memoria del perfil.

La parte pura prueba `convivencia.repartir` y la vida de `cargas.json`. La del arranque carga el `mcode-servidor` de
verdad en un subproceso con HOME aislado y recorre `servir_modelo` → `comando_backend` → `_liberar_para` hasta el
`exec` del motor, que se captura: solo son dobles la salud de los puertos, la memoria cableada, el apagado y el `exec`.
"""
from __future__ import annotations

import contextlib
import importlib.machinery
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import autoajuste, convivencia, memoria, perfil_rendimiento, procesos, registro_uso, rutas, util  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

RAM = 128.0
PRESUPUESTO = 120.0
SPLASH = {"motor": "splash", "contexto": 524288, "parallel_slots": 8, "contexto_por_peticion": True,
          "pesos_gib": 20, "kv_kib_por_token": 16}
LLAMA = {"motor": "llamacpp", "contexto": 131072, "parallel_slots": 4, "contexto_por_peticion": True,
         "pesos_gib": 30, "kv_kib_por_token": 64}
OMLX = {"motor": "omlx", "contexto": 131072, "parallel_slots": 2, "guardia_gb": 96, "pesos_gib": 20,
        "kv_kib_por_token": 128}   # 22,5 GiB y 16 más por cada petición a contexto completo


def _prevision(spec: dict) -> float:
    """La estimación de la guardia para un modelo sin medir."""
    return spec["pesos_gib"] * 1.05 + 1.5 + spec["contexto"] * spec["kv_kib_por_token"] / 1048576


def _repartir(spec, ocupantes, fijados=(), presupuesto=PRESUPUESTO):
    return convivencia.repartir("nuevo", spec, presupuesto=presupuesto, ocupantes=ocupantes, fijados=set(fijados),
                                ram_gib=RAM, prevision=_prevision)


class Reparto(unittest.TestCase):
    def setUp(self):
        self.enterContext(mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}))

    def test_dos_de_40_caben_y_no_se_tocan(self):
        r = _repartir({**SPLASH, "max_memoria": "40G"}, [{"id": "uno", "gib": 40.0}])
        self.assertEqual((r["estado"], r["spec"]["max_memoria"], r["suma_gib"]), ("cabe", "40G", 80.0))

    def test_junto_a_uno_de_64_baja_su_tope_y_no_su_contexto(self):
        r = _repartir({**SPLASH, "max_memoria": "64G"}, [{"id": "grande", "gib": 64.0}])
        self.assertEqual(r["estado"], "ajustado")
        self.assertEqual(r["spec"], {**SPLASH, "max_memoria": "56G"})
        self.assertLessEqual(r["suma_gib"], PRESUPUESTO)
        self.assertIn("«nuevo» usa como máximo 56 GB en vez de 64", r["motivo"])
        self.assertIn("«grande»", r["motivo"])

    def test_sin_sitio_para_una_peticion_completa_espera(self):
        r = _repartir({**SPLASH, "max_memoria": "64G"}, [{"id": "grande", "gib": 96.0}])
        self.assertEqual((r["estado"], r["spec"]["max_memoria"]), ("espera", "64G"))
        self.assertIn("espera a que haya sitio: necesita 64 GB y «grande» ya ocupan 96 de los 120", r["motivo"])

    def test_lo_fijado_por_la_persona_no_se_toca(self):
        self.assertEqual(_repartir({**SPLASH, "max_memoria": "64G"}, [{"id": "a", "gib": 64.0}],
                                   {"max_memoria"})["estado"], "espera")
        self.assertEqual(_repartir(LLAMA, [{"id": "a", "gib": 64.0}], {"parallel_slots"})["estado"], "espera")

    def test_sin_tope_propio_baja_las_peticiones_hasta_donde_cabe(self):
        # 33 GiB de base y 8 por petición: junto a 64 caben dos (49), no cuatro (65).
        r = _repartir(LLAMA, [{"id": "a", "gib": 64.0}])
        self.assertEqual((r["estado"], r["cambio"]), ("ajustado", {"campo": "parallel_slots", "antes": "4",
                                                                     "despues": "2"}))
        self.assertEqual(r["spec"], {**LLAMA, "parallel_slots": 2})

    def test_el_tope_automatico_se_concreta_solo_si_hay_otros(self):
        auto = {**SPLASH, "max_memoria": "auto"}
        self.assertEqual(_repartir(auto, [])["spec"]["max_memoria"], "auto")
        self.assertEqual(_repartir(auto, [{"id": "a", "gib": 40.0}])["spec"]["max_memoria"], "80G")

    def test_el_tope_de_omlx_cuenta_entero_y_se_ajusta(self):
        omlx = {"motor": "omlx", "contexto": 8192, "pesos_gib": 20, "kv_kib_por_token": 16}
        self.assertEqual(memoria.tope_propio_gib(omlx, RAM), 96.0)
        self.assertEqual(_repartir(omlx, [{"id": "a", "gib": 64.0}])["spec"]["guardia_gb"], 56)

    def test_un_modelo_solo_o_sin_prevision_lo_decide_la_guardia(self):
        self.assertEqual(_repartir({**SPLASH, "max_memoria": "200G"}, [])["estado"], "cabe")
        r = convivencia.repartir("n", LLAMA, presupuesto=PRESUPUESTO, ocupantes=[{"id": "a", "gib": 119.0}],
                                 fijados=set(), ram_gib=RAM, prevision=lambda _s: 0.0)
        self.assertEqual(r["estado"], "cabe")

    def test_los_tamanos_se_leen_como_splash(self):
        for texto, gib in {"64G": 64.0, "2.5g": 2.5, "1024M": 1.0, "40GiB": 40.0, "auto": None, "x": None}.items():   # unidad-literal
            self.assertEqual(memoria.tamano_gib(texto), gib, texto)


    def test_en_omlx_baja_tambien_las_peticiones_que_no_caben_en_el_tope_que_le_queda(self):
        r = _repartir(OMLX, [{"id": "otro", "gib": 70.0}])
        self.assertEqual((r["spec"]["guardia_gb"], r["spec"]["parallel_slots"]), (50, 1))
        self.assertIn("atiende 1 peticiones a la vez en vez de 2", r["motivo"])
        fijas = _repartir(OMLX, [{"id": "otro", "gib": 70.0}], fijados={"parallel_slots"})
        self.assertEqual((fijas["spec"]["guardia_gb"], fijas["spec"]["parallel_slots"]), (50, 2))


class LoQueAnadeBrida(unittest.TestCase):
    """Lo que Brida añade a la configuración del catálogo se quita si no cabe en la memoria de ahora."""
    BASE = {"motor": "llamacpp", "contexto": 65536, "parallel_slots": 1, "pesos_gib": 20, "kv_kib_por_token": 64}

    def setUp(self):
        self.enterContext(mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}))

    def _entra(self, spec, cabe, base=None, fijados=(), ocupantes=()):
        guardia = lambda s: None if cabe(s) else "no cabe ahora"  # noqa: E731
        return convivencia.repartir("nuevo", spec, presupuesto=PRESUPUESTO, ocupantes=list(ocupantes), ram_gib=RAM,
                                    fijados=set(fijados), prevision=_prevision, base=base or self.BASE, guardia=guardia)

    @staticmethod
    def _tokens(tope):
        return lambda s: memoria.spec_total(s)["contexto"] <= tope

    def test_quita_primero_las_peticiones_de_una_en_una(self):
        pedida = {**self.BASE, "parallel_slots": 4, "contexto_por_peticion": True}
        r = self._entra(pedida, self._tokens(3 * 65536))
        self.assertEqual((r["estado"], r["spec"]), ("ajustado", {**pedida, "parallel_slots": 3}))
        self.assertEqual(r["cambio"], {"campo": "parallel_slots", "antes": "4", "despues": "3"})
        self.assertIn("atiende 3 peticiones a la vez en vez de 4", r["motivo"])

    def test_despues_quita_el_contexto_de_mas_y_nunca_baja_del_catalogo(self):
        pedida = {**self.BASE, "contexto": 262144}
        r = self._entra(pedida, self._tokens(131072))
        self.assertEqual(r["spec"]["contexto"], 114688)   # el mayor octavo de lo añadido que cabe
        self.assertEqual(self._entra(pedida, self._tokens(1))["spec"], self.BASE)

    def test_lo_que_fijo_la_persona_no_se_quita_y_espera(self):
        r = self._entra({**self.BASE, "contexto": 262144}, self._tokens(131072), fijados={"contexto"})
        self.assertEqual((r["estado"], r["motivo"], r["spec"]["contexto"]), ("espera", "no cabe ahora", 262144))

    def test_lo_que_cabe_no_se_toca(self):
        pedida = {**self.BASE, "parallel_slots": 4, "contexto_por_peticion": True}
        r = self._entra(pedida, lambda _s: True)
        self.assertEqual((r["estado"], r["spec"], r["motivo"]), ("cabe", pedida, None))

    def test_en_omlx_ninguna_peticion_de_mas_que_no_quepa_en_su_tope(self):
        base = {**OMLX, "guardia_gb": 48, "parallel_slots": 1}
        self.assertEqual(self._entra({**base, "parallel_slots": 3}, lambda _s: True, base)["spec"]["parallel_slots"], 1)
        self.assertEqual(self._entra({**base, "parallel_slots": 3, "guardia_gb": 60}, lambda _s: True,
                                     base)["spec"]["parallel_slots"], 2)


class PlanConTope(unittest.TestCase):
    @staticmethod
    def _plan(spec, perfil, ram=96.0, fijados=()):
        return perfil_rendimiento.plan_modelo("m", spec, perfil, ram_gib=ram, fijados=set(fijados), medida=lambda *_: None)

    def test_equilibrado_no_anuncia_un_tope_que_no_aplica(self):
        for spec, tope in (({**SPLASH, "max_memoria": "100G"}, 100.0), (OMLX, 96.0)):
            plan = self._plan(spec, "equilibrado")
            self.assertEqual((plan["tope_gib"], plan["cabe"]), (tope, False), spec["motor"])

    def test_el_tope_de_omlx_fijado_por_la_persona_no_se_toca(self):
        for fijado in ({"guardia_gb": 96}, {"motores": {"omlx": {"guardia_gb": 96}}}):
            fijados = set(perfil_rendimiento.valores_fijados(fijado))
            plan = self._plan({**OMLX, "motores": {"omlx": {"motor": "omlx", "guardia_gb": 80}}}, "maximo", 64.0, fijados)
            self.assertEqual((plan["tope_gib"], plan["fijado"]), (96.0, ["guardia_gb"]))
        self.assertLess(self._plan(OMLX, "maximo", 64.0)["tope_gib"], 64)

    def test_no_cabe_un_modelo_cuyos_pesos_pasan_de_su_tope(self):
        plan = self._plan({**SPLASH, "pesos_gib": 60, "max_memoria": "64G"}, "economico", 64.0)
        self.assertEqual((plan["tope_gib"], plan["cabe"]), (float(int(memoria.presupuesto_gib(64, "economico"))), False))

    def test_maximo_no_anade_peticiones_que_no_caben_en_el_tope_de_omlx(self):
        spec = {"motor": "omlx", "pesos_gib": 60, "contexto": 262144, "kv_kib_por_token": 32, "parallel_slots": 1,
                "guardia_gb": 96}
        una_mas = memoria.dentro_del_tope({**spec, "parallel_slots": self._plan(spec, "maximo", RAM)["slots"] + 1})
        self.assertEqual(self._plan(spec, "maximo", RAM)["slots"], 3)
        self.assertGreater(_prevision(una_mas), 96)

    def test_el_plan_cuenta_el_tope_y_no_quita_peticiones_que_lo_comparten(self):
        plan = perfil_rendimiento.plan_modelo("m", {**SPLASH, "max_memoria": "64G"}, "maximo", ram_gib=RAM,
                                              fijados=set(), medida=lambda *_: None)
        self.assertEqual((plan["memoria_gib"], plan["slots"], plan["contexto"], plan["cabe"]), (64.0, 8, 524288, True))

    def test_un_tope_mayor_que_el_presupuesto_baja_salvo_que_este_fijado(self):
        spec = {**SPLASH, "max_memoria": "64G"}
        libre = perfil_rendimiento.plan_modelo("m", spec, "maximo", ram_gib=64.0, fijados=set(),
                                               medida=lambda *_: None)
        fijo = perfil_rendimiento.plan_modelo("m", spec, "maximo", ram_gib=64.0, fijados={"max_memoria"},
                                              medida=lambda *_: None)
        self.assertEqual((libre["tope_gib"], libre["cabe"]), (float(int(memoria.presupuesto_gib(64, "maximo"))), True))
        self.assertEqual((fijo["tope_gib"], fijo["cabe"]), (64.0, False))

    def test_el_tope_puesto_en_el_motor_cuenta_como_fijado(self):
        self.assertEqual(perfil_rendimiento.valores_fijados({"motores": {"splash": {"max_memoria": "40G"}}}),
                         {"max_memoria": "40G"})


class Cargas(unittest.TestCase):
    def setUp(self):
        carpeta = self.enterContext(tempfile.TemporaryDirectory(prefix="gestor-cargas-"))
        self.enterContext(mock.patch.object(convivencia, "_ruta", lambda: os.path.join(carpeta, "cargas.json")))
        self.ruta = os.path.join(carpeta, "cargas.json")

    def _apuntar(self, ident, gib=40.0, pid=None):
        r = {"estado": "cabe", "spec": {**SPLASH, "max_memoria": "40G"}, "gib": gib, "cambio": None, "motivo": None,
             "con": [], "fijados": []}
        convivencia.apuntar(ident, r, pid=pid or os.getpid())

    def test_una_carga_dura_lo_que_su_proceso(self):
        hijo = subprocess.Popen(["/bin/sleep", "60"])
        self._apuntar("a", pid=hijo.pid)
        self.assertEqual(list(convivencia.vivas()), ["a"])
        hijo.kill()
        hijo.wait()
        self.assertEqual(convivencia.vivas(), {})

    def test_un_pid_reutilizado_no_cuenta(self):
        self._apuntar("a")
        datos = util.leer_json(self.ruta, {})
        datos["cargas"]["a"]["inicio"] -= 1
        util.guardar_json(self.ruta, datos)
        self.assertEqual(convivencia.vivas(), {})

    def test_se_guarda_privado_y_con_su_configuracion(self):
        self._apuntar("a")
        self.assertEqual(os.stat(self.ruta).st_mode & 0o777, 0o600)
        self.assertEqual(convivencia.vivas()["a"]["configuracion"],
                         {"motor": "splash", "contexto": 524288, "parallel_slots": 8, "max_memoria": "40G",
                          "por_peticion": True})

    def test_la_espera_se_ve_y_se_borra_al_cargar(self):
        self._apuntar("a")
        convivencia.esperar("b", "no hay sitio", {"con": ["a"]})
        self.assertEqual(convivencia.espera_desde("b", 0), "no hay sitio")
        self.assertIsNone(convivencia.espera_desde("b", 9e9))
        self.assertEqual([e["id"] for e in convivencia.informe(RAM)["esperas"]], ["b"])
        self._apuntar("b")
        self.assertIsNone(convivencia.espera_desde("b", 0))

    def test_no_caber_por_ahora_no_se_publica(self):
        convivencia.apuntar("b", {"estado": "espera", "spec": SPLASH, "motivo": "no hay sitio", "con": ["a"]},
                            pid=os.getpid())
        self.assertIsNone(convivencia.espera_desde("b", 0))

    def test_una_espera_dura_lo_que_los_modelos_por_los_que_espera(self):
        hijo = subprocess.Popen(["/bin/sleep", "60"])
        self.addCleanup(hijo.wait)
        self.addCleanup(hijo.kill)
        self._apuntar("a", pid=hijo.pid)
        convivencia.esperar("b", "no hay sitio", {"con": ["a"]})
        hijo.kill()
        hijo.wait()
        self.assertEqual(convivencia.informe(RAM)["esperas"], [])
        with mock.patch.object(convivencia.time, "time", lambda: 9e9):   # y al escribir de nuevo desaparece del archivo
            self._apuntar("c")
        self.assertNotIn("b", util.leer_json(self.ruta, {})["esperas"])

    def test_una_espera_por_un_servicio_sin_apuntar_dura_lo_que_su_puerto(self):
        with convivencia.socket.create_server(("127.0.0.1", 0)) as servidor:
            convivencia.esperar("b", "no hay sitio", {"con": ["a"], "puertos": {"a": servidor.getsockname()[1]}})
            self.assertEqual([e["id"] for e in convivencia.informe(RAM)["esperas"]], ["b"])
        self.assertEqual(convivencia.informe(RAM)["esperas"], [])

    def test_probar_un_modelo_cargado_no_pisa_su_carga(self):
        hijo = subprocess.Popen(["/bin/sleep", "60"])
        self.addCleanup(hijo.wait)
        self.addCleanup(hijo.kill)
        self._apuntar("a")
        prueba = {"estado": "cabe", "spec": {**SPLASH, "max_memoria": "20G", "en_prueba": True}, "gib": 20.0,
                  "cambio": None, "motivo": None, "con": [], "fijados": []}
        convivencia.apuntar("a", prueba, pid=hijo.pid, puerto=8890)
        self.assertEqual(sorted(convivencia.en_memoria()), ["a", "a:8890"])
        hijo.kill()
        hijo.wait()
        self.assertEqual(convivencia.vivas()["a"]["configuracion"]["max_memoria"], "40G")
        self.assertEqual(convivencia.ultima("a")["gib"], 40.0)
        self.assertEqual([m["id"] for m in convivencia.informe(RAM)["modelos"]], ["a"])

    def test_soltar_solo_retira_lo_que_apunto_quien_suelta(self):
        self._apuntar("a")
        convivencia.soltar("a", 1)
        self.assertIn("a", convivencia.vivas())
        convivencia.soltar("a", os.getpid())
        self.assertEqual(convivencia.vivas(), {})


class EnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        with tempfile.TemporaryDirectory(prefix="gestor-convivencia-", dir=rutas.NVME_PRUEBAS) as aislado:
            casa = os.path.join(aislado, "casa")
            os.makedirs(casa)
            r = subprocess.run(
                [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_convivencia.Arranque", "-v"],
                cwd=LIB, capture_output=True, text=True,
                env=entorno.entorno_aislado(sandbox=aislado, GESTOR_TEST_INTERNO="1", GESTOR_LIB=LIB, HOME=casa,
                                            BRIDA_IDIOMA_ORDEN="es", PYTHONDONTWRITEBYTECODE="1"))
        self.assertEqual(r.returncode, 0, r.stderr[-4000:])
        hechas = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        self.assertGreater(int(hechas.group(1)) if hechas else 0, 0, r.stderr[-2000:])


class _Exec(BaseException):
    """El punto donde el servicio se convierte en el motor."""


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class Arranque(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        os.environ["MODELOS_INSTANCIA"] = "mcode"
        sys.argv = ["mcode-servidor", "--instancia", "mcode"]
        cargador = importlib.machinery.SourceFileLoader("mcode_servidor_convivencia", f"{LIB}/bin/mcode-servidor")
        cls.m = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        cargador.exec_module(cls.m)
        raiz = Path(cls.m.H, "AI/runtimes/splash")
        cls.python = raiz / "v1/.venv/bin/python"
        cls.python.parent.mkdir(parents=True)
        cls.python.write_text("#!/bin/sh\n")
        (raiz / ".corregidas.json").write_text('["v1"]')

    def _splash(self, puerto, **extra):
        return {**SPLASH, "binario": str(self.python), "modelo_hf": "org/m", "revision": "a" * 40, "draft": "~/d",
                "compartido": {"puerto": puerto, "servicio": f"ai.prueba.{puerto}"}, **extra}

    def setUp(self):
        Path(convivencia._ruta()).unlink(missing_ok=True)
        Path(registro_uso._cortes()).unlink(missing_ok=True)   # el mismo corte de otra prueba contaría una vez
        self.catalogo = {"grande": self._splash(1, max_memoria="64G"), "nuevo": self._splash(2, max_memoria="64G")}
        self.encendidos, self.apagados, self.ordenes = set(), [], []
        self.wired = 6.0
        self.protegidos = set()

        def detener(_servicio, puerto, _ruta):   # al apagarse el proceso, su carga deja de contar
            self.encendidos.discard(puerto)
            for ident, spec in self.catalogo.items():
                if (spec.get("compartido") or {}).get("puerto") == puerto:
                    convivencia.soltar(ident, os.getppid())
            self.apagados.append(puerto)

        def exec_backend(args, _spec, _ident=None):
            self.ordenes.append(args)
            raise _Exec

        self.enterContext(mock.patch.object(memoria, "presupuesto_gib", lambda *_a: PRESUPUESTO))
        self.m.gestor.catalogo = self.catalogo
        self.m._REPARTOS.clear()
        for nombre, doble in {
            "_RAM_GIB": RAM, "WIRED_TECHO_GIB": 85.3, "TECHO_WIRED_RESULTANTE_GIB": 104.0,
            "wired_gib": lambda: self.wired, "_responde": lambda p, _r: p in self.encendidos,
            "_detener_servicio": detener, "_esperar_ocioso": lambda *_a: True, "exec_backend": exec_backend,
            "_hay_exclusivo": lambda *_a: False, "_servicios_imagen": lambda: [],
            "_cancelar_prueba_de_motor": lambda: None,
        }.items():
            self.enterContext(entorno.sustituir_en_modulos(self.m, nombre, doble))
        self.enterContext(mock.patch.object(self.m.gestor, "refrescar_catalogo", lambda: None))
        self.enterContext(mock.patch.object(self.m.time, "sleep", lambda _s: None))
        self.enterContext(mock.patch.object(self.m.urllib.request, "urlopen", self._urlopen))
        self.enterContext(mock.patch.object(self.m.modalidades, "sin_protegidos",
                                            lambda activos: [a for a in activos if a[2] not in self.protegidos]))
        from gestor_modelos import hardware
        self.enterContext(mock.patch.object(hardware, "perfil", lambda *_a, **_k: {"ram_gib": RAM}))

    def _urlopen(self, peticion, timeout=None):
        puerto = int(re.search(r":(\d+)/", getattr(peticion, "full_url", peticion)).group(1))
        if puerto not in self.encendidos:
            raise OSError("apagado")
        return mock.MagicMock(__enter__=lambda _s: mock.Mock(status=200), __exit__=lambda *_a: False)

    def _servir(self, ident="nuevo", puerto=2):
        """El código de salida o, si llegó a arrancar, la opción `--max-memory` con que lo hizo."""
        self.ordenes.clear()
        try:
            with mock.patch("sys.stderr", new_callable=__import__("io").StringIO) as self.errores:
                return self.m.servir_modelo(ident, puerto)
        except _Exec:
            orden = self.ordenes[-1]
            return orden[orden.index("--max-memory") + 1]

    def _cargado(self, ident, puerto, gib):
        """`ident` encendido por Brida con un tope de `gib`: su proceso es uno que sigue vivo."""
        self.encendidos.add(puerto)
        r = {"estado": "cabe", "spec": self.catalogo[ident], "gib": gib, "cambio": None, "motivo": None, "con": [],
             "fijados": []}
        convivencia.apuntar(ident, r, pid=os.getppid())

    def test_junto_a_uno_de_64_recien_cargado_el_segundo_se_ajusta(self):
        # La memoria cableada sigue baja (el primero aún no ha llenado su tope): la guardia sola lo dejaría pasar.
        self._cargado("grande", 1, 64.0)
        self.assertEqual(self._servir(), "56G")
        self.assertEqual(self.apagados, [])
        cargas = convivencia.vivas()
        self.assertLessEqual(sum(c["gib"] for c in cargas.values()), PRESUPUESTO)
        self.assertEqual(cargas["nuevo"]["configuracion"]["max_memoria"], "56G")
        self.assertIn("en vez de 64", cargas["nuevo"]["motivo"])

    def test_dos_de_40_arrancan_como_siempre(self):
        self.catalogo["nuevo"]["max_memoria"] = self.catalogo["grande"]["max_memoria"] = "40G"
        self._cargado("grande", 1, 40.0)
        self.assertEqual(self._servir(), "40G")

    def test_un_servicio_encendido_sin_apuntar_cuenta_con_lo_del_catalogo(self):
        self.encendidos.add(1)
        self.assertEqual(self._servir(), "56G")

    def test_cuenta_el_tope_con_que_arranco_y_no_el_del_catalogo(self):
        self._cargado("grande", 1, 80.0)
        self.assertEqual(self._servir(), "40G")

    def test_si_no_cabe_ni_ajustado_apaga_lo_ocioso_y_recupera_su_tope(self):
        self._cargado("grande", 1, 96.0)
        self.assertEqual(self._servir(), "64G")
        self.assertEqual(self.apagados, [1])

    def test_si_al_apagar_uno_queda_otro_entra_con_lo_que_le_toca_entonces(self):
        self.catalogo["fijo"] = self._splash(3, max_memoria="40G")
        self.catalogo["nuevo"]["max_memoria"] = "96G"
        self.protegidos.add(3)
        self._cargado("grande", 1, 64.0)
        self._cargado("fijo", 3, 40.0)
        self.assertEqual(self._servir(), "80G")
        self.assertEqual(self.apagados, [1])
        self.assertEqual(convivencia.vivas()["nuevo"]["gib"], 80.0)

    # ── El gestor y el servicio a la vez ─────────────────────────────────────────────────────────────────────
    def _cambiar_con_servicio(self, ocioso: bool) -> tuple[bool, str]:
        """El gestor enciende el servicio de «nuevo», que arranca en otro hilo como lo haría launchd. Hasta que el
        gestor no ha mirado varias veces, no se sabe si «grande» está ocioso."""
        miradas, codigos = threading.Semaphore(0), []

        def servicio():
            codigos.append(self._servir())
            if codigos[0] != 75:
                self.encendidos.add(2)

        def encender(_servicio):
            threading.Thread(target=servicio, daemon=True).start()
            return 0, ""

        def esperar_ocioso(*_a):
            for _ in range(3):
                self.assertTrue(miradas.acquire(timeout=20))
            return ocioso

        def salud(puerto, _ruta):
            miradas.release()
            time_real.wait(0.02)
            return puerto in self.encendidos

        time_real = threading.Event()
        with (entorno.sustituir_en_modulos(self.m, "_esperar_ocioso", esperar_ocioso),
              entorno.sustituir_en_modulos(self.m, "_salud_puerto", salud),
              mock.patch.object(self.m.servicio_launchd, "encender", encender),
              mock.patch.object(self.m.gestor, "es_su_servidor", lambda *_a, **_k: True),
              entorno.sustituir_en_modulos(self.m, "_anotar_huella_puerto", lambda *_a, **_k: None)):
            resultado = self.m.gestor._encender_dedicado("nuevo", {**self.catalogo["nuevo"], "espera_s": 500}, 2, "/health")
        self.codigo = codigos[0]
        return resultado

    def test_cambiar_de_modelo_no_falla_mientras_se_apaga_el_ocioso(self):
        self._cargado("grande", 1, 96.0)
        self.assertEqual(self._cambiar_con_servicio(ocioso=True), (True, "servidor dedicado en :2"))
        self.assertEqual((self.codigo, self.apagados), ("64G", [1]))

    def test_si_el_otro_no_se_vacia_quien_lo_pidio_sabe_por_que(self):
        self._cargado("grande", 1, 96.0)
        ok, motivo = self._cambiar_con_servicio(ocioso=False)
        self.assertFalse(ok)
        self.assertIn("«grande» está respondiendo a otra petición", motivo)
        self.assertEqual((self.codigo, self.apagados), (75, []))

    # ── El backend propio del gestor ─────────────────────────────────────────────────────────────────────────
    def _llama(self, **extra) -> dict:
        pesos, binario = Path(self.m.H, "p.gguf"), Path(self.m.H, "llama-server")
        pesos.write_text("pesos")
        binario.write_text("#!/bin/sh\n")
        binario.chmod(0o755)
        return {"motor": "llamacpp", "binario": str(binario), "pesos": str(pesos), "contexto": 262144,
                "parallel_slots": 1, "pesos_gib": 20, "kv_kib_por_token": 64, "n_gpu_layers": 99, **extra}

    def _asegurar(self, ident="nuevo") -> tuple[bool, str]:
        """Carga `ident` en el backend propio, con un proceso cualquiera en el lugar del motor."""
        gestor = self.m.gestor

        def lanzar(args, *_a):
            self.ordenes.append(args)
            self.motor = subprocess.Popen(["/bin/sleep", "60"])
            self.addCleanup(self.motor.wait)
            self.addCleanup(self.motor.kill)
            return self.motor

        self.addCleanup(lambda: (setattr(gestor, "backend_modelo", None), setattr(gestor, "backend_pid", None)))
        Path(self.m.LOG_BACKEND).parent.mkdir(parents=True, exist_ok=True)
        with (entorno.sustituir_en_modulos(self.m, "popen_backend", lanzar),
              mock.patch.object(gestor, "salud_backend", lambda: True),
              mock.patch.object(gestor, "alias_backend", lambda: None),
              entorno.sustituir_en_modulos(self.m, "_anotar_huella", lambda *_a, **_k: None),
              mock.patch.object(gestor, "modelo_responde", lambda _i: True),
              entorno.sustituir_en_modulos(self.m, "otros_llama_servers", lambda: self.ajenos),
              entorno.sustituir_en_modulos(self.m, "esperar_apps_que_liberan", lambda _s: None)):
            return gestor.asegurar_backend(ident)

    ajenos: list = []

    def test_el_backend_propio_tambien_apaga_al_ocioso(self):
        del self.catalogo["nuevo"]["compartido"]
        self._cargado("grande", 1, 96.0)
        self.assertEqual(self._asegurar(), (True, "arrancado"))
        self.assertEqual(self.apagados, [1])
        self.assertIn("64G", self.ordenes[-1])

    def test_el_backend_propio_no_corta_al_que_responde(self):
        del self.catalogo["nuevo"]["compartido"]
        self._cargado("grande", 1, 96.0)
        with entorno.sustituir_en_modulos(self.m, "_esperar_ocioso", lambda *_a: False):
            ok, motivo = self._asegurar()
        self.assertFalse(ok)
        self.assertIn("está respondiendo a otra petición", motivo)
        self.assertEqual((self.apagados, self.ordenes), ([], []))

    def test_un_modelo_que_no_cabe_ni_solo_no_apaga_a_nadie(self):
        self.catalogo["nuevo"] = self._llama(pesos_gib=110)
        self._cargado("grande", 1, 96.0)
        self.assertFalse(self._asegurar()[0])
        self.assertEqual((self.apagados, self.ordenes), ([], []))

    def test_con_poca_memoria_el_servicio_ocioso_deja_sitio_al_que_se_pide(self):
        self.catalogo["nuevo"] = self._llama(pesos_gib=4, contexto=8192)
        self.encendidos.add(1)
        self.ajenos = [(77, "llama-server --port 1")]

        def detener(_servicio, puerto, _ruta):
            self.ajenos = []
            self.encendidos.discard(puerto)
            self.apagados.append(puerto)
        with (entorno.sustituir_en_modulos(self.m, "_RAM_GIB", 24.0),
              entorno.sustituir_en_modulos(self.m, "_detener_servicio", detener),
              mock.patch.object(memoria, "presupuesto_gib", lambda *_a: 200.0)):
            self.assertEqual(self._asegurar(), (True, "arrancado"))
        self.assertEqual(self.apagados, [1])

    def test_la_carga_del_backend_propio_queda_a_nombre_del_motor(self):
        self.catalogo["nuevo"] = self._llama()
        self.assertEqual(self._asegurar(), (True, "arrancado"))
        self.assertEqual(convivencia.vivas()["nuevo"]["pid"], self.motor.pid)

    # ── La guardia cuenta lo que Brida añade ─────────────────────────────────────────────────────────────────
    def _contexto_y_ranuras(self) -> tuple[str, str]:
        orden = self.ordenes[-1]
        return orden[orden.index("-c") + 1], orden[orden.index("-np") + 1]

    def _servir_llama(self) -> tuple[str, str]:
        self.ordenes.clear()
        with mock.patch("sys.stderr", new_callable=__import__("io").StringIO), self.assertRaises(_Exec):
            self.m.servir_modelo("nuevo", 2)
        return self._contexto_y_ranuras()

    def test_una_peticion_aprendida_solo_se_anade_si_cabe_en_la_memoria_de_ahora(self):
        self.catalogo["nuevo"] = self._llama()
        self._aprendido(parallel_slots=2)
        for arranca in (self._servir_llama, lambda: (self._asegurar(), self._contexto_y_ranuras())[1]):
            self.wired = 6.0
            self.assertEqual(arranca(), ("524288", "2"))
            self.assertTrue(self.m._pide_mas_que_el_catalogo("nuevo"))   # esa medida no vale para la del catálogo
            self.m.gestor.backend_modelo = None
            self.wired = 50.0   # 50 + 38,5 cabe en 104; 50 + 54,5, no
            self.assertEqual(arranca(), ("262144", "1"))
            self.assertFalse(self.m._pide_mas_que_el_catalogo("nuevo"))

    def test_la_guardia_cuenta_el_contexto_de_todas_las_peticiones_del_catalogo(self):
        self.catalogo["nuevo"] = self._llama(parallel_slots=2, contexto_por_peticion=True)   # arranca con -c 524288
        self.wired = 50.0
        self.assertEqual(self._servir(), 75)
        self.assertFalse(self._asegurar()[0])
        self.assertEqual(self.ordenes, [])

    # ── El gestor decide lo mismo que el servicio ────────────────────────────────────────────────────────────
    def _junto_a_un_protegido(self, *, protegido: float, wired: float, actual: float = 0.0, **extra) -> dict:
        """Cómo entra «nuevo», con el perfil Máximo, como servicio y en el backend propio de un gestor que ya tiene
        cargado otro de `actual` GiB: su contexto y sus peticiones, o None si espera."""
        gestor, decisiones = self.m.gestor, {}
        self.catalogo["nuevo"] = self._llama(contexto=65536, contexto_max=1048576, **extra)
        self.protegidos.add(1)
        self._cargado("grande", 1, protegido)

        def parar():
            gestor.backend_modelo, self.wired = None, wired

        with (mock.patch.object(perfil_rendimiento, "activo", lambda: "maximo"), mock.patch.object(gestor, "parar_backend", parar),
              mock.patch.object(gestor, "backend_vivo", lambda: bool(actual and gestor.backend_modelo == "actual")),
              mock.patch.object(gestor, "consumo_backend", actual, create=True)):
            for quien, arrancar in (("servicio", self._servir_o_esperar), ("gestor", self._asegurar)):
                self.ordenes.clear()
                gestor.backend_modelo, self.wired = ("actual", wired + actual) if actual and quien == "gestor" else (None, wired)
                arrancar()
                decisiones[quien] = self._contexto_y_ranuras() if self.ordenes else None
        self.assertEqual(self.apagados, [])
        return decisiones

    def _servir_o_esperar(self) -> None:
        with mock.patch("sys.stderr", new_callable=__import__("io").StringIO), contextlib.suppress(_Exec):
            self.assertEqual(self.m.servir_modelo("nuevo", 2), 75)

    def test_el_gestor_quita_el_contexto_de_mas_igual_que_el_servicio(self):
        d = self._junto_a_un_protegido(protegido=25.0, wired=31.0, pesos_gib=60)
        self.assertEqual(d["gestor"], d["servicio"])
        self.assertGreater(int(d["servicio"][0]), 65536)

    def test_el_gestor_no_cuenta_la_memoria_del_que_va_a_parar(self):
        # «grande» aún no ha llenado su tope: el contexto de más cabe ahora, pero no junto a todo lo que pidió.
        d = self._junto_a_un_protegido(protegido=40.0, wired=6.0, actual=30.0, pesos_gib=60)
        self.assertEqual(d, {"servicio": None, "gestor": None})
        self.assertEqual(self.m.gestor.backend_modelo, "actual")   # sigue cargado

    # ── Pruebas de un modelo ya cargado ──────────────────────────────────────────────────────────────────────
    def test_probar_el_modelo_cargado_conserva_su_carga_y_la_cuenta(self):
        spec = {"id": "grande", **self._splash(8890, max_memoria="64G")}
        ruta = Path(self.m.H, "spec.json")
        ruta.write_text(json.dumps(spec))
        for probar in (lambda: self.m.servir_modelo("grande", 8890, binario=str(self.python)),
                       lambda: self.m.probar_spec(str(ruta), self.m._puertos_prueba().start)):
            self._cargado("grande", 1, 64.0)
            self.ordenes.clear()
            with self.assertRaises(_Exec):
                probar()
            self.assertIn("56G", self.ordenes[-1])   # cuenta los 64 que ya ocupa el servicio
            self.assertEqual(convivencia.vivas()["grande"]["gib"], 64.0)
            self.assertEqual({e["prueba"] for e in convivencia.en_memoria().values() if e.get("prueba")}, {"grande"})
            Path(convivencia._ruta()).unlink()

    def test_un_protegido_cuenta_y_no_se_apaga_asi_que_espera_con_su_motivo(self):
        self.protegidos.add(1)
        self._cargado("grande", 1, 96.0)
        self.assertEqual(self._servir(), 75)
        self.assertEqual((self.apagados, self.ordenes), ([], []))
        self.assertIn("«nuevo» espera a que haya sitio", self.errores.getvalue())
        self.assertIn("«grande»", convivencia.espera_desde("nuevo", 0))
        corte = registro_uso.cortes(0)[-1]
        self.assertEqual((corte["modelo"], corte["tipo"], corte["configuracion"]["max_memoria"], corte["con"]),
                         ("nuevo", "carga_rechazada", "64G", ["grande"]))

    def test_lo_fijado_en_overrides_no_se_ajusta(self):
        self.protegidos.add(1)
        self._cargado("grande", 1, 64.0)
        util.guardar_json(rutas.OVERRIDES, {"nuevo": {"motores": {"splash": {"max_memoria": "64G"}}}})
        self.addCleanup(os.unlink, rutas.OVERRIDES)
        self.assertEqual(self._servir(), 75)

    def _aprendido(self, **cambios):
        base = convivencia.configuracion(self.catalogo["nuevo"])
        util.guardar_json(autoajuste._ruta(), {"modelos": {"nuevo": {"base": base, "cambios": {
            c: {"valor": v, "estado": "probando", "desde": 1} for c, v in cambios.items()}}}})
        self.addCleanup(os.unlink, autoajuste._ruta())

    def _ranuras(self):
        orden = self.ordenes[-1]
        return orden[orden.index("--max-concurrent-requests") + 1]

    def test_arranca_con_lo_aprendido_y_el_reparto_manda_al_final(self):
        self._aprendido(max_memoria="80G", parallel_slots=6)
        self.assertEqual((self._servir(), self._ranuras()), ("80G", "6"))
        self._cargado("grande", 1, 64.0)
        self.assertEqual((self._servir(), self._ranuras()), ("56G", "6"))

    def test_lo_que_fijo_la_persona_manda_sobre_lo_aprendido(self):
        self._aprendido(max_memoria="80G")
        util.guardar_json(rutas.OVERRIDES, {"nuevo": {"max_memoria": "64G"}})
        self.addCleanup(os.unlink, rutas.OVERRIDES)
        self.assertEqual(self._servir(), "64G")
        self.assertEqual(convivencia.vivas()["nuevo"]["fijados"], ["max_memoria"])

    def test_si_cambia_la_base_lo_aprendido_no_se_aplica(self):
        self._aprendido(max_memoria="80G")
        self.catalogo["nuevo"]["contexto"] = 262144
        self.assertEqual(self._servir(), "64G")

    def test_un_arranque_en_curso_ya_ocupa_su_sitio(self):
        # «grande» está cargando: su proceso existe y su puerto aún no responde.
        self._cargado("grande", 1, 64.0)
        self.encendidos.clear()
        self.assertEqual(self._servir(), "56G")

    def test_el_perfil_por_defecto_es_el_equilibrado(self):
        self.assertEqual(perfil_rendimiento.activo(), "equilibrado")
        self.assertEqual(procesos.inicio(os.getpid()), procesos.inicio(os.getpid()))

    def test_el_gestor_propio_dice_que_espera_antes_de_parar_el_suyo(self):
        self._cargado("grande", 1, 96.0)
        self.m.gestor.backend_modelo = "actual"
        self.addCleanup(setattr, self.m.gestor, "backend_modelo", None)
        motivo = self.m.gestor._espera_junto_a_otros("nuevo", self.catalogo["nuevo"])
        self.assertIn("espera a que haya sitio", motivo)
        self.assertNotIn("nuevo", convivencia.vivas())

    def test_un_motor_que_no_arranca_queda_apuntado_con_su_configuracion(self):
        self.assertEqual(self._servir(), "64G")
        Path(self.m.LOG_BACKEND).parent.mkdir(parents=True, exist_ok=True)
        Path(self.m.LOG_BACKEND).write_text("\n=== hoy · nuevo · splash ===\nout of memory\n")
        self.m.anotar_fallo_de_arranque("nuevo")
        corte = registro_uso.cortes(0)[-1]
        self.assertEqual((corte["tipo"], corte["configuracion"]["parallel_slots"]), ("sin_memoria", 8))
        antes = len(registro_uso.cortes(0))
        self.m.anotar_fallo_de_arranque("sin-lanzar")
        self.assertEqual(len(registro_uso.cortes(0)), antes)

    def test_la_linea_de_una_peticion_lleva_configuracion_memoria_y_simultaneas(self):
        self._cargado("grande", 1, 64.0)
        self.m.ACTIVAS["p1"] = {"modelo": "grande", "simultaneas": 3}
        self.addCleanup(self.m.ACTIVAS.clear)
        self.m.registrar_peticion("grande", False, self.m.time.monotonic(), None,
                                  b'{"content": "secreto", "usage": {"prompt_tokens": 9, "completion_tokens": 2}}', "p1")
        linea = registro_uso.peticiones(0)[-1]
        self.assertEqual((linea["simultaneas"], linea["configuracion"]["max_memoria"], linea["con"]), (3, "64G", []))
        self.assertIn("wired_gib", linea)
        self.assertNotIn("secreto", json.dumps(linea))


if __name__ == "__main__":
    unittest.main()
