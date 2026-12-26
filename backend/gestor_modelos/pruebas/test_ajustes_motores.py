"""Ajustes por motor, versiones conmutables, autoarranque y registro por instancia.

La instancia `simulado` usa el motor de prueba real (`mcode-servidor --motor-simulado`), que
publica en `/health` la versión y los topes con los que arrancó. Las instancias reales solo ven
dobles de launchd, del plist y de la salud: ninguna prueba arranca, para ni toca un servicio del
usuario. Todo el estado va al sandbox de `GESTOR_PRUEBA`.
"""

from __future__ import annotations

import json
import os
import runpy
import signal
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import ajustes_motores as ajustes
from gestor_modelos import memoria, puertos_prueba, rutas, servidor_motor_control as smc
from gestor_modelos.pruebas import _parches_motores as parches_motores


def _binario_servidor() -> Path | None:
    candidatos = [
        os.environ.get("GESTOR_SERVIDOR_SIMULADO_BIN"),
        str(Path(smc.__file__).resolve().parents[2] / "bin" / "mcode-servidor"),
    ]
    for crudo in candidatos:
        if not crudo:
            continue
        ruta = Path(crudo)
        if ruta.is_file() and os.access(ruta, os.X_OK):
            return ruta
    return None


def _puerto_libre() -> int | None:
    import socket

    for puerto in reversed(puertos_prueba.rango()):
        with socket.socket() as s:
            if s.connect_ex(("127.0.0.1", puerto)) != 0:
                return puerto
    return None


def _stdin(texto: str):
    class _S:
        def read(self) -> str:
            return texto

    return _S()


def _limpiar_estado() -> None:
    for ruta in (
        ajustes.ruta_estado(),
        ajustes.ruta_estado() + ".lock",
        ajustes.ruta_log("simulado") or "",
    ):
        if not ruta:
            continue
        try:
            os.unlink(ruta)
        except OSError:
            pass


def _orden(
    instancia: str, valores: dict | None = None, auto: dict | None = None, aplicar=None
) -> str:
    datos = {"version_contrato": 1, "instancia": instancia}
    if valores is not None:
        datos["ajustes"] = valores
    if auto is not None:
        datos["auto"] = auto
    if aplicar is not None:
        datos["aplicar"] = aplicar
    return json.dumps(datos)


class AjustesPersistentes(unittest.TestCase):
    def setUp(self):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            self.skipTest("el estado de ajustes necesita GESTOR_PRUEBA")
        _limpiar_estado()

    def test_predeterminados_y_persistencia_entre_lecturas(self):
        base = puertos_prueba.rango().start
        alterno = base + 1
        limites = ajustes.limites(simulada=True, motor=None, puerto_actual=base)
        inicial = ajustes.ajustes_de("simulado", puerto_actual=base, limites_motor=limites)
        self.assertEqual(inicial["contexto"], 0)
        self.assertEqual(inicial["paralelismo"], 1)
        self.assertEqual(inicial["ttl_s"], 300)
        self.assertEqual(inicial["mtplx_s_mode"], "off")
        # MOTOR-RAPID: las dos banderas del motor rapid-mlx arrancan desactivadas y nunca se activan solas.
        self.assertIs(inicial["razonamiento_profundo"], False)
        self.assertIs(inicial["ssd_offload"], False)
        guardado = ajustes.guardar_ajustes(
            "simulado",
            {"contexto": 32768, "paralelismo": 3, "ttl_s": 900, "puerto": alterno},
            limites_motor=limites,
            puerto_actual=base,
        )
        self.assertEqual(guardado["contexto"], 32768)
        # Una lectura nueva (como tras reiniciar la app) ve exactamente lo guardado.
        otra = ajustes.ajustes_de("simulado", puerto_actual=base, limites_motor=limites)
        self.assertEqual(
            otra, {"contexto": 32768, "paralelismo": 3, "puerto": alterno, "ttl_s": 900,
                   "razonamiento_profundo": False, "ssd_offload": False, "mtplx_s_mode": "off"}
        )
        self.assertTrue(os.path.isfile(ajustes.ruta_estado()))

    def test_validacion_devuelve_texto_accionable(self):
        base = puertos_prueba.rango().start
        limites = ajustes.limites(simulada=True, motor=None, puerto_actual=base)
        with self.assertRaises(ajustes.AjustesInvalidos) as contexto:
            ajustes.normalizar(
                {"contexto": limites["contexto_max"] + 1},
                limites_motor=limites,
                puerto_actual=base,
            )
        self.assertIn("contexto", str(contexto.exception))
        with self.assertRaises(ajustes.AjustesInvalidos):
            ajustes.normalizar({"paralelismo": 99}, limites_motor=limites, puerto_actual=base)
        with self.assertRaises(ajustes.AjustesInvalidos):
            ajustes.normalizar({"ttl_s": 1}, limites_motor=limites, puerto_actual=base)
        with self.assertRaises(ajustes.AjustesInvalidos):
            ajustes.normalizar({"puerto": 80}, limites_motor=limites, puerto_actual=base)
        with self.assertRaises(ajustes.AjustesInvalidos) as desconocido:
            ajustes.normalizar({"magia": 1}, limites_motor=limites, puerto_actual=base)
        self.assertIn("desconocido", str(desconocido.exception))

    def test_ajustes_efectivos_sin_guardar_no_cambia_el_motor(self):
        self.assertEqual(
            ajustes.ajustes_efectivos("mcode"),
            {},
            "sin ajustes, mcode-servidor no cambia nada",
        )

    def test_version_simulada_conmutable_y_persistente(self):
        with mock.patch.dict(os.environ, {"GESTOR_SIMULADO_VERSIONES": "1.7.2,1.8.0"}):
            info = ajustes.versiones("simulado", simulada=True, motor=None)
            self.assertEqual([v["id"] for v in info["versiones"]], ["1.7.2", "1.8.0"])
            self.assertTrue(info["conmutable"])
            ajustes.conmutar("simulado", "1.7.2", simulada=True, motor=None)
            tras = ajustes.versiones("simulado", simulada=True, motor=None)
            self.assertEqual(tras["version_activa"], "1.7.2")
            self.assertTrue(
                next(v for v in tras["versiones"] if v["id"] == "1.7.2")["activa"]
            )

    def test_conmutar_una_version_no_instalada_se_rechaza(self):
        with mock.patch.dict(os.environ, {"GESTOR_SIMULADO_VERSIONES": "1.7.2,1.8.0"}):
            with self.assertRaises(ajustes.AjustesInvalidos):
                ajustes.conmutar("simulado", "9.9.9", simulada=True, motor=None)


