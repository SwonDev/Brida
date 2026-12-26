"""Interruptor «API local unificada» (`unificada estado|iniciar|parar|arranque`).

Ninguna prueba arranca la API real ni toca ~/Library/LaunchAgents ni launchctl: todo sale por dobles
(`_lanzar`, `_escucha`, `_escucha_el_proceso`, `_pid_agente`, `_vivo`, `_pedir`, `_matar`, `_launchctl`)
y por directorios temporales."""
import fcntl
import json
import os
import plistlib
import signal
import tempfile
import threading
import unittest
from unittest import mock

from gestor_modelos import idioma
from gestor_modelos import unificada_control as uc


PROMETHEUS = """\
# HELP unificada_requests_total Peticiones recibidas, por ruta y código.
# TYPE unificada_requests_total counter
unificada_requests_total{ruta="openai.chat",codigo="200"} 5
unificada_requests_total{ruta="health",codigo="200"} 2
unificada_tok_per_s_count{ruta="openai.chat"} 4
unificada_tok_per_s_sum{ruta="openai.chat"} 50.000
unificada_tokens_total{tipo="prompt"} 120
unificada_tokens_total{tipo="completion"} 340
"""

# Los sondeos de la propia app (`metrics`, `openai.models`) no cuentan como uso real.
PROMETHEUS_CON_SONDEOS = PROMETHEUS + """\
unificada_requests_total{ruta="metrics",codigo="200"} 900
unificada_requests_total{ruta="openai.models",codigo="200"} 900
"""


