"""ACE Music · ACE Music v1 Flash como modelo principal de música.

Cubre el contrato del servicio con un servidor falso de su API (petición, progreso, error con
causa y resultado), el flujo de licencia local (sin aceptación no se descarga; aceptada, se
recuerda), la recomendación de música por RAM medida y el pin de la variante ``lm/`` en Apple
Silicon. Sin red y sin HOME real: cada prueba corre bajo el aislamiento de la suite y usa
servidores falsos en loopback y raíces temporales bajo el scratch de pruebas.
"""
from __future__ import annotations

import http.server
import hashlib
import io
import json
import os
import shutil
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import app_api, credenciales, descargas, generar, generar_motores_audio, generar_motores_imagen, generar_recursos, generar_validacion, hardware, hf, motores, procesos, modalidades, rutas, humo_motores  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

REV = "a" * 40
SID = "0" * 32
FLAC = b"fLaC" + b"\x00" * 64


def _limpiar_licencias_de_prueba():
    """Borra solo el estado de licencia que resuelve el sandbox; falla cerrado fuera de él."""
    sandbox = os.environ.get("GESTOR_PRUEBA")
    if not sandbox:
        raise RuntimeError("GESTOR_PRUEBA es obligatorio para limpiar licencias en pruebas")
    raiz = os.path.realpath(sandbox)
    ruta = os.path.realpath(descargas.LICENCIAS_MODELOS)
    if os.path.commonpath((raiz, ruta)) != raiz:
        raise RuntimeError("la ruta de licencias queda fuera de GESTOR_PRUEBA")
    if os.path.exists(ruta):
        os.unlink(ruta)


class TestHumoACEFlash(unittest.TestCase):
    def test_device_type_gpu_del_mlx_se_acepta(self):
        with tempfile.TemporaryDirectory(dir=os.environ["GESTOR_PRUEBA"]) as base:
            raiz = Path(base) / "runtime"
            python = raiz / ".venv/bin/python"
            python.parent.mkdir(parents=True)
            python.touch()
            respuestas = [
                SimpleNamespace(returncode=0, stdout="acemusic 0.1.1", stderr=""),
                SimpleNamespace(returncode=0, stdout="OK gpu", stderr=""),
            ]
            with mock.patch.object(humo_motores, "_temporal", return_value=base), \
                    mock.patch.object(humo_motores, "entorno_motor", return_value={}), \
                    parches_motores.parchear(humo_motores.motores, "entorno_aislado", return_value={}), \
                    mock.patch.object(humo_motores.subprocess, "run", side_effect=respuestas) as ejecutar:
                estado, detalle = humo_motores._acemusic("acemusic", str(raiz))
        self.assertEqual(estado, "ok", detalle)
        self.assertIn("mx.DeviceType.gpu", ejecutar.call_args_list[1].args[0][3])


class _Config:
    """Lo que el servidor falso responde y lo que registra de lo que la app le pide."""

    def __init__(self):
        self.readiness = "ready"
        self.startup = []
        self.eventos = []
        self.estado = "complete"
        self.flac = FLAC
        self.sesion_id = SID
        self.peticiones = []
        self.apagados = 0
        self.paradas = 0


class _ManejadorFalso(http.server.BaseHTTPRequestHandler):
    server: "_ServidorFalso"

    def _json(self, codigo, cuerpo):
        data = json.dumps(cuerpo).encode()
        self.send_response(codigo)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        conf = self.server.config
        ruta = self.path.split("?", 1)[0]
        if ruta == "/api/info":
            return self._json(200, {"readiness": conf.readiness})
        if ruta == "/api/startup":
            return self._json(200, {"models": conf.startup})
        if ruta == f"/api/sessions/{SID}/flac":
            self.send_response(200)
            self.send_header("Content-Type", "audio/flac")
            self.send_header("Content-Length", str(len(conf.flac)))
            self.end_headers()
            self.wfile.write(conf.flac)
            return
        if ruta == f"/api/sessions/{SID}/events":
            return self._json(200, {"events": conf.eventos, "status": conf.estado})
        return self._json(404, {"error": "no existe"})

    def do_POST(self):
        conf = self.server.config
        ruta = self.path.split("?", 1)[0]
        largo = int(self.headers.get("Content-Length") or 0)
        cuerpo = json.loads(self.rfile.read(largo) or b"{}") if largo else {}
        if ruta == "/api/sessions":
            conf.peticiones.append(cuerpo)
            return self._json(200, {"id": conf.sesion_id, "status": "created"})
        if ruta == f"/api/sessions/{SID}/stop":
            conf.paradas += 1
            conf.estado = "stopped"
            return self._json(200, {"status": "stopped"})
        if ruta == "/api/shutdown":
            conf.apagados += 1
            return self._json(202, {})
        if ruta == "/api/eco":   # un servicio que repite en su error el cuerpo que no acepta
            return self._json(422, {"error": "cuerpo no válido: " + json.dumps(cuerpo, ensure_ascii=cuerpo["ascii"])})
        return self._json(404, {"error": "no existe"})

    def log_message(self, *a):
        pass


class _ServidorFalso(http.server.ThreadingHTTPServer):
    config: _Config


class _ProcFalso:
    """El proceso del servicio: vivo (poll None), con pid, y que espera sin bloquear."""

    def __init__(self, pid=None):
        self.pid = pid if pid is not None else os.getpid()
        self.returncode = None
        self.esperas = 0

    def poll(self):
        return None

    def wait(self, timeout=None):
        self.esperas += 1
        self.returncode = 0
        return 0


class _TmFalso:
    """El registro de trabajos mínimo que necesita `_Trabajo`."""

    def __init__(self):
        self.meta = {}

    def leer(self, jid):
        return {"meta": dict(self.meta)}

    def actualizar(self, jid, meta=None, **k):
        if meta is not None:
            self.meta = dict(meta)


def _receta(*, instrumental="no", duracion=30.0, seed=None,
            prompt="una canción de prueba", letra="[verse]\nla la la"):
    return {
        "motor_id": "acemusic",
        "motor": "acemusic",
        "tipo": "musica",
        "modelo": {"id": f"hf:{generar.ACEMUSIC_REPO}@{REV}", "revision": REV},
        "parametros": {"duracion": duracion, "instrumental": instrumental, "seed": seed},
        "prompt": prompt,
        "letra": letra,
    }


class TestContratoServidorFalso(unittest.TestCase):
    """El ejecutor `_acemusic` contra un servidor falso de la API del motor."""

    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        raiz = Path(tempfile.mkdtemp(prefix="ace-flash-", dir=rutas.NVME_PRUEBAS))
        self.addCleanup(lambda: shutil.rmtree(raiz, ignore_errors=True))
        # Runtime del motor: binario y entorno Python que el ejecutor comprueba que existen.
        binario = raiz / "acemusic"
        binario.write_bytes(b"#!/bin/sh\n")
        binario.chmod(0o755)
        venv = raiz / "actual" / ".venv" / "bin" / "python"
        venv.parent.mkdir(parents=True, exist_ok=True)
        venv.write_bytes(b"")
        # Instantánea de pesos en la caché de HF: config.json y los cuatro componentes.
        snap = raiz / "hub" / ("models--" + generar.ACEMUSIC_REPO.replace("/", "--")) / "snapshots" / REV
        for carpeta in ("lm", "drafter", "dit", "decoder"):
            (snap / carpeta).mkdir(parents=True, exist_ok=True)
        (snap / "config.json").write_text("{}")
        (raiz / "ACE-Music-V1-Flash" / "acemusic").mkdir(parents=True)
        self.carpeta = str(raiz / "generacion")
        os.makedirs(self.carpeta, mode=0o700, exist_ok=True)
        self.tmpdir = str(raiz / "tmp")
        os.makedirs(self.tmpdir, mode=0o700, exist_ok=True)

        # Puntos de inyección: rutas, entorno y RAM del Mac; el servicio se levanta con `lanzar`.
        for obj, nombre, valor in (
            (motores, "binario", lambda i: str(binario)),
            (motores, "carpeta", lambda i: str(raiz)),
            (rutas, "HF_HUB", str(raiz / "hub")),
            (rutas, "GENERACIONES", str(raiz / "generaciones")),
            (rutas, "dentro_nvme", lambda r: True),
            (generar_motores_audio, "entorno_generacion", lambda base, **k: {"TMPDIR": self.tmpdir}),
            (generar_motores_imagen, "entorno_generacion", lambda base, **k: {"TMPDIR": self.tmpdir}),
            (generar_motores_audio, "_ram_total_gib", lambda: self.ram),
        ):
            patcher = parches_motores.parchear(obj, nombre, valor)
            patcher.start()
            self.addCleanup(patcher.stop)

    def _servidor(self, conf):
        srv = _ServidorFalso(("127.0.0.1", 0), _ManejadorFalso)
        srv.config = conf
        self.config = conf
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        return srv

    def _ejecutar(self, conf, receta, ram=30.0, carpeta=None):
        self.ram = ram
        lanzado = []

        def lanzar(orden, **k):
            lanzado.append((orden, k))
            self.proc = _ProcFalso()
            return self.proc

        srv = self._servidor(conf)
        trabajo = generar._Trabajo(_TmFalso(), "jid-falso")
        # El proceso que escucha es el de la prueba (el servidor falso): la comprobación de dueño debe pasar.
        with mock.patch.object(procesos, "escucha_el_proceso", return_value=True):
            salidas = generar._acemusic(trabajo, receta, {}, carpeta or self.carpeta, lanzar=lanzar,
                                        puerto=srv.server_port)
        return trabajo, salidas, lanzado, srv.config

    def test_entorno_incluye_el_paquete_python_del_checkout_fijado(self):
        _, _, lanzado, _ = self._ejecutar(_Config(), _receta())
        raiz_runtime = Path(os.path.realpath(Path(motores.carpeta("acemusic")) / "actual"))
        raiz_codigo = str(raiz_runtime / "ACE-Music-V1-Flash")
        self.assertIn(raiz_codigo, lanzado[0][1]["env"]["PYTHONPATH"].split(os.pathsep))

    def test_estado_efimero_del_servicio_no_se_escribe_junto_a_la_salida(self):
        _, _, lanzado, _ = self._ejecutar(_Config(), _receta())
        orden, argumentos = lanzado[0]
        salida_servicio = orden[orden.index("--out") + 1]
        self.assertNotEqual(os.path.commonpath((self.carpeta, salida_servicio)), self.carpeta)
        self.assertFalse(os.path.exists(salida_servicio))
        self.assertTrue(argumentos["env"]["PYTHONPATH"])

    def test_la_peticion_lleva_descripcion_letra_duracion_y_semilla(self):
        conf = _Config()
        _, _, _, conf = self._ejecutar(conf, _receta(prompt="un vals de vientos", letra="[chorus]\noh", seed=7))
        self.assertEqual(len(conf.peticiones), 1)
        self.assertEqual(conf.peticiones[0], {"caption": "un vals de vientos", "lyrics": "[chorus]\noh",
                                              "duration": 30.0, "seed": 7})

    def test_instrumental_no_envia_letra(self):
        conf = _Config()
        _, _, _, conf = self._ejecutar(conf, _receta(instrumental="sí"))
        self.assertEqual(conf.peticiones[0]["lyrics"], "")

    def test_el_progreso_marca_primer_audio_y_fin(self):
        conf = _Config()
        conf.eventos = [{"seq": 1, "event": "first_pcm"},
                        {"seq": 2, "event": "audio", "start": 0, "end": 48000 * 15, "sample_rate": 48000}]
        trabajo, salidas, _, conf = self._ejecutar(conf, _receta())
        self.assertEqual(sorted(trabajo.marcas), ["aceptado", "fin", "listo", "primer_paso"])
        self.assertEqual(trabajo.meta["progreso"]["unidad"], "segundos de audio")
        self.assertEqual(trabajo.meta["progreso"]["hechos"], 15)
        self.assertEqual(conf.apagados, 1)   # el servicio se para al terminar

    def test_error_de_la_cancion_llega_con_su_causa(self):
        conf = _Config()
        conf.eventos = [{"seq": 1, "event": "error", "message": "los pesos no caben en la RAM"}]
        conf.estado = "running"
        with self.assertRaises(RuntimeError) as captura:
            self._ejecutar(conf, _receta())
        self.assertIn("los pesos no caben en la RAM", str(captura.exception))

    def test_servidor_que_no_carga_los_modelos_da_su_causa(self):
        conf = _Config()
        conf.readiness = "failed"
        conf.startup = [{"name": "lm", "error": "modelo corrupto"}]
        with self.assertRaises(RuntimeError) as captura:
            self._ejecutar(conf, _receta())
        self.assertIn("modelo corrupto", str(captura.exception))

    def test_el_resultado_es_un_flac_guardado(self):
        conf = _Config()
        trabajo, salidas, _, _ = self._ejecutar(conf, _receta())
        self.assertEqual(salidas, [{"ruta": os.path.join(self.carpeta, "cancion.flac"), "mime": "audio/flac"}])
        ruta = salidas[0]["ruta"]
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(4), b"fLaC")
        self.assertEqual(os.stat(ruta).st_mode & 0o777, 0o600)

    def test_por_etapas_se_usa_por_debajo_del_umbral_streamed(self):
        conf = _Config()
        _, _, lanzado, _ = self._ejecutar(conf, _receta(), ram=22.0,
                                          carpeta=os.path.join(self.carpeta, "etapas"))
        self.assertIn("--staged", lanzado[0][0])
        conf = _Config()
        _, _, lanzado, _ = self._ejecutar(conf, _receta(), ram=30.0,
                                          carpeta=os.path.join(self.carpeta, "streamed"))
        self.assertNotIn("--staged", lanzado[0][0])

    def test_cancela_y_expone_error_si_el_servidor_queda_en_running(self):
        conf = _Config()
        conf.estado = "running"
        with mock.patch.object(generar_motores_audio, "_plazo_maximo_cancion", return_value=0.25) as plazo:
            with self.assertRaisesRegex(RuntimeError, "superó el tiempo máximo"):
                self._ejecutar(conf, _receta(duracion=240))
        plazo.assert_called_once_with(240)
        self.assertEqual(conf.paradas, 1)
        self.assertEqual(conf.apagados, 1)
        self.assertEqual(conf.estado, "stopped")
        self.assertFalse((Path(self.carpeta) / "cancion.flac").exists())

    def test_sin_instantana_de_pesos_no_genera(self):
        conf = _Config()
        receta = _receta()
        receta["modelo"] = {"id": f"hf:{generar.ACEMUSIC_REPO}@{'b' * 40}", "revision": "b" * 40}
        with self.assertRaises(RuntimeError):
            self._ejecutar(conf, receta)

    def test_un_servidor_ajeno_en_el_puerto_no_recibe_la_receta(self):
        """Si quien escucha en el puerto no es el proceso que Brida lanzó, no se le envía la canción."""
        self.ram = 30.0
        conf = _Config()
        srv = self._servidor(conf)

        def lanzar(orden, **k):
            return _ProcFalso(pid=999999)   # el proceso de Brida no es quien escucha: el puerto lo ocupa otro

        trabajo = generar._Trabajo(_TmFalso(), "jid-falso")
        with self.assertRaises(RuntimeError) as captura:
            generar._acemusic(trabajo, _receta(), {}, self.carpeta, lanzar=lanzar, puerto=srv.server_port)
        self.assertIn("otro proceso", str(captura.exception))
        self.assertEqual(conf.peticiones, [])   # cero peticiones con contenido: la receta nunca sale
        self.assertEqual(conf.apagados, 0)      # ni el apagado se le da al proceso ajeno

    def test_el_servicio_propio_se_apaga_cuando_la_cancion_falla(self):
        """El servicio que Brida lanzó se cierra también cuando la canción falla."""
        conf = _Config()
        conf.eventos = [{"seq": 1, "event": "error", "message": "pesos corruptos"}]
        conf.estado = "running"
        with self.assertRaises(RuntimeError):
            self._ejecutar(conf, _receta())
        self.assertEqual(conf.apagados, 1)               # el /api/shutdown se envía: el servicio se cierra al fallar
        self.assertGreaterEqual(self.proc.esperas, 1)    # el proceso propio se recoge
        self.assertFalse((Path(self.carpeta) / "cancion.flac").exists())

    def test_la_rama_cliente_ninguno_apaga_el_proceso_sin_esperar(self):
        """Cuando el puerto lo ocupa otro (cliente None), el proceso propio se apaga con `_apagar` y sin esperar 30 s."""
        self.ram = 30.0
        conf = _Config()
        srv = self._servidor(conf)
        proc = _ProcFalso(pid=999999)

        def lanzar(orden, **k):
            return proc

        trabajo = generar._Trabajo(_TmFalso(), "jid-falso")
        with mock.patch.object(generar_motores_audio, "_apagar") as apagar:
            with self.assertRaises(RuntimeError):
                generar._acemusic(trabajo, _receta(), {}, self.carpeta, lanzar=lanzar, puerto=srv.server_port)
        apagar.assert_called_once_with(proc)   # el proceso que lanzó Brida se apaga
        self.assertEqual(proc.esperas, 0)      # sin espera de 30 s: no se hace proc.wait antes de apagar

    def test_comfyui_no_envia_el_token_a_un_puerto_ajeno(self):
        """Si quien escucha en el puerto de ComfyUI no es el proceso que Brida lanzó, no se le envía el token."""
        base = tempfile.mkdtemp(prefix="comfyui-ajeno-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(lambda: shutil.rmtree(base, ignore_errors=True))
        comfyui = os.path.join(base, "comfyui")
        imagen = os.path.join(base, "imagen")
        os.makedirs(comfyui, exist_ok=True)
        os.makedirs(imagen, exist_ok=True)
        proc = _ProcFalso(pid=999999)   # el proceso de Brida no es quien escucha: el puerto lo ocupa otro
        with mock.patch.object(rutas, "COMFYUI", comfyui), \
                mock.patch.object(rutas, "IMAGEN", imagen), \
                parches_motores.parchear(motores, "registro", lambda: {"comfyui": {"principal": "ComfyUI/main.py"}}), \
                mock.patch.object(generar_motores_imagen.aceleracion_applesilicon, "activa", return_value=False), \
                mock.patch.object(generar_motores_imagen, "opciones_comfyui", return_value=[]), \
                mock.patch.object(generar.util, "abrir_privado"), \
                mock.patch.object(generar_motores_imagen.subprocess, "Popen", return_value=proc), \
                mock.patch.object(procesos, "escucha", return_value=True), \
                mock.patch.object(procesos, "escucha_el_proceso", return_value=False), \
                mock.patch.object(generar_motores_imagen, "_peticion") as peticion, \
                mock.patch.object(generar_motores_imagen, "_apagar"):
            trabajo = generar._Trabajo(_TmFalso(), "jid-falso")
            with self.assertRaises(RuntimeError) as captura:
                generar._comfyui(trabajo, {}, {}, self.carpeta)
        self.assertIn("otro proceso", str(captura.exception))
        peticion.assert_not_called()   # el token nunca sale hacia quien no es el proceso de Brida


class TestClienteServicio(unittest.TestCase):
    """El cliente HTTP del servicio: un error de la API llega con su causa."""

    def setUp(self):
        conf = _Config()
        srv = _ServidorFalso(("127.0.0.1", 0), _ManejadorFalso)
        srv.config = conf
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        self.receta = {"prompt": "balada íntima de piano", "letra": "Adiós, mañana\nno volveré" + " jamás" * 80}
        self.cliente = generar._ServicioACEMusic(srv.server_port, self.receta)

    def test_error_http_conserva_el_campo_error_de_la_api(self):
        with self.assertRaises(RuntimeError) as captura:
            self.cliente.get("/api/sessions/no-existe/flac")
        self.assertIn("no existe", str(captura.exception))

    def test_error_http_no_repite_los_textos_de_la_peticion(self):
        for ascii_ in (True, False):
            with self.subTest(ascii=ascii_), self.assertRaises(RuntimeError) as captura:
                self.cliente.post("/api/eco", {"ascii": ascii_, "caption": self.receta["prompt"],
                                               "lyrics": self.receta["letra"]})
            mensaje = str(captura.exception)
            self.assertIn("respondió 422: cuerpo no válido", mensaje)
            self.assertIn("[redactado]", mensaje)
            for trozo in ("balada", "Adi", "volver", "jam"):
                self.assertNotIn(trozo, mensaje)

    def test_plazo_de_cancion_es_mayor_entre_diez_minutos_y_tres_duraciones(self):
        self.assertEqual(generar._plazo_maximo_cancion(30), 600)
        self.assertEqual(generar._plazo_maximo_cancion(240), 720)


class TestFlujoLicencia(unittest.TestCase):
    """La licencia de los pesos: sin aceptación no se descarga; aceptada, se recuerda."""

    def setUp(self):
        raiz = os.path.realpath(os.environ["GESTOR_PRUEBA"])
        ruta = os.path.realpath(descargas.LICENCIAS_MODELOS)
        self.assertEqual(os.path.commonpath((raiz, ruta)), raiz)
        _limpiar_licencias_de_prueba()

    def test_la_limpieza_no_borra_un_senuelo_fuera_del_sandbox(self):
        temporal = tempfile.TemporaryDirectory()
        self.addCleanup(temporal.cleanup)
        tmp_aislado = os.path.realpath(tempfile.gettempdir())
        ruta_temporal = os.path.realpath(temporal.name)
        self.assertEqual(os.path.commonpath((ruta_temporal, tmp_aislado)), tmp_aislado)
        centinela = os.path.join(temporal.name, "licencias-modelos.json")
        with open(centinela, "wb") as f:
            f.write(b"no borrar")
        with mock.patch.object(descargas, "LICENCIAS_MODELOS", centinela):
            with self.assertRaisesRegex(RuntimeError, "fuera de GESTOR_PRUEBA"):
                _limpiar_licencias_de_prueba()
        self.assertTrue(os.path.isfile(centinela))
        with open(centinela, "rb") as f:
            self.assertEqual(f.read(), b"no borrar")

    def test_la_ficha_decla_licencia_politica_y_resumen(self):
        ficha = descargas.ficha_licencia_pesos(generar.ACEMUSIC_REPO)
        self.assertIsNotNone(ficha)
        self.assertFalse(ficha["aceptada"])
        self.assertTrue(ficha["url"])
        self.assertIn("es", ficha["resumen"])
        self.assertIn("en", ficha["resumen"])
        self.assertIn("zh", ficha["resumen"])

    def test_sin_aceptacion_el_plan_no_llega_a_descargar(self):
        entrada = {"para_motor": "acemusic", "repo": generar.ACEMUSIC_REPO}
        with self.assertRaises(descargas.AceptacionLicenciaPendiente) as captura:
            descargas._preparar_pesos_motor(entrada, None)
        self.assertEqual(captura.exception.repo, generar.ACEMUSIC_REPO)
        self.assertIsNotNone(captura.exception.ficha)

    def test_preparar_pesos_motor_exige_aceptacion_antes_de_leer_credenciales(self):
        entrada = {"origen": "hf", "para_motor": "acemusic", "repo": generar.ACEMUSIC_REPO}
        with mock.patch.object(credenciales, "leer", side_effect=AssertionError("GATE_INACTIVO")) as leer:
            with self.assertRaises(descargas.AceptacionLicenciaPendiente) as captura:
                descargas.preparar(entrada)
        self.assertEqual(captura.exception.repo, generar.ACEMUSIC_REPO)
        leer.assert_not_called()

    def test_la_ruta_hf_generica_tambien_exige_la_licencia(self):
        entrada = {"origen": "hf", "repo": generar.ACEMUSIC_REPO}
        with mock.patch.object(credenciales, "leer", return_value=None), \
                mock.patch.object(hf, "info_modelo", side_effect=AssertionError("GATE_INACTIVO")) as consultar_hub:
            with self.assertRaises(descargas.AceptacionLicenciaPendiente) as captura:
                descargas.preparar(entrada)
        self.assertEqual(captura.exception.repo, generar.ACEMUSIC_REPO)
        consultar_hub.assert_not_called()

    def test_la_ruta_de_actualizacion_hf_tambien_exige_la_licencia(self):
        entrada = {"origen": "hf", "repo": generar.ACEMUSIC_REPO, "revision": REV,
                   "archivos_fijos": ["lm/model.safetensors"]}
        with mock.patch.object(credenciales, "leer", side_effect=AssertionError("GATE_INACTIVO_ACTUALIZA")) as leer, \
                mock.patch.object(hf, "info_modelo",
                                  side_effect=AssertionError("GATE_INACTIVO_ACTUALIZA_LLEGA_AL_HUB")) as consultar_hub:
            with self.assertRaises(descargas.AceptacionLicenciaPendiente) as captura:
                descargas._preparar_actualizacion_hf(entrada)
        self.assertEqual(captura.exception.repo, generar.ACEMUSIC_REPO)
        leer.assert_not_called()
        consultar_hub.assert_not_called()

    def test_descarga_hf_con_plan_guardado_exige_aceptacion_antes_de_reanudar(self):
        entrada = {"origen": "hf", "repo": generar.ACEMUSIC_REPO, "actualiza": "modelo-local"}
        plan = {"origen": "hf", "repo": generar.ACEMUSIC_REPO, "sha": REV, "bytes": 1,
                "destino": os.environ["GESTOR_PRUEBA"], "plan": {"patrones": ["lm/model.safetensors"],
                "archivos": ["lm/model.safetensors"]}}
        with mock.patch.object(rutas, "exigir_nvme"), \
                mock.patch.object(descargas, "_actualizar"), \
                mock.patch.object(descargas, "_espacio", side_effect=AssertionError("GATE_INACTIVO_PLAN_GUARDADO")), \
                mock.patch.object(credenciales, "leer", side_effect=AssertionError("GATE_INACTIVO_PLAN_GUARDADO")) as leer, \
                mock.patch.object(hf, "descargar", side_effect=AssertionError("GATE_INACTIVO_DESCARGA")) as descargar:
            with self.assertRaises(descargas.AceptacionLicenciaPendiente) as captura:
                descargas._procesar({"id": "actualizacion-prueba", "entrada": entrada, "plan": plan})
        self.assertEqual(captura.exception.repo, generar.ACEMUSIC_REPO)
        leer.assert_not_called()
        descargar.assert_not_called()

    def test_la_ruta_de_salud_de_ace_music_es_la_documentada(self):
        self.assertEqual(modalidades.ruta_salud("acemusic"), "/api/info")

    def test_oid_publico_se_calcula_tras_descargar_y_rechaza_archivo_alterado(self):
        with tempfile.TemporaryDirectory(dir=os.environ["GESTOR_PRUEBA"]) as base:
            snapshot = Path(base) / "models--publico--repo" / "snapshots" / REV
            snapshot.mkdir(parents=True)
            archivo = snapshot / "config.json"
            archivo.write_bytes(b"contenido verificado")
            oid = hf.git_oid_archivo(str(archivo))
            tam = archivo.stat().st_size
            bloque = {"repo": "publico/repo", "commit": REV,
                      "archivos": [{"ruta": archivo.name, "bytes": tam, "git_oid": oid}]}
            info = {"repo": bloque["repo"], "sha": REV, "gated": False,
                    "archivos": [{"ruta": archivo.name, "tam": tam}]}
            with mock.patch.object(rutas, "HF_HUB", base), \
                    parches_motores.parchear(motores, "registro", return_value={"acemusic": {"pesos": [bloque]}}), \
                    mock.patch.object(hf, "info_modelo", return_value=info), \
                    mock.patch.object(hf, "paths_info", side_effect=AssertionError("repo público")):
                plan = descargas._preparar_pesos_motor({"para_motor": "acemusic", "repo": bloque["repo"]}, None)
                self.assertFalse(plan["con_token"])
                self.assertEqual(descargas._verificar_catalogo(plan), [])
                archivo.write_bytes(b"X" * tam)
                errores = descargas._verificar_catalogo(plan)
            self.assertEqual(len(errores), 1)
            self.assertIn("config.json", errores[0])

    def test_descarga_rechaza_el_archivo_que_no_coincide_con_el_catalogo(self):
        from gestor_modelos import indice_instalados

        with tempfile.TemporaryDirectory(dir=os.environ["GESTOR_PRUEBA"]) as base:
            cache = Path(base) / "cache"
            ruta = "lm/model.safetensors"
            correcto = b"contenido fijado en el catalogo"
            alterado = b"contenido distinto tras la descarga"
            plan = {
                "origen": "hf",
                "repo": generar.ACEMUSIC_REPO,
                "sha": REV,
                "clasificacion": {"tipo": "motor", "formato": "pesos-motor", "motor": "acemusic"},
                "plan": {
                    "patrones": [ruta],
                    "archivos": [ruta],
                    "pickles": [],
                    "verificar_local": {ruta: hashlib.sha256(correcto).hexdigest()},
                    "verificar_oid": {},
                    "verificar_sin_hash_hub": [ruta],
                },
                "archivos_info": [{"ruta": ruta, "tam": len(correcto)}],
                "bytes": len(correcto),
                "destino": str(cache),
            }
            entrada = {"origen": "hf", "repo": generar.ACEMUSIC_REPO}
            info = {"repo": generar.ACEMUSIC_REPO, "sha": REV,
                    "archivos": [{"ruta": ruta, "tam": len(alterado)}]}

            def descargar(_repo, _sha, _patrones, _token, hub, **_opciones):
                snapshot = Path(hub) / f"models--{generar.ACEMUSIC_REPO.replace('/', '--')}" / "snapshots" / REV
                archivo = snapshot / ruta
                archivo.parent.mkdir(parents=True)
                archivo.write_bytes(alterado)
                return str(snapshot)

            class HiloInactivo:
                def __init__(self, *_args, **_opciones):
                    pass

                def start(self):
                    pass

                def join(self, timeout=None):
                    pass

            with mock.patch.object(descargas, "_exigir_aceptacion_local"), \
                    mock.patch.object(rutas, "HF_HUB", str(cache)), \
                    mock.patch.object(rutas, "exigir_nvme"), \
                    mock.patch.object(rutas, "ajuste", return_value=0), \
                    mock.patch.object(descargas, "_actualizar"), \
                    mock.patch.object(descargas, "_espacio"), \
                    mock.patch.object(descargas, "cola", return_value=[]), \
                    mock.patch.object(descargas.threading, "Thread", HiloInactivo), \
                    mock.patch.object(credenciales, "leer", return_value=None), \
                    mock.patch.object(hf, "descargar", side_effect=descargar) as bajar, \
                    mock.patch.object(hf, "info_modelo", return_value=info), \
                    mock.patch.object(hf, "verificar", return_value=[]) as verificar_hub, \
                    mock.patch.object(descargas, "_log"), \
                    mock.patch.object(descargas, "_yo", return_value={}), \
                    mock.patch.object(indice_instalados, "anotar_hf",
                                      side_effect=AssertionError("el catálogo no cortó la promoción")):
                with self.assertRaisesRegex(RuntimeError, "archivos que no coinciden: .*model.safetensors"):
                    descargas._procesar({"id": "catalogo-alterado", "entrada": entrada, "plan": plan})

            bajar.assert_called_once()
            verificar_hub.assert_called_once()

    def test_aceptada_se_recuerda_y_el_plan_sigue(self):
        entrada = {"para_motor": "acemusic", "repo": generar.ACEMUSIC_REPO}
        descargas.registrar_aceptacion_local(generar.ACEMUSIC_REPO, "aceptada en la prueba")
        self.assertTrue(descargas._aceptacion_local_registrada(generar.ACEMUSIC_REPO))
        self.assertTrue(descargas.ficha_licencia_pesos(generar.ACEMUSIC_REPO)["aceptada"])
        # Pasada la puerta de licencia, el plan sigue (hasta el Hub): el centinela prueba que no la corta ella.
        def centinela(*a, **k):
            raise ValueError("sigue-hacia-el-hub")
        with mock.patch.object(hf, "info_modelo", centinela):
            with self.assertRaises(ValueError) as captura:
                descargas._preparar_pesos_motor(entrada, None)
        self.assertEqual(str(captura.exception), "sigue-hacia-el-hub")

    def test_planificar_expone_la_ficha_y_tras_aceptar_avanza_sin_leer_llavero(self):
        entrada = {"origen": "hf", "para_motor": "acemusic", "repo": generar.ACEMUSIC_REPO}
        with mock.patch.object(credenciales, "leer", return_value=None), mock.patch.object(
                hf, "info_modelo", side_effect=ValueError("centinela Hub")) as consultar_hub:
            pendiente = app_api.planificar(entrada)
            self.assertEqual(pendiente["estado"], "requiere_aceptacion")
            self.assertEqual(pendiente["licencia_pesos"]["repo"], generar.ACEMUSIC_REPO)
            descargas.registrar_aceptacion_local(generar.ACEMUSIC_REPO, "prueba aislada")
            aceptado = app_api.planificar(entrada)
        self.assertNotEqual(aceptado["estado"], "requiere_aceptacion")
        self.assertNotEqual(aceptado["error"]["codigo"], "aceptacion_licencia")
        consultar_hub.assert_called_once()

    def test_repo_publico_aceptado_no_exige_token_hf_para_oid(self):
        descargas.registrar_aceptacion_local(generar.ACEMUSIC_REPO, "prueba aislada")
        bloque = motores.registro()["acemusic"]["pesos"][0]
        info = {"repo": generar.ACEMUSIC_REPO, "sha": bloque["commit"], "gated": False,
                "archivos": [{"ruta": a["ruta"], "tam": a["bytes"], "sha256": a.get("sha256")}
                             for a in bloque["archivos"]]}
        with mock.patch.object(hf, "info_modelo", return_value=info), \
                mock.patch.object(hf, "paths_info", side_effect=AssertionError("no requiere credenciales")):
            plan = descargas._preparar_pesos_motor(
                {"para_motor": "acemusic", "repo": generar.ACEMUSIC_REPO}, None)
        self.assertTrue(plan["plan"]["verificar_oid"])

    def test_solo_se_registra_lo_que_el_registro_declara(self):
        with self.assertRaises(ValueError):
            descargas.registrar_aceptacion_local("otro/repo-no-declarado")

    def test_la_orden_licencia_modelo_le_y_acepta(self):
        lectura = app_api.despachar(["licencia-modelo", generar.ACEMUSIC_REPO, "--json"])
        self.assertEqual(lectura["estado"], "ok")
        self.assertFalse(lectura["licencia"]["aceptada"])
        aceptacion = app_api.despachar(["licencia-modelo", "aceptar", generar.ACEMUSIC_REPO, "--json-stdin"],
                                       stdin=io.StringIO(json.dumps({"aceptado": True, "nota": "sí"})))
        self.assertEqual(aceptacion["estado"], "ok")
        self.assertTrue(aceptacion["licencia"]["aceptada"])
        self.assertTrue(descargas._aceptacion_local_registrada(generar.ACEMUSIC_REPO))

    def test_aceptar_invalido_o_repo_no_declarado_devuelve_validacion_y_no_deja_rastro(self):
        salida = app_api.despachar(["licencia-modelo", "aceptar", generar.ACEMUSIC_REPO, "--json-stdin"],
                                   stdin=io.StringIO(json.dumps({"aceptado": False})))
        self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "entrada"))
        self.assertIn("aceptado", salida["error"]["mensaje"])
        self.assertFalse(descargas._aceptacion_local_registrada(generar.ACEMUSIC_REPO))

        no_declarado = app_api.despachar(
            ["licencia-modelo", "aceptar", "repositorio/prueba-sin-licencia", "--json-stdin"],
            stdin=io.StringIO(json.dumps({"aceptado": True})))
        self.assertEqual((no_declarado["estado"], no_declarado["error"]["codigo"]), ("error", "entrada"))
        self.assertIn("no declara una licencia", no_declarado["error"]["mensaje"])