class SimuladoConAjustesReales(unittest.TestCase):
    """Arranca el motor de prueba y comprueba que los ajustes llegan al proceso y al registro."""

    @classmethod
    def setUpClass(cls):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            raise unittest.SkipTest("el motor simulado solo existe con GESTOR_PRUEBA")
        cls.binario = _binario_servidor()
        if cls.binario is None:
            raise unittest.SkipTest(
                "no hay mcode-servidor ejecutable junto a la lib bajo prueba"
            )

    def setUp(self):
        self.puerto = _puerto_libre()
        if self.puerto is None:
            self.skipTest("no hay puerto de prueba libre")
        _limpiar_estado()
        self._previo = {
            k: os.environ.get(k)
            for k in (
                "GESTOR_SIMULADO_PUERTO",
                "GESTOR_SERVIDOR_SIMULADO_BIN",
                "GESTOR_SIMULADO_VERSIONES",
                "GESTOR_SIMULADO_EN_VUELO",
            )
        }
        os.environ["GESTOR_SIMULADO_PUERTO"] = str(self.puerto)
        os.environ["GESTOR_SERVIDOR_SIMULADO_BIN"] = str(self.binario)
        os.environ["GESTOR_SIMULADO_VERSIONES"] = "1.7.2,1.8.0"
        os.environ.pop("GESTOR_SIMULADO_EN_VUELO", None)
        ajustes.guardar_ajustes(
            "simulado",
            {"contexto": 16384, "paralelismo": 2, "ttl_s": 600, "puerto": self.puerto},
            limites_motor=ajustes.limites(
                simulada=True, motor=None, puerto_actual=self.puerto
            ),
            puerto_actual=self.puerto,
        )

    def tearDown(self):
        smc._parar_simulado()
        for _ in range(40):
            if smc._salud(self.puerto) is None:
                break
            time.sleep(0.25)
        for clave, valor in self._previo.items():
            if valor is None:
                os.environ.pop(clave, None)
            else:
                os.environ[clave] = valor

    def _arrancar(self):
        preparacion = smc.despachar(
            ["servidor-motor", "preparar", "arrancar", "simulado", "--json"]
        )
        self.assertIsNone(preparacion["error"], preparacion)
        salida = smc.despachar(
            ["servidor-motor", "confirmar", "--json-stdin"],
            _stdin(
                json.dumps(
                    {
                        "version_contrato": 1,
                        "accion": "arrancar",
                        "instancia": "simulado",
                        "huella": preparacion["preparacion"]["huella"],
                        "forzar": False,
                    }
                )
            ),
        )
        self.assertIsNone(salida["error"], salida)
        return salida

    def test_arrancar_aplica_contexto_paralelismo_ttl_y_version(self):
        self._arrancar()
        salud = smc._salud(self.puerto)
        self.assertEqual(salud["contexto"], 16384)
        self.assertEqual(salud["paralelismo"], 2)
        self.assertEqual(salud["ttl_s"], 600)
        self.assertEqual(salud["version"], "1.8.0")
        ficha = smc.despachar(["servidor-motor", "ficha", "simulado", "--json"])
        self.assertIsNone(ficha["error"], ficha)
        self.assertTrue(ficha["ficha"]["activa"])
        self.assertEqual(ficha["ficha"]["efectivo"]["contexto"], 16384)
        self.assertTrue(
            any(
                "ajustes guardados" in linea
                for linea in smc.despachar(
                    ["servidor-motor", "logs", "simulado", "--lineas", "50", "--json"]
                )["lineas"]
            )
        )

    def test_conmutar_version_reinicia_y_el_proceso_sirve_la_nueva(self):
        self._arrancar()
        prep = smc.despachar(
            ["servidor-motor", "conmutar", "simulado", "1.7.2", "--json"]
        )
        self.assertIsNone(prep["error"], prep)
        salida = smc.despachar(
            ["servidor-motor", "conmutar-confirmar", "--json-stdin"],
            _stdin(
                json.dumps(
                    {
                        "version_contrato": 1,
                        "instancia": "simulado",
                        "destino": "1.7.2",
                        "huella": prep["preparacion"]["huella"],
                        "forzar": False,
                    }
                )
            ),
        )
        self.assertIsNone(salida["error"], salida)
        self.assertTrue(salida["resultado"]["cambio"])
        self.assertTrue(salida["resultado"]["reiniciado"])
        self.assertEqual(smc._salud(self.puerto)["version"], "1.7.2")
        # Y sobrevive a una lectura nueva del estado (la app reabierta).
        self.assertEqual(
            ajustes.versiones("simulado", simulada=True, motor=None)["version_activa"],
            "1.7.2",
        )

    def test_huella_caducada_no_cambia_la_version(self):
        self._arrancar()
        salida = smc.despachar(
            ["servidor-motor", "conmutar-confirmar", "--json-stdin"],
            _stdin(
                json.dumps(
                    {
                        "version_contrato": 1,
                        "instancia": "simulado",
                        "destino": "1.7.2",
                        "huella": "falsa",
                        "forzar": False,
                    }
                )
            ),
        )
        self.assertEqual(salida["error"]["codigo"], "huella")
        self.assertEqual(smc._salud(self.puerto)["version"], "1.8.0")

    def test_autoarranque_reinicia_el_motor_caido_y_lo_deja_parado_si_se_desactiva(
        self,
    ):
        auto = smc.despachar(
            ["servidor-motor", "auto-guardar", "--json-stdin"],
            _stdin(
                _orden(
                    "simulado", auto={"arranque": True, "reinicio": True}, aplicar=True
                )
            ),
        )
        self.assertIsNone(auto["error"], auto)
        self.assertTrue(auto["aplicado"])
        self.assertIsNotNone(smc._salud(self.puerto))
        # El motor se cae (proceso exacto por su archivo de PID).
        pid = smc._pid_simulado()
        self.assertIsNotNone(pid)
        os.kill(pid, signal.SIGKILL)
        for _ in range(40):
            if smc._salud(self.puerto) is None:
                break
            time.sleep(0.25)
        self.assertIsNone(smc._salud(self.puerto))
        vigilia = smc.despachar(["servidor-motor", "vigilar", "--json"])
        self.assertIsNone(vigilia["error"], vigilia)
        fila = next(i for i in vigilia["instancias"] if i["instancia"] == "simulado")
        self.assertTrue(fila["reiniciado"], fila)
        self.assertIsNotNone(smc._salud(self.puerto))
        # Desactivarlo lo para y no lo relanza la siguiente pasada.
        apagado = smc.despachar(
            ["servidor-motor", "auto-guardar", "--json-stdin"],
            _stdin(
                _orden(
                    "simulado",
                    auto={"arranque": False, "reinicio": False},
                    aplicar=True,
                )
            ),
        )
        self.assertIsNone(apagado["error"], apagado)
        self.assertIsNone(smc._salud(self.puerto))
        otra = smc.despachar(["servidor-motor", "vigilar", "--json"])
        self.assertIsNone(smc._salud(self.puerto), otra)
        self.assertFalse(
            next(i for i in otra["instancias"] if i["instancia"] == "simulado")[
                "reiniciado"
            ]
        )

    def test_guardar_ajustes_dice_cuando_se_aplican(self):
        self._arrancar()
        salida = smc.despachar(
            ["servidor-motor", "ajustes-guardar", "--json-stdin"],
            _stdin(
                _orden(
                    "simulado",
                    valores={
                        "contexto": 8192,
                        "paralelismo": 1,
                        "ttl_s": 300,
                        "puerto": self.puerto,
                    },
                )
            ),
        )
        self.assertIsNone(salida["error"], salida)
        self.assertEqual(salida["aplicado"], "reinicio")
        # El proceso en marcha conserva lo anterior hasta que se reinicia.
        self.assertEqual(smc._salud(self.puerto)["contexto"], 16384)
        reinicio = smc.despachar(
            ["servidor-motor", "preparar", "reiniciar", "simulado", "--json"]
        )
        smc.despachar(
            ["servidor-motor", "confirmar", "--json-stdin"],
            _stdin(
                json.dumps(
                    {
                        "version_contrato": 1,
                        "accion": "reiniciar",
                        "instancia": "simulado",
                        "huella": reinicio["preparacion"]["huella"],
                        "forzar": False,
                    }
                )
            ),
        )
        self.assertEqual(smc._salud(self.puerto)["contexto"], 8192)


