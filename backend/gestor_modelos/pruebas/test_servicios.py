"""Inventario, salud y propiedad de servicios externos (sin procesos reales)."""

from __future__ import annotations

import errno
import http.server
import json
import os
import shutil
import socket
import stat
import sys
import tempfile
import threading
import time
import unittest
import importlib.util
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos import servicios_externos as se  # noqa: E402

FALTA, INACCESIBLE, EXISTE, BASE = "falta", "inaccesible", "existe", "http://127.0.0.1:9"


def spec(**campos):
    servicio = {k: campos.pop(k) for k in ("url", "socket", "arranque") if campos.get(k)}
    if "url" in servicio:
        servicio["salud"] = campos.pop("salud", "/health")
    return {"gestion": "servicio", "servicio": servicio, **campos}


def deps(**extra):
    """Sin red ni procesos: sonda muda, rutas ausentes y ninguna raíz de propiedad."""
    return {
        "sonda": lambda u, t: "sin_respuesta",
        "ruta": lambda r: (FALTA, None),
        "socket": lambda r, p=2.0: "sin_respuesta",
        "agentes": None,
        "raices": (),
        **extra,
    }


def estados(mapa):
    return lambda ruta: next(((v, None) for p, v in mapa.items() if str(ruta).startswith(p)), (FALTA, None))



def _temporal(caso: unittest.TestCase) -> str:
    """Carpeta temporal que se borra al acabar el caso; fuera de GESTOR_PRUEBA va al TMPDIR, nunca al directorio actual."""
    carpeta = tempfile.mkdtemp(dir=rutas.PRUEBA or None)
    caso.addCleanup(shutil.rmtree, carpeta, True)
    return carpeta

class Rapido(http.server.BaseHTTPRequestHandler):
    """200 en /sano y 500 en el resto: la salud se distingue del simple «contesta»."""

    def do_GET(self):
        self.send_response(200 if "sano" in self.path else 500)
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"ok")

    def log_message(self, *a):
        pass


class Lento(Rapido):
    """Un byte cada 0,2 s: sin plazo total, leer el cuerpo no termina nunca."""

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Length", "10")
        self.end_headers()
        for _ in range(10):
            self.wfile.write(b"x")
            self.wfile.flush()
            time.sleep(0.2)


def servidor(handler=Rapido):
    s = http.server.HTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=s.serve_forever, daemon=True).start()
    return s, f"http://127.0.0.1:{s.server_address[1]}"


class TestEstados(unittest.TestCase):
    def test_cuatro_estados_y_accion(self):
        """Ausente con URL caída, inaccesible por salud o raíz, sano, presente por URL sola."""
        casos = [
            ("ausente", spec(url=BASE, binario="/tmp/uap09b/nada"), deps(), "instruccion"),
            ("inaccesible", spec(url=BASE), deps(sonda=lambda u, t: "inaccesible"), "esperar"),
            (
                "inaccesible",
                spec(binario="/Volumes/RED/bin"),
                deps(ruta=estados({"/Volumes/RED": INACCESIBLE})),
                "esperar",
            ),
            ("sano", spec(url=BASE), deps(sonda=lambda u, t: "sano"), "ninguna"),
            ("presente", spec(), deps(), "instruccion"),
        ]
        for esperado, entrada, dependencias, accion in casos:
            with self.subTest(estado=esperado):
                e = se.estado_servicio("x", entrada, dependencias)
                self.assertEqual((e["estado"], se.plan_reparacion(e, entrada)["accion"]), (esperado, accion))
        motivo = se.estado_servicio(
            "x", spec(binario="/Volumes/RED/b"), deps(ruta=estados({"/Volumes/RED": INACCESIBLE}))
        )["motivo"]
        self.assertIn("no responden", motivo)

    def test_socket_huerfano_no_es_sano(self):
        """El nodo del socket sobrevive al proceso; existir no es estar sano."""
        # Única excepción a BRIDA_TMP: AF_UNIX en macOS limita la ruta a 104 bytes y el sandbox del
        # runner puede superarlos. /private/tmp es corto; la carpeta es propia, privada (0700) y se
        # borra siempre al terminar, con el socket dentro.
        carpeta = tempfile.mkdtemp(prefix="b9", dir="/private/tmp")
        os.chmod(carpeta, 0o700)
        self.addCleanup(shutil.rmtree, carpeta, True)
        ruta = os.path.join(carpeta, "s.sock")
        self.assertLess(len(ruta.encode()), 104, "la ruta del socket debe caber en sun_path")
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            s.bind(ruta)
        finally:
            s.close()  # queda el archivo, nadie escucha
        self.assertEqual(se.conectar_socket(ruta), "sin_respuesta")
        self.assertNotEqual(
            se.estado_servicio("s", spec(socket=ruta), deps(socket=se.conectar_socket))["estado"], "sano"
        )
        red = se.estado_servicio("s", spec(socket=ruta), deps(ruta=estados({carpeta: INACCESIBLE})))
        self.assertEqual(red["estado"], "inaccesible")


