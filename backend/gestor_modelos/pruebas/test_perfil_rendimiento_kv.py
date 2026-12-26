"""La cuantización de la caché KV en los perfiles de rendimiento.

Todo corre con el estado en un directorio temporal (`perfil_rendimiento.RUTA`) y con medidas inyectadas:
no lee ni escribe el estado real ni `medidas.jsonl`. `aplicar_plan_rendimiento` y `comando_backend` de
mcode-servidor se extraen con AST y se ejecutan en un espacio propio, como test_lanzador.py.
No arranca ningún modelo ni lee el catálogo real.
"""
from __future__ import annotations

import ast
import os
import unittest
from types import SimpleNamespace

from gestor_modelos import memoria, perfil_rendimiento as pr
from gestor_modelos.pruebas import entorno


def sin_medidas(_ident, _motor):
    return None


class PlanKv(unittest.TestCase):
    """El tipo de KV y la memoria prevista del plan, por perfil y por motor."""

    SPEC = {
        "nombre": "Alfa", "pesos_gib": 4.0, "kv_kib_por_token": 32.0,
        "contexto": 65536, "contexto_max": 262144,
        "motor": "llamacpp", "parallel_slots": 1,
        "motores": {"llamacpp": {"motor": "llamacpp"}, "omlx": {"motor": "omlx"}},
    }

    def informe_modelo(self, spec, perfil, ram_gib, overrides=None, medida=sin_medidas, catalogo=None):
        inf = pr.informe(ram_gib=ram_gib, catalogo=catalogo or {"alfa": spec},
                         overrides=overrides or {}, medida=medida)
        return next(m for p in inf["perfiles"] if p["id"] == perfil for m in p["modelos"]), inf

    def test_economico_usa_q4_0_maximo_q8_0_equilibrado_f16(self):
        for perfil, esperado in (("economico", "q4_0"), ("maximo", "q8_0"), ("equilibrado", "f16")):
            m, _ = self.informe_modelo(self.SPEC, perfil, 64)
            self.assertEqual(m["kv_tipo"], esperado, perfil)
            self.assertEqual(m["kv_soportado"], True, perfil)

    def test_equilibrado_no_cambia_la_memoria_actual(self):
        m, _ = self.informe_modelo(self.SPEC, "equilibrado", 64)
        self.assertEqual(m["memoria_gib"], m["memoria_actual_gib"])

    def test_motor_sin_soporte_usa_f16(self):
        spec = {**self.SPEC, "motor": "omlx", "motores": {"omlx": {"motor": "omlx"}}}
        for perfil in ("economico", "maximo"):
            m, _ = self.informe_modelo(spec, perfil, 64)
            self.assertEqual(m["kv_tipo"], "f16", perfil)
            self.assertFalse(m["kv_soportado"], perfil)

    def test_motor_elegido_por_medida_cambia_el_tipo_de_kv(self):
        # Con medida que premia omlx, el plan elige omlx → f16 (omlx no cuantiza KV).
        medidas = {("alfa", "omlx"): 100.0, ("alfa", "llamacpp"): 10.0}
        m, _ = self.informe_modelo(self.SPEC, "maximo", 64,
                                  medida=lambda i, m: medidas.get((i, m)))
        self.assertEqual((m["motor"], m["kv_tipo"], m["kv_soportado"]), ("omlx", "f16", False))
        # Y si el motor gana es uno que sí admite KV, el tipo del perfil aplica.
        medidas = {("alfa", "omlx"): 10.0, ("alfa", "llamacpp"): 100.0}
        m, _ = self.informe_modelo(self.SPEC, "maximo", 64,
                                  medida=lambda i, m: medidas.get((i, m)))
        self.assertEqual((m["motor"], m["kv_tipo"], m["kv_soportado"]), ("llamacpp", "q8_0", True))

    def test_pin_manual_gana_al_perfil_y_a_la_declaracion_del_catalogo(self):
        spec = {**self.SPEC, "cache_type_k": "q8_0", "kv_kib_por_token": 34}
        overrides = {"alfa": {"cache_type_k": "q4_0"}}
        for perfil in ("economico", "maximo", "equilibrado"):
            m, _ = self.informe_modelo(spec, perfil, 128, overrides=overrides)
            self.assertEqual(m["kv_tipo"], "q4_0", perfil)
            self.assertIn("cache_type_k", m["fijado"], perfil)

    def test_declaracion_del_catalogo_gana_al_perfil_y_la_memoria_la_refleja(self):
        # El catálogo fija q8_0 (ternary-bonsai): el plan lo conserva aunque el perfil pida otro tipo,
        # y reescala el KV a f16 (34/0,5 = 68) para aplicar el tipo correcto.
        spec = {**self.SPEC, "cache_type_k": "q8_0", "kv_kib_por_token": 34}
        for perfil in ("economico", "maximo"):
            m, _ = self.informe_modelo(spec, perfil, 128)
            self.assertEqual(m["kv_tipo"], "q8_0", perfil)
        m, _ = self.informe_modelo(spec, "maximo", 128)
        base = memoria.estimado(spec)["base_gib"]              # pesos + andamiaje
        contexto = spec["contexto"]                            # sin medida, el plan arranca del actual
        self.assertEqual(m["memoria_actual_gib"], round(base + 34 * contexto * 1 / (1024 * 1024), 2))

    def test_memoria_refleja_el_tipo_del_perfil(self):
        # Mantiene contexto y concurrencia iguales: la comparación aísla el factor de KV.
        overrides = {"alfa": {"contexto": self.SPEC["contexto"],
                              "parallel_slots": self.SPEC["parallel_slots"]}}
        eco, _ = self.informe_modelo(self.SPEC, "economico", 64, overrides=overrides)
        maximo, _ = self.informe_modelo(self.SPEC, "maximo", 64, overrides=overrides)
        equil, _ = self.informe_modelo(self.SPEC, "equilibrado", 64, overrides=overrides)
        self.assertLess(eco["memoria_gib"], maximo["memoria_gib"])         # q4_0 < q8_0
        self.assertLess(maximo["memoria_gib"], equil["memoria_gib"])       # q8_0 < f16
        self.assertTrue(equilibrio_ok(equil))

    def test_contexto_maximo_aumenta_con_q8_0_frente_a_f16(self):
        # Spec con nativo amplio: con q8_0, la mitad de KV por token, caben el doble de tokens que con f16.
        spec = {"nombre": "Largo", "pesos_gib": 18.8, "kv_kib_por_token": 192.0,
                "contexto": 8192, "contexto_max": 1048576, "motor": "llamacpp",
                "parallel_slots": 1}
        m, _ = self.informe_modelo(spec, "maximo", 128)
        presupuesto = memoria.presupuesto_gib(128, "maximo")
        base = 18.8 + 1.5 + 0.05 * 18.8
        libre = presupuesto - base
        contexto_f16 = int(libre * 1048576 / 192.0) // 1024 * 1024
        self.assertAlmostEqual(m["contexto"], 2 * contexto_f16, delta=1024)
        self.assertLess(contexto_f16, 1048576)

    def test_sin_dato_no_inventa_tipos(self):
        spec = {"motor": "llamacpp"}
        m, _ = self.informe_modelo(spec, "maximo", 64)
        self.assertTrue(m["sin_dato"])
        self.assertIsNone(m["memoria_gib"])
        self.assertIsNone(m["cabe"])


