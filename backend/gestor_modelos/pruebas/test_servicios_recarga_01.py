"""La recarga de servicios no tumba un modelo en uso y va verificada.

Todo corre aislado: `launchctl` es un binario falso del PATH del sandbox (nunca el de verdad),
el HOME y las raíces son carpetas del sandbox de pruebas, y los puertos son efímeros de
loopback. No se toca ningún LaunchAgent real ni el puerto de ningún servicio real. La prueba
exige casa aislada (GESTOR_PRUEBA): sin aislamiento se niega a correr, porque el vigilante
escribe su log en una ruta derivada de HOME.
"""
from __future__ import annotations

import contextlib
import fcntl
import http.server
import importlib.machinery
import importlib.util
import io
import json
import os
import plistlib
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

from gestor_modelos import rutas
from gestor_modelos import servidor_motor_control as smc

# launchctl falso: registra cada invocación y mantiene qué etiquetas están «cargadas» en un JSON.
# Nunca toca launchd. `FAKE_LAUNCHCTL_CODIGOS` es la secuencia de códigos de salida del bootstrap
# (p. ej. «5,5,0» falla dos veces con 5 y luego carga); se clampa al último para simular fallos
# persistentes. `FAKE_LAUNCHCTL_CODIGO_BOOTOUT` hace fallar el bootout sin descargar la etiqueta.
# `FAKE_LAUNCHCTL_PRINT_FALLA=1`: el bootstrap con 0 registra la etiqueta, pero `print` nunca la
# confirma. `FAKE_LAUNCHCTL_37_CARGA=1`: el bootstrap devuelve 37 y marca la etiqueta como
# cargada, como hace launchd («ya cargado»). `FAKE_LAUNCHCTL_KICKSTART_FALLA=1`: el kickstart
# devuelve 1, como launchd cuando el agente no está cargado (un arranque que launchd no acepta no
# olvida la marca).
LAUNCHCTL_FALSO = r'''#!/usr/bin/env python3
"""launchctl falso de las pruebas: registra invocaciones y marca «cargados»; no toca launchd."""
import json
import os
import sys

ESTADO = os.environ["FAKE_LAUNCHCTL_ESTADO"]
CODIGOS = os.environ.get("FAKE_LAUNCHCTL_CODIGOS", "")
CODIGO_BOOTOUT = int(os.environ.get("FAKE_LAUNCHCTL_CODIGO_BOOTOUT", "0") or 0)
PRINT_FALLA = os.environ.get("FAKE_LAUNCHCTL_PRINT_FALLA", "")
CARGA_37 = os.environ.get("FAKE_LAUNCHCTL_37_CARGA", "")
KICKSTART_FALLA = os.environ.get("FAKE_LAUNCHCTL_KICKSTART_FALLA", "")


def _leer():
    try:
        with open(ESTADO, encoding="utf-8") as f:
            datos = json.load(f)
    except (OSError, ValueError):
        datos = {}
    datos.setdefault("cargados", [])
    datos.setdefault("invocaciones", [])
    datos.setdefault("intentos_bootstrap", 0)
    return datos


def _guardar(datos):
    with open(ESTADO, "w", encoding="utf-8") as f:
        json.dump(datos, f)


def main():
    datos = _leer()
    args = sys.argv[1:]
    if not args:
        return 0
    datos["invocaciones"].append(args)
    _guardar(datos)   # toda invocación queda registrada, también kickstart, print y list
    cmd = args[0]
    if cmd == "bootout":
        if CODIGO_BOOTOUT:
            _guardar(datos)   # registra la invocación aunque el bootout no logre descargar
            return CODIGO_BOOTOUT
        etiqueta = args[-1].rsplit("/", 1)[-1]
        datos["cargados"] = [x for x in datos["cargados"] if x != etiqueta]
        _guardar(datos)
        return 0
    if cmd == "bootstrap":
        etiqueta = os.path.basename(args[-1])
        if etiqueta.endswith(".plist"):
            etiqueta = etiqueta[:-6]
        intentos = datos["intentos_bootstrap"]
        datos["intentos_bootstrap"] = intentos + 1
        _guardar(datos)
        if CARGA_37:
            # launchd devuelve 37 («ya cargado») cuando el servicio ya está cargado: se marca igual.
            codigo = 37
            if etiqueta not in datos["cargados"]:
                datos["cargados"].append(etiqueta)
        else:
            secuencia = [c for c in CODIGOS.split(",") if c]
            codigo = int(secuencia[min(intentos, len(secuencia) - 1)]) if secuencia else 0
            if codigo == 0 and etiqueta not in datos["cargados"]:
                datos["cargados"].append(etiqueta)
        _guardar(datos)
        if codigo:
            sys.stderr.write("launchctl-falso: bootstrap de %s falla con %d\n" % (etiqueta, codigo))
        return codigo
    if cmd == "print":
        if PRINT_FALLA:
            return 1   # el servicio se cargó, pero print no lo confirma
        etiqueta = args[-1].rsplit("/", 1)[-1]
        return 0 if etiqueta in datos["cargados"] else 1
    if cmd == "kickstart":
        if os.environ.get("FAKE_LAUNCHCTL_KICKSTART_EXIGE_REGISTRO"):
            return 0 if args[-1].rsplit("/", 1)[-1] in datos["cargados"] else 113
        return 1 if KICKSTART_FALLA else 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
'''


def _servidor_local(codigo: int = 200, cuerpo: bytes | None = None, espera: float = 0.0):
    """HTTP local que imita el `/health` de un servidor compartido, con respuesta configurable
    (código, cuerpo y espera antes de responder) para probar cómo clasifica la sonda cada caso."""
    if cuerpo is None:
        cuerpo = json.dumps({"status": "ok", "en_vuelo": 0, "kv": {"activas": 0}}).encode()

    class _Manejador(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            if espera:
                time.sleep(espera)
            try:
                self.send_response(codigo)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)
            except OSError:
                pass   # la sonda puede haber cortado (timeout): no es un fallo del servidor

        def log_message(self, *args):
            pass

    return http.server.HTTPServer(("127.0.0.1", 0), _Manejador)