class TestSonda(unittest.TestCase):
    def test_500_loopback_y_salud_absoluta(self):
        """5xx no es salud; fuera de loopback o esquema no http no se sondea."""
        s, base = servidor()
        try:
            self.assertEqual(
                (se.sonda_http(base + "/enfermo"), se.sonda_http(base + "/sano")), ("sin_respuesta", "sano")
            )
        finally:
            s.shutdown()
            s.server_close()
        self.assertEqual(se.sonda_http("file:///etc/hosts"), "sin_respuesta")
        self.assertEqual(se.sonda_http("http://example.com/health"), "sin_respuesta")
        visto = {}
        se.estado_servicio(
            "x",
            spec(url=BASE, salud="http://example.com/x"),
            deps(sonda=lambda u, t: visto.setdefault("url", u) or "sano"),
        )
        self.assertEqual(visto["url"], BASE + "/health")

    def test_proxy_y_302_no_son_salud(self):
        """La sonda ignora HTTP_PROXY/http_proxy/ALL_PROXY y no sigue un 302 a otro puerto."""
        seguidos: list[str] = []

        class Cuenta(Rapido):
            def do_GET(self):
                seguidos.append(self.path)
                super().do_GET()

        otro, base_otro = servidor(Cuenta)
        destino = base_otro + "/seguido"

        class Redirige(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(302)
                self.send_header("Location", destino)
                self.send_header("Content-Length", "0")
                self.end_headers()

            def log_message(self, *a):
                pass

        red, base_red = servidor(Redirige)
        proxys: list[int] = []
        proxy = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        proxy.bind(("127.0.0.1", 0))
        proxy.listen()

        def aceptar():
            while True:
                try:
                    cliente, _ = proxy.accept()
                except OSError:
                    return
                proxys.append(1)
                cliente.close()

        threading.Thread(target=aceptar, daemon=True).start()
        url_proxy = f"http://127.0.0.1:{proxy.getsockname()[1]}"
        try:
            # Sin NO_PROXY heredado: si no, una regresión que respete el proxy saltaría loopback y pasaría.
            entorno = {k: v for k, v in os.environ.items() if k.lower() != "no_proxy"}
            entorno.update({"HTTP_PROXY": url_proxy, "http_proxy": url_proxy, "ALL_PROXY": url_proxy, "all_proxy": url_proxy})
            with mock.patch.dict(os.environ, entorno, clear=True):
                self.assertEqual(se.sonda_http(base_red + "/redirige"), "sin_respuesta")
                estado = se.estado_servicio("x", spec(url=base_red, salud="/redirige"), deps(sonda=se.sonda_http))
            self.assertNotEqual(estado["estado"], "sano")
            self.assertEqual((len(proxys), seguidos), (0, []))  # ni proxy ni destino seguido
        finally:
            proxy.close()
            for servidor_ in (red, otro):
                servidor_.shutdown()
                servidor_.server_close()

    def test_plazo_total_no_por_recepcion(self):
        """El plazo es total; un servidor que gotea bytes no retiene la sonda más allá."""
        s, base = servidor(Lento)
        try:
            inicio = time.monotonic()
            self.assertEqual(se.sonda_http(base + "/lento", timeout=0.5), "inaccesible")
            self.assertLess(time.monotonic() - inicio, 1.5)  # el servidor tarda 2 s en total
        finally:
            s.shutdown()
            s.server_close()

    def test_fallo_de_transporte_y_conexion_rechazada(self):
        """Timeout, permiso y errno de red son inaccesibles; una conexión rechazada no es inaccesible."""
        self.assertEqual(se._fallo(socket.timeout()), "inaccesible")
        self.assertEqual(se._fallo(PermissionError()), "inaccesible")
        self.assertEqual(se._fallo(OSError(errno.ETIMEDOUT, "sin ruta")), "inaccesible")
        self.assertEqual(se._fallo(OSError(errno.ECONNREFUSED, "nadie escucha")), "sin_respuesta")
        self.assertEqual(se.sonda_http(BASE + "/sin-escucha"), "sin_respuesta")


class TestPropiedad(unittest.TestCase):
    def test_propio_declarativo_no_acredita(self):
        """A4: `propio` truthy, `"true"` o `1` no convierten un externo en propio."""
        for valor in (True, "true", 1, "sí"):
            with self.subTest(propio=valor):
                e = se.estado_servicio("x", spec(url=BASE, propio=valor, receta={"pasos": []}), deps())
                self.assertEqual((e["propietario"], e["puede_reparar"]), ("externo", False))
                self.assertIn("Servicio externo", e["instruccion"])

    def test_propiedad_estructural(self):
        """A4: acredita un agente launchd propio o el ejecutable bajo una raíz de Brida; si no, externo."""
        raiz = _temporal(self)
        dentro = os.path.join(raiz, "bin", "motor")
        self.assertIn(
            "raíz de instalación", se.estado_servicio("x", spec(binario=dentro), deps(raices=(raiz,)))["propiedad"]
        )
        agentes = Path(raiz) / "LaunchAgents"
        agentes.mkdir()
        (agentes / "org.ejemplo.prueba.plist").write_bytes(
            b'<?xml version="1.0"?><plist version="1.0"><dict><key>Program</key><string>'
            + dentro.encode()
            + b"</string></dict></plist>"
        )
        con_agente = se.estado_servicio(
            "x", spec(binario=dentro, etiqueta="org.ejemplo.prueba"), deps(agentes=str(agentes))
        )
        self.assertIn("launchd", con_agente["propiedad"])
        sin_plist = se.estado_servicio("x", spec(binario=dentro, etiqueta="org.ejemplo.prueba"), deps(agentes="/nada"))
        self.assertEqual(sin_plist["propietario"], "externo")  # sin plist que lo acredite


class TestReparar(unittest.TestCase):
    def test_nunca_repara_inaccesible_ni_sin_lanzador(self):
        """No se repara lo inaccesible y sin lanzador no se ejecuta nada."""
        llamadas = []
        red = se.reparar(
            "x",
            spec(binario="/Volumes/RED/bin", propio=True, receta={"pasos": ["arranque"]}),
            lanzar=lambda i, r: llamadas.append(i),
            deps=deps(ruta=estados({"/Volumes/RED": INACCESIBLE}), raices=("/Volumes/RED",)),
        )
        self.assertEqual((red["accion"], red["ejecutado"], llamadas), ("esperar", False, []))
        raiz = _temporal(self)
        sin_lanzar = se.reparar(
            "x", spec(binario=os.path.join(raiz, "m"), propio=True, receta={"pasos": []}), deps=deps(raices=(raiz,))
        )
        self.assertEqual((sin_lanzar["accion"], sin_lanzar["ejecutado"]), ("reparar", False))
        sin_receta = se.estado_servicio("z", spec(binario=os.path.join(raiz, "m")), deps(raices=(raiz,)))
        self.assertEqual(
            (sin_receta["puede_reparar"], se.plan_reparacion(sin_receta, {})["accion"]), (False, "instruccion")
        )

    def test_lanzador_que_falla_o_se_cuelga_y_externo(self):
        raiz = _temporal(self)
        entrada, d = spec(binario=os.path.join(raiz, "m"), propio=True, receta={"pasos": []}), deps(raices=(raiz,))

        def rompe(ident, receta):
            raise RuntimeError("x")

        self.assertEqual(se.reparar("x", entrada, lanzar=rompe, deps=d)["resultado"], "fallo")
        original, se.LANZAR = se.LANZAR, 0.05
        try:
            lento = se.reparar("y", entrada, lanzar=lambda i, r: time.sleep(1), deps=d)
        finally:
            se.LANZAR, se.COLGADOS = original, {}
        self.assertIn("plazo", lento["motivo"])
        llamadas = []
        externo = se.reparar(
            "z", spec(url=BASE, receta={"pasos": []}), lanzar=lambda i, r: llamadas.append(i), deps=deps()
        )
        self.assertEqual((externo["accion"], llamadas), ("instruccion", []))

    def test_solo_es_reparado_si_la_salud_posterior_responde(self):
        """Tras lanzar se exige salud real; una sonda que sigue muda es reparacion_fallida."""
        raiz = _temporal(self)
        entrada = spec(url=BASE, binario=os.path.join(raiz, "m"), receta={"pasos": []})
        salud = iter(["sin_respuesta", "sano"])
        reparado = se.reparar(
            "x", entrada, lanzar=lambda i, r: None, deps=deps(raices=(raiz,), sonda=lambda u, t: next(salud))
        )
        fallida = se.reparar(
            "y", entrada, lanzar=lambda i, r: None, deps=deps(raices=(raiz,), sonda=lambda u, t: "sin_respuesta")
        )
        self.assertEqual((reparado["resultado"], fallida["resultado"]), ("reparado", "reparacion_fallida"))


class TestInventario(unittest.TestCase):
    def test_credencial_y_rutas_abreviadas(self):
        """La credencial habilita la reparación y su valor nunca sale en el inventario."""
        raiz = _temporal(self)
        entrada = spec(
            binario=os.path.join(raiz, "m"), propio=True, receta={"pasos": []}, credencial={"variable": "UAP09B_TOKEN"}
        )
        os.environ["UAP09B_TOKEN"] = "secreto-que-no-debe-salir"
        try:
            self.assertTrue(se.estado_servicio("x", entrada, deps(raices=(raiz,)))["puede_reparar"])
            entrada["credencial"] = "UAP09B_TOKEN"  # la forma corta también vale
            self.assertTrue(se.estado_servicio("x", entrada, deps(raices=(raiz,)))["puede_reparar"])
            entrada["credencial"] = {"variable": "UAP09B_OTRA"}  # sin definir: no habilita nada
            sin_clave = se.estado_servicio("x", entrada, deps(raices=(raiz,)))
            self.assertEqual(
                (sin_clave["puede_reparar"], se.plan_reparacion(sin_clave, entrada)["accion"]), (False, "instruccion")
            )
            texto = str(se.inventariar({"x": entrada}, deps(raices=(raiz,))))
        finally:
            del os.environ["UAP09B_TOKEN"]
        self.assertNotIn("secreto-que-no-debe-salir", texto)
        identidad = str(se.estado_servicio("x", spec(binario=os.path.join(rutas.H, "AI", "m")), deps())["identidad"])
        self.assertTrue(identidad.startswith("~"), identidad)
        self.assertNotIn(rutas.H, identidad)

    def test_entrada_malformada_y_plazo_global(self):
        """Una entrada que revienta no tumba el resto; con plazo agotado queda `desconocido`."""

        def ruta(r):
            if "boom" in str(r):
                raise OSError(9, "roto")
            return EXISTE, r

        reg = {"buena": spec(url=BASE), "mala": spec(binario="/tmp/uap09b/boom"), "rota": "no es un dict"}
        inv = se.inventariar(reg, deps(sonda=lambda u, t: "sano", ruta=ruta))
        vistos = {s["id"]: s["estado"] for s in inv["servicios"]}
        self.assertEqual(vistos["buena"], "sano")
        self.assertNotIn(vistos["mala"], ("sano", "presente"))  # el fallo no se disfraza de salud
        self.assertNotIn("rota", vistos)
        lento = {f"s{i}": spec(binario=f"/tmp/uap09b/b{i}") for i in range(6)}
        inicio = time.monotonic()
        inv = se.inventariar(lento, deps(ruta=lambda r: (time.sleep(1), (EXISTE, r))[1]), plazo_total=0.3)
        se.COLGADOS.clear()
        self.assertLess(time.monotonic() - inicio, 3.0)
        self.assertEqual(inv["resumen"]["desconocido"], 6)

    def test_registro_real_sin_fijar_ids(self):
        """Cubre todos los servicios del registro sin fijar sus nombres ni su propietario."""
        inv = se.inventariar(deps=deps(sonda=lambda u, t: "sin_respuesta", ruta=lambda r: (EXISTE, r)))
        esperados = {
            k for k, v in se.motores.registro().items() if isinstance(v, dict) and v.get("gestion") == "servicio"
        }
        self.assertEqual({s["id"] for s in inv["servicios"]}, esperados)
        self.assertEqual(
            sum(inv["resumen"][e] for e in ("sano", "presente", "ausente", "inaccesible")), len(inv["servicios"])
        )


class TestIntegracionVigilante(unittest.TestCase):
    """El vigilante publica el inventario con 0600 y ninguna caída retiene la pasada."""

    @classmethod
    def setUpClass(cls):
        # El vigilante del borrador, con su `modelos-control` y una casa dentro del sandbox: no toca el
        # instalado.
        bin_ = Path(__file__).resolve().parents[2] / "bin"
        casa = tempfile.mkdtemp(dir=rutas.PRUEBA or None)
        cls.addClassCleanup(shutil.rmtree, casa, True)
        with mock.patch("os.path.expanduser", return_value=casa):
            _cargador = SourceFileLoader("vigilante_uap09b", str(bin_ / "modelos-vigilante"))
            cls.vg = importlib.util.module_from_spec(
                importlib.util.spec_from_loader("vigilante_uap09b", _cargador))
            _cargador.exec_module(cls.vg)

    def _vigilar(self, inventariar, plazo=None):
        vg = self.vg
        casa = tempfile.mkdtemp(dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, casa, True)

        def cargar_json(ruta, defecto):
            return {"catalogo": True} if ruta == vg.mc.CATALOGO else defecto

        parches = [
            mock.patch.object(vg, "DIR", casa),
            mock.patch.object(vg, "ESTADO", os.path.join(casa, "vigilante.json")),
            mock.patch.object(vg, "VERSIONES", os.path.join(casa, "versiones.json")),
            mock.patch.object(vg, "DETECTADOS", os.path.join(casa, "detectados.json")),
            mock.patch.object(vg, "notificar"),
            mock.patch.object(vg, "log"),
            mock.patch.object(vg, "cargar_json", side_effect=cargar_json),
            mock.patch.object(vg, "vigilar_servicios"),
            mock.patch.object(vg, "vigilar_splash"),
            mock.patch.object(vg, "recortar_registros"),
            mock.patch.object(vg, "extras_v2"),
            mock.patch.object(vg, "extras_uso"),
            mock.patch.object(vg, "vigilar_pruebas_pesadas"),
            mock.patch.object(vg, "vigilar_comparativas"),
            mock.patch.object(vg, "detectar_hf", return_value=[]),
            mock.patch.object(
                vg,
                "revisar_almacenamiento",
                return_value={
                    "troncal": None,
                    "nombre": "Mac",
                    "inventario": None,
                    "disco": None,
                    "versiones": None,
                    "hub_accesible": True,
                },
            ),
            mock.patch.object(vg.mc, "catalogo", return_value={}),
            mock.patch.object(vg.mc, "estado", return_value={"sueltos": []}),
            mock.patch("gestor_modelos.guardia_agentes.revisar", return_value=[]),
            mock.patch("gestor_modelos.servicios_externos.inventariar", **inventariar),
        ]
        if plazo is not None:
            parches.append(mock.patch.object(vg, "PLAZO_SERVICIOS_S", plazo))
        for parche in parches:
            parche.start()
            self.addCleanup(parche.stop)
        vg.vigilar()
        return casa

    def test_publica_0600_y_ni_el_fallo_ni_el_cuelgue_frenan_la_pasada(self):
        inventario = {"version": 1, "servicios": [{"id": "x"}], "resumen": {}}
        casa = self._vigilar({"return_value": inventario})
        ruta = os.path.join(casa, "servicios-externos.json")
        self.assertEqual(stat.S_IMODE(os.stat(ruta).st_mode), 0o600)
        self.assertEqual(json.load(open(ruta, encoding="utf-8")), inventario)
        with mock.patch("gestor_modelos.servicios_externos.inventariar", side_effect=OSError("caído")):
            self.vg.vigilar()  # un módulo roto no propaga ni oculta el estado final
        self.assertIn("ultima", json.load(open(os.path.join(casa, "vigilante.json"), encoding="utf-8")))
        liberar = threading.Event()
        self.addCleanup(liberar.set)
        self.addCleanup(self.vg._COLGADOS.clear)

        def colgado():
            liberar.wait(30)

        cuelgue = self._vigilar({"side_effect": colgado}, plazo=0.2)
        self.assertFalse(os.path.exists(os.path.join(cuelgue, "servicios-externos.json")))
        self.assertIn("ultima", json.load(open(os.path.join(cuelgue, "vigilante.json"), encoding="utf-8")))
        self.assertTrue(any("no terminó" in str(c) for c in self.vg.log.call_args_list))


if __name__ == "__main__":
    unittest.main()
