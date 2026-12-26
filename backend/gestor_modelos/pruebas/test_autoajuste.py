# portabilidad: fixture sintético — modelos, medidas y rutas inventados dentro de una carpeta temporal
"""Brida aplica sola lo que aprende: un cambio cada vez, a prueba, y lo deshace si empeora."""
from __future__ import annotations

import importlib.util
import io
import json
import os
import sys
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import app_api, app_api_ordenes_servicios, autoajuste, convivencia, hardware, memoria, registro_uso, util  # noqa: E402

AHORA = 2_000_000_000.0
DIA = 86400.0
LLAMA = {"motor": "llamacpp", "contexto": 65536, "parallel_slots": 2, "contexto_por_peticion": True,
         "pesos_gib": 20, "kv_kib_por_token": 32}
SPLASH = {"motor": "splash", "contexto": 262144, "parallel_slots": 4, "contexto_por_peticion": True,
          "max_memoria": "40G", "pesos_gib": 20, "kv_kib_por_token": 16}
OMLX = {"motor": "omlx", "contexto": 131072, "parallel_slots": 1, "guardia_gb": 96, "pesos_gib": 70,
        "kv_kib_por_token": 128}   # 75 GiB y 16 más por cada petición a contexto completo


class Aprendizaje(unittest.TestCase):
    def setUp(self):
        carpeta = self.enterContext(tempfile.TemporaryDirectory(prefix="gestor-autoajuste-"))
        self.catalogo = {"m": dict(LLAMA)}
        self.peticiones, self.cortes = [], []
        for modulo, nombre, doble in (
                (autoajuste, "_ruta", lambda: os.path.join(carpeta, "autoajustes.json")),
                (convivencia, "_ruta", lambda: os.path.join(carpeta, "cargas.json")),
                (registro_uso, "peticiones", lambda d: [p for p in self.peticiones if p["ts"] >= d]),
                (registro_uso, "cortes", lambda d: [c for c in self.cortes if c["ts"] >= d]),
                (hardware, "perfil", lambda *_a, **_k: {"ram_gib": 128.0}),
                (memoria, "catalogo", lambda: self.catalogo), (memoria, "_leer", dict)):
            self.enterContext(mock.patch.object(modulo, nombre, doble))
        self.enterContext(mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}))

    def cargar(self, ident="m", *, ts, fijados=(), cambio=None):
        """`ident` arranca en `ts` por el camino de siempre: su catálogo, con lo aprendido."""
        spec = autoajuste.aplicar(ident, self.catalogo[ident], set(fijados))
        with mock.patch.object(convivencia.time, "time", lambda: ts):
            convivencia.apuntar(ident, {"estado": "cabe", "spec": spec, "gib": 30.0, "cambio": cambio, "motivo": None,
                                        "con": [], "fijados": sorted(fijados)}, pid=os.getpid())
        return convivencia.vivas()[ident]["configuracion"]

    def usar(self, configuracion, *, ts, n=40, a_la_vez=3, tok_s=20.0, **extra):
        self.peticiones += [{"ts": ts + i, "modelo": "m", "configuracion": configuracion, "simultaneas": a_la_vez,
                             "prompt_tokens": 3000, "completion_tokens": 400, "total_s": 400 / tok_s, "ttft_s": 1.0,
                             "con": [], **extra} for i in range(n)]

    def cortar(self, configuracion, *, ts, n=3, tipo="sin_memoria", wired=118.0, con=()):
        self.cortes += [{"ts": ts + 700 * i, "modelo": "m", "tipo": tipo, "configuracion": configuracion,
                         "wired_gib": wired, "con": list(con)} for i in range(n)]

    def _en_cola(self):
        """Dos ranuras con tres peticiones a la vez: pide una más y queda a prueba."""
        antes = self.cargar(ts=AHORA - 3 * DIA)
        self.usar(antes, ts=AHORA - 2 * DIA)
        self.assertEqual([h["resultado"] for h in autoajuste.revisar(ahora=AHORA)], ["probando"])
        return antes, self.cargar(ts=AHORA + 60)

    # ── Decidir ──────────────────────────────────────────────────────────────────────────────────────────
    def test_con_cola_atiende_una_mas_sin_recortar_el_contexto(self):
        antes, despues = self._en_cola()
        self.assertEqual(despues, {**antes, "parallel_slots": 3})
        fila = autoajuste.informe()["modelos"][0]
        self.assertEqual((fila["antes"], fila["despues"], fila["estado"]), ("2", "3", "probando"))
        self.assertIn("en el 100 % de las últimas 40", fila["motivo"])

    def test_dos_pasadas_seguidas_hacen_un_solo_cambio(self):
        self._en_cola()
        self.assertEqual(autoajuste.revisar(ahora=AHORA + 60), [])
        self.assertEqual(autoajuste.revisar(ahora=AHORA + 7200), [])
        self.assertEqual(len(autoajuste.informe()["modelos"]), 1)

    def test_una_sola_ranura_pasa_a_pedir_el_contexto_de_cada_una(self):
        self.catalogo["m"] = {k: v for k, v in LLAMA.items() if k != "contexto_por_peticion"} | {"parallel_slots": 1}
        self.usar(self.cargar(ts=AHORA - 3 * DIA), ts=AHORA - 2 * DIA)
        autoajuste.revisar(ahora=AHORA)
        spec = autoajuste.aplicar("m", self.catalogo["m"], set())
        self.assertEqual((spec["parallel_slots"], memoria.spec_total(spec)["contexto"]), (2, 2 * 65536))

    def test_si_repartiria_el_contexto_entre_mas_no_toca_nada(self):
        del self.catalogo["m"]["contexto_por_peticion"]
        self.usar(self.cargar(ts=AHORA - 3 * DIA), ts=AHORA - 2 * DIA)
        self.assertEqual(autoajuste.revisar(ahora=AHORA), [])

    def test_si_no_cabe_una_mas_no_la_pide(self):
        self.catalogo["m"]["pesos_gib"] = 108
        self.usar(self.cargar(ts=AHORA - 3 * DIA), ts=AHORA - 2 * DIA)
        self.assertEqual(autoajuste.revisar(ahora=AHORA), [])

    def _con_cola_en_omlx(self, **cambios) -> list:
        self.catalogo["m"] = {**OMLX, **cambios}
        self.usar(self.cargar(ts=AHORA - 3 * DIA), ts=AHORA - 2 * DIA)
        return [h["resultado"] for h in autoajuste.revisar(ahora=AHORA)]

    def test_en_omlx_con_cola_no_pide_una_mas_si_no_cabe_a_contexto_completo_en_su_tope(self):
        self.assertEqual(self._con_cola_en_omlx(), [])

    def test_en_omlx_con_cola_pide_una_mas_si_caben_las_dos_en_su_tope(self):
        self.assertEqual(self._con_cola_en_omlx(pesos_gib=50), ["probando"])
        self.assertEqual(self.cargar(ts=AHORA + 60)["parallel_slots"], 2)

    def test_en_omlx_no_vuelve_a_mas_peticiones_que_ya_no_caben_en_su_tope(self):
        # Con dos rindió mejor, pero fue con otros pesos: ahora no caben las dos.
        self.catalogo["m"] = dict(OMLX)
        actual = self.cargar(ts=AHORA - 5 * DIA)
        self.usar({**actual, "parallel_slots": 2}, ts=AHORA - 4 * DIA, tok_s=60.0, a_la_vez=1)
        self.usar(actual, ts=AHORA - 2 * DIA, tok_s=20.0, a_la_vez=1)
        self.assertEqual(autoajuste.revisar(ahora=AHORA), [])
        self.catalogo["m"]["pesos_gib"] = 50
        self.assertEqual([h["resultado"] for h in autoajuste.revisar(ahora=AHORA + 7200)], ["probando"])

    def test_en_omlx_el_tope_no_baja_de_lo_que_piden_sus_peticiones(self):
        self.catalogo["m"] = {**OMLX, "pesos_gib": 50, "parallel_slots": 2}   # las dos piden 86 GiB
        actual = self.cargar(ts=AHORA - 3 * DIA)
        self.cortar(actual, ts=AHORA - DIA)
        self.assertEqual(autoajuste.revisar(ahora=AHORA), [])

    def test_lo_fijado_por_la_persona_no_se_toca(self):
        self.usar(self.cargar(ts=AHORA - 3 * DIA, fijados={"parallel_slots"}), ts=AHORA - 2 * DIA)
        self.assertEqual(autoajuste.revisar(ahora=AHORA), [])

    def test_lo_recortado_para_convivir_no_ensena(self):
        self.usar(self.cargar(ts=AHORA - 3 * DIA), ts=AHORA - 2 * DIA, ajustada=True)
        self.assertEqual(autoajuste.revisar(ahora=AHORA), [])
        self.peticiones.clear()
        recortada = self.cargar(ts=AHORA - DIA, cambio={"campo": "parallel_slots", "antes": "4", "despues": "2"})
        self.usar(recortada, ts=AHORA - DIA)
        self.assertEqual(autoajuste.revisar(ahora=AHORA + 7200), [])

    def test_sin_memoria_con_el_equipo_lleno_baja_el_tope_y_con_sitio_lo_sube(self):
        self.catalogo["m"] = dict(SPLASH)
        for wired, esperado in ((118.0, "34G"), (60.0, "46G")):
            with self.subTest(wired=wired):
                util.guardar_json(autoajuste._ruta(), {})
                self.cortes.clear()
                self.cortar(self.cargar(ts=AHORA - 3 * DIA), ts=AHORA - DIA, wired=wired)
                autoajuste.revisar(ahora=AHORA)
                self.assertEqual(autoajuste.aplicar("m", self.catalogo["m"], set())["max_memoria"], esperado)

    def test_un_rechazo_junto_a_otros_no_es_culpa_de_su_configuracion(self):
        self.cortar(self.cargar(ts=AHORA - 3 * DIA), ts=AHORA - DIA, tipo="carga_rechazada", con=["otro"])
        self.assertEqual(autoajuste.revisar(ahora=AHORA), [])
        self.cortar(convivencia.vivas()["m"]["configuracion"], ts=AHORA, tipo="carga_rechazada")
        self.assertEqual(autoajuste.revisar(ahora=AHORA + 7200)[0]["despues"], "1")

    def test_vuelve_a_la_configuracion_que_ya_rindio_mejor(self):
        actual = self.cargar(ts=AHORA - 3 * DIA)
        self.usar({**actual, "parallel_slots": 4}, ts=AHORA - 9 * DIA, a_la_vez=2, tok_s=30)
        self.usar({**actual, "contexto": 4096}, ts=AHORA - 9 * DIA, a_la_vez=2, tok_s=90)
        self.usar(actual, ts=AHORA - 2 * DIA, a_la_vez=2, tok_s=20)
        self.assertEqual(autoajuste.revisar(ahora=AHORA)[0]["despues"], "4")
        self.assertIn("30 tokens por segundo frente a 20", autoajuste.informe()["modelos"][0]["motivo"])

    def test_solo_compara_peticiones_parecidas(self):
        actual = self.cargar(ts=AHORA - 3 * DIA)
        self.usar({**actual, "parallel_slots": 4}, ts=AHORA - 9 * DIA, a_la_vez=1, tok_s=60)
        self.usar(actual, ts=AHORA - 2 * DIA, a_la_vez=2, tok_s=20)
        self.assertEqual(autoajuste.revisar(ahora=AHORA), [])

    # ── Juzgar ───────────────────────────────────────────────────────────────────────────────────────────
    def test_si_mejora_se_queda(self):
        _, despues = self._en_cola()
        self.usar(despues, ts=AHORA + 100, tok_s=26)
        self.assertEqual(autoajuste.revisar(ahora=AHORA + DIA)[0]["resultado"], "confirmado")
        self.assertIn("pasó de 20 a 26 tokens", autoajuste.informe()["modelos"][0]["medida"])
        self.assertEqual(self.cargar(ts=AHORA + DIA), despues)

    def test_si_empeora_se_deshace_y_no_se_repite(self):
        antes, despues = self._en_cola()
        self.usar(despues, ts=AHORA + 100, tok_s=15)
        self.assertEqual(autoajuste.revisar(ahora=AHORA + DIA)[0]["resultado"], "revertido")
        self.assertEqual(autoajuste.por_recargar(), ["m"])
        self.assertEqual(self.cargar(ts=AHORA + DIA + 60), antes)
        self.assertEqual(autoajuste.por_recargar(), [])
        self.usar(antes, ts=AHORA + DIA + 100)
        self.assertEqual(autoajuste.revisar(ahora=AHORA + 3 * DIA), [])
        self.assertEqual([h["resultado"] for h in autoajuste.informe()["historial"]], ["revertido"])

    def test_si_deja_de_arrancar_se_deshace_sin_esperar_medidas(self):
        antes, despues = self._en_cola()
        self.cortar(despues, ts=AHORA + 90, n=1, tipo="arranque_fallido")
        self.assertEqual(autoajuste.revisar(ahora=AHORA + 7200)[0]["resultado"], "revertido")
        self.assertEqual(self.cargar(ts=AHORA + 7300), antes)

    def test_con_pocas_medidas_sigue_a_prueba(self):
        _, despues = self._en_cola()
        self.usar(despues, ts=AHORA + 100, n=10, tok_s=5)
        self.assertEqual(autoajuste.revisar(ahora=AHORA + DIA), [])

    def test_si_la_persona_cambia_algo_lo_aprendido_caduca(self):
        self._en_cola()
        self.catalogo["m"]["contexto"] = 32768
        self.assertEqual(self.cargar(ts=AHORA + 7000)["parallel_slots"], 2)
        self.assertEqual(autoajuste.revisar(ahora=AHORA + 7200)[0]["resultado"], "caducado")
        self.assertEqual(autoajuste.informe()["modelos"], [])

    # ── La persona ───────────────────────────────────────────────────────────────────────────────────────
    def test_deshacer_vuelve_a_lo_de_antes_y_no_insiste(self):
        antes, _ = self._en_cola()
        autoajuste.deshacer("m")
        self.assertEqual(self.cargar(ts=AHORA + 200), antes)
        self.assertRaises(ValueError, autoajuste.deshacer, "m")

    def test_un_modelo_excluido_no_se_ajusta(self):
        antes, _ = self._en_cola()
        autoajuste.excluir("m")
        self.assertEqual(self.cargar(ts=AHORA + 200), antes)
        self.usar(antes, ts=AHORA + 300)
        self.assertEqual(autoajuste.revisar(ahora=AHORA + 40 * DIA), [])
        self.assertEqual(autoajuste.informe()["excluidos"], ["m"])
        autoajuste.excluir("m", False)
        self.assertEqual(autoajuste.informe()["excluidos"], [])
        self.assertRaises(ValueError, autoajuste.excluir, "no-existe")

    def test_la_app_ve_lo_ajustado_y_puede_gobernarlo(self):
        self._en_cola()
        orden = lambda **d: app_api._despachar_perfil_rendimiento(
            ["perfil-rendimiento", "--json-stdin"], io.StringIO(json.dumps({"version_contrato": app_api.VERSION, **d})))
        with mock.patch.object(app_api_ordenes_servicios, "_leer_json_limitado", lambda f: json.load(f)):
            self.assertEqual(orden(accion="deshacer", modelo="otro")["estado"], "error")
            r = orden(accion="excluir", modelo="m")
            self.assertEqual((r["estado"], r["autoajuste"]["modelos"], r["autoajuste"]["excluidos"]), ("ok", [], ["m"]))
            self.assertEqual(orden(accion="incluir", modelo="m")["autoajuste"]["excluidos"], [])

    def test_el_estado_es_privado(self):
        self._en_cola()
        self.assertEqual(os.stat(autoajuste._ruta()).st_mode & 0o777, 0o600)


