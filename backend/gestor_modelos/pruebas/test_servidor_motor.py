"""Arrancar, parar y reiniciar servidores de motor por instancia.

Dos niveles. La instancia `simulado` lanza el motor de prueba de `mcode-servidor --motor-simulado`
(solo con GESTOR_PRUEBA y en los puertos de prueba). Las instancias reales solo ven dobles de
launchctl, de la orden de parada y de salud: ninguna prueba toca un LaunchAgent de verdad.

El binario del motor de prueba se resuelve junto a la lib bajo prueba (`lib/../bin/mcode-servidor`),
que es la misma disposición en la instalación (`~/.local/lib` → `~/.local/bin`) y en una
superposición (`overlay/lib` → `overlay/bin`). Si no está, la clase se omite en el acto: nunca se
espera el plazo de arranque por un binario ausente.
"""
from __future__ import annotations

import fcntl
import json
import os
import runpy
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import puertos_prueba, rutas, servidor_motor_control as smc
from gestor_modelos.pruebas import entorno


def _binario_servidor() -> Path | None:
    """`mcode-servidor` de la lib bajo prueba, o el que indique el entorno, si es ejecutable."""
    candidatos = [os.environ.get("GESTOR_SERVIDOR_SIMULADO_BIN"),
                  str(Path(entorno.binarios(str(Path(smc.__file__).resolve().parents[1]))) / "mcode-servidor")]
    for crudo in candidatos:
        if not crudo:
            continue
        ruta = Path(crudo)
        if ruta.is_file() and os.access(ruta, os.X_OK):
            return ruta
    return None


def _puerto_libre() -> int | None:
    for puerto in reversed(puertos_prueba.rango()):
        with socket.socket() as s:
            if s.connect_ex(("127.0.0.1", puerto)) != 0:
                return puerto
    return None


def _entrada(accion: str, huella: str, forzar: bool = False) -> str:
    return json.dumps({"version_contrato": 1, "accion": accion, "instancia": "simulado",
                       "huella": huella, "forzar": forzar})


class _ReservaBloquePuertos:
    """Cada clase que abre sockets de prueba posee un bloque compartido y exclusivo."""

    @classmethod
    def reservar_bloque(cls):
        anteriores = {k: os.environ.get(k) for k in
                      ("GESTOR_PUERTOS_PRUEBA_BASE", "GESTOR_PUERTOS_PRUEBA_BLOQUES")}
        base, candado = puertos_prueba.reservar(espera_s=15.0)
        cls.base_puertos = base
        cls.addClassCleanup(puertos_prueba.liberar, candado)
        cls.addClassCleanup(cls._restaurar_configuracion_puertos, anteriores)
        os.environ["GESTOR_PUERTOS_PRUEBA_BASE"] = str(base)
        os.environ["GESTOR_PUERTOS_PRUEBA_BLOQUES"] = "1"

    @staticmethod
    def _restaurar_configuracion_puertos(anteriores):
        for clave, valor in anteriores.items():
            if valor is None:
                os.environ.pop(clave, None)
            else:
                os.environ[clave] = valor

    def vigilar_simulados_propios(self):
        """Rastrea hijos propios y los cierra por grupo antes de soltar el bloque reservado."""
        self._procesos_simulados = []
        self._cerrojo_procesos_simulados = threading.Lock()
        self.addCleanup(self._comprobar_bloque_sin_listeners)

        parche_linea = mock.patch.object(smc, "_linea_de_proceso", side_effect=self._linea_simulada_propia)
        parche_linea.start()
        self.addCleanup(parche_linea.stop)
        self.addCleanup(self._cerrar_simulados_propios)

        lanzar_original = smc._lanzar_simulado

        def lanzar_y_registrar(*args, **kwargs):
            try:
                return lanzar_original(*args, **kwargs)
            finally:
                proceso = smc._PROCESO_SIMULADO
                if proceso is not None:
                    with self._cerrojo_procesos_simulados:
                        if proceso not in self._procesos_simulados:
                            self._procesos_simulados.append(proceso)

        parche_lanzar = mock.patch.object(smc, "_lanzar_simulado", side_effect=lanzar_y_registrar)
        parche_lanzar.start()
        self.addCleanup(parche_lanzar.stop)

    def _linea_simulada_propia(self, pid):
        with self._cerrojo_procesos_simulados:
            procesos = tuple(self._procesos_simulados)
        return "--motor-simulado" if any(p.pid == pid and p.poll() is None for p in procesos) else ""

    def _cerrar_simulados_propios(self):
        error_parada = None
        try:
            smc._parar_simulado()
        except Exception as error:  # se conserva la limpieza aunque falle la parada de producto
            error_parada = error

        with self._cerrojo_procesos_simulados:
            procesos = tuple(reversed(self._procesos_simulados))
        for proceso in procesos:
            if proceso.poll() is None:
                try:
                    if os.getpgid(proceso.pid) == proceso.pid:
                        os.killpg(proceso.pid, signal.SIGTERM)
                    else:
                        proceso.terminate()
                except ProcessLookupError:
                    pass   # el proceso propio terminó entre poll() y la señal; wait() aún lo recoge
                except PermissionError:
                    try:
                        proceso.terminate()   # respaldo al grupo si el sandbox solo permite señalar el hijo
                    except ProcessLookupError:
                        pass   # el hijo propio ya salió
                try:
                    proceso.wait(timeout=30)
                except subprocess.TimeoutExpired:
                    try:
                        if os.getpgid(proceso.pid) == proceso.pid:
                            os.killpg(proceso.pid, signal.SIGKILL)
                        else:
                            proceso.kill()
                    except ProcessLookupError:
                        pass   # el grupo terminó mientras se esperaba; wait() aún recoge al hijo
                    except PermissionError:
                        try:
                            proceso.kill()
                        except ProcessLookupError:
                            pass   # el hijo propio ya salió
                    proceso.wait()

        if smc._PROCESO_SIMULADO in procesos:
            smc._PROCESO_SIMULADO = None
        try:
            os.unlink(smc._ruta_pid_simulado())
        except FileNotFoundError:
            pass
        if error_parada is not None:
            raise error_parada

    def _comprobar_bloque_sin_listeners(self):
        activos = []
        for puerto in range(self.base_puertos, self.base_puertos + puertos_prueba.TAMANO):
            try:
                with socket.create_connection(("127.0.0.1", puerto), timeout=5):
                    activos.append(puerto)
            except ConnectionRefusedError:
                continue   # única respuesta esperada cuando ese puerto ya no escucha
            except OSError as error:
                self.fail(f"no se pudo comprobar el puerto {puerto} del bloque reservado: {error!r}")
        self.assertEqual(activos, [], f"quedaron listeners de prueba en el bloque reservado: {activos}")


