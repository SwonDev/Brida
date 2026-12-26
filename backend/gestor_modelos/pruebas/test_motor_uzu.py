"""Uzu (CLI `mirai`) como motor gestionado del registro.

Sin red ni pesos: la release de GitHub, el paquete y el binario son dobles; la firma, el encierro (`env -i` +
`sandbox-exec`) y el cableado de mcode-servidor son los reales. La única prueba que descarga la CLI oficial está
apagada salvo con `BRIDA_UZU_HUMO=1`.
"""

from __future__ import annotations

import contextlib
import hashlib
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from unittest import mock

from gestor_modelos import (
    alta,
    actualizaciones_elemento,
    cliente_github,
    catalogo_motores,
    comparativa_motores,
    hf,
    humo_motores,
    instalar_motor,
    lanzador_uzu,
    modalidades,
    motores,
    perfiles,
    rutas,
    util,
)
from gestor_modelos.pruebas import entorno
from gestor_modelos.pruebas import _parches_motores as parches_motores

BINARIO = "mirai-aarch64-apple-darwin"
ASSET = f"{BINARIO}.tar.gz"
SHA = "077f658e76103667e187488038d978d955d9003331d66e2a5fe696334e0e28c2"
URL = f"https://github.com/trymirai/uzu/releases/download/0.7.11/{ASSET}"
LIB = Path(__file__).resolve().parents[2]
BIN = next(p for p in (LIB / "bin", LIB.parent / "bin") if (p / "mcode-servidor").is_file())

# Binario simulado: contesta --version/--help y deja anotado con qué entorno lo ejecutaron.
BINARIO_FALSO = """#!/bin/sh
env > "$HOME/entorno-visto.txt"
case "$1" in
  --version) echo "cli 0.7.11" ;;
  --help) echo "Commands: list-checkpoints list-models server storage" ;;
esac
"""

# Servidor simulado con las rutas de uzu: /v1/models y chat; /health no existe.
SERVIDOR_FALSO = """#!/opt/homebrew/bin/python3.12
import json, os, socketserver, sys
from http.server import BaseHTTPRequestHandler

args = sys.argv[1:]
ident = args[args.index("--model") + 1]
puerto = int(args[args.index("--port") + 1])


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def responder(self, codigo, cuerpo):
        datos = json.dumps(cuerpo).encode()
        self.send_response(codigo)
        self.send_header("Content-Length", str(len(datos)))
        self.end_headers()
        self.wfile.write(datos)

    def do_GET(self):
        if self.path == "/v1/models":
            self.responder(200, {"data": [{"id": ident}]})
        elif self.path == "/entorno":
            self.responder(200, dict(os.environ))
        else:
            self.responder(404, {})

    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        self.responder(200, {"choices": [{"message": {"content": "."}}]})


# No `HTTPServer`: su resolución inversa del nombre es red saliente y el encierro la deja colgada.
socketserver.TCPServer(("127.0.0.1", puerto), H).serve_forever()
"""

SECRETOS = {"HF_TOKEN": "x", "OPENAI_API_KEY": "x", "ANTHROPIC_API_KEY": "x", "MIRAI_API_KEY": "x", "LOCAL_PATH": "/x"}


def _cargar(nombre: str, archivo: str):
    cargador = importlib.machinery.SourceFileLoader(nombre, str(BIN / archivo))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(nombre, cargador))
    cargador.exec_module(modulo)
    return modulo


def _release(sha: str = SHA, version: str = "0.7.11", **extra) -> dict:
    """La release como la publica GitHub: junto a la CLI van latest.json y la app firmada, que no se instalan."""
    base = f"https://github.com/trymirai/uzu/releases/download/{version}"
    return {
        "draft": False, "prerelease": False, "tag_name": version, "published_at": "2026-12-06T00:00:00Z", "body": "",
        "assets": [
            {"name": n, "size": 26115056, "digest": f"sha256:{sha}", "browser_download_url": f"{base}/{n}"}
            for n in ("latest.json", f"mirai-{version}.app.tar.gz", f"mirai-{version}.app.tar.gz.sig", ASSET)
        ],
        **extra,
    }


def _release_con_latest(version: str = "0.7.11", *, version_feed: str | None = None,
                        url_feed: str | None = None) -> tuple[dict, bytes]:
    base = f"https://github.com/trymirai/uzu/releases/download/{version}"
    feed = json.dumps({"version": version_feed or version, "pub_date": "2026-12-06T22:15:09Z", "platforms": {
        "darwin-aarch64": {"signature": "c2lnbmF0dXJl",
                           "url": url_feed or f"{base}/mirai-{version}.app.tar.gz"}}}, separators=(",", ":")).encode()
    release = _release(version=version)
    next(a for a in release["assets"] if a["name"] == "latest.json")["digest"] = (
        f"sha256:{hashlib.sha256(feed).hexdigest()}")
    return release, feed


class _RespuestaUzu(io.BytesIO):
    """Doble de la respuesta real de `urlopen`: cuerpo, cabeceras y URL final tras la redirección."""

    def __init__(self, cuerpo: bytes = b"", url_final: str = ""):
        super().__init__(cuerpo)
        self.headers = {}
        self._url_final = url_final

    def geturl(self):
        return self._url_final


