"""Snapshot barato de estado. Pruebas aisladas con GESTOR_PRUEBA y sin red.

El productor se comprueba con dobles inyectados en `estado.estado_menu`, sin `ps`, `lsof` ni HTTP.
Las claves del contrato estable se comparan con un fixture versionado del checkout.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from types import SimpleNamespace
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
CONTROL = Path(__file__).resolve().parent / "fixtures" / "control-estado.json"


def _leer_control():
    with open(CONTROL, encoding="utf-8") as f:
        return json.load(f)


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "gestor_modelos.pruebas.test_app_estado",
                "-v",
            ],
            cwd=LIB,
            capture_output=True,
            text=True,
            env={
                **os.environ,
                **entorno.entorno_aislado("gestor-b1-"),
                "GESTOR_TEST_INTERNO": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            },
        )
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestContratoEstado(unittest.TestCase):
    def test_claves_estables_del_productor_sin_red(self):
        from gestor_modelos import estado

        control = _leer_control()
        tmp = tempfile.mkdtemp(prefix="gestor-b1-vig-", dir=rutas.NVME_PRUEBAS)
        vig = os.path.join(tmp, "vigilante.json")
        with open(vig, "w", encoding="utf-8") as f:
            json.dump({"sueltos": []}, f)
        falso = SimpleNamespace(
            escucha=lambda p: False,
            inicio=lambda pid: 1,
            huella_gib=lambda pid: None,
            wired_gib=lambda: 5.4,
            memoria_usada_gib=lambda: 40.1,
            presion_memoria=lambda: 1,
            ram_total_gib=lambda: 128,
        )
        catalogo = {
            "ejemplo": {
                "propio": False,
                "motor": None,
                "contexto": 32768,
                "vision": True,
            }
        }
        with (
            mock.patch.object(estado, "catalogo", lambda: catalogo),
            mock.patch.object(estado, "instancias", lambda: {}),
            mock.patch.object(estado, "_proc", falso),
            mock.patch.object(estado, "_json_local", lambda *a: None),
            mock.patch.object(estado, "VIGILANTE_JSON", vig),
        ):
            snap = estado.estado_menu()
        self.assertEqual(set(snap), set(control))
        modelo = dict(snap["modelos"][0])
        modelo.pop("puerto", None)
        modelo.pop("puerto_fijo", None)
        modelo.pop("huella_gib", None)   # aditivo: la huella sin los pesos mapeados
        self.assertEqual((modelo.pop("en_reposo"), modelo.pop("al_usar_gib")), (False, None))   # aditivos, y apagado no ocupa nada
        self.assertEqual(
            set(modelo) - {"tok_s"}, set(control["modelos"][0])
        )
        self.assertEqual(snap["sueltos"], [])

    def test_uno_que_solto_sus_pesos_dice_lo_que_ocupara_al_contestar(self):
        """Splash suelta los pesos en reposo: 0,9 GB es verdad, pero al contestar vuelve a pedir lo que se le reservó."""
        from gestor_modelos import convivencia, estado, memoria

        ocupa, trabaja = [0.9], [False]
        falso = SimpleNamespace(
            escucha=lambda p: True, inicio=lambda pid: 7, huella_motor_gib=lambda pid, motor: ocupa[0], version_en_marcha=lambda pid: "1.9.2",
            pesos_mapeados=lambda pid, motor: {}, pids_en_escucha=lambda puertos: {p: 11 for p in puertos}, wired_gib=lambda: 25.0,
            memoria_usada_gib=lambda: 60.0, presion_memoria=lambda: 1, ram_total_gib=lambda: 128)
        chat = {"motor": "splash", "contexto": 524288, "max_memoria": "36G", "pesos_gib": 17.0}
        casos = (("reservó 30 al cargarse", {"gib": 30.0}, 0.9, False, (True, 30.0)), ("no consta su carga", {}, 0.9, False, (True, 36.0)),
                 ("está contestando", {"gib": 30.0}, 19.1, True, (False, 30.0)), ("vuelve a leer sus pesos", {"gib": 30.0}, 3.0, True, (False, 30.0)),
                 ("ocupa más de lo que reservó", {"gib": 30.0}, 31.5, False, (False, 31.5)))
        for nombre, carga, gib, trabajando, esperado in casos:
            ocupa[0], trabaja[0] = gib, trabajando
            with (
                self.subTest(nombre), mock.patch.object(estado, "catalogo", lambda: {"alfa": chat}),
                mock.patch.object(estado, "instancias", lambda: {"omp": (18001, 18002)}), mock.patch.object(estado, "_proc", falso),
                mock.patch.object(memoria.procesos, "ram_total_gib", lambda: 128),
                mock.patch.object(estado, "_json_local", lambda puerto, ruta, *a: {"modelo": "alfa", "en_vuelo": trabaja[0]}),
                mock.patch.object(convivencia, "vivas", lambda carga=carga: {"alfa": {"pid": 11, **carga}}),
            ):
                alfa = estado.estado_menu()["modelos"][0]
            self.assertEqual((alfa["ram_gib"], alfa["en_reposo"], alfa["al_usar_gib"]), (gib, *esperado))

    def test_lo_que_esta_en_marcha_dice_con_que_contexto_arranco_y_desde_cuando(self):
        from gestor_modelos import convivencia, estado

        falso = SimpleNamespace(
            escucha=lambda p: True, inicio=lambda pid: 7, huella_motor_gib=lambda pid, motor: 20.0,
            version_en_marcha=lambda pid: {11: "1.9.1"}[pid], pesos_mapeados=lambda pid, motor: {}, pids_en_escucha=lambda puertos: {p: 11 for p in puertos},
            wired_gib=lambda: 25.0, memoria_usada_gib=lambda: 60.0, presion_memoria=lambda: 1, ram_total_gib=lambda: 128)
        chat = {"motor": "splash", "contexto": 262144, "contexto_max": 1048576}
        carga = {"pid": 11, "desde": 1796000000, "configuracion": {"motor": "splash", "contexto": 524288}}
        with (
            mock.patch.object(estado, "catalogo", lambda: {"alfa": chat, "beta": {**chat, "contexto_max": "?"}}),
            mock.patch.object(estado, "instancias", lambda: {"omp": (18001, 18002)}),
            mock.patch.object(estado, "_proc", falso),
            mock.patch.object(estado, "_json_local", lambda puerto, ruta, *a: {"modelo": "alfa"}),
            # `beta` se apuntó, pero ninguna instancia la sirve: ya no está en marcha.
            mock.patch.object(convivencia, "vivas", lambda: {"alfa": carga, "beta": carga}),
        ):
            alfa, beta = estado.estado_menu()["modelos"]
        self.assertEqual((alfa["activo"], alfa["contexto"], alfa["contexto_cargado"], alfa["cargado_desde"], alfa["version_motor"]),
                         (True, 262144, 524288, 1796000000, "1.9.1"))
        self.assertEqual(alfa["contexto_max"], 1048576)
        self.assertEqual((beta["activo"], beta["contexto_max"], beta["contexto_cargado"], beta["cargado_desde"], beta["version_motor"]),
                         (False, None, None, None, None))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestSnapshotB1(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import app_api

        self.api = app_api
        self.control = _leer_control()
        self.snap = {
            **self.control,
            "modelos": [{**m, "tok_s": 12.5} for m in self.control["modelos"]],
            "sueltos": [{"pid": 123, "ram_gib": 1.2, "orden": "x", "puertos": [8899]}],
        }
        self.ahora = lambda: "2026-11-24T10:00:00+00:00"

    def test_envoltura_exacta_y_fuente_declarada(self):
        r = self.api.estado_app(
            snapshot=lambda: self.snap,
            ahora=self.ahora,
            vigilante_mtime=lambda: 1795000000,
        )
        self.assertEqual(
            set(r),
            {
                "version_contrato",
                "capturado",
                "sueltos_capturado",
                "fuente",
                "wired_gib",
                "memoria_usada_gib",   # aditivo: la del Monitor de Actividad
                "presion",             # aditivo: el nivel del núcleo al contestar
                "endpoints",  # Aditivo: servidores vivos con URL compatible con OpenAI
                "ram_total_gib",
                "modelos",
                "sueltos",
                "otros_programas",   # aditivo: los programas con un modelo dentro que no son modelos de Brida
                "modelos_servicio",   # Aditivo: embeddings y decisión de servicios locales
                "error",
            },
        )
        self.assertIsInstance(r["modelos_servicio"], list)
        self.assertIsNone(r["error"])
        self.assertEqual(r["version_contrato"], 1)
        self.assertEqual(r["capturado"], "2026-11-24T10:00:00+00:00")
        self.assertEqual(r["fuente"], "estado_menu")
        self.assertTrue(r["sueltos_capturado"])
        self.assertEqual(r["modelos"], [{**m, "repo": None} for m in self.snap["modelos"]])
        self.assertEqual(r["sueltos"], self.snap["sueltos"])
        self.assertEqual(r["wired_gib"], self.snap["wired_gib"])

    def test_cada_modelo_dice_de_que_repositorio_salio(self):
        """El Asistente entiende «Qwen4» donde hace falta «autor/modelo»; el que no se sabe va nulo."""
        from gestor_modelos import estado

        catalogo = {"alfa": {"repo": "autor/Alfa-GGUF"}, "beta": {"ruta": "/x/models--autor--Beta/snapshots/1"}, "gamma": {}}
        with mock.patch.object(estado, "catalogo", lambda: catalogo):
            r = self.api.estado_app(snapshot=lambda: {"modelos": [{"id": i} for i in (*catalogo, "suelto")]}, ahora=self.ahora,
                                    vigilante_mtime=lambda: 1795000000)
        self.assertEqual([m["repo"] for m in r["modelos"]], ["autor/Alfa-GGUF", "autor/Beta", None, None])

    def test_sueltos_capturado_viene_del_vigilante_no_de_la_captura(self):
        r = self.api.estado_app(
            snapshot=lambda: self.snap,
            ahora=self.ahora,
            vigilante_mtime=lambda: 1_700_000_000,
        )
        self.assertEqual(r["capturado"], "2026-11-24T10:00:00+00:00")
        self.assertEqual(r["sueltos_capturado"], "2023-11-14T22:13:20+00:00")

    def test_sin_vigilante_la_fresca_no_se_inventa(self):
        r = self.api.estado_app(
            snapshot=lambda: self.snap, ahora=self.ahora, vigilante_mtime=lambda: None
        )
        self.assertIsNone(r["sueltos_capturado"])

    def test_despacha_estado_app_una_sola_llamada(self):
        from gestor_modelos import app_api_frontera

        doble = mock.Mock(return_value={"version_contrato": 1, "error": None})
        with mock.patch.object(app_api_frontera, "estado_app", doble):
            salida = self.api.despachar(["estado-app", "--json"])
        doble.assert_called_once_with()
        self.assertEqual(salida, {"version_contrato": 1, "error": None})

    def test_despacho_b1_no_importa_modulos_de_t10(self):
        real_import = __import__

        def prohibido(name, *a, **k):
            if (
                "estado_sistema" in name
                or name.endswith("motores")
                or ".motores" in name
            ):
                raise AssertionError("el estado cargó módulos ajenos: " + name)
            return real_import(name, *a, **k)

        from gestor_modelos import app_api_frontera

        doble = mock.Mock(return_value={"version_contrato": 1, "error": None})
        with (
            mock.patch.object(app_api_frontera, "estado_app", doble),
            mock.patch("builtins.__import__", side_effect=prohibido),
        ):
            salida = self.api.despachar(["estado-app", "--json"])
        doble.assert_called_once_with()
        self.assertIsNone(salida["error"])

    def test_cambio_de_vigilante_entre_lecturas_invalida_la_fresca(self):
        marcas = iter([1_700_000_000, 1_800_000_000])
        r = self.api.estado_app(
            snapshot=lambda: self.snap,
            ahora=self.ahora,
            vigilante_mtime=lambda: next(marcas),
        )
        self.assertIsNone(r["sueltos_capturado"])


if __name__ == "__main__":
    unittest.main()
