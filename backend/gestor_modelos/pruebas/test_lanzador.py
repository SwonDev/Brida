"""El perfil de rendimiento activo llega al comando real de mcode-servidor, y su ausencia no lo tumba.

Dobles: el módulo de perfiles con su API pública (activo, PREDETERMINADO, CAMPOS_PLAN y plan_modelo),
inyectado; la ausencia del módulo se simula con sys.modules. Las funciones y `comando_backend` se extraen de
mcode-servidor con AST y se ejecutan en un espacio propio. No se carga ningún modelo ni se lee el estado real.
Las pruebas miran los argumentos efectivos del comando (argv), no solo la spec intermedia.
"""

from __future__ import annotations

import ast
import importlib
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

LIB = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(LIB))
from gestor_modelos import memoria, perfil_rendimiento  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

MENSAJES: list[str] = []
FUNCIONES_PERFIL = ("spec_de_motor", "_contexto_llamacpp", "aplicar_plan_rendimiento",
                    "spec_con_perfil_rendimiento", "perfil_rendimiento_en_arranque")
ESPACIO: dict = {"importlib": importlib, "log": MENSAJES.append, "os": os, "H": os.path.expanduser("~"),
                 "_contexto": mock.Mock(PUERTO_BACKEND=8000), "_RAM_GIB": 128.0, "registro_motores": None}


def _cargar(nodos_de: str | None, nombres: tuple[str, ...], espacio: dict) -> dict:
    """Compila en `espacio` las funciones `nombres` de nivel de módulo, o de la clase `nodos_de`."""
    nodos = [entorno.nodo_servidor(nombre, metodo=bool(nodos_de)) for nombre in nombres]
    exec(compile(ast.Module(body=nodos, type_ignores=[]), "mcode-servidor", "exec"), espacio)   # noqa: S102
    return espacio


_cargar(None, FUNCIONES_PERFIL, ESPACIO)
spec_de_motor = ESPACIO["spec_de_motor"]
perfil_rendimiento_en_arranque = ESPACIO["perfil_rendimiento_en_arranque"]


class Perfiles:
    """Doble de perfil_rendimiento: perfil activo fijo y un plan fijo, con registro de cada llamada."""

    PREDETERMINADO = "equilibrado"
    CAMPOS_PLAN = perfil_rendimiento.CAMPOS_PLAN
    valores_fijados = staticmethod(perfil_rendimiento.valores_fijados)

    def __init__(self, perfil: str, plan: dict | None = None) -> None:
        self._perfil = perfil
        self._plan = plan
        self.llamadas: list[dict] = []

    def activo(self) -> str:
        return self._perfil

    def plan_modelo(self, ident, spec, perfil, *, ram_gib, fijados, medida=None, kv_declarado=None) -> dict:
        self.llamadas.append({"spec": spec, "perfil": perfil, "ram_gib": ram_gib,
                             "fijados": set(fijados), "kv_declarado": kv_declarado})
        return dict(self._plan)


MODELO = {
    "id": "alfa", "nombre": "Alfa", "motor": "mlx-serve", "motor_elegido": "mlx-serve",
    "contexto": 32768, "parallel_slots": 1, "contexto_max": 131072,
    "motores": {
        "mlx-serve": {"motor": "mlx-serve", "binario": "/bin/mlx-serve", "ruta": "/modelos/alfa-mlx",
                      "vision": False},
        "llamacpp": {"motor": "llamacpp", "binario": "/bin/llama-server", "pesos": "/modelos/alfa.gguf",
                     "n_gpu_layers": 99},
    },
}


class _Gestor:
    catalogo = {"alfa": MODELO}

    def _spec_con_perfil(self, ident, spec):
        return spec


def _plan(motor="llamacpp", contexto=32768, slots=1, fijado=()):
    return {"sin_dato": False, "contexto": contexto, "slots": slots, "motor": motor, "fijado": list(fijado)}


