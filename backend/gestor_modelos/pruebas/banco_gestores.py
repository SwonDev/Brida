# portabilidad: fixture sintético — modelos, puertos y programas inventados
"""Banco para probar los gestores entre sí: dos instancias de verdad por HTTP («mcode» y «omp»), los servicios de los
modelos en un tercer estado, como en su propio proceso, y motores simulados. No toca launchd ni los gestores del Mac."""
from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from gestor_modelos.pruebas import _parches_motores as parches_motores

INTERNO = os.environ.get("BANCO_GESTORES_INTERNO") == "1"
LIB = Path(os.environ.get("GESTOR_LIB") or Path(__file__).resolve().parents[2])
NOMBRES = {"alfa-7b": "Alfa 7B", "beta-9b": "Beta 9B", "gamma-3b": "Gamma 3B", "delta-2b": "Delta 2B"}
RUTAS = ("/v1/chat/completions", "/v1/completions", "/v1/responses", "/v1/messages")

# De un servicio dice lo que haya en `dice.<servicio>`: un PID, «tarda» o «falla».
LAUNCHCTL = """#!/bin/sh
[ -e 'FALSOS/parados' ] && { echo '{}'; exit 0; }
[ -e "FALSOS/dice.$2" ] || exit 113
read -r dicho < "FALSOS/dice.$2"
case "$dicho" in
    tarda) exec /bin/sleep 30 ;;
    falla) echo 'Input/output error' >&2; exit 5 ;;
    *) printf '{\\n\\t"PID" = %s;\\n};\\n' "$dicho" ;;
esac
"""

interna = unittest.skipUnless(INTERNO, "se ejecuta en el HOME temporal de su subproceso")