class InstanciaRealDoble(unittest.TestCase):
    """Ajustes, auto y versiones de una instancia real con launchd y salud sustituidos."""

    def setUp(self):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            self.skipTest("el estado aislado necesita GESTOR_PRUEBA")
        _limpiar_estado()
        self.llamadas: list[tuple] = []
        self.salud: list = []
        self._parchear()

    def _instancias_falsas(self):
        return {
            "mcode": {
                "puerto": 8790,
                "etiqueta": "org.ejemplo.mcode-servidor",
                "simulada": False,
            }
        }

    def _parchear(self):
        parches = [
            mock.patch.object(smc, "_instancias", self._instancias_falsas),
            mock.patch.object(smc, "_uid", return_value=501),
            mock.patch.object(smc, "_pedir_parada", lambda nombre, plazo: None),
            mock.patch.object(
                smc, "_salud", side_effect=lambda p: self.salud.pop(0) if self.salud else None
            ),
            mock.patch.object(smc, "ESPERA_ARRANQUE_S", 0),
            mock.patch.object(smc, "ESPERA_PARADA_S", 0),
            mock.patch.object(
                smc,
                "_launchctl",
                side_effect=lambda plazo, *a: self.llamadas.append(a) or 0,
            ),
            mock.patch.object(ajustes, "keepalive", return_value=True),
        ]
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)

    def test_puerto_fijo_y_aviso_de_ops01(self):
        self.salud = [{"motor": "llamacpp", "en_vuelo": 0}]
        ficha = smc.despachar(["servidor-motor", "ficha", "mcode", "--json"])
        self.assertIsNone(ficha["error"], ficha)
        self.assertFalse(ficha["ficha"]["limites"]["puerto_editable"])
        self.assertIn("servicio", ficha["ficha"]["limites"]["motivo_puerto"])
        self.assertTrue(ficha["ficha"]["auto"]["reinicio"])
        self.assertEqual(ficha["ficha"]["auto"]["origen_reinicio"], "el servicio de inicio")
        self.assertFalse(ficha["ficha"]["auto"]["reinicio_editable"])

    def test_arranque_automatico_usa_kickstart_y_desactivarlo_da_de_baja(self):
        activa = {"motor": "llamacpp", "en_vuelo": 0}
        self.salud = [None, activa]
        salida = smc.despachar(
            ["servidor-motor", "auto-guardar", "--json-stdin"],
            _stdin(_orden("mcode", auto={"arranque": True}, aplicar=True)),
        )
        self.assertIsNone(salida["error"], salida)
        self.assertIn(("kickstart", "gui/501/org.ejemplo.mcode-servidor"), self.llamadas)
        self.llamadas.clear()
        self.salud = [activa, None, None]
        salida = smc.despachar(
            ["servidor-motor", "auto-guardar", "--json-stdin"],
            _stdin(_orden("mcode", auto={"arranque": False}, aplicar=True)),
        )
        self.assertIsNone(salida["error"], salida)
        self.assertIn(("bootout", "gui/501/org.ejemplo.mcode-servidor"), self.llamadas)

    def test_vigilar_relanza_por_launchd_solo_si_el_autoarranque_esta_activo(self):
        activa = {"motor": "llamacpp", "en_vuelo": 0}
        self.salud = [None, activa]
        smc.despachar(
            ["servidor-motor", "auto-guardar", "--json-stdin"],
            _stdin(_orden("mcode", auto={"arranque": True}, aplicar=True)),
        )
        self.llamadas.clear()
        self.salud = [None, activa]
        salida = smc.despachar(["servidor-motor", "vigilar", "--json"])
        self.assertIsNone(salida["error"], salida)
        self.assertIn(("kickstart", "gui/501/org.ejemplo.mcode-servidor"), self.llamadas)

    def test_vigilar_no_relanza_si_el_autoarranque_esta_desactivado(self):
        self.salud = [None]
        smc.despachar(
            ["servidor-motor", "auto-guardar", "--json-stdin"],
            _stdin(_orden("mcode", auto={"arranque": False}, aplicar=True)),
        )
        self.llamadas.clear()
        self.salud = [None]
        salida = smc.despachar(["servidor-motor", "vigilar", "--json"])
        self.assertIsNone(salida["error"], salida)
        self.assertNotIn(("kickstart", "gui/501/org.ejemplo.mcode-servidor"), self.llamadas)

    def test_conmutar_version_real_usa_el_enlace_del_registro(self):
        activa = {"motor": "llamacpp", "en_vuelo": 0}
        self.salud = [activa, activa, None, activa]
        with (
            mock.patch.object(
                ajustes, "_versiones_reales", return_value=["1.7.2", "1.8.0"]
            ),
            mock.patch.object(ajustes, "version_activa_real", return_value="1.8.0"),
            parches_motores.parchear_motores('_enlazar') as enlazar,
        ):
            prep = smc.despachar(
                ["servidor-motor", "conmutar", "mcode", "1.7.2", "--json"]
            )
            self.assertIsNone(prep["error"], prep)
            salida = smc.despachar(
                ["servidor-motor", "conmutar-confirmar", "--json-stdin"],
                _stdin(
                    json.dumps(
                        {
                            "version_contrato": 1,
                            "instancia": "mcode",
                            "destino": "1.7.2",
                            "huella": prep["preparacion"]["huella"],
                            "forzar": False,
                        }
                    )
                ),
            )
        self.assertIsNone(salida["error"], salida)
        enlazar.assert_called_once()
        self.assertEqual(enlazar.call_args.args[1], "1.7.2")