class SimuladoAislado(_ReservaBloquePuertos, unittest.TestCase):
    """Instancia `simulado` con un motor de prueba real (proceso propio, puerto de prueba)."""

    @classmethod
    def setUpClass(cls):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            raise unittest.SkipTest("el motor simulado solo existe con GESTOR_PRUEBA")
        cls.reservar_bloque()
        cls.binario = _binario_servidor()
        if cls.binario is None:
            raise unittest.SkipTest(
                "no hay mcode-servidor ejecutable junto a la lib bajo prueba: "
                f"{Path(smc.__file__).resolve().parents[2] / 'bin' / 'mcode-servidor'}")

    def setUp(self):
        self._previo = {k: os.environ.get(k) for k in
                        ("GESTOR_SIMULADO_PUERTO", "GESTOR_SERVIDOR_SIMULADO_BIN", "GESTOR_SIMULADO_EN_VUELO")}
        puerto = _puerto_libre()
        if puerto is None:
            self.skipTest(f"no hay puerto de prueba libre en el bloque {puertos_prueba.rango()}")
        self.assertIn(puerto, puertos_prueba.rango(), "el motor de prueba debe usar el bloque reservado")
        os.environ["GESTOR_SIMULADO_PUERTO"] = str(puerto)
        os.environ["GESTOR_SERVIDOR_SIMULADO_BIN"] = str(self.binario)
        os.environ.pop("GESTOR_SIMULADO_EN_VUELO", None)
        self.puerto = puerto
        self.addCleanup(self._restaurar_entorno_simulado)
        self.vigilar_simulados_propios()

    def _restaurar_entorno_simulado(self):
        for clave, valor in self._previo.items():
            if valor is None:
                os.environ.pop(clave, None)
            else:
                os.environ[clave] = valor

    def _preparar(self, accion):
        salida = smc.despachar(["servidor-motor", "preparar", accion, "simulado", "--json"])
        self.assertIsNone(salida["error"], salida)
        return salida["preparacion"]

    def _confirmar(self, accion, huella, forzar=False):
        return smc.despachar(["servidor-motor", "confirmar", "--json-stdin"], _Stdin(_entrada(accion, huella, forzar)))

    def test_estado_lista_la_instancia_simulada_parada(self):
        estado = smc.despachar(["servidor-motor", "estado", "--json"])
        simulada = next(i for i in estado["instancias"] if i["instancia"] == "simulado")
        self.assertFalse(simulada["activa"])
        self.assertTrue(simulada["simulada"])
        self.assertEqual(simulada["nombre"], "Motor de prueba")

    def test_huella_incorrecta_no_ejecuta_nada(self):
        self._preparar("arrancar")
        salida = self._confirmar("arrancar", "huella-falsa")
        self.assertEqual(salida["error"]["codigo"], "huella")
        self.assertIsNone(smc._salud(self.puerto))

    def test_arrancar_parar_y_reiniciar_con_motor_real_de_prueba(self):
        arranque = self._confirmar("arrancar", self._preparar("arrancar")["huella"])
        self.assertIsNone(arranque["error"], arranque)
        self.assertTrue(arranque["resultado"]["cambio"])
        self.assertEqual(smc._salud(self.puerto)["motor"], "simulado")

        reinicio = self._confirmar("reiniciar", self._preparar("reiniciar")["huella"])
        self.assertIsNone(reinicio["error"], reinicio)
        self.assertIsNotNone(smc._salud(self.puerto))

        parada = self._confirmar("parar", self._preparar("parar")["huella"])
        self.assertIsNone(parada["error"], parada)
        self.assertIsNone(smc._salud(self.puerto))

    def test_parar_sin_generacion_en_curso_no_pide_forzar(self):
        self._confirmar("arrancar", self._preparar("arrancar")["huella"])
        preparacion = self._preparar("parar")
        self.assertEqual(preparacion["en_vuelo"], 0)
        self.assertIsNone(self._confirmar("parar", preparacion["huella"])["error"])

    def test_parar_con_generacion_en_curso_exige_forzar(self):
        os.environ["GESTOR_SIMULADO_EN_VUELO"] = "2"
        self._confirmar("arrancar", self._preparar("arrancar")["huella"])
        preparacion = self._preparar("parar")
        self.assertEqual(preparacion["en_vuelo"], 2)

        sin_forzar = self._confirmar("parar", preparacion["huella"])
        self.assertEqual(sin_forzar["error"]["codigo"], "en_vuelo")
        self.assertIsNotNone(smc._salud(self.puerto), "no debe parar sin confirmación")

        con_forzar = self._confirmar("parar", preparacion["huella"], forzar=True)
        self.assertIsNone(con_forzar["error"], con_forzar)
        self.assertIsNone(smc._salud(self.puerto))

    def test_arrancar_algo_ya_en_marcha_no_cambia_nada(self):
        self._confirmar("arrancar", self._preparar("arrancar")["huella"])
        salida = self._confirmar("arrancar", self._preparar("arrancar")["huella"])
        self.assertFalse(salida["resultado"]["cambio"])

    def test_motor_simulado_usa_grupo_propio_y_se_cierra_al_desmontar(self):
        salida = self._confirmar("arrancar", self._preparar("arrancar")["huella"])
        self.assertIsNone(salida["error"], salida)
        self.assertTrue(self._procesos_simulados)
        proceso = self._procesos_simulados[-1]
        self.assertIsNone(proceso.poll(), "el motor debe seguir activo hasta el desmontaje de la prueba")
        self.assertEqual(os.getpgid(proceso.pid), proceso.pid,
                         "cada motor simulado debe tener su propio grupo de procesos")
        self.assertEqual(smc._pid_simulado(), proceso.pid,
                         "la prueba debe identificar por el Popen propio, sin consultar ps")

    def test_el_desmontaje_cierra_el_grupo_aunque_falle_la_parada_normal(self):
        salida = self._confirmar("arrancar", self._preparar("arrancar")["huella"])
        self.assertIsNone(salida["error"], salida)
        proceso = self._procesos_simulados[-1]
        with mock.patch.object(smc, "_parar_simulado", side_effect=RuntimeError("fallo simulado")):
            with self.assertRaisesRegex(RuntimeError, "fallo simulado"):
                self._cerrar_simulados_propios()
        self.assertIsNotNone(proceso.poll(), "el fallback debe recoger el proceso que falló al pararse")
        self._comprobar_bloque_sin_listeners()

    def test_confirmar_sin_version_contrato_se_rechaza_sin_actuar(self):
        huella = self._preparar("arrancar")["huella"]
        entrada = json.dumps({"accion": "arrancar", "instancia": "simulado", "huella": huella, "forzar": False})
        salida = smc.despachar(["servidor-motor", "confirmar", "--json-stdin"], _Stdin(entrada))
        self.assertEqual(salida["error"]["codigo"], "contrato")
        self.assertIsNone(smc._salud(self.puerto))

    def test_confirmaciones_concurrentes_no_pierden_el_pid(self):
        """Cuatro confirmaciones con la misma huella: actúa una y el PID del archivo es el del motor."""
        huella = self._preparar("arrancar")["huella"]
        resultados = []
        hilos = [threading.Thread(target=lambda: resultados.append(self._confirmar("arrancar", huella)))
                 for _ in range(4)]
        for hilo in hilos:
            hilo.start()
        for hilo in hilos:
            hilo.join(30)

        cambios = [r for r in resultados if r.get("error") is None and (r.get("resultado") or {}).get("cambio")]
        self.assertEqual(len(cambios), 1, resultados)
        self.assertTrue(all(r.get("error") is None or r["error"]["codigo"] in ("huella", "en_vuelo")
                            for r in resultados), resultados)

        vivo = smc._pid_simulado()
        self.assertIsNotNone(vivo, "el motor debe seguir vivo")
        with open(smc._ruta_pid_simulado(), encoding="utf-8") as fh:
            self.assertEqual(int(fh.read().strip()), vivo, "el archivo de PID debe ser el del motor")

        parada = self._confirmar("parar", self._preparar("parar")["huella"])
        self.assertIsNone(parada["error"], parada)
        self.assertIsNone(smc._salud(self.puerto), "no puede quedar un motor huérfano")


