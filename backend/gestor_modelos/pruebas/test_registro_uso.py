# portabilidad: fixture sintético — modelos y rutas inventados dentro de una carpeta temporal
"""El registro de uso guarda con qué configuración se sirvió cada petición, qué memoria había y qué cortes hubo."""
from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import convivencia, procesos, registro_uso  # noqa: E402

CUATRO = {"motor": "llamacpp", "contexto": 8192, "parallel_slots": 4}
DOS = {**CUATRO, "parallel_slots": 2}


class RegistroUso(unittest.TestCase):
    def setUp(self):
        carpeta = self.enterContext(tempfile.TemporaryDirectory(prefix="gestor-uso-"))
        self.cortes = os.path.join(carpeta, "cortes.jsonl")
        self.log = os.path.join(carpeta, "motor.log")
        self.enterContext(mock.patch.object(convivencia, "_ruta", lambda: os.path.join(carpeta, "cargas.json")))
        self.enterContext(mock.patch.object(registro_uso, "_cortes", lambda: self.cortes))
        self.enterContext(mock.patch.object(procesos, "wired_gib", lambda: 41.5))

    def _cargar(self, ident, spec, cambio=None):
        convivencia.apuntar(ident, {"estado": "cabe", "spec": spec, "gib": 10.0, "cambio": cambio, "motivo": None,
                                    "con": [], "fijados": []}, pid=os.getpid())

    def test_la_peticion_lleva_la_configuracion_con_la_que_cargo_el_modelo(self):
        self._cargar("m", {**CUATRO, "pesos": "/p.gguf"})
        self._cargar("otro", DOS)
        self.assertEqual(registro_uso.de_peticion("m"), {"wired_gib": 41.5, "configuracion": CUATRO, "con": ["otro"]})

    def test_una_carga_recortada_para_convivir_lo_dice(self):
        self._cargar("m", DOS, {"campo": "parallel_slots", "antes": "4", "despues": "2"})
        self.assertIs(registro_uso.de_peticion("m")["ajustada"], True)

    def test_sin_carga_apuntada_no_se_inventa_la_configuracion(self):
        self.assertEqual(registro_uso.de_peticion("m"), {"wired_gib": 41.5, "con": []})

    def test_un_corte_repetido_cuenta_una_vez_y_otra_configuracion_es_otro(self):
        anotar = lambda c, t: registro_uso.anotar_corte("m", registro_uso.CARGA_RECHAZADA, c, ahora=t)
        self.assertEqual([anotar(CUATRO, 1000), anotar(CUATRO, 1300), anotar(DOS, 1300), anotar(CUATRO, 1700)],
                         [True, False, True, True])
        self.assertEqual(os.stat(self.cortes).st_mode & 0o777, 0o600)
        entrada = registro_uso.cortes(0)[0]
        self.assertEqual({k: entrada[k] for k in ("ts", "modelo", "tipo", "configuracion", "con", "wired_gib")},
                         {"ts": 1000, "modelo": "m", "tipo": "carga_rechazada", "configuracion": CUATRO, "con": [],
                          "wired_gib": 41.5})

    def test_el_registro_de_cortes_tiene_tope(self):
        with mock.patch.multiple(registro_uso, TOPE=2000, CONSERVA=1000):
            for i in range(40):
                registro_uso.anotar_corte("m", registro_uso.CAIDA, CUATRO, ahora=1000 * i)
        self.assertLess(os.path.getsize(self.cortes), 2300)
        self.assertEqual(registro_uso.cortes(0)[-1]["ts"], 39000)

    def test_el_motivo_sale_solo_del_ultimo_arranque(self):
        Path(self.log).write_text("ggml: failed to allocate buffer\n\n=== ayer · m · llamacpp ===\nunknown flag\n")
        self.assertEqual(registro_uso.tipo_de_fallo(self.log), "arranque_fallido")
        Path(self.log).write_text("[ayer] sirviendo m con x\nok\n[hoy] sirviendo m con x\n[METAL] Insufficient Memory\n")
        self.assertEqual(registro_uso.tipo_de_fallo(self.log), "sin_memoria")
        self.assertEqual(registro_uso.tipo_de_fallo(self.log + ".no"), "arranque_fallido")

    def test_se_agrega_por_modelo_motor_y_configuracion(self):
        def p(c, tps, wired, n=1, **k):
            return {"ts": 1, "modelo": "m", "motor": "mlx", "decode_tok_s": tps, "wired_gib": wired, "ttft_s": 1.0,
                    "simultaneas": n, "con": ["x"], **({"configuracion": c} if c else {}), **k}
        filas = registro_uso.agregados(
            [p(CUATRO, 10, 50, 3), p(CUATRO, 30, 70, 4), p(CUATRO, 20, 60), p(DOS, 40, 30), p(None, 5, 1)],
            [{"ts": 2, "modelo": "m", "tipo": "sin_memoria", "configuracion": CUATRO}] * 2)
        self.assertEqual(len(filas), 3)
        cuatro = next(f for f in filas if f["configuracion"] == CUATRO)
        self.assertEqual({k: cuatro[k] for k in ("motor", "peticiones", "simultaneas_max", "decode_tok_s_p50",
                                                 "wired_pico_gib", "con", "cortes")},
                         {"motor": "llamacpp", "peticiones": 3, "simultaneas_max": 4, "decode_tok_s_p50": 20,
                          "wired_pico_gib": 70, "con": ["x"], "cortes": {"sin_memoria": 2}})
        self.assertEqual([f["motor"] for f in filas if f["configuracion"] is None], ["mlx"])

    def test_no_guarda_contenido(self):
        self._cargar("m", {**CUATRO, "extra_args": ["--system-prompt", "secreto"], "nombre": "secreto"})
        registro_uso.anotar_corte("m", registro_uso.CAIDA, registro_uso.de_peticion("m")["configuracion"])
        self.assertNotIn("secreto", Path(self.cortes).read_text() + json.dumps(registro_uso.de_peticion("m")))


if __name__ == "__main__":
    unittest.main()