class TestRecomendacionMusica(unittest.TestCase):
    """La RAM decide el modo de ACE Music; sin medida fiable no se recomienda (falla cerrado)."""

    def test_por_encima_del_umbral_streamed(self):
        rec = generar.recomendacion_musica(32.0)
        self.assertEqual((rec["motor"], rec["modo"]), ("acemusic", "streamed"))

    def test_por_etapas_entre_umbral_y_streamed(self):
        rec = generar.recomendacion_musica(22.0)
        self.assertEqual((rec["motor"], rec["modo"]), ("acemusic", "staged"))

    def test_por_debajo_de_ambos_umbrales_ace_step(self):
        rec = generar.recomendacion_musica(16.0)
        self.assertEqual((rec["motor"], rec["modo"]), ("acestep", None))

    def test_sin_medida_no_se_recomienda(self):
        for ram in (None, 0, -1):
            rec = generar.recomendacion_musica(ram)
            self.assertIsNone(rec["motor"])
            self.assertIn("RAM", rec["motivo"])


class TestVarianteAppleSilicon(unittest.TestCase):
    """En Apple Silicon la lista cerrada fija `lm/` (BF16 que MLX cuantiza al cargar) y nunca las variantes vLLM."""

    def test_la_lista_cerrada_fija_lm_y_excluye_las_variantes(self):
        ruta = Path(LIB) / "gestor_modelos" / "motores.json"
        bloque = json.loads(ruta.read_text(encoding="utf-8"))["acemusic"]["pesos"][0]
        rutas_archivos = [a["ruta"] for a in bloque["archivos"]]
        self.assertTrue(any(r.startswith("lm/") for r in rutas_archivos))
        for variante in ("lm-int4/", "lm-fp8/", "lm-int8/", "lm-mxfp8/"):
            self.assertFalse(any(r.startswith(variante) for r in rutas_archivos), variante)

    def test_el_recurso_de_la_instantana_se_detecta(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        raiz = Path(tempfile.mkdtemp(prefix="ace-flash-rec-", dir=rutas.NVME_PRUEBAS))
        self.addCleanup(lambda: shutil.rmtree(raiz, ignore_errors=True))
        snap = raiz / ("models--" + generar.ACEMUSIC_REPO.replace("/", "--")) / "snapshots" / REV
        for carpeta in ("lm", "drafter", "dit", "decoder"):
            (snap / carpeta).mkdir(parents=True, exist_ok=True)
        (snap / "config.json").write_text("{}")
        recursos = generar._recursos_ace_music(str(raiz))
        self.assertEqual(len(recursos), 1)
        self.assertEqual(recursos[0]["motor"], "acemusic")
        self.assertEqual(recursos[0]["familia"], generar.ACEMUSIC_FAMILIA)
        self.assertEqual(recursos[0]["id"], f"hf:{generar.ACEMUSIC_REPO}@{REV}")
        registro = motores.registro()["acemusic"]["pesos"][0]["requiere_aceptacion_local"]
        self.assertEqual(recursos[0]["licencia"], registro["nombre"])
        self.assertEqual(recursos[0]["licencia_url"], registro["url"])

    def test_licencia_del_recurso_procede_dinamicamente_del_registro(self):
        raiz = Path(os.environ["GESTOR_PRUEBA"]) / "hub-vacio"
        registro = {"acemusic": {"pesos": [{"repo": generar.ACEMUSIC_REPO,
                                               "requiere_aceptacion_local": {
                                                   "nombre": "Licencia de prueba",
                                                   "url": "https://licencias.example/modelo.txt"}}]}}
        snap = raiz / ("models--" + generar.ACEMUSIC_REPO.replace("/", "--")) / "snapshots" / REV
        for carpeta in ("lm", "drafter", "dit", "decoder"):
            (snap / carpeta).mkdir(parents=True, exist_ok=True)
        (snap / "config.json").write_text("{}", encoding="utf-8")
        with parches_motores.parchear(motores, "registro", return_value=registro):
            recurso = generar._recursos_ace_music(str(raiz))[0]
        self.assertEqual(recurso["licencia"], "Licencia de prueba")
        self.assertEqual(recurso["licencia_url"], "https://licencias.example/modelo.txt")

    def test_el_contrato_conserva_la_licencia_del_registro(self):
        recurso = {"id": f"hf:{generar.ACEMUSIC_REPO}@{REV}", "motor": "acemusic", "carpeta": "huggingface",
                   "archivo": None, "bytes": 1, "licencia": "Licencia de prueba"}
        sin_licencia = {**recurso, "licencia": None}
        with mock.patch.object(generar_recursos, "procedencia", return_value={"licencia": "other"}):
            generar._enriquecer([recurso, sin_licencia], [])
        self.assertEqual(recurso["licencia"], "Licencia de prueba")
        self.assertEqual(sin_licencia["licencia"], "other")

    def test_la_ram_total_no_depende_de_vm_stat(self):
        with mock.patch.object(hardware, "memoria_medida", side_effect=UnicodeDecodeError("utf-8", b"\xff", 0, 1, "x")), \
                mock.patch.object(hardware, "_ram_gib", side_effect=[128.0, 0.0]):
            self.assertEqual(generar._ram_total_gib(), 128.0)
            self.assertIsNone(generar._ram_total_gib())


class TestPlantillaPublicada(unittest.TestCase):
    """La plantilla de ACE Music se publica y su motor está en los ejecutores."""

    def test_la_plantilla_esta_en_plantillas(self):
        plantilla = generar.plantillas().get(("ace-music-flash-txt2music", 1))
        self.assertIsNotNone(plantilla)
        self.assertEqual(plantilla["motor"], "acemusic")
        self.assertIn("acemusic", generar.MOTORES)
        self.assertIn("acemusic", generar.ADAPTADORES)

    def test_letra_es_opcional_y_admitida(self):
        commit = json.loads((Path(LIB) / "gestor_modelos/motores.json").read_text())[
            "acemusic"]["pesos"][0]["commit"]
        recurso = {"id": f"hf:{generar.ACEMUSIC_REPO}@{commit}", "motor": "acemusic",
                   "revision": commit, "familia": "ace_music_flash", "bytes": 1,
                   "marcas": {"minor": False}}
        base = {"version_contrato": 1, "tipo": "musica", "modo": "txt2music", "motor_id": "acemusic",
                "plantilla": {"id": "ace-music-flash-txt2music", "version": 1},
                "modelo": {"id": recurso["id"], "revision": commit}, "prompt": "piano tranquilo",
                "parametros": {"duracion": 30, "instrumental": "no"}, "entradas": [], "loras": []}
        with mock.patch.object(generar_validacion, "recursos", return_value=[recurso]):
            con_letra = generar.validar({**base, "letra": "[verse]\nLuz sobre el mar"})
            sin_letra = generar.validar({**base, "parametros": {"duracion": 30, "instrumental": "sí"}})
        self.assertEqual(con_letra[0]["letra"], "[verse]\nLuz sobre el mar")
        self.assertEqual(sin_letra[0]["letra"], "")


if __name__ == "__main__":
    unittest.main()