def _respuesta_release(release: dict, feed: bytes) -> _RespuestaUzu:
    """Respuesta de una consulta de release: el feed de latest.json de cuerpo y la página de la etiqueta de URL final."""
    return _RespuestaUzu(feed, f"https://github.com/trymirai/uzu/releases/tag/{release['tag_name']}")


def _ejecutable(ruta: str, texto: str) -> str:
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "w", encoding="utf-8") as f:
        f.write(texto)
    os.chmod(ruta, 0o755)
    return ruta


class Base(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("esta batería solo se prueba con GESTOR_PRUEBA")
        self.dir = os.path.realpath(tempfile.mkdtemp(prefix="uzu-", dir=os.environ["GESTOR_PRUEBA"]))
        self.addCleanup(shutil.rmtree, self.dir, True)
        volumen = os.path.join(os.environ["GESTOR_PRUEBA"], "volumen")
        os.makedirs(volumen, exist_ok=True)
        self.parchear(rutas, "NVME", volumen)
        self.parchear(rutas, "UZU_ROOT", os.path.join(self.dir, "uzu"))
        self.parchear(rutas, "UZU_HOME", os.path.join(self.dir, "uzu", "home"))
        self.parchear(rutas, "UZU_SERVE", os.path.join(self.dir, "uzu", "servir"))
        for ruta in (motores.INSTALADOS, motores.MALOS, motores.MARCADOR_VETOS):
            with contextlib.suppress(OSError):
                os.unlink(ruta)

    def parchear(self, objeto, nombre, valor):
        parche = parches_motores.parchear(objeto, nombre, valor)
        parche.start()
        self.addCleanup(parche.stop)

    def checkpoint(self, repo: str = "LFM2.5-230M-M", sha: str = "abc") -> str:
        carpeta = os.path.join(self.dir, "hub", f"models--trymirai--{repo}", "snapshots", sha)
        os.makedirs(os.path.join(carpeta, "speculator"))
        for nombre in ("config.json", "model.safetensors", "tokenizer.json", "speculator/config.json"):
            with open(os.path.join(carpeta, nombre), "w", encoding="utf-8") as f:
                f.write("{}")
        return carpeta


class TestFicha(Base):
    def test_registro_catalogo_y_tablas_por_motor(self):
        m = motores.registro()["uzu"]
        self.assertEqual((m["gestion"], m["clase"], m["tipo"], m["licencia"]),
                         ("registro", "runtime_dedicado", "chat", "MIT"))
        self.assertEqual(m["requiere"], {"macos": "27.0", "arquitectura": "arm64"})
        self.assertEqual(m["origen"]["sha256_fijado"], {"0.7.11": SHA})
        self.assertEqual(m["origen"]["equipo"], "C39GZ239GY")
        self.assertTrue(motores.instalable("uzu"))
        ficha = next(f for f in catalogo_motores.listar() if f["id"] == "uzu")
        self.assertEqual((ficha["madurez"], ficha["licencia"], ficha["adaptador"]), ("Experimental", "MIT", True))
        self.assertIn("macOS 27", ficha["requisitos"])
        self.assertEqual(modalidades.ruta_salud("uzu"), "/v1/models")
        self.assertEqual(comparativa_motores._MODALIDAD_MOTOR["uzu"], {"texto"})
        self.assertEqual(perfiles._FAMILIA["uzu"], "uzu")
        self.assertFalse(perfiles._RANGOS["uzu"]["admite_repeticion"])

    def test_el_canal_elige_la_cli_estable_y_no_la_app_ni_una_prerelease(self):
        release, feed = _release_con_latest()
        self.parchear(motores, "_get_json", lambda url: release)
        self.parchear(urllib.request, "urlopen", lambda *a, **k: _respuesta_release(release, feed))
        info = actualizaciones_elemento._fuente_motor("uzu", "estable")
        self.assertEqual((info["version"], info["asset"], info["sha256"]), ("0.7.11", ASSET, SHA))

    def test_latest_json_ofrece_la_cli_de_la_version_anunciada(self):
        release, feed = _release_con_latest("0.7.12")
        self.parchear(motores, "_get_json", lambda url: release)
        self.parchear(urllib.request, "urlopen", lambda *a, **k: _respuesta_release(release, feed))
        info = actualizaciones_elemento._fuente_motor("uzu", "estable")
        self.assertEqual((info["version"], info["asset"], info["sha256"]),
                         ("0.7.12", ASSET, SHA))

    def test_latest_json_no_puede_anunciar_otra_version(self):
        release, feed = _release_con_latest("0.7.11", version_feed="0.7.10")
        self.parchear(motores, "_get_json", lambda url: release)
        self.parchear(urllib.request, "urlopen", lambda *a, **k: _respuesta_release(release, feed))
        with self.assertRaises(motores.SinMotor):
            motores.ultima_version("uzu")

    def test_latest_json_no_puede_desviar_la_app_a_otro_artefacto(self):
        release, feed = _release_con_latest(url_feed="https://example.invalid/mirai.app.tar.gz")
        self.parchear(motores, "_get_json", lambda url: release)
        self.parchear(urllib.request, "urlopen", lambda *a, **k: _respuesta_release(release, feed))
        with self.assertRaises(motores.SinMotor):
            motores.ultima_version("uzu")

    def test_latest_json_no_acepta_una_redireccion_fuera_de_github(self):
        release, feed = _release_con_latest()

        self.parchear(motores, "_get_json", lambda url: release)
        self.parchear(urllib.request, "urlopen",
                       lambda *a, **k: _RespuestaUzu(feed, "https://example.invalid/latest.json"))
        with self.assertRaises(motores.SinMotor):
            motores.ultima_version("uzu")

    def test_latest_json_exige_digest_del_tarball_cli(self):
        release, feed = _release_con_latest()
        next(a for a in release["assets"] if a["name"] == ASSET)["digest"] = None
        self.parchear(motores, "_get_json", lambda url: release)
        self.parchear(urllib.request, "urlopen", lambda *a, **k: _respuesta_release(release, feed))
        with self.assertRaises(motores.SinMotor):
            motores.ultima_version("uzu")

    def test_latest_json_exige_tamano_acotado_del_tarball_cli(self):
        release, feed = _release_con_latest()
        next(a for a in release["assets"] if a["name"] == ASSET)["size"] = 0
        self.parchear(motores, "_get_json", lambda url: release)
        self.parchear(urllib.request, "urlopen", lambda *a, **k: _respuesta_release(release, feed))
        with self.assertRaises(motores.SinMotor):
            motores.ultima_version("uzu")

    def test_latest_json_sin_digest_valido_no_ofrece_actualizacion(self):
        version = "0.7.11"
        base = f"https://github.com/trymirai/uzu/releases/download/{version}"
        feed = json.dumps({"version": version, "platforms": {"darwin-aarch64": {
            "signature": "c2lnbmF0dXJl", "url": f"{base}/mirai-{version}.app.tar.gz"}}}).encode()
        release = _release()
        self.parchear(motores, "_get_json", lambda url: release)
        self.parchear(urllib.request, "urlopen", lambda *a, **k: _respuesta_release(release, feed))
        with self.assertRaises(motores.SinMotor):
            motores.ultima_version("uzu")

    def test_latest_json_no_puede_anunciar_una_pre_release(self):
        release = _release(version="0.7.12-rc1")
        self.parchear(motores, "_get_json", lambda url: release)
        self.parchear(urllib.request, "urlopen", lambda *a, **k:
                       _RespuestaUzu(b"", f"https://github.com/trymirai/uzu/releases/tag/{release['tag_name']}"))
        with self.assertRaises(motores.SinMotor):
            motores.ultima_version("uzu")

    def test_latest_json_no_ofrece_una_version_vetada_por_un_humo_fallido(self):
        release, feed = _release_con_latest()
        util.guardar_json(motores.MALOS, {"uzu": [{"version": "0.7.11", "causa": "version"}]})
        self.parchear(motores, "_get_json", lambda url: release)
        self.parchear(urllib.request, "urlopen", lambda *a, **k: _respuesta_release(release, feed))
        with self.assertRaisesRegex(motores.SinMotor, "vetada"):
            motores.ultima_version("uzu")

    def test_un_documento_de_vetos_ilegible_no_propone_nada(self):
        release, feed = _release_con_latest()
        with open(motores.MALOS, "w", encoding="utf-8") as f:
            f.write('{"uzu": "no-es-un-lista"}')
        self.parchear(motores, "_get_json", lambda url: release)
        self.parchear(urllib.request, "urlopen", lambda *a, **k: _respuesta_release(release, feed))
        with self.assertRaises(motores.VetosIlegibles):
            motores.ultima_version("uzu")

    def test_consultas_de_release_usan_user_agent_generico(self):
        self.parchear(cliente_github, "_gh", lambda: None)
        cuerpo = io.BytesIO(b'{"tag_name":"0.7.11"}')
        cuerpo.headers = {}
        abrir = mock.Mock(return_value=cuerpo)
        self.parchear(urllib.request, "urlopen", abrir)
        motores._get_json("https://api.github.com/repos/trymirai/uzu/releases/latest")
        request = abrir.call_args.args[0]
        self.assertEqual(request.get_header("User-agent"),
                         "Mozilla/5.0 (compatible; RuntimeMetadata/1.0)")

    def test_descargas_de_release_usan_user_agent_generico(self):
        datos = b"payload verificado"
        abrir = mock.Mock(return_value=io.BytesIO(datos))
        self.parchear(urllib.request, "urlopen", abrir)
        destino = os.path.join(self.dir, "paquete.tar.gz")
        motores._descargar("https://github.com/trymirai/uzu/asset.tar.gz", destino,
                           hashlib.sha256(datos).hexdigest(), len(datos))
        request = abrir.call_args.args[0]
        self.assertEqual(request.get_header("User-agent"),
                         "Mozilla/5.0 (compatible; RuntimeDownloader/1.0)")

    def test_hugging_face_marca_el_checkpoint_de_mirai(self):
        info = {"repo": "trymirai/Qwen4-35B-A3B-M", "library_name": "uzu", "pipeline_tag": None, "tags": [],
                "config": {}, "archivos": [{"ruta": "model.safetensors", "tam": 10}]}
        clas = hf.clasificar(info)
        self.assertEqual((clas["formato"], clas["tipo"]), ("mirai", "chat"))

    def test_plantilla_por_familia_y_ninguna_para_lo_desconocido(self):
        casos = {"LFM2.5-1.2B-Instruct-M": "lfm2.5-instruct", "LFM2.5-230M-M": "lfm2.5-thinking",
                 "Qwen3.6-27B-L": "qwen3.5", "Qwen3.8-27B-XS": "qwen3.8", "Qwen4-35B-A3B-M": "qwen4",
                 "Muse-Glimmer-30B-M": "muse-glimmer", "d3-flash-M": None}
        for repo, plantilla in casos.items():
            self.assertEqual(lanzador_uzu.plantilla_de(f"/h/models--trymirai--{repo}/snapshots/a"), plantilla, repo)


class TestInstalacion(Base):
    def setUp(self):
        super().setUp()
        self.base = os.path.join(self.dir, "motor")
        os.makedirs(self.base)
        self.parchear(motores, "carpeta", lambda ident: self.base)
        self.parchear(motores, "en_nvme", lambda ident: False)
        self.parchear(motores, "_versiones_en_uso", lambda base: set())
        self.parchear(motores.platform, "mac_ver", lambda: ("27.0", ("", "", ""), "arm64"))
        self.parchear(motores.platform, "machine", lambda: "arm64")
        self.descargas = []

        def descargar(url, destino, sha256, tam):
            self.descargas.append(sha256)
            Path(destino).write_bytes(b"paquete simulado")

        self.parchear(motores, "_descargar", descargar)
        self.parchear(motores, "_extraer_paquete",
                      lambda archivo, destino: _ejecutable(os.path.join(destino, BINARIO), BINARIO_FALSO))

    def info(self, sha: str = SHA, version: str = "0.7.11") -> dict:
        return {"version": version, "asset": ASSET, "sha256": sha, "tam": 1, "commit": None, "url": URL}

    def test_instala_atomico_y_hasta_la_ayuda_corre_encerrada(self):
        self.parchear(motores, "_exigir_firma", lambda m, ejecutable: None)
        with mock.patch.dict(os.environ, SECRETOS):
            r = motores.instalar("uzu", lambda b: ("ok", "doble"), self.info())
        self.assertEqual(r["ruta"], os.path.join(self.base, "actual", BINARIO))
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), "0.7.11")
        visto = Path(rutas.UZU_HOME, "entorno-visto.txt").read_text(encoding="utf-8")
        self.assertIn(f"CFFIXED_USER_HOME={rutas.UZU_HOME}\n", visto)
        for secreto in SECRETOS:
            self.assertNotIn(f"{secreto}=", visto)

    def test_un_binario_sin_la_firma_del_equipo_no_llega_a_ejecutarse(self):
        with self.assertRaisesRegex(motores.SinMotor, "firma"):
            motores.instalar("uzu", lambda b: self.fail("no se prueba"), self.info())
        self.assertFalse(os.path.exists(os.path.join(rutas.UZU_HOME, "entorno-visto.txt")))
        self.assertEqual([n for n in os.listdir(self.base) if not n.startswith(".")], [])

    def test_otro_digest_para_la_version_fijada_no_descarga(self):
        with self.assertRaisesRegex(motores.SinMotor, "SHA-256"):
            motores.instalar("uzu", lambda b: ("ok", ""), self.info("0" * 64))
        self.assertEqual(self.descargas, [])
        r = instalar_motor.propuesta("uzu", fuente=lambda ident: self.info("0" * 64))
        self.assertEqual(r["estado"], "error")
        self.assertIn("SHA-256", json.dumps(r, ensure_ascii=False))

    def test_macos_anterior_o_intel_no_instalan(self):
        for nombre, valor, texto in (("mac_ver", lambda: ("26.4", ("", "", ""), "arm64"), "macOS 27"),
                                     ("machine", lambda: "x86_64", "Apple Silicon")):
            with mock.patch.object(motores.platform, nombre, valor), \
                    self.assertRaisesRegex(motores.SinMotor, texto):
                motores.instalar("uzu", lambda b: ("ok", ""), self.info())
        self.assertEqual(self.descargas, [])

    def test_actualizar_con_humo_ok_avanza_y_conserva_la_anterior(self):
        self.parchear(motores, "_exigir_firma", lambda m, ejecutable: None)
        motores.instalar("uzu", lambda b: ("ok", "doble"), self.info())
        r = motores.instalar("uzu", lambda b: ("ok", "doble"), self.info(version="0.7.12"), marcar_mala=True)
        self.assertEqual(r["version"], "0.7.12")
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), "0.7.12")
        self.assertEqual(os.readlink(os.path.join(self.base, "anterior")), "0.7.11")
        self.assertEqual(motores.version_verificada("uzu"), "0.7.12")
        self.assertEqual(motores.versiones_malas("uzu"), set())

    def test_una_actualizacion_cuya_prueba_falla_deja_la_anterior_y_veta_la_nueva(self):
        self.parchear(motores, "_exigir_firma", lambda m, ejecutable: None)
        motores.instalar("uzu", lambda b: ("ok", "doble"), self.info())
        with self.assertRaisesRegex(motores.SinMotor, "no pasó"):
            motores.instalar("uzu", lambda b: ("fallo", "no arranca"), self.info(version="0.7.12"),
                             marcar_mala=True)
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), "0.7.11")
        self.assertEqual(motores.versiones_malas("uzu"), {"0.7.12"})
        self.assertFalse(os.path.lexists(os.path.join(self.base, "0.7.12.incoming")))
        self.assertFalse(os.path.lexists(os.path.join(self.base, "0.7.12")))
        # El canal, tras el veto, deja de ofrecer la versión anunciada por latest.json.
        release, feed = _release_con_latest("0.7.12")
        self.parchear(motores, "_get_json", lambda url: release)
        self.parchear(urllib.request, "urlopen", lambda *a, **k: _respuesta_release(release, feed))
        with self.assertRaisesRegex(motores.SinMotor, "vetada"):
            motores.ultima_version("uzu")


