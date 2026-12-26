"""Contrato de asignación, pines y proyección de endpoints."""
from __future__ import annotations

import importlib.machinery
import importlib.util
import io
import json
import os
import plistlib
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import averias_motor, app_api, app_api_servicios_estado, endpoints, estado, ejecutar_plan, registro_puertos as rp, rutas


def _cargar_modelos_servicios():
    ruta = Path(__file__).resolve().parents[2] / "bin" / "modelos-servicios"
    cargador = importlib.machinery.SourceFileLoader("modelos_servicios_r360", str(ruta))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
    cargador.exec_module(modulo)
    return modulo


class _LaunchctlDoble:
    """Doble de `subprocess.run` que responde como launchctl leyendo su estado: tras el `bootout` el
    servicio queda descargado, el `bootstrap` lo carga y el `print` confirma lo que está cargado (código
    113, como launchd, si no lo está). Nunca dice «ok» sin mirar su estado."""

    def __init__(self):
        self.cargado = False

    def __call__(self, orden, **kwargs):
        subcomando = orden[1] if len(orden) > 1 else ""
        if subcomando == "bootout":
            self.cargado = False
            return subprocess.CompletedProcess(orden, 0, b"", b"")
        if subcomando == "print":
            if self.cargado:
                return subprocess.CompletedProcess(orden, 0, b"\tstate = = active\n", b"")
            return subprocess.CompletedProcess(orden, 113, b"", b"Could not find service")
        if subcomando == "bootstrap":
            self.cargado = True
            return subprocess.CompletedProcess(orden, 0, b"", b"")
        return subprocess.CompletedProcess(orden, 0, b"", b"")   # mcode-catalogo y otros binarios

class QuienOcupaElPuerto(unittest.TestCase):
    """Un puerto rechazado dice quién lo tiene, y el registro queda como estaba."""

    def setUp(self):
        carpeta = tempfile.TemporaryDirectory(dir=rutas.PRUEBA)
        self.addCleanup(carpeta.cleanup)
        self.ruta = str(Path(carpeta.name) / "servicios.json")
        self.registro = {"modelo-a": {"puerto": 8810, "servicio": rp.PREFIJO + "modelo-a", "puerto_fijo": False},
                         "modelo-b": {"puerto": 8811, "servicio": rp.PREFIJO + "modelo-b", "puerto_fijo": False}}
        Path(self.ruta).write_text(json.dumps(self.registro), encoding="utf-8")

    def _orden(self, valor, *, ident="modelo-a", ocupado=lambda _p: False, propietario=lambda _id, _p: False,
               escucha=None, sincronizar=lambda: True):
        fijar = rp.fijar
        with mock.patch.object(rp, "fijar", lambda ident, puerto: fijar(
                ident, puerto, ruta=self.ruta, ocupado=ocupado, propietario=propietario,
                instancias={"omp": (8900, 8901)})), \
                mock.patch.object(rp, "quien_escucha", return_value=escucha):
            return rp.orden_json(ident, valor, sincronizar=sincronizar)

    def _guardado(self):
        return json.loads(Path(self.ruta).read_text(encoding="utf-8"))

    def test_otro_modelo_un_programa_y_un_proceso_se_nombran(self):
        proceso = {"tipo": "proceso", "id": None, "nombre": "node", "pid": 4242}
        casos = [("8811", {}, {"tipo": "modelo", "id": "modelo-b", "nombre": "modelo-b", "pid": None}),
                 ("8901", {}, {"tipo": "programa", "id": "omp", "nombre": "OMP", "pid": None}),
                 ("8850", {"ocupado": lambda p: p == 8850, "escucha": proceso}, proceso),
                 ("8850", {"ocupado": lambda p: p == 8850}, None)]
        for valor, dobles, esperado in casos:
            with self.subTest(valor=valor, esperado=esperado):
                salida = self._orden(valor, **dobles)
                self.assertEqual(salida["error"]["codigo"], "puerto-ocupado")
                self.assertEqual(salida["ocupado_por"], esperado)
                if esperado:
                    self.assertIn(esperado["nombre"], salida["error"]["mensaje"])
                self.assertIsNone(salida["puerto"])
                self.assertEqual(self._guardado(), self.registro)

    def test_fijar_y_volver_a_automatico(self):
        salida = self._orden("8850")
        self.assertEqual((salida["error"], salida["puerto"], salida["puerto_fijo"]), (None, 8850, True))
        salida = self._orden("auto")
        self.assertEqual((salida["error"], salida["puerto"], salida["puerto_fijo"]), (None, 8850, False))

    def test_un_nombre_que_no_es_de_ningun_modelo_no_se_apunta(self):
        with mock.patch.object(rp, "_del_catalogo", return_value={"modelo-c": {"motor": "mlx"}}):
            salida = self._orden("8850", ident="model-a")
            self.assertEqual((salida["error"]["codigo"], salida["puerto"]), ("valor", None))
            self.assertIn("«model-a» no está en el catálogo", salida["error"]["mensaje"])
            self.assertEqual(self._guardado(), self.registro)
            self.assertEqual(self._orden("8850", ident="modelo-c")["puerto"], 8850)

    def test_los_demas_rechazos_llevan_su_codigo(self):
        activo = {"ocupado": lambda p: p == 8810, "propietario": lambda _id, p: p == 8810}
        self.assertEqual(self._orden("8850", **activo)["error"]["codigo"], "servicio-activo")
        self.assertEqual(self._orden("80")["error"]["codigo"], "valor")
        self.assertEqual(self._orden("ocho")["error"]["codigo"], "valor")
        salida = self._orden("8850", sincronizar=lambda: False)
        self.assertEqual((salida["error"]["codigo"], salida["puerto"]), ("sincronizar", 8850))

    def test_reconoce_de_verdad_al_proceso_que_escucha(self):
        with socket.create_server(("127.0.0.1", 0)) as servidor:
            quien = rp.quien_escucha(servidor.getsockname()[1])
        self.assertEqual((quien["tipo"], quien["pid"]), ("proceso", os.getpid()))
        self.assertTrue(quien["nombre"].lower().startswith("python"))


class PlanificacionPuertos(unittest.TestCase):
    def setUp(self):
        self.catalogo = {"modelo-a": {"motor": "mlx"}}
        self.anterior = {"modelo-a": {"puerto": 8810, "servicio": rp.PREFIJO + "modelo-a"}}

    def test_la_etiqueta_heredada_pasa_a_la_vigente_y_una_elegida_se_conserva(self):
        previos = {"m1": {"puerto": 8810, "servicio": rutas.ETIQUETA_HEREDADA + ".modelo.m1"},
                   "m2": {"puerto": 8811, "servicio": "com.ejemplo.m2"}}
        plan = rp.planificar({"m1": {}, "m2": {}}, previos, ocupado=lambda _: False, propietario=lambda *_: False)
        self.assertEqual({k: (v["servicio"], v["puerto"]) for k, v in plan.items()},
                         {"m1": (rp.PREFIJO + "m1", 8810), "m2": ("com.ejemplo.m2", 8811)})

    def _arrancar(self, registro, *, ident="modelo-a", modelos=None, rango=range(8810, 8815), ocupado=(),
                  propietario=lambda _id, _p: False, **opciones):
        """Lo que deja `preparar_arranque`: el puerto (o el error) y el registro guardado."""
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            ruta = Path(tmp) / "servicios.json"
            ruta.write_text(json.dumps(registro), encoding="utf-8")
            try:
                puerto = rp.preparar_arranque(
                    ident, 8810, catalogo={k: {"motor": "mlx"} for k in modelos or registro}, ruta=str(ruta), rango=rango,
                    ocupado=lambda p: p in ocupado, propietario=propietario,
                    **{"actualizar": lambda: None, **opciones})
            except ValueError as error:
                puerto = error
            return puerto, json.loads(ruta.read_text(encoding="utf-8"))

    @staticmethod
    def _entrada(ident, puerto, fijo=False):
        return {"puerto": puerto, "servicio": rp.PREFIJO + ident, "puerto_fijo": fijo}

    def test_ocupado_ajeno_se_omite_y_se_asigna_otro_libre(self):
        puerto, registro = self._arrancar(self.anterior, ocupado={8810, 8811})
        self.assertEqual(puerto, 8812)
        self.assertEqual(registro, {"modelo-a": self._entrada("modelo-a", 8812)})

    def test_un_puerto_nuevo_nunca_es_el_guardado_de_otro_aunque_este_libre(self):
        # `b` va después y está apagado; `retirado` ya no está en el catálogo.
        registro = {"modelo-a": self._entrada("modelo-a", 8813), "modelo-b": self._entrada("modelo-b", 8810),
                    "retirado": self._entrada("retirado", 8811)}
        puerto, despues = self._arrancar(registro, modelos=("modelo-a", "modelo-b"), ocupado={8813})
        self.assertEqual(puerto, 8812)
        self.assertEqual(despues, {**registro, "modelo-a": self._entrada("modelo-a", 8812)})
        # El plan del catálogo entero tampoco lo da a un modelo que aún no tiene.
        plan = rp.planificar({"aaa": {}, "modelo-b": {}}, registro, rango=range(8810, 8815), ocupado=lambda _p: False,
                             propietario=lambda *_: False)
        self.assertEqual({k: v["puerto"] for k, v in plan.items()}, {"aaa": 8812, "modelo-b": 8810})

    def test_arrancar_uno_ni_mira_ni_cambia_a_los_demas(self):
        registro = {"modelo-a": self._entrada("modelo-a", 8811), "fijado": self._entrada("fijado", 8812, True),
                    "modelo-b": self._entrada("modelo-b", 8810)}
        mirados = []
        puerto, despues = self._arrancar(registro, modelos=(*registro, "-no válido"), ocupado={8810, 8812},
                                         propietario=lambda ident, _p: mirados.append(ident) or False)
        self.assertEqual((puerto, despues, mirados), (8811, registro, []))

    def test_un_puerto_recien_cerrado_esta_libre_y_uno_que_escucha_no(self):
        for anfitrion in ("127.0.0.1", "0.0.0.0"):
            with self.subTest(anfitrion=anfitrion), socket.socket() as servidor:
                servidor.bind((anfitrion, 0))
                servidor.listen(8)
                puerto = servidor.getsockname()[1]
                self.assertTrue(rp.puerto_ocupado(puerto))
                with socket.create_connection(("127.0.0.1", puerto)) as cliente:
                    origen = None
                    while origen != cliente.getsockname():   # antes puede haber una de la comprobación
                        conexion, origen = servidor.accept()
                        conexion.close()   # cierra antes el servidor: su puerto queda en TIME_WAIT
                    cliente.recv(1)
            with socket.socket() as otro, self.assertRaises(OSError):
                otro.bind(("127.0.0.1", puerto))
            self.assertFalse(rp.puerto_ocupado(puerto))

    def test_si_dos_comparten_puerto_lo_deja_el_que_arranca_y_nunca_el_fijado(self):
        registro = {"modelo-a": self._entrada("modelo-a", 8810), "modelo-b": self._entrada("modelo-b", 8810, True)}
        self.assertEqual(self._arrancar(registro)[0], 8811)
        self.assertEqual(self._arrancar(registro, ident="modelo-b")[0], 8810)
        plan = rp.planificar(dict.fromkeys(registro, {}), registro, rango=range(8810, 8815), ocupado=lambda _p: False,
                             propietario=lambda *_: False)
        self.assertEqual({k: v["puerto"] for k, v in plan.items()}, {"modelo-a": 8811, "modelo-b": 8810})

    def test_si_dos_comparten_puerto_sin_fijar_lo_conserva_el_que_lo_usa(self):
        registro = {"modelo-a": self._entrada("modelo-a", 8810), "modelo-b": self._entrada("modelo-b", 8810)}
        plan = rp.planificar(dict.fromkeys(registro, {}), registro, rango=range(8810, 8815),
                             ocupado=lambda p: p == 8810, propietario=lambda ident, _p: ident == "modelo-b")
        self.assertEqual({k: v["puerto"] for k, v in plan.items()}, {"modelo-a": 8811, "modelo-b": 8810})

    def test_deshacer_no_devuelve_un_puerto_que_ya_es_de_otro(self):
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            ruta = str(Path(tmp) / "servicios.json")
            Path(ruta).write_text(json.dumps({"modelo-a": self._entrada("modelo-a", 8810)}), encoding="utf-8")
            sondas = {"ruta": ruta, "ocupado": lambda p: p == 8810, "propietario": lambda *_: False}
            cambio = rp.mover("modelo-a", rango=range(8810, 8815), **sondas)
            rp.preparar_arranque("modelo-b", 8810, catalogo={"modelo-b": {"motor": "mlx"}}, ruta=ruta,
                                 rango=range(8810, 8815), ocupado=lambda _p: False, propietario=lambda *_: False,
                                 actualizar=lambda: None)
            antes = rp.leer(ruta)
            with self.assertRaisesRegex(ValueError, "«modelo-b».*8811"):
                rp.restaurar("modelo-a", cambio["anterior"], cambio["vigente"], ruta=ruta)
            self.assertEqual(rp.leer(ruta), antes)
            # Si además falla la sincronización, el Asistente lo cuenta en vez de romperse.
            with mock.patch.object(rutas, "SERVICIOS", ruta), mock.patch.object(averias_motor, "_sincronizar", lambda: False):
                salida = averias_motor._cambiar_puerto("modelo-a", lambda: cambio)
        self.assertIn("8811", json.dumps(salida, ensure_ascii=False))

    def test_un_motor_que_no_reabre_espera_a_que_el_puerto_se_suelte_o_se_va_a_otro(self):
        registro = {"modelo-a": self._entrada("modelo-a", 8810)}
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            ruta = str(Path(tmp) / "servicios.json")

            def arrancar(motor, veces, fijo=False):
                """Arranca con el 8810 sin soltar durante `veces` comprobaciones; None, siempre."""
                Path(ruta).write_text(json.dumps({"modelo-a": self._entrada("modelo-a", 8810, fijo)}), encoding="utf-8")
                quedan = [veces]

                def sin_soltar(puerto):
                    if puerto != 8810 or quedan[0] == 0:
                        return False
                    quedan[0] = None if veces is None else quedan[0] - 1
                    return True
                with mock.patch.object(rp, "puerto_sin_soltar", sin_soltar), mock.patch.object(rp, "ESPERA_CIERRE_S", 0.6), \
                        mock.patch.object(rp, "puerto_ocupado", lambda _p: False):
                    return rp.preparar_arranque("modelo-a", 8810, catalogo={"modelo-a": {"motor": motor}}, ruta=ruta,
                                                rango=range(8810, 8815), actualizar=lambda: None)
            self.assertEqual(arrancar("qwegn", 2), 8810)
            self.assertEqual(arrancar("qwegn", None), 8811)
            self.assertEqual(arrancar("qwegn", None, fijo=True), 8810)
            self.assertEqual(arrancar("mlx", None), 8810)
        self.assertEqual(self._arrancar(registro)[0], 8810)

    def test_reconoce_al_servidor_de_un_modelo(self):
        spec = {"compartido": {"servicio": "s"}, "ruta": "/pesos/Modelo-A"}
        casos = [(42, True, False, True), (42, False, True, False), (0, True, True, False),
                 (None, False, True, True), (None, True, False, False), (-1, True, True, True), (-1, True, False, None),
                 (42, None, False, None)]
        for pid, escucha, anuncia, esperado in casos:
            with self.subTest(pid=pid, escucha=escucha, anuncia=anuncia), \
                    mock.patch.object(rp, "_pid_del_servicio", return_value=pid), \
                    mock.patch("gestor_modelos.procesos.escucha_el_proceso", return_value=escucha), \
                    mock.patch("gestor_modelos.procesos.oyentes", return_value=[7]), \
                    mock.patch("gestor_modelos.procesos.http_json",
                               return_value={"data": [{"id": "Modelo-A" if anuncia else "otro"}]}):
                self.assertEqual(rp.es_su_servidor("modelo-a", spec, 8810), (esperado, 7 if esperado else None))
                # Otra modalidad vale sin anunciarse solo si launchd dice que no conoce su servicio.
                self.assertEqual(rp.es_su_servidor("modelo-a", spec, 8810, sin_servicio=True)[0],
                                 True if pid is None else esperado)

    def test_el_plan_conserva_un_puerto_ocupado_y_mueve_el_que_quedo_fuera_del_rango(self):
        registro = {"modelo-a": self._entrada("modelo-a", 8810), "modelo-b": self._entrada("modelo-b", 8900),
                    "modelo-c": self._entrada("modelo-c", 8901)}
        plan = rp.planificar(dict.fromkeys(registro, {}), registro, rango=range(8810, 8815),
                             ocupado=lambda p: p in {8810, 8901}, propietario=lambda ident, _p: ident == "modelo-c")
        self.assertEqual({k: v["puerto"] for k, v in plan.items()},
                         {"modelo-a": 8810, "modelo-b": 8811, "modelo-c": 8901})

    def test_dos_arranques_a_la_vez_no_eligen_el_mismo_puerto_ni_se_pisan(self):
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            ruta = str(Path(tmp) / "servicios.json")
            nombres = [f"modelo-{i}" for i in range(8)]
            salida = threading.Barrier(len(nombres))

            def arrancar(ident):
                salida.wait()
                rp.preparar_arranque(ident, 8810, catalogo={n: {"motor": "mlx"} for n in nombres}, ruta=ruta,
                                     rango=range(8810, 8820), ocupado=lambda _p: False, propietario=lambda *_: False,
                                     actualizar=lambda: None)
            hilos = [threading.Thread(target=arrancar, args=(n,)) for n in nombres]
            for hilo in hilos:
                hilo.start()
            for hilo in hilos:
                hilo.join(30)
            registro = json.loads(Path(ruta).read_text(encoding="utf-8"))
        self.assertEqual(sorted(e["puerto"] for e in registro.values()), list(range(8810, 8818)))

    def test_puerto_fijado_se_conserva_si_esta_disponible(self):
        registro = {"modelo-a": self._entrada("modelo-a", 8810, True)}
        self.assertEqual(self._arrancar(registro, ocupado={8811}), (8810, registro))

    def test_pin_ocupado_por_tercero_devuelve_error_sin_adoptarlo(self):
        registro = {"modelo-a": self._entrada("modelo-a", 8810, True)}
        error, despues = self._arrancar(registro, ocupado={8810})
        self.assertIsInstance(error, rp.PuertoFijoOcupado)
        self.assertIn("8810", str(error))
        self.assertEqual(despues, registro)

    def test_el_registro_manda_sobre_la_copia_del_catalogo(self):
        catalogo = {"m1": {"motor": "mlx", "compartido": {"puerto": 8810, "servicio": "s"}},
                    "sin-servicio": {"motor": "mlx"}}
        vigente = rp.con_puertos_vigentes(catalogo, {"m1": self._entrada("m1", 8811), "otro": {"puerto": 1},
                                                     "sin-servicio": self._entrada("sin-servicio", 8812)})
        self.assertEqual(vigente["m1"]["compartido"], self._entrada("m1", 8811))
        self.assertEqual(vigente["sin-servicio"], {"motor": "mlx"})
        self.assertNotIn("otro", vigente)

    def test_solo_reconoce_al_proceso_del_launchagent_que_escucha_en_su_puerto(self):
        from gestor_modelos import procesos

        salida = mock.Mock(stdout='"PID" = 123;')
        with mock.patch.object(rp.subprocess, "run", return_value=salida) as launchctl, \
                mock.patch.object(procesos, "escucha_el_proceso", return_value=True) as listener:
            self.assertTrue(rp.puerto_propietario("modelo-a", 8810))
        self.assertEqual(launchctl.call_args.args[0], ["launchctl", "list", rp.PREFIJO + "modelo-a"])
        listener.assert_called_once_with(8810, 123)

    def test_rango_agotado_es_un_error_accionable(self):
        error, _ = self._arrancar(self.anterior, rango=range(8810, 8812), ocupado={8810, 8811})
        self.assertIsInstance(error, rp.RangoAgotado)
        self.assertIn("8810–8811", str(error))

    def test_arranque_reasigna_y_publica_el_puerto_antes_de_servir(self):
        actualizado = mock.Mock()
        registro = {ident: self._entrada(ident, puerto) for ident, puerto in (("modelo-a", 8810), ("modelo-b", 8811))}
        puerto, despues = self._arrancar(registro, ocupado={8810, 8811}, actualizar=actualizado)
        self.assertEqual(puerto, 8812)
        self.assertEqual({k: v["puerto"] for k, v in despues.items()}, {"modelo-a": 8812, "modelo-b": 8811})
        actualizado.assert_called_once_with()

    def test_sin_poder_rehacer_el_catalogo_el_modelo_arranca_igual(self):
        falla = mock.Mock(side_effect=subprocess.CalledProcessError(3, "mcode-catalogo"))
        with mock.patch.object(sys, "stderr", io.StringIO()) as aviso:
            self.assertEqual(self._arrancar(self.anterior, ocupado={8810}, actualizar=falla)[0], 8811)
        self.assertIn("8811", aviso.getvalue())

    def _sincronizar(self, registro, alterar=None):
        """`modelos-servicios` entero sobre `registro`: el registro, el puerto de cada plist y las órdenes que lanzó.
        `alterar(registro)` hace, en la primera recarga, lo que un arranque que ocurra entretanto."""
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            raiz = Path(tmp)
            catalogo, servicios = raiz / "catalogo.json", raiz / "servicios.json"
            agentes, logs = raiz / "LaunchAgents", raiz / "logs"
            agentes.mkdir()
            catalogo.write_text(json.dumps({"modelos": {ident: {"motor": "mlx"} for ident in registro}}), encoding="utf-8")
            servicios.write_text(json.dumps(registro), encoding="utf-8")
            cli = _cargar_modelos_servicios()
            launchctl, pendiente = _LaunchctlDoble(), [alterar] if alterar else []

            def lanzar(orden, **opciones):
                if orden[1:2] == ["bootout"] and pendiente:
                    datos = json.loads(servicios.read_text(encoding="utf-8"))
                    pendiente.pop()(datos)
                    servicios.write_text(json.dumps(datos), encoding="utf-8")
                return launchctl(orden, **opciones)
            with (mock.patch.object(cli, "CATALOGO", str(catalogo)),
                  mock.patch.object(cli, "SERVICIOS", str(servicios)),
                  mock.patch.object(cli, "AGENTES", str(agentes)),
                  mock.patch.object(cli, "LOGS", str(logs)),
                  mock.patch.object(cli, "H", tmp),
                  # La recarga exige un servicio ocioso; la sonda real de `_en_uso` dependería del estado
                  # de puertos de este Mac (esa decisión la cubre la suite propia con servidores efímeros).
                  mock.patch.object(cli, "_en_uso", return_value=False),
                  mock.patch.object(rp, "rango_configurado", return_value=range(8810, 8814)),
                  mock.patch.object(rp, "puerto_ocupado", side_effect=lambda p: p == 8810),
                  mock.patch.object(rp, "puerto_propietario", return_value=False),
                  mock.patch.object(cli.subprocess, "run", side_effect=lanzar) as ejecutar,
                  mock.patch.object(sys, "argv", ["modelos-servicios"])):
                self.assertEqual(cli.main(), 0)
            plists = {ident: plistlib.loads((agentes / f"{rp.PREFIJO}{ident}.plist").read_bytes())["ProgramArguments"][-1]
                      for ident in registro}
            ordenes = [[str(parte).replace(str(agentes), "AGENTES") for parte in llamada.args[0]]
                       for llamada in ejecutar.call_args_list]
            return json.loads(servicios.read_text(encoding="utf-8")), plists, ordenes

    def test_modelos_servicios_escribe_el_nuevo_puerto_sin_detener_procesos_ajenos(self):
        # Quedó fuera del rango elegido.
        registro, plists, ordenes = self._sincronizar({"modelo-a": self._entrada("modelo-a", 8809)})
        self.assertEqual((registro["modelo-a"]["puerto"], plists["modelo-a"]), (8811, "8811"))
        dominio = f"gui/{os.getuid()}"
        objetivo = f"{dominio}/{rp.PREFIJO}modelo-a"
        # Recarga verificada y en orden: bootout, sondeo de salida con print y bootstrap, con la misma
        # etiqueta en los tres. Sin detener procesos ajenos y regenerando el catálogo.
        self.assertEqual(ordenes[:3], [["launchctl", "bootout", objetivo], ["launchctl", "print", objetivo],
                                       ["launchctl", "bootstrap", dominio, f"AGENTES/{rp.PREFIJO}modelo-a.plist"]])
        self.assertTrue(any(orden[0].endswith("mcode-catalogo") for orden in ordenes))
        self.assertFalse(any(orden[0] in ("kill", "killall", "pkill") for orden in ordenes))

    def test_modelos_servicios_no_deshace_el_puerto_que_un_arranque_cambia_entretanto(self):
        registro, plists, _ = self._sincronizar(
            {"modelo-a": self._entrada("modelo-a", 8809), "modelo-b": self._entrada("modelo-b", 8812)},
            alterar=lambda datos: datos["modelo-b"].update(puerto=8813))
        self.assertEqual({k: v["puerto"] for k, v in registro.items()}, {"modelo-a": 8811, "modelo-b": 8813})
        self.assertEqual(plists, {"modelo-a": "8811", "modelo-b": "8813"})

    def test_cambio_de_pin_se_rechaza_mientras_su_servicio_sigue_activo(self):
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            ruta = Path(tmp) / "servicios.json"
            ruta.write_text(json.dumps(self.anterior), encoding="utf-8")
            with self.assertRaises(rp.ServicioActivo):
                rp.fijar("modelo-a", 8811, ruta=str(ruta), ocupado=lambda p: p == 8810,
                         propietario=lambda ident, puerto: (ident, puerto) == ("modelo-a", 8810))
            guardado = json.loads(ruta.read_text(encoding="utf-8"))
            self.assertEqual(guardado["modelo-a"]["puerto"], 8810)

    def test_el_error_de_escritura_nombra_el_destino(self):
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            carpeta = Path(tmp) / "ajuste"
            carpeta.mkdir()
            destino = carpeta / "servicios.json"
            os.chmod(carpeta, 0o555)
            try:
                with self.assertRaises(PermissionError) as fallo:
                    rp.fijar("modelo-a", 8820, ruta=str(destino), ocupado=lambda _p: False,
                             propietario=lambda _i, _p: False)
            finally:
                os.chmod(carpeta, 0o755)
            self.assertIn(str(destino), str(fallo.exception))

    def test_cambio_de_pin_actualiza_el_registro_y_permite_liberarlo(self):
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            ruta = Path(tmp) / "servicios.json"
            ruta.write_text(json.dumps(self.anterior), encoding="utf-8")
            fijado = rp.fijar("modelo-a", 8811, ruta=str(ruta), ocupado=lambda _p: False,
                              propietario=lambda _id, _p: False)
            self.assertEqual(fijado["puerto"], 8811)
            self.assertTrue(fijado["puerto_fijo"])
            liberado = rp.fijar("modelo-a", None, ruta=str(ruta), ocupado=lambda _p: False,
                                propietario=lambda _id, _p: False)
            self.assertFalse(liberado["puerto_fijo"])

    def test_rango_configurable_se_guarda_en_ajustes_existentes(self):
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            ajustes = Path(tmp) / "gestor.json"
            with mock.patch.object(rutas, "AJUSTES", str(ajustes)):
                self.assertEqual(rp.configurar_rango(8820, 8830), (8820, 8830))
                self.assertEqual(rutas.ajuste("puertos_rango"), [8820, 8830])
                with self.assertRaises(ValueError):
                    rp.configurar_rango(8830, 8820)