class TestRecargaServicios(unittest.TestCase):
    def setUp(self):
        # Precondición de la suite: casa aislada (GESTOR_PRUEBA). Con `unittest` directo sin
        # aislamiento se omite con motivo en vez de escribir rutas derivadas del HOME real.
        if not rutas.aislado():
            self.skipTest("esta prueba exige casa aislada (GESTOR_PRUEBA): sin aislamiento la "
                          "prueba escribiría en rutas derivadas de HOME")
        self.base = tempfile.mkdtemp(prefix="servicios-recarga-", dir=rutas.PRUEBA)
        self.addCleanup(shutil.rmtree, self.base, True)
        self.casa = os.path.join(self.base, "home")
        self.agentes = os.path.join(self.casa, "Library", "LaunchAgents")
        self.config = os.path.join(self.casa, ".config", "modelos-locales")
        self.logs = os.path.join(self.config, "servicios")
        self.bindir = os.path.join(self.base, "bin")
        for carpeta in (self.agentes, self.logs, self.bindir):
            os.makedirs(carpeta, exist_ok=True)
        # launchctl falso en el PATH del sandbox; su estado va a un JSON del sandbox.
        self.estado = os.path.join(self.base, "launchctl-estado.json")
        falso = os.path.join(self.bindir, "launchctl")
        with open(falso, "w", encoding="utf-8") as f:
            f.write(LAUNCHCTL_FALSO)
        os.chmod(falso, 0o755)
        self.addCleanup(os.environ.pop, "FAKE_LAUNCHCTL_ESTADO", None)
        self.addCleanup(os.environ.pop, "FAKE_LAUNCHCTL_CODIGOS", None)
        self.addCleanup(os.environ.pop, "FAKE_LAUNCHCTL_CODIGO_BOOTOUT", None)
        self.addCleanup(os.environ.pop, "FAKE_LAUNCHCTL_PRINT_FALLA", None)
        self.addCleanup(os.environ.pop, "FAKE_LAUNCHCTL_37_CARGA", None)
        self.addCleanup(os.environ.pop, "FAKE_LAUNCHCTL_KICKSTART_FALLA", None)
        os.environ["FAKE_LAUNCHCTL_ESTADO"] = self.estado
        parche_path = mock.patch.dict(os.environ, {"PATH": self.bindir + os.pathsep + os.environ["PATH"]})
        parche_path.start()
        self.addCleanup(parche_path.stop)
        # rutas.AGENTES al sandbox: lo usan migrar_agente, asegurar_cargado y el vigilante.
        parche_agentes = mock.patch.object(rutas, "AGENTES", self.agentes)
        parche_agentes.start()
        self.addCleanup(parche_agentes.stop)
        # La marca de parada deliberada vive en el sandbox propio de cada prueba: sin
        # residuos entre pruebas y sin tocar la casa real.
        parche_marcas = mock.patch.object(rutas, "PARADAS_DELIBERADAS",
                                          os.path.join(self.base, "paradas-deliberadas.json"))
        parche_marcas.start()
        self.addCleanup(parche_marcas.stop)
        # Catálogo con un modelo propio y servicios.json sembrado en el puerto de prueba, para que
        # el puerto no sea el real (8810) y no se regenere el catálogo (servicios == previos).
        self.catalogo = os.path.join(self.base, "catalogo.json")
        self._escribir_json(self.catalogo, {"modelos": {"flujo": {"motor": "mlx"}}})
        self.servicios = os.path.join(self.config, "servicios.json")

    @staticmethod
    def _escribir_json(ruta, datos):
        with open(ruta, "w", encoding="utf-8") as f:
            json.dump(datos, f, ensure_ascii=False)

    def _estado(self):
        if not os.path.isfile(self.estado):
            return {"cargados": [], "invocaciones": [], "intentos_bootstrap": 0}
        with open(self.estado, encoding="utf-8") as f:
            return json.load(f)

    def _resetear_invocaciones(self):
        datos = self._estado()
        datos["invocaciones"] = []
        self._escribir_json(self.estado, datos)

    def _llamadas(self, comando):
        return [c for c in self._estado()["invocaciones"] if c and c[0] == comando]

    def _cargados(self):
        return self._estado()["cargados"]

    @staticmethod
    def _cargar_script(nombre):
        """Carga un CLI del backend (sin extensión .py) con un loader de fuente explícito."""
        raiz_backend = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        ruta = os.path.join(raiz_backend, "bin", nombre)
        loader = importlib.machinery.SourceFileLoader(f"{nombre.replace('-', '_')}_prueba", ruta)
        mod = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(mod)
        return mod

    def _cargar_servicios(self, puerto):
        """Carga modelos-servicios con raíces del sandbox y siembra servicios.json en `puerto`."""
        mod = self._cargar_script("modelos-servicios")
        mod.CATALOGO = self.catalogo
        mod.SERVICIOS = self.servicios
        mod.LOGS = self.logs
        mod.AGENTES = self.agentes
        mod.LANZADOR = "/bin/false"
        self._escribir_json(self.servicios, {"flujo": {"puerto": puerto,
                                                       "servicio": mod.PREFIJO + "flujo",
                                                       "puerto_fijo": False}})
        # El registro de puertos tiene sus propias pruebas; aquí la recarga se focaliza con el puerto
        # sembrado, que se conserva como el registro conserva un puerto estable propio.
        def _planificar_prueba(catalogo_, anteriores_, **kw):
            resultado, siguiente = {}, 8810
            for ident in sorted(catalogo_):
                previo = anteriores_.get(ident) if isinstance(anteriores_.get(ident), dict) else {}
                puerto_ident = previo.get("puerto")
                if not isinstance(puerto_ident, int) or isinstance(puerto_ident, bool):
                    puerto_ident = siguiente
                siguiente += 1
                resultado[ident] = {"puerto": puerto_ident,
                                    "servicio": previo.get("servicio") or mod.PREFIJO + ident,
                                    "puerto_fijo": False}
            return resultado
        parche_planificar = mock.patch.object(mod.registro_puertos, "planificar", _planificar_prueba)
        parche_planificar.start()
        self.addCleanup(parche_planificar.stop)
        return mod

    def _cargar_vigilante(self):
        """Carga el vigilante con su LOG dentro del sandbox: el vigilante escribe su log en una
        ruta derivada de HOME y, sin este parche, la prueba escribiría en la casa, sea la
        temporal o la real."""
        vg = self._cargar_script("modelos-vigilante")
        parche_log = mock.patch.object(vg, "LOG", os.path.join(self.base, "vigilante.log"))
        parche_log.start()
        self.addCleanup(parche_log.stop)
        return vg

    @staticmethod
    def _puerto_cerrado():
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        puerto = s.getsockname()[1]
        s.close()
        return puerto

    def _servidor_en_hilo(self, **kw):
        """Servidor HTTP local en un hilo, cerrado al terminar la prueba."""
        servidor = _servidor_local(**kw)
        hilo = threading.Thread(target=servidor.serve_forever, daemon=True)
        hilo.start()
        self.addCleanup(lambda: (servidor.shutdown(), servidor.server_close(), hilo.join(timeout=5)))
        return servidor

    # --- 1. Comparación semántica del plist ---------------------------------------------

    def test_plists_equivalentes_ignora_orden_y_formato(self):
        mod = self._cargar_script("modelos-servicios")
        a = plistlib.dumps({"Label": "x", "RunAtLoad": False, "ProcessType": "Interactive"},
                           fmt=plistlib.FMT_XML)
        b = plistlib.dumps({"ProcessType": "Interactive", "RunAtLoad": False, "Label": "x"},
                           fmt=plistlib.FMT_XML)
        self.assertTrue(mod._plists_equivalentes(a, b), "el orden de las claves no es un cambio")
        c = plistlib.dumps({"Label": "x", "RunAtLoad": True, "ProcessType": "Interactive"},
                           fmt=plistlib.FMT_XML)
        self.assertFalse(mod._plists_equivalentes(a, c), "un valor distinto sí es un cambio")

    def test_plist_equivalente_no_provoca_recarga(self):
        puerto = self._puerto_cerrado()
        mod = self._cargar_servicios(puerto)
        ruta = os.path.join(self.agentes, f"{mod.PREFIJO}flujo.plist")
        # Primera pasada: crea el plist y lo carga.
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            mod.main()
        # Reescribe el plist con las claves en otro orden: semánticamente equivalente.
        with open(ruta, "rb") as f:
            datos = plistlib.loads(f.read())
        reorder = {k: datos[k] for k in reversed(list(datos))}
        with open(ruta, "wb") as f:
            f.write(plistlib.dumps(reorder, fmt=plistlib.FMT_XML))
        self._resetear_invocaciones()   # la segunda pasada es la que se evalúa
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            mod.main()
        self.assertEqual(self._llamadas("bootout"), [], "un plist equivalente no se recarga")
        self.assertEqual(self._llamadas("bootstrap"), [], "un plist equivalente no se recarga")

    # --- 2. No interrumpir un modelo en uso ---------------------------------------------

    def test_servicio_ocupado_aplaza_y_no_hace_bootout(self):
        # El servicio reporta una petición en curso: se trata como ocupado y la recarga se
        # aplaza (solo el trabajo en curso o lo desconocido aplaza).
        servidor = self._servidor_en_hilo(
            cuerpo=json.dumps({"status": "ok", "en_vuelo": 1, "kv": {"activas": 0}}).encode())
        puerto = servidor.server_address[1]
        mod = self._cargar_servicios(puerto)
        ruta = os.path.join(self.agentes, f"{mod.PREFIJO}flujo.plist")
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            self.assertEqual(mod.main(), 0)
        self.assertEqual(self._llamadas("bootout"), [],
                         "no se hace bootout de un servicio con trabajo en curso")
        self.assertTrue(os.path.isfile(ruta), "el plist nuevo se escribe aunque se aplaze")
        pendientes = json.load(open(os.path.join(self.logs, "recargas-pendientes.json"),
                                    encoding="utf-8"))
        self.assertIn("flujo", pendientes, "la recarga queda pendiente para la próxima pasada")

    def test_la_etiqueta_heredada_no_se_descarga_mientras_responde(self):
        """Actualizar Brida no corta la respuesta de un servicio con la etiqueta antigua: el relevo espera al reposo."""
        servidor = self._servidor_en_hilo(
            cuerpo=json.dumps({"status": "ok", "en_vuelo": 1, "kv": {"activas": 0}}).encode())
        mod = self._cargar_servicios(servidor.server_address[1])
        etiqueta = mod.PREFIJO + "flujo"
        antigua = rutas.ETIQUETA_HEREDADA + ".modelo.flujo"
        plist_antiguo = os.path.join(self.agentes, antigua + ".plist")
        with open(plist_antiguo, "wb") as f:
            f.write(plistlib.dumps({"Label": antigua}))
        self._escribir_json(self.estado, {"cargados": [antigua], "invocaciones": [], "intentos_bootstrap": 0})
        # En una casa aislada `migrar_agente` no actúa: aquí el HOME y launchctl ya son del sandbox. El auxiliar de
        # volúmenes no se prepara porque el lanzador no es el suyo.
        with mock.patch.object(rutas, "PRUEBA", None), mock.patch.object(rutas, "aislado", lambda: False), \
                mock.patch.object(sys, "argv", ["modelos-servicios"]):
            self.assertEqual(mod.main(), 0)
            self.assertEqual(self._llamadas("bootout"), [], "con una respuesta en curso no se descarga nada")
            self.assertTrue(os.path.isfile(plist_antiguo))
            self.assertEqual(self._cargados(), [antigua])
            servidor.shutdown()
            servidor.server_close()
            self.assertEqual(mod.main(), 0)
        self.assertEqual(self._cargados(), [etiqueta], "en reposo, la etiqueta nueva toma el relevo")
        self.assertFalse(os.path.exists(plist_antiguo))

    def test_recarga_aplazada_se_aplica_cuando_el_servicio_esta_ocioso(self):
        # Primera pasada: el servicio reporta trabajo en curso → la recarga se aplaza.
        servidor = self._servidor_en_hilo(
            cuerpo=json.dumps({"status": "ok", "en_vuelo": 1, "kv": {"activas": 0}}).encode())
        puerto = servidor.server_address[1]
        mod = self._cargar_servicios(puerto)
        etiqueta = mod.PREFIJO + "flujo"
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            mod.main()
        self.assertEqual(self._llamadas("bootout"), [], "trabajo en curso: sin bootout")
        self.assertTrue(os.path.isfile(os.path.join(self.logs, "recargas-pendientes.json")))
        # El servicio queda descargado (se cierra el servidor simulado: puerto cerrado).
        servidor.shutdown()
        servidor.server_close()
        # Segunda pasada: ocioso → se aplica la recarga aplazada.
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            mod.main()
        self.assertGreaterEqual(len(self._llamadas("bootout")), 1, "ocioso: se recarga")
        self.assertIn(etiqueta, self._cargados(), "queda cargado con el plist nuevo")
        self.assertFalse(os.path.isfile(os.path.join(self.logs, "recargas-pendientes.json")),
                         "la recarga pendiente se limpia al aplicarse")

    def test_recarga_aplazada_restaura_el_anterior_si_el_bootstrap_falla(self):
        """La recarga aplazada restaura el plist ANTERIOR (el respaldado en la pasada
        ocupada), nunca el nuevo que ya está en disco."""
        os.environ["FAKE_LAUNCHCTL_CODIGOS"] = "5"   # el bootstrap falla siempre
        servidor = self._servidor_en_hilo(
            cuerpo=json.dumps({"status": "ok", "en_vuelo": 1, "kv": {"activas": 0}}).encode())
        puerto = servidor.server_address[1]
        mod = self._cargar_servicios(puerto)
        etiqueta = mod.PREFIJO + "flujo"
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        anterior = plistlib.dumps({"Label": etiqueta, "ProgramArguments": ["/viejo"],
                                   "RunAtLoad": False}, fmt=plistlib.FMT_XML)
        with open(ruta, "wb") as f:
            f.write(anterior)
        # Primera pasada (ocupado): se escribe el plist nuevo, la recarga queda aplazada y el
        # anterior se respalda.
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            self.assertEqual(mod.main(), 0)
        with open(ruta, "rb") as f:
            self.assertNotEqual(f.read(), anterior, "la pasada ocupada escribe el plist nuevo")
        # El servicio queda descargado (puerto cerrado).
        servidor.shutdown()
        servidor.server_close()
        # Segunda pasada (ocioso): se aplica la recarga aplazada y el bootstrap falla siempre.
        stderr = io.StringIO()
        with mock.patch.object(sys, "argv", ["modelos-servicios"]), \
                contextlib.redirect_stderr(stderr):
            self.assertEqual(mod.main(), 0)
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), anterior,
                             "la recarga aplazada restaura el plist anterior, nunca el nuevo")
        self.assertIn("no se pudo cargar", stderr.getvalue(), "el fallo queda registrado")
        self.assertIn("se restauró el plist anterior", stderr.getvalue(),
                      "el mensaje dice qué se restauró")

    # --- 3. Recarga verificada ----------------------------------------------------------

    def test_bootstrap_falla_dos_veces_con_5_y_luego_funciona(self):
        os.environ["FAKE_LAUNCHCTL_CODIGOS"] = "5,5,0"
        puerto = self._puerto_cerrado()
        mod = self._cargar_servicios(puerto)
        etiqueta = mod.PREFIJO + "flujo"
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            self.assertEqual(mod.main(), 0)
        self.assertIn(etiqueta, self._cargados(), "los reintentos ante el 5 acaban cargando el servicio")
        self.assertGreaterEqual(len(self._llamadas("bootstrap")), 3, "hubo al menos dos reintentos")

    def test_bootstrap_falla_siempre_restaura_el_anterior_y_lo_registra(self):
        os.environ["FAKE_LAUNCHCTL_CODIGOS"] = "5"
        puerto = self._puerto_cerrado()
        mod = self._cargar_servicios(puerto)
        etiqueta = mod.PREFIJO + "flujo"
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        anterior = plistlib.dumps({"Label": etiqueta, "ProgramArguments": ["/anterior"],
                                   "RunAtLoad": False}, fmt=plistlib.FMT_XML)
        with open(ruta, "wb") as f:
            f.write(anterior)
        stderr = io.StringIO()
        with mock.patch.object(sys, "argv", ["modelos-servicios"]), \
                contextlib.redirect_stderr(stderr):
            self.assertEqual(mod.main(), 0)
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), anterior, "si el bootstrap falla siempre, se restaura el anterior")
        self.assertIn("no se pudo cargar", stderr.getvalue(),
                      "el fallo queda registrado con su causa, nunca en silencio")

    def test_bootstrap_cero_que_print_no_confirma_no_da_ok(self):
        """El éxito exige que `launchctl print` confirme la carga. Con bootstrap 0 pero print
        que falla, no hay OK: se restaura el anterior y el motivo se informa («no confirma
        la carga»)."""
        os.environ["FAKE_LAUNCHCTL_PRINT_FALLA"] = "1"
        puerto = self._puerto_cerrado()
        mod = self._cargar_servicios(puerto)
        etiqueta = mod.PREFIJO + "flujo"
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        anterior = plistlib.dumps({"Label": etiqueta, "ProgramArguments": ["/anterior"],
                                   "RunAtLoad": False}, fmt=plistlib.FMT_XML)
        with open(ruta, "wb") as f:
            f.write(anterior)
        stderr = io.StringIO()
        with mock.patch.object(sys, "argv", ["modelos-servicios"]), \
                contextlib.redirect_stderr(stderr):
            self.assertEqual(mod.main(), 0)
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), anterior, "sin confirmación de carga se restaura el anterior")
        self.assertIn("no se pudo cargar", stderr.getvalue(), "el fallo queda registrado")
        self.assertIn("no confirma la carga", stderr.getvalue(),
                      "el motivo dice que launchctl print no confirmó la carga")

    def test_bootstrap_37_persistente_no_da_ok_aunque_print_confirme(self):
        """El 37 («ya cargado») no es señal de éxito por sí solo: el bootstrap debe devolver 0.
        Con el servicio ya cargado y bootstrap 37 persistente, no hay OK y el plist se
        restaura."""
        os.environ["FAKE_LAUNCHCTL_37_CARGA"] = "1"
        puerto = self._puerto_cerrado()
        mod = self._cargar_servicios(puerto)
        etiqueta = mod.PREFIJO + "flujo"
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        anterior = plistlib.dumps({"Label": etiqueta, "ProgramArguments": ["/anterior"],
                                   "RunAtLoad": False}, fmt=plistlib.FMT_XML)
        with open(ruta, "wb") as f:
            f.write(anterior)
        # El servicio ya está cargado con el plist anterior.
        datos = self._estado()
        datos["cargados"].append(etiqueta)
        self._escribir_json(self.estado, datos)
        stderr = io.StringIO()
        with mock.patch.object(sys, "argv", ["modelos-servicios"]), \
                contextlib.redirect_stderr(stderr):
            self.assertEqual(mod.main(), 0)
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), anterior, "el 37 no confirma el éxito: se restaura el anterior")
        self.assertIn("no se pudo cargar", stderr.getvalue(), "el fallo queda registrado")
        self.assertIn("código 37", stderr.getvalue(), "el motivo conserva la causa del 37")

    def test_bootout_fallido_no_da_ok_si_el_servicio_sigue_cargado(self):
        """Un bootout fallido con el servicio todavía cargado no da OK: se informa como
        fallo, no se toca el plist y la recarga queda pendiente."""
        os.environ["FAKE_LAUNCHCTL_CODIGO_BOOTOUT"] = "1"   # el bootout no logra descargar
        puerto = self._puerto_cerrado()
        mod = self._cargar_servicios(puerto)
        etiqueta = mod.PREFIJO + "flujo"
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        anterior = plistlib.dumps({"Label": etiqueta, "ProgramArguments": ["/anterior"],
                                   "RunAtLoad": False}, fmt=plistlib.FMT_XML)
        with open(ruta, "wb") as f:
            f.write(anterior)
        # El servicio está cargado con el plist anterior.
        datos = self._estado()
        datos["cargados"].append(etiqueta)
        self._escribir_json(self.estado, datos)
        stderr = io.StringIO()
        with mock.patch.object(sys, "argv", ["modelos-servicios"]), \
                contextlib.redirect_stderr(stderr):
            self.assertEqual(mod.main(), 0)
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), anterior, "un bootout fallido no escribe el plist nuevo")
        self.assertIn("no se pudo descargar", stderr.getvalue(), "el bootout fallido se informa")
        self.assertIn(etiqueta, self._cargados(), "el servicio sigue cargado")
        self.assertEqual(self._llamadas("bootstrap"), [],
                         "no se recarga sin que el servicio haya salido")
        pendientes = json.load(open(os.path.join(self.logs, "recargas-pendientes.json"),
                                    encoding="utf-8"))
        self.assertIn("flujo", pendientes, "la recarga queda pendiente y se reintenta")

    def test_bootout_fallido_por_no_estar_cargado_carga_igual(self):
        """Si el bootout falla porque el servicio no estaba cargado, el sondeo lo confirma y
        el bootstrap carga igual: el código se comprueba, pero una carga legítima no se bloquea."""
        os.environ["FAKE_LAUNCHCTL_CODIGO_BOOTOUT"] = "1"
        puerto = self._puerto_cerrado()
        mod = self._cargar_servicios(puerto)
        etiqueta = mod.PREFIJO + "flujo"
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            self.assertEqual(mod.main(), 0)
        self.assertIn(etiqueta, self._cargados(), "el servicio se carga aunque el bootout falle")

    # --- 3b. La sonda de ocupado ----------------------------------------

    def test_en_uso_solo_el_descanso_o_el_puerto_cerrado_es_ocioso(self):
        """Solo el puerto cerrado o un `/health` sano sin trabajo en curso son ocioso (un servicio
        sano y ocioso se recarga en el momento). Un 500, un JSON roto, un timeout o un informe
        sin campos de actividad, con el puerto abierto, son ocupado o desconocido y aplazan la
        recarga."""
        mod = self._cargar_script("modelos-servicios")
        self.assertFalse(mod._en_uso(self._puerto_cerrado()), "puerto cerrado: ocioso")
        servidor = self._servidor_en_hilo()   # cuerpo sano: en_vuelo 0 y kv.activas 0
        self.assertFalse(mod._en_uso(servidor.server_address[1]),
                         "servicio sano y ocioso: ocioso")
        servidor = self._servidor_en_hilo(
            cuerpo=json.dumps({"en_vuelo": 1, "kv": {"activas": 0}}).encode())
        self.assertTrue(mod._en_uso(servidor.server_address[1]),
                        "una petición en curso: ocupado")
        servidor = self._servidor_en_hilo(
            cuerpo=json.dumps({"en_vuelo": 0, "kv": {"activas": 2}}).encode())
        self.assertTrue(mod._en_uso(servidor.server_address[1]),
                        "entradas KV activas: ocupado")
        servidor = self._servidor_en_hilo(cuerpo=json.dumps({"status": "ok"}).encode())
        self.assertTrue(mod._en_uso(servidor.server_address[1]),
                        "informe sin campos de actividad: no se prueba el descanso → ocupado")
        servidor = self._servidor_en_hilo(codigo=500)
        self.assertTrue(mod._en_uso(servidor.server_address[1]),
                        "un 500 con el puerto abierto: ocupado")
        servidor = self._servidor_en_hilo(cuerpo=b"esto-no-es-json")
        self.assertTrue(mod._en_uso(servidor.server_address[1]),
                        "un JSON roto con el puerto abierto: desconocido → ocupado")
        servidor = self._servidor_en_hilo(espera=1.0)
        with mock.patch.object(mod, "TIMEOUT_SALUD_S", 0.3):
            self.assertTrue(mod._en_uso(servidor.server_address[1]),
                            "un timeout con el puerto abierto: desconocido → ocupado")

    def test_servicio_sano_ocioso_se_recarga_en_el_momento(self):
        """Un servicio sano y ocioso — `/health` con cero peticiones en vuelo y cero entradas KV
        activas — se recarga en el momento, sin aplazamiento."""
        servidor = self._servidor_en_hilo()   # cuerpo sano: en_vuelo 0 y kv.activas 0
        puerto = servidor.server_address[1]
        mod = self._cargar_servicios(puerto)
        etiqueta = mod.PREFIJO + "flujo"
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            self.assertEqual(mod.main(), 0)
        self.assertGreaterEqual(len(self._llamadas("bootout")), 1,
                                "un servicio sano y ocioso se recarga en el momento")
        self.assertGreaterEqual(len(self._llamadas("bootstrap")), 1,
                                "un servicio sano y ocioso se recarga en el momento")
        self.assertIn(etiqueta, self._cargados(), "el servicio queda cargado")
        self.assertFalse(os.path.isfile(os.path.join(self.logs, "recargas-pendientes.json")),
                         "un servicio sano y ocioso no se aplaza")

    def test_health_fallando_con_puerto_abierto_no_se_recarga(self):
        """Un /health que falla con el puerto abierto no se recarga: el plist queda pendiente
        y no se hace bootout."""
        servidor = self._servidor_en_hilo(codigo=500)
        puerto = servidor.server_address[1]
        mod = self._cargar_servicios(puerto)
        ruta = os.path.join(self.agentes, f"{mod.PREFIJO}flujo.plist")
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            self.assertEqual(mod.main(), 0)
        self.assertEqual(self._llamadas("bootout"), [],
                         "un /health fallido con el puerto abierto no se trata como ocioso")
        self.assertTrue(os.path.isfile(ruta), "el plist nuevo se escribe aunque se aplaze")
        pendientes = json.load(open(os.path.join(self.logs, "recargas-pendientes.json"),
                                    encoding="utf-8"))
        self.assertIn("flujo", pendientes, "la recarga queda pendiente")

    # --- 3c. Parada deliberada del usuario ------------------------------

    def test_parada_deliberada_no_se_recarga_ni_se_vuelve_a_cargar(self):
        """El sincronizador: un servicio parado a propósito ni se recarga ni se vuelve a
        cargar hasta que el usuario lo vuelva a arrancar; el cambio queda pendiente."""
        puerto = self._puerto_cerrado()
        mod = self._cargar_servicios(puerto)
        etiqueta = mod.PREFIJO + "flujo"
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        # Primera pasada: crea el plist y lo carga.
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            mod.main()
        self.assertIn(etiqueta, self._cargados(), "el servicio queda cargado")
        # El usuario lo para a propósito: el agente queda descargado y la marca en el estado.
        datos = self._estado()
        datos["cargados"] = [x for x in datos["cargados"] if x != etiqueta]
        self._escribir_json(self.estado, datos)
        rutas.marcar_parada_deliberada(etiqueta)
        # El catálogo cambia el plist del servicio parado.
        with open(ruta, "wb") as f:
            f.write(plistlib.dumps({"Label": etiqueta, "ProgramArguments": ["/otro"],
                                    "RunAtLoad": False}, fmt=plistlib.FMT_XML))
        self._resetear_invocaciones()
        # Segunda pasada: ni se recarga ni se vuelve a cargar; el cambio queda pendiente.
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            mod.main()
        self.assertEqual(self._llamadas("bootout"), [], "un servicio parado a propósito no se toca")
        self.assertEqual(self._llamadas("bootstrap"), [],
                         "un servicio parado a propósito no se vuelve a cargar")
        with open(ruta, "rb") as f:
            self.assertIn(b"/otro", f.read(), "el plist del servicio parado no se sobrescribe")
        pendientes = json.load(open(os.path.join(self.logs, "recargas-pendientes.json"),
                                    encoding="utf-8"))
        self.assertIn("flujo", pendientes, "el cambio espera al arrancarlo de nuevo")
        # El usuario lo vuelve a arrancar: la marca se olvida y la recarga pendiente se aplica.
        rutas.olvidar_parada_deliberada(etiqueta)
        self._resetear_invocaciones()
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            mod.main()
        self.assertGreaterEqual(len(self._llamadas("bootstrap")), 1,
                                "al arrancarlo de nuevo, la recarga pendiente se aplica")
        self.assertIn(etiqueta, self._cargados(), "el servicio queda cargado con el plist nuevo")

    def test_parada_deliberada_se_marca_al_parar_el_servicio(self):
        """La parada que el usuario pide queda marcada en el estado de Brida (la escribe la orden
        real de parar — `_actuar` con acción «parar» —, con el agente descargado), y la
        autorreparación no revive el servicio hasta que el usuario lo vuelva a arrancar. La
        marca no la pone `_parar`: la pone quien pide la parada."""
        servidor = self._servidor_en_hilo()
        puerto = servidor.server_address[1]
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        datos = {"puerto": puerto, "etiqueta": etiqueta, "simulada": False}
        plazo = smc._Plazo(10)
        resumen = smc._resumen("flujo", datos)
        huella = smc._huella("parar", "flujo", resumen)
        llamadas = []

        def launchctl_falso(plazo_, *args):
            llamadas.append(args)
            if args[0] == "bootout":
                servidor.shutdown()
                servidor.server_close()
            return 0

        with mock.patch.object(smc, "_pedir_parada", lambda nombre, plazo: None), \
                mock.patch.object(smc, "ESPERA_PARADA_S", 0.3), \
                mock.patch.object(smc, "_launchctl", launchctl_falso):
            resultado = smc._actuar({"accion": "parar", "huella": huella}, "flujo", datos, plazo)
        self.assertEqual(resultado["estado"], "ok", "la parada descarga el agente y queda parada")
        self.assertTrue(resultado["resultado"]["cambio"], "el servicio cambió de estado")
        self.assertIn(("bootout", f"gui/{os.getuid()}/{etiqueta}"), llamadas)
        self.assertTrue(rutas.hay_parada_deliberada(etiqueta),
                        "la parada deliberada queda marcada en el estado de Brida")
        # La autorreparación respeta la marca: el servicio no se revive.
        vg = self._cargar_vigilante()
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        with open(ruta, "wb") as f:
            f.write(plistlib.dumps({"Label": etiqueta}, fmt=plistlib.FMT_XML))
        cat = {"flujo": {"propio": True, "servicio": etiqueta, "puerto": puerto}}
        self.assertEqual(vg.reparar_no_cargados(cat), [], "la parada deliberada no se revive")
        self.assertEqual(self._llamadas("bootstrap"), [], "no se vuelve a cargar")
        self.assertNotIn(etiqueta, self._cargados(), "el servicio sigue descargado")

    def test_reiniciar_con_arranque_fallido_no_deja_marca(self):
        """Un reinicio cuyo arranque falla no deja marca de parada deliberada: `_parar` no
        la marca; la pone solo la parada explícita del usuario. El servicio queda caído
        pero no es una parada deliberada, y la autorreparación puede revivirlo."""
        servidor = self._servidor_en_hilo()   # /health sano: el servicio está activo
        puerto = servidor.server_address[1]
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        datos = {"puerto": puerto, "etiqueta": etiqueta, "simulada": False}
        plazo = smc._Plazo(10)
        resumen = smc._resumen("flujo", datos)
        self.assertTrue(resumen["activa"], "el servicio está activo para la prueba")
        huella = smc._huella("reiniciar", "flujo", resumen)
        llamadas = []

        def launchctl_falso(plazo_, *args):
            llamadas.append(args)
            if args[0] == "bootout":
                servidor.shutdown()
                servidor.server_close()
            return 1 if args[0] == "kickstart" else 0

        with mock.patch.object(smc, "_pedir_parada", lambda nombre, plazo: None), \
                mock.patch.object(smc, "ESPERA_PARADA_S", 0.3), \
                mock.patch.object(smc, "_launchctl", launchctl_falso):
            resultado = smc._actuar({"accion": "reiniciar", "huella": huella}, "flujo", datos, plazo)
        self.assertEqual(resultado["estado"], "error", "el arranque después del reinicio falla")
        self.assertEqual(resultado["error"]["codigo"], "arranque")
        self.assertFalse(rutas.hay_parada_deliberada(etiqueta),
                         "un reinicio con arranque fallido no deja marca de parada deliberada")
        # La autorreparación revive el servicio caído: no es una parada deliberada.
        vg = self._cargar_vigilante()
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        with open(ruta, "wb") as f:
            f.write(plistlib.dumps({"Label": etiqueta}, fmt=plistlib.FMT_XML))
        cat = {"flujo": {"propio": True, "servicio": etiqueta, "puerto": puerto}}
        self.assertEqual(vg.reparar_no_cargados(cat), ["flujo"], "la autorreparación lo revive")
        self.assertIn(etiqueta, self._cargados(), "queda cargado")

    def test_conmutar_con_arranque_fallido_no_deja_marca(self):
        """Una conmutación de versión cuyo arranque falla no deja marca de parada
        deliberada y la autorreparación puede revivir el servicio."""
        servidor = self._servidor_en_hilo()
        puerto = servidor.server_address[1]
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        datos = {"puerto": puerto, "etiqueta": etiqueta, "simulada": False}
        plazo = smc._Plazo(10)
        resumen = smc._resumen("flujo", datos)
        huella = smc._huella_conmutar("flujo", "v2", resumen)
        versiones = {"version_activa": "v1", "versiones": [{"id": "v1"}, {"id": "v2"}],
                     "conmutable": True}
        llamadas = []

        def launchctl_falso(plazo_, *args):
            llamadas.append(args)
            if args[0] == "bootout":
                servidor.shutdown()
                servidor.server_close()
            return 1 if args[0] == "kickstart" else 0

        with mock.patch.object(smc, "_pedir_parada", lambda nombre, plazo: None), \
                mock.patch.object(smc, "ESPERA_PARADA_S", 0.3), \
                mock.patch.object(smc, "_launchctl", launchctl_falso), \
                mock.patch.object(smc.ajustes, "versiones", lambda inst, simulada, motor: versiones), \
                mock.patch.object(smc.ajustes, "conmutar", lambda *a, **k: None):
            resultado = smc._actuar_conmutar({"accion": "conmutar", "instancia": "flujo",
                                              "destino": "v2", "huella": huella}, "flujo", datos, plazo)
        self.assertEqual(resultado["estado"], "error", "el arranque de la versión nueva falla")
        self.assertEqual(resultado["error"]["codigo"], "arranque")
        self.assertFalse(rutas.hay_parada_deliberada(etiqueta),
                         "una conmutación con arranque fallido no deja marca de parada deliberada")
        vg = self._cargar_vigilante()
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        with open(ruta, "wb") as f:
            f.write(plistlib.dumps({"Label": etiqueta}, fmt=plistlib.FMT_XML))
        cat = {"flujo": {"propio": True, "servicio": etiqueta, "puerto": puerto}}
        self.assertEqual(vg.reparar_no_cargados(cat), ["flujo"], "la autorreparación lo revive")

    def test_desactivar_auto_arranque_deja_parada_deliberada(self):
        """Al desactivar el auto-arranque con el servicio en marcha, la parada queda
        marcada (el usuario lo para a propósito) y la autorreparación no lo revive."""
        servidor = self._servidor_en_hilo()
        puerto = servidor.server_address[1]
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        datos = {"puerto": puerto, "etiqueta": etiqueta, "simulada": False}

        def launchctl_falso(plazo_, *args):
            if args[0] == "bootout":
                servidor.shutdown()
                servidor.server_close()
            return 0

        with mock.patch.object(smc, "_datos_de", lambda nombre: datos), \
                mock.patch.object(smc, "_pedir_parada", lambda nombre, plazo: None), \
                mock.patch.object(smc, "ESPERA_PARADA_S", 0.3), \
                mock.patch.object(smc, "_launchctl", launchctl_falso), \
                mock.patch.object(smc.ajustes, "guardar_auto",
                                  lambda inst, auto, **kw: {"arranque": False}), \
                mock.patch.object(smc, "_ficha_de", lambda nombre, datos_: {}):
            resultado = smc.guardar_auto({"version_contrato": 1, "instancia": "flujo",
                                          "auto": {"arranque": False}, "aplicar": True})
        self.assertEqual(resultado["estado"], "ok", "la parada se aplicó")
        self.assertTrue(resultado["aplicado"], "la parada se aplicó")
        self.assertTrue(rutas.hay_parada_deliberada(etiqueta),
                        "desactivar el auto-arranque deja la parada deliberada marcada")

    def test_arrancar_de_usuario_olvida_la_parada_deliberada(self):
        """Cuando el usuario vuelve a arrancar el servicio, la parada deliberada queda
        olvidada y la autorreparación vuelve a poder repararlo."""
        servidor = self._servidor_en_hilo()
        puerto = servidor.server_address[1]
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        rutas.marcar_parada_deliberada(etiqueta)
        datos = {"puerto": puerto, "etiqueta": etiqueta, "simulada": False}
        plazo = smc._Plazo(10)
        with mock.patch.object(smc, "_launchctl", lambda plazo_, *args: 0):
            motivo = smc._arrancar("flujo", datos, plazo)
        self.assertIsNone(motivo, "el arranque funciona")
        self.assertFalse(rutas.hay_parada_deliberada(etiqueta),
                         "el usuario lo volvió a arrancar: la marca se olvida")

    def test_parada_pedida_respeta_la_parada_deliberada_persistente(self):
        """El vigilante de instancias no relanza un servicio que la persona paró a
        propósito, aunque su marca de proceso (.parada) ya no exista."""
        os.makedirs(os.path.dirname(rutas.INSTANCIAS), exist_ok=True)
        self._escribir_json(rutas.INSTANCIAS, {"mcode": {"puerto": 8790, "backend": 8791}})
        self.assertFalse(smc._parada_pedida("mcode"), "sin parada pedida: se relanza")
        rutas.marcar_parada_deliberada(smc._etiqueta("mcode"))
        self.assertTrue(smc._parada_pedida("mcode"), "la parada deliberada persistente se respeta")
        self.assertFalse(smc._parada_pedida("simulado"), "la instancia simulada nunca se cuenta")

    # --- 4. Autorreparación del vigilante ------------------------------------------------

    def test_el_vigilante_recarga_un_servicio_descargado(self):
        """Una caída no deliberada (plist presente pero no cargado, sin parada deliberada) sí
        la repara la autorreparación; la parada deliberada no se revive (prueba vecina)."""
        puerto = self._puerto_cerrado()
        vg = self._cargar_vigilante()
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        with open(ruta, "wb") as f:
            f.write(plistlib.dumps({"Label": etiqueta}, fmt=plistlib.FMT_XML))
        cat = {"flujo": {"propio": True, "servicio": etiqueta, "puerto": puerto}}
        reparados = vg.reparar_no_cargados(cat)
        self.assertEqual(reparados, ["flujo"], "el vigilante devuelve el servicio reparado")
        self.assertEqual(len(self._llamadas("bootstrap")), 1, "vuelve a cargar el servicio descargado")
        self.assertIn(etiqueta, self._cargados(), "queda cargado")

    def test_autorreparacion_no_revive_una_parada_deliberada(self):
        """Una parada deliberada del usuario no la revive la autorreparación; una caída
        no deliberada sí (prueba vecina:
        test_el_vigilante_recarga_un_servicio_descargado)."""
        puerto = self._puerto_cerrado()
        vg = self._cargar_vigilante()
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        with open(ruta, "wb") as f:
            f.write(plistlib.dumps({"Label": etiqueta}, fmt=plistlib.FMT_XML))
        rutas.marcar_parada_deliberada(etiqueta)
        cat = {"flujo": {"propio": True, "servicio": etiqueta, "puerto": puerto}}
        reparados = vg.reparar_no_cargados(cat)
        self.assertEqual(reparados, [], "la parada deliberada no se revive")
        self.assertEqual(self._llamadas("bootstrap"), [], "no se vuelve a cargar")
        self.assertNotIn(etiqueta, self._cargados(), "el servicio sigue descargado")

    def test_vigilar_repara_el_servicio_descargado_antes_de_vigilar_servicios(self):
        """La autorreparación está cableada en vigilar() y ocurre antes de vigilar_servicios
        (antes de cualquier aviso): cuando vigilar_servicios se llama, el bootstrap de la
        reparación ya ocurrió."""
        puerto = self._puerto_cerrado()
        vg = self._cargar_vigilante()
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        with open(ruta, "wb") as f:
            f.write(plistlib.dumps({"Label": etiqueta}, fmt=plistlib.FMT_XML))
        cat = {"flujo": {"propio": True, "servicio": etiqueta, "puerto": puerto}}
        # El resto de la pasada se inactiva: la prueba comprueba solo el cableado de la
        # autorreparación y nada de lo que vigilar() hace después debe tocar nada real.
        orden = []

        def vigilar_servicios_grabado(est, _cat):
            orden.append(len(self._llamadas("bootstrap")))

        inertes = [
            (vg, "ESTADO", os.path.join(self.base, "vigilante-estado.json")),
            (vg.mc, "CATALOGO", self.catalogo),
            (vg.mc, "catalogo", lambda: cat),
            (vg.mc, "estado", lambda: {"sueltos": []}),
            (vg, "vigilar_servicios", vigilar_servicios_grabado),
            (vg, "revisar_almacenamiento", lambda _cat: {
                "troncal": None, "nombre": "almacén", "inventario": None,
                "disco": None, "versiones": None, "hub_accesible": True}),
            (vg, "detectar_hf", lambda _cat: []),
            (vg, "revisar_salud", lambda *a, **k: None),
            (vg, "vigilar_documentos", lambda *a, **k: None),
            (vg, "extras_v2", lambda *a, **k: None),
            (vg, "extras_uso", lambda *a, **k: None),
            (vg, "vigilar_splash", lambda *a, **k: None),
            (vg, "vigilar_pruebas_pesadas", lambda *a, **k: None),
            (vg, "vigilar_comparativas", lambda *a, **k: None),
        ]
        with contextlib.ExitStack() as pila:
            for obj, nombre, valor in inertes:
                pila.enter_context(mock.patch.object(obj, nombre, valor))
            pila.enter_context(mock.patch("gestor_modelos.avisos.migrar_heredados"))
            pila.enter_context(mock.patch("gestor_modelos.avisos.reconciliar"))
            pila.enter_context(mock.patch("gestor_modelos.guardia_agentes.revisar", return_value=[]))
            pila.enter_context(mock.patch("gestor_modelos.servicios_externos.inventariar",
                                           return_value=None))
            vg.vigilar(ahora=False)
        self.assertEqual(orden, [1],
                         "el bootstrap de la autorreparación ocurre antes de vigilar_servicios")
        self.assertIn(etiqueta, self._cargados(), "el servicio descargado queda recargado")


    # --- 5. Todo arranque pedido olvida la marca --------------------------------

    def test_arranque_por_uso_real_olvida_la_parada_deliberada(self):
        """Cualquier arranque pedido por el uso real olvida la parada deliberada. Los dos kickstart
        bajo demanda de mcode-servidor (recuperar un modelo perdido y encender el servidor
        dedicado) pasan por la función común de olvido."""
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        # 1. recuperar_compartido: el modelo perdido se recupera y la marca se olvida.
        servidor = self._servidor_en_hilo(cuerpo=json.dumps({"data": [{"id": "flujo"}]}).encode())
        puerto = servidor.server_address[1]
        mod = self._cargar_script("mcode-servidor")
        mod.gestor.catalogo = {"flujo": {"compartido": {"servicio": etiqueta, "puerto": puerto},
                                         "espera_s": 3}}
        rutas.marcar_parada_deliberada(etiqueta)
        self.assertTrue(mod.recuperar_compartido("flujo", "modelo perdido"),
                        "el servidor dedicado recupera el modelo")
        self.assertFalse(rutas.hay_parada_deliberada(etiqueta),
                         "el arranque por uso real olvida la parada deliberada")
        self.assertGreaterEqual(len(self._llamadas("kickstart")), 1, "hizo kickstart bajo demanda")
        # 2. _usar_externo: el servidor dedicado apagado se enciende bajo demanda y olvida la marca.
        puerto_cerrado = self._puerto_cerrado()
        mod.gestor.backend_pid = None
        rutas.marcar_parada_deliberada(etiqueta)
        spec = {"compartido": {"servicio": etiqueta, "puerto": puerto_cerrado}, "espera_s": 1}
        mod.gestor.catalogo = {"flujo": spec}
        encendido, _mensaje = mod.gestor._usar_externo("flujo", spec, puerto_cerrado)
        self.assertFalse(encendido, "el puerto cerrado no responde: el servidor no llega a arrancar")
        self.assertFalse(rutas.hay_parada_deliberada(etiqueta),
                         "el encendido bajo demanda olvida la parada deliberada")

    def test_el_uso_vuelve_a_registrar_un_servicio_que_launchd_perdio(self):
        """macOS retira los servicios registrados desde una aplicación al cerrarla: el primer
        mensaje al modelo lo registra otra vez y lo enciende, sin intervención de nadie."""
        os.environ["FAKE_LAUNCHCTL_KICKSTART_EXIGE_REGISTRO"] = "1"
        self.addCleanup(os.environ.pop, "FAKE_LAUNCHCTL_KICKSTART_EXIGE_REGISTRO", None)
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        mod = self._cargar_script("mcode-servidor")
        mod.gestor.backend_pid = None
        puerto = self._puerto_cerrado()
        spec = {"compartido": {"servicio": etiqueta, "puerto": puerto}, "espera_s": 1}
        # Sin plist no hay nada que registrar: se dice el motivo en vez de agotar la espera.
        encendido, mensaje = mod.gestor._usar_externo("flujo", spec, puerto)
        self.assertFalse(encendido)
        self.assertIn("falta su archivo", mensaje)
        with open(os.path.join(self.agentes, f"{etiqueta}.plist"), "wb") as f:
            f.write(plistlib.dumps({"Label": etiqueta}, fmt=plistlib.FMT_XML))
        mod.gestor._usar_externo("flujo", spec, puerto)
        self.assertIn(etiqueta, self._cargados(), "el servicio vuelve a estar registrado")
        self.assertEqual(self._llamadas("kickstart")[-1][-1].rsplit("/", 1)[-1], etiqueta,
                         "tras registrarlo, lo enciende")

    def test_arranque_por_modelos_control_olvida_la_parada_deliberada(self):
        """El arranque pedido por el usuario (modelos-control cargar) olvida la parada
        deliberada; si launchd no acepta el arranque, la marca queda (el servicio no
        arrancó)."""
        mc = self._cargar_script("modelos-control")
        puerto = self._puerto_cerrado()
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        mc.catalogo = lambda: {"flujo": {"propio": True, "servicio": etiqueta, "puerto": puerto,
                                         "espera_s": 1}}
        rutas.marcar_parada_deliberada(etiqueta)
        mc.cargar("flujo")
        self.assertFalse(rutas.hay_parada_deliberada(etiqueta),
                         "el arranque pedido por el usuario olvida la parada deliberada")
        self.assertGreaterEqual(len(self._llamadas("kickstart")), 1, "hizo kickstart")
        # Si launchd no acepta el arranque, la parada deliberada queda.
        os.environ["FAKE_LAUNCHCTL_KICKSTART_FALLA"] = "1"
        self.addCleanup(os.environ.pop, "FAKE_LAUNCHCTL_KICKSTART_FALLA", None)
        rutas.marcar_parada_deliberada(etiqueta)
        mc.cargar("flujo")
        self.assertTrue(rutas.hay_parada_deliberada(etiqueta),
                        "un arranque que launchd no acepta no olvida la marca")

    def test_cargar_desde_el_menu_sigue_al_modelo_que_cambia_de_puerto(self):
        mc = self._cargar_script("modelos-control")
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        nuevo = self._servidor_en_hilo(cuerpo=b"{}").server_address[1]
        spec = {"propio": True, "servicio": etiqueta, "puerto": self._puerto_cerrado(), "espera_s": 2}
        with mock.patch.object(rutas, "SERVICIOS", os.path.join(self.base, "registro-de-puertos.json")), \
                mock.patch.object(mc, "catalogo", lambda: {"flujo": spec}), \
                contextlib.redirect_stdout(io.StringIO()) as salida:
            with open(rutas.SERVICIOS, "w", encoding="utf-8") as f:
                json.dump({"flujo": {"puerto": nuevo, "servicio": etiqueta, "puerto_fijo": False}}, f)
            mc.cargar("flujo")
        self.assertIn("encendido", salida.getvalue())
        self.assertEqual(spec["puerto"], nuevo, "la petición que lo calienta va al puerto nuevo")

    # --- 6. Escrituras atómicas de la marca --------------------------------------------------

    def _tomar_cerrojo(self, ruta):
        """Toma un cerrojo flock desde OTRO proceso y devuelve cómo soltarlo: los escritores
        concurrentes reales (el servidor y el sincronizador) son procesos distintos, y así se
        reproduce la contención real (el flock sí contendía también dentro del mismo proceso con
        dos open() distintos; la prueba usa procesos como los escritores reales)."""
        codigo = ("import fcntl, sys, time\n"
                  "fh = open(sys.argv[1], 'a+', encoding='utf-8')\n"
                  "fcntl.flock(fh.fileno(), fcntl.LOCK_EX)\n"
                  "print('tomado', flush=True)\n"
                  "time.sleep(30)\n")
        proc = subprocess.Popen([sys.executable, "-c", codigo, ruta],
                                stdout=subprocess.PIPE, text=True)
        linea = proc.stdout.readline()
        self.assertEqual(linea.strip(), "tomado", "el proceso externo no pudo tomar el cerrojo")

        def soltar():
            if proc.poll() is None:
                proc.terminate()
            proc.wait()
            if proc.stdout is not None and not proc.stdout.closed:
                proc.stdout.close()

        self.addCleanup(soltar)
        return soltar

    def test_marcas_de_parada_esperan_el_cerrojo(self):
        """Marcar y olvidar son lectura-modificación-escritura atómica. Con otro escritor
        tomando el cerrojo, esperan: la marca no se pisa ni se pierde."""
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        soltar = self._tomar_cerrojo(rutas._ruta_cerrojo_paradas())
        hecho = threading.Event()

        def marcar():
            rutas.marcar_parada_deliberada(etiqueta)
            hecho.set()

        hilo = threading.Thread(target=marcar, daemon=True)
        hilo.start()
        self.assertFalse(hecho.wait(0.5), "marcar espera el cerrojo de marcas")
        self.assertFalse(rutas.hay_parada_deliberada(etiqueta),
                         "la marca no se escribe mientras el cerrojo está tomado")
        soltar()
        hilo.join(timeout=60)
        self.assertTrue(hecho.is_set(), "al liberarse el cerrojo, marcar completa")
        self.assertTrue(rutas.hay_parada_deliberada(etiqueta), "la marca queda escrita")
        # olvidar espera el mismo cerrojo.
        soltar = self._tomar_cerrojo(rutas._ruta_cerrojo_paradas())
        hecho2 = threading.Event()

        def olvidar():
            rutas.olvidar_parada_deliberada(etiqueta)
            hecho2.set()

        hilo2 = threading.Thread(target=olvidar, daemon=True)
        hilo2.start()
        self.assertFalse(hecho2.wait(0.5), "olvidar espera el cerrojo de marcas")
        self.assertTrue(rutas.hay_parada_deliberada(etiqueta),
                        "la marca sigue mientras el cerrojo está tomado")
        soltar()
        hilo2.join(timeout=60)
        self.assertTrue(hecho2.is_set(), "al liberarse el cerrojo, olvidar completa")
        self.assertFalse(rutas.hay_parada_deliberada(etiqueta), "olvidar borra la marca")

    # --- 7. Cerrojo del servicio: un ciclo en curso no se tumba -------------------------

    def test_reparacion_se_salta_un_servicio_con_ciclo_en_curso(self):
        """Con el cerrojo del servicio tomado (un arranque o una recarga en curso), la
        autorreparación no carga el plist y lo reintenta en la pasada siguiente."""
        puerto = self._puerto_cerrado()
        vg = self._cargar_vigilante()
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        ruta = os.path.join(self.agentes, f"{etiqueta}.plist")
        with open(ruta, "wb") as f:
            f.write(plistlib.dumps({"Label": etiqueta}, fmt=plistlib.FMT_XML))
        cat = {"flujo": {"propio": True, "servicio": etiqueta, "puerto": puerto}}
        soltar = self._tomar_cerrojo(rutas.ruta_cerrojo_servicio(etiqueta))
        self.assertEqual(vg.reparar_no_cargados(cat), [],
                         "con el cerrojo tomado, la reparación no carga el plist")
        self.assertEqual(self._llamadas("bootstrap"), [], "no se vuelve a cargar")
        soltar()
        self.assertEqual(vg.reparar_no_cargados(cat), ["flujo"], "la pasada siguiente sí repara")
        self.assertIn(etiqueta, self._cargados(), "queda cargado")

    def test_sincronizador_aplaza_un_servicio_que_esta_arrancando(self):
        """Con el cerrojo del servicio tomado (un arranque en curso), el sincronizador no hace
        bootout: la recarga queda pendiente para la pasada siguiente."""
        puerto = self._puerto_cerrado()
        mod = self._cargar_servicios(puerto)
        etiqueta = mod.PREFIJO + "flujo"
        soltar = self._tomar_cerrojo(rutas.ruta_cerrojo_servicio(etiqueta))
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            self.assertEqual(mod.main(), 0)
        self.assertEqual(self._llamadas("bootout"), [],
                         "no se descarga un servicio que está arrancando")
        self.assertEqual(self._llamadas("bootstrap"), [], "no se recarga")
        pendientes = json.load(open(os.path.join(self.logs, "recargas-pendientes.json"),
                                    encoding="utf-8"))
        self.assertIn("flujo", pendientes, "la recarga queda pendiente")
        soltar()
        with mock.patch.object(sys, "argv", ["modelos-servicios"]):
            mod.main()
        self.assertGreaterEqual(len(self._llamadas("bootout")), 1,
                                "ocioso y sin cerrojo: la recarga pendiente se aplica")
        self.assertIn(etiqueta, self._cargados(), "el servicio queda cargado")

    # --- 8. Arranque del gestor: cerrojo y olvido temprano ----------

    def _sonda_cerrojo(self, ruta):
        """Sonda externa de un cerrojo: OTRO proceso intenta `flock LOCK_EX|LOCK_NB` (sin
        bloquear) y devuelve «OCUPADO» o «LIBRE». Como los escritores concurrentes reales son
        procesos distintos, la sonda comprueba desde fuera del proceso."""
        codigo = ("import fcntl, sys\n"
                  "fh = open(sys.argv[1], 'a+', encoding='utf-8')\n"
                  "try:\n"
                  "    fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)\n"
                  "    print('LIBRE', flush=True)\n"
                  "except BlockingIOError:\n"
                  "    print('OCUPADO', flush=True)\n")
        r = subprocess.run([sys.executable, "-c", codigo, ruta],
                           capture_output=True, text=True, timeout=10)
        self.assertEqual(r.returncode, 0, "la sonda del cerrojo no pudo ejecutarse")
        return r.stdout.strip()

    def test_arranque_sostiene_el_cerrojo_del_servicio(self):
        """`_arrancar` toma el cerrojo del servicio desde el primer launchctl hasta el final de
        la espera: dentro de un `_esperar` falso, una sonda externa ve el cerrojo OCUPADO (el
        sincronizador no puede hacer bootout de un servicio que está arrancando, aunque el
        arranque venga del gestor o del menú)."""
        puerto = self._puerto_cerrado()
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        datos = {"puerto": puerto, "etiqueta": etiqueta, "simulada": False}
        plazo = smc._Plazo(10)
        sondas = []

        def esperar_falso(puerto_, en_marcha, segundos, plazo_):
            # Durante la espera (launchd ya aceptó el kickstart), la sonda externa comprueba
            # el cerrojo del servicio.
            sondas.append(self._sonda_cerrojo(rutas.ruta_cerrojo_servicio(etiqueta)))
            return True

        with mock.patch.object(smc, "_launchctl", lambda plazo_, *args: 0), \
                mock.patch.object(smc, "_esperar", esperar_falso):
            motivo = smc._arrancar("flujo", datos, plazo)
        self.assertIsNone(motivo, "el arranque funciona")
        self.assertEqual(sondas, ["OCUPADO"],
                         "dentro de la espera el cerrojo del servicio está tomado")
        self.assertEqual(self._sonda_cerrojo(rutas.ruta_cerrojo_servicio(etiqueta)), "LIBRE",
                         "al terminar el arranque el cerrojo queda libre")

    def test_arranque_con_ciclo_en_curso_da_motivo_visible(self):
        """Si el cerrojo no queda libre (otro arranque o una recarga en curso),
        `_arrancar` devuelve un motivo visible en español en vez de que
        `ServicioEnCurso` salga sin motivo."""
        puerto = self._puerto_cerrado()
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        datos = {"puerto": puerto, "etiqueta": etiqueta, "simulada": False}
        plazo = smc._Plazo(10)
        soltar = self._tomar_cerrojo(rutas.ruta_cerrojo_servicio(etiqueta))
        with mock.patch.object(rutas, "CERROJO_ARRANQUE_S", 0.3):
            motivo = smc._arrancar("flujo", datos, plazo)
        soltar()
        self.assertIsNotNone(motivo, "con un ciclo en curso el arranque no continúa")
        self.assertIn("arrancándose", motivo, "el motivo es visible en español")
        self.assertIn(etiqueta, motivo, "el motivo dice qué servicio está en curso")

    def test_arranque_aceptado_olvida_la_marca_antes_de_la_espera(self):
        """La parada deliberada se olvida justo cuando launchd acepta el arranque, antes de la
        espera al puerto: si el puerto tarda en responder, la marca ya se fue y la
        autorreparación puede volver a reparar el servicio caído."""
        puerto = self._puerto_cerrado()
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        rutas.marcar_parada_deliberada(etiqueta)
        datos = {"puerto": puerto, "etiqueta": etiqueta, "simulada": False}
        plazo = smc._Plazo(10)
        with mock.patch.object(smc, "_launchctl", lambda plazo_, *args: 0), \
                mock.patch.object(smc, "_esperar", lambda p, em, s, pl: False):
            motivo = smc._arrancar("flujo", datos, plazo)
        self.assertIsNotNone(motivo, "el puerto no respondió: el arranque fracasa")
        self.assertIn("no respondió", motivo)
        self.assertFalse(rutas.hay_parada_deliberada(etiqueta),
                         "launchd aceptó el arranque: la marca se olvida antes de la espera")

    # --- 9. Notas -----------------------------------------

    def test_descargar_de_usuario_marca_la_parada_deliberada(self):
        """Descargar es acción del usuario: apaga su servidor propio y deja la parada
        deliberada marcada, como la parada explícita del gestor. La parada de soltar y
        reposo (automáticos) no marca."""
        mc = self._cargar_script("modelos-control")
        puerto = self._puerto_cerrado()
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        mc.catalogo = lambda: {"flujo": {"propio": True, "servicio": etiqueta, "puerto": puerto}}
        mc.instancias = lambda: {}
        mc.servidores = lambda: []   # sin procesos reales que escanear ni cerrar
        mc.descargar("flujo")
        self.assertTrue(rutas.hay_parada_deliberada(etiqueta),
                        "descargar deja la parada deliberada marcada")
        self.assertGreaterEqual(len(self._llamadas("kill")), 1,
                                "apagó el servicio con launchctl kill")
        # parar_servicio a pelo (como lo llamarían soltar y reposo) no marca.
        otra = rutas.ETIQUETA + ".modelo.otra"
        mc.parar_servicio(otra, None)
        self.assertFalse(rutas.hay_parada_deliberada(otra),
                         "la parada automática (soltar/reposo) no marca")

    def test_launchctl_se_resuelve_por_path(self):
        """`_launchctl` no fija `/bin/launchctl`: resuelve `launchctl` por PATH, así el
        launchctl falso del sandbox se usa sin tocar el launchd real."""
        codigo = smc._launchctl(smc._Plazo(5), "kickstart", f"gui/{os.getuid()}/prueba-no-real")
        self.assertEqual(codigo, 0, "el launchctl falso del PATH responde 0")
        self.assertGreaterEqual(len(self._llamadas("kickstart")), 1,
                                "la invocación fue al launchctl falso del PATH, no al del sistema")

    def test_marcas_ilegibles_se_muestran_en_los_tres_llamadores(self):
        """Las rutas de error de parar, autoarranque y CLI muestran causa sin traceback."""
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        servidor = self._servidor_en_hilo()
        datos = {"puerto": servidor.server_address[1], "etiqueta": etiqueta, "simulada": False}
        resumen = smc._resumen("flujo", datos)
        def launchctl_falso(plazo, *args):
            if args[0] == "bootout":
                servidor.shutdown()
                servidor.server_close()
            return 0
        with mock.patch.object(smc, "_pedir_parada", lambda *a: None), \
                mock.patch.object(smc, "ESPERA_PARADA_S", 0.3), \
                mock.patch.object(smc, "_launchctl", launchctl_falso), \
                mock.patch.object(rutas, "marcar_parada_deliberada",
                                  side_effect=rutas.MarcasIlegibles("JSON truncado")):
            resultado = smc._actuar({"accion": "parar", "huella": smc._huella("parar", "flujo", resumen)},
                                    "flujo", datos, smc._Plazo(10))
        self.assertEqual(resultado["estado"], "error")
        self.assertIn("JSON truncado", resultado["error"]["mensaje"])

        cli = self._cargar_script("modelos-control")
        stderr = io.StringIO()
        with mock.patch.object(cli._rutas, "marcar_parada_deliberada",
                               side_effect=cli._rutas.MarcasIlegibles("JSON truncado")), \
                contextlib.redirect_stderr(stderr):
            completado = cli.parar_servicio(etiqueta, None, marcar=True)
        self.assertFalse(completado)
        self.assertIn("JSON truncado", stderr.getvalue())

        servidor_auto = self._servidor_en_hilo()
        datos_auto = {"puerto": servidor_auto.server_address[1], "etiqueta": etiqueta, "simulada": False}
        def launchctl_auto(plazo, *args):
            if args[0] == "bootout":
                servidor_auto.shutdown()
                servidor_auto.server_close()
            return 0
        with mock.patch.object(smc, "_datos_de", lambda nombre: datos_auto), \
                mock.patch.object(smc, "_pedir_parada", lambda *a: None), \
                mock.patch.object(smc, "ESPERA_PARADA_S", 0.3), \
                mock.patch.object(smc, "_launchctl", launchctl_auto), \
                mock.patch.object(smc.ajustes, "guardar_auto", lambda *a, **kw: {"arranque": False}), \
                mock.patch.object(smc, "_ficha_de", lambda *a: {}), \
                mock.patch.object(rutas, "marcar_parada_deliberada",
                                  side_effect=rutas.MarcasIlegibles("JSON truncado")):
            resultado_auto = smc.guardar_auto({"version_contrato": 1, "instancia": "flujo",
                                                "auto": {"arranque": False}, "aplicar": True})
        self.assertEqual(resultado_auto["estado"], "error")
        self.assertIn("JSON truncado", resultado_auto["error"]["mensaje"])

    def test_recargas_pendientes_se_escriben_atomicamente(self):
        mod = self._cargar_script("modelos-servicios")
        mod.LOGS = self.logs
        ruta = mod._ruta_recargas()
        with open(ruta, "w", encoding="utf-8") as f:
            f.write('{"anterior": true}')
        reemplazar = mod.os.replace
        def fallo_reemplazo(origen, destino):
            self.assertTrue(os.path.isfile(origen), "el JSON completo se escribe en .tmp antes del replace")
            self.assertEqual(destino, ruta)
            raise OSError("fallo simulado al reemplazar")
        with mock.patch.object(mod.os, "replace", side_effect=fallo_reemplazo):
            with self.assertRaisesRegex(OSError, "fallo simulado"):
                mod._guardar_pendientes({"nueva": True})
        with open(ruta, encoding="utf-8") as f:
            self.assertEqual(json.load(f), {"anterior": True}, "el fichero previo se conserva ante fallo")
        self.assertFalse(os.path.exists(ruta + ".tmp"), "el temporal se limpia")
        with mock.patch.object(mod.os, "replace", wraps=reemplazar) as spy:
            mod._guardar_pendientes({"nueva": True})
        spy.assert_called_once()
        with open(ruta, encoding="utf-8") as f:
            self.assertEqual(json.load(f), {"nueva": True})

    def test_un_json_roto_no_se_sobrescribe(self):
        """Un fichero de marcas ilegible no se sobrescribe: conserva lo que contiene en vez
        de perder todas las marcas. La escritura sana es atómica (.tmp + os.replace) y no
        deja temporales."""
        etiqueta = rutas.ETIQUETA + ".modelo.flujo"
        with open(rutas.PARADAS_DELIBERADAS, "w", encoding="utf-8") as f:
            f.write('{"ai.gestor-modelos-app.modelo.otra": 1733644800.0, truncado')
        with open(rutas.PARADAS_DELIBERADAS, "rb") as f:
            antes = f.read()
        with self.assertRaises(rutas.MarcasIlegibles):
            rutas.marcar_parada_deliberada(etiqueta)
        with open(rutas.PARADAS_DELIBERADAS, "rb") as f:
            self.assertEqual(f.read(), antes, "un JSON roto no borra las demás marcas")
        # La escritura sana sí funciona y no deja el .tmp: marca y olvido atómicos.
        os.remove(rutas.PARADAS_DELIBERADAS)
        rutas.marcar_parada_deliberada(etiqueta)
        self.assertTrue(rutas.hay_parada_deliberada(etiqueta), "la marca sana se escribe")
        self.assertFalse(os.path.exists(rutas.PARADAS_DELIBERADAS + ".tmp"),
                         "la escritura atómica no deja temporales")


if __name__ == "__main__":
    unittest.main()