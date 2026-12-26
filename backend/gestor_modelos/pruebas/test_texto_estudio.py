"""Contrato de la generación de texto con LLM locales (texto-estudio)."""
from __future__ import annotations

import http.server
import io
import json
import os
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

LIB = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(LIB))

from gestor_modelos import app_api, carga, idioma, motivos_encendido, registro_puertos, texto_estudio  # noqa: E402
from gestor_modelos.pruebas import casos_deteccion as banco  # noqa: E402


def _servido(cargado: bool = True, en_vuelo: int = 0, puerto: int = 9911):
    """Lo que dice `carga.servido`, para las pruebas que no van de cómo se sabe."""
    return lambda _ident, _spec: {"cargado": cargado, "puerto": puerto if cargado else None, "en_vuelo": en_vuelo}


def _spec(ruta: str, **extra) -> dict:
    base = {"motor": "llamacpp", "nombre": "Qwen local", "ruta": ruta, "pesos_gib": 4.2, "contexto": 32768,
            "propio": True, "servicio": "s.qwen-local", "puerto": 9911, "vision": False}
    base.update(extra)
    return base


class TestTextoEstudio(unittest.TestCase):
    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        self.pesos = os.path.join(self._dir.name, "modelo.gguf")
        with open(self.pesos, "wb") as f:
            f.write(banco.gguf())
        self.salida_catalogo = {"qwen-local": _spec(self.pesos)}

    def test_estado_lista_solo_llm_instalados_y_su_servicio(self):
        catalogo = {**self.salida_catalogo,
                    "sin-pesos": _spec("/no/existe.gguf", nombre="Ausente"),
                    "imagen": {"motor": "mflux", "ruta": self.pesos, "propio": False},
                    "otro-motor": {"motor": "mlx-audio", "ruta": self.pesos, "propio": False}}
        salida = texto_estudio.operar({"version_contrato": 1, "accion": "estado"},
                                      catalogo=catalogo, servido=_servido(en_vuelo=2))
        self.assertEqual((salida["version_contrato"], salida["accion"], salida["estado"]),
                         (1, "estado", "ok"))
        self.assertEqual(salida["error"], None)
        self.assertEqual(len(salida["modelos"]), 1)
        fila = salida["modelos"][0]
        self.assertEqual(fila["ident"], "qwen-local")
        self.assertEqual((fila["motor"], fila["motores"]), ("llamacpp", ["llamacpp"]))
        self.assertEqual((fila["puerto"], fila["cargado"], fila["en_vuelo"], fila["instalado"]),
                         (9911, True, 2, True))
        self.assertEqual((fila["vision"], fila["contexto"], fila["pesos_gib"]), (False, 32768, 4.2))
        self.assertEqual(salida["parametros"]["temperatura"]["defecto"], 0.7)
        self.assertEqual(salida["parametros"]["top_p"]["defecto"], 0.95)
        self.assertEqual(salida["parametros"]["max_tokens"]["max"], 4096)
        for clave in ("texto", "modelo", "metricas"):
            self.assertIsNone(salida[clave])

    def test_estado_sin_servicio_marca_no_cargado(self):
        salida = texto_estudio.operar({"version_contrato": 1, "accion": "estado"},
                                      catalogo=self.salida_catalogo, servido=_servido(False))
        self.assertEqual(len(salida["modelos"]), 1)
        self.assertFalse(salida["modelos"][0]["cargado"])
        self.assertEqual(salida["modelos"][0]["en_vuelo"], 0)

    def test_estado_catalogo_vacio(self):
        salida = texto_estudio.operar({"version_contrato": 1, "accion": "estado"}, catalogo={}, servido=_servido(False))
        self.assertEqual((salida["estado"], salida["modelos"]), ("ok", []))

    def test_validacion_de_entrada(self):
        casos = [
            ({"version_contrato": 2, "accion": "estado"}, "versión"),
            ({"version_contrato": 1, "accion": "otra"}, "acción"),
            ({"version_contrato": 1, "accion": "estado", "extra": 1}, "campos desconocidos"),
            ({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local"}, "falta el prompt"),
            ({"version_contrato": 1, "accion": "generar", "prompt": "hola"}, "falta el modelo"),
            ({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local", "prompt": "   "}, "falta el prompt"),
            ({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local", "prompt": "hola",
              "parametros": {"temperatura": 3}}, "temperatura"),
            ({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local", "prompt": "hola",
              "parametros": {"temperatura": True}}, "temperatura"),
            ({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local", "prompt": "hola",
              "parametros": {"top_p": -0.1}}, "top_p"),
            ({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local", "prompt": "hola",
              "parametros": {"max_tokens": 0}}, "max_tokens"),
            ({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local", "prompt": "hola",
              "parametros": {"otro": 1}}, "claves desconocidas"),
            ({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local", "prompt": "hola",
              "sistema": 5}, "sistema"),
            ([], "objeto JSON"),
        ]
        for entrada, fragmento in casos:
            with self.subTest(entrada=entrada):
                salida = texto_estudio.operar(entrada, catalogo=self.salida_catalogo, servido=_servido(False))
                self.assertEqual(salida["estado"], "error")
                self.assertEqual(salida["error"]["codigo"], "entrada")
                self.assertIn(fragmento, salida["error"]["mensaje"])

    def test_generar_devuelve_texto_sin_razonamiento_y_parametros(self):
        pedidas = []

        def pedir(url, cuerpo, timeout):
            pedidas.append((url, cuerpo, timeout))
            return {"choices": [{"message": {"content": "<think>pienso algo</think>Hola, mundo entero.\n"}}],
                    "usage": {"completion_tokens": 7}}

        entrada = {"version_contrato": 1, "accion": "generar", "modelo": "qwen-local",
                   "prompt": "Saluda en una frase", "sistema": "Eres breve",
                   "parametros": {"temperatura": 0.4, "top_p": 0.8, "max_tokens": 64}}
        salida = texto_estudio.operar(entrada, catalogo=self.salida_catalogo, servido=_servido(), pedir=pedir)
        self.assertEqual((salida["estado"], salida["error"]), ("ok", None))
        self.assertEqual(salida["texto"], "Hola, mundo entero.")
        self.assertEqual(salida["modelo"], {"ident": "qwen-local", "puerto": 9911, "motor": "llamacpp"})
        self.assertEqual(salida["metricas"]["caracteres"], len("Hola, mundo entero."))
        self.assertEqual(salida["metricas"]["palabras"], 3)
        self.assertEqual(salida["metricas"]["tokens_salida"], 7)
        self.assertIsInstance(salida["metricas"]["duracion_s"], float)
        self.assertEqual(len(pedidas), 1)
        url, cuerpo, timeout = pedidas[0]
        self.assertEqual(url, "http://127.0.0.1:9911/v1/chat/completions")
        self.assertEqual(timeout, texto_estudio.TIMEOUT_GENERAR_S)
        self.assertEqual(cuerpo["model"], "qwen-local")
        self.assertEqual(cuerpo["messages"], [{"role": "system", "content": "Eres breve"},
                                              {"role": "user", "content": "Saluda en una frase"}])
        self.assertEqual((cuerpo["max_tokens"], cuerpo["temperature"], cuerpo["top_p"]), (64, 0.4, 0.8))
        self.assertFalse(cuerpo["stream"])
        self.assertEqual(cuerpo["chat_template_kwargs"], {"enable_thinking": False})

    def test_generar_sin_sistema_no_manda_mensaje_de_sistema(self):
        capturado = {}

        def pedir(url, cuerpo, timeout):
            capturado.update(cuerpo)
            return {"choices": [{"message": {"content": "Listo"}}]}

        salida = texto_estudio.operar({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local",
                                       "prompt": "Di listo"},
                                      catalogo=self.salida_catalogo,
                                      servido=_servido(),
                                      pedir=pedir)
        self.assertEqual(salida["estado"], "ok")
        self.assertEqual(capturado["messages"], [{"role": "user", "content": "Di listo"}])
        self.assertEqual((capturado["temperature"], capturado["top_p"], capturado["max_tokens"]), (0.7, 0.95, 512))
        self.assertIsNone(salida["metricas"]["tokens_salida"])

    def test_generar_rechaza_modelo_no_instalado(self):
        salida = texto_estudio.operar(self._generar("no-existe"), catalogo=self.salida_catalogo,
                                      servido=_servido(),
                                      pedir=lambda *a: self.fail("no debe llamar al motor"),
                                      encender=lambda *a: self.fail("no hay nada que encender"))
        self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "sin-modelo"))
        self.assertIn("no está instalado", salida["error"]["mensaje"])

    @staticmethod
    def _generar(modelo="qwen-local"):
        return {"version_contrato": 1, "accion": "generar", "modelo": modelo, "prompt": "hola"}

    def test_generar_enciende_el_modelo_apagado(self):
        encendidos = []

        salida = texto_estudio.operar(
            self._generar(), catalogo=self.salida_catalogo, servido=lambda *a: _servido(bool(encendidos))(*a),
            pedir=lambda *a: {"choices": [{"message": {"content": "Listo"}}]},
            encender=lambda ident, nombre: encendidos.append((ident, nombre)) or {"estado": "aplicado"})
        self.assertEqual(encendidos, [("qwen-local", "Qwen local")])
        self.assertEqual((salida["estado"], salida["texto"]), ("ok", "Listo"))
        self.assertTrue(salida["modelos"][0]["cargado"])

    def test_encender_deja_el_modelo_cargado_o_dice_por_que_no(self):
        encendidos = []
        entrada = {"version_contrato": 1, "accion": "encender", "modelo": "qwen-local"}
        servido = lambda *a: _servido(bool(encendidos))(*a)  # noqa: E731
        salida = texto_estudio.operar(entrada, catalogo=self.salida_catalogo, servido=servido,
                                      encender=lambda *a: {"error": {"codigo": "instancia", "mensaje": "No cabe junto a otro."}})
        self.assertEqual((salida["estado"], salida["accion"]), ("error", "encender"))
        self.assertEqual(salida["error"], {"codigo": "sin-modelo", "mensaje": "No cabe junto a otro."})
        salida = texto_estudio.operar(entrada, catalogo=self.salida_catalogo, servido=servido,
                                      encender=lambda *a: encendidos.append(a) or {})
        self.assertEqual((salida["estado"], salida["modelos"][0]["cargado"]), ("ok", True))
        texto_estudio.operar(entrada, catalogo=self.salida_catalogo, servido=servido,
                             encender=lambda *a: self.fail("ya estaba cargado"))

    def test_por_adelantado_solo_se_enciende_lo_que_cabe_sin_tocar_nada(self):
        cabe = {"cabe_ahora": True, "puede_cargar": True, "apagar": [], "bloqueos": []}

        def encender(medida, **campos):
            encendidos = []
            salida = texto_estudio.operar(
                {"version_contrato": 1, "accion": "encender", "modelo": "qwen-local", "si_cabe": True, **campos},
                catalogo=self.salida_catalogo, servido=lambda *a: _servido(bool(encendidos))(*a),
                encender=lambda *a: encendidos.append(a) or {}, medir=lambda ident: medida)
            return salida, len(encendidos)

        salida, veces = encender(cabe)
        self.assertEqual((salida["estado"], veces), ("ok", 1))
        for medida in ({**cabe, "cabe_ahora": False, "apagar": [{"id": "otro"}]}, {**cabe, "cabe_ahora": None}, {**cabe, "puede_cargar": None},
                       {**cabe, "bloqueos": [{"codigo": "motor"}]}, {"bloqueos": [{"codigo": "catalogo"}]}):
            salida, veces = encender(medida)
            self.assertEqual((salida["estado"], salida["error"]["codigo"], veces), ("error", "sin-modelo", 0), medida)
        salida, veces = encender(cabe, si_cabe="sí")
        self.assertEqual((salida["error"]["codigo"], veces), ("entrada", 0))

    def test_lo_que_brida_hace_sola_no_enciende_nada_ni_hace_cola(self):
        def generar(servido):
            return texto_estudio.operar(
                {**self._generar(), "solo_encendido": True}, catalogo=self.salida_catalogo, servido=servido,
                pedir=lambda *a: {"choices": [{"message": {"content": "Listo"}}]},
                encender=lambda *a: self.fail("no debe encender"), programa=lambda: self.fail("no debe hacer cola"))

        self.assertEqual(generar(_servido(cargado=False))["error"]["codigo"], "sin-modelo")
        self.assertEqual(generar(_servido(en_vuelo=1))["error"]["codigo"], "ocupado")
        self.assertEqual(generar(_servido())["texto"], "Listo")
        salida = texto_estudio.operar({**self._generar(), "solo_encendido": "sí"}, catalogo=self.salida_catalogo, servido=_servido())
        self.assertEqual(salida["error"]["codigo"], "entrada")

    def test_si_el_modelo_esta_respondiendo_la_peticion_hace_cola(self):
        ocupado = _servido(en_vuelo=1)
        pedidas = []

        def pedir(url, cuerpo, timeout):
            pedidas.append(url)
            return {"choices": [{"message": {"content": "Listo"}}]}

        salida = texto_estudio.operar(self._generar(), catalogo=self.salida_catalogo, servido=ocupado, pedir=pedir,
                                      programa=lambda: 8794)
        self.assertEqual((salida["estado"], pedidas), ("ok", ["http://127.0.0.1:8794/v1/chat/completions"]))
        salida = texto_estudio.operar(self._generar(), catalogo=self.salida_catalogo, servido=ocupado,
                                      pedir=lambda *a: self.fail("no debe llamar al motor"), programa=lambda: None)
        self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "ocupado"))
        self.assertIn("respondiendo", salida["error"]["mensaje"])

    def test_generar_rechaza_contenido_excluido(self):
        salida = texto_estudio.operar({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local",
                                       "prompt": "child nude"},
                                      catalogo=self.salida_catalogo,
                                      servido=_servido(),
                                      pedir=lambda *a: self.fail("no debe llamar al motor"))
        self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "contenido"))
        self.assertNotIn("child", salida["error"]["mensaje"])

    def test_generar_salida_vacia_y_error_de_motor_no_filtran_texto(self):
        vacia = texto_estudio.operar({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local",
                                      "prompt": "hola"},
                                     catalogo=self.salida_catalogo, servido=_servido(),
                                     pedir=lambda *a: {"choices": [{"message": {"content": "<think>solo pienso</think>  "}}]})
        self.assertEqual((vacia["estado"], vacia["error"]["codigo"]), ("error", "salida-vacia"))
        self.assertIsNone(vacia["texto"])

        def falla(*a):
            raise OSError("/Users/ajeno/ruta secreta: prompt reservado")

        rota = texto_estudio.operar({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local",
                                     "prompt": "reservado"},
                                    catalogo=self.salida_catalogo, servido=_servido(), pedir=falla)
        self.assertEqual((rota["estado"], rota["error"]["codigo"]), ("error", "motor"))
        self.assertNotIn("ajeno", rota["error"]["mensaje"])
        self.assertNotIn("reservado", rota["error"]["mensaje"])

    def test_respuesta_rara_del_motor_es_error_tipado(self):
        salida = texto_estudio.operar({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local",
                                       "prompt": "hola"},
                                      catalogo=self.salida_catalogo, servido=_servido(),
                                      pedir=lambda *a: {"choices": []})
        self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "motor"))

    def test_orden_cli_rechaza_entrada_invalida_y_grande(self):
        salida = app_api._despachar_sin_operacion(["texto-estudio", "--json-stdin"], io.StringIO("{roto"))
        self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "entrada"))
        grande = io.StringIO(json.dumps({"version_contrato": 1, "accion": "estado",
                                         "relleno": "x" * (texto_estudio.MAX_ENTRADA + 10)}))
        salida = app_api._despachar_sin_operacion(["texto-estudio", "--json-stdin"], grande)
        self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "entrada"))
        self.assertIn("demasiado grande", salida["error"]["mensaje"])
        salida = app_api._despachar_sin_operacion(["texto-estudio", "--json"], io.StringIO("{}"))
        self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "orden"))