def pasar(caso: unittest.TestCase, modulo: str, clases: tuple[str, ...]) -> None:
    """Pasa cada clase en su proceso, su HOME y su estado, a la vez: casi todo el tiempo es esperar plazos."""
    from gestor_modelos import rutas
    from gestor_modelos.pruebas import entorno
    with tempfile.TemporaryDirectory(prefix="banco-gestores-", dir=rutas.NVME_PRUEBAS) as temporal:
        procesos = {}
        for clase in clases:
            casa, tmp = Path(temporal, clase, "casa"), Path(temporal, clase, "tmp")
            casa.mkdir(parents=True)
            tmp.mkdir()
            procesos[clase] = subprocess.Popen(
                [sys.executable, "-W", "ignore::ResourceWarning", "-m", "unittest", f"{modulo}.{clase}", "-v"], cwd=LIB,
                env=entorno.entorno_aislado(
                    sandbox=str(casa.parent), HOME=str(casa), TMPDIR=str(tmp), GESTOR_LIB=str(LIB),
                    BANCO_GESTORES_INTERNO="1", BRIDA_IDIOMA_ORDEN="es", PYTHONDONTWRITEBYTECODE="1"),
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        for clase, proceso in procesos.items():
            with caso.subTest(clase=clase):
                salida, _ = proceso.communicate(timeout=150)
                caso.assertEqual(proceso.returncode, 0, salida[-20000:])
                caso.assertRegex(salida, r"Ran [1-9]\d* tests?")


class Motor:
    """Un servidor de modelo simulado. Sin `slots` no declara su actividad, como la mayoría de los motores."""

    def __init__(self, caso: unittest.TestCase, ident: str, encendido: bool = True, slots: bool = False):
        self.al_apagarse = lambda: None
        self.ident, self.encendido, self.slots = ident, encendido, slots
        self.ocupado_hasta = 0.0   # hasta cuándo dice en `/slots` que responde
        self.tarda = 0.0           # lo que tarda en contestar a un GET
        self.callado = False       # no dice qué modelo sirve
        self.piensa = 0.0          # lo que tarda en responder a una petición
        self.acaba = threading.Event()   # la prueba puede hacer que responda ya
        self.respondiendo, self.cortadas, self.atendidas = 0, 0, 0
        motor = self

        class Manejador(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def _contestar(self, codigo: int, cuerpo) -> None:
                datos = json.dumps(cuerpo).encode()
                try:
                    self.send_response(codigo)
                    self.send_header("Content-Length", str(len(datos)))
                    self.end_headers()
                    self.wfile.write(datos)
                except OSError:
                    pass   # quien preguntaba se cansó de esperar

            def do_GET(self):
                time.sleep(motor.tarda)
                if not motor.encendido:
                    return self._contestar(503, {})
                if self.path == "/slots":
                    if not motor.slots:
                        return self._contestar(404, {})
                    return self._contestar(200, [{"is_processing": time.monotonic() < motor.ocupado_hasta}])
                self._contestar(200, {"status": "ok", **({} if motor.callado else {"data": [{"id": motor.ident}]})})

            def do_POST(self):
                self.rfile.read(int(self.headers.get("Content-Length") or 0))
                motor.respondiendo += 1
                motor.atendidas += 1
                motor.acaba.wait(motor.piensa)
                motor.respondiendo -= 1
                self._contestar(200, {"de": motor.ident})

        self.servidor = ThreadingHTTPServer(("127.0.0.1", 0), Manejador)
        self.puerto = self.servidor.server_port
        threading.Thread(target=self.servidor.serve_forever, daemon=True).start()
        caso.addCleanup(self.servidor.server_close)
        caso.addCleanup(self.servidor.shutdown)

    @property
    def encendido(self) -> bool:
        return self._encendido

    @encendido.setter
    def encendido(self, si: bool) -> None:
        self._encendido = si
        if not si:
            self.al_apagarse()

    def apagar(self) -> None:
        self.cortadas += self.respondiendo or time.monotonic() < self.ocupado_hasta
        self.encendido = False


def _modulo(instancia: str, nombre: str):
    os.environ["MODELOS_INSTANCIA"] = instancia
    cargador = importlib.machinery.SourceFileLoader(nombre, str(LIB / "bin/mcode-servidor"))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
    cargador.exec_module(modulo)
    return modulo


class ConGestores(unittest.TestCase):
    """Alfa encendido; Beta y Gamma, apagados, y los tres con servicio. En la memoria cabe uno. No tiene pruebas propias."""

    PLAZO = 1.5

    @classmethod
    def setUpClass(cls):
        # `launchctl list` falso: no conoce ningún servicio, salvo que la prueba diga que están parados o lo que dice de uno.
        falsos = Path(os.environ["TMPDIR"], "falsos")
        falsos.mkdir()
        cls.parados, cls.falsos = falsos / "parados", falsos
        (falsos / "launchctl").write_text(LAUNCHCTL.replace("FALSOS", str(falsos)))
        (falsos / "launchctl").chmod(0o755)
        os.environ["PATH"] = f"{falsos}:/usr/bin:/bin"
        Path.home().joinpath(".minimax").mkdir()
        sys.path.insert(0, str(LIB))
        cls.servicio = _modulo("mcode", "banco_servicio")
        cls.gestores = {nombre: _modulo(nombre, f"banco_{nombre}") for nombre in ("mcode", "omp")}
        cls.m, cls.omp = cls.gestores["mcode"], cls.gestores["omp"]
        cls.puertos = {}
        for nombre, modulo in cls.gestores.items():
            servidor = ThreadingHTTPServer(("127.0.0.1", 0), modulo.Handler)
            servidor.daemon_threads = True
            servidor.block_on_close = False
            cls.puertos[nombre] = servidor.server_port
            threading.Thread(target=servidor.serve_forever, daemon=True).start()
            cls.addClassCleanup(servidor.server_close)
            cls.addClassCleanup(servidor.shutdown)

    def setUp(self):
        from gestor_modelos import convivencia, estado
        self.parados.unlink(missing_ok=True)
        for dicho in self.falsos.glob("dice.*"):
            dicho.unlink()
        for ruta in (convivencia._ruta(), convivencia._ruta_cargando()):
            Path(ruta).unlink(missing_ok=True)
        self.motores = {i: Motor(self, i, encendido=i == "alfa-7b", slots=False) for i in ("alfa-7b", "beta-9b", "gamma-3b")}
        self.alfa, self.beta, self.gamma = self.motores.values()
        for motor in self.motores.values():
            motor.al_apagarse = self._olvidar_procesos
        self.propios: dict[str, float] = {}   # los GiB del modelo propio que tiene cargado cada programa
        self.apagados, self.registro, self.protegidos, self.tarda_en_arrancar = [], [], set(), 0.0
        self.catalogo = {i: {
            "motor": "llamacpp", "contexto": 4096, "pesos_gib": 60, "medir": False, "espera_s": 60,
            "compartido": {"puerto": m.puerto, "servicio": f"ai.prueba.{i}"}} for i, m in self.motores.items()}
        nombres = Path(os.environ["TMPDIR"], "catalogo.json")
        nombres.write_text(json.dumps({"modelos": {i: {"nombre": n} for i, n in NOMBRES.items()}}))
        self.enterContext(mock.patch.object(estado, "CATALOGO", str(nombres)))
        instancias = {n: {"puerto": p, "backend": 1} for n, p in self.puertos.items()}
        for modulo in (self.servicio, *self.gestores.values()):
            self._preparar(modulo, instancias)

    def _preparar(self, m, instancias: dict) -> None:
        g = m.gestor
        g.catalogo, g.backend_modelo, g.backend_externo = self.catalogo, None, False
        g.respuestas.clear()
        g.comprobados.clear()
        g.kv = m.PresupuestoKV(g.conviven, g.es_dedicado)
        from gestor_modelos.pruebas import entorno
        for objeto, nombre, doble in (
            (m, "OCIOSO_PARA_CAMBIAR_S", self.PLAZO), (m, "_RAM_GIB", 128.0), (m, "WIRED_TECHO_GIB", 85.3),
            (m, "TECHO_WIRED_RESULTANTE_GIB", 104.0), (m, "_detener_servicio", self._detener), (m, "wired_gib", self._wired),
            (m, "INSTANCIAS", instancias), (m, "log", self.registro.append), (m, "_servicios_imagen", lambda: []),
            (m, "_cancelar_prueba_de_motor", lambda: None), (m, "esperar_apps_que_liberan", lambda _s: None),
            (m, "_anotar_huella_puerto", lambda *_a, **_k: None), (m, "registrar_uso", lambda *_a: None),
            (m, "preparar_orden_backend", lambda *_a: ["/usr/bin/true"]), (m, "otros_llama_servers", lambda: []),
            (m, "exec_backend", lambda _o, _s, ident: setattr(self.motores[ident], "encendido", True)),
            (m.servicio_launchd, "encender", self._encender), (g, "refrescar_catalogo", lambda: None),
            (m.modalidades, "sin_protegidos", lambda activos: [a for a in activos if a[2] not in self.protegidos]),
        ):
            if objeto is m:
                self.enterContext(entorno.sustituir_en_modulos(m, nombre, doble))
            else:
                self.enterContext(parches_motores.parchear(objeto, nombre, doble))

    def _launchd_dice(self, ident: str, dicho) -> None:
        (self.falsos / f"dice.ai.prueba.{ident}").write_text(f"{dicho}\n")

    def _olvidar_procesos(self) -> None:
        """Los motores son de este proceso, que sigue vivo y escuchando: uno de verdad se habría ido."""
        for modulo in self.gestores.values():
            modulo.gestor.comprobados.clear()

    def _wired(self) -> float:
        return 6.0 + 64.0 * sum(m.encendido for m in self.motores.values()) + sum(self.propios.values())

    def _detener(self, _servicio, puerto, _ruta) -> None:
        motor = next(m for m in self.motores.values() if m.puerto == puerto)
        motor.apagar()
        self.apagados.append(motor.ident)

    def _encender(self, servicio):
        """launchd: el servicio arranca por su cuenta, en su propio estado."""
        ident = servicio.removeprefix("ai.prueba.")

        def arrancar():
            time.sleep(self.tarda_en_arrancar)
            self.servicio.servir_modelo(ident, self.motores[ident].puerto)
        hilo = threading.Thread(target=arrancar, daemon=True)
        hilo.start()
        self.addCleanup(hilo.join, 20)
        return 0, ""

    def _pedir(self, ident: str = "beta-9b", stream: bool = False, a: str = "mcode",
               ruta: str = RUTAS[0]) -> tuple[int, str, float]:
        """El código, lo que lee la persona (o el cuerpo si salió bien) y los segundos que tardó."""
        cuerpo = json.dumps({"model": ident, "stream": stream, "input": "x", "messages": [{"role": "user", "content": "x"}]})
        peticion = Request(f"http://127.0.0.1:{self.puertos[a]}{ruta}", data=cuerpo.encode(),
                           headers={"Content-Type": "application/json"})
        inicio = time.monotonic()
        try:
            with urlopen(peticion, timeout=60) as r:
                codigo, texto = r.status, r.read().decode()
        except HTTPError as error:
            with error:
                codigo, texto = error.code, error.read().decode()
        dato = next((linea[6:] for linea in texto.splitlines() if linea.startswith("data: {")), texto)
        error = json.loads(dato).get("error")
        return codigo, error["message"] if error else dato, time.monotonic() - inicio

    def _a_la_vez(self, *args, **kwargs):
        """La petición en otro hilo; `resultado()` la espera."""
        caja: list = []
        hilo = threading.Thread(target=lambda: caja.append(self._pedir(*args, **kwargs)), daemon=True)
        hilo.start()

        def resultado() -> tuple[int, str, float]:
            hilo.join(60)
            self.assertTrue(caja, "la petición no acabó")
            return caja[0]
        return resultado

    def _hasta(self, condicion, plazo: float = 30) -> None:
        fin = time.monotonic() + plazo
        while not condicion():
            self.assertLess(time.monotonic(), fin, "no llegó a pasar")
            time.sleep(0.02)

    def _sin_nada_interno(self, texto: str):
        for interno in ("en_vuelo", *NOMBRES, "pid", "wired", "ai.prueba", "/"):
            self.assertNotIn(interno, texto)
