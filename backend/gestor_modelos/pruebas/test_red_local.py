# portabilidad: fixture sintético — equipos y direcciones de una red inventada
"""La puerta a la red local: cerrada de fábrica, avisa una vez, pide clave, consta en el historial y se cierra de una vez.

Abre la API de verdad (`unificada --red`) en un puerto del bloque de pruebas y delante de un gestor simulado, pero solo en
este Mac: la dirección con la que escucha se cambia por la de loopback.
"""
from __future__ import annotations

import json
import os
import socket
import stat
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from gestor_modelos import acceso_almacenamiento, idioma, operaciones, puertos_gestores, puertos_prueba, red_local as rl, \
    rutas, unificada_control as uc

LIB = Path(__file__).resolve().parents[2]
NOMBRE = "mi-mac.local"

UNIFICADA = '''#!{python}
import sys
sys.path.insert(0, {lib!r})
from gestor_modelos import puertos_gestores
from gestor_modelos.unificada import servidor
puertos_gestores.archivo = lambda: {registro!r}
de_siempre = servidor._ServidorLimitado
servidor._ServidorLimitado = lambda direccion, *a, **k: de_siempre(("127.0.0.1", direccion[1]), *a, **k)
sys.exit(servidor.main())
'''


class Gestor(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    en_vuelo = 0

    def do_GET(self):
        datos = {"data": [{"id": "modelo", "puerto": self.server.server_port}]}
        if self.path == "/health":   # con una herramienta de este Mac abierta que no pide nada
            datos = {"en_vuelo": self.en_vuelo, "kv": {"activas": 0}, "sesiones": 1}
        cuerpo = json.dumps(datos).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)