def _comando(*, perfil="maximo", plan=None, overrides=None, motor="llamacpp", spec_extra=None):
    """argv que produce `comando_backend` de mcode-servidor con el perfil y los overrides dados."""
    perfiles = Perfiles(perfil, plan or _plan())
    en_arranque = lambda ident, spec, cat: perfil_rendimiento_en_arranque(  # noqa: E731
        ident, spec, cat, perfiles=perfiles, overrides=overrides or {}, ram_gib=128.0)
    espacio = _cargar("Gestor", ("comando_backend",), dict(ESPACIO, perfil_rendimiento_en_arranque=en_arranque))
    metodo = espacio["comando_backend"]
    spec = {**spec_de_motor(MODELO, motor), **(spec_extra or {})}
    return metodo(_Gestor(), "alfa", spec, 8800), perfiles


def _valor(argv: list[str], flag: str) -> str | None:
    return argv[argv.index(flag) + 1] if flag in argv else None


class ComandoLlamacpp(unittest.TestCase):
    def setUp(self):
        MENSAJES.clear()

    def test_equilibrado_no_cambia_el_comando(self):
        argv, perfiles = _comando(perfil="equilibrado", spec_extra={"parallel_slots": 4, "contexto": 32768})
        self.assertEqual(_valor(argv, "-c"), "32768")
        self.assertEqual(_valor(argv, "-np"), "4")
        self.assertEqual(perfiles.llamadas, [])

    def test_perfil_aplicado_reparte_c_entre_slots(self):
        # El plan da 32768 por petición con 4 slots: llama.cpp necesita -c 131072 para que cada slot tenga 32768.
        argv, _ = _comando(plan=_plan(contexto=32768, slots=4), motor="llamacpp")
        self.assertEqual(_valor(argv, "-c"), "131072")
        self.assertEqual(_valor(argv, "-np"), "4")

    def test_override_de_contexto_gana_al_plan_y_llega_al_comando(self):
        argv, perfiles = _comando(plan=_plan(contexto=131072, slots=4), overrides={"alfa": {"contexto": 8192}})
        self.assertEqual(_valor(argv, "-c"), str(8192 * 4))
        self.assertEqual(perfiles.llamadas[0]["spec"]["contexto"], 8192)   # el plan ve el valor fijado
        self.assertEqual(perfiles.llamadas[0]["fijados"], {"contexto"})

    def test_override_de_slots_gana_al_plan(self):
        argv, _ = _comando(plan=_plan(contexto=32768, slots=4), overrides={"alfa": {"parallel_slots": 2}})
        self.assertEqual(_valor(argv, "-np"), "2")
        self.assertEqual(_valor(argv, "-c"), str(32768 * 2))

    def test_override_manual_f16_elimina_cache_cuantizada_heredada(self):
        plan = {**_plan(), "kv_tipo": "q8_0"}
        argv, _ = _comando(plan=plan, overrides={"alfa": {"cache_type_k": "f16"}},
                           spec_extra={"cache_type_k": "q8_0", "cache_type_v": "q4_0"})
        self.assertNotIn("--cache-type-k", argv)
        self.assertNotIn("--cache-type-v", argv)


class TopeDelPlan(unittest.TestCase):
    def test_se_arranca_con_el_mismo_tope_que_ensena_el_plan(self):
        for motor, campo, valor, gib in (("splash", "max_memoria", "100G", 100.0), ("omlx", "guardia_gb", 96, 96.0)):
            spec = {"motor": motor, "motor_elegido": motor, "contexto": 65536, "parallel_slots": 1, "pesos_gib": 20,
                    "kv_kib_por_token": 32, campo: valor, "motores": {motor: {"motor": motor, campo: valor}}}
            for perfil in ("economico", "equilibrado", "maximo"):
                for propio in ({}, {campo: valor}, {"motores": {motor: {campo: valor}}}):
                    plan = perfil_rendimiento.plan_modelo("alfa", spec, perfil, ram_gib=96.0, medida=lambda *_: None,
                                                          fijados=set(perfil_rendimiento.valores_fijados(propio)))
                    with (self.subTest(motor=motor, perfil=perfil, propio=propio),
                          mock.patch.object(perfil_rendimiento, "activo", lambda: perfil)):
                        arranca = perfil_rendimiento_en_arranque("alfa", dict(spec), spec, perfiles=perfil_rendimiento,
                                                                 overrides={"alfa": propio}, ram_gib=96.0)
                        tope = memoria.tope_propio_gib(arranca, 96.0)
                        self.assertEqual(tope, plan["tope_gib"])
                        self.assertEqual(tope == gib, bool(propio) or perfil == "equilibrado")


