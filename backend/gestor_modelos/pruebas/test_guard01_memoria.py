"""La guardia de generación no reserva dos veces el chat ya cargado.

El estado es simulado: ni un modelo se carga, ni se lee la memoria real del Mac. Los puntos de memoria
reproducen el caso de Inkling 2 Mini (262.144 tokens): cargas perezosas de 19,5 GiB que crecieron hasta 73,9 GiB
al generar y un máximo observado de 78,4 GiB. El pico guardado (54,4 GiB) era en realidad la KV que el modelo
asigna al arrancar, ya contada por `kv_kib_por_token`; sumarla otra vez reservaba 126,4 GiB para un chat de 61,2.
"""
from __future__ import annotations

import os
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

G = 1024 ** 3
CONTEXTO = 262144
CAT = {
    "inkling-2-mini": {
        "nombre": "Inkling 2 Mini", "motor": "mtplx", "motor_elegido": "mtplx",
        "pesos_gib": 18.8, "kv_kib_por_token": 192, "contexto": CONTEXTO, "contexto_max": 1048576,
    },
}
PUNTOS = {"inkling-2-mini": {"mtplx": {"puntos": [
    {"contexto": CONTEXTO, "huella_gib": 19.5, "pico_gib": 54.4},
    {"contexto": CONTEXTO, "huella_gib": 72.0, "pico_gib": 1.1},
    {"contexto": CONTEXTO, "huella_gib": 69.6, "pico_gib": 8.8},
    {"contexto": CONTEXTO, "huella_gib": 46.0, "pico_gib": None},
]}}}
MAXIMO_OBSERVADO = 78.4          # 69,6 + 8,8: el mayor consumo visto de verdad a 262.144


def vivo(huella: float | None = 61.2, *, prefill: int | None = None) -> dict:
    """El estado en vivo simulado del incidente: Inkling cargado y el resto del Mac en reposo."""
    return {
        "total_gib": 128, "wired_gib": 62.2, "libre_gib": 65.8, "presion": 1,
        "modelos": {"inkling-2-mini": {"huella_gib": huella, "trabajando": False,
                                        "kv_en_uso": {"n_ctx": CONTEXTO, "prefill_tokens": prefill}}},
    }