class AislamientoPanel(unittest.TestCase):
    """En pruebas el panel solo ve la instancia simulada: no puede parar servicios del usuario."""

    def setUp(self):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            self.skipTest("solo se comprueba con GESTOR_PRUEBA")

    def test_solo_la_simulada_aunque_el_registro_tenga_reales(self):
        with mock.patch("gestor_modelos.estado.instancias",
                        return_value={"mcode": (8790, 8791), "omp": (8792, 8793)}):
            instancias = smc._instancias()
        self.assertEqual(set(instancias), {"simulado"})

    def test_una_instancia_real_no_se_puede_preparar(self):
        with mock.patch("gestor_modelos.estado.instancias", return_value={"mcode": (8790, 8791)}):
            salida = smc.despachar(["servidor-motor", "preparar", "parar", "mcode", "--json"])
        self.assertEqual(salida["error"]["codigo"], "instancia")

    def test_puerto_simulado_invalido_no_rompe_estado(self):
        with mock.patch.dict(os.environ, {"GESTOR_SIMULADO_PUERTO": "ochenta"}):
            salida = smc.despachar(["servidor-motor", "estado", "--json"])
        self.assertEqual(salida["error"]["codigo"], "puerto")

    def test_puerto_simulado_fuera_del_rango_se_rechaza(self):
        with mock.patch.dict(os.environ, {"GESTOR_SIMULADO_PUERTO": "8790"}):
            salida = smc.despachar(["servidor-motor", "estado", "--json"])
        self.assertEqual(salida["error"]["codigo"], "puerto")


