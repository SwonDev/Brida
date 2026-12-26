# portabilidad: fixture sintético — catálogo, instancia y backend inventados; no se carga ningún modelo
"""«Usé X porque Y» cuando quien arranca es el respaldo del catálogo: el `Gestor` y el `Handler` reales de
`mcode-servidor`, en un puerto de prueba, y la carga de la app contra ellos."""

from __future__ import annotations

import http.server
import json
import os
import shutil
import sys
import tempfile
import threading
import unittest
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from unittest import mock

LIB = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(LIB))

from gestor_modelos import carga, fallback_hardware, idioma  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

IDENT = "demo-mlx"


class _Backend(http.server.BaseHTTPRequestHandler):
    """El motor que quedó sirviendo. Con `rechazos`, dice que no tiene memoria las primeras veces."""

    rechazos = 0

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if type(self).rechazos:
            type(self).rechazos -= 1
            return self._responde(503, {"error": {"message": "requires ~3300MB GPU memory but only ~2493MB available"}})
        self._responde(200, {"choices": [{"message": {"role": "assistant", "content": "OK"}, "finish_reason": "stop"}]})

    def do_GET(self):
        self._responde(200, {"status": "ok", "data": [{"id": IDENT}]})

    def _responde(self, codigo, datos):
        cuerpo = json.dumps(datos).encode()
        self.send_response(codigo)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)

    def log_message(self, *_args):
        pass