def equilibrio_ok(equilibrado):
    # Equilibrado es de siempre: mismos contexto/slots que actuales y memoria = memoria del catálogo.
    return (equilibrado["contexto"] == equilibrado["contexto_actual"]
            and equilibrado["slots"] == equilibrado["slots_actual"]
            and equilibrado["memoria_gib"] == equilibrado["memoria_actual_gib"])


class AplicarPlanRendimiento(unittest.TestCase):
    """El lanzador aplica el tipo de caché KV del plan, y lo fijado a mano gana."""

    def setUp(self):
        nodos = [entorno.nodo_servidor(nombre) for nombre in ("spec_de_motor", "aplicar_plan_rendimiento")]
        espacio = {"os": os, "importlib": __import__("importlib"),
                   "log": lambda *a: None, "H": os.path.expanduser("~"),
                   "_contexto": SimpleNamespace(PUERTO_BACKEND=8000)}
        exec(compile(ast.Module(body=nodos, type_ignores=[]), "mcode-servidor", "exec"), espacio)   # noqa: S102
        self.aplicar = espacio["aplicar_plan_rendimiento"]

    def test_aplica_kv_y_cache_type_v_symmetry_and_manual_override(self):
        spec = {"motor": "llamacpp", "motor_elegido": "llamacpp", "contexto": 32768, "parallel_slots": 1}
        plan = {"sin_dato": False, "contexto": 262144, "slots": 1, "motor": "llamacpp",
                "kv_tipo": "q8_0", "kv_soportado": True}
        resultado = self.aplicar(spec, plan, {})
        self.assertEqual((resultado["cache_type_k"], resultado["cache_type_v"]), ("q8_0", "q8_0"))
        self.assertEqual(resultado["contexto"], 262144)
        # lo fijado a mano gana
        resultado = self.aplicar(spec, plan, {"cache_type_k": "q4_0"})
        self.assertEqual((resultado["cache_type_k"], resultado["cache_type_v"]), ("q4_0", "q4_0"))
        # f16 manual no fija ningún tipo (defecto del motor)
        resultado = self.aplicar(spec, plan, {"cache_type_k": "f16"})
        self.assertNotIn("cache_type_k", resultado)
        self.assertNotIn("cache_type_v", resultado)

    def test_sin_dato_no_aplica_kv(self):
        spec = {"motor": "llamacpp", "contexto": 32768}
        resultado = self.aplicar(spec, {"sin_dato": True}, {})
        self.assertIs(resultado, spec)

    def test_plan_sin_tipo_no_fija_nada(self):
        spec = {"motor": "llamacpp", "contexto": 32768}
        resultado = self.aplicar(spec, {"sin_dato": False, "contexto": 32768, "slots": 1,
                                        "motor": "llamacpp", "kv_tipo": "f16"}, {})
        self.assertNotIn("cache_type_k", resultado)