class InstanciaRealDoble(unittest.TestCase):
    """Instancias reales con launchd, orden de parada y salud sustituidos: se comprueba la orden."""

    def setUp(self):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            self.skipTest("el sandbox del estado necesita GESTOR_PRUEBA")
        self.llamadas: list[tuple] = []
        self.pedidas: list[str] = []

    def _instancias_falsas(self):
        return {"mcode": {"puerto": 8790, "etiqueta": "org.ejemplo.mcode-servidor", "simulada": False}}

    def _entorno(self, salud, launchctl=None):
        return [mock.patch.object(smc, "_instancias", self._instancias_falsas),
                mock.patch.object(smc, "_pedir_parada",
                                  side_effect=lambda nombre, plazo: self.pedidas.append(nombre)),
                mock.patch.object(smc, "_uid", return_value=501),
                mock.patch.object(smc, "ESPERA_PARADA_S", 0),
                mock.patch.object(smc, "ESPERA_ARRANQUE_S", 0),
                mock.patch.object(smc, "_launchctl",
                                  side_effect=launchctl or (lambda plazo, *a: self.llamadas.append(a) or 0)),
                mock.patch.object(smc, "_salud", side_effect=lambda p: salud.pop(0) if salud else None)]

    def _confirmar_parada(self, salud, launchctl=None):
        parches = self._entorno(salud, launchctl)
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        preparacion = smc.despachar(["servidor-motor", "preparar", "parar", "mcode", "--json"])
        self.assertIsNone(preparacion["error"], preparacion)
        return smc.despachar(["servidor-motor", "confirmar", "--json-stdin"],
                             _Stdin(json.dumps({"version_contrato": 1, "accion": "parar", "instancia": "mcode",
                                                "huella": preparacion["preparacion"]["huella"], "forzar": False})))

    def test_parar_usa_la_orden_intencionada_y_no_un_kill_term_ajeno(self):
        activa = {"motor": "llama.cpp", "en_vuelo": 0}
        salida = self._confirmar_parada([activa, activa, None, None])
        self.assertIsNone(salida["error"], salida)
        self.assertEqual(self.pedidas, ["mcode"], "debe parar por la vía que deja la marca")
        self.assertNotIn(("kill", "TERM", "gui/501/org.ejemplo.mcode-servidor"), self.llamadas)

    def test_pedido_parada_invoca_el_cli_que_escribe_la_marca_antes_del_term(self):
        ruta = "/app/backend/bin/mcode-servidor"
        with mock.patch.object(smc.rutas, "orden_propia", return_value=ruta), \
             mock.patch.object(smc.os.path, "isfile", return_value=True), \
             mock.patch.object(smc.subprocess, "run") as ejecutar:
            smc._pedir_parada("mcode", smc._Plazo(10))
        ejecutar.assert_called_once()
        argumentos = ejecutar.call_args.args[0]
        self.assertEqual(argumentos[-4:], [ruta, "--instancia", "mcode", "--parar"])
        self.assertNotIn("kill", argumentos)

    def test_cli_deja_la_marca_antes_del_term_y_launchd_no_relanza_salida_limpia(self):
        binario = _binario_servidor()
        self.assertIsNotNone(binario)
        cli = runpy.run_path(str(binario), run_name="mcode_servidor_prueba")
        with tempfile.TemporaryDirectory(dir=os.environ["GESTOR_PRUEBA"]) as temporal:
            pidfile, marca = os.path.join(temporal, "pid"), os.path.join(temporal, "parada")
            with open(pidfile, "w", encoding="utf-8") as archivo:
                archivo.write("43210")
            def comprobar_marca(pid, senal):
                self.assertEqual((pid, senal), (43210, cli["signal"].SIGTERM))
                self.assertTrue(os.path.isfile(marca), "la marca debe existir antes de enviar TERM")
            with mock.patch.object(cli["os"], "kill", side_effect=comprobar_marca):
                self.assertTrue(cli["pedir_parada"](pidfile, marca))
        self.assertEqual(cli["codigo_de_parada"](cli["signal"].SIGTERM, True), 0)
        self.assertEqual(cli["codigo_de_parada"](cli["signal"].SIGTERM, False), 128 + cli["signal"].SIGTERM)

    def test_cerrojo_se_escribe_en_estado_aislado_del_gestor(self):
        with mock.patch.object(smc, "_cerrojo_en") as abrir:
            with smc._cerrojo("mcode"):
                pass
        ruta = abrir.call_args.args[0]
        self.assertTrue(os.path.commonpath((ruta, rutas.ESTADO)) == rutas.ESTADO)
        self.assertNotIn(".local/state", ruta)

    def test_cerrojo_real_usa_el_estado_que_resuelve_rutas(self):
        """El cerrojo cuelga de `rutas.ESTADO` (el estado real puede vivir en el HOME), nunca de una ruta
        construida a mano bajo el volumen; el volumen sigue siendo imprescindible (`exigir_nvme`)."""
        estado = os.path.join(os.environ["GESTOR_PRUEBA"], "estado-real")
        with mock.patch.object(smc.rutas, "ESTADO", estado), \
             mock.patch.object(smc.rutas, "aislado", return_value=False), \
             mock.patch.object(smc.rutas, "exigir_nvme") as exigir, \
             mock.patch.object(smc, "_cerrojo_en") as abrir:
            with smc._cerrojo("mcode"):
                pass
        exigir.assert_called_once()
        self.assertEqual(abrir.call_args.args[0], os.path.join(estado, "servidor-motor-mcode.lock"))
        self.assertFalse(hasattr(smc, "raiz_troncal"), "el cerrojo no puede depender de otra raíz que rutas.ESTADO")

    def test_cerrojo_sigue_a_rutas_estado_cuando_cambia(self):
        """Con otra raíz de estado (por ejemplo, tras cambiar el troncal), el cerrojo la sigue."""
        otra = os.path.join(os.environ["GESTOR_PRUEBA"], "otro-estado")
        with mock.patch.object(smc.rutas, "aislado", return_value=False), \
             mock.patch.object(smc.rutas, "exigir_nvme"), \
             mock.patch.object(smc.rutas, "ESTADO", otra), \
             mock.patch.object(smc, "_cerrojo_en") as abrir:
            with smc._cerrojo("mcode"):
                pass
        self.assertEqual(abrir.call_args.args[0], os.path.join(otra, "servidor-motor-mcode.lock"))

    def test_el_cerrojo_no_se_construye_bajo_la_raiz_nvme(self):
        nvme_local = os.path.join(os.environ["GESTOR_PRUEBA"], "nvme-local")
        estado = os.path.join(os.environ["GESTOR_PRUEBA"], "estado-real")
        with mock.patch.object(smc.rutas, "NVME", nvme_local), \
             mock.patch.object(smc.rutas, "ESTADO", estado), \
             mock.patch.object(smc.rutas, "aislado", return_value=False), \
             mock.patch.object(smc.rutas, "exigir_nvme"), \
             mock.patch.object(smc, "_cerrojo_en") as abrir:
            with smc._cerrojo("mcode"):
                pass
        ruta = abrir.call_args.args[0]
        self.assertEqual(os.path.dirname(ruta), estado)
        self.assertFalse(ruta.startswith(nvme_local))
        self.assertFalse(os.path.exists(nvme_local))

    def test_sin_nvme_falla_antes_de_crear_estado(self):
        with mock.patch.object(smc.rutas, "exigir_nvme", side_effect=rutas.SinNvme("sin volumen")), \
             mock.patch.object(smc.rutas, "aislado", return_value=False), \
             mock.patch.object(smc, "_cerrojo_en") as abrir:
            with self.assertRaises(rutas.SinNvme):
                smc._cerrojo("mcode")
        abrir.assert_not_called()

    def test_si_la_marca_no_basta_descarga_el_agente(self):
        activa = {"motor": "llama.cpp", "en_vuelo": 0}
        salida = self._confirmar_parada([activa, activa, activa, None, None])
        self.assertIsNone(salida["error"], salida)
        self.assertIn(("bootout", "gui/501/org.ejemplo.mcode-servidor"), self.llamadas)

    def test_reiniciar_comparte_un_solo_presupuesto_de_reloj(self):
        # El motor nunca deja de responder: sin un presupuesto compartido, parada y arranque sumarían sus
        # esperas (20 s con estos valores); con él, la orden termina dentro de su presupuesto.
        activa = {"motor": "llama.cpp", "en_vuelo": 0}
        parches = [mock.patch.object(smc, "_instancias", self._instancias_falsas),
                   mock.patch.object(smc, "_pedir_parada", lambda nombre, plazo: None),
                   mock.patch.object(smc, "_uid", return_value=501),
                   mock.patch.object(smc, "_launchctl", lambda plazo, *a: 0),
                   mock.patch.object(smc, "_salud", lambda puerto: activa),
                   mock.patch.object(smc, "ESPERA_PARADA_S", 10),
                   mock.patch.object(smc, "ESPERA_ARRANQUE_S", 10),
                   mock.patch.object(smc, "PRESUPUESTO_CONFIRMAR_S", 0.5)]
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        preparacion = smc.despachar(["servidor-motor", "preparar", "reiniciar", "mcode", "--json"])
        self.assertIsNone(preparacion["error"], preparacion)
        inicio = time.monotonic()
        salida = smc.despachar(["servidor-motor", "confirmar", "--json-stdin"],
                               _Stdin(json.dumps({"version_contrato": 1, "accion": "reiniciar",
                                                  "instancia": "mcode",
                                                  "huella": preparacion["preparacion"]["huella"],
                                                  "forzar": False})))
        self.assertLess(time.monotonic() - inicio, 2.0)
        self.assertEqual(salida["error"]["codigo"], "parada", salida)

    def test_confirmar_con_cerrojo_ocupado_responde_en_el_plazo(self):
        os.makedirs(rutas.ESTADO, exist_ok=True)
        activa = {"motor": "llama.cpp", "en_vuelo": 0}
        with open(os.path.join(rutas.ESTADO, "servidor-motor-mcode.lock"), "a+", encoding="utf-8") as ocupante:
            fcntl.flock(ocupante.fileno(), fcntl.LOCK_EX)
            with mock.patch.object(smc, "PRESUPUESTO_CONFIRMAR_S", 0.3):
                salida = self._confirmar_parada([activa])
        self.assertEqual(salida["error"]["codigo"], "ocupado", salida)

    def test_arrancar_usa_kickstart(self):
        activa = {"motor": "llama.cpp", "en_vuelo": 0}
        parches = self._entorno([None, None, activa, activa])
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        preparacion = smc.despachar(["servidor-motor", "preparar", "arrancar", "mcode", "--json"])
        self.assertIsNone(preparacion["error"], preparacion)
        salida = smc.despachar(["servidor-motor", "confirmar", "--json-stdin"],
                               _Stdin(json.dumps({"version_contrato": 1, "accion": "arrancar",
                                                  "instancia": "mcode",
                                                  "huella": preparacion["preparacion"]["huella"],
                                                  "forzar": False})))
        self.assertIsNone(salida["error"], salida)
        self.assertIn(("kickstart", "gui/501/org.ejemplo.mcode-servidor"), self.llamadas)

    def test_instancia_sin_servicio_conocido_se_rechaza(self):
        salida = smc.despachar(["servidor-motor", "preparar", "arrancar", "inventada", "--json"])
        self.assertEqual(salida["error"]["codigo"], "instancia")

    def test_accion_no_valida_se_rechaza(self):
        salida = smc.despachar(["servidor-motor", "preparar", "borrar", "mcode", "--json"])
        self.assertEqual(salida["error"]["codigo"], "orden")

    def test_orden_desconocida_se_rechaza(self):
        salida = smc.despachar(["servidor-motor", "eliminar", "--json"])
        self.assertEqual(salida["error"]["codigo"], "orden")


