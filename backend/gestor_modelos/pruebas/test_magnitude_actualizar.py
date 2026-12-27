"""Raíz única de Magnitude, lanzador aislado y mantenedor verificado.

Sin red: la API de GitHub, `codesign` y `spctl` son dobles. La descarga (file://), el sha256, la extracción y el humo
son los de verdad, contra un Magnitude falso que se ejecuta como proceso y escucha en un puerto libre.
"""
import ast
import contextlib
import hashlib
import io
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import unittest
import urllib.error
from contextlib import redirect_stderr, redirect_stdout
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
from pathlib import Path
from unittest import mock

from gestor_modelos import adaptador_magnitude, estado_sistema, motores, motores_prueba, rutas
from gestor_modelos.pruebas import _origen, entorno
from gestor_modelos.pruebas.test_destino_del_motor import _SHIM_GESTOR
from gestor_modelos.pruebas import _parches_motores as parches_motores

BACKEND = str(Path(motores.__file__).resolve().parents[1])
ACTUALIZAR = os.path.join(entorno.binarios(BACKEND), "magnitude-actualizar")
AISLADO = os.path.join(entorno.binarios(BACKEND), "magnitude-aislado")
ETIQUETA = "@magnitudedev/cli@"

# `modo`: ok · sale (serve muere) · una-vez (muere solo la primera) · otra-version · sin-modelos · mudo (no escucha).
FALSO = '''#!{python} -IB
import json, os, subprocess, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer
VERSION, MODO, PUERTO, TESTIGO = {version!r}, {modo!r}, {puerto}, {testigo!r}
if sys.argv[1:] == ["models", "list"]:
    sys.exit(3 if MODO == "sin-modelos" else 0)
if sys.argv[1:] != ["serve"]:
    sys.exit(0)
with open(os.path.join(TESTIGO, "arranques"), "a") as f:
    f.write(json.dumps({{"HOME": os.environ["HOME"], "HF": os.environ["HF_HUB_CACHE"]}}) + "\\n")
primera = open(os.path.join(TESTIGO, "arranques")).read().count("\\n") == 1
if MODO == "sale" or (MODO == "una-vez" and primera):
    sys.exit("no arranco")
# Como el motor real: un hijo en su propio grupo, ejecutado desde la casa de la etapa.
motor = os.path.join(os.environ["HOME"], "motor")
if not os.path.lexists(motor):
    os.symlink("/bin/sleep", motor)
hijo = subprocess.Popen([motor, "120"], start_new_session=True)
open(os.path.join(TESTIGO, "motor.pid"), "w").write(str(hijo.pid))
if MODO == "mudo":
    time.sleep(120)
class M(BaseHTTPRequestHandler):
    def log_message(self, *x):
        pass
    def do_GET(self):
        cuerpo = json.dumps({{"version": "9.9.9" if MODO == "otra-version" else VERSION,
                             "state": {{"_tag": "Ready"}}}}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)
HTTPServer(("127.0.0.1", PUERTO), M).serve_forever()
'''


def _cargar_mantenedor():
    cargador = SourceFileLoader("magnitude_actualizar_prueba", ACTUALIZAR)
    modulo = module_from_spec(spec_from_loader(cargador.name, cargador))
    antes, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        cargador.exec_module(modulo)
    finally:
        sys.dont_write_bytecode = antes
    return modulo