class TestComando(Base):
    def spec(self, **extra) -> dict:
        binario = _ejecutable(os.path.join(self.dir, "r", "actual", BINARIO), SERVIDOR_FALSO)
        return {"motor": "uzu", "binario": binario, "ruta": self.checkpoint(), "plantilla": "lfm2.5-thinking", **extra}

    def test_orden_encerrada_en_loopback_y_registro_local_publicado(self):
        spec = self.spec()
        with mock.patch.dict(os.environ, SECRETOS):
            mcode = _cargar("mcode_uzu_cmd", "mcode-servidor")
            gestor = mcode.Gestor.__new__(mcode.Gestor)
            gestor.catalogo = {}
            args = gestor.comando_backend("lfm", spec, 28200)
        self.assertEqual(args[:2], ["/usr/bin/env", "-i"])
        corte = args.index("/usr/bin/sandbox-exec")
        entorno = dict(a.split("=", 1) for a in args[2:corte])
        self.assertEqual(entorno["CFFIXED_USER_HOME"], rutas.UZU_HOME)
        self.assertEqual(entorno["HOME"], rutas.UZU_HOME)
        self.assertEqual(entorno["LOCAL_PATH"], os.path.join(rutas.UZU_SERVE, "lfm"))
        self.assertEqual(set(entorno) & {"HF_TOKEN", "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "MIRAI_API_KEY"}, set())
        for clave in ("TMPDIR", "XDG_CACHE_HOME", "HF_HOME", "HF_HUB_CACHE"):
            self.assertTrue(entorno[clave].startswith(rutas.UZU_HOME), clave)
        self.assertEqual(args[corte + 1:corte + 3], [
            "-p", '(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))'])
        self.assertEqual(args[corte + 3:], [os.path.realpath(spec["binario"]), "server", "--model", "lfm",
                                            "--host", "127.0.0.1", "--port", "28200"])
        publicado = Path(entorno["LOCAL_PATH"], "lfm")
        self.assertFalse(publicado.is_symlink())
        self.assertEqual(os.readlink(publicado / "model.safetensors"), os.path.join(spec["ruta"], "model.safetensors"))
        self.assertFalse((publicado / "speculator").is_symlink())
        self.assertTrue((publicado / "speculator" / "config.json").is_symlink())
        self.assertEqual(json.loads((publicado / "encoding.json").read_text()),
                         [{"name": "lfm2.5-thinking", "type": "hanashi"}])
        self.assertFalse(os.path.exists(os.path.join(spec["ruta"], "encoding.json")), "la instantánea no se toca")

    def test_republicar_retira_lo_viejo_y_no_borra_archivos_ajenos(self):
        primero = self.checkpoint(sha="uno")
        lanzador_uzu.publicar_modelo("lfm", primero, "lfm2.5-thinking")
        segundo = self.checkpoint(sha="dos")
        shutil.rmtree(os.path.join(segundo, "speculator"))
        carpeta = Path(lanzador_uzu.publicar_modelo("lfm", segundo, "qwen4"), "lfm")
        self.assertFalse((carpeta / "speculator").exists())
        self.assertIn("qwen4", (carpeta / "encoding.json").read_text())
        self.assertTrue(os.path.isfile(os.path.join(primero, "model.safetensors")))
        ajeno = carpeta / "notas.txt"
        ajeno.write_text("mío")
        with self.assertRaises(OSError):
            lanzador_uzu.publicar_modelo("lfm", segundo, "qwen4")
        self.assertEqual(ajeno.read_text(), "mío")

    def test_una_carpeta_publicada_sustituida_por_un_enlace_no_vacia_su_destino(self):
        modelo = self.checkpoint()
        for nivel in (("uno",), ("dos", "dos")):
            ajena = Path(tempfile.mkdtemp(prefix="ajena-", dir=self.dir))
            (ajena / "encoding.json").write_text("mío")
            os.symlink(modelo, ajena / "enlace")
            sitio = Path(rutas.UZU_SERVE, *nivel)
            sitio.parent.mkdir(parents=True, exist_ok=True)
            os.symlink(ajena, sitio)
            publicado = Path(lanzador_uzu.publicar_modelo(nivel[0], modelo, "qwen4"), nivel[0])
            self.assertFalse(publicado.is_symlink() or publicado.parent.is_symlink())
            self.assertEqual((ajena / "encoding.json").read_text(), "mío")
            self.assertTrue((ajena / "enlace").is_symlink())

    def test_el_encierro_corta_de_verdad_la_salida_y_deja_loopback(self):
        # 192.0.2.1 es una dirección reservada para documentación: sin el perfil no daría «operación no permitida».
        sonda = ("import socket, sys\n"
                 "for destino in (('127.0.0.1', int(sys.argv[1])), ('192.0.2.1', 9)):\n"
                 "    try:\n"
                 "        socket.create_connection(destino, timeout=2).close(); print('abre')\n"
                 "    except PermissionError:\n"
                 "        print('vetado')\n"
                 "    except OSError:\n"
                 "        print('sin ruta')\n")
        with socket.create_server(("127.0.0.1", 0)) as local:
            orden = lanzador_uzu.encerrado({}, [sys.executable, "-I", "-c", sonda, str(local.getsockname()[1])])
            r = subprocess.run(orden, capture_output=True, text=True, timeout=60)
        self.assertEqual(r.stdout.split(), ["abre", "vetado"], r.stderr)

    def test_entradas_peligrosas_o_incompletas_no_arrancan(self):
        spec = self.spec()
        fuera = self.temporal_fuera_del_sandbox("uzu-fuera-")
        Path(fuera, "config.json").write_text("{}")
        for ident, cambio, puerto in (("../x", {}, 28200), ("lfm", {"ruta": fuera}, 28200),
                                      ("lfm", {"ruta": ""}, 28200), ("lfm", {}, 80),
                                      ("lfm", {"plantilla": "a b", "ruta": self.checkpoint("Otro", "z")}, 28200)):
            if cambio.get("ruta") == fuera and fuera.startswith(os.path.realpath(os.environ["GESTOR_PRUEBA"])):
                continue
            with self.assertRaises(ValueError, msg=(ident, cambio, puerto)):
                lanzador_uzu.comando({**spec, **cambio}, ident, puerto)
        with self.assertRaises(RuntimeError):
            lanzador_uzu.comando({**spec, "binario": os.path.join(self.dir, "no-esta")}, "lfm", 28200)

    def temporal_fuera_del_sandbox(self, prefijo: str) -> str:
        base = os.environ.get("BRIDA_TMP", "")
        if not base or not os.path.isabs(base) or not os.path.isdir(base):
            raise RuntimeError("BRIDA_TMP debe ser un directorio absoluto existente para las pruebas")
        base_real = os.path.realpath(base)
        fuera = os.path.realpath(tempfile.mkdtemp(prefix=prefijo, dir=base_real))
        if os.path.commonpath((base_real, fuera)) != base_real or os.path.commonpath(
                (os.path.realpath(self.dir), fuera)) == os.path.realpath(self.dir):
            shutil.rmtree(fuera, ignore_errors=True)
            raise RuntimeError("el temporal debe quedar bajo BRIDA_TMP y fuera del sandbox del caso")
        self.addCleanup(shutil.rmtree, fuera, True)
        return fuera

    def test_guardia_impide_temporal_sin_brida_tmp(self):
        with mock.patch.dict(os.environ, {"BRIDA_TMP": ""}):
            with self.assertRaisesRegex(RuntimeError, "BRIDA_TMP"):
                self.temporal_fuera_del_sandbox("uzu-guardia-")

    def test_la_entrada_manda_sobre_la_version_activa_para_poder_volver_a_la_anterior(self):
        spec = self.spec()
        anterior = _ejecutable(os.path.join(self.dir, "r", "anterior", BINARIO), SERVIDOR_FALSO)
        with parches_motores.parchear(motores, "binario_activo", lambda ident: spec["binario"]):
            args = lanzador_uzu.comando({**spec, "binario": anterior}, "lfm", 28200)
        self.assertIn(anterior, args)

    def test_el_gestor_arranca_sondea_v1_models_y_para(self):
        mcode = _cargar("mcode_uzu_e2e", "mcode-servidor")
        spec = self.spec()
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            puerto = s.getsockname()[1]
        gestor = mcode.Gestor.__new__(mcode.Gestor)
        gestor.catalogo = {"lfm": spec}
        gestor.puerto_activo, gestor.backend_pid, gestor.backend_externo, gestor.backend_modelo = puerto, None, False, "lfm"
        self.addCleanup(entorno.sustituir_en_modulos(mcode, "LOG_BACKEND", os.path.join(self.dir, "backend.log")).close)
        self.addCleanup(entorno.sustituir_en_modulos(mcode, "PUERTO_BACKEND", puerto).close)
        self.addCleanup(entorno.sustituir_en_modulos(mcode, "MAX_ESPERA_CARGA", 20).close)
        try:
            ok, motivo = gestor._arrancar("lfm", spec)
            self.assertTrue(ok, f"{motivo}\n{Path(mcode.LOG_BACKEND).read_text(encoding='utf-8')[-1500:]}")
            self.assertTrue(gestor.salud_backend())
            self.assertFalse(gestor.salud_backend(ruta="/health"))
            with urllib.request.urlopen(f"http://127.0.0.1:{puerto}/entorno", timeout=5) as r:
                self.assertEqual(json.load(r)["CFFIXED_USER_HOME"], rutas.UZU_HOME)
            pid = gestor.backend_pid
        finally:
            gestor.parar_backend()
        with self.assertRaises(OSError):
            urllib.request.urlopen(f"http://127.0.0.1:{puerto}/v1/models", timeout=2)
        self.assertIsNotNone(pid)

    def test_la_guardia_ve_un_uzu_vivo_aunque_haya_argumentos_ajenos_no_utf8(self):
        mcode = _cargar("mcode_uzu_vivo", "mcode-servidor")
        codigo = os.path.join(self.dir, "dormir.c")
        Path(codigo).write_text("#include <unistd.h>\nint main(void){sleep(30);return 0;}\n")
        binario = os.path.join(self.dir, BINARIO)
        subprocess.run(["/usr/bin/cc", "-o", binario, codigo], check=True)
        vivos = [subprocess.Popen([binario, "server"]), subprocess.Popen([binario, "list-models", b"\xe1 suelto"])]
        try:
            with mock.patch.dict(os.environ, {"LANG": "es_ES.UTF-8", "LC_ALL": "es_ES.UTF-8"}):
                visto = mcode.pids_uzu()
            self.assertIn(str(vivos[0].pid), visto)
            self.assertNotIn(str(vivos[1].pid), visto)
        finally:
            for p in vivos:
                p.kill()
                p.wait()

    def test_la_guardia_y_el_vigilante_reconocen_un_servidor_de_uzu(self):
        from types import SimpleNamespace

        mcode = _cargar("mcode_uzu_pids", "mcode-servidor")
        # Estado de la tabla de procesos: cada pid vivo con su ejecutable y su línea de órdenes.
        # El doble responde desde ese estado, como haría la tabla real; un pid que no está no tiene salida.
        procesos = {"11": (BINARIO, f"/r/{BINARIO} list-models"),
                    "22": (BINARIO, f"/r/{BINARIO} server --model lfm")}

        def falso(cmd, **kw):
            if cmd[:2] == ["ps", "-axo"]:
                # `ps -axo pid=,command=` (tabla_procesos): la tabla completa, en bytes.
                tabla = "\n".join(f"{pid} {linea}" for pid, (_, linea) in procesos.items())
                return SimpleNamespace(stdout=tabla.encode())
            if cmd[0] == "/bin/ps":
                # `/bin/ps -o <columna>= -p <pid>`: una columna de un proceso; un pid muerto sale sin stdout.
                pid = cmd[-1]
                if pid not in procesos:
                    return SimpleNamespace(stdout=b"")
                comm, linea = procesos[pid]
                return SimpleNamespace(stdout=(comm if cmd[2] == "comm=" else linea).encode())
            raise AssertionError(f"orden de tabla no esperada: {cmd}")

        with mock.patch.object(mcode.subprocess, "run", falso):
            self.assertEqual(mcode.pids_uzu(), ["22"])
        control = _cargar("control_uzu", "modelos-control")
        self.assertTrue(control.PATRON_SERVIDOR.search(procesos["22"][1]))
        self.assertFalse(control.PATRON_SERVIDOR.search(procesos["11"][1]))


class TestHumoYAlta(Base):
    def binario(self) -> str:
        return _ejecutable(os.path.join(self.dir, "motor", "0.7.11.incoming", BINARIO), BINARIO_FALSO)

    def test_humo_sin_modelos_basta_la_version(self):
        binario = self.binario()
        with mock.patch.object(comparativa_motores, "catalogo", dict):
            self.assertEqual(humo_motores.probar("uzu", binario)[0], "ok")
            otra = _ejecutable(os.path.join(self.dir, "motor", "0.7.12.incoming", BINARIO), BINARIO_FALSO)
            self.assertEqual(humo_motores.probar("uzu", otra)[0], "fallo")

    def test_con_un_modelo_suyo_la_version_nueva_tiene_que_cargarlo(self):
        catalogo = {"qwen": {"motor": "llamacpp", "motores": {"llamacpp": {}, "uzu": {"motor": "uzu", "ruta": "/m"}}}}
        vistas = []

        def probar_spec(spec, ident, **kw):
            vistas.append((ident, spec["motor"], spec["binario_forzado"], kw["con_cargados"]))
            return "fallo", "toolchain incompatible", None

        binario = self.binario()
        with mock.patch.object(comparativa_motores, "catalogo", lambda: catalogo), \
                mock.patch.object(sys.modules["motores_prueba"], "probar_spec", probar_spec):
            self.assertEqual(humo_motores.probar("uzu", binario), ("fallo", "toolchain incompatible"))
        self.assertEqual(vistas, [("qwen", "uzu", binario, False)])

    def alta(self, existentes: dict, estado: str = "ok", repo: str = "trymirai/Qwen4-35B-A3B-M"):
        util.guardar_json(rutas.OVERRIDES, existentes)
        self.addCleanup(lambda: os.path.exists(rutas.OVERRIDES) and os.unlink(rutas.OVERRIDES))
        programadas = []
        self.parchear(rutas, "exigir_nvme", lambda *a, **k: None)
        self.parchear(alta.hardware, "perfil", lambda *a, **k: {})
        self.parchear(alta, "comunes", lambda *a, **k: {"contexto": 32768, "pesos_gib": 20.0})
        self.parchear(alta, "publicar", lambda: None)
        self.parchear(alta, "quitar_pendiente", lambda ident: None)
        self.parchear(motores, "candidatos", lambda formato, tipo: [("uzu", {}, True)])
        self.parchear(motores, "binario", lambda ident: "/r/actual/" + BINARIO)
        self.parchear(sys.modules["motores_prueba"], "probar_spec", lambda *a, **k: (estado, "doble", 99.0))
        self.parchear(comparativa_motores, "programar", lambda ident, motivo: programadas.append(ident))
        r = alta.dar_de_alta(repo, "a" * 40, self.checkpoint("Qwen4-35B-A3B-M"), "mirai", {},
                             False, {"licencia": "apache-2.0"})
        return r, util.leer_json(rutas.OVERRIDES, {}), programadas

    def test_checkpoint_de_un_modelo_que_ya_esta_compite_sin_cambiar_el_motor(self):
        previa = {"motores": {"llamacpp": {"motor": "llamacpp", "pesos": "/g"}}, "motor_elegido": "llamacpp",
                  "contexto": 65536}
        r, over, programadas = self.alta({"qwen4-35b-a3b": previa})
        self.assertEqual((r["estado"], r["ident"]), ("ok", "qwen4-35b-a3b"))
        entrada = over["qwen4-35b-a3b"]
        self.assertEqual((entrada["motor_elegido"], entrada["contexto"]), ("llamacpp", 65536))
        self.assertEqual(entrada["motores"]["llamacpp"], previa["motores"]["llamacpp"])
        self.assertEqual((entrada["motores"]["uzu"]["plantilla"], entrada["motores"]["uzu"]["pesos_gib"]),
                         ("qwen4", 20.0))
        self.assertEqual(programadas, ["qwen4-35b-a3b"])
        self.assertEqual(list(over), ["qwen4-35b-a3b"])

    def test_si_uzu_falla_el_modelo_existente_queda_igual(self):
        previa = {"motores": {"llamacpp": {"motor": "llamacpp"}}, "motor_elegido": "llamacpp"}
        r, over, programadas = self.alta({"qwen4-35b-a3b": previa}, estado="fallo")
        self.assertEqual(r["estado"], "fallo")
        self.assertEqual((over, programadas), ({"qwen4-35b-a3b": previa}, []))

    def test_un_repositorio_de_terceros_con_el_mismo_nombre_no_se_suma(self):
        previa = {"motores": {"llamacpp": {}}, "motor_elegido": "llamacpp"}
        r, over, programadas = self.alta({"qwen4-35b-a3b": previa}, repo="alguien/Qwen4-35B-A3B-M")
        self.assertNotEqual(r["ident"], "qwen4-35b-a3b")
        self.assertEqual((over["qwen4-35b-a3b"], programadas), (previa, []))

    def test_un_nombre_parecido_no_se_mezcla(self):
        previa = {"motores": {"llamacpp": {}}, "motor_elegido": "llamacpp"}
        r, over, programadas = self.alta({"qwen4-35b-a3b-coder": previa})
        self.assertNotEqual(r["ident"], "qwen4-35b-a3b-coder")
        self.assertEqual(over["qwen4-35b-a3b-coder"], previa)
        self.assertEqual(over[r["ident"]]["motor_elegido"], "uzu")
        self.assertEqual(programadas, [])


@unittest.skipUnless(os.environ.get("BRIDA_UZU_HUMO") == "1", "humo real: BRIDA_UZU_HUMO=1 (descarga la CLI, 26 MB)")
class TestHumoRealDeLaCli(Base):
    def test_release_fijada_firmada_responde_version_sin_salir_del_sandbox(self):
        m = motores.registro()["uzu"]
        paquete = os.path.join(self.dir, ASSET)
        try:
            motores._descargar(URL, paquete, SHA, 26115056)
        except urllib.error.URLError as e:
            self.skipTest(f"sin red: {e}")
        motores._extraer_paquete(paquete, self.dir)
        binario = os.path.join(self.dir, BINARIO)
        os.chmod(binario, 0o755)
        motores._exigir_firma(m, binario)
        r = subprocess.run(lanzador_uzu.encerrado(lanzador_uzu.entorno_servidor(), [binario, "--version"]),
                           capture_output=True, text=True, timeout=120)
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "cli 0.7.11"), r.stderr)


if __name__ == "__main__":
    unittest.main()