class _Base(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.raiz = self._tmp.name
        self.estado_dir = os.path.join(self.raiz, "estado")
        self.agentes = os.path.join(self.raiz, "LaunchAgents")
        self.logs = os.path.join(self.raiz, "logs")
        self.ejecutable = os.path.join(self.raiz, "unificada")
        open(self.ejecutable, "w").close()
        os.chmod(self.ejecutable, 0o755)
        for nombre, valor in (
            ("_ruta_estado", os.path.join(self.estado_dir, "unificada.json")),
            ("_ruta_puerto", os.path.join(self.estado_dir, "unificada-puerto.json")),
            ("_carpeta_agentes", self.agentes),
            ("_ejecutable", self.ejecutable),
            ("_carpeta_logs", self.logs),
        ):
            parche = mock.patch.object(uc, nombre, return_value=valor, create=True)
            parche.start()
            self.addCleanup(parche.stop)
        self.lanzados = []
        self.matados = []
        self.launchctl = []
        self.vivos = set()
        self.escuchan = {}  # puerto -> pid que escucha
        self.pid_agente = None  # pid que launchd tiene cargado para la etiqueta (None = no cargado)
        self.pedidos = {}
        self.usos = []
        self.ignora_sigterm = set()
        self.ignora_sigkill = set()
        self.logs_en_bootstrap = None
        self.bootstrap_codigo = 0
        self._patch("_pid_agente", lambda: self.pid_agente)
        self._patch("_escucha", lambda puerto: puerto in self.escuchan)
        self._patch("_escucha_el_proceso", lambda puerto, pid: self.escuchan.get(puerto) == pid)
        self._patch("_vivo", lambda p: p in self.vivos)
        self._patch("_inicio_proceso", lambda p: 777)
        # Con UNIFICADA_KEYCHAIN_SERVICIO exportada, estado() → _token() lanza `security`
        # find-generic-password sobre la lista de llaveros real del usuario. El parche lo corta
        # aunque el módulo se lance fuera de la suite; las pruebas que ya parchean _token con
        # `with` mandan porque su parche anidado se aplica encima.
        parche = mock.patch.object(uc, "_token", return_value=None)
        parche.start()
        self.addCleanup(parche.stop)

    def _patch(self, nombre, funcion):
        parche = mock.patch.object(uc, nombre, side_effect=funcion, create=True)
        parche.start()
        self.addCleanup(parche.stop)

    def _dobles_proceso(self, pid=4242):
        def lanzar(argv, log):
            self.lanzados.append(argv)
            self.vivos.add(pid)
            self.escuchan[int(argv[argv.index("--puerto") + 1])] = pid
            return pid

        self._patch("_lanzar", lanzar)

        def matar(pid_, senal):
            self.matados.append((pid_, senal))
            if senal == signal.SIGKILL and pid_ not in self.ignora_sigkill:
                self.vivos.discard(pid_)
            elif senal == signal.SIGTERM and pid_ not in self.ignora_sigterm:
                self.vivos.discard(pid_)

        self._patch("_matar", matar)

    def _dobles_http(self, metricas=PROMETHEUS, modelos=("qwen-demo",), codigo=200):
        def pedir(url, token=None, uso=False):
            self.pedidos[url] = token
            self.usos.extend([(url, token)] if uso else [])
            if url.endswith("/metrics"):
                return (codigo, metricas) if codigo != 200 else (200, metricas)
            if url.endswith("/v1/models"):
                return (codigo, "") if codigo != 200 else (200, json.dumps({"data": [{"id": m} for m in modelos]}))
            if url.endswith("/health"):
                return 200, json.dumps({"estado": "ok"})
            return 404, ""

        self._patch("_pedir", pedir)

    def _dobles_launchctl(self, codigo_bootstrap=0):
        def launchctl(*args):
            self.launchctl.append(args)
            if args[0] == "bootstrap":
                self.logs_en_bootstrap = os.path.isdir(self.logs)
                return self.bootstrap_codigo or codigo_bootstrap
            if args[0] == "bootout":
                # Descargar el agente detiene su proceso.
                for puerto, pid in list(self.escuchan.items()):
                    if pid == self.pid_agente:
                        self.vivos.discard(pid)
                        self.escuchan.pop(puerto, None)
            return 0

        self._patch("_launchctl", launchctl)

    def _registro(self, **campos):
        os.makedirs(self.estado_dir, exist_ok=True)
        datos = {"pid": 4242, "inicio": 777, "puerto": 8920, "gestor": "http://127.0.0.1:8790", "origen": "manual"}
        datos.update(campos)
        with open(os.path.join(self.estado_dir, "unificada.json"), "w") as f:
            json.dump(datos, f)

    def _existe_registro(self):
        return os.path.exists(os.path.join(self.estado_dir, "unificada.json"))


class EstadoTests(_Base):
    def test_sin_registro_y_sin_agente_esta_parada(self):
        self._dobles_proceso()
        valor = uc.estado()
        self.assertEqual(valor["estado"], "parada")
        self.assertIsNone(valor["url"])
        self.assertIsNone(valor["error"])
        self.assertFalse(valor["arranque_al_iniciar"])

    def test_registro_con_proceso_muerto_se_limpia_y_queda_parada(self):
        self._dobles_proceso()
        self._dobles_http()
        self._registro(pid=999, puerto=8920)
        valor = uc.estado()
        self.assertEqual(valor["estado"], "parada")
        self.assertFalse(self._existe_registro())

    def test_pid_reutilizado_no_se_toma_por_nuestro(self):
        self._dobles_proceso()
        self._dobles_http()
        self.vivos.add(4242)
        self._registro(pid=4242, inicio=1)  # el inicio no coincide: otro proceso con el mismo pid
        valor = uc.estado()
        self.assertEqual(valor["estado"], "parada")
        self.assertFalse(self._existe_registro())

    def test_proceso_vivo_con_metricas_publica_peticiones_y_tok_s(self):
        self._dobles_proceso()
        self._dobles_http()
        uc.iniciar()
        valor = uc.estado()
        self.assertEqual(valor["estado"], "en_marcha")
        self.assertEqual(valor["url"], "http://127.0.0.1:8920/v1")
        self.assertEqual(valor["origen"], "manual")
        self.assertEqual(valor["peticiones"], 7)
        self.assertEqual(valor["tok_por_s"], 12.5)
        self.assertEqual(valor["tokens"], {"prompt": 120, "completion": 340})
        self.assertEqual(valor["modelos"], ["qwen-demo"])

    def test_sin_peticiones_de_tok_s_no_inventa_medida(self):
        self._dobles_proceso()
        self._dobles_http(metricas="unificada_requests_total{ruta=\"health\",codigo=\"200\"} 1\n")
        uc.iniciar()
        valor = uc.estado()
        self.assertIsNone(valor["tok_por_s"])
        self.assertEqual(valor["peticiones"], 1)

    def test_metricas_no_disponibles_dejan_error_legible_sin_romper(self):
        self._dobles_proceso()
        self._patch("_pedir", lambda url, token=None, uso=False: (_ for _ in ()).throw(OSError("sin respuesta")))
        uc.iniciar()
        valor = uc.estado()
        self.assertEqual(valor["estado"], "error")
        self.assertEqual(valor["error"]["codigo"], "metricas")
        self.assertNotIn("sin respuesta", valor["error"]["mensaje"])

    def test_el_token_nunca_aparece_en_la_salida(self):
        self._dobles_proceso()
        self._dobles_http()
        with mock.patch.object(uc, "_token", return_value="SECRETO-123"):
            uc.iniciar()
            valor = uc.estado()
        self.assertNotIn("SECRETO-123", json.dumps(valor))
        self.assertEqual(self.pedidos[next(iter(self.pedidos))], "SECRETO-123")

    def test_pedir_envia_la_cabecera_host_con_el_puerto(self):
        capturas = []

        class _Respuesta:
            status = 200

            def read(self, n):
                return b"{}"

            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

        def urlopen(peticion, timeout=None):
            capturas.append(peticion)
            return _Respuesta()

        with mock.patch.object(uc.urllib.request, "urlopen", side_effect=urlopen):
            uc._pedir("http://127.0.0.1:8920/metrics")
        self.assertEqual(capturas[0].get_header("Host"), "127.0.0.1:8920")
        self.assertEqual(capturas[0].get_header("X-unificada-sondeo"), "1")
        with mock.patch("urllib.request.urlopen", side_effect=OSError) as abrir, self.assertRaises(OSError):
            uc._pedir("http://127.0.0.1:8920/metrics", uso=True)
        self.assertIsNone(abrir.call_args.args[0].get_header("X-unificada-sondeo"))

    def test_403_en_metricas_es_error_y_nunca_en_marcha(self):
        self._dobles_proceso()
        self._dobles_http(codigo=403)
        uc.iniciar()
        valor = uc.estado()
        self.assertEqual(valor["estado"], "error")
        self.assertEqual(valor["error"]["codigo"], "host")

    def test_401_en_metricas_es_error_de_token(self):
        self._dobles_proceso()
        self._dobles_http(codigo=401)
        uc.iniciar()
        valor = uc.estado()
        self.assertEqual(valor["estado"], "error")
        self.assertEqual(valor["error"]["codigo"], "token")

    def test_proceso_vivo_sin_escuchar_es_error_con_pid_y_conserva_el_registro(self):
        self._dobles_proceso()
        self._dobles_http()
        self.vivos.add(4242)
        self._registro(pid=4242, puerto=8920)
        valor = uc.estado()
        self.assertEqual(valor["estado"], "error")
        self.assertEqual(valor["error"]["codigo"], "escucha")
        self.assertEqual(valor["pid"], 4242)
        self.assertTrue(self._existe_registro())
        self.assertEqual(self.pedidos, {})  # no se envía el token a quien no es nuestro

    def test_agente_cargado_que_escucha_es_en_marcha_con_origen_arranque(self):
        self._dobles_proceso()
        self._dobles_http()
        self.pid_agente = 5151
        self.vivos.add(5151)
        self.escuchan[8920] = 5151
        valor = uc.estado()
        self.assertEqual(valor["estado"], "en_marcha")
        self.assertEqual(valor["origen"], "arranque")
        self.assertEqual(valor["pid"], 5151)

    def test_puerto_ocupado_por_ajeno_no_envia_token(self):
        self._dobles_proceso()
        self._dobles_http()
        self.pid_agente = 5151
        self.vivos.add(5151)
        self.escuchan[8920] = 9999  # otro proceso ocupa el puerto del agente
        with mock.patch.object(uc, "_token", return_value="SECRETO-123"):
            valor = uc.estado()
        self.assertEqual(valor["estado"], "error")
        self.assertEqual(valor["error"]["codigo"], "puerto")
        self.assertEqual(self.pedidos, {})

    def test_agente_no_cargado_es_parada_y_no_error(self):
        self._dobles_proceso()
        self._dobles_http()
        self.pid_agente = None
        self.assertEqual(uc.estado()["estado"], "parada")


class IniciarPararTests(_Base):
    def test_iniciar_pasa_gestor_puerto_y_sin_token_en_argv(self):
        self._dobles_proceso()
        self._dobles_http()
        with mock.patch.dict(os.environ, {"UNIFICADA_GESTOR": "http://127.0.0.1:8790"}):
            valor = uc.iniciar()
        argv = self.lanzados[0]
        self.assertIn("--gestor", argv)
        self.assertEqual(argv[argv.index("--gestor") + 1], "http://127.0.0.1:8790")
        self.assertEqual(argv[argv.index("--host") + 1], "127.0.0.1")
        self.assertFalse(any("SECRETO" in a for a in argv))
        self.assertEqual(valor["estado"], "en_marcha")

    def test_credencial_arranca_la_api_una_vez_y_entrega_el_token(self):
        self._dobles_proceso()
        self._dobles_http()
        self.assertEqual(uc.credencial(uc.PUERTOS[0]), ("local", None))
        with mock.patch.object(uc, "_token", return_value="clave-inventada"):
            self.assertEqual(uc.credencial(uc.PUERTOS[0]), ("clave-inventada", None))
        self.assertEqual(len(self.lanzados), 1)

    def test_dar_la_credencial_aplaza_el_cierre_y_consultar_el_estado_no(self):
        self._dobles_proceso()
        self._dobles_http()
        with mock.patch.object(uc, "_token", return_value="clave-inventada"):
            uc.credencial(uc.PUERTOS[0])
        self.assertEqual(self.usos, [(f"http://127.0.0.1:{uc.PUERTOS[0]}/metrics", None)])
        uc.estado()
        self.assertEqual(len(self.usos), 1)
        uc.credencial(uc.PUERTOS[0])
        self.assertEqual(len(self.usos), 2)

    def test_credencial_vuelve_a_arrancar_la_api_que_se_cierra_al_pedirla(self):
        self._dobles_proceso()
        self._dobles_http()
        uc.iniciar()
        pedir = uc._pedir

        def cerrada(url, token=None, uso=False):
            if uso:
                self.vivos.clear()
                self.escuchan.clear()
                raise ConnectionRefusedError
            return pedir(url, token)
        self._patch("_pedir", cerrada)
        self.assertEqual(uc.credencial(uc.PUERTOS[0]), ("local", None))
        self.assertEqual(len(self.lanzados), 2)

    def test_credencial_no_se_entrega_si_otro_programa_ocupa_el_puerto_del_perfil(self):
        self._dobles_proceso()
        self._dobles_http()
        self.escuchan[uc.PUERTOS[0]] = 1
        with mock.patch.object(uc, "_token", return_value="clave-inventada"):
            token, motivo = uc.credencial(uc.PUERTOS[0])
        self.assertIsNone(token)
        self.assertIn(str(uc.PUERTOS[1]), motivo)
        self.assertNotIn("clave-inventada", motivo)

    def _puerto_publicado(self):
        with open(os.path.join(self.estado_dir, "unificada-puerto.json"), encoding="utf-8") as f:
            return json.load(f)["puerto"]

    def test_el_puerto_real_se_publica_y_el_siguiente_arranque_lo_conserva(self):
        self._dobles_proceso()
        self._dobles_http()
        self.escuchan[uc.PUERTOS[0]] = 1  # otro programa
        self.assertIsNone(uc.credencial(uc.PUERTOS[0])[0])
        self.assertEqual(self._puerto_publicado(), uc.PUERTOS[1])
        self.assertEqual(uc.credencial(uc.PUERTOS[1]), ("local", None))

        uc.parar()
        self.escuchan.clear()  # el otro programa también termina: el puerto de siempre vuelve a estar libre
        self.assertEqual(self._puerto_publicado(), uc.PUERTOS[1])
        self.assertEqual(uc.credencial(uc.PUERTOS[1]), ("local", None))

    def test_la_api_del_inicio_de_sesion_tambien_publica_su_puerto(self):
        self._dobles_http()
        self.pid_agente = 5151
        self.vivos.add(5151)
        self.escuchan[uc.PUERTOS[0]] = 5151
        self.assertIsNone(uc.credencial(uc.PUERTOS[1])[0])
        self.assertEqual(self._puerto_publicado(), uc.PUERTOS[0])

    def test_credencial_espera_a_que_acabe_otro_arranque(self):
        self._dobles_proceso()
        self._dobles_http()
        os.makedirs(self.estado_dir)
        with open(os.path.join(self.estado_dir, "unificada.json.cerrojo"), "a", encoding="utf-8") as otro:
            fcntl.flock(otro, fcntl.LOCK_EX)
            hilo = threading.Thread(target=uc.credencial, args=(uc.PUERTOS[0],))
            hilo.start()
            hilo.join(0.5)
            self.assertTrue(hilo.is_alive())
            self.assertEqual(self.lanzados, [])
            fcntl.flock(otro, fcntl.LOCK_UN)
        hilo.join(10)
        self.assertEqual(len(self.lanzados), 1)

    def test_credencial_explica_por_que_no_arranca(self):
        self._dobles_proceso()
        os.unlink(self.ejecutable)
        self.assertEqual(uc.credencial(uc.PUERTOS[0]),
                         (None, idioma.texto("brida_falta_orden", orden="unificada")))

    def test_iniciar_sin_ejecutable_falla_con_motor(self):
        self._dobles_proceso()
        os.unlink(self.ejecutable)
        valor = uc.iniciar()
        self.assertEqual(valor["estado"], "error")
        self.assertEqual(valor["error"]["codigo"], "motor")
        self.assertEqual(self.lanzados, [])

    def test_iniciar_dos_veces_no_lanza_otra_instancia(self):
        self._dobles_proceso()
        self._dobles_http()
        uc.iniciar()
        valor = uc.iniciar()
        self.assertEqual(valor["estado"], "en_marcha")
        self.assertEqual(len(self.lanzados), 1)

    def test_agente_ya_en_marcha_no_lanza_segunda_instancia(self):
        self._dobles_proceso()
        self._dobles_http()
        self.pid_agente = 5151
        self.vivos.add(5151)
        self.escuchan[8920] = 5151
        valor = uc.iniciar()
        self.assertEqual(self.lanzados, [])
        self.assertEqual(valor["estado"], "en_marcha")
        self.assertEqual(valor["origen"], "arranque")

    def test_puerto_ocupado_salta_al_siguiente_libre(self):
        self._dobles_proceso()
        self._dobles_http()
        self.escuchan[uc.PUERTOS[0]] = 1
        valor = uc.iniciar()
        self.assertEqual(valor["puerto"], uc.PUERTOS[1])

    def test_parar_envia_sigterm_y_borra_el_registro(self):
        self._dobles_proceso(pid=4242)
        self._dobles_http()
        uc.iniciar()
        valor = uc.parar()
        self.assertEqual(valor["estado"], "parada")
        self.assertEqual(self.matados[0], (4242, signal.SIGTERM))
        self.assertFalse(self._existe_registro())

    def test_parar_escala_a_sigkill_si_el_proceso_ignora_sigterm(self):
        self._dobles_proceso(pid=4242)
        self._dobles_http()
        uc.iniciar()
        self.ignora_sigterm.add(4242)
        with mock.patch.object(uc, "PLAZO_PARADA_S", 0.0), mock.patch.object(uc, "PLAZO_SIGKILL_S", 0.0):
            valor = uc.parar()
        self.assertIn((4242, signal.SIGKILL), self.matados)
        self.assertEqual(valor["estado"], "parada")
        self.assertFalse(self._existe_registro())

    def test_parar_no_borra_el_registro_si_el_proceso_sigue_vivo(self):
        self._dobles_proceso(pid=4242)
        self._dobles_http()
        uc.iniciar()
        self.ignora_sigterm.add(4242)
        self.ignora_sigkill.add(4242)
        with mock.patch.object(uc, "PLAZO_PARADA_S", 0.0), mock.patch.object(uc, "PLAZO_SIGKILL_S", 0.0):
            valor = uc.parar()
        self.assertEqual(valor["estado"], "error")
        self.assertEqual(valor["error"]["codigo"], "parar")
        self.assertTrue(self._existe_registro())

    def test_parar_con_agente_cargado_usa_bootout_no_senales(self):
        self._dobles_proceso()
        self._dobles_http()
        self._dobles_launchctl()
        self.pid_agente = 5151
        self.vivos.add(5151)
        self.escuchan[8920] = 5151
        valor = uc.parar()
        self.assertIn(("bootout", f"gui/{os.getuid()}/dev.brida.unificada"), self.launchctl)
        self.assertEqual(self.matados, [])
        self.assertEqual(valor["estado"], "parada")


class MetricasTests(_Base):
    def test_resume_prometheus_sin_leer_etiquetas_sensibles(self):
        datos = uc.resumir_metricas(PROMETHEUS)
        self.assertEqual(datos["peticiones"], 7)
        self.assertEqual(datos["tok_por_s"], 12.5)
        self.assertEqual(datos["tokens"], {"prompt": 120, "completion": 340})

    def test_no_cuenta_los_sondeos_propios_de_la_app(self):
        datos = uc.resumir_metricas(PROMETHEUS_CON_SONDEOS)
        self.assertEqual(datos["peticiones"], 7)

    def test_texto_vacio_da_ceros_y_sin_medida(self):
        datos = uc.resumir_metricas("")
        self.assertEqual(datos["peticiones"], 0)
        self.assertIsNone(datos["tok_por_s"])


class ArranqueTests(_Base):
    def _plist(self):
        return os.path.join(self.agentes, "dev.brida.unificada.plist")

    def test_preparar_no_escribe_nada_y_explica_que_hace(self):
        self._dobles_proceso()
        self._dobles_launchctl()
        valor = uc.arranque_preparar(activar=True)
        self.assertEqual(valor["accion"], "preparar")
        self.assertIn("LaunchAgents", valor["explicacion"])
        self.assertIn("iniciar sesión", valor["explicacion"])
        self.assertTrue(valor["huella"])
        self.assertFalse(os.path.exists(self._plist()))
        self.assertEqual(self.launchctl, [])

    def test_la_explicacion_y_el_puerto_salen_del_backend(self):
        self._dobles_proceso()
        valor = uc.arranque_preparar(activar=True)
        self.assertEqual(valor["puerto"], uc.PUERTOS[0])
        self.assertIn(str(uc.PUERTOS[0]), valor["explicacion"])

    def test_confirmar_con_huella_distinta_se_rechaza_sin_escribir(self):
        self._dobles_proceso()
        self._dobles_launchctl()
        valor = uc.arranque_confirmar(activar=True, huella="otra")
        self.assertEqual(valor["error"]["codigo"], "confirmacion")
        self.assertFalse(os.path.exists(self._plist()))
        self.assertEqual(self.launchctl, [])

    def test_confirmar_activar_escribe_plantilla_renderizada_y_la_carga(self):
        self._dobles_proceso()
        self._dobles_launchctl()
        huella = uc.arranque_preparar(activar=True)["huella"]
        valor = uc.arranque_confirmar(activar=True, huella=huella)
        self.assertIsNone(valor["error"])
        self.assertTrue(valor["arranque_al_iniciar"])
        with open(self._plist(), "rb") as f:
            datos = plistlib.load(f)
        self.assertIs(datos["RunAtLoad"], True)
        self.assertNotIn("KeepAlive", datos)
        self.assertEqual(datos["Label"], "dev.brida.unificada")
        argv = datos["ProgramArguments"]
        self.assertEqual(argv[0], self.ejecutable)
        self.assertEqual(argv[argv.index("--inactividad") + 1], "0")
        self.assertEqual(argv[argv.index("--puerto") + 1], str(uc.PUERTOS[0]))
        self.assertIn("bootstrap", [llamada[0] for llamada in self.launchctl])

    def test_el_agente_recibe_el_mismo_servicio_de_llavero_que_el_arranque_manual(self):
        self._dobles_proceso()
        self._dobles_launchctl()
        with mock.patch.dict(os.environ, {"UNIFICADA_KEYCHAIN_SERVICIO": "brida-unificada"}):
            manual = uc._argv_api(uc.PUERTOS[0], uc.INACTIVIDAD_INTERRUPTOR)
            huella = uc.arranque_preparar(activar=True)["huella"]
            uc.arranque_confirmar(activar=True, huella=huella)
        with open(self._plist(), "rb") as f:
            agente = plistlib.load(f)["ProgramArguments"]
        for argv in (manual, agente):
            self.assertEqual(argv[argv.index("--keychain-servicio") + 1], "brida-unificada")
        self.assertEqual(manual[:1], agente[:1])

    def test_confirmar_crea_la_carpeta_de_logs_antes_del_bootstrap(self):
        self._dobles_proceso()
        self._dobles_launchctl()
        huella = uc.arranque_preparar(activar=True)["huella"]
        uc.arranque_confirmar(activar=True, huella=huella)
        self.assertTrue(self.logs_en_bootstrap)

    def test_bootstrap_fallido_borra_el_plist_y_deja_el_arranque_desactivado(self):
        self._dobles_proceso()
        self._dobles_launchctl(codigo_bootstrap=1)
        huella = uc.arranque_preparar(activar=True)["huella"]
        valor = uc.arranque_confirmar(activar=True, huella=huella)
        self.assertEqual(valor["error"]["codigo"], "arranque")
        self.assertFalse(os.path.exists(self._plist()))
        self.assertFalse(valor["arranque_al_iniciar"])

    def test_confirmar_desactivar_retira_el_archivo_y_descarga_el_agente(self):
        self._dobles_proceso()
        self._dobles_launchctl()
        huella = uc.arranque_preparar(activar=True)["huella"]
        uc.arranque_confirmar(activar=True, huella=huella)
        huella_off = uc.arranque_preparar(activar=False)["huella"]
        valor = uc.arranque_confirmar(activar=False, huella=huella_off)
        self.assertIsNone(valor["error"])
        self.assertFalse(valor["arranque_al_iniciar"])
        self.assertFalse(os.path.exists(self._plist()))
        self.assertEqual(self.launchctl[-1][0], "bootout")

    def test_sin_ejecutable_no_instala_el_agente(self):
        self._dobles_proceso()
        os.unlink(self.ejecutable)
        valor = uc.arranque_preparar(activar=True)
        self.assertEqual(valor["error"]["codigo"], "motor")


class DespachoTests(_Base):
    def test_app_api_enruta_estado_y_rechaza_argumentos_extra(self):
        from gestor_modelos import app_api

        self._dobles_proceso()
        valor = app_api.despachar(["unificada", "estado", "--json"])
        self.assertEqual(valor["version_contrato"], 1)
        self.assertEqual(valor["estado"], "parada")
        extra = app_api.despachar(["unificada", "estado", "--json", "--extra"])
        self.assertEqual(extra["estado"], "error")
        self.assertEqual(extra["error"]["codigo"], "entrada")


if __name__ == "__main__":
    unittest.main()
