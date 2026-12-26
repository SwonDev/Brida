"""Pruebas de los contratos prever-memoria, sondear y playground. En un subproceso con GESTOR_PRUEBA y contra un
backend OpenAI falso: no se carga ningún modelo ni se toca el estado real."""
from __future__ import annotations

import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno   # noqa: E402


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_app_sondas", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-sondas-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class Falso(BaseHTTPRequestHandler):
    """Backend OpenAI falso: tool_calls, razonamiento separado, JSON estructurado y streaming."""
    recibidas: list = []

    def log_message(self, *a):
        pass

    def _json(self, datos, codigo=200):
        cuerpo = json.dumps(datos).encode()
        self.send_response(codigo)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)

    def do_GET(self):
        self._json({"data": [{"id": "servido-falso"}]})

    def do_POST(self):
        d = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        Falso.recibidas.append(d)
        if d.get("stream"):
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for trozo in ({"choices": [{"delta": {"reasoning_content": "pienso"}}]},
                          {"choices": [{"delta": {"content": "Hola"}}]},
                          {"choices": [{"delta": {"content": " mundo"}, "finish_reason": "stop"}]},
                          {"choices": [], "usage": {"prompt_tokens": 9, "completion_tokens": 3}}):
                self.wfile.write(f"data: {json.dumps(trozo)}\n\n".encode())
            self.wfile.write(b"data: [DONE]\n\n")
            return
        if d.get("tools"):
            msg = {"role": "assistant", "content": None, "tool_calls": [{"id": "1", "type": "function", "function": {
                "name": "obtener_hora", "arguments": json.dumps({"ciudad": "Madrid"})}}]}
        elif d.get("response_format"):
            msg = {"role": "assistant", "content": '{"color": "azul", "numero": 7}'}
        else:
            msg = {"role": "assistant", "reasoning_content": "17 por 23...", "content": "391"}
        self._json({"choices": [{"message": msg, "finish_reason": "stop"}]})