class RegistroRedactado(unittest.TestCase):
    def setUp(self):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            self.skipTest("el estado aislado necesita GESTOR_PRUEBA")
        _limpiar_estado()

    def test_log_inexistente_se_devuelve_vacio_sin_fallar(self):
        salida = smc.despachar(
            ["servidor-motor", "logs", "simulado", "--lineas", "20", "--json"]
        )
        self.assertEqual(salida["estado"], "vacio")
        self.assertIsNone(salida["error"])
        self.assertEqual(salida["lineas"], [])

    def test_lineas_se_redactan_y_se_acotan(self):
        ajustes.registrar_log_simulado(
            "arranque con token=secreto-real y Authorization: Bearer abc123"
        )
        salida = smc.despachar(
            ["servidor-motor", "logs", "simulado", "--lineas", "10", "--json"]
        )
        self.assertEqual(salida["estado"], "ok")
        texto = "\n".join(salida["lineas"])
        self.assertNotIn("secreto-real", texto)
        self.assertNotIn("abc123", texto)
        self.assertIn("REDACTADO", texto)

    def test_orden_desconocida_no_actua(self):
        salida = smc.despachar(["servidor-motor", "borrar", "simulado", "--json"])
        self.assertEqual(salida["error"]["codigo"], "orden")



class VersionesRealesSinEnlaces(unittest.TestCase):
    """`actual` y `anterior` son enlaces de servicio, no versiones instaladas."""

    def test_actual_y_anterior_no_entran_en_el_listado(self):
        with tempfile.TemporaryDirectory() as base:
            for version in ("1.7.2", "1.8.0"):
                os.makedirs(os.path.join(base, version))
            os.symlink("1.7.2", os.path.join(base, "actual"))
            os.symlink("1.8.0", os.path.join(base, "anterior"))
            with (
                parches_motores.parchear_motores('carpeta', return_value=base),
                parches_motores.parchear_motores('resolver', side_effect=lambda nombre: nombre),
            ):
                self.assertEqual(ajustes._versiones_reales("llamacpp"), ["1.8.0", "1.7.2"])

    def test_un_solo_motor_real_no_es_conmutable(self):
        with tempfile.TemporaryDirectory() as base:
            os.makedirs(os.path.join(base, "1.7.2"))
            os.symlink("1.7.2", os.path.join(base, "actual"))
            with (
                parches_motores.parchear_motores('carpeta', return_value=base),
                parches_motores.parchear_motores('resolver', side_effect=lambda nombre: nombre),
                mock.patch.object(ajustes, "leer", return_value={"instancias": {}}),
                mock.patch.object(ajustes, "version_activa_real", return_value="1.7.2"),
            ):
                datos = ajustes.versiones("mcode", simulada=False, motor="llamacpp")
                self.assertEqual([v["id"] for v in datos["versiones"]], ["1.7.2"])
                self.assertFalse(datos["conmutable"])