class _Stdin:
    def __init__(self, texto: str):
        self._texto = texto

    def read(self) -> str:
        return self._texto


if __name__ == "__main__":
    unittest.main()


class BloquePuertosMotor(unittest.TestCase):
    """El motor de prueba solo acepta puertos del bloque reservado por la suite, nunca 8890-8899 fijos."""

    def test_validacion_acepta_el_bloque_propio_y_rechaza_el_fijo(self):
        previo = {k: os.environ.get(k) for k in ("GESTOR_PUERTOS_PRUEBA_BASE", "GESTOR_SIMULADO_PUERTO")}
        try:
            os.environ["GESTOR_PUERTOS_PRUEBA_BASE"] = "56700"
            os.environ["GESTOR_SIMULADO_PUERTO"] = "56705"
            self.assertEqual(smc._puerto_simulado(), 56705)
            os.environ["GESTOR_SIMULADO_PUERTO"] = "8899"
            with self.assertRaises(ValueError):
                smc._puerto_simulado()
        finally:
            for clave, valor in previo.items():
                if valor is None:
                    os.environ.pop(clave, None)
                else:
                    os.environ[clave] = valor

    def test_motor_simulado_rechaza_puerto_fuera_del_bloque_sin_abrir_socket(self):
        if not os.environ.get("GESTOR_PRUEBA"):
            self.skipTest("el motor simulado solo existe con GESTOR_PRUEBA")
        binario = _binario_servidor()
        if binario is None:
            self.skipTest("no hay mcode-servidor ejecutable junto a la lib bajo prueba")
        fuera = puertos_prueba.rango().stop  # primer puerto fuera del bloque propio
        r = subprocess.run([sys.executable, str(binario), "--motor-simulado", "--puerto", str(fuera)],
                           capture_output=True, text=True, timeout=30, env=dict(os.environ))
        self.assertEqual(r.returncode, 2, r.stderr)
        self.assertIn("las pruebas usan los puertos", r.stderr)