class TestRespaldo(unittest.TestCase):
    def setUp(self):
        ruta = entorno.binario_repositorio("mcode-servidor")
        cargador = SourceFileLoader("mcode_servidor_respaldo", str(ruta))
        self.srv = module_from_spec(spec_from_loader(cargador.name, cargador))
        cargador.exec_module(self.srv)
        self.carpeta = tempfile.mkdtemp(prefix="carga-respaldo-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.carpeta, True)
        _Backend.rechazos = 0
        self.backend = self.servir(_Backend)
        self.gateway = self.servir(self.srv.Handler)
        self.gestor = self.srv.gestor
        self.catalogo = {IDENT: {"motor": "mlx-serve", "contexto": 65536, "pesos_gib": 1,
                                 "respaldo": {"motor": "llamacpp", "contexto": 32768, "pesos_gib": 1}}}
        self.fallan, self.libre, self.arrancados = set(), 100.0, []
        self.gestor.catalogo = self.catalogo
        self.gestor.puerto_activo = self.backend
        for objeto, nombre, valor in (
                (self.gestor, "refrescar_catalogo", lambda *a, **k: None),
                (self.gestor, "_arrancar", self.arrancar),
                (self.gestor, "parar_backend", self.parar),
                (self.gestor, "backend_vivo", lambda: bool(self.gestor.backend_pid)),
                (self.gestor, "salud_backend", lambda *a, **k: bool(self.gestor.backend_pid)),
                (self.gestor, "esperar_a_que_baje_el_wired", lambda *a, **k: True),
                (self.gestor, "programar_descarga_si_sin_envoltorio", lambda: None),
                (self.srv, "otros_llama_servers", lambda: []),
                (self.srv, "esperar_apps_que_liberan", lambda *a, **k: None),
                (self.srv, "wired_gib", lambda: 5.0),
                (self.srv, "motivo_no_cabe", lambda *a, **k: None),
                (self.srv, "memoria_estimada_gib", lambda *a, **k: (1.0, "estimado")),
                (self.srv, "memoria_disponible_mlx_gib", lambda: self.libre),
                (self.srv, "anotar_medida", lambda *a, **k: None),
                (self.srv, "_anotar_huella", lambda *a, **k: None),
                (self.srv, "_cancelar_prueba_de_motor", lambda: None),
                (carga, "_catalogo", lambda: self.catalogo),
                (carga, "_instancias", lambda: {"omp": (self.gateway, self.backend)}),
                (carga, "_wired", lambda: 6.0),
                (carga, "_orden", self.no_se_llama)):
            if objeto is self.srv:
                self.enterContext(entorno.sustituir_en_modulos(self.srv, nombre, valor))
            else:
                parche = mock.patch.object(objeto, nombre, valor)
                parche.start()
                self.addCleanup(parche.stop)

    def servir(self, manejador):
        servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), manejador)
        threading.Thread(target=servidor.serve_forever, daemon=True).start()
        self.addCleanup(servidor.server_close)
        self.addCleanup(servidor.shutdown)
        return servidor.server_address[1]

    def no_se_llama(self, *args, **_kwargs):
        raise AssertionError(f"un modelo sin servicio propio no se enciende con {args}")

    def arrancar(self, _ident, spec):
        self.arrancados.append(spec["motor"])
        if spec["motor"] in self.fallan:
            return False, idioma.texto("modelo_se_cierra", modelo=IDENT)
        self.gestor.backend_pid = 424242
        return True, "arrancado"

    def parar(self, *_args):
        self.gestor.backend_pid = self.gestor.backend_modelo = None
        return True

    def salud(self):
        return carga._get(self.gateway, "/health")

    def cargar(self):
        return carga._cargar(IDENT, {"nombre": "Demo", "contexto": 65536}, lambda **_: None)

    def esperado(self, causa):
        return fallback_hardware.veredicto(IDENT, {"motor": "llamacpp", "contexto": 32768}, causa)

    def test_con_el_motor_elegido_no_hay_nada_que_explicar(self):
        r = self.cargar()
        self.assertEqual((r["estado"], self.arrancados), ("aplicado", ["mlx-serve"]))
        self.assertNotIn("veredicto", r)
        self.assertEqual(self.salud()["motor"], "mlx-serve")
        self.assertNotIn("motor_causa", self.salud())

    def test_si_el_elegido_no_arranca_lo_dice(self):
        self.fallan = {"mlx-serve"}
        r = self.cargar()
        self.assertEqual(self.arrancados, ["mlx-serve", "llamacpp"])
        self.assertEqual((self.salud()["motor"], self.salud()["motor_causa"]), ("llamacpp", "motor_no_arranca"))
        self.assertEqual(r["veredicto"], self.esperado("motor_no_arranca"))
        self.assertIn("32K", r["veredicto"])
        self.assertTrue(self.cargar()["ya_estaba"])   # volver a cargarlo lo sigue explicando
        self.assertEqual(self.cargar()["veredicto"], r["veredicto"])

    def test_si_al_elegido_le_falta_memoria_lo_dice(self):
        self.libre = 0.5
        self.assertEqual(self.cargar()["veredicto"], self.esperado("motor_no_cabe"))
        self.assertEqual(self.arrancados, ["llamacpp"])

    def test_si_rechaza_la_peticion_por_memoria_lo_dice(self):
        _Backend.rechazos = 1
        self.assertEqual(self.cargar()["veredicto"], self.esperado("motor_no_cabe"))
        self.assertEqual(self.arrancados, ["mlx-serve", "llamacpp"])

    def test_otra_build_del_mismo_motor_no_es_otro_motor(self):
        self.catalogo[IDENT].update(motor="llamacpp", respaldo={"motor": "llamacpp", "contexto": 65536})
        self.gestor.backend_modelo, self.gestor.backend_pid = IDENT, 1
        self.gestor.backend_etiqueta, self.gestor.causa_respaldo = "respaldo llamacpp", "motor_no_arranca"
        self.assertEqual(self.gestor.motor_activo(), ("llamacpp", None))

    def test_la_version_anterior_del_respaldo_se_llama_igual(self):
        self.gestor.backend_modelo, self.gestor.causa_respaldo = IDENT, "motor_no_arranca"
        self.gestor.backend_etiqueta = "respaldo llamacpp (versión anterior)"
        self.assertEqual(self.gestor.motor_activo(), ("llamacpp", "motor_no_arranca"))

    def test_si_ninguno_arranca_la_carga_da_el_motivo_del_servidor(self):
        self.fallan = {"mlx-serve", "llamacpp"}
        error = self.cargar()["error"]
        self.assertIn("se ha cerrado al arrancar", error["mensaje"])
        self.assertIsNone(carga._causa_carga(error))   # el servidor ya probó el respaldo: no se cambia de motor

    def test_no_se_quita_a_un_programa_el_modelo_que_usa(self):
        self.gestor.backend_modelo, self.gestor.backend_pid = "otro", 1
        self.assertEqual(self.cargar()["error"]["codigo"], "sin-instancia")
        self.assertEqual(self.arrancados, [])

    def test_el_trabajo_de_carga_lleva_el_veredicto(self):
        self.fallan = {"mlx-serve"}
        d = {"modelo": IDENT, "en_catalogo": True, "nombre": "Demo", "contexto": 65536, "bloqueos": []}
        with mock.patch.object(carga, "diagnostico", return_value=d), \
                mock.patch.object(carga, "_liberar_para_caber"), \
                mock.patch.object(carga, "_muralla_carga", return_value=None):
            from gestor_modelos import trabajos
            trabajo = trabajos.registrar(carga.TIPO, {"modelo": IDENT, "accion": "cargar"})
            self.assertEqual(carga.ejecutar_trabajo(trabajo["id"])["estado"], "completado")
        self.assertEqual(carga.estado(trabajo["id"])["veredicto"], self.esperado("motor_no_arranca"))


if __name__ == "__main__":
    unittest.main()