class ProyeccionEndpoints(unittest.TestCase):
    def test_estado_de_app_y_asistente_expone_si_el_puerto_esta_fijado(self):
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as tmp:
            ruta = Path(tmp) / "catalogo.json"
            ruta.write_text(json.dumps({"modelos": {"modelo-a": {
                "motor": "mlx", "compartido": {"puerto": 8812,
                "servicio": rp.PREFIJO + "modelo-a", "puerto_fijo": True},
            }}}), encoding="utf-8")
            with mock.patch.object(estado, "CATALOGO", str(ruta)):
                spec = estado.catalogo()["modelo-a"]
        self.assertEqual((spec["puerto"], spec["puerto_fijo"]), (8812, True))
        with mock.patch.object(estado, "catalogo", return_value={"modelo-a": spec}), \
                mock.patch.object(estado, "instancias", return_value={}), \
                mock.patch.object(estado._proc, "escucha", return_value=False), \
                mock.patch.object(estado, "wired_gib", return_value=0), \
                mock.patch.object(estado, "ram_total_gib", return_value=128), \
                mock.patch.object(estado, "opciones_contexto", return_value=[]), \
                mock.patch.object(estado, "_motores_bloqueados", return_value={}), \
                mock.patch("gestor_modelos.catalogo_magnitude.aceleradores", return_value=[]), \
                mock.patch("gestor_modelos.medidas.representativas", return_value={}):
            snapshot = estado.estado_menu()
        with mock.patch.object(app_api_servicios_estado, "_endpoints", return_value=[]), \
                mock.patch.object(app_api_servicios_estado, "_modelos_servicio", return_value=[]):
            api = app_api.estado_app(snapshot=lambda: snapshot,
                                     ahora=lambda: "2026-12-09T00:00:00+00:00",
                                     vigilante_mtime=lambda: None)
        modelo = api["modelos"][0]
        self.assertEqual((modelo["motor"], modelo["puerto"]), ("mlx", 8812))
        self.assertTrue(modelo["puerto_fijo"])

    def test_url_y_estado_fijo_salen_del_registro_actual(self):
        datos = endpoints.descubrir(
            {"modelos": [{"id": "modelo-a", "activo": True}]},
            catalogo={"modelo-a": {"puerto": 8812, "servicio": rp.PREFIJO + "modelo-a",
                                   "compartido": {"puerto": 8812, "puerto_fijo": True}}},
            instancias={}, json_local=lambda *_args: None,
        )
        self.assertEqual(datos, [{"id": "modelo-a", "puerto": 8812,
                                  "base_url": "http://127.0.0.1:8812/v1", "motor": None,
                                  "origen": "propio", "instancia": rp.PREFIJO + "modelo-a",
                                  "puerto_fijo": True}])

    def test_ajustes_tipados_validan_pin_y_cambio_de_rango(self):
        pin = app_api.despachar(["ajuste", "puerto", "modelo-a", "8812"])
        rango = app_api.despachar(["ajuste", "rango-puertos", "8810", "8820"])
        invalido = app_api.despachar(["ajuste", "puerto", "modelo-a", "80"])
        self.assertEqual(pin["estado"], "preparado")
        self.assertEqual(rango["estado"], "preparado")
        self.assertEqual(invalido["estado"], "error")
        self.assertEqual(ejecutar_plan._argv_ajuste("puerto", {"ident": "modelo-a", "puerto": "auto"}),
                         ["puerto", "modelo-a", "auto"])
        self.assertEqual(ejecutar_plan._argv_ajuste("rango-puertos", {"inicio": "8810", "fin": "8820"}),
                         ["puerto", "rango", "8810", "8820"])


if __name__ == "__main__":
    unittest.main()