class RedLocal(unittest.TestCase):
    def setUp(self):
        temporal = tempfile.TemporaryDirectory()
        self.addCleanup(temporal.cleanup)
        self.raiz = Path(temporal.name)
        self.base = puertos_prueba.rango().start
        self.registro = self.raiz / "instancias.json"
        self.gestor(self.base + 4)
        ejecutable = self.raiz / "unificada"
        ejecutable.write_text(UNIFICADA.format(python=sys.executable, lib=str(LIB), registro=str(self.registro)), encoding="utf-8")
        ejecutable.chmod(0o755)
        self.anotado: list = []
        for objeto, nombre, valor in (
                (rutas, "estado", lambda *partes: str(self.raiz.joinpath("estado", *partes))),
                (uc, "_ejecutable", lambda: str(ejecutable)), (uc, "_carpeta_logs", lambda: str(self.raiz / "logs")),
                (rl, "PUERTOS", (self.base + 1, self.base + 2)), (rl, "_nombre", lambda: NOMBRE),
                (rl, "_direccion", lambda: "192.168.1.20"),
                (puertos_gestores, "archivo", lambda: str(self.registro)), (acceso_almacenamiento, "QUIETO_S", 0.2),
                (operaciones, "registrar_ajuste", lambda *a, **k: self.anotado.append((*a, k)))):
            parche = mock.patch.object(objeto, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)
        self.addCleanup(rl.cerrar)

    def gestor(self, puerto: int) -> None:
        servidor = ThreadingHTTPServer(("127.0.0.1", puerto), Gestor)
        threading.Thread(target=servidor.serve_forever, daemon=True).start()
        self.addCleanup(servidor.server_close)
        self.addCleanup(servidor.shutdown)
        self.registro.write_text(json.dumps({"mcode": {"puerto": puerto, "backend": puerto + 1}}), encoding="utf-8")

    def pedir(self, puerto: int, clave: str | None, host: str = NOMBRE) -> tuple[int, dict]:
        cabeceras = {"Host": f"{host}:{puerto}", **({"Authorization": f"Bearer {clave}"} if clave else {})}
        try:
            with urlopen(Request(f"http://127.0.0.1:{puerto}/v1/models", headers=cabeceras), timeout=10) as r:
                return r.status, json.loads(r.read())
        except HTTPError as error:
            return error.code, json.loads(error.read())

    def test_de_fabrica_cerrada_y_la_primera_vez_solo_avisa(self):
        self.assertFalse(rl.estado()["abierta"])
        respuesta = rl.abrir()
        self.assertEqual((respuesta["abierta"], respuesta["aviso"]), (False, idioma.texto("red_local_aviso")))
        self.assertIsNone(rl.clave())
        self.assertEqual(self.anotado, [])
        self.assertFalse(rl.mantener(), "el vigilante no abre lo que nadie abrió")

    def test_abierta_pide_la_clave_consta_y_al_cerrar_no_queda_nada(self):
        abierta = rl.abrir(entendido=True)
        self.assertIsNone(abierta["error"], (self.raiz / "logs/red-local.log").read_text() if abierta["error"] else "")
        puerto, clave = abierta["puerto"], rl.clave()
        self.assertEqual(abierta["direcciones"], [f"http://192.168.1.20:{puerto}/v1", f"http://{NOMBRE}:{puerto}/v1"])
        self.assertEqual(self.pedir(puerto, None)[0], 401)
        self.assertEqual(self.pedir(puerto, "otra")[0], 401)
        self.assertEqual(self.pedir(puerto, clave)[0], 200)
        self.assertEqual(self.pedir(puerto, clave, "web.example")[0], 403)
        self.assertEqual(stat.S_IMODE(os.stat(rl._archivo_clave()).st_mode), 0o600)
        self.assertNotIn(clave, json.dumps(abierta) + (self.raiz / "logs/red-local.log").read_text())
        self.assertNotIn(clave, Path(rl._archivo()).read_text())
        cerrada = rl.cerrar()
        self.assertEqual((cerrada["abierta"], cerrada["atiende"], cerrada["error"]), (False, False, None))
        self.assertIsNone(rl.clave())
        with self.assertRaises(OSError):
            socket.create_connection(("127.0.0.1", puerto), timeout=2)
        self.assertEqual([(a[0], a[1]["abierta"]) for a in self.anotado], [("red_local", True), ("red_local", False)])

    def test_la_segunda_vez_no_avisa_y_la_clave_anterior_ya_no_vale(self):
        rl.abrir(entendido=True)
        primera = rl.clave()
        rl.cerrar()
        otra = rl.abrir()
        self.assertTrue(otra["abierta"])
        self.assertIsNone(otra["aviso"])
        self.assertNotEqual(rl.clave(), primera)
        self.assertEqual(self.pedir(otra["puerto"], primera)[0], 401)

    def test_sigue_al_gestor_si_se_muda(self):
        abierta = rl.abrir(entendido=True)
        self.assertEqual(self.pedir(abierta["puerto"], rl.clave())[1]["data"][0]["puerto"], self.base + 4)
        self.gestor(self.base + 6)
        self.assertEqual(self.pedir(abierta["puerto"], rl.clave())[1]["data"][0]["puerto"], self.base + 6)

    def test_tras_reiniciar_el_mac_el_vigilante_la_repone_con_la_misma_clave(self):
        abierta, clave = rl.abrir(entendido=True), None
        clave = rl.clave()
        self.assertTrue(rl._parar(rl._leer()))
        self.assertEqual(rl.estado()["error"]["codigo"], "parada")
        self.assertTrue(rl.mantener())
        self.assertEqual((rl.estado()["puerto"], rl.clave()), (abierta["puerto"], clave))
        self.assertEqual(self.pedir(abierta["puerto"], clave)[0], 200)
        self.assertFalse(rl.mantener())

    def test_tras_actualizar_brida_la_releva_en_el_mismo_puerto_y_con_la_misma_clave(self):
        with mock.patch.object(rutas, "instalacion_de_la_app", lambda: [1, 100]):
            abierta, clave = rl.abrir(entendido=True), rl.clave()
            anterior = rl._leer()["pid"]
            self.assertFalse(rl.mantener(), "es la de esta Brida")
        desde = rl.estado()["desde"]
        with mock.patch.object(rutas, "instalacion_de_la_app", lambda: [1, 200]):
            with mock.patch.object(Gestor, "en_vuelo", 1):
                self.assertFalse(rl.mantener(), "está respondiendo a alguien")
            with mock.patch.object(uc, "_ejecutable_disponible", lambda: False):
                self.assertFalse(rl.mantener(), "sin con qué reponerla, sigue la que hay")
            with mock.patch.object(rl, "clave", lambda: None):
                self.assertFalse(rl.mantener(), "sin su clave no podría volver a abrirse")
            self.assertEqual(list(rl._puertas()), [anterior], "sigue atendiendo")
            self.assertTrue(rl.mantener())
            self.assertEqual(list(rl._puertas()), [rl._leer()["pid"]])
            self.assertNotEqual(rl._leer()["pid"], anterior)
            self.assertEqual((rl.estado()["puerto"], rl.clave(), rl.estado()["desde"]), (abierta["puerto"], clave, desde))
            self.assertEqual(self.pedir(abierta["puerto"], clave)[0], 200)
            self.assertFalse(rl.mantener(), "se releva una sola vez")

    def test_una_puerta_abierta_por_una_brida_que_no_lo_apuntaba_se_releva(self):
        rl.abrir(entendido=True)
        datos = rl._leer()
        del datos["instalacion"]
        Path(rl._archivo()).write_text(json.dumps(datos), encoding="utf-8")
        self.assertFalse(rl.mantener(), "desde el repositorio no hay con qué comparar")
        with mock.patch.object(rutas, "instalacion_de_la_app", lambda: [1, 200]):
            self.assertTrue(rl.mantener())

    def cortada(self, accion) -> int:
        """`accion` muere con la puerta ya atendiendo y sin apuntarla. Devuelve su puerto."""
        with mock.patch.object(rl, "_guardar", side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
            accion()
        (puerto,) = rl._puertas().values()
        return puerto

    def test_si_se_corta_la_orden_que_la_abre_consta_abierta_y_se_puede_cerrar(self):
        puerto = self.cortada(lambda: rl.abrir(entendido=True))
        self.assertEqual(self.pedir(puerto, rl.clave())[0], 200)
        estado = rl.estado()
        self.assertEqual((estado["abierta"], estado["atiende"], estado["puerto"]), (True, True, puerto))
        self.assertFalse(rl.cerrar()["abierta"])
        self.assertEqual((rl._puertas(), rl.clave()), ({}, None))
        self.assertEqual([a[1]["abierta"] for a in self.anotado], [False])

    def test_abrir_y_el_vigilante_cierran_la_que_nadie_apunto(self):
        for accion, abierta in ((lambda: rl.abrir(entendido=True), True), (rl.mantener, False)):
            with self.subTest(abierta=abierta):
                self.cortada(lambda: rl.abrir(entendido=True))
                anterior = rl.clave()
                accion()
                self.assertEqual((len(rl._puertas()), rl.estado()["abierta"]), (int(abierta), abierta))
                self.assertNotEqual(rl.clave(), anterior)
                rl.cerrar()

    def test_si_se_corta_al_reponerla_no_quedan_dos_y_cerrar_las_cierra(self):
        rl.abrir(entendido=True)
        clave = rl.clave()
        self.assertTrue(rl._parar(rl._leer()))
        puerto = self.cortada(rl.mantener)
        self.assertTrue(rl.mantener())
        self.assertEqual(rl._puertas(), {rl._leer()["pid"]: puerto}, "una sola, en el puerto que ya conocen los demás equipos")
        self.assertEqual(self.pedir(puerto, clave)[0], 200)
        self.assertFalse(rl.cerrar()["abierta"])
        self.assertEqual(rl._puertas(), {})

    def test_si_no_se_puede_mirar_o_no_se_cierra_no_se_dice_que_esta_cerrada(self):
        rl.abrir(entendido=True)
        with mock.patch.object(rl, "_puertas", side_effect=OSError):
            self.assertEqual(rl.cerrar()["error"]["codigo"], "parar")
            rl._guardar(abierta=False)
            self.assertEqual(rl.cerrar()["error"]["codigo"], "parar", "aunque conste cerrada")
            rl._guardar(abierta=True)
        with mock.patch.object(rl.os, "kill"), mock.patch.object(rl, "ESPERA_CIERRE_S", 0), mock.patch.object(uc, "PLAZO_SIGKILL_S", 0):
            fallo = rl.cerrar()
        self.assertEqual((fallo["abierta"], fallo["error"]["codigo"]), (True, "parar"))

    def test_sin_clave_la_api_no_abre_la_red(self):
        from gestor_modelos.unificada import servidor
        for token in (None, "", "  "):
            with self.subTest(token=token), self.assertRaises(servidor.ErrorConfig):
                servidor.crear_servidor(puerto=self.base + 1, gestor_url="mcode", token=token, nombre_en_red="")

    def test_sin_red_no_se_promete_ninguna_direccion(self):
        with mock.patch.object(rl, "_direccion", lambda: None):
            abierta = rl.abrir(entendido=True)
        self.assertEqual((abierta["direcciones"], abierta["error"]["codigo"]), ([], "sin_red"))

    def test_la_orden_no_abre_sin_que_se_diga_que_se_ha_entendido(self):
        from gestor_modelos import app_api
        import io
        self.assertFalse(app_api.despachar(["red-local", "abrir", "--json-stdin"], io.StringIO("{}"))["abierta"])
        mala = app_api.despachar(["red-local", "abrir", "--json-stdin"], io.StringIO('{"entendido": "si"}'))
        self.assertEqual(mala["error"]["codigo"], "entrada")
        self.assertFalse(rl.estado()["abierta"])


class Puertos(unittest.TestCase):
    """`puertos --json`: lo que enseña y cambia Ajustes."""

    def setUp(self):
        self.guardado: list = []
        for objeto, nombre, valor in ((puertos_gestores, "leer", lambda: {"omp": {"puerto": 8930, "backend": 8793}}),
                                      (puertos_gestores.registro_puertos, "leer", lambda *_: {"m": {"puerto": 8811}, "n": {"puerto": 9100}}),
                                      (rutas, "guardar_ajuste", lambda *a: self.guardado.append(a)),
                                      (rutas, "ajuste", lambda _c: self.guardado[-1][1] if self.guardado else None),
                                      (puertos_gestores.subprocess, "run", mock.Mock(return_value=mock.Mock(returncode=0)))):
            parche = mock.patch.object(objeto, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def orden(self, *resto: str) -> dict:
        from gestor_modelos import app_api
        return app_api.despachar(["puertos", *resto, "--json"])

    def test_ensena_el_rango_y_el_puerto_de_cada_programa(self):
        r = self.orden()
        self.assertEqual((r["rango"], r["modelos"], r["error"]), ({"inicio": 8810, "fin": 8889}, 1, None))
        self.assertIn({"id": "omp", "nombre": "OMP", "puerto": 8930, "de_fabrica": 8792, "pendiente": False}, r["programas"])
        self.assertNotIn("studio", [p["id"] for p in r["programas"]])

    def test_cambia_el_rango_y_vuelve_al_de_fabrica(self):
        self.assertEqual(self.orden("rango", "9000", "9099")["rango"], {"inicio": 9000, "fin": 9099})
        self.assertEqual(self.orden("rango", "auto")["rango"], {"inicio": 8810, "fin": 8889})

    def test_un_rango_que_no_vale_no_cambia_nada_y_dice_por_que(self):
        for resto in (("9000", "8000"), ("80", "90"), ("50000", "50100"), ("x", "9000"), ("9000",), ("8920", "8940")):
            with self.subTest(resto=resto):
                r = self.orden("rango", *resto)
                self.assertEqual((r["error"]["codigo"], r["rango"]["inicio"]), ("rango", 8810))
        self.assertEqual(self.guardado, [])


if __name__ == "__main__":
    unittest.main()