class CambioDeMotor(unittest.TestCase):
    def setUp(self):
        MENSAJES.clear()

    def _sin_restos_de_mlx(self, argv):
        self.assertEqual(argv[0], "/bin/llama-server")
        self.assertIn("/modelos/alfa.gguf", argv)
        self.assertNotIn("/modelos/alfa-mlx", argv)
        self.assertNotIn("--serve", argv)
        self.assertNotIn("--max-concurrent", argv)

    def test_plan_que_cambia_el_motor_reconstruye_binario_y_pesos(self):
        argv, _ = _comando(plan=_plan(motor="llamacpp"), motor="mlx-serve")
        self._sin_restos_de_mlx(argv)

    def test_override_del_motor_gana_al_plan_y_reconstruye_el_comando(self):
        argv, _ = _comando(plan=_plan(motor="mlx-serve"), overrides={"alfa": {"motor_elegido": "llamacpp"}},
                           motor="mlx-serve")
        self._sin_restos_de_mlx(argv)

    def test_spec_de_motor_descarta_los_campos_del_anterior(self):
        spec = spec_de_motor(MODELO, "llamacpp")
        self.assertNotIn("ruta", spec)
        self.assertEqual(spec["binario"], "/bin/llama-server")
        self.assertEqual(spec["motor_elegido"], "llamacpp")

    def test_motor_fijado_inexistente_no_aplica_el_perfil_y_avisa(self):
        argv, _ = _comando(plan=_plan(motor="llamacpp"), overrides={"alfa": {"motor_elegido": "inexistente"}},
                           motor="mlx-serve")
        self.assertEqual(argv[0], "/bin/mlx-serve")
        self.assertTrue(any("no está en el catálogo" in m for m in MENSAJES), MENSAJES)


class ConcurrenciaMlxServe(unittest.TestCase):
    def setUp(self):
        MENSAJES.clear()

    def test_plan_con_varios_slots_se_traduce_a_max_concurrent(self):
        argv, _ = _comando(plan=_plan(motor="mlx-serve", slots=4), motor="mlx-serve")
        self.assertEqual(_valor(argv, "--max-concurrent"), "4")

    def test_equilibrado_no_añade_concurrencia_a_mlx_serve(self):
        argv, _ = _comando(perfil="equilibrado", motor="mlx-serve", spec_extra={"parallel_slots": 4})
        self.assertNotIn("--max-concurrent", argv)


class PerfilOpcionalEnArranque(unittest.TestCase):
    def setUp(self):
        MENSAJES.clear()

    def test_modulo_ausente_arranca_sin_perfil_y_avisa(self):
        # Un None en sys.modules hace que importlib falle como si el módulo no existiera.
        with mock.patch.dict(sys.modules, {"gestor_modelos.perfil_rendimiento": None}):
            arranque = perfil_rendimiento_en_arranque("alfa", MODELO, MODELO, overrides={}, ram_gib=128.0)
        self.assertIs(arranque, MODELO)
        self.assertEqual(len(MENSAJES), 1)
        self.assertIn("perfil de rendimiento no aplicado a alfa", MENSAJES[0])
        self.assertIn("arranca sin perfil", MENSAJES[0])

    def test_fallo_del_perfil_arranca_sin_perfil_y_avisa(self):
        class Roto(Perfiles):
            def activo(self):
                raise RuntimeError("estado corrupto")

        arranque = perfil_rendimiento_en_arranque("alfa", MODELO, MODELO, perfiles=Roto("maximo"), overrides={},
                                                  ram_gib=128.0)
        self.assertIs(arranque, MODELO)
        self.assertIn("RuntimeError: estado corrupto", MENSAJES[0])

    def test_arranque_sin_perfil_produce_el_comando_de_siempre(self):
        with mock.patch.dict(sys.modules, {"gestor_modelos.perfil_rendimiento": None}):
            espacio = _cargar("Gestor", ("comando_backend",), dict(ESPACIO))
            argv = espacio["comando_backend"](_Gestor(), "alfa", spec_de_motor(MODELO, "llamacpp"), 8800)
        self.assertEqual(_valor(argv, "-c"), "32768")
        self.assertEqual(argv[0], "/bin/llama-server")


if __name__ == "__main__":
    unittest.main()