class MotorAjenoEnElPuerto(_ReservaBloquePuertos, unittest.TestCase):
    """La huella no puede depender de un motor ajeno (otra prueba) escuchando en el puerto.

    Reproduce el intercalado de forma determinista: un servidor extraño responde `/health` en el
    puerto de esta instancia entre preparar y confirmar, y muere antes de confirmar. Sin el
    arreglo, la confirmación rechaza con código «huella».
    """

    @classmethod
    def setUpClass(cls):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            raise unittest.SkipTest("el motor simulado solo existe con GESTOR_PRUEBA")
        cls.reservar_bloque()
        cls.binario = _binario_servidor()
        if cls.binario is None:
            raise unittest.SkipTest("no hay mcode-servidor ejecutable junto a la lib bajo prueba")

    def setUp(self):
        self._previo = {k: os.environ.get(k) for k in
                        ("GESTOR_SIMULADO_PUERTO", "GESTOR_SERVIDOR_SIMULADO_BIN")}
        self._servidor = None
        self.addCleanup(self._restaurar_entorno)
        self.vigilar_simulados_propios()
        self.addCleanup(self._detener_extranjero)
        puerto = _puerto_libre()
        if puerto is None:
            self.skipTest(f"no hay puerto de prueba libre en el bloque {puertos_prueba.rango()}")
        os.environ["GESTOR_SIMULADO_PUERTO"] = str(puerto)
        os.environ["GESTOR_SERVIDOR_SIMULADO_BIN"] = str(self.binario)
        self.puerto = puerto

    def _restaurar_entorno(self):
        for clave, valor in self._previo.items():
            if valor is None:
                os.environ.pop(clave, None)
            else:
                os.environ[clave] = valor

    def _detener_extranjero(self):
        servidor = self._servidor
        if servidor is not None:
            servidor.shutdown()
            servidor.server_close()
            self._servidor = None

    def _arrancar_extranjero(self, cuerpo: bytes):
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)

            def log_message(self, *args):
                return

        servidor = ThreadingHTTPServer(("127.0.0.1", self.puerto), Handler)
        hilo = threading.Thread(target=servidor.serve_forever, daemon=True)
        hilo.start()
        return servidor

    def test_motor_ajeno_no_cambia_la_huella(self):
        cuerpo = json.dumps({"estado": "ok", "motor": "simulado", "modelo": "simulado",
                             "en_vuelo": 0, "version": "1.0.0", "paralelismo": 1,
                             "ttl_s": 300}, ensure_ascii=False).encode("utf-8")

        # 1) Un servidor ajeno responde en el puerto de esta instancia.
        self._servidor = self._arrancar_extranjero(cuerpo)
        preparacion = smc.despachar(["servidor-motor", "preparar", "arrancar", "simulado", "--json"])
        self.assertIsNone(preparacion["error"], preparacion)

        # 2) El ajeno muere entre preparar y confirmar (la otra prueba terminó).
        self._detener_extranjero()

        # 3) Confirmar. Con la huella basada en el estado propio, coincide y ejecuta de verdad.
        salida = smc.despachar(["servidor-motor", "confirmar", "--json-stdin"],
                               _Stdin(_entrada("arrancar", preparacion["preparacion"]["huella"])))
        self.assertIsNone(salida["error"], salida)
        self.assertTrue(salida["resultado"]["cambio"], salida)
        self.assertIsNotNone(smc._salud(self.puerto), "el motor de ESTA instancia debe arrancar")