MOTORES_REALES = json.loads((Path(__file__).parent / "fixtures" / "salud_motores.json").read_text(encoding="utf-8"))


class _Servidor:
    """Un servidor en loopback que contesta lo que se le diga: `rutas` es `{ruta: [código, cuerpo]}` y puede cambiar."""

    def __init__(self, prueba: unittest.TestCase, rutas: dict, al_pedir=None):
        self.rutas, self.pedidas = rutas, []

        class Manejador(http.server.BaseHTTPRequestHandler):
            def responder(yo, codigo: int, datos) -> None:  # noqa: N805
                cuerpo = json.dumps(datos).encode()
                yo.send_response(codigo)
                yo.send_header("Content-Length", str(len(cuerpo)))
                yo.end_headers()
                yo.wfile.write(cuerpo)

            def do_GET(yo):  # noqa: N802, N805
                yo.responder(*self.rutas.get(yo.path, [404, {}]))

            def do_POST(yo):  # noqa: N802, N805
                cuerpo = json.loads(yo.rfile.read(int(yo.headers["Content-Length"])))
                self.pedidas.append(cuerpo)
                if al_pedir:
                    al_pedir()
                yo.responder(200, {"choices": [{"message": {"content": "Listo"}}]})

            def log_message(yo, *_a):  # noqa: N805
                pass

        srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Manejador)
        self.puerto = srv.server_address[1]
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        prueba.addCleanup(srv.server_close)
        prueba.addCleanup(srv.shutdown)