def _puerto_libre() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def _vivo(pid: int) -> bool:
    estado = subprocess.run(["/bin/ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    return bool(estado) and not estado.startswith("Z")


class MantenedorTests(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="a12-u8-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.base = os.path.join(self.dir, "magnitude")
        self.testigo = os.path.join(self.dir, "testigo")
        os.makedirs(self.testigo)
        self.act = _cargar_mantenedor()
        self.puerto = _puerto_libre()
        self.releases = []
        self.firmas = {}  # nombre → {"equipo" (texto de -dv), "certificado", "integra", "notarizado"}
        self.revisados = []
        real = subprocess.run

        def ejecutar(orden, *a, **kw):
            if orden[0] not in ("/usr/bin/codesign", "/usr/sbin/spctl"):
                return real(orden, *a, **kw)
            nombre = os.path.basename(orden[-1])
            f = {"equipo": "8YCG6CT28C", "certificado": "8YCG6CT28C", "integra": True, "notarizado": True,
                 **self.firmas.get(nombre, {})}
            if "--verify" in orden:
                exigido = next((a for a in orden if a.startswith("-R=")), "")
                cumple = f["integra"] and (not exigido or f'"{f["certificado"]}"' in exigido)
                return subprocess.CompletedProcess(orden, 0 if cumple else 3, "", "")
            if "-dv" in orden:
                self.revisados.append(nombre)
                return subprocess.CompletedProcess(orden, 0, "", f"Identifier=x\nTeamIdentifier={f['equipo']}\n")
            if f["notarizado"]:
                return subprocess.CompletedProcess(orden, 0, "", f"{orden[-1]}: accepted\nsource=Notarized Developer ID\n")
            return subprocess.CompletedProcess(orden, 3, "", f"{orden[-1]}: rejected\nsource=Unnotarized Developer ID\n")

        def api(url):
            # Se consultan los tags y resuelve el commit inmutable además del listado de
            # releases.
            if "/tags?" in url:
                return [{"name": r["tag_name"], "commit": {"sha": r["commit_sha"]}}
                        for r in self.releases]
            if "/commits/" in url:
                release = next((r for r in self.releases if url.endswith(r["tag_name"])), None)
                return {"sha": release["commit_sha"]} if release else {}
            if "/releases?" in url:
                return self.releases
            return None

        self.api = mock.Mock(side_effect=api)
        motores.limpiar_cache_canal()
        reg = motores.registro()
        magnitude = dict(reg["magnitude"])
        magnitude["origen"] = {**magnitude["origen"], "prefijo_etiqueta": ETIQUETA}
        catalogo = {**reg, "magnitude": magnitude}
        for parche in (
            mock.patch.dict(os.environ, {"MAGNITUDE_RAIZ": self.base}),
            parches_motores.parchear(motores, "_get_json", self.api),
            parches_motores.parchear(motores, "MALOS", os.path.join(self.dir, "motores-malos.json")),
            parches_motores.parchear(motores, "MARCADOR_VETOS", os.path.join(self.dir, "motores-vetos.creado")),
            parches_motores.parchear(motores, "registro", lambda: catalogo),
            mock.patch.object(motores_prueba, "ESTADO", os.path.join(self.dir, "estado.json")),
            mock.patch.object(adaptador_magnitude, "PUERTO_MAGNITUDE", self.puerto),
            mock.patch.object(subprocess, "run", ejecutar),
            mock.patch.object(self.act, "LIMITE_SOCKET", 4096),  # el sandbox de pruebas tiene rutas largas
            mock.patch.object(self.act, "ESPERA_LISTO_S", 30),
        ):
            parche.start()
            self.addCleanup(parche.stop)

    def publicar(self, version: str, modo: str = "ok", *, digest: str | None = None, sin: str = "") -> str:
        """Añade una release (la más nueva primero) con su paquete real en disco."""
        texto = FALSO.format(python=sys.executable, version=version, modo=modo, puerto=self.puerto,
                             testigo=self.testigo).encode()
        ruta = os.path.join(self.dir, f"{version}.tar.gz")
        with tarfile.open(ruta, "w:gz") as t:
            for nombre, datos, permisos in (("magnitude", texto, 0o755), ("magnitude-service", texto, 0o755),
                                            ("LICENSE", b"Apache-2.0", 0o644)):
                if nombre == sin:
                    continue
                info = tarfile.TarInfo(nombre)
                info.size, info.mode = len(datos), permisos
                t.addfile(info, io.BytesIO(datos))
        with open(ruta, "rb") as f:
            sha = hashlib.sha256(f.read()).hexdigest()
        etiqueta = ETIQUETA + version
        commit_sha = hashlib.sha1(etiqueta.encode("utf-8")).hexdigest()
        self.releases.insert(0, {"tag_name": etiqueta, "commit_sha": commit_sha,
                                 "draft": False, "prerelease": False, "assets": [
            {"name": "magnitude-cli-only-darwin-arm64.tar.gz", "browser_download_url": Path(ruta).as_uri(),
             "size": os.path.getsize(ruta), "digest": f"sha256:{digest or sha}"}]})
        return sha

    def instalada(self, version: str) -> None:
        """Una versión ya activa, como la que dejó el flujo anterior."""
        os.makedirs(os.path.join(self.base, "cli", version))
        _origen.escribir(os.path.join(self.base, "cli", version))
        binario = os.path.join(self.base, "cli", version, "magnitude")
        Path(binario).write_text("#!/bin/sh\n", encoding="utf-8")
        os.chmod(binario, 0o755)
        os.symlink(version, os.path.join(self.base, "cli", "actual"))

    def correr(self, *argv):
        salida, errores = io.StringIO(), io.StringIO()
        with redirect_stdout(salida), redirect_stderr(errores):
            codigo = self.act.main(list(argv))
        return codigo, salida.getvalue() + errores.getvalue()

    def enlace(self, nombre: str) -> str | None:
        ruta = os.path.join(self.base, "cli", nombre)
        return os.readlink(ruta) if os.path.islink(ruta) else None

    def vetadas(self) -> list:
        try:
            with open(motores.MALOS, encoding="utf-8") as f:
                entradas = json.load(f).get("magnitude", [])
            return [e.get("version") if isinstance(e, dict) else e for e in entradas]
        except FileNotFoundError:
            return []

    def arranques(self) -> list:
        try:
            with open(os.path.join(self.testigo, "arranques"), encoding="utf-8") as f:
                return [json.loads(x) for x in f]
        except FileNotFoundError:
            return []

    def intacto(self, codigo_esperado: str, *, salida: int = 1):
        """El rechazo: «actual» sigue en 0.3.3, sin etapa ni carpeta de la candidata."""
        codigo, texto = self.correr("--instalar")
        self.assertEqual(codigo, salida, texto)
        self.assertIn(f"«{codigo_esperado}»", texto)
        self.assertEqual(self.enlace("actual"), "0.3.3")
        self.assertIsNone(self.enlace("anterior"))
        self.assertEqual(sorted(os.listdir(os.path.join(self.base, "cli"))), ["0.3.3", "actual"])
        self.assertFalse(os.path.exists(os.path.join(self.base, ".e")))
        return texto

    def test_release_con_prefijo_del_registro_se_clasifica_por_semver(self):
        self.publicar("0.3.20")
        info = motores.ultima_version("magnitude")
        self.assertEqual(info["version"], ETIQUETA + "0.3.20")
        self.assertEqual(info["sha256"], self.releases[0]["assets"][0]["digest"][7:])

    # ── estado e instalación ─────────────────────────────────────────────────────────────
    def test_estado_por_la_orden_real_dice_ninguna_y_no_escribe(self):
        r = subprocess.Popen([sys.executable, "-B", ACTUALIZAR, "--estado"], stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, text=True)
        salida, errores = r.communicate(timeout=60)
        self.assertEqual(r.returncode, 0, errores)
        self.assertIn("activa: ninguna", salida)
        self.assertFalse(os.path.exists(self.base))
        self.api.assert_not_called()

    def test_instala_verificada_activa_y_deja_marcadores(self):
        sha = self.publicar("0.3.20")
        codigo, texto = self.correr("--instalar")
        self.assertEqual(codigo, 0, texto)
        self.assertEqual(self.enlace("actual"), "0.3.20")
        carpeta = os.path.join(self.base, "cli", "0.3.20")
        self.assertEqual(Path(carpeta, "VERSION").read_text(encoding="utf-8"), "0.3.20\n")  # marcador
        self.assertIn(f"sha256 {sha}", Path(carpeta, "ORIGEN.txt").read_text(encoding="utf-8"))
        self.assertEqual(sorted(self.revisados), ["magnitude", "magnitude-service"])  # cada ejecutable, no LICENSE
        config = json.loads(Path(self.base, "home", ".magnitude", "config.json").read_text(encoding="utf-8"))
        self.assertIs(config["autoDownloadUpdates"], False)
        [arranque] = self.arranques()  # el humo corre una vez, en la casa de la etapa y sin la caché real
        self.assertEqual(arranque, {"HOME": os.path.join(self.base, ".e", "home"),
                                    "HF": os.path.join(self.base, ".e", "hub")})
        self.assertFalse(os.path.exists(os.path.join(self.base, ".e")))

    def test_el_humo_no_deja_procesos_ni_el_puerto_ocupado(self):
        self.publicar("0.3.20")
        self.assertEqual(self.correr("--instalar")[0], 0)
        self.assertFalse(_vivo(int(Path(self.testigo, "motor.pid").read_text())), "el motor del humo sigue vivo")
        with self.assertRaises(OSError):
            socket.create_connection(("127.0.0.1", self.puerto), timeout=2)

    def test_ya_instalada_es_idempotente_y_no_descarga(self):
        self.publicar("0.3.20")
        self.assertEqual(self.correr("--instalar")[0], 0)
        os.unlink(os.path.join(self.dir, "0.3.20.tar.gz"))  # si volviera a descargar, fallaría
        codigo, texto = self.correr("--instalar")
        self.assertEqual(codigo, 0, texto)
        self.assertIn("ya está al día", texto)
        self.assertEqual(len(self.arranques()), 1)
        self.assertIsNone(self.enlace("anterior"))

    def test_nunca_baja_de_version(self):
        self.instalada("0.3.30")
        self.publicar("0.3.20")
        codigo, texto = self.correr("--instalar")
        self.assertEqual(codigo, 0, texto)
        self.assertEqual(self.enlace("actual"), "0.3.30")

    def test_actualiza_conserva_la_anterior_y_vuelve(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20")
        self.assertEqual(self.correr("--instalar")[0], 0)
        self.assertEqual((self.enlace("actual"), self.enlace("anterior")), ("0.3.20", "0.3.3"))
        codigo, texto = self.correr("--volver")
        self.assertEqual(codigo, 0, texto)
        self.assertEqual((self.enlace("actual"), self.enlace("anterior")), ("0.3.3", "0.3.20"))

    def test_volver_sin_anterior_no_toca_nada(self):
        self.instalada("0.3.3")
        codigo, texto = self.correr("--volver")
        self.assertEqual(codigo, 1, texto)
        self.assertIn("«sin_anterior»", texto)
        self.assertEqual(self.enlace("actual"), "0.3.3")

    # ── integridad y firma ───────────────────────────────────────────────────────────────
    def test_digest_distinto_no_instala(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20", digest="0" * 64)
        self.intacto("integridad")
        self.assertEqual(self.revisados, [])
        self.assertEqual(self.vetadas(), [])

    def test_firma_de_otro_equipo_en_un_solo_ejecutable_no_instala(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20")
        self.firmas = {"magnitude-service": {"equipo": "OTROEQUIPO"}}
        self.intacto("firma")
        self.assertEqual(self.arranques(), [], "se ejecutó un binario sin verificar")

    def test_texto_de_dv_que_imita_al_equipo_no_instala(self):
        """`-dv` muestra el equipo esperado, pero el certificado es de otro: lo rechaza el requisito de firma."""
        self.instalada("0.3.3")
        self.publicar("0.3.20")
        self.firmas = {"magnitude": {"certificado": "OTROEQUIPO"}}
        self.intacto("firma")
        self.assertEqual(self.arranques(), [], "se ejecutó un binario sin verificar")

    def test_sin_notarizar_no_instala(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20")
        self.firmas = {"magnitude": {"notarizado": False}}
        self.assertIn("notarizado", self.intacto("firma"))
        self.assertEqual(self.arranques(), [])

    def test_binario_alterado_no_instala(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20")
        self.firmas = {"magnitude": {"integra": False}}
        self.intacto("firma")
        self.assertEqual(self.arranques(), [])

    def test_paquete_sin_el_servicio_no_instala(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20", sin="magnitude-service")
        self.intacto("paquete")

    def test_etiqueta_inesperada_no_instala(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20")
        self.releases[0]["tag_name"] = ETIQUETA + "0.3.20/../../fuera"  # acabaría siendo nombre de carpeta
        self.intacto("origen")

    # ── humo ─────────────────────────────────────────────────────────────────────────────
    def test_humo_fallido_conserva_actual_y_anota_la_version(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20", "sale")
        self.intacto("humo")
        self.assertEqual(self.vetadas(), ["0.3.20"])
        self.assertEqual(len(self.arranques()), 2, "un fallo se confirma una vez antes de vetar")
        self.assertIn("vetadas: 0.3.20\n", self.correr("--estado")[1])

    def test_tras_el_veto_instala_la_ultima_estable_que_pasa(self):
        self.instalada("0.3.3")
        self.publicar("0.3.19")
        self.publicar("0.3.20", "sale")
        self.intacto("humo")
        codigo, texto = self.correr("--instalar")
        self.assertEqual(codigo, 0, texto)
        self.assertEqual(self.enlace("actual"), "0.3.19")

    def test_un_tropiezo_suelto_no_veta(self):
        self.publicar("0.3.20", "una-vez")
        codigo, texto = self.correr("--instalar")
        self.assertEqual(codigo, 0, texto)
        self.assertEqual(self.vetadas(), [])

    def test_salud_de_otra_version_no_instala(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20", "otra-version")
        self.assertIn("9.9.9", self.intacto("humo"))

    def test_orden_fallida_en_el_humo_no_instala(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20", "sin-modelos")
        self.assertIn("models list", self.intacto("humo"))
        self.assertFalse(_vivo(int(Path(self.testigo, "motor.pid").read_text())))

    def test_puerto_ocupado_aplaza_sin_vetar_ni_matar(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20")
        os.unlink(os.path.join(self.dir, "0.3.20.tar.gz"))  # si llegara a descargar, diría «red_temporal»
        with socket.socket() as ajeno:
            ajeno.bind(("127.0.0.1", self.puerto))
            ajeno.listen(4)
            self.intacto("ocupado", salida=75)
            socket.create_connection(("127.0.0.1", self.puerto), timeout=2).close()  # sigue escuchando
        self.assertEqual(self.arranques(), [])
        self.assertEqual(self.vetadas(), [])

    def test_si_responde_otro_proceso_no_se_da_por_buena(self):
        """La carrera: el puerto estaba libre al mirar y quien contesta «Ready 0.3.20» no es la candidata."""
        self.instalada("0.3.3")
        self.publicar("0.3.20", "mudo")

        class Ajeno(BaseHTTPRequestHandler):
            def log_message(self, *x):
                pass

            def do_GET(self):
                cuerpo = json.dumps({"version": "0.3.20", "state": {"_tag": "Ready"}}).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)

        ajeno = ThreadingHTTPServer(("127.0.0.1", self.puerto), Ajeno)
        threading.Thread(target=ajeno.serve_forever, daemon=True).start()
        self.addCleanup(ajeno.server_close)
        self.addCleanup(ajeno.shutdown)
        with mock.patch.object(self.act, "exigir_puerto_libre"):
            self.intacto("ocupado", salida=75)
        self.assertEqual(self.vetadas(), [])

    def test_un_proceso_ajeno_con_argumentos_no_utf8_no_corta_la_parada(self):
        raro = subprocess.Popen(["/bin/sh", "-c", "sleep 60; true", b"argumento-\xe1\xff"], start_new_session=True)
        self.addCleanup(raro.wait)
        self.addCleanup(os.killpg, raro.pid, signal.SIGKILL)
        self.publicar("0.3.20")
        codigo, texto = self.correr("--instalar")
        self.assertEqual(codigo, 0, texto)

    def test_si_la_tabla_de_procesos_no_responde_no_activa_ni_veta(self):
        """`salida_ps` lanza al vencer su plazo (nunca devuelve vacío): sin poder barrer, no se da por buena."""
        self.instalada("0.3.3")
        self.publicar("0.3.20")
        real = subprocess.run

        def ps_colgado(argumentos, *a, **kw):
            if argumentos[0] == "/bin/ps":
                raise subprocess.TimeoutExpired(argumentos, kw.get("timeout"))
            return real(argumentos, *a, **kw)

        with mock.patch.object(subprocess, "run", ps_colgado):
            self.intacto("estado")
        self.assertEqual(self.vetadas(), [])
        os.kill(int(Path(self.testigo, "motor.pid").read_text()), signal.SIGKILL)  # sin tabla no hubo barrido

    # ── entorno: red, destino y ruta ─────────────────────────────────────────────────────
    def test_sin_red_no_escribe_nada(self):
        self.api.side_effect = urllib.error.URLError("sin red")
        codigo, texto = self.correr("--instalar")
        self.assertEqual(codigo, 75, texto)
        self.assertIn("«red_temporal»", texto)
        self.assertFalse(os.path.exists(self.base))

    def test_red_que_cae_al_descargar_conserva_actual(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20")
        os.unlink(os.path.join(self.dir, "0.3.20.tar.gz"))
        self.intacto("red_temporal", salida=75)

    def test_config_ilegible_falla_con_error_tipado_antes_de_descargar(self):
        self.instalada("0.3.3")
        self.publicar("0.3.20")
        os.unlink(os.path.join(self.dir, "0.3.20.tar.gz"))  # si llegara a descargar, diría «red_temporal»
        config = Path(self.base, "home", ".magnitude", "config.json")
        config.parent.mkdir(parents=True)
        config.write_text("{roto", encoding="utf-8")
        self.intacto("estado")
        self.assertEqual(config.read_text(encoding="utf-8"), "{roto")

    def test_destino_del_motor_no_disponible_no_escribe_ni_consulta(self):
        with parches_motores.parchear(motores, "destino_runtime_disponible", return_value=False) as guarda:
            codigo, texto = self.correr("--instalar")
        guarda.assert_called_with("magnitude")
        self.assertEqual(codigo, 75, texto)
        self.assertIn("«destino»", texto)
        self.assertFalse(os.path.exists(self.base))
        self.api.assert_not_called()

    def test_raiz_real_en_red_se_rechaza_aunque_la_del_motor_valga(self):
        real = motores.destino_instalable
        with parches_motores.parchear(motores, "destino_instalable", lambda d, **kw: d != self.base and real(d, **kw)):
            self.assertTrue(motores.destino_runtime_disponible("magnitude"))
            for orden in ("--instalar", "--volver"):
                codigo, texto = self.correr(orden)
                self.assertEqual(codigo, 75, texto)
                self.assertIn("«destino»", texto)
        self.assertFalse(os.path.exists(self.base))

    def test_ruta_larga_para_el_socket_no_instala_ni_veta(self):
        self.publicar("0.3.20")
        with mock.patch.object(self.act, "LIMITE_SOCKET", 103), \
                mock.patch.dict(os.environ, {"MAGNITUDE_RAIZ": os.path.join(self.base, "x" * 80)}):
            codigo, texto = self.correr("--instalar")
        self.assertEqual(codigo, 1, texto)
        self.assertIn("«ruta_larga»", texto)
        self.assertEqual(self.vetadas(), [])
        self.api.assert_not_called()

    def test_la_version_del_registro_se_lee_en_la_raiz_unica(self):
        self.instalada("0.3.3")
        spec = {"version_desde": {"enlace": "{runtimes_dedicados}/magnitude/cli/actual"}}
        with mock.patch.object(rutas, "RUNTIMES_DEDICADOS", self.dir):
            self.assertEqual(estado_sistema.version_runtime(spec), "0.3.3")


class LanzadorTests(unittest.TestCase):
    """`magnitude-aislado` real, con el `motores` real y las rutas dobladas."""

    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="a12-u8-aislado-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.home = os.path.join(self.dir, "home")
        self.runtimes = os.path.join(self.dir, "runtimes")
        self.datos = os.path.join(self.dir, "datos")
        self.hf = os.path.join(self.datos, "hub")
        self.marca = os.path.join(self.dir, "marca")
        for carpeta in (os.path.join(self.home, ".local", "lib", "gestor_modelos"), self.hf, self.runtimes):
            os.makedirs(carpeta)
        Path(self.home, ".local", "lib", "gestor_modelos", "__init__.py").write_text(_SHIM_GESTOR, encoding="utf-8")
        self.raiz = os.path.join(self.runtimes, "magnitude")

    def binario(self, raiz: str) -> None:
        ruta = os.path.join(raiz, "cli", "actual", "magnitude")
        os.makedirs(os.path.dirname(ruta))
        Path(ruta).write_text(f"#!/bin/sh\n/usr/bin/env > '{self.marca}'\necho \"$@\" >> '{self.marca}'\n",
                              encoding="utf-8")
        os.chmod(ruta, 0o755)

    def lanzar(self, *argv, hf: str | None = None, extra: dict | None = None):
        escenario = os.path.join(self.dir, "escenario.json")
        Path(escenario).write_text(json.dumps({"tipo": "local", "runtimes": self.runtimes, "nvme": self.datos,
                                               "hf": hf or self.hf}), encoding="utf-8")
        entorno_hijo = {**{k: v for k, v in os.environ.items() if k != "MAGNITUDE_RAIZ"}, "HOME": self.home,
                        "GESTOR_LIB": os.path.join(self.home, ".local", "lib"),   # el paquete simulado
                        "RM_FIX_BACKEND_REAL": BACKEND, "RM_FIX_ESCENARIO": escenario, **(extra or {})}
        return subprocess.run([AISLADO, *argv], env=entorno_hijo, capture_output=True, text=True, timeout=120)

    def test_arranca_aislado_con_la_cache_de_la_biblioteca_y_sin_autoactualizacion(self):
        self.binario(self.raiz)
        config = Path(self.raiz, "home", ".magnitude", "config.json")
        config.parent.mkdir(parents=True)
        config.write_text('{"network": {"enabled": false}}', encoding="utf-8")
        r = self.lanzar("serve")
        self.assertEqual(r.returncode, 0, r.stderr)
        visto = Path(self.marca).read_text(encoding="utf-8")
        for linea in (f"HOME={self.raiz}/home", f"TMPDIR={self.raiz}/tmp/", f"HF_HUB_CACHE={self.hf}",
                      f"XDG_STATE_HOME={self.raiz}/home/.local/state", "DO_NOT_TRACK=1", "serve"):
            self.assertIn(linea + "\n", visto)
        self.assertEqual(json.loads(config.read_text(encoding="utf-8")),
                         {"network": {"enabled": False}, "autoDownloadUpdates": False})
        self.assertTrue(os.path.isdir(os.path.join(self.raiz, "tmp")))
        self.assertFalse(os.path.exists(os.path.join(self.home, ".magnitude")))

    def test_magnitude_raiz_mueve_la_raiz(self):
        otra = os.path.join(self.dir, "otra-raiz")
        self.binario(otra)
        r = self.lanzar("status", extra={"MAGNITUDE_RAIZ": otra})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(f"HOME={otra}/home\n", Path(self.marca).read_text(encoding="utf-8"))

    def test_arranca_con_la_biblioteca_en_la_carpeta_personal(self):
        self.binario(self.raiz)
        self.datos = os.path.join(self.home, "Brida", "AI")
        hf = os.path.join(self.datos, "huggingface", "hub")
        os.makedirs(hf)
        r = self.lanzar("serve", hf=hf)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(f"HF_HUB_CACHE={hf}\n", Path(self.marca).read_text(encoding="utf-8"))

    def test_cache_de_otra_aplicacion_en_la_carpeta_personal_sale_con_75(self):
        self.binario(self.raiz)
        hf = os.path.join(self.home, "AI", "hub")
        os.makedirs(hf)
        r = self.lanzar("serve", hf=hf)
        self.assertEqual(r.returncode, 75, r.stderr)
        self.assertIn("fuera de la biblioteca", r.stderr)
        self.assertFalse(os.path.exists(self.marca))

    def test_cache_inexistente_sale_con_75_y_mensaje(self):
        self.binario(self.raiz)
        r = self.lanzar("serve", hf=os.path.join(self.datos, "no-existe"))
        self.assertEqual(r.returncode, 75, r.stderr)
        self.assertIn("no está disponible", r.stderr)
        self.assertFalse(os.path.exists(self.marca))

    def test_ordenes_prohibidas_no_llegan_al_binario(self):
        self.binario(self.raiz)
        for orden in ("_install-cli", "connections", "hf", "update"):
            r = self.lanzar(orden, "x")
            self.assertEqual(r.returncode, 64, f"{orden}: {r.stderr}")
        self.assertFalse(os.path.exists(self.marca))

    def test_config_ilegible_no_se_pisa_ni_arranca(self):
        self.binario(self.raiz)
        config = Path(self.raiz, "home", ".magnitude", "config.json")
        config.parent.mkdir(parents=True)
        config.write_text("{roto", encoding="utf-8")
        r = self.lanzar("serve")
        self.assertEqual(r.returncode, 75, r.stderr)
        self.assertEqual(config.read_text(encoding="utf-8"), "{roto")
        self.assertFalse(os.path.exists(self.marca))

    def test_sin_instalar_lo_dice_sin_crear_nada(self):
        r = self.lanzar("serve")
        self.assertEqual(r.returncode, 127, r.stderr)
        self.assertIn("magnitude-actualizar --instalar", r.stderr)
        self.assertFalse(os.path.exists(self.raiz))


class RegistroActualizadoresTests(unittest.TestCase):
    """`modelos-control actualizar-motores`: la lanza en segundo plano, y al acabar retira la marca y avisa al panel."""

    def setUp(self):
        self.casa = tempfile.mkdtemp(prefix="actualizar-motores-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.casa, True)
        os.mkdir(os.path.join(self.casa, ".minimax"))
        self.marca = os.path.join(self.casa, "marca'; echo ajeno; '")
        self.lanzadas = []
        src = open(os.path.join(entorno.binarios(BACKEND), "modelos-control"), encoding="utf-8").read()
        self.ns = {"os": os, "time": time, "H": self.casa, "subprocess": mock.Mock(run=lambda orden, **_: self.lanzadas.append(orden)),
                   "_rutas": mock.Mock(orden_propia=lambda nombre: f"/app/backend/bin/{nombre}")}
        for n in ast.parse(src).body:
            if isinstance(n, ast.FunctionDef) and n.name == "actualizar_motores_ahora":
                exec(compile(ast.Module([n], []), "modelos-control", "exec"), self.ns)

    def test_la_orden_que_lanza_el_boton_existe(self):
        """El empezó a lanzarse con `--ahora`, que `modelos-control` rechazaba: salía con 2 sin que nadie lo viera."""
        control = SourceFileLoader("modelos_control_ahora", os.path.join(entorno.binarios(BACKEND), "modelos-control"))
        modulo = module_from_spec(spec_from_loader(control.name, control))
        control.exec_module(modulo)
        with mock.patch.object(modulo, "actualizar_motores_ahora") as pasada, \
                mock.patch.object(sys, "argv", ["modelos-control", "actualizar-motores", "--ahora"]):
            self.assertFalse(modulo.main())
        pasada.assert_called_once()

    def test_al_acabar_avisa_al_panel_y_guarda_el_registro(self):
        from gestor_modelos import actualizar_motores as todos
        filas = {"magnitude": {"estado": "completado", "de": "1", "a": "2", "motivo": None},
                 "qwegn": {"estado": "fallido", "de": "1", "a": "1", "motivo": "no arranca"}}
        with parches_motores.parchear(motores, "registro", lambda: {i: {"nombre": i.title()} for i in filas}), \
                parches_motores.parchear(motores, "adoptar_legados", lambda: []), \
                mock.patch.object(todos, "uno", lambda ident, m: filas[ident]), \
                mock.patch("gestor_modelos.avisos.registrar_aviso_vigilante"):
            self.ns["actualizar_motores_ahora"](self.marca)
        self.assertFalse(os.path.exists(self.marca))
        self.assertEqual(self.lanzadas, [["/app/backend/bin/modelos-panel", "actualizar-motores"]])
        self.assertIn("qwegn: fallido · 1 → 1 · no arranca",
                      open(f"{self.casa}/.minimax/motores-actualizar.log", encoding="utf-8").read())


class TextosDinamicosTests(unittest.TestCase):
    """Los textos del registro muestran la versión leída del runtime, nunca una cifra fija."""

    TEXTO_B21 = "experimental, instalado y aislado en la raíz única de runtimes de Brida; no predeterminado"
    TEXTO_NOTA = "runtime GGUF para MoE grandes, lanzado siempre aislado. Bloqueado: _install-cli, hf y update."

    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="a12-u8-textos-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.spec = {"estado_b21": self.TEXTO_B21, "nota": self.TEXTO_NOTA,
                     "version_desde": {"enlace": "{runtimes_dedicados}/magnitude/cli/actual"}}

    def enlazar(self, version):
        ruta = os.path.join(self.dir, "magnitude", "cli", "actual")
        if os.path.lexists(ruta):
            os.unlink(ruta)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        os.symlink(version, ruta)

    def test_los_textos_muestran_la_version_leida_del_runtime(self):
        with mock.patch.object(rutas, "RUNTIMES_DEDICADOS", self.dir):
            self.enlazar("0.3.20")
            self.assertIn("(versión instalada: 0.3.20)",
                          estado_sistema.con_version_instalada(self.spec["estado_b21"], self.spec))
            self.assertIn("(versión instalada: 0.3.20)",
                          estado_sistema.con_version_instalada(self.spec["nota"], self.spec))
            self.enlazar("0.3.21")  # el runtime cambia: el texto sigue al enlace, no a una cifra fija
            texto = estado_sistema.con_version_instalada(self.spec["estado_b21"], self.spec)
            self.assertIn("(versión instalada: 0.3.21)", texto)
            self.assertNotIn("0.3.20", texto)

    def test_sin_runtime_legible_el_texto_va_tal_cual(self):
        with mock.patch.object(rutas, "RUNTIMES_DEDICADOS", self.dir):
            self.assertIsNone(estado_sistema.version_runtime(self.spec))  # sin enlace «actual»
            self.assertEqual(estado_sistema.con_version_instalada(self.spec["estado_b21"], self.spec),
                             self.spec["estado_b21"])

    def test_la_fila_b6_lleva_el_estado_b21_con_la_version_del_runtime(self):
        with mock.patch.object(rutas, "RUNTIMES_DEDICADOS", self.dir):
            self.enlazar("0.3.20")
            sal = estado_sistema.motores(
                registro=lambda: {"magnitude": self.spec}, versiones=lambda: {}, estados=lambda: {},
                instalados=lambda: {}, version_instalada=lambda ident: None, catalogo=lambda: {},
                ahora=lambda: "2026-12-09T00:00:00+00:00", bloqueados=lambda: {},
                leer_origen=lambda spec, instalada=None: None, registro_runtimes=lambda: [],
                lmstudio=lambda: {"instalado": False})
            fila = next(m for m in sal["motores"] if m["id"] == "magnitude")
            self.assertIn("(versión instalada: 0.3.20)", fila["estado_b21"])


if __name__ == "__main__":
    unittest.main()
