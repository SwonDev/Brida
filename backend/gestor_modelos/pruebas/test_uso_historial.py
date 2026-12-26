"""Pruebas del historial de uso, la caché de prompts, Prometheus, la retención por modelo y las métricas del proxy
(comparativa con otras apps). En un subproceso con GESTOR_PRUEBA: nada toca el estado real."""
from __future__ import annotations

import ast
import contextlib
import json
import os
import re
import sqlite3
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno   # noqa: E402


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_uso_historial", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-e4-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


def _fila(**k):
    base = {"ts": time.time(), "instancia": "mcode", "modelo": "m", "motor": "llamacpp", "stream": True,
            "prompt_tokens": 1000, "completion_tokens": 100, "ttft_s": 0.5, "total_s": 1.5, "prefill_s": 0.5,
            "decode_tok_s": 100.0}
    return {**base, **k}


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestHistorial(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import historial, rutas
        self.h, self.r = historial, rutas
        self.assertTrue(rutas.aislado())
        os.makedirs(rutas.ESTADO, exist_ok=True)
        for ruta in (historial.DB, historial.PETICIONES, historial.CURSOR, historial.DB + ".antes-de-utc",
                     historial.DB + ".antes-de-utc.tmp"):
            if os.path.exists(ruta):
                os.unlink(ruta)
        self._versiones({"llamacpp": "b1"})

    def _versiones(self, v):
        with open(self.r.estado("versiones.json"), "w") as f:
            json.dump(v, f)

    def _escribir(self, filas, modo="a"):
        with open(self.h.PETICIONES, modo) as f:
            for x in filas:
                f.write(json.dumps(x) + "\n")

    def _contadas(self) -> int:
        self.h.ingerir()
        return sum(f["peticiones"] for f in self.h.consultar(7))

    def _recortar(self, filas):
        """Como `anotar_peticion` al pasar de 32 MB: un archivo nuevo con el final del anterior."""
        os.unlink(self.h.PETICIONES)
        self._escribir(filas)

    def test_un_registro_recortado_no_se_cuenta_dos_veces(self):
        filas = [_fila(id=f"p{i}") for i in range(20)]
        self._escribir(filas)
        self.assertEqual(self._contadas(), 20)
        self._versiones({"llamacpp": "b2"})   # y con otra versión del motor tampoco
        self._recortar(filas[12:] + [_fila(id="nueva")])
        self.assertEqual((self._contadas(), self._contadas()), (21, 21))
        self._recortar([_fila(id=f"q{i}") for i in range(3)])   # la última contada ya no está
        self.assertEqual(self._contadas(), 24)
        self.assertIsNone(self.h.exacto_desde())

    def test_lo_contado_de_mas_se_corrige_con_el_registro_y_lo_que_no_cubre_se_dice(self):
        hora = 3600 * (int(time.time()) // 3600)
        self._escribir([_fila(id=f"a{i}", ts=hora - 5 * 3600 + i) for i in range(4)]        # la primera del registro: puede estar cortada
                       + [_fila(id=f"b{i}", ts=hora - 3 * 3600 + i) for i in range(6)])
        with self.h._conexion() as c:
            for cuando, version, n in ((9, "b1", 30), (9, "b2", 30), (9, "b3", 7), (3, "b1", 6), (3, "b2", 4)):
                c.execute("INSERT INTO horas (hora, modelo, motor, version, instancia, peticiones, prompt_tokens) "
                          "VALUES (?, 'm', 'llamacpp', ?, 'mcode', ?, ?)",
                          (time.strftime("%Y-%m-%dT%H", time.localtime(hora - cuando * 3600)), version, n, n * 1000))
        st = os.stat(self.h.PETICIONES)
        with open(self.h.CURSOR, "w") as f:   # el de antes: solo el archivo y la posición
            json.dump({"inodo": st.st_ino, "pos": st.st_size}, f)
        self.h.ingerir()
        filas = {(f["periodo"], f["version"]): f["peticiones"] for f in self.h.consultar(1.5)}
        nueve, tres = (time.strftime("%Y-%m-%dT%H", time.localtime(hora - n * 3600)) for n in (9, 3))
        self.assertEqual({v: n for (p, v), n in filas.items() if p == nueve}, {"b1": 30, "b3": 7})   # la repetida, fuera
        self.assertEqual({v: n for (p, v), n in filas.items() if p == tres}, {"b1": 6})              # la del registro
        self.assertEqual(self.h.exacto_desde(), time.strftime("%Y-%m-%dT%H", time.localtime(hora - 4 * 3600)))
        self.assertTrue(os.path.exists(self.h.DB + ".antes-de-corregir"))

    def test_lo_que_pudo_contar_dos_veces_la_cache_no_se_da_por_seguro(self):
        """Splash decía el total y se le sumaba otra vez lo guardado. Lo de una versión que ya lo cuenta bien no mueve la hora."""
        hora = 3600 * (int(time.time()) // 3600)
        splash = {"motor": "splash", "cached_tokens": 900}
        self._escribir([_fila(id="doble", ts=hora - 5 * 3600, prompt_tokens=1900, **splash),
                        _fila(id="de otro motor", ts=hora - 4 * 3600, prompt_tokens=1900, cached_tokens=900),
                        _fila(id="no cabe dos veces", ts=hora - 3 * 3600, prompt_tokens=1000, **splash),
                        _fila(id="con su versión", ts=hora - 2 * 3600, prompt_tokens=1900, version="1.9.2", **splash)])
        for _ in range(2):
            self.h.ingerir()
            self.assertEqual(self.h.exacto_desde(), time.strftime("%Y-%m-%dT%H", time.localtime(hora - 4 * 3600)))

    def test_hoy_empieza_a_medianoche(self):
        hoy = time.localtime()
        inicio = time.mktime((hoy.tm_year, hoy.tm_mon, hoy.tm_mday, 0, 0, 0, 0, 0, -1))
        self.assertEqual(self.h._desde_utc(1), time.strftime("%Y-%m-%dT%H:%MZ", time.gmtime(inicio)))
        self.assertEqual(self.h._desde_utc(0.5), self.h._hora_utc(time.time() - 43200))

    def _tz(self, nombre: str) -> None:
        """Cambia el huso de este proceso, como si la persona viajara, y lo restaura al acabar."""
        previo = os.environ.get("TZ")

        def restaurar():
            if previo is None:
                os.environ.pop("TZ", None)
            else:
                os.environ["TZ"] = previo
            time.tzset()

        self.addCleanup(restaurar)
        os.environ["TZ"] = nombre
        time.tzset()

    def test_lo_anotado_en_utc_no_se_desplaza_al_cambiar_de_huso(self):
        ts = (int(time.time()) // 86400 - 2) * 86400 + 9 * 3600
        self._tz("Europe/Madrid")
        self._escribir([_fila(id="a", ts=ts, prompt_tokens=100)])
        self.assertEqual(self.h.ingerir(), 1)
        self.assertEqual([f["periodo"] for f in self.h.consultar(10)], [time.strftime("%Y-%m-%dT%H", time.localtime(ts))])
        with self.h._conexion() as c:
            self.assertEqual(c.execute("SELECT hora FROM horas").fetchall(),
                             [(time.strftime("%Y-%m-%dT%H:00Z", time.gmtime(ts)),)])
        self._tz("UTC")
        self.assertEqual([f["periodo"] for f in self.h.consultar(10)], [time.strftime("%Y-%m-%dT%H", time.gmtime(ts))])
        self._escribir([_fila(id="b", ts=ts + 3600, prompt_tokens=200)])
        self.h.ingerir()
        self.assertEqual([(f["periodo"], f["peticiones"], f["prompt_tokens"]) for f in self.h.consultar(10)],
                         [(time.strftime("%Y-%m-%dT%H", time.gmtime(ts)), 1, 100),
                          (time.strftime("%Y-%m-%dT%H", time.gmtime(ts + 3600)), 1, 200)])

    def _en_local(self, *filas) -> None:
        """Apunta (hora, versión del motor, peticiones) como lo hacía una Brida anterior: en hora local y sin zona."""
        with contextlib.closing(sqlite3.connect(self.h.DB)) as c:
            c.executescript(self.h._ESQUEMA)
            c.executemany("INSERT INTO horas (hora, modelo, motor, version, instancia, peticiones, ttft_max_s) "
                          "VALUES (?, 'm', 'llamacpp', ?, 'mcode', ?, ? / 10.0)", [(*f, f[2]) for f in filas])
            c.commit()

    def _guardado(self, base: str = "") -> list:
        with contextlib.closing(sqlite3.connect(self.h.DB + base)) as c:
            return c.execute("SELECT hora, peticiones, ttft_max_s FROM horas ORDER BY hora").fetchall()

    def _periodos(self, por: str = "hora") -> list:
        return [(f["periodo"], f["peticiones"]) for f in self.h.consultar(3650, por=por)]

    def test_lo_guardado_en_hora_local_se_pasa_a_utc_con_copia(self):
        self._tz("Europe/Madrid")
        self._en_local(("2026-03-29T02", "b1", 3), ("2026-03-29T03", "b1", 4))   # las 02 no existieron: son la misma hora
        self.assertEqual(self._periodos(), [("2026-03-29T03", 7)])
        self.assertEqual(self._guardado(), [("2026-03-29T01:00Z", 7, 0.4)])
        self.assertEqual(self._guardado(".antes-de-utc"), [("2026-03-29T02", 3, 0.3), ("2026-03-29T03", 4, 0.4)])
        self.assertEqual(os.stat(self.h.DB + ".antes-de-utc").st_mode & 0o777, 0o600)
        self._tz("UTC")
        self.assertEqual(self._periodos(), [("2026-03-29T01", 7)])

    def test_la_hora_que_se_repite_en_otono_no_pierde_nada(self):
        self._tz("Europe/Madrid")
        self._en_local(("2026-10-25T01", "b1", 1), ("2026-10-25T02", "b1", 2), ("2026-10-25T03", "b1", 4))
        self.assertEqual(self._periodos(), [("2026-10-25T01", 1), ("2026-10-25T02", 2), ("2026-10-25T03", 4)])

    def test_un_huso_de_media_hora_conserva_su_hora_y_su_dia(self):
        self._tz("Asia/Kolkata")
        self._en_local(("2026-12-20T00", "b1", 1), ("2026-12-20T10", "b1", 2))
        with open(self.h.CURSOR, "w") as f:
            json.dump({"exacto_desde": ""}, f)
        self._escribir([_fila(id="a", ts=time.mktime((2026, 12, 20, 10, minuto, 0, 0, 0, -1))) for minuto in (5, 55)])
        self.h.ingerir()
        self.assertEqual(self._periodos(), [("2026-12-20T00", 1), ("2026-12-20T10", 4)])
        self.assertEqual(self._periodos("dia"), [("2026-12-20", 5)])

    def test_volver_a_una_version_anterior_y_a_esta_no_mezcla_husos(self):
        self._tz("Europe/Madrid")
        self._en_local(("2026-12-20T10", "b1", 1))
        self._periodos()
        self._en_local(("2026-12-20T10", "b1", 5), ("2026-12-20T12", "b1", 2))   # lo que apunta la anterior
        self.assertEqual(self._periodos(), [("2026-12-20T10", 6), ("2026-12-20T12", 2)])
        self.assertEqual(self._guardado(".antes-de-utc"), [("2026-12-20T10", 1, 0.1)], "la primera copia no se pisa")

    def test_un_corte_a_medias_deja_lo_que_habia(self):
        self._tz("Europe/Madrid")
        self._en_local(("2026-12-20T10", "b1", 1), ("2026-12-20T11", "b1", 2))
        antes, acumular = self._guardado(), self.h._acumular

        def cortar(c, clave, sumas):
            acumular(c, clave, sumas)
            if clave[0] == "2026-12-20T10:00Z":
                raise KeyboardInterrupt

        with mock.patch.object(self.h, "_acumular", cortar), self.assertRaises(KeyboardInterrupt):
            self.h.consultar(3650)
        self.assertEqual(self._guardado(), antes)
        self.assertEqual(self._periodos(), [("2026-12-20T10", 1), ("2026-12-20T11", 2)])

    def test_sin_copia_no_se_toca_nada(self):
        self._en_local(("2026-12-20T10", "b1", 1))
        with mock.patch.object(self.h.os, "replace", side_effect=OSError("sin espacio")), self.assertRaises(OSError):
            self.h.consultar(3650)
        self.assertEqual(self._guardado(), [("2026-12-20T10", 1, 0.1)])

    def test_desde_cuando_es_exacto_tambien_viaja(self):
        self._tz("Europe/Madrid")
        with open(self.h.CURSOR, "w") as f:
            json.dump({"exacto_desde": "2026-12-25T10"}, f)
        self.assertEqual(self.h.exacto_desde(), "2026-12-25T10")
        self._escribir([_fila(id="a")])
        self.h.ingerir()
        self.assertEqual(self.h.exacto_desde(), "2026-12-25T10")
        self._tz("UTC")
        self.assertEqual(self.h.exacto_desde(), "2026-12-25T09")

    def test_la_velocidad_real_no_sale_de_respuestas_de_cuatro_tokens(self):
        from gestor_modelos import medidas
        medidas.PETICIONES = self.h.PETICIONES
        self._escribir([_fila(completion_tokens=4, decode_tok_s=500.0)] * 50 + [_fila(completion_tokens=400, decode_tok_s=170.0)] * 3
                       + [_fila(modelo="corto", completion_tokens=4, decode_tok_s=500.0)])
        uso = medidas.uso_real()
        self.assertEqual(uso["m"]["llamacpp"]["decode_tok_s_p50"], 170.0)
        self.assertIsNone(uso["corto"]["llamacpp"]["decode_tok_s_p50"])

    def test_incremental_sin_repetir_y_linea_a_medias(self):
        self._escribir([_fila(), _fila()])
        self.assertEqual(self.h.ingerir(), 2)
        self.assertEqual(self.h.ingerir(), 0)   # nada nuevo: no se cuenta dos veces
        with open(self.h.PETICIONES, "a") as f:
            f.write(json.dumps(_fila()) + "\n" + '{"ts": 1, "modelo"')   # la última, a medias
        self.assertEqual(self.h.ingerir(), 1)
        filas = self.h.consultar(1)
        self.assertEqual(sum(f["peticiones"] for f in filas), 3)
        self.assertAlmostEqual(filas[0]["decode_tok_s"], 100.0, places=1)
        self.assertAlmostEqual(filas[0]["prefill_tok_s"], 2000.0, places=0)
        self.assertEqual(stat.S_IMODE(os.stat(self.h.DB).st_mode), 0o600)

    def test_rotacion_vuelve_a_empezar(self):
        self._escribir([_fila(), _fila(), _fila()])
        self.h.ingerir()
        os.unlink(self.h.PETICIONES)   # rota: archivo nuevo (otro inodo)
        self._escribir([_fila()], "w")
        self.assertEqual(self.h.ingerir(), 1)

    def _dos_versiones(self, *, tasa=300, espera=0.9, dias=2, despues=()):
        """Una semana con la b1 y los últimos días con la b2, que acierta menos y hace esperar más."""
        dia, ahora = 86400, time.time()
        self._escribir([_fila(ts=ahora - 6 * dia, cached_tokens=800) for _ in range(25)])
        self.h.ingerir()
        self._versiones({"llamacpp": "b2"})
        self._escribir([_fila(ts=ahora - d * dia, cached_tokens=tasa, ttft_s=espera) for d in range(dias) for _ in range(15)])
        self._escribir(despues)
        self.h.ingerir()
        return self.h.regresiones(30)

    def test_avisa_si_la_version_nueva_hace_esperar_mas(self):
        avisos = self._dos_versiones()
        self.assertEqual(avisos, ["m tarda más en empezar a contestar con llamacpp b2: 0.9 s de media, antes 0.5 s con la b1"])
        filas = {c["version"]: (c["tasa_cache"], c["ttft_medio_s"], c["mas_lento"]) for c in self.h.cache(30)}
        self.assertEqual(filas, {"b1": (0.8, 0.5, False), "b2": (0.3, 0.9, True)})

    def test_no_avisa_por_lo_que_la_persona_no_nota_ni_puede_arreglar(self):
        casos = {"la caché baja unos puntos, como en un día de más modelos": {"tasa": 680},
                 "acierta menos, pero contesta igual de rápido": {"espera": 0.5},
                 "ha sido un solo día": {"dias": 1},
                 "ese modelo ya va con otro motor": {"despues": [_fila(ts=time.time() + 86400, motor="splash", cached_tokens=900)]}}
        for nombre, cambio in casos.items():
            with self.subTest(nombre):
                self.setUp()
                self.assertEqual(self._dos_versiones(**cambio), [])
                self.assertFalse(any(c["mas_lento"] for c in self.h.cache(30)))

    def test_motor_que_no_informa_de_la_cache(self):
        self._escribir([_fila(motor="mtplx") for _ in range(3)])
        self.h.ingerir()
        c = next(x for x in self.h.cache(1) if x["motor"] == "mtplx")
        self.assertFalse(c["informa_cache"])
        self.assertIsNone(c["tasa_cache"])

    def test_prometheus_escapa_etiquetas(self):
        self._escribir([_fila(modelo='raro"x')])
        self.h.ingerir()
        texto = self.h.prometheus({"modelos": [{"id": "m", "motor": "mtplx", "ram_gib": 12.5}]})
        self.assertIn('gestor_peticiones_total{modelo="raro\\"x",motor="llamacpp"} 1', texto)
        self.assertIn('gestor_modelo_ram_gib{modelo="m",motor="mtplx"} 12.5', texto)
        self.assertRegex(texto, r"gestor_presion_memoria [124]")
        ruta = self.h.escribir_prometheus()
        self.assertTrue(ruta.startswith(self.r.ESTADO))
        self.assertEqual(stat.S_IMODE(os.stat(ruta).st_mode), 0o600)

    def test_uso_real_de_medidas(self):
        from gestor_modelos import medidas
        self.assertEqual(medidas.PETICIONES, self.h.PETICIONES)
        self._escribir([_fila(prompt_tokens=n, cached_tokens=n // 2) for n in (1000, 2000, 3000)])
        u = medidas.uso_real(1)["m"]["llamacpp"]
        self.assertEqual(u["peticiones"], 3)
        self.assertEqual(u["prompt_tokens_p50"], 2000)
        self.assertEqual(u["fraccion_cache_p50"], 0.5)

    def test_el_uso_real_lleva_la_fecha_de_la_ultima_peticion_aunque_sea_antigua(self):
        from gestor_modelos import medidas
        ahora = time.time()
        mes = ahora - 30 * 86400
        self._escribir([
            _fila(modelo="parado", ts=mes - 9 * 86400, fecha="2026-01-01 09:00:00", decode_tok_s=1.0),
            _fila(modelo="parado", ts=mes - 60, fecha="2026-01-10 09:59:00", decode_tok_s=40.0),
            _fila(modelo="parado", ts=mes, fecha="2026-01-10 10:00:00", decode_tok_s=40.0),
            _fila(modelo="activo", ts=mes, fecha="2026-01-10 10:00:00", decode_tok_s=1.0),
            _fila(modelo="activo", ts=ahora, fecha="2026-02-09 10:00:00", decode_tok_s=90.0),
            _fila(modelo="sin-fecha")])
        u = medidas.uso_real()
        parado, activo = u["parado"]["llamacpp"], u["activo"]["llamacpp"]
        self.assertEqual((parado["fecha"], parado["peticiones"], parado["decode_tok_s_p50"]),
                         ("2026-01-10 10:00:00", 2, 40.0))
        self.assertEqual((activo["fecha"], activo["peticiones"], activo["decode_tok_s_p50"]),
                         ("2026-02-09 10:00:00", 1, 90.0))
        self.assertIsNone(u["sin-fecha"]["llamacpp"]["fecha"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestRetencion(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import retencion, rutas
        self.ret = retencion
        self.assertTrue(retencion.RUTA.startswith(rutas.PRUEBA))
        if os.path.exists(retencion.RUTA):
            os.unlink(retencion.RUTA)

    def test_por_defecto_no_cambia_nada(self):
        self.assertEqual(self.ret.de("cualquiera"), {})

    def test_ttl_mantener_y_precarga(self):
        self.assertEqual(self.ret.cambiar("m", ttl_s=600), {"ttl_s": 600})
        self.assertEqual(self.ret.cambiar("m", mantener=True), {"ttl_s": 600, "mantener": True})
        self.assertEqual(self.ret.cambiar("m", precarga="08:30")["precarga"], "08:30")
        self.assertEqual(self.ret.cambiar("m", ttl_s=None, mantener=False, precarga=None), {})
        self.assertNotIn("m", self.ret.leer())
        self.assertEqual(stat.S_IMODE(os.stat(self.ret.RUTA).st_mode), 0o600)

    def test_valores_no_validos(self):
        for k in ({"ttl_s": 5}, {"ttl_s": 10**9}, {"precarga": "25:00"}, {"precarga": "8:30"}):
            with self.assertRaises(ValueError):
                self.ret.cambiar("m", **k)
        with self.assertRaises(ValueError):
            self.ret.cambiar("../x", ttl_s=60)
        with open(self.ret.RUTA, "w") as f:   # un archivo editado a mano con basura no rompe nada
            json.dump({"m": {"ttl_s": "mucho", "mantener": "sí", "precarga": "ya"}}, f)
        self.assertEqual(self.ret.de("m"), {})

    def test_efectivo_y_listado(self):
        """El contrato `uso` publica una fila por modelo, también sin cambios del
        usuario."""
        self.assertEqual(self.ret.POR_DEFECTO, {"gracia_s": 30, "gracia_sin_envoltorio_s": 300,
                                                "reposo_servicio_min": 30})
        self.assertEqual(self.ret.efectivo("sin-cambios"), {"ttl_s": None, "mantener": False,
                                                            "precarga": None, "origen": "defecto"})
        self.ret.cambiar("con-cambios", ttl_s=600, mantener=True, precarga="08:30")
        fila = self.ret.efectivo("con-cambios")
        self.assertEqual(fila, {"ttl_s": 600, "mantener": True, "precarga": "08:30", "origen": "usuario"})
        self.assertEqual(list(self.ret.listado(["sin-cambios", "con-cambios"])),
                         ["sin-cambios", "con-cambios"])

    def test_mcode_servidor_lee_la_retencion(self):
        """El plazo real de mcode-servidor sale de `retencion.de`: TTL, «mantener» y defecto."""
        metodo = entorno.nodo_servidor("_plazo", metodo=True)
        ns = {"sys": sys, "H": os.path.expanduser("~"), "LIB": LIB, "retencion": self.ret}
        exec(compile(ast.Module([metodo], []), "mcode-servidor", "exec"), ns)

        class GestorFalso:
            backend_modelo = "modelo-de-prueba"

        self.assertEqual(ns["_plazo"](GestorFalso(), 30), 30)
        self.ret.cambiar("modelo-de-prueba", ttl_s=600)
        self.assertEqual(ns["_plazo"](GestorFalso(), 30), 600)
        self.ret.cambiar("modelo-de-prueba", mantener=True)
        self.assertIsNone(ns["_plazo"](GestorFalso(), 30))

    def test_cli_publica_todos_los_modelos_y_persiste(self):
        """`modelos-control retencion --json` no se limita a los overrides y el cambio queda en disco."""
        control = os.path.join(entorno.binarios(LIB), "modelos-control")
        self.ret.cambiar("modelo-de-prueba", ttl_s=600)   # uno que no está en el catálogo
        r = subprocess.run([control, "retencion", "--json"], capture_output=True, text=True,
                           env={**os.environ, "GESTOR_LIB": LIB}, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        d = json.loads(r.stdout)
        self.assertEqual(d["por_defecto"], self.ret.POR_DEFECTO)
        self.assertIn("modelo-de-prueba", d["modelos"])
        from gestor_modelos import estado
        self.assertLessEqual(set(estado.catalogo()), set(d["modelos"]))
        for fila in d["modelos"].values():
            self.assertEqual(set(fila), {"ttl_s", "mantener", "precarga", "origen"})
            self.assertIn(fila["origen"], ("defecto", "usuario"))

        r = subprocess.run([control, "retencion", "modelo-de-prueba", "mantener", "on"],
                           capture_output=True, text=True, env={**os.environ, "GESTOR_LIB": os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))}, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(json.loads(r.stdout)["retencion"],
                         {"ttl_s": 600, "mantener": True, "precarga": None, "origen": "usuario"})
        self.assertEqual(self.ret.de("modelo-de-prueba"), {"ttl_s": 600, "mantener": True})

        r = subprocess.run([control, "retencion", "modelo-de-prueba", "ttl", "off"],
                           capture_output=True, text=True, env={**os.environ, "GESTOR_LIB": os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))}, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        r = subprocess.run([control, "retencion", "modelo-de-prueba", "mantener", "off"],
                           capture_output=True, text=True, env={**os.environ, "GESTOR_LIB": os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))}, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("modelo-de-prueba", self.ret.leer())


class TestMetricasDelProxy(unittest.TestCase):
    """Las funciones del proxy de mcode-servidor, extraídas con ast (sin arrancar el servidor)."""

    @classmethod
    def setUpClass(cls):
        src = open(entorno.fuente_servidor("peticiones"), encoding="utf-8").read()
        cls.ns = {"re": re, "json": json, "os": os, "threading": threading, "time": time}
        for nodo in ast.parse(src).body:
            if (isinstance(nodo, ast.Assign) and any(getattr(t, "id", "") in ("_RE_METRICA", "_RE_TEXTO")
                                                     for t in nodo.targets)) \
                    or (isinstance(nodo, ast.FunctionDef) and nodo.name in ("metricas_respuesta", "tokens_de_entrada")):
                exec(compile(ast.Module([nodo], []), "mcode-servidor", "exec"), cls.ns)

    def test_timings_de_llama_server(self):
        cola = (b'data: {"choices":[],"usage":{"completion_tokens":64,"prompt_tokens":40000},"timings":'
                b'{"cache_n":36000,"prompt_n":4000,"prompt_ms":2100.5,"predicted_n":64,"predicted_ms":800.0}}\n\n')
        m = self.ns["metricas_respuesta"](cola)
        self.assertEqual((m["prompt_tokens"], m["cache_n"], m["prompt_ms"]), (40000, 36000, 2100.5))

    def test_cached_tokens_de_openai(self):
        m = self.ns["metricas_respuesta"](b'{"usage":{"prompt_tokens":1200,"prompt_tokens_details":{"cached_tokens":1024}}}')
        self.assertEqual(m["cached_tokens"], 1024)

    def test_la_entrada_no_lleva_dos_veces_lo_que_ya_estaba_en_cache(self):
        """Un motor llama `prompt_n` a lo que ha leído ahora y otro, al total: se sabe por su propia velocidad."""
        entrada = self.ns["tokens_de_entrada"]
        for nombre, m, total in (
                ("leídos ahora", {"prompt_n": 4000, "cache_n": 36000, "prompt_ms": 2000, "prompt_per_second": 2000}, 40000),
                ("el total", {"prompt_n": 40000, "cache_n": 36000, "prompt_ms": 2000, "prompt_per_second": 2000}, 40000),
                ("sin nada guardado", {"prompt_n": 500, "prompt_ms": 250, "prompt_per_second": 2000}, 500),
                ("manda lo que dice el motor", {"prompt_tokens": 40000, "prompt_n": 1, "cache_n": 5}, 40000),
                ("sin velocidad", {"prompt_n": 4000, "cache_n": 36000}, 40000), ("sin cifras", {}, 0)):
            with self.subTest(nombre):
                self.assertEqual(entrada(m), total)

    def test_una_cifra_dentro_del_texto_no_cuenta(self):
        m = self.ns["metricas_respuesta"](b'data: {"choices":[{"delta":{"content":"\\"prompt_tokens\\": 5"}}]}')
        self.assertEqual(m, {})
        self.assertFalse(self.ns["_RE_TEXTO"].search(b'{"delta":{"role":"assistant","content":""}}'))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMemoria(unittest.TestCase):
    def test_presion_y_swap(self):
        from gestor_modelos import procesos
        self.assertIn(procesos.presion_memoria(), (1, 2, 4))
        s = procesos.swap_gib()
        self.assertGreaterEqual(s["total_gib"], s["usado_gib"])


class TestMedidaSinSueltosPropios(unittest.TestCase):
    """Los procesos sin puerto del propio servidor de medida (megakernel: lanzador, mkserve, motor) no aplazan."""
    def test_arbol_propio_no_cuenta_y_uno_ajeno_si(self):
        from gestor_modelos import medidas
        import subprocess as sp
        hijo = sp.Popen(["/bin/sleep", "20"])
        try:
            arbol = medidas._descendientes(os.getpid())
            self.assertIn(hijo.pid, arbol)
            estado = {"modelos": [], "sueltos": [{"pid": hijo.pid, "puertos": []}]}
            # Esta prueba no va aislada: sin el parche vería las generaciones reales en curso (generar.en_uso).
            from unittest import mock
            parche = mock.patch("gestor_modelos.generar.en_uso", lambda: [])
            parche.start()
            self.addCleanup(parche.stop)
            self.assertEqual(medidas._hay_uso(ignorar_puerto=1, ignorar_pids=arbol, estado=estado), "")
            self.assertIn("sueltos", medidas._hay_uso(ignorar_puerto=1, ignorar_pids={1}, estado=estado))
        finally:
            hijo.kill()
            hijo.wait()


class TestMedidaCortada(unittest.TestCase):
    """Una petición cortada por una carga de verdad no se registra como un punto con 0 s."""

    def test_respuesta_vacia_aplaza_o_marca_error(self):
        from gestor_modelos import medidas
        vacia = {"ttft_s": None, "ttft_visible_s": None, "total_s": 0.1, "tok_s": None, "prompt_tokens": None,
                 "completion_tokens": 0, "finish": None, "texto": "", "chars_reasoning": 0}

        class Srv:
            puerto, modelo, cancelada = 1, "m", True

            def comprobar(self):
                if self.cancelada:
                    raise medidas.Aplazada("cancelada")
        original = medidas.peticion
        medidas.peticion = lambda *a, **k: dict(vacia)
        try:
            srv = Srv()
            with self.assertRaises(medidas.Aplazada):
                medidas._pedir(srv, "x", 8)
            srv.cancelada = False
            p = medidas._pedir(srv, "x", 8)
            self.assertEqual((p["error"], p["ttft_s"], p["tok_s"]), ("respuesta vacía", None, None))
        finally:
            medidas.peticion = original

    def test_barridos_respetan_el_contexto(self):
        from gestor_modelos import medidas
        self.assertTrue(medidas._cabe(32768, 32768, 64))
        self.assertFalse(medidas._cabe(131072, 32768, 64))
        self.assertTrue(medidas._cabe(245760, None, 256))
        self.assertFalse(medidas._cabe(148000, 32768, 3000))


if __name__ == "__main__":
    unittest.main()