class Base(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import generar, memoria

        self.m, self.g = memoria, generar

    def entorno(self, estado: dict | None = None, *, disponible: float | None = 42.0):
        """Dobles de todo lo que sale del proceso; ningún modelo ni lectura real."""
        estado = estado if estado is not None else vivo()
        parches = [
            mock.patch.object(self.m, "en_vivo", return_value=estado),
            mock.patch.object(self.m, "catalogo", return_value=dict(CAT)),
            mock.patch.object(self.m, "_leer", return_value=PUNTOS),
            mock.patch.object(self.m.util, "leer_json", return_value={}),
            mock.patch.object(self.g.procesos, "memoria_disponible",
                              return_value=None if disponible is None else {"disponible_gib": disponible}),
            mock.patch.object(self.g.procesos, "presion_memoria", return_value=1),
            mock.patch.object(self.g.procesos, "wired_gib", return_value=62.2),
            mock.patch.object(self.g.procesos, "ram_total_gib", return_value=128),
        ]
        for p in parches:
            p.start()
            self.addCleanup(p.stop)

    # ── El modelo de memoria ────────────────────────────────────────────────────────────────────────────
    def test_el_pico_no_cuenta_dos_veces_la_kv_del_contexto(self):
        m = self.m.modelo("inkling-2-mini", CAT["inkling-2-mini"], datos=PUNTOS, previas={})
        self.assertEqual(m["fuente"], "medido en un contexto")
        previsto = self.m.gib(m, CONTEXTO)
        # Nunca por debajo de lo visto de verdad, y sin inflarlo con una KV que ya está en `kv_kib_por_token`.
        self.assertGreaterEqual(previsto, MAXIMO_OBSERVADO - 0.05)
        self.assertLessEqual(previsto, MAXIMO_OBSERVADO + 1.0)
        self.assertLess(m["pico_generacion_gib"], 10.0)

    def test_ajustar_con_varios_contextos_tampoco_infla_el_pico(self):
        puntos = [{"contexto": 8192, "huella_gib": 6.0, "pico_gib": 0.4},
                  {"contexto": 65536, "huella_gib": 9.5, "pico_gib": 0.9},
                  {"contexto": 262144, "huella_gib": 22.0}]
        a = self.m.ajustar(puntos)
        self.assertEqual(a["fuente"], "medido")
        for p in puntos:
            observado = p["huella_gib"] + (p.get("pico_gib") or 0)
            self.assertGreaterEqual(self.m.gib(a, p["contexto"]), observado - 0.05, p)
        self.assertLessEqual(a["pico_generacion_gib"], 0.9)

    def test_la_reserva_de_un_chat_cargado_es_solo_su_crecimiento(self):
        self.entorno()
        r = self.m.reserva_chats(vivo())
        self.assertEqual(r["reserva_gib"], 17.2)          # 78,4 previstos − 61,2 que ya ocupa
        detalle = r["detalle"][0]
        self.assertEqual(detalle["ocupa_gib"], 61.2)
        self.assertEqual(detalle["previsto_gib"], MAXIMO_OBSERVADO)

    def test_los_pesos_que_mapea_ollama_no_se_reservan_como_si_faltaran(self):
        """La huella de Ollama no cuenta los pesos que mapea; lo que ocupa, sí. Le falta la caché, no el modelo otra vez."""
        self.entorno()
        ollama = {"motor": "ollama", "pesos_gib": 10.0, "kv_kib_por_token": 32, "contexto": 32768}
        estado = {"total_gib": 128, "wired_gib": 20.0, "presion": 1, "modelos": {
            "llama": {"huella_gib": 2.0, "ocupa_gib": 12.0, "trabajando": False, "kv_en_uso": None}}}
        with mock.patch.object(self.m, "catalogo", return_value={"llama": ollama}):
            detalle = self.m.reserva_chats(estado)["detalle"][0]
        self.assertEqual(detalle["ocupa_gib"], 12.0)
        self.assertEqual(detalle["crecimiento_gib"], round(detalle["previsto_gib"] - 12.0, 1))

    def test_un_chat_apagado_no_se_reserva(self):
        self.entorno()
        r = self.m.reserva_chats({"total_gib": 128, "wired_gib": 20.0, "presion": 1, "modelos": {}})
        self.assertEqual(r["reserva_gib"], 0.0)
        self.assertEqual(r["detalle"], [])

    def test_un_chat_sin_huella_no_reserva_sus_pesos_dos_veces(self):
        self.entorno()
        r = self.m.reserva_chats(vivo(None))
        completo = self.m.gib(self.m.modelo("inkling-2-mini", CAT["inkling-2-mini"], datos=PUNTOS, previas={}),
                              CONTEXTO)
        self.assertGreater(r["reserva_gib"], 0.0)
        self.assertLess(r["reserva_gib"], completo)      # no reserva el modelo entero como si no ocupara nada

    # ── La guardia de generación ───────────────────────────────────────────────────────────────────────
    def test_acepta_una_imagen_de_4_gib_con_el_chat_cargado(self):
        self.entorno()
        ok, motivo = self.g.memoria_suficiente(4 * G)
        self.assertTrue(ok, motivo)

    def test_rechaza_lo_que_no_cabe_de_verdad(self):
        sin_chats = {"total_gib": 128, "wired_gib": 62.2, "libre_gib": 65.8, "presion": 1, "modelos": {}}
        self.entorno(sin_chats)                           # sin chats cargados: nada que reservar
        ok, motivo = self.g.memoria_suficiente(40 * G)
        self.assertFalse(ok)
        self.assertIn("hacen falta 40", motivo)
        self.assertIn("42", motivo)
        self.assertIn("8", motivo)                         # margen del sistema
        ok4, motivo4 = self.g.memoria_suficiente(4 * G)
        self.assertTrue(ok4, motivo4)

    def test_el_mensaje_dice_que_hace_falta_que_hay_y_que_ocupa(self):
        self.entorno()
        ok, motivo = self.g.memoria_suficiente(50 * G)
        self.assertFalse(ok)
        for dato in ("hacen falta 50", "42", "Inkling 2 Mini", "ocupa 61,2", "17,2", "8"):
            self.assertIn(dato, motivo)

    def test_el_mensaje_tambien_dice_lo_que_ocupa_sin_crecimiento(self):
        self.entorno(vivo(80.0))                           # por encima de su previsión: no crece más
        ok, motivo = self.g.memoria_suficiente(50 * G)
        self.assertFalse(ok)
        self.assertIn("Inkling 2 Mini", motivo)
        self.assertIn("ocupa 80", motivo)

    def test_un_prefill_largo_aplaza(self):
        self.entorno(vivo(prefill=20000))
        ok, motivo = self.g.memoria_suficiente(4 * G)
        self.assertFalse(ok)
        self.assertIn("prompt largo", motivo)

    def test_sin_medida_de_vm_stat_no_se_genera(self):
        self.entorno(disponible=None)
        ok, motivo = self.g.memoria_suficiente(4 * G)
        self.assertFalse(ok)
        self.assertIn("no se puede medir la memoria disponible", motivo)


class Medicion(unittest.TestCase):
    def test_procesos_lee_vm_stat_con_especulativas(self):
        from gestor_modelos import procesos

        salida = """Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                                  1000.
Pages inactive:                              2000.
Pages speculative:                            500.
Pages purgeable:                              250.
"""
        with mock.patch.object(procesos.subprocess, "run",
                               return_value=SimpleNamespace(stdout=salida, returncode=0)):
            r = procesos.memoria_disponible()
        self.assertEqual(r["disponible_gib"], round((1000 + 2000 + 500 + 250) * 16384 / 2 ** 30, 1))
        self.assertEqual(r["libre_gib"], round(1000 * 16384 / 2 ** 30, 1))