class ArgumentosEfectivosReales(unittest.TestCase):
    """El binario real traduce los ajustes a -c y -np, no solo el motor de prueba."""

    @classmethod
    def setUpClass(cls):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            raise unittest.SkipTest("los argumentos reales se prueban con estado aislado")
        cls.binario = _binario_servidor()
        if cls.binario is None:
            raise unittest.SkipTest("no hay mcode-servidor junto a la lib bajo prueba")

    def setUp(self):
        _limpiar_estado()
        self.limites = ajustes.limites(simulada=False, motor=None, puerto_actual=8790)
        ajustes.guardar_ajustes(
            "mcode",
            {"contexto": 0, "paralelismo": 3, "puerto": 8790, "ttl_s": 300},
            limites_motor=self.limites,
            puerto_actual=8790,
        )
        self.espacio = runpy.run_path(str(self.binario), run_name="mcode_r625_args")
        self.gestor = self.espacio["Gestor"]()

    def _spec(self, contexto=32768, contexto_max=131072, slots=1, pesos=4.0):
        spec = {"id": "modelo-r625", "motor": "llamacpp", "pesos": "/tmp/modelo.gguf",
                "binario": "/usr/bin/true", "pesos_gib": pesos, "contexto": contexto,
                "parallel_slots": slots, "n_gpu_layers": 999}
        if contexto_max is not None:
            spec["contexto_max"] = contexto_max
        return spec

    def _args(self, spec):
        return self.gestor.comando_backend("modelo-r625", spec, 8791)

    def test_paralelismo_sube_sobre_el_uno_que_fija_el_alta(self):
        args = self._args(self._spec())
        self.assertIn("-np", args)
        self.assertEqual(args[args.index("-np") + 1], "3", args)

    def test_contexto_automatico_es_el_mayor_que_cabe_y_no_un_fijo(self):
        spec = self._spec()
        with mock.patch("gestor_modelos.hardware.perfil", return_value={"ram_gib": 24}):
            args = self._args(spec)
        self.assertIn("-c", args)
        contexto = int(args[args.index("-c") + 1])
        slots = int(args[args.index("-np") + 1])
        est = memoria.estimado(spec)
        libre = 24 - memoria.RESERVAS_PRESION_GIB[1] - est["base_gib"]
        maximo = min(131072, max(1024, int(libre * 1048576 / (est["kv_kib_por_token"] * slots)) // 4096 * 4096))
        # `-c` es el total de llama.cpp: contexto por petición × slots.
        self.assertEqual(slots, 3, args)
        self.assertEqual(contexto, maximo * slots, args)
        self.assertGreater(maximo, 32768, maximo)
        self.assertNotIn(maximo, (65536, 32768))

    def test_contexto_fijo_con_slots_cuatro(self):
        ajustes.guardar_ajustes(
            "mcode", {"contexto": 8192, "paralelismo": 4, "puerto": 8790, "ttl_s": 300},
            limites_motor=self.limites, puerto_actual=8790)
        self.espacio = runpy.run_path(str(self.binario), run_name="mcode_r625_args_fijo")
        self.gestor = self.espacio["Gestor"]()
        with mock.patch("gestor_modelos.hardware.perfil", return_value={"ram_gib": 64}):
            args = self._args(self._spec())
        self.assertEqual(args[args.index("-np") + 1], "4", args)
        # El contexto de la ficha es por petición; llama.cpp recibe el total (8192 × 4).
        self.assertEqual(args[args.index("-c") + 1], str(8192 * 4), args)

    def test_sin_contexto_max_avisa_y_limita_al_contexto_del_catalogo(self):
        calcular = self.espacio["contexto_y_slots_que_caben"]
        with mock.patch("gestor_modelos.hardware.perfil", return_value={"ram_gib": 64}):
            contexto, slots, por_peticion, aviso = calcular(self._spec(contexto_max=None), 65536, 2)
            self.assertEqual(contexto, 32768)
            self.assertTrue(por_peticion)
            self.assertIn("no declara contexto máximo", aviso or "")
            contexto, slots, por_peticion, aviso = calcular(self._spec(contexto_max=None), 0, 2)
            self.assertEqual(contexto, 32768)
            self.assertIn("no declara contexto máximo", aviso or "")
        with mock.patch("gestor_modelos.hardware.perfil", return_value={"ram_gib": 64}):
            _, _, _, aviso = calcular(self._spec(contexto_max=262144), 65536, 2)
        self.assertIsNone(aviso)

    def test_los_slots_se_reducen_si_no_caben_en_la_ram(self):
        with mock.patch("gestor_modelos.hardware.perfil", return_value={"ram_gib": 12}):
            args = self._args(self._spec(pesos=10.0, slots=8))
        self.assertIn("-np", args)
        # 10 GiB de pesos sobre 12 GiB de RAM, con la reserva de 8 GiB, no deja ni un slot
        # completo: se queda en el mínimo de 1.
        slots = int(args[args.index("-np") + 1])
        self.assertEqual(slots, 1, args)


class FichaRealConAviso(unittest.TestCase):
    """La ficha de un motor real lee el efectivo guardado aunque su /health no lo traiga."""

    def setUp(self):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            self.skipTest("el estado aislado necesita GESTOR_PRUEBA")

    def test_ficha_real_lee_contexto_y_aviso_del_estado(self):
        os.makedirs(os.path.dirname(rutas.estado("efectivo-omp.json")), exist_ok=True)
        with open(rutas.estado("efectivo-omp.json"), "w", encoding="utf-8") as fh:
            json.dump({"contexto": 32768, "paralelismo": 1, "ttl_s": 300,
                       "contexto_aviso": "El modelo no declara contexto máximo; se limita a 32768 tokens."}, fh)
        with (
            mock.patch.object(smc, "_salud", return_value={"status": "ok"}),
            mock.patch.object(smc, "_nombre", return_value="OMP"),
        ):
            resumen = smc._resumen("omp", {"puerto": 9310, "etiqueta": "org.ejemplo.omp-modelos", "simulada": False})
        self.assertEqual(resumen["efectivo"]["contexto"], 32768)
        self.assertIn("no declara contexto máximo", resumen["efectivo"]["contexto_aviso"])


class ParadaRespetada(unittest.TestCase):
    """El vigilante no relanza una instancia real parada a propósito."""

    def setUp(self):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            self.skipTest("el estado aislado necesita GESTOR_PRUEBA")
        _limpiar_estado()
        self.llamadas = []
        self.salud = [None]
        parches = [
            mock.patch.object(smc, "_instancias", lambda: {"mcode": {"puerto": 8790, "etiqueta": "org.ejemplo.mcode-servidor", "simulada": False}}),
            mock.patch.object(smc, "_uid", return_value=501),
            mock.patch.object(smc, "_salud", side_effect=lambda p: self.salud.pop(0) if self.salud else None),
            mock.patch.object(smc, "_launchctl", side_effect=lambda plazo, *a: self.llamadas.append(a) or 0),
            mock.patch.object(smc, "ESPERA_ARRANQUE_S", 0),
        ]
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        os.makedirs(rutas.ESTADO, exist_ok=True)
        os.makedirs(os.path.dirname(rutas.INSTANCIAS), exist_ok=True)
        pidfile = os.path.join(rutas.ESTADO, "mcode.pid")
        with open(pidfile, "w", encoding="utf-8") as fh:
            fh.write("12345")
        with open(pidfile + ".parada", "w", encoding="utf-8") as fh:
            fh.write("parada")
        with open(rutas.INSTANCIAS, "w", encoding="utf-8") as fh:
            json.dump({"mcode": {"puerto": 8790, "backend": 8791, "pid": pidfile}}, fh)
        ajustes.guardar_auto("mcode", {"arranque": True}, simulada=False,
                             etiqueta="org.ejemplo.mcode-servidor", activa=False)

    def test_vigilar_no_relanza_si_hay_marca_de_parada(self):
        salida = smc.despachar(["servidor-motor", "vigilar", "--json"])
        self.assertIsNone(salida["error"], salida)
        self.assertNotIn(("kickstart", "gui/501/org.ejemplo.mcode-servidor"), self.llamadas)
        fila = next(i for i in salida["instancias"] if i["instancia"] == "mcode")
        self.assertFalse(fila["reiniciado"], fila)




class VueltaAtrasAlFallarElArranque(unittest.TestCase):
    """Si la versión nueva no arranca, se restaura la anterior."""

    def setUp(self):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            self.skipTest("el estado aislado necesita GESTOR_PRUEBA")
        _limpiar_estado()

    def test_la_version_anterior_vuelve_si_falla_el_arranque(self):
        resumen = {"instancia": "mcode", "nombre": "MiniMax", "puerto": 8790,
                   "servicio": "org.ejemplo.mcode-servidor", "simulada": False,
                   "activa": True, "motor": "llamacpp", "en_vuelo": 0,
                   "version": "1.8.0", "efectivo": None}
        destinos = []
        parches = [
            mock.patch.object(smc, "_datos_de", lambda nombre: {"puerto": 8790, "etiqueta": "org.ejemplo.mcode-servidor", "simulada": False}),
            mock.patch.object(smc, "_resumen", return_value=resumen),
            mock.patch.object(smc, "_cerrojo", lambda nombre, plazo=None: __import__("contextlib").nullcontext()),
            mock.patch.object(smc, "_parar", return_value=None),
            mock.patch.object(smc, "_arrancar", side_effect=["no arrancó", None]),
            mock.patch.object(ajustes, "versiones", return_value={"version_activa": "1.8.0", "versiones": [{"id": "1.7.2"}, {"id": "1.8.0"}], "conmutable": True}),
            mock.patch.object(ajustes, "conmutar", side_effect=lambda nombre, destino, **kw: destinos.append(destino)),
        ]
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        huella = smc._huella_conmutar("mcode", "1.7.2", resumen)
        salida = smc.confirmar_conmutar({"version_contrato": 1, "instancia": "mcode",
                                         "destino": "1.7.2", "huella": huella, "forzar": False})
        self.assertEqual(salida["error"]["codigo"], "arranque", salida)
        self.assertIn("Se restauró la versión anterior", salida["error"]["mensaje"])
        self.assertEqual(destinos, ["1.7.2", "1.8.0"], destinos)

    def test_si_la_restauracion_tampoco_arranca_lo_dice(self):
        resumen = {"instancia": "mcode", "nombre": "MiniMax", "puerto": 8790,
                   "servicio": "org.ejemplo.mcode-servidor", "simulada": False,
                   "activa": True, "motor": "llamacpp", "en_vuelo": 0,
                   "version": "1.8.0", "efectivo": None}
        destinos = []
        parches = [
            mock.patch.object(smc, "_datos_de", lambda nombre: {"puerto": 8790, "etiqueta": "org.ejemplo.mcode-servidor", "simulada": False}),
            mock.patch.object(smc, "_resumen", return_value=resumen),
            mock.patch.object(smc, "_cerrojo", lambda nombre, plazo=None: __import__("contextlib").nullcontext()),
            mock.patch.object(smc, "_parar", return_value=None),
            mock.patch.object(smc, "_arrancar", side_effect=["no arrancó", "tampoco"]),
            mock.patch.object(ajustes, "versiones", return_value={"version_activa": "1.8.0", "versiones": [{"id": "1.7.2"}, {"id": "1.8.0"}], "conmutable": True}),
            mock.patch.object(ajustes, "conmutar", side_effect=lambda nombre, destino, **kw: destinos.append(destino)),
        ]
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        huella = smc._huella_conmutar("mcode", "1.7.2", resumen)
        salida = smc.confirmar_conmutar({"version_contrato": 1, "instancia": "mcode",
                                         "destino": "1.7.2", "huella": huella, "forzar": False})
        self.assertEqual(salida["error"]["codigo"], "arranque", salida)
        self.assertIn("No se pudo arrancar la versión anterior: tampoco", salida["error"]["mensaje"])
        self.assertEqual(destinos, ["1.7.2", "1.8.0"], destinos)

    def test_la_vuelta_atras_arranca_el_motor_simulado_de_verdad(self):
        binario = _binario_servidor()
        puerto = _puerto_libre()
        if binario is None or puerto is None:
            self.skipTest("sin binario o puerto libre para el motor de prueba")
        with tempfile.TemporaryDirectory() as tmp:
            envoltorio = Path(tmp) / "servidor-condicional.py"
            envoltorio.write_text(
                "import os, runpy, sys\n"
                "if os.environ.get('GESTOR_SIMULADO_VERSION') == '1.8.0':\n"
                "    raise SystemExit(1)\n"
                f"sys.argv[0] = {str(binario)!r}\n"
                f"runpy.run_path({str(binario)!r}, run_name='__main__')\n",
                encoding="utf-8",
            )
            entorno = {
                "GESTOR_SERVIDOR_SIMULADO_BIN": str(envoltorio),
                "GESTOR_SIMULADO_PUERTO": str(puerto),
                "GESTOR_SIMULADO_VERSIONES": "1.7.2,1.8.0",
            }
            with mock.patch.dict(os.environ, entorno):
                try:
                    limites = ajustes.limites(simulada=True, motor=None, puerto_actual=puerto)
                    ajustes.guardar_ajustes(
                        "simulado",
                        {"contexto": 0, "paralelismo": 1, "puerto": puerto, "ttl_s": 300},
                        limites_motor=limites, puerto_actual=puerto)
                    ajustes.conmutar("simulado", "1.7.2", simulada=True, motor=None)
                    arranque = smc.despachar(
                        ["servidor-motor", "auto-guardar", "--json-stdin"],
                        _stdin(_orden("simulado", auto={"arranque": True}, aplicar=True)))
                    self.assertIsNone(arranque["error"], arranque)
                    self.assertTrue(smc.despachar(
                        ["servidor-motor", "ficha", "simulado", "--json"])["ficha"]["activa"])
                    preparacion = smc.despachar(
                        ["servidor-motor", "conmutar", "simulado", "1.8.0", "--json"])
                    self.assertIsNone(preparacion["error"], preparacion)
                    salida = smc.despachar(
                        ["servidor-motor", "conmutar-confirmar", "--json-stdin"],
                        _stdin(json.dumps({
                            "version_contrato": 1, "instancia": "simulado", "destino": "1.8.0",
                            "huella": preparacion["preparacion"]["huella"], "forzar": False})))
                    self.assertEqual(salida["error"]["codigo"], "arranque", salida)
                    self.assertIn("Se restauró la versión anterior", salida["error"]["mensaje"])
                    ficha = smc.despachar(["servidor-motor", "ficha", "simulado", "--json"])["ficha"]
                    self.assertEqual(ficha["version_activa"], "1.7.2", ficha)
                    self.assertTrue(ficha["activa"], ficha)
                finally:
                    smc.despachar(
                        ["servidor-motor", "auto-guardar", "--json-stdin"],
                        _stdin(_orden("simulado", auto={"arranque": False}, aplicar=True)))





class ErroresVisibles(unittest.TestCase):
    """Un puerto fijo no se descarta en silencio y un estado corrupto se explica."""

    def setUp(self):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            self.skipTest("el estado aislado necesita GESTOR_PRUEBA")
        _limpiar_estado()

    def test_puerto_fijo_con_valor_distinto_se_rechaza(self):
        limites = ajustes.limites(simulada=False, motor=None, puerto_actual=8790)
        with self.assertRaises(ajustes.AjustesInvalidos) as fallo:
            ajustes.normalizar({"puerto": 8791}, limites_motor=limites, puerto_actual=8790)
        self.assertIn("no se puede cambiar", str(fallo.exception))

    def test_estado_corrupto_da_error_en_la_ficha_y_no_arranca_sin_limites(self):
        os.makedirs(os.path.dirname(ajustes.ruta_estado()), exist_ok=True)
        with open(ajustes.ruta_estado(), "w", encoding="utf-8") as fh:
            fh.write("{esto no es json")
        salida = smc.despachar(["servidor-motor", "ficha", "simulado", "--json"])
        self.assertEqual(salida["error"]["codigo"], "estado", salida)
        self.assertEqual(ajustes.ajustes_efectivos("mcode"), {})


if __name__ == "__main__":
    unittest.main()