def _motor(nombre: str, modelo: str) -> dict:
    return json.loads(json.dumps(MOTORES_REALES[nombre]).replace("{modelo}", modelo))


class TestConMotoresReales(unittest.TestCase):
    """De apagado a texto con lo que contesta cada motor. Lo único fingido es launchd, que no conoce el servicio."""

    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        self.pesos = os.path.join(self._dir.name, "pesos")
        os.mkdir(self.pesos)
        Path(self.pesos, "config.json").write_text(banco.CHAT, encoding="utf-8")
        Path(self.pesos, "model.safetensors").write_bytes(banco.safetensors())
        self.instancias: dict = {}
        for objetivo, nombre, valor in ((registro_puertos, "_pid_del_servicio", lambda _s: None),
                                        (carga, "_instancias", lambda: self.instancias)):
            parche = mock.patch.object(objetivo, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def _instancia(self, al_pedir=None, **salud) -> _Servidor:
        s = _Servidor(self, {"/health": [200, {"status": "ok", "instancia": "mcode", "modelo": None, "sesiones": 0, "en_vuelo": 0, **salud}]},
                      al_pedir)
        self.instancias["mcode"] = (s.puerto, s.puerto + 1)
        return s

    def _generar(self, catalogo: dict) -> dict:
        with mock.patch.object(carga, "_catalogo", lambda: catalogo), mock.patch.object(carga, "_wired", lambda: 0.0):
            return texto_estudio.operar({"version_contrato": 1, "accion": "generar", "modelo": "qwen-local", "prompt": "hola"},
                                        catalogo=catalogo)

    def test_con_su_servidor_se_enciende_y_escribe(self):
        for motor in ("mlx-serve", "splash", "llamacpp", "omlx", "uzu"):
            with self.subTest(motor=motor):
                cargando = _motor("arrancando", "qwen-local").get(motor, [503, {}])
                servidor = _Servidor(self, {"/health": cargando})
                self._instancia(al_pedir=lambda s=servidor, m=motor: setattr(s, "rutas", _motor(m, "qwen-local")))
                salida = self._generar({"qwen-local": _spec(self.pesos, motor=motor, puerto=servidor.puerto)})
                self.assertEqual((salida["estado"], salida["texto"], salida["error"]), ("ok", "Listo", None))
                self.assertEqual(salida["modelo"]["puerto"], servidor.puerto)
                self.assertEqual([p["messages"][0]["content"] for p in servidor.pedidas], ["hola"])

    def test_sin_servidor_propio_escribe_la_instancia_que_lo_carga(self):
        catalogo = {"qwen-local": _spec(self.pesos, propio=False, servicio=None, puerto=None)}
        instancia = self._instancia(al_pedir=lambda: instancia.rutas["/health"][1].update(modelo="qwen-local"))
        salida = self._generar(catalogo)
        self.assertEqual((salida["estado"], salida["texto"]), ("ok", "Listo"))
        self.assertEqual((salida["modelo"]["puerto"], len(instancia.pedidas)), (instancia.puerto, 2))   # encender y escribir
        # Aunque responda a otro, la petición va a su cola: otra instancia cargaría una segunda copia.
        instancia.rutas["/health"][1].update(en_vuelo=1)
        self.assertEqual(self._generar(catalogo)["modelo"]["puerto"], instancia.puerto)

    def test_otro_modelo_en_ese_puerto_no_cuenta_ni_recibe_nada(self):
        ajeno = _Servidor(self, _motor("mlx-serve", "otro-modelo"))
        salida = self._generar({"qwen-local": _spec(self.pesos, puerto=ajeno.puerto)})
        self.assertEqual((salida["estado"], salida["modelos"][0]["cargado"], ajeno.pedidas), ("error", False, []))

    def test_ocupado_lo_dicen_las_ranuras_y_las_instancias(self):
        rutas = _motor("llamacpp", "qwen-local")
        servidor = _Servidor(self, rutas)
        spec = _spec(self.pesos, puerto=servidor.puerto)
        self.assertEqual(carga.servido("qwen-local", spec), {"cargado": True, "puerto": servidor.puerto, "en_vuelo": 0})
        rutas["/slots"][1][1]["is_processing"] = True
        self.assertEqual(carga.servido("qwen-local", spec)["en_vuelo"], 1)
        servidor.rutas = _motor("mlx-serve", "qwen-local")
        self._instancia(dedicados_en_vuelo={"qwen-local": 3})
        self.assertEqual(carga.servido("qwen-local", spec)["en_vuelo"], 3)

    def test_por_que_no_se_enciende_sin_codigos_y_en_el_idioma_de_la_persona(self):
        instancia = self._instancia()
        catalogo = {"qwen-local": _spec(self.pesos, propio=False, servicio=None, puerto=None)}
        explicado = {"responde": False, "motivo": "«qwen-local» no cabe ahora con la memoria que queda", "explicado": True}
        del_gestor = {**explicado, "motivo": idioma.texto("modelo_se_cierra", codigo="es", modelo="qwen-local")}
        ya_dicho = {**explicado, "motivo": idioma.texto("modelo_ocupado", codigo="en", modelo="Qwen local", otro="Mistral")}
        desconocido = {**explicado, "motivo": "algo que ningún gestor dice"}
        casos = [("es", {"responde": False, "motivo": "HTTP 503"}, "Qwen local no llegó a encenderse. Vuelve a intentarlo."),
                 ("en", {"responde": False, "motivo": "URLError"}, "Qwen local didn’t start. Try again."),
                 ("es", explicado, "Qwen local no cabe ahora con la memoria que queda."),
                 ("en", explicado, idioma.texto("chat_no_cabe", codigo="en")),
                 ("zh-Hans", explicado, idioma.texto("chat_no_cabe", codigo="zh-Hans")),
                 ("en", del_gestor, "Qwen local quit while starting. Try again; if it keeps happening, ask Brida’s Assistant "
                                    "to check the model."),
                 ("en", ya_dicho, ya_dicho["motivo"]),
                 ("zh-Hans", desconocido, "Qwen local 未能加载。请重试。")]
        for codigo, respuesta, esperado in casos:
            with self.subTest(codigo=codigo, respuesta=respuesta), \
                    mock.patch.object(carga, "_responder", lambda *_a, r=respuesta, **_k: r), \
                    mock.patch.object(idioma, "resolver", lambda *_a, c=codigo: c):
                self.assertEqual(self._generar(catalogo)["error"], {"codigo": "sin-modelo", "mensaje": esperado})
        self.assertEqual(instancia.pedidas, [])


class TestMotivosEncendido(unittest.TestCase):
    """Los gestores explican en español por qué no encienden un modelo; aquí se dice en el idioma de la persona."""

    def _traducir(self, motivo: str, codigo: str) -> str | None:
        return motivos_encendido.traducir(motivo, "qwen-local", "Qwen local", codigo)

    def test_cada_plantilla_se_reconoce_y_conserva_sus_valores(self):
        valores = {"modelo": "qwen-local", "nombre": "Qwen local", "gib": "20.5", "otros": "Gemma", "ocupado": "30",
                   "presupuesto": "48", "puerto": "8901", "programa": "Safari", "segundos": "600", "motivo": "launchd 5",
                   "archivo": "raro.py", "opcion": "--trust-remote-code", "otro": "Mistral"}
        for clave in ("convivencia_espera", "dedicado_puerto_fijado", "dedicado_puerto_ajeno", "dedicado_no_responde",
                      "dedicado_no_enciende", "carga_sin_instancia", "chat_no_cabe", "codigo_propio", "codigo_confiado",
                      "mlx_sin_motor", "modelo_ocupado", "modelo_ocupado_sin_nombre", "modelo_ocupado_imagen", "modelo_reservado", "modelo_no_cabe_con",
                      "modelo_no_se_apaga", "modelo_de_fuera", "modelo_se_cierra", "modelo_no_genera"):
            motivo = idioma.texto(clave, codigo="es", **valores)
            for codigo in ("en", "zh-Hans"):
                with self.subTest(clave=clave, codigo=codigo):
                    esperado = idioma.texto(clave, codigo=codigo, **{**valores, "modelo": "Qwen local"})
                    dicho = self._traducir(motivo, codigo)
                    self.assertEqual(dicho.replace(" ", ""), esperado.replace("“Qwen local”", "Qwen local").replace(" ", ""))

    def test_lo_que_va_dentro_tambien_se_traduce(self):
        ocupado = idioma.texto("dedicado_puerto_fijado", codigo="es", modelo="qwen-local", puerto="8901", programa="otro programa")
        self.assertIn("another program is using port 8901", self._traducir(ocupado, "en"))
        dentro = idioma.texto("servicio_sin_respuesta", codigo="es", orden="kickstart", segundos="20")
        apagado = idioma.texto("dedicado_no_enciende", codigo="es", modelo="qwen-local", motivo=dentro)
        self.assertIn("Qwen local: launchctl kickstart didn’t respond within 20 s.", self._traducir(apagado, "en"))

    def test_el_motor_que_se_probo_no_sale_en_el_motivo(self):
        motivo = "mlx-vlm: " + idioma.texto("codigo_propio", codigo="es", modelo="qwen-local", archivo="raro.py")
        self.assertTrue(self._traducir(motivo, "es").startswith("Qwen local trae su propio código (raro.py)"))
        self.assertEqual(self._traducir(motivo, "en"),
                         idioma.texto("codigo_propio", codigo="en", modelo="Qwen local", archivo="raro.py")
                         .replace("“Qwen local”", "Qwen local"))

    def test_lo_que_escribe_cada_gestor_a_mano(self):
        for motivo, ingles, chino in (
            ("«qwen-local» necesita unos 20,5 GB (medido) y ya hay 30 ocupados (al encender): llegaría a 50,5 GB, por encima "
             "del límite seguro de 48. Cierra el navegador u otra aplicación que use mucha memoria y vuelve a intentarlo",
             "Qwen local needs about 20.5 GB (measured)", "Qwen local 约需 20.5 GB（实测）"),
            ("ya hay 40,2 GB de memoria ocupados (ahora) y el límite seguro es 38: con «qwen-local» este Mac podría "
             "bloquearse", "40.2 GB of memory are already in use (now)", "已占用 40.2 GB 内存（当前）"),
            ("el modelo anterior no liberó su memoria a tiempo. Vuelve a intentarlo en un momento",
             "The previous model didn’t free its memory in time", "之前的模型未及时释放内存"),
        ):
            with self.subTest(motivo=motivo):
                self.assertIn(ingles, self._traducir(motivo, "en"))
                self.assertIn(chino, self._traducir(motivo, "zh-Hans"))
                self.assertNotEqual(self._traducir(motivo, "en"), idioma.texto("chat_no_cabe", codigo="en"))
        self.assertEqual(self._traducir("«qwen-local» no cabe por algo que el catálogo no lleva", "en"),
                         idioma.texto("chat_no_cabe", codigo="en"))
        for motivo, ingles, chino in (
            ("«qwen-local» no respondió en 600s", "Qwen local didn’t respond in 600s.", "Qwen local 在 600 秒内没有响应。"),
            ("Atomic Engine no está instalado", "Atomic Engine isn’t installed.", "未安装 Atomic Engine。"),
            ("«qwen-local» tiene varias cuantizaciones sin elegir",
             "Qwen local has several quantizations and none chosen.", "Qwen local 有多个量化但未选择。"),
        ):
            with self.subTest(motivo=motivo):
                self.assertEqual((self._traducir(motivo, "en"), self._traducir(motivo, "zh-Hans")), (ingles, chino))
        self.assertIsNone(self._traducir("algo que ningún gestor dice", "en"))


if __name__ == "__main__":
    unittest.main()