class Vigilante(unittest.TestCase):
    """El vigilante recarga con el cambio solo si nadie usa el modelo."""

    @classmethod
    def setUpClass(cls):
        casa = cls.enterClassContext(tempfile.TemporaryDirectory(prefix="gestor-autoajuste-casa-"))
        cargador = SourceFileLoader("modelos_vigilante_autoajuste", f"{LIB}/bin/modelos-vigilante")
        cls.vg = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        with mock.patch.dict(os.environ, {"HOME": casa}):
            cargador.exec_module(cls.vg)

    def _pasada(self, conexiones, quieto, pid=7):
        with mock.patch.multiple(self.vg, conexiones=lambda _p: conexiones, quieto_s=lambda _s: quieto,
                                 launchd=lambda _s: (pid, None), log=lambda _t: None), \
                mock.patch.object(autoajuste, "revisar", list), \
                mock.patch.object(autoajuste, "por_recargar", lambda: ["m", "del-gestor"]), \
                mock.patch.object(self.vg.subprocess, "run") as orden:
            self.vg.vigilar_autoajuste({"m": {"propio": True, "servicio": "ai.prueba.m", "puerto": 1}, "del-gestor": {}})
        return [c.args[0][-1].rsplit("/", 1)[1] for c in orden.call_args_list]

    def test_solo_recarga_el_ocioso(self):
        self.assertEqual(self._pasada(0, 400), ["ai.prueba.m"])
        self.assertEqual(self._pasada(1, 400), [])
        self.assertEqual(self._pasada(None, 400), [])
        self.assertEqual(self._pasada(0, 100), [])
        self.assertEqual(self._pasada(0, 400, pid=None), [])


    def _caida(self, tipo, atendio, ultima):
        with mock.patch.object(self.vg.mc, "log_de", lambda _s: "/registro"), \
                mock.patch.object(convivencia, "ultima", lambda _i: ultima), \
                mock.patch.object(registro_uso, "tipo_de_fallo", lambda _r: tipo), \
                mock.patch.object(registro_uso, "peticiones", lambda _d: [{"modelo": "m"}] if atendio else []), \
                mock.patch.object(registro_uso, "anotar_corte") as apunte:
            self.vg.anotar_caida("m", "ai.prueba.m")
        return apunte.call_args.args

    def test_una_caida_se_apunta_con_su_configuracion_y_su_tipo(self):
        carga = {"desde": AHORA, "configuracion": {"motor": "splash", "parallel_slots": 4}}
        self.assertEqual(self._caida(registro_uso.ARRANQUE_FALLIDO, False, carga),
                         ("m", registro_uso.ARRANQUE_FALLIDO, carga["configuracion"]))
        self.assertEqual(self._caida(registro_uso.ARRANQUE_FALLIDO, True, carga)[1], registro_uso.CAIDA)
        self.assertEqual(self._caida(registro_uso.SIN_MEMORIA, True, carga)[1], registro_uso.SIN_MEMORIA)
        self.assertEqual(self._caida(registro_uso.ARRANQUE_FALLIDO, True, None),
                         ("m", registro_uso.ARRANQUE_FALLIDO, None))


if __name__ == "__main__":
    unittest.main()
