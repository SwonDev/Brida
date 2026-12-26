# portabilidad: fixture sintético — modelos, puertos y programas inventados
"""A quién apaga Brida para que entre otro modelo: al que menos falta hace, y solo si sirve de algo.

Los gestores de verdad contestan por HTTP y encienden los servicios de tres motores simulados. En la memoria caben dos.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos.pruebas import banco_gestores, entorno
from gestor_modelos.pruebas.banco_gestores import INTERNO, ConGestores, interna


CLASES = ("AQuien", "RelojCambiado", "SoloSiSirve", "OtrosProgramas", "Cruzadas", "ElUso", "Techos")


class EnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_un_home_de_usar_y_tirar(self):
        banco_gestores.pasar(self, "gestor_modelos.pruebas.test_hacer_sitio", CLASES)


class ConTres(ConGestores):
    """Alfa y Gamma encendidos y Beta apagado: para que entre Beta hay que apagar a uno. No tiene pruebas propias."""

    PESOS = 33

    def setUp(self):
        super().setUp()
        self.gamma.encendido = True
        for spec in self.catalogo.values():
            spec["pesos_gib"] = self.PESOS
        for ident in self.catalogo:
            for marca in ("json", "ultimo", "remoto"):
                Path(self._uso(ident, marca)).unlink(missing_ok=True)

    def _wired(self) -> float:
        return 6.0 + 35.0 * sum(m.encendido for m in self.motores.values()) + sum(self.propios.values())

    @staticmethod
    def _uso(ident: str, marca: str) -> str:
        from gestor_modelos import retencion
        ruta = retencion._ruta_uso(ident, marca)
        Path(ruta).parent.mkdir(parents=True, exist_ok=True)
        return ruta

    def _usado(self, ident: str, hace: float, *, por: int | None = None, desde_otro_equipo: bool = False) -> None:
        """`ident` se usó hace esos segundos; `por`, el proceso que lo pidió, si sigue abierto."""
        cuando = time.time() - hace
        for marca in ("ultimo", "remoto") if desde_otro_equipo else ("ultimo",):
            Path(self._uso(ident, marca)).touch()
            os.utime(self._uso(ident, marca), (cuando, cuando))
        if por:
            ruta = Path(self._uso(ident, "json"))
            datos = json.loads(ruta.read_text()) if ruta.exists() else {}
            ruta.write_text(json.dumps({**datos, str(por): {"instancia": "omp", "ts": int(cuando)}}))

    def _encendido(self, ident: str, desde: float) -> None:
        """Brida apuntó entonces que cargaba `ident`."""
        from gestor_modelos import convivencia
        carga = {"estado": "cabe", "spec": self.catalogo[ident], "gib": 1, "cambio": None, "motivo": None, "con": [], "fijados": []}
        with mock.patch.object(convivencia, "time", mock.Mock(time=lambda: desde)):
            convivencia.apuntar(ident, carga, pid=os.getpid())

    def _agente(self) -> int:
        """El PID de un programa abierto."""
        proceso = subprocess.Popen([sys.executable, "-c", "input()"], stdin=subprocess.PIPE)
        self.addCleanup(proceso.wait)
        self.addCleanup(proceso.stdin.close)
        return proceso.pid

    def _entra(self, ident: str = "beta-9b") -> None:
        codigo, cuerpo, _ = self._pedir(ident)
        self.assertEqual((codigo, json.loads(cuerpo) if codigo == 200 else cuerpo), (200, {"de": ident}))


@interna
class AQuien(ConTres):
    def test_al_que_lleva_mas_tiempo_sin_usarse_y_no_al_mas_pesado(self):
        self.catalogo["alfa-7b"]["pesos_gib"] = 35
        self._usado("alfa-7b", 400)
        self._usado("gamma-3b", 4000)
        self._entra()
        self.assertEqual(self.apagados, ["gamma-3b"])

    def test_a_igualdad_al_que_menos_cuesta_volver_a_cargar(self):
        self.catalogo["alfa-7b"]["pesos_gib"] = 35
        for ident in ("alfa-7b", "gamma-3b"):
            self._usado(ident, 4000)
        self._entra()
        self.assertEqual(self.apagados, ["gamma-3b"])

    def test_recien_encendido_y_sin_usar_no_es_el_mas_antiguo(self):
        self._encendido("gamma-3b", time.time())
        self._usado("alfa-7b", 4000)
        self._entra()
        self.assertEqual(self.apagados, ["alfa-7b"])

    def test_antes_un_ocioso_que_esperar_al_que_contesta(self):
        self._usado("alfa-7b", 4000)
        self._usado("gamma-3b", 400)
        self.alfa.slots, self.alfa.ocupado_hasta = True, time.monotonic() + 600
        self._entra()
        self.assertEqual((self.apagados, self.alfa.cortadas), (["gamma-3b"], 0))

    def test_nunca_uno_que_la_persona_mantiene_encendido(self):
        from gestor_modelos import retencion
        self._usado("alfa-7b", 400)
        self._usado("gamma-3b", 4000)
        with mock.patch.object(retencion, "de", lambda ident: {"mantener": True} if ident == "gamma-3b" else {}):
            self._entra()
        self.assertEqual(self.apagados, ["alfa-7b"])

    def test_nunca_uno_que_un_agente_usa_entre_dos_peticiones(self):
        self._usado("alfa-7b", 60)
        self._usado("gamma-3b", 120, por=self._agente())
        self._entra()
        self.assertEqual(self.apagados, ["alfa-7b"])

    def test_tampoco_si_el_agente_esta_en_otro_equipo(self):
        self._usado("alfa-7b", 60)
        self._usado("gamma-3b", 120, desde_otro_equipo=True)
        self._entra()
        self.assertEqual(self.apagados, ["alfa-7b"])

    def test_una_sesion_olvidada_o_que_cambio_de_modelo_no_retiene_el_suyo(self):
        for nombre, preparar in (
            ("olvidada", lambda agente: self._usado("gamma-3b", 4000, por=agente)),
            ("cambió", lambda agente: (self._usado("gamma-3b", 120, por=agente), self._usado("beta-9b", 0, por=agente))),
        ):
            with self.subTest(nombre):
                self.apagados.clear()
                self.alfa.encendido = self.gamma.encendido = True
                self.beta.encendido = False
                Path(self._uso("gamma-3b", "json")).unlink(missing_ok=True)
                self._usado("alfa-7b", 60)
                preparar(self._agente())
                self._entra()
                self.assertEqual(self.apagados, ["gamma-3b"])


@interna
class RelojCambiado(ConTres):
    """Una marca del futuro se escribió antes de poner el Mac en hora: no hace a ese modelo el recién usado."""

    def _cae_gamma(self) -> None:
        self._usado("alfa-7b", 60)
        self._entra()
        self.assertEqual(self.apagados, ["gamma-3b"])

    def test_la_ultima_peticion(self):
        self._usado("gamma-3b", -86400)
        self._cae_gamma()

    def test_la_de_un_programa(self):
        self._usado("gamma-3b", -86400, por=self._agente())
        Path(self._uso("gamma-3b", "ultimo")).unlink()
        self._cae_gamma()

    def test_cuando_se_encendio(self):
        from gestor_modelos import convivencia
        self._encendido("gamma-3b", time.time() + 86400)
        self.assertGreater(convivencia.en_memoria()["gamma-3b"]["desde"], time.time())
        self._cae_gamma()

    def test_la_del_que_entra_no_quita_su_modelo_a_un_agente(self):
        agente = self._agente()
        self._usado("beta-9b", -86400, por=agente)
        self._usado("alfa-7b", 60, por=agente)
        self._usado("gamma-3b", 30)
        self._entra()
        self.assertEqual(self.apagados, ["gamma-3b"])

    def test_tras_reiniciar_un_proceso_con_el_mismo_numero_no_es_aquel_agente(self):
        for inicio, cae in ((1, "alfa-7b"), (None, "gamma-3b")):   # sin saber cuál era, se respeta
            with self.subTest(inicio=inicio):
                self.apagados.clear()
                self.alfa.encendido, self.beta.encendido, self.gamma.encendido = True, False, True
                self._usado("alfa-7b", 60)
                uso = {"instancia": "omp", "ts": int(time.time()) - 60, **({"inicio": inicio} if inicio else {})}
                Path(self._uso("alfa-7b", "json")).write_text(json.dumps({str(self._agente()): uso}))
                self._usado("gamma-3b", 30)
                self._entra()
                self.assertEqual(self.apagados, [cae])

    def test_una_imagen_y_un_modelo_usados_en_el_mismo_segundo_empatan(self):
        """Entonces decide el peso, igual que en el servicio nativo."""
        from gestor_modelos import retencion
        self._usado("gamma-3b", 60)
        ruta = self._uso("gamma-3b", "ultimo")
        os.utime(ruta, (1000.9, 1000.9))
        self.assertEqual((retencion.fecha_de_uso(ruta), type(retencion.fecha_de_uso(ruta))), (1000, int))

    def test_la_app_propone_apagar_el_mismo(self):
        from gestor_modelos import memoria
        self._usado("gamma-3b", -86400)
        self._usado("alfa-7b", 60)
        ocupan = {"alfa-7b": 35.0, "gamma-3b": 35.0}
        with mock.patch.object(memoria, "catalogo", lambda: self.catalogo):
            self.assertEqual(memoria.que_apagar("beta-9b", ocupan, memoria.liberan(ocupan, 30)), ["gamma-3b"])


@interna
class SoloSiSirve(ConTres):
    def _nadie_se_apaga(self, *nombres: str) -> str:
        codigo, motivo, _ = self._pedir()
        self.assertEqual((codigo, self.apagados), (503, []), motivo)
        for nombre in nombres:
            self.assertIn(nombre, motivo)
        self._sin_nada_interno(motivo)
        return motivo

    def test_si_ni_apagando_todo_cabe_no_se_apaga_nada_y_se_dice_que_ocupa(self):
        self.catalogo["beta-9b"]["pesos_gib"] = 120
        self._nadie_se_apaga("«Beta 9B» no cabe", "«Alfa 7B»", "«Gamma 3B»")

    def test_si_lo_que_queda_es_de_la_persona_no_se_apaga_el_otro_para_nada(self):
        self.catalogo["beta-9b"]["pesos_gib"] = 60
        self.protegidos.add(self.alfa.puerto)
        self._nadie_se_apaga("«Alfa 7B»", "«Gamma 3B»")

    def test_si_hacen_falta_dos_y_uno_contesta_no_se_apaga_el_otro(self):
        self.catalogo["beta-9b"]["pesos_gib"] = 60
        self._usado("gamma-3b", 4000)
        self.alfa.slots, self.alfa.ocupado_hasta = True, time.monotonic() + 600
        self._nadie_se_apaga("«Alfa 7B» está respondiendo a otra petición")

    def test_si_el_que_se_iba_a_apagar_empieza_a_contestar_mientras_se_espera_al_otro_no_se_le_corta(self):
        self.catalogo["beta-9b"]["pesos_gib"] = 60
        self._usado("gamma-3b", 4000)
        self.alfa.slots, self.alfa.ocupado_hasta = True, time.monotonic() + 1
        self.gamma.piensa = 4
        beta = self._a_la_vez("beta-9b")
        time.sleep(0.4)
        gamma = self._a_la_vez("gamma-3b", a="omp")
        self.assertIn("«Gamma 3B» está respondiendo", beta()[1])
        self.assertEqual((gamma()[0], self.gamma.cortadas, self.apagados), (200, 0, []))

    def test_si_el_segundo_empieza_a_contestar_mientras_se_espera_al_tercero_no_cae_el_primero(self):
        delta = banco_gestores.Motor(self, "delta-2b", slots=True)
        self.motores["delta-2b"] = delta
        self.catalogo["delta-2b"] = {**self.catalogo["alfa-7b"], "compartido": {"puerto": delta.puerto, "servicio": "ai.prueba.delta-2b"}}
        self.catalogo["beta-9b"]["pesos_gib"] = 80
        for ident, hace in (("gamma-3b", 9000), ("alfa-7b", 8000), ("delta-2b", 7000)):
            self._usado(ident, hace)
        delta.ocupado_hasta = time.monotonic() + 1
        self.alfa.slots = True
        empieza = threading.Timer(0.5, setattr, (self.alfa, "ocupado_hasta", time.monotonic() + 600))
        empieza.start()
        self._nadie_se_apaga("«Alfa 7B» está respondiendo a otra petición")

    def test_uno_que_contesta_a_ratos_no_alarga_el_plazo(self):
        """Libre cada vez que se le espera y ocupado al ir a apagarlo: quien pide no se queda dando vueltas."""
        self._usado("gamma-3b", 4000)
        self._usado("alfa-7b", 30, por=self._agente())
        miradas = iter(range(10 ** 6))
        servidor = self.servicio._liberar_para.__globals__
        with mock.patch.dict(servidor, _esperar_ocioso=lambda *_a: next(miradas) % 3 != 2):
            desde = time.monotonic()
            self._nadie_se_apaga("«Gamma 3B» está respondiendo a otra petición")
        self.assertLess(time.monotonic() - desde, self.PLAZO + 4)

    def test_si_los_dos_son_de_agentes_se_dice_y_no_cuenta_como_fallo_suyo(self):
        for ident in ("alfa-7b", "gamma-3b"):
            self._usado(ident, 60, por=self._agente())
        corte = mock.MagicMock()
        with entorno.sustituir_en_modulos(self.servicio, "anotar_corte", corte):
            self._nadie_se_apaga("un agente está usando «")
        corte.assert_not_called()

    def test_en_el_idioma_de_la_persona(self):
        self.catalogo["beta-9b"]["pesos_gib"] = 120
        for codigo, esperado in (("en", "“Beta 9B” doesn’t fit"), ("zh-Hans", "“Beta 9B”放不下")):
            with self.subTest(codigo), mock.patch.dict(os.environ, BRIDA_IDIOMA_PERSONA=codigo):
                self.assertIn(esperado, self._pedir()[1])

    def test_se_apagan_dos_si_hacen_falta_los_dos(self):
        self.catalogo["beta-9b"]["pesos_gib"] = 60
        self._entra()
        self.assertEqual(sorted(self.apagados), ["alfa-7b", "gamma-3b"])


@interna
class OtrosProgramas(ConTres):
    """Delta no tiene servicio: lo carga cada programa en su propio motor."""

    def setUp(self):
        super().setUp()
        self.alfa.encendido = self.gamma.encendido = False
        self.catalogo["delta-2b"] = {"motor": "llamacpp", "contexto": 4096, "pesos_gib": self.PESOS, "medir": False}
        for marca in ("json", "ultimo", "remoto"):
            Path(self._uso("delta-2b", marca)).unlink(missing_ok=True)
        self.soltado: list[str] = []

    def _cargado_por(self, *programas: str) -> None:
        for programa in programas:
            gestor = self.gestores[programa].gestor

            def parar(programa=programa, gestor=gestor) -> None:
                self.soltado.append(programa)
                gestor.backend_modelo = self.propios.pop(programa) and None
            self.propios[programa], gestor.backend_modelo = 35.0, "delta-2b"
            self.enterContext(mock.patch.object(gestor, "parar_backend", parar))

    def test_el_mismo_modelo_cargado_por_dos_se_les_pide_a_los_dos(self):
        self._cargado_por("mcode", "omp")
        self.catalogo["beta-9b"]["pesos_gib"] = 85
        self.assertEqual(self.servicio._liberar_para("beta-9b", self.catalogo["beta-9b"]), (True, ""))
        self.assertEqual(sorted(self.soltado), ["mcode", "omp"])

    def test_y_se_nombra_una_vez(self):
        self._cargado_por("mcode", "omp")
        self.catalogo["beta-9b"]["pesos_gib"] = 120
        motivo = self.servicio._liberar_para("beta-9b", self.catalogo["beta-9b"])[1]
        self.assertEqual((motivo.count("«delta-2b»"), self.soltado), (1, []), motivo)

    def _en_un_mac_pequeno(self, pesos: float) -> None:
        """Beta tampoco tiene servicio, y mcode lo carga donde solo cabe un modelo a la vez."""
        self._cargado_por("omp")
        self.catalogo["beta-9b"].update(compartido=None, pesos_gib=pesos)
        motor_de_omp = [(1, "/x/llama-server --port 41002 -m x")]
        instancias = {n: {"puerto": p, "backend": 41001 + (n == "omp")} for n, p in self.puertos.items()}
        for nombre, doble in (("_RAM_GIB", 32.0), ("INSTANCIAS", instancias), ("proceso_vivo", lambda _pid: False),
                              ("otros_llama_servers", lambda: motor_de_omp if self.propios else [])):
            self.enterContext(entorno.sustituir_en_modulos(self.m, nombre, doble))
        gestor = self.m.gestor
        self.enterContext(mock.patch.object(gestor, "esperar_a_que_baje_el_wired", lambda *_a, **_k: True))
        self.enterContext(mock.patch.object(gestor, "_arrancar", lambda *_a: (False, "no arranca en la prueba")))

    def test_en_un_mac_pequeno_el_ocioso_se_suelta(self):
        self._en_un_mac_pequeno(10)
        self.assertIn("no arranca en la prueba", self._pedir()[1])
        self.assertEqual(self.soltado, ["omp"])

    def test_y_no_si_el_que_entra_no_cabria_ni_solo(self):
        self._en_un_mac_pequeno(200)
        self.assertIn("necesita unos", self._pedir()[1])
        self.assertEqual(self.soltado, [])

    def test_ni_el_que_un_agente_esta_usando(self):
        self._en_un_mac_pequeno(10)
        self._usado("delta-2b", 30, por=self._agente())
        self.assertIn("un agente está usando «Delta 2B»", self._pedir()[1])
        self.assertEqual(self.soltado, [])

    def test_ni_el_que_la_persona_mantiene_encendido(self):
        from gestor_modelos import retencion
        self._en_un_mac_pequeno(10)
        with mock.patch.object(retencion, "de", lambda ident: {"mantener": True} if ident == "delta-2b" else {}):
            self.assertIn("«Delta 2B» sigue encendido", self._pedir()[1])
        self.assertEqual(self.soltado, [])


@interna
class Cruzadas(ConTres):
    def test_dos_programas_con_dos_modelos_que_caben_no_se_los_quitan(self):
        """Uno y otro piden a la vez, varias veces; el tercero, que nadie usa, deja el sitio una vez y nadie más cae."""
        self.alfa.encendido, self.beta.encendido = False, True
        self._usado("beta-9b", 4000)
        self.catalogo["gamma-3b"]["pesos_gib"] = 35   # el más pesado de los que se usan
        fallos: list = []

        def pide(ident: str, a: str) -> None:
            for _ in range(4):
                # Como `registrar_uso`: al empezar y al acabar.
                self._usado(ident, 0, desde_otro_equipo=a == "omp")
                codigo, cuerpo, _s = self._pedir(ident, a=a)
                self._usado(ident, 0, desde_otro_equipo=a == "omp")
                if codigo != 200:
                    fallos.append((ident, cuerpo))
        hilos = [threading.Thread(target=pide, args=par) for par in (("alfa-7b", "mcode"), ("gamma-3b", "omp"))]
        for hilo in hilos:
            hilo.start()
        for hilo in hilos:
            hilo.join(120)
        self.assertEqual((fallos, self.apagados), ([], ["beta-9b"]))
        self.assertEqual([m.cortadas for m in self.motores.values()], [0, 0, 0])

    def test_un_tercero_no_entra_a_costa_de_dos_que_se_estan_usando(self):
        self._usado("alfa-7b", 30, por=self._agente())
        self._usado("gamma-3b", 30, desde_otro_equipo=True)
        self.assertEqual((self._pedir()[0], self.apagados), (503, []))


@interna
class ElUso(ConTres):
    """Cuándo se usó por última vez un modelo, que decide a quién se apaga."""

    def setUp(self):
        self.registrar_uso = self.m.registrar_uso
        super().setUp()

    def _registrar(self, instancia: str) -> None:
        from gestor_modelos import procesos
        dobles = {"USO_DIR": str(Path(self._uso("alfa-7b", "json")).parent), "INSTANCIA": instancia,
                  "procesos": mock.Mock(cliente_de=lambda *_a: os.getpid(), inicio=procesos.inicio)}
        with mock.patch.dict(self.registrar_uso.__globals__, dobles):
            self.registrar_uso("alfa-7b", ("127.0.0.1", 50000))

    def test_sigue_sabiendose_cuando_el_programa_ya_se_cerro(self):
        from gestor_modelos import retencion
        self._registrar("omp")
        Path(self._uso("alfa-7b", "json")).write_text("{}")   # lo que deja el reposo al limpiar los procesos acabados
        self.assertAlmostEqual(retencion.ultimo_uso("alfa-7b"), time.time(), delta=5)

    def test_dice_que_proceso_era(self):
        from gestor_modelos import procesos, retencion
        self._registrar("omp")
        uso = json.loads(Path(self._uso("alfa-7b", "json")).read_text())[str(os.getpid())]
        self.assertEqual(uso["inicio"], procesos.inicio(os.getpid()))
        self.assertTrue(retencion.es_el_mismo(os.getpid(), uso))

    def test_tambien_cuenta_lo_que_se_pide_desde_otro_equipo(self):
        from gestor_modelos import retencion
        self._registrar("studio")
        self.assertAlmostEqual(retencion.ultimo_uso("alfa-7b"), time.time(), delta=5)
        self.assertTrue(retencion.reservado("alfa-7b", "beta-9b"))
        self.assertFalse(Path(self._uso("alfa-7b", "json")).exists(), "el túnel no es una sesión que retenga el modelo")

    def test_se_apunta_al_empezar_y_al_acabar_por_cualquier_ruta(self):
        for ruta in banco_gestores.RUTAS:
            apuntado = mock.MagicMock()
            with self.subTest(ruta), entorno.sustituir_en_modulos(self.m, "registrar_uso", apuntado):
                self._pedir("alfa-7b", ruta=ruta)
                self._hasta(lambda a=apuntado: a.call_count == 2)

    def test_una_modalidad_deja_su_hora_pero_no_una_sesion_que_la_retenga(self):
        self.catalogo["alfa-7b"]["modalidad"] = "asr"
        marcado = mock.MagicMock()
        with entorno.sustituir_en_modulos(self.m, "marcar_uso", marcado):
            self._pedir("alfa-7b", ruta="/v1/audio/transcriptions")
        self.assertEqual(marcado.call_args_list, [mock.call("alfa-7b")] * 2)


@interna
class Techos(ConTres):
    """Los límites de memoria de la ficha de un modelo mandan sobre los generales."""

    def test_al_hacer_sitio(self):
        self.gamma.encendido = False   # con los generales, Beta cabe junto a Alfa
        self.catalogo["beta-9b"]["limites_memoria"] = {"wired_previo_max_gib": 20}
        self._entra()
        self.assertEqual(self.apagados, ["alfa-7b"])

    def test_unos_limites_que_no_se_entienden_se_dicen(self):
        self.catalogo["beta-9b"]["limites_memoria"] = []
        self.assertIn("límites de memoria malformados", self.servicio._liberar_para("beta-9b", self.catalogo["beta-9b"])[1])
        self.assertEqual(self.apagados, [])

    def test_al_prever(self):
        self.catalogo["beta-9b"]["limites_memoria"] = {"techo_resultante_gib": 60}
        prevision = self.servicio.prever("beta-9b", None, None)
        self.assertEqual((prevision["techo_resultante_gib"], prevision["techo_wired_gib"], prevision["umbral_justo_gib"]), (60, 85.3, 54.0))
        self.assertFalse(prevision["evaluaciones"][0]["cabe_ahora"])


if __name__ == "__main__":
    unittest.main()