CATALOGO = {"m": {"motor": "mtplx", "motores": {"mtplx": {}, "llamacpp": {"motor": "llamacpp"}},
                  "razonamiento_plantilla": {"clave": "reasoning_effort", "mapa": {"high": "high", "off": "none"}}}}


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestSondas(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.srv = ThreadingHTTPServer(("127.0.0.1", 0), Falso)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()

    def setUp(self):
        from gestor_modelos import rutas, sondas
        self.assertTrue(rutas.aislado())
        self.s, self.rutas = sondas, rutas
        self.orig = (sondas.cargado, sondas._catalogo, sondas.trabajando, sondas.sigue_cargado)
        sondas._catalogo = lambda: CATALOGO
        sondas.trabajando = lambda ident: False
        sondas.sigue_cargado = lambda ident, ya: True
        puerto = self.srv.server_address[1]
        sondas.cargado = lambda ident: {"puerto": puerto, "modelo_servido": "servido-falso", "via": "servicio",
                                        "motor": "mtplx"}
        Falso.recibidas = []

    def tearDown(self):
        self.s.cargado, self.s._catalogo, self.s.trabajando, self.s.sigue_cargado = self.orig

    def _estado_en_disco(self):
        return sorted(os.listdir(self.rutas.ESTADO)) if os.path.isdir(self.rutas.ESTADO) else []

    def test_persistencia_segun_el_proceso_cargado(self):
        orig = self.s._arranco_con_privacidad
        try:
            self.s._arranco_con_privacidad = lambda motor, puerto: True
            self.assertEqual(self.s.persistencia("mtplx", 1)["guarda_contenido"], False)
            self.s._arranco_con_privacidad = lambda motor, puerto: None
            self.assertIsNone(self.s.persistencia("mlx-serve", 1)["guarda_contenido"])
        finally:
            self.s._arranco_con_privacidad = orig
        self.assertEqual(self.s.persistencia("llamacpp", 1)["guarda_contenido"], False)
        self.assertEqual(self.s.persistencia("mtplx", None)["guarda_contenido"], False)   # sin cargar: el próximo arranque
        self.assertIsNone(self.s.persistencia("desconocido", 1)["guarda_contenido"])

    def test_playground_no_carga_nunca(self):
        self.s.cargado = lambda ident: None
        r = self.s.playground({"modelo": "m", "prompt": "hola"})
        self.assertEqual((r["estado"], r["error"]), ("no_cargado", None))
        self.assertEqual(Falso.recibidas, [])

    def test_playground_responde_sin_persistir(self):
        antes = self._estado_en_disco()
        r = self.s.playground({"modelo": "m", "mensajes": [{"role": "user", "content": "secreto-xyz"}],
                               "razonamiento": "off", "max_tokens": 64})
        self.assertEqual(r["estado"], "ok", r)
        self.assertEqual((r["texto"], r["razonamiento"]), ("Hola mundo", "pienso"))
        self.assertEqual(r["metricas"]["completion_tokens"], 3)
        self.assertEqual(r["persistencia"]["modelos_control"], "ninguna")
        # El backend falso es un proceso de MTPLX «antiguo» (sin la redacción de mcode-servidor): se declara.
        self.assertIs(r["persistencia"]["guarda_contenido"], True)
        self.assertIn("120 caracteres", r["persistencia"]["motor"])
        enviada = Falso.recibidas[-1]
        self.assertEqual(enviada["model"], "servido-falso")
        self.assertEqual(enviada["chat_template_kwargs"], {"reasoning_effort": "none"})   # como el gestor
        self.assertEqual(self._estado_en_disco(), antes)   # nada nuevo en el estado del backend

    def test_playground_valida_la_entrada(self):
        for mala in ({"modelo": "m", "mensajes": [{"role": "assistant", "content": "x"}]},
                     {"modelo": "m", "prompt": "x", "max_tokens": 0},
                     {"modelo": "m", "prompt": "x", "razonamiento": "turbo"},
                     {"modelo": "../m", "prompt": "x"}):
            with self.assertRaises(ValueError):
                self.s.playground(mala)
        with self.assertRaises(ValueError):
            self.s.leer_entrada(io.StringIO("x" * (self.s.MAX_ENTRADA + 1)))

    def test_sonda_con_el_modelo_cargado(self):
        r = self.s.sondear({"modelo": "m"})
        self.assertEqual((r["estado"], r["cargado_para_la_sonda"]), ("ok", False), r)
        p = r["pruebas"]
        self.assertEqual((p["herramientas"]["formato"], p["herramientas"]["ok"]), ("tool_calls", True))
        self.assertEqual((p["razonamiento"]["campo_separado"], p["razonamiento"]["respuesta_correcta"]),
                         ("reasoning_content", True))
        self.assertEqual((p["estructurada"]["modo"], p["estructurada"]["ok"]), ("json_schema", True))
        salida = json.dumps(r, ensure_ascii=False)
        for texto in ("Madrid", "17 × 23", "azul", "391"):   # ni prompt ni respuesta en la salida
            self.assertNotIn(texto, salida)

    def test_sonda_sin_cargar_no_carga_salvo_que_se_pida(self):
        import motores_prueba as mp
        self.s.cargado = lambda ident: None
        usado = []
        puerto = self.srv.server_address[1]

        class ServidorFalso:
            def __init__(self, ident, motor):
                usado.append((ident, motor))
                self.puerto, self.modelo, self.carga_s = puerto, "servido-falso", 1.5

            def __enter__(self):
                return self

            def __exit__(self, *a):
                usado.append("descargado")
                return False

            def comprobar(self):
                pass
        r = self.s.sondear({"modelo": "m"}, servidor=ServidorFalso)
        self.assertEqual((r["estado"], usado), ("no_cargado", []))
        original = mp._con_turno
        mp._con_turno = lambda n: (lambda f: f)   # sin el turno real del Mac
        try:
            r = self.s.sondear({"modelo": "m", "motor": "llamacpp", "cargar": True}, servidor=ServidorFalso)
        finally:
            mp._con_turno = original
        self.assertEqual((r["estado"], r["cargado_para_la_sonda"], r["motor"]), ("ok", True, "llamacpp"), r)
        self.assertEqual(usado, [("m", "llamacpp"), "descargado"])   # se descarga al terminar
        self.assertEqual(self.s.sondear({"modelo": "m", "motor": "otro"})["error"]["codigo"], "motor")

    def test_sonda_cortada_por_una_carga_real_se_aplaza(self):
        import motores_prueba as mp
        from gestor_modelos import medidas
        self.s.cargado = lambda ident: None
        puerto = self.srv.server_address[1]

        class Cancelado:
            def __init__(self, ident, motor):
                self.puerto, self.modelo, self.carga_s = puerto, "servido-falso", 1.0

            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

            def comprobar(self):
                raise medidas.Aplazada("una carga de verdad canceló la medida")
        original = mp._con_turno
        mp._con_turno = lambda n: (lambda f: f)
        try:
            r = self.s.sondear({"modelo": "m", "cargar": True}, servidor=Cancelado)
        finally:
            mp._con_turno = original
        self.assertEqual(r["estado"], "aplazada")   # nunca «ok» con las sondas en falso
        self.assertNotIn("pruebas", r)

    def test_ocupado_o_cambiado_no_se_toca(self):
        self.s.trabajando = lambda ident: True
        self.assertEqual(self.s.sondear({"modelo": "m"})["estado"], "ocupado")
        self.assertEqual(self.s.playground({"modelo": "m", "prompt": "x"})["estado"], "ocupado")
        self.assertEqual(Falso.recibidas, [])
        self.s.trabajando = lambda ident: False
        self.s.sigue_cargado = lambda ident, ya: False
        self.assertEqual(self.s.sondear({"modelo": "m"})["error"]["codigo"], "interrumpida")
        self.assertEqual(self.s.playground({"modelo": "m", "prompt": "x"})["estado"], "no_cargado")

    def test_playground_con_un_prompt_demasiado_largo(self):
        cat = {"m": {**CATALOGO["m"], "contexto": 4096}}
        self.s._catalogo = lambda: cat
        r = self.s.playground({"modelo": "m", "prompt": "x" * 4000, "max_tokens": 64})
        self.assertEqual(r["error"]["codigo"], "demasiado_largo")
        self.assertEqual(Falso.recibidas, [])

    def test_prever_memoria_pasa_la_guardia_tal_cual(self):
        self.s.cargado = lambda ident: None
        guardia = {"error": None, "modelo": "m", "motor": "mtplx", "wired_gib": 5.0,
                   "evaluaciones": [{"contexto": 4096, "veredicto": "cabe", "cabe_ahora": True, "motivo": None}]}
        ordenes = []

        def ejecutar(orden):
            ordenes.append(orden)
            return subprocess.CompletedProcess(orden, 0, json.dumps(guardia), "")
        r = self.s.prever_memoria({"modelo": "m", "motor": "mtplx", "contextos": [4096, 32768]}, ejecutar=ejecutar)
        self.assertEqual((r["estado"], r["fuente"], r["cargado"]), ("ok", "motivo_no_cabe", False))
        self.assertEqual(r["arranque_bloqueado"], {"bloqueado": False, "motivo": None})
        self.assertTrue(r["evaluaciones"][0]["puede_cargar"])
        self.assertEqual([{k: v for k, v in e.items() if k != "puede_cargar"} for e in r["evaluaciones"]],
                         guardia["evaluaciones"])   # lo de la guardia pasa tal cual
        self.assertEqual(ordenes[0][1:], ["--prever", "m", "--motor", "mtplx", "--contextos", "4096,32768"])
        with self.assertRaises(ValueError):
            self.s.prever_memoria({"modelo": "m", "contextos": [0]}, ejecutar=ejecutar)
        mal = lambda o: subprocess.CompletedProcess(o, 2, json.dumps({"error": {"codigo": "modelo", "mensaje": "x"}}), "")
        self.assertEqual(self.s.prever_memoria({"modelo": "m"}, ejecutar=mal)["error"]["codigo"], "modelo")

    def test_prevision_para_carga_conserva_el_contexto_elegido(self):
        guardia = {"error": None, "modelo": "m", "motor": "mtplx", "wired_gib": 5.0,
                   "evaluaciones": [{"contexto": 16384, "veredicto": "cabe", "cabe_ahora": True, "motivo": None}]}
        ordenes = []
        arranque_anterior = self.s.arranque_bloqueado
        self.s.arranque_bloqueado = lambda motor: {"bloqueado": False, "motivo": None}
        self.addCleanup(setattr, self.s, "arranque_bloqueado", arranque_anterior)

        def ejecutar(orden):
            ordenes.append(orden)
            return subprocess.CompletedProcess(orden, 0, json.dumps(guardia), "")

        r = self.s.prevision_para_carga("m", "mtplx", 16384, ejecutar=ejecutar)
        self.assertEqual(r["evaluaciones"][0]["contexto"], 16384)
        self.assertEqual(ordenes[0][1:], ["--prever", "m", "--motor", "mtplx", "--contextos", "16384"])
        with self.assertRaises(ValueError):
            self.s.prevision_para_carga("m", "mtplx", 0, ejecutar=ejecutar)


def _prever_de_mcode(catalogo: dict, motores_json: dict | None = None):
    """La función `prever` de mcode-servidor extraída con ast, con dobles de la guardia (sin cargar nada)."""
    import ast
    from types import SimpleNamespace
    ruta = entorno.fuente_servidor("lanzamiento")
    casa = tempfile.mkdtemp(prefix="prever-", dir=rutas.NVME_PRUEBAS)
    if motores_json is not None:
        os.makedirs(f"{casa}/.local/lib/gestor_modelos")
        json.dump(motores_json, open(f"{casa}/.local/lib/gestor_modelos/motores.json", "w"))
    ns = {"json": json, "H": casa, "LIB": f"{casa}/.local/lib", "CONTEXTOS_PREVISION": (4096, 32768, 131072), "MOTIVO_SIN_MEDIDA": "sin medida",
          "TECHO_WIRED_RESULTANTE_GIB": 104.0, "WIRED_TECHO_GIB": 85.3,
          "gestor": SimpleNamespace(refrescar_catalogo=lambda: None, catalogo=catalogo),
          "spec_con_motor": lambda spec, motor: {**spec, "motor": motor},
          "memoria_estimada_gib": lambda ident, spec: (2.0 + spec["contexto"] / 65536, "estimado"),
          "motivo_no_cabe": lambda *a: None, "wired_gib": lambda: 40.0, "_hay_exclusivo": lambda *a: False, "techos_de": lambda _spec: None}
    for nodo in ast.parse(open(ruta, encoding="utf-8").read()).body:
        if isinstance(nodo, ast.FunctionDef) and nodo.name == "prever":
            exec(compile(ast.Module([nodo], []), "mcode-servidor", "exec"), ns)
    return ns["prever"]


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestPreverSobreElMaximo(unittest.TestCase):
    """Un contexto pedido por encima del máximo da su fila «no_cabe» con motivo, en vez de desaparecer."""

    def test_contexto_pedido_sobre_el_maximo_del_modelo(self):
        prever = _prever_de_mcode({"m": {"motor": "mlx-serve", "contexto": 4096, "contexto_max": 32768}})
        res = prever("m", None, [4096, 131072, 1048576])
        filas = {e["contexto"]: e for e in res["evaluaciones"]}
        self.assertEqual(sorted(filas), [4096, 131072, 1048576])
        self.assertEqual((filas[4096]["veredicto"], filas[4096]["supera_maximo"]), ("cabe", False))
        for ctx in (131072, 1048576):
            e = filas[ctx]
            self.assertEqual((e["veredicto"], e["cabe_ahora"], e["supera_maximo"]), ("no_cabe", False, True))
            self.assertIsNone(e["pedira_gib"])
            self.assertIn("el modelo admite como máximo 32768 tokens", e["motivo"])
        claves = set(filas[4096])
        self.assertTrue(all(set(e) == claves for e in filas.values()))   # misma forma: la app exige cada clave

    def test_el_motor_pone_el_limite_y_la_lista_por_omision_no_cambia(self):
        prever = _prever_de_mcode({"m": {"motor": "megakernel", "contexto": 8192, "contexto_max": 131072}},
                                  {"megakernel": {"contexto_max": 32768}})
        e = prever("m", None, [65536])["evaluaciones"]
        self.assertEqual(len(e), 1)
        self.assertIn("el motor megakernel admite como máximo 32768 tokens", e[0]["motivo"])
        por_omision = prever("m", None, None)["evaluaciones"]
        self.assertFalse(any(x["supera_maximo"] for x in por_omision))
        self.assertEqual([x["contexto"] for x in por_omision], [4096, 8192, 32768])

    def test_sondas_no_deja_cargar_lo_que_supera_el_maximo(self):
        from gestor_modelos import sondas
        prever = _prever_de_mcode({"m": {"motor": "mlx-serve", "contexto": 4096, "contexto_max": 32768}})
        salida = json.dumps(prever("m", None, [131072]))
        from unittest import mock
        with mock.patch.object(sondas, "cargado", return_value=None), \
                mock.patch.object(sondas, "arranque_bloqueado", return_value={"bloqueado": False, "motivo": None}):
            r = sondas.prever_memoria({"modelo": "m", "contextos": [131072]},
                                      ejecutar=lambda o: subprocess.CompletedProcess(o, 0, salida, ""))
        self.assertEqual(r["evaluaciones"][0]["puede_cargar"], False)


class TestCableado(unittest.TestCase):
    def test_verbos_en_el_bloque_unico_y_en_app_api(self):
        src = open(entorno.binario_repositorio("modelos-control"), encoding="utf-8").read()
        self.assertIn('"buscar-semantico", "busqueda-web", "mejora-prompt", "texto-estudio", "prever-memoria", "sondear", "playground",', src)
        from gestor_modelos import app_api
        r = app_api.despachar(["sondear", "--json-stdin"], io.StringIO('{"modelo": "../x"}'))
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "entrada"))
        r = app_api.despachar(["playground", "--json-stdin"], io.StringIO("no es json"))
        self.assertEqual(r["error"]["mensaje"], "la entrada no es un JSON válido")


if __name__ == "__main__":
    unittest.main()