class HuellaRealConIntruso(unittest.TestCase):
    """Las instancias reales siguen viendo un motor ajeno en el puerto como cambio de estado.

    La guarda de huella es la misma que se usa en producción: si el estado cambia entre
    preparar y confirmar, la confirmación se rechaza. La instancia simulada es la única a la
    que se relaciona con su propio PID; las reales siguen la sonda de salud del puerto.
    """

    def setUp(self):
        if not os.environ.get("GESTOR_PRUEBA") or not rutas.aislado():
            raise unittest.SkipTest("el sandbox del estado necesita GESTOR_PRUEBA")

    def test_huella_real_cambia_con_un_motor_ajeno_en_el_puerto(self):
        alien_body = {"motor": "llama.cpp", "en_vuelo": 0, "version": "1.0.0", "estado": "ok"}
        instancias = {"mcode": {"puerto": 8790, "etiqueta": "org.ejemplo.mcode-servidor", "simulada": False}}
        saludes = [alien_body, None]
        with mock.patch.object(smc, "_instancias", lambda: instancias), \
             mock.patch.object(smc, "_salud", side_effect=lambda p: saludes.pop(0) if saludes else None), \
             mock.patch.object(smc, "_uid", return_value=501), \
             mock.patch.object(smc, "_launchctl", side_effect=lambda plazo, *a: 0), \
             mock.patch.object(smc, "ESPERA_ARRANQUE_S", 0), \
             mock.patch.object(smc, "ESPERA_PARADA_S", 0):
            preparacion = smc.despachar(["servidor-motor", "preparar", "arrancar", "mcode", "--json"])
            self.assertIsNone(preparacion["error"], preparacion)
            realidad = smc.despachar(["servidor-motor", "confirmar", "--json-stdin"],
                                     _Stdin(json.dumps({"version_contrato": 1, "accion": "arrancar",
                                                        "instancia": "mcode",
                                                        "huella": preparacion["preparacion"]["huella"],
                                                        "forzar": False})))
            self.assertEqual(realidad["error"]["codigo"], "huella", realidad)