class ComandoMlxServeKv(unittest.TestCase):
    """mlx-serve: el flag `--kv-quant` refleja el tipo de KV del spec."""

    def setUp(self):
        nodo = entorno.nodo_servidor("comando_backend", metodo=True)
        espacio = {"importlib": __import__("importlib"), "os": os,
                   "H": os.path.expanduser("~"),
                   "_contexto": SimpleNamespace(PUERTO_BACKEND=8000),
                   "log": lambda *a: None, "modalidades": None, "registro_motores": None,
                   "perfil_rendimiento_en_arranque": lambda ident, spec, cat: spec}
        exec(compile(ast.Module(body=[nodo], type_ignores=[]), "mcode-servidor", "exec"), espacio)  # noqa: S102
        self.metodo = espacio["comando_backend"]

    def _argv(self, spec):
        class G:
            catalogo = {"alfa": {}}

            def _spec_con_perfil(self, ident, spec):
                return spec

        return self.metodo(G(), "alfa", spec, 8800)

    def test_mlx_serve_traduce_cache_type_k_a_kv_quant(self):
        base = {"motor": "mlx-serve", "motor_elegido": "mlx-serve", "id": "alfa",
                "binario": "/bin/mlx-serve", "ruta": "/modelos/alfa", "contexto": 32768,
                "parallel_slots": 1, "perfil_aplicado": True, "vision": False}
        for cache_type_k, esperado in (("q8_0", "8"), ("q4_0", "4"), (None, None)):
            spec = dict(base, cache_type_k=cache_type_k) if cache_type_k else dict(base)
            argv = self._argv(spec)
            if esperado is None:
                self.assertNotIn("--kv-quant", argv)
            else:
                idx = argv.index("--kv-quant")
                self.assertEqual(argv[idx + 1], esperado)
        spec_f16 = dict(base, cache_type_k="f16")
        argv = self._argv(spec_f16)
        self.assertNotIn("--kv-quant", argv)


if __name__ == "__main__":
    unittest.main()
