"""Memoria por contexto (medida y estimada), en vivo, `capacidad` y la calibración. El estado va a una carpeta
aislada (GESTOR_PRUEBA); la memoria real y el catálogo se sustituyen por dobles."""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
CAT = {
    "grande": {"motor": "llamacpp", "motor_elegido": "llamacpp", "pesos_gib": 40.0, "kv_kib_por_token": 64,
               "contexto": 262144, "contexto_max": 262144},
    "pequeno": {"motor": "llamacpp", "motor_elegido": "llamacpp", "pesos_gib": 4.0, "kv_kib_por_token": 32,
                "contexto": 32768, "contexto_max": 131072},
    "medio": {"motor": "mlx", "motor_elegido": "mlx", "pesos_gib": 20.0, "kv_kib_por_token": 96,
              "contexto": 131072, "contexto_max": 131072},
    "fuera": {"motor": "externo", "pesos_gib": 1.0},
}


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_memoria", "-v"], cwd=LIB,
                           capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-b28-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMemoria(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import memoria, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.m, self.en_vivo_real = memoria, memoria.en_vivo
        if os.path.exists(memoria._ruta()):
            os.unlink(memoria._ruta())
        for nombre, valor in (("catalogo", lambda: dict(CAT)),
                              ("_techos", lambda: {"techo_gib": 104.0, "techo_actual_gib": 85.3, "wired_reposo_gib": 4.0}),
                              ("reservas_generacion", lambda *a: {"imagen": 15.0, "video": 80.0, "audio_voz": None,
                                                                  "musica": None, "3d": None}),
                              ("en_vivo", lambda: {"total_gib": 128, "wired_gib": 50.0, "libre_gib": 78.0, "presion": 1,
                                                   "modelos": {"medio": {"huella_gib": 30.0, "trabajando": False,
                                                                         "kv_en_uso": None}}})):
            p = mock.patch.object(memoria, nombre, valor)
            p.start()
            self.addCleanup(p.stop)

    def test_no_se_apunta_la_huella_de_un_motor_que_no_cuenta_los_pesos(self):
        for motor in ("ollama", "magnitude"):
            self.m.anotar("medio", motor, 8192, 2.0, 0.3)
            self.m.observar("medio", motor, 8192, 2.0)
            self.assertNotIn(motor, self.m._leer().get("medio") or {})

    def test_un_modelo_parado_sigue_ocupando_los_pesos_que_macos_solto(self):
        """llama.cpp lee los pesos del disco: parado, 13,8 GiB de huella y nada fijado, pero volverá a pedir los 51,8."""
        from gestor_modelos import estado, procesos
        menu = {"modelos": [{"id": "medio", "activo": True, "huella_gib": 13.8, "ram_gib": 51.8}, {"id": "apagado", "activo": False}]}
        # Con los 4 del sistema en reposo y, en el último caso, el modelo de otro programa.
        for fijada, ajenos, ocupada in ((33.0, [], 55.8), (83.6, [], 83.6), (33.0, [{"ram_gib": 35.2}], 91.0)):
            menu["otros_programas"] = ajenos
            with mock.patch.object(estado, "estado_menu", return_value=menu), \
                    mock.patch.object(procesos, "ram_total_gib", return_value=128), \
                    mock.patch.object(procesos, "presion_memoria", return_value=1), \
                    mock.patch.object(procesos, "wired_gib", return_value=fijada):
                vivo = self.en_vivo_real()
            self.assertEqual((vivo["wired_gib"], vivo["modelos"]["medio"]["ocupa_gib"]), (ocupada, 51.8))
        vivo.update(wired_gib=95.0, ajenos_gib=0)
        with mock.patch.object(self.m, "en_vivo", return_value=vivo):
            filas = {f["id"]: f for f in self.m.capacidad()["modelos"]}
        self.assertTrue(filas["medio"]["cabe_ahora"], "lo suyo no cuenta en su contra")

    def test_ahora_nunca_cabe_mas_que_con_el_mac_en_reposo(self):
        """Con el modelo parado, lo ocupado es solo suyo: sin él queda lo que usa el sistema, no un Mac vacío."""
        vivo = {"total_gib": 128, "wired_gib": 51.8, "libre_gib": 76.2, "presion": 1, "modelos": {
            "medio": {"huella_gib": 13.8, "ocupa_gib": 51.8, "trabajando": False, "kv_en_uso": None}}}
        # Techo de 104, 8 de margen y 4 del sistema: quedan 92. «medio» pide más, y también más de los 100 de la guardia.
        with mock.patch.object(self.m, "en_vivo", return_value=vivo), mock.patch.object(self.m, "gib", lambda m, c: 101.0), \
                mock.patch.object(self.m, "al_encender_gib", return_value=(101.0, 101.0)):
            fila = next(f for f in self.m.capacidad()["modelos"] if f["id"] == "medio")
        self.assertEqual((fila["contexto_max_ahora"], fila["contexto_max_absoluto"], fila["cabe_ahora"]), (None, None, False))
        self.assertIn("quedan 92 ", fila["motivo"])

    def _capacidad(self, *, reservan=None, ajenos=0.0, wired=60.0, encendidos=(("medio", 30.0),), pide=None, al_usar=None):
        from gestor_modelos import convivencia
        vivo = {"total_gib": 128, "wired_gib": wired, "libre_gib": 128 - wired, "presion": 1, "ajenos_gib": ajenos, "modelos": {
            i: {"huella_gib": g, "ocupa_gib": g, "al_usar_gib": al_usar, "trabajando": False, "kv_en_uso": None} for i, g in encendidos}}
        cargas = {i: {"gib": g} for i, g in (reservan or {}).items()}
        with mock.patch.object(self.m, "en_vivo", return_value=vivo), mock.patch.object(convivencia, "en_memoria", return_value=cargas):
            if pide is None:
                return self.m.capacidad()
            with mock.patch.object(self.m, "al_encender_gib", lambda ident, *a, **k: (pide, pide)):
                return self.m.capacidad()

    def test_lo_que_queda_es_lo_del_reparto(self):
        """Lo que enseña Rendimiento (lo de los modelos menos lo reservado) y lo que queda según `capacidad` son la misma cifra."""
        for reservan, ajenos, queda in (({"medio": 36.0}, 0.0, 56.0), ({"medio": 36.0}, 35.0, 21.0), ({}, 35.0, 27.0)):
            with self.subTest(reservan=reservan, ajenos=ajenos):
                m = self._capacidad(reservan=reservan, ajenos=ajenos, wired=20.0)["memoria"]
                self.assertEqual(m["quedan_para_modelos_gib"], queda)

    def test_uno_en_reposo_cuenta_con_lo_que_ocupara_aunque_no_conste_su_carga(self):
        """Splash suelta los pesos: ocupa 0,9, pero al contestar volverá a pedir 36. Ese sitio no se ofrece a otro."""
        for reservan, al_usar, queda in (({}, 36.0, 56.0), ({"medio": 30.0}, 36.0, 62.0), ({}, None, 91.1)):
            with self.subTest(reservan=reservan, al_usar=al_usar):
                c = self._capacidad(reservan=reservan, encendidos=(("medio", 0.9),), wired=4.0, al_usar=al_usar, pide=60.0)
                self.assertEqual(c["memoria"]["quedan_para_modelos_gib"], queda)
                grande = next(f for f in c["modelos"] if f["id"] == "grande")
                self.assertEqual((grande["cabe_ahora"], grande["apagar"]), (queda >= 60, [] if queda >= 60 else ["medio"]))

    def test_no_pide_mas_que_el_limite_de_su_motor(self):
        spec = {"motor": "splash", "pesos_gib": 17.0, "kv_kib_por_token": 6.75, "contexto": 524288, "max_memoria": "36G"}
        puntos = {"x": {"splash": {"puntos": [{"contexto": 524288, "huella_gib": 36.0, "pico_gib": 4.4}]}}}
        with mock.patch.object(self.m, "catalogo", lambda: {"x": spec}), mock.patch.object(self.m, "_leer", lambda: puntos):
            fila = self._capacidad(encendidos=(), wired=4.0)["modelos"][0]
        self.assertEqual(fila["necesita_gib"], 36.0, "Splash no pasa del suyo: decir 40,4 contradice lo que ocupará al contestar")

    def test_cabe_con_lo_que_pide_al_encenderse_y_no_con_su_maximo(self):
        """Dos grandes juntos: el que entra pide 54 y al contestar puede llegar a más. Si Brida los deja juntos, no se dice que
        haya que apagar el otro."""
        fila = lambda c: next(f for f in c["modelos"] if f["id"] == "grande")
        junto = fila(self._capacidad(reservan={"medio": 36.0}, encendidos=(("medio", 36.0),), wired=40.0, pide=54.0))
        self.assertEqual((junto["cabe_ahora"], junto["apagar"], junto["motivo"]), (True, [], None))
        self.assertGreaterEqual(junto["contexto_max_ahora"], junto["contexto_configurado"])
        aparte = fila(self._capacidad(reservan={"medio": 36.0}, encendidos=(("medio", 1.4),), wired=6.0, pide=60.0))
        self.assertEqual((aparte["cabe_ahora"], aparte["apagar"]), (False, ["medio"]), "parado ocupa poco, pero tiene reservado su sitio")
        ajeno = fila(self._capacidad(ajenos=60.0, encendidos=(), wired=64.0, pide=54.0))
        self.assertEqual((ajeno["cabe_ahora"], ajeno["apagar"]), (False, []), "el de otro programa no se apaga")

    def test_uno_solo_cabe_hasta_donde_lo_enciende_la_guardia(self):
        """Sin nadie con quien repartir, Brida lo enciende aunque pase de lo que se deja a los modelos (92): hasta 100."""
        for pide, cabe in ((92.0, True), (99.5, True), (100.5, False)):
            with self.subTest(pide):
                fila = next(f for f in self._capacidad(encendidos=(), wired=4.0, pide=pide)["modelos"] if f["id"] == "grande")
                self.assertIs(fila["cabe_ahora"], cabe)

    def test_lo_que_pide_al_encenderse(self):
        spec = {"motor": "splash", "pesos_gib": 20.0, "kv_kib_por_token": 16, "contexto": 524288, "parallel_slots": 8,
                "contexto_por_peticion": True, "max_memoria": "36G"}
        def pide(spec, fijados=(), previas=None):
            return self.m.al_encender_gib("x", spec, self.m.modelo("x", spec, datos={}, previas={}), ram_gib=128.0,
                                          fijados=set(fijados), previas=previas or {})
        # Las mismas cifras que `lo_que_pide_al_encenderse` en Rust.
        self.assertEqual(pide(spec), (30.5, 30.5), "su límite puede bajar hasta lo que tiene que caber dentro")
        self.assertEqual(pide(spec, ["max_memoria"]), (36.0, 36.0), "fijado no baja")
        llamacpp = {**spec, "motor": "llamacpp", "contexto": 65536, "parallel_slots": 2}
        self.assertEqual(pide(llamacpp), (24.5, 23.5), "llama.cpp aparta el contexto de todas sus peticiones")
        self.assertEqual(pide(llamacpp, ["parallel_slots"]), (24.5, 24.5), "las que fijó la persona no se bajan")
        self.assertEqual(pide(llamacpp, previas={"x": 23.0}), (23.0, 23.0))
        omlx = {**llamacpp, "motor": "omlx", "guardia_gb": 60}
        self.assertEqual(pide(omlx, ["parallel_slots"]), (24.5, 23.5))
        self.assertIsNone(pide({"motor": "llamacpp", "contexto": 8192}))

    def test_la_tarjeta_y_la_carga_dicen_lo_mismo(self):
        """Lo que decide el reparto de una carga de verdad, con otro modelo de 50 o de 60 encendido y cada clase de motor."""
        from gestor_modelos import convivencia
        base = {"pesos_gib": 20.0, "kv_kib_por_token": 64, "contexto": 131072, "contexto_max": 131072, "parallel_slots": 4,
                "contexto_por_peticion": True}
        cat = {"otro": {"motor": "llamacpp", "pesos_gib": 40, "contexto": 8192}, "lcpp": {**base, "motor": "llamacpp"},
               "omlx": {**base, "motor": "omlx", "guardia_gb": 60}, "splash": {**base, "motor": "splash", "max_memoria": "50G"}}

        def prevision(spec):
            est = self.m.estimado(spec)
            return est["base_gib"] + spec["contexto"] * est["kv_kib_por_token"] / 1048576
        vistos = set()
        for ocupa in (30.0, 50.0, 60.0, 75.0):
            for fijados in (set(), {"parallel_slots"}, {"max_memoria", "guardia_gb"}):
                with mock.patch.object(self.m, "catalogo", lambda: cat), mock.patch.object(convivencia, "fijados", lambda *a, f=fijados: f):
                    filas = {f["id"]: f for f in self._capacidad(reservan={"otro": ocupa}, encendidos=(("otro", ocupa),),
                                                                 wired=4.0 + ocupa)["modelos"]}
                for ident in ("lcpp", "omlx", "splash"):
                    carga = convivencia.repartir(ident, cat[ident], presupuesto=92.0, ocupantes=[{"id": "otro", "gib": ocupa}],
                                                 fijados=fijados, ram_gib=128.0, prevision=prevision)
                    with self.subTest(ocupa=ocupa, fijados=fijados, modelo=ident):
                        self.assertIs(filas[ident]["cabe_ahora"], carga["estado"] != "espera", carga)
                    vistos.add(carga["estado"])
        self.assertEqual(vistos, {"cabe", "ajustado", "espera"})

    def test_ajuste_y_fuentes(self):
        self.assertIsNone(self.m.ajustar([{"contexto": 8192, "huella_gib": 6.0, "pico_gib": 0.5}]))   # un contexto
        self.assertIsNone(self.m.ajustar([{"contexto": 8192, "huella_gib": 6.0}, {"contexto": 65536, "huella_gib": 9.5}]))
        a = self.m.ajustar([{"contexto": 8192, "huella_gib": 6.0, "pico_gib": 0.4},
                            {"contexto": 65536, "huella_gib": 9.5, "pico_gib": 0.9},
                            {"contexto": 262144, "huella_gib": 22.0}])
        self.assertEqual(a["fuente"], "medido")
        for c, h, p in ((8192, 6.0, 0.4), (65536, 9.5, 0.9), (262144, 22.0, 0.0)):   # nunca por debajo de lo medido
            self.assertGreaterEqual(a["base_gib"] + c * a["kv_kib_por_token"] / 1048576
                                    + a["pico_generacion_gib"] + 1e-6, h + p)
        # El pico ya no repite la KV que la recta cuenta: nunca supera el mayor pico observado.
        self.assertLessEqual(a["pico_generacion_gib"], 0.9)
        self.assertGreater(a["pico_generacion_gib"], 0.0)
        e = self.m.modelo("pequeno", CAT["pequeno"], previas={})
        self.assertEqual(e["fuente"], "estimado")
        self.assertAlmostEqual(e["base_gib"], 4.0 + 1.5 + 0.2, places=3)
        self.assertEqual(self.m.gib(e, 32768), round(5.7 + 1.0 + 0.5, 2))
        previa = self.m.modelo("pequeno", CAT["pequeno"], previas={"pequeno": 12.0})
        self.assertEqual(previa["fuente"], "estimado con una medida previa")
        self.assertAlmostEqual(self.m.gib(previa, 32768) - previa["pico_generacion_gib"], 12.0, places=2)

    def test_anotar_observar_y_guardia(self):
        self.m.anotar("grande", "llamacpp", 32768, 44.0, None, "carga")
        uno = self.m.modelo("grande", previas={})
        self.assertEqual(uno["fuente"], "medido en un contexto")
        self.assertIsNone(self.m.para_la_guardia("grande", CAT["grande"], 262144))   # la guardia solo con lo medido
        self.m.observar("grande", "llamacpp", 32768, 45.5)                      # pico de 1,5 GiB al generar
        uno = self.m.modelo("grande", previas={})
        self.assertGreaterEqual(self.m.gib(uno, 32768), 45.5)                   # cubre lo observado
        self.assertLessEqual(uno["pico_generacion_gib"], 1.5)                   # sin repetir la KV de la recta
        self.m.anotar("grande", "llamacpp", 131072, 50.0, 1.2, "calibracion")
        medido = self.m.modelo("grande", previas={})
        self.assertEqual(medido["fuente"], "medido")
        self.assertEqual(medido["pico_generacion_gib"], 1.5)
        prevision = self.m.para_la_guardia("grande", CAT["grande"], 262144)
        self.assertGreater(prevision, 50.0 + 1.5)
        self.m.observar("grande", "llamacpp", 32768, 45.0)   # menos que el pico ya visto: no reescribe
        self.assertEqual(self.m.modelo("grande", previas={})["pico_generacion_gib"], 1.5)

    def test_capacidad_y_combinaciones(self):
        c = self.m.capacidad()
        self.assertIsNone(c["error"])
        filas = {f["id"]: f for f in c["modelos"]}
        self.assertNotIn("fuera", filas)                                      # el externo no es de este Mac
        self.assertTrue(filas["medio"]["cargado"])
        # Ahora: 104 − (50 − 30 que ya ocupa «medio» si se sustituye) = 84 GiB disponibles.
        self.assertTrue(filas["medio"]["cabe_ahora"])
        self.assertTrue(filas["pequeno"]["cabe_ahora"])
        self.assertEqual(filas["pequeno"]["contexto_max_absoluto"], 131072)
        self.assertIn("262144", filas["grande"]["memoria_a_contexto"])
        self.assertTrue(c["combinaciones"]["sin_reserva"])
        for combo in c["combinaciones"]["sin_reserva"]:
            self.assertLessEqual(combo["total_gib"], 100.0 + 0.1)
        for combo in c["combinaciones"]["reserva_imagen"]:
            self.assertLessEqual(combo["total_gib"], 100.0 - 15.0 + 0.1)
        self.assertEqual(self.m.capacidad({"version_contrato": 1, "reserva": "pdf"})["error"]["codigo"], "entrada")
        self.assertIn("reserva_video", self.m.capacidad({"version_contrato": 1, "reserva": "video"})["combinaciones"])

    def test_calibrar_prepara_firma_y_mide(self):
        from gestor_modelos import firmas, trabajos
        for ruta in (firmas._ruta_estado() if hasattr(firmas, "_ruta_estado") else None,):
            if ruta and os.path.exists(ruta):
                os.unlink(ruta)
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        r = self.m.calibrar({"version_contrato": 1, "modelo": "medio"})
        self.assertEqual(r["error"]["codigo"], "cargado")                     # nunca una segunda copia
        self.assertEqual(self.m.calibrar({"version_contrato": 1, "modelo": "pequeno", "contextos": [1000, 2000]})
                         ["error"]["codigo"], "entrada")
        prep = self.m.calibrar({"version_contrato": 1, "modelo": "pequeno", "contextos": [8192, 65536]})
        self.assertEqual((prep["estado"], prep["contextos"]), ("preparado", [8192, 65536]))
        mala = self.m.calibrar({"version_contrato": 1, "modelo": "pequeno", "contextos": [8192, 65536],
                                "confirmacion": {"confirmado": True, "huella": "sha256:otra"}})
        self.assertEqual(mala["error"]["codigo"], "confirmacion")
        ok = self.m.calibrar({"version_contrato": 1, "modelo": "pequeno", "contextos": [8192, 65536],
                              "confirmacion": _firma_clave.confirmacion(firmas, self.clave, "memoria.calibrar", prep["confirmacion"]["huella"])},
                             lanzar=lambda j: None)
        self.assertEqual(ok["estado"], "aceptado")
        medidas = {8192: {"contexto": 8192, "huella_gib": 6.0, "pico_gib": 0.3},
                   65536: {"contexto": 65536, "omitido": "no cabe ahora sin desplazar a nadie"}}
        import types
        sin_turno = types.SimpleNamespace(_con_turno=lambda n: (lambda f: f))   # el turno real lo puede tener otra prueba
        with mock.patch.dict(sys.modules, {"motores_prueba": sin_turno}):
            r = self.m.ejecutar_trabajo(ok["job_id"], medir=lambda spec, ident, ctx, cancelado: medidas[ctx])
        self.assertEqual(r["estado"], "completado")
        e = self.m.estado(ok["job_id"])
        self.assertEqual((len(e["puntos"]), len(e["omitidos"])), (1, 1))
        self.assertEqual(e["modelo_memoria"]["fuente"], "medido en un contexto")
        self.assertIsNone(self.m.estado("ffffffff"))
        self.assertEqual(firmas.ACCIONES.get("memoria.calibrar") is not None, True)
        trabajos.listar()

    def test_pesos_mapeados_se_suman_solo_en_llamacpp(self):
        self.assertEqual(self.m.pesos_fuera_de_la_huella({"motor": "llamacpp", "pesos_gib": 5.58}), 5.58)
        self.assertEqual(self.m.pesos_fuera_de_la_huella({"motor": "llamacpp", "pesos_gib": 5.58,
                                                          "extra_args": ["--no-mmap"]}), 0.0)
        self.assertEqual(self.m.pesos_fuera_de_la_huella({"motor": "mlx", "pesos_gib": 20.0}), 0.0)
        self.assertEqual(self.m.huella_total("pequeno", 0.6), 4.6)      # «pequeno» es llama.cpp con 4 GiB de pesos

    def test_reserva_para_los_chats_cargados_y_prefill_largo(self):
        r = self.m.reserva_chats()
        medio = next(d for d in r["detalle"] if d["id"] == "medio")
        self.assertGreater(medio["crecimiento_gib"], 0)                    # cargado y ocioso: también se reserva
        self.assertEqual((r["reserva_gib"], r["prefill_largo"]), (medio["crecimiento_gib"], None))
        vivo = {"modelos": {"medio": {"huella_gib": 30.0, "trabajando": True,
                                      "kv_en_uso": {"n_ctx": 131072, "prefill_tokens": 120000}}}}
        self.assertEqual(self.m.reserva_chats(vivo)["prefill_largo"], "medio")
        self.assertIn("reserva_chats", self.m.capacidad())
        from gestor_modelos import generar, procesos
        en_vivo = {"total_gib": 128, "wired_gib": 10.0, "libre_gib": 118.0, "presion": 1, "modelos": {}}
        with mock.patch.object(self.m, "en_vivo", return_value=en_vivo), \
                mock.patch.object(self.m, "reserva_chats", lambda *a, **k: {"reserva_gib": 0, "prefill_largo": "medio",
                                                                           "detalle": []}), \
                mock.patch.object(procesos, "memoria_disponible", return_value={"disponible_gib": 128.0}), \
                mock.patch.object(procesos, "presion_memoria", lambda: 1), \
                mock.patch.object(procesos, "wired_gib", lambda: 10.0):
            ok, motivo = generar.memoria_suficiente(1024 ** 3)
        self.assertFalse(ok)
        self.assertIn("prompt largo", motivo)
        with mock.patch.object(self.m, "en_vivo", return_value=en_vivo), \
                mock.patch.object(self.m, "reserva_chats", lambda *a, **k: {"reserva_gib": 100.0, "prefill_largo": None,
                                                                           "detalle": []}), \
                mock.patch.object(procesos, "memoria_disponible", return_value={"disponible_gib": 128.0}), \
                mock.patch.object(procesos, "presion_memoria", lambda: 1), \
                mock.patch.object(procesos, "wired_gib", lambda: 10.0):
            ok, motivo = generar.memoria_suficiente(20 * 1024 ** 3)       # min(128, 118) − 8 − 100 = 10 GiB < 20
        self.assertFalse(ok)
        self.assertIn("chats cargados", motivo)

    def test_kv_en_uso_solo_cifras(self):
        import io
        import json

        class R(io.BytesIO):
            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False
        ranuras = [{"id": 0, "n_ctx": 262144, "n_prompt_tokens_cache": 30, "n_prompt_tokens_processed": 1000,
                    "next_token": [{"n_decoded": 20}], "prompt": "texto\x01 privado"}]
        with mock.patch("urllib.request.urlopen", lambda *a, **k: R(json.dumps(ranuras).encode())):
            kv = self.m._kv_en_uso(8818)
        self.assertEqual(kv, {"tokens": 1050, "n_ctx": 262144, "ranuras": 1, "prefill_tokens": None})
        self.assertNotIn("privado", json.dumps(kv))


if __name__ == "__main__":
    unittest.main()
