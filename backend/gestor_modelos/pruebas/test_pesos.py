"""Pines, aceptación, allowlist y reversión de descargas sin residuos.

Tres fallos que esta prueba cubre por la vía real:

1. **Archivos no LFS.** El Hub no da `sha256` de los no LFS; `_preparar_pesos_motor` solo debe contrastarlo con el Hub
   cuando el Hub lo aporta (LFS) y comprobar el SHA-256 del catálogo sobre el archivo bajado. El `info_modelo` simulado
   devuelve `None` en los no LFS, como el Hub de verdad.
2. **DINOv3 con aceptación.** El catálogo marca `requiere_aceptacion`; sin token (o con un token sin acceso) no se
   planifica el componente y el plan lo marca «requiere aceptación» con su URL.
3. **Allowlist real.** La descarga de una lista cerrada valida el host de cada salto contra `hf.host_peso_permitido`;
   una redirección a un host ajeno aborta la descarga (negativo sobre el camino real de red, con servidor local).
4. **Reversión atómica del intento.** Si falla cualquier archivo, se retiran todos los blobs, enlaces y parciales
   creados durante esa operación y se conservan los artefactos que ya existían.

El catálogo se prueba contra `motores.registro()` tras aplicar el diff sobre una copia (ver `_registro_con_diff`).
"""

from __future__ import annotations

import hashlib
import http.server
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.parse
from pathlib import Path
from unittest import mock

from gestor_modelos import descargas, hf, motores, rangos, rutas
from gestor_modelos.pruebas import _parches_motores as parches_motores

RAIZ = Path(__file__).resolve().parents[2]
LIVE = RAIZ / "gestor_modelos" / "motores.json"
# El diff del catálogo vive junto a `backend/`, nunca dentro del paquete.
DIFF = RAIZ.parent / "motores.json.diff"

DINOV3 = "facebook/dinov3-vith16plus-pretrain-lvd1689m"
WHISPER = "openai/whisper-small"


def _sha(datos: bytes) -> str:
    return hashlib.sha256(datos).hexdigest()


def _oid(datos: bytes) -> str:
    """SHA-1 del blob git, la referencia que el Hub da de los archivos pequeños no LFS."""
    return hashlib.sha1(f"blob {len(datos)}\0".encode("ascii") + datos).hexdigest()


def _aplicar_diff(destino: Path) -> Path:
    """Devuelve el catálogo final: aplica el diff sobre una copia si aún no está; si ya lo está, usa el catálogo
    tal cual."""
    (destino / "backend" / "gestor_modelos").mkdir(parents=True, exist_ok=True)
    copia = destino / "backend" / "gestor_modelos" / "motores.json"
    shutil.copyfile(LIVE, copia)
    if DIFF.exists():
        r = subprocess.run(["patch", "-s", "-p1", "-i", str(DIFF)], cwd=destino, capture_output=True, text=True)
        if r.returncode != 0:
            shutil.copyfile(LIVE, copia)   # ya aplicado: el catálogo es el estado
                                           # final
    return copia


class Servidor:
    """Servidor HTTP local: `respuestas(ruta, peticiones)` devuelve (codigo, cabeceras, cuerpo). Guarda lo pedido."""

    def __init__(self, respuestas):
        self.peticiones: list[str] = []
        self.respuestas = respuestas
        servidor = self

        class Manejador(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_GET(self):
                servidor.peticiones.append(self.path)
                codigo, extra, cuerpo = servidor.respuestas(self.path.split("?", 1)[0])
                self.send_response(codigo)
                for k, v in extra.items():
                    self.send_header(k, v)
                if not any(k.lower() == "content-length" for k in extra):
                    self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                try:
                    self.wfile.write(cuerpo)
                except OSError:
                    pass

        self.http = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Manejador)
        self.puerto = self.http.server_address[1]
        threading.Thread(target=self.http.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()

    def url(self, ruta: str) -> str:
        return f"http://127.0.0.1:{self.puerto}{ruta}"

    def cerrar(self):
        self.http.shutdown()
        self.http.server_close()


class ServidorRangos:
    """Servidor HTTP local que sirve archivos por rango (206 + Content-Range), como el Hub y su CDN.

    `corromper` ({ruta: índice}) altera un byte del archivo servido: reproduce la corrupción en tránsito que la
    descarga debe detectar sobre el temporal antes de publicarlo."""

    def __init__(self, archivos: dict[str, bytes], corromper: dict[str, int] | None = None):
        self.archivos = dict(archivos)
        self.corromper = dict(corromper or {})
        self.peticiones: list[str] = []
        servidor = self

        class Manejador(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_GET(self):
                ruta = urllib.parse.unquote(self.path.split("?", 1)[0])
                servidor.peticiones.append(ruta)
                marca = "/resolve/"
                if marca not in ruta:
                    self.send_error(404)
                    return
                archivo = ruta.split(marca, 1)[1].split("/", 1)[1]
                datos = bytearray(servidor.archivos.get(archivo, b""))
                if not datos:
                    self.send_error(404)
                    return
                if archivo in servidor.corromper:
                    indice = servidor.corromper[archivo]
                    datos[indice] ^= 0xFF
                rango = re.fullmatch(r"bytes=(\d+)-(\d+)", self.headers.get("Range") or "")
                if rango:
                    inicio, fin = int(rango.group(1)), int(rango.group(2))
                    fin = min(fin, len(datos) - 1)
                    trozo = bytes(datos[inicio:fin + 1])
                    self.send_response(206)
                    self.send_header("Content-Range", f"bytes {inicio}-{fin}/{len(datos)}")
                else:
                    trozo = bytes(datos)
                    self.send_response(200)
                self.send_header("Content-Length", str(len(trozo)))
                self.end_headers()
                try:
                    self.wfile.write(trozo)
                except OSError:
                    pass

        self.http = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Manejador)
        self.puerto = self.http.server_address[1]
        threading.Thread(target=self.http.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()

    def url(self) -> str:
        return f"http://127.0.0.1:{self.puerto}"

    def cerrar(self):
        self.http.shutdown()
        self.http.server_close()


class A37U3bR2(unittest.TestCase):
    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.dir = Path(tempfile.mkdtemp(prefix="a37u3b-r2-", dir=rutas.NVME_PRUEBAS))
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.catalogo = _aplicar_diff(self.dir)
        with open(self.catalogo, encoding="utf-8") as f:
            self.datos = json.load(f)

    # — catálogo —
    def _bloque(self, repo: str) -> dict:
        for e in self.datos.values():
            if isinstance(e, dict):
                for b in e.get("pesos") or []:
                    if b.get("repo") == repo:
                        return b
        self.fail(f"no está {repo}")

    def test_pines_y_hashes_del_catalogo(self):
        for repo in ("speridlabs/idol", DINOV3, "black-forest-labs/FLUX.2-klein-4B", "higurashi-ai/Haru-4B",
                     WHISPER, "nvidia/bigvgan_v2_22khz_80band_256x", "Plachta/Seed-VC", "funasr/campplus",
                     "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF", "prism-ml/Ternary-Bonsai-2.5-27B-GGUF"):
            b = self._bloque(repo)
            self.assertRegex(b["commit"], r"^[0-9a-f]{40}$", repo)
            for a in b["archivos"]:
                refs = [r for r in (a.get("sha256"), a.get("git_oid")) if r]
                self.assertEqual(len(refs), 1, f"{repo}/{a['ruta']}: exactamente una referencia")
                if a.get("sha256"):
                    self.assertRegex(a["sha256"], r"^[0-9a-f]{64}$", f"{repo}/{a['ruta']}")
                else:
                    self.assertRegex(a["git_oid"], r"^[0-9a-f]{40}$", f"{repo}/{a['ruta']}")
                self.assertGreater(a.get("bytes", 0), 0, f"{repo}/{a['ruta']}")
                self.assertNotIn("requerido", a)
        dinov3 = self._bloque(DINOV3)
        self.assertNotIn("excluido", dinov3)
        self.assertNotIn("estado", dinov3)
        self.assertEqual(dinov3["requiere_aceptacion"]["url"],
                         f"https://huggingface.co/{DINOV3}")
        self.assertEqual(dinov3["requiere_aceptacion"]["licencia"], "dinov3-license")
        self.assertRegex(dinov3["archivos"][-1]["sha256"], r"^[0-9a-f]{64}$")   # model.safetensors
        # Los dos no LFS del repo con aceptación llevan su oid git real de la revisión fijada (API pública).
        oids = {a["ruta"]: a["git_oid"] for a in dinov3["archivos"] if a.get("git_oid")}
        self.assertEqual(oids, {"config.json": "136174e19cf92f5af441d1b42b4534a81e831b97",
                                "preprocessor_config.json": "0126173c1ab7b75bbd9102e37de8a56ffe0a012b"})

    def test_sin_allowlist_en_el_catalogo_y_pin_unico(self):
        self.assertNotIn("_allowlist_pesos", self.datos)
        self.assertEqual(hf.HOSTS_PESOS, ("huggingface.co", "www.huggingface.co", "*.hf.co"))
        for servicio, campo in (("egemma", "revision"), ("laya-mlx", "revision"),
                                ("mlx-vlm-embed", "revision_oficial")):
            self.assertRegex(self.datos[servicio]["modelo"][campo], r"^[0-9a-f]{40}$", servicio)
        self.assertEqual(self.datos["egemma"]["licencia"], "Apache-2.0")
        drafter = next(m for m in self.datos["nanoattention"]["modelos_conocidos"] if m["repo"] == "incoai/Inkling-2-Mini-DFlash2")
        self.assertEqual(drafter["revision"], "4f9088ea66c21f2b99ed657d1941c306b03e84d2")
        self.assertEqual({a["ruta"] for a in drafter["archivos"]},
                         {"model.safetensors", "config.json", "sglang_inkling_dflash2.py"})
        for a in drafter["archivos"]:
            self.assertRegex(a["sha256"], r"^[0-9a-f]{64}$")
            self.assertGreater(a["bytes"], 0)

    # — preparación de pesos: mock realista (None en no LFS) —
    def test_hub_realista_no_lfs_sin_hash_se_acepta(self):
        """El Hub no da sha256 de los no LFS: informar `None` no debe rechazar el archivo."""
        bloque = self._bloque(WHISPER)
        with parches_motores.parchear(motores, "REGISTRO", str(self.catalogo)):
            def info(repo, revision, token=None):
                self.assertEqual(revision, bloque["commit"])
                archivos = []
                for a in bloque["archivos"]:
                    es_lfs = a["ruta"] == "model.safetensors"
                    archivos.append({"ruta": a["ruta"], "tam": a["bytes"],
                                     "sha256": a["sha256"] if es_lfs else None})
                return {"repo": repo, "sha": revision, "licencia": "apache-2.0", "gated": False, "archivos": archivos}
            with mock.patch.object(hf, "info_modelo", side_effect=info):
                plan = descargas._preparar_pesos_motor({"origen": "hf", "repo": WHISPER, "para_motor": "seed-vc"}, None)
        self.assertEqual(plan["sha"], bloque["commit"])
        self.assertEqual(plan["bytes"], sum(a["bytes"] for a in bloque["archivos"]))
        verificar = plan["plan"]["verificar_local"]
        self.assertEqual(set(verificar), {a["ruta"] for a in bloque["archivos"]})   # todos, LFS y no LFS
        self.assertEqual(verificar["config.json"], self._bloque(WHISPER)["archivos"][1]["sha256"])
        # La relectura posterior del catálogo solo cubre los no LFS (los LFS ya los cubren el Hub y la descarga).
        self.assertEqual(set(plan["plan"]["verificar_sin_hash_hub"]),
                         {a["ruta"] for a in bloque["archivos"] if a["ruta"] != "model.safetensors"})

    def test_bytes_del_catalogo_distinto_del_hub_se_rechaza(self):
        bloque = self._bloque(WHISPER)
        with parches_motores.parchear(motores, "REGISTRO", str(self.catalogo)):
            archivos = [{"ruta": a["ruta"], "tam": a["bytes"] + (7 if a["ruta"] == "config.json" else 0),
                         "sha256": a["sha256"] if a["ruta"] == "model.safetensors" else None}
                        for a in bloque["archivos"]]
            with mock.patch.object(hf, "info_modelo", return_value={"repo": WHISPER, "sha": bloque["commit"],
                                                                    "archivos": archivos}):
                with self.assertRaisesRegex(ValueError, "tamaño"):
                    descargas._preparar_pesos_motor({"origen": "hf", "repo": WHISPER, "para_motor": "seed-vc"}, None)

    def test_sha_del_hub_distinto_en_lfs_se_rechaza(self):
        bloque = self._bloque(WHISPER)
        with parches_motores.parchear(motores, "REGISTRO", str(self.catalogo)):
            archivos = [{"ruta": a["ruta"], "tam": a["bytes"],
                         "sha256": ("0" * 64 if a["ruta"] == "model.safetensors" else None)} for a in bloque["archivos"]]
            with mock.patch.object(hf, "info_modelo", return_value={"repo": WHISPER, "sha": bloque["commit"],
                                                                    "archivos": archivos}):
                with self.assertRaisesRegex(ValueError, "sha256"):
                    descargas._preparar_pesos_motor({"origen": "hf", "repo": WHISPER, "para_motor": "seed-vc"}, None)

    def test_archivo_sin_referencia_se_rechaza(self):
        """Nada sin referencia se descarga: ni sha256 ni git_oid es un fallo de la lista cerrada."""
        datos = json.loads(json.dumps(self.datos))
        bloque = next(b for e in datos.values() if isinstance(e, dict)
                      for b in e.get("pesos") or [] if b.get("repo") == WHISPER)
        next(a for a in bloque["archivos"] if a["ruta"] == "config.json").pop("sha256", None)
        path = self.dir / "sin-referencia.json"
        path.write_text(json.dumps(datos), encoding="utf-8")
        archivos = [{"ruta": a["ruta"], "tam": a["bytes"], "sha256": a.get("sha256")}
                    for a in bloque["archivos"]]
        with parches_motores.parchear(motores, "REGISTRO", str(path)), \
                mock.patch.object(hf, "info_modelo", return_value={"repo": WHISPER, "sha": bloque["commit"],
                                                                  "archivos": archivos}):
            with self.assertRaisesRegex(ValueError, "referencia"):
                descargas._preparar_pesos_motor({"origen": "hf", "repo": WHISPER, "para_motor": "seed-vc"}, None)

    def test_dinov3_oid_del_hub_distinto_se_rechaza(self):
        """El oid autenticado de paths-info debe ser el del catálogo; si no, no se descarga nada."""
        bloque = self._bloque(DINOV3)
        archivos = [{"ruta": a["ruta"], "tam": a["bytes"], "sha256": a.get("sha256")}
                    for a in bloque["archivos"]]
        oids = [{"ruta": a["ruta"], "tam": a["bytes"], "oid": "0" * 40}
                for a in bloque["archivos"] if a.get("git_oid")]
        with parches_motores.parchear(motores, "REGISTRO", str(self.catalogo)), \
                mock.patch.object(descargas, "_aceptacion_pendiente", return_value=None), \
                mock.patch.object(hf, "info_modelo", return_value={"repo": DINOV3, "sha": bloque["commit"],
                                                                  "archivos": archivos}), \
                mock.patch.object(hf, "paths_info", return_value=oids):
            with self.assertRaisesRegex(ValueError, "oid del Hub"):
                descargas._preparar_pesos_motor({"origen": "hf", "repo": DINOV3, "para_motor": "idol-sdk"},
                                                "hf_" + "x" * 30)

    # — DINOv3: sin aceptación no se planifica ni descarga —
    def test_dinov3_sin_token_pide_aceptacion_sin_red(self):
        with parches_motores.parchear(motores, "REGISTRO", str(self.catalogo)), \
                mock.patch.object(hf, "info_modelo") as info, \
                mock.patch.object(hf, "abrir") as abrir:
            with self.assertRaisesRegex(ValueError, "requiere aceptar la licencia"):
                descargas._preparar_pesos_motor({"origen": "hf", "repo": DINOV3, "para_motor": "idol-sdk"}, None)
            info.assert_not_called()
            abrir.assert_not_called()

    def test_dinov3_token_sin_acceso_sigue_pendiente(self):
        with parches_motores.parchear(motores, "REGISTRO", str(self.catalogo)), \
                mock.patch.object(hf, "abrir", side_effect=hf.AccesoDenegado("sin acceso", 401)), \
                mock.patch.object(hf, "info_modelo") as info:
            with self.assertRaisesRegex(ValueError, "requiere aceptar la licencia"):
                descargas._preparar_pesos_motor({"origen": "hf", "repo": DINOV3, "para_motor": "idol-sdk"}, "hf_" + "x" * 30)
            info.assert_not_called()

    # — allowlist real sobre el camino de descarga —
    def test_redireccion_a_host_ajeno_aborta_la_descarga(self):
        """El camino real de descarga (`rangos.descargar_archivo` con `solo_hosts_pesos`) falla si el Hub redirige a
        un host ajeno, y **no llega a pedir** el destino: el `localhost` del salto no está en la allowlist aunque el
        servidor sí lo sirva."""
        base: list[str] = []

        def respuestas(ruta):
            if ruta == "/destino":
                return 200, {}, b"no deberia pedirse"
            # `localhost` resuelve al mismo servidor, pero no es el host que autorizó el doble: si la allowlist no
            # cortara el salto, la descarga seguiría y pediría `/destino`.
            return 302, {"Location": base[0].replace("127.0.0.1", "localhost") + "/destino"}, b""

        srv = Servidor(respuestas)
        self.addCleanup(srv.cerrar)
        base.append(srv.url(""))
        cache = self.dir / "cache-descarga"
        with mock.patch.object(hf, "HOST", srv.url("")):
            with self.assertRaises(hf.ErrorRemoto):
                rangos.descargar_archivo("org/repo", "a" * 40, "pesos.bin", "0" * 64, 4, str(cache),
                                         solo_hosts_pesos=True)
        self.assertTrue(srv.peticiones)
        self.assertNotIn("/destino", srv.peticiones)

    def test_allowlist_por_host(self):
        for host in ("huggingface.co", "us.aws.cdn.hf.co", "cdn-lfs-us-1.hf.co", "cas-bridge.xethub.hf.co"):
            self.assertTrue(hf.host_peso_permitido(host), host)
        for host in ("evil.example.com", "cdn-lfs.hf.co.evil.com", "huggingface.co.evil.com", "hf.co.evil.com"):
            self.assertFalse(hf.host_peso_permitido(host), host)

    # — verificación local del catálogo tras la descarga —
    def test_verificar_catalogo_detecta_no_lfs_distinto(self):
        cache = self.dir / "cache"
        repo, sha = "org/repo", "a" * 40
        snap = cache / ("models--" + repo.replace("/", "--")) / "snapshots" / sha
        snap.mkdir(parents=True)
        (snap / "config.json").write_bytes(b"contenido distinto")
        plan = {"repo": repo, "sha": sha,
                "plan": {"verificar_local": {"config.json": "0" * 64}, "verificar_sin_hash_hub": ["config.json"]}}
        with mock.patch.object(rutas, "HF_HUB", str(cache)):
            malos = descargas._verificar_catalogo(plan)
        self.assertTrue(malos and "config.json" in malos[0])


class DINOV3ExtremoAExtremo(unittest.TestCase):
    """Con acceso confirmado, la lista exacta de DINOv3 se construye y se descarga contra un servidor HTTP
    local; un byte alterado en cualquiera de los tres archivos da `ErrorIntegridad` y no deja restos."""

    CONTENIDO = {
        "config.json": b'{"model_type": "dinov3", "hidden_size": 1024}\n',
        "preprocessor_config.json": b'{"crop_size": 224, "image_mean": [0.485, 0.456, 0.406]}\n',
        "model.safetensors": b"safetensors sintetico de DINOv3 para la prueba de integridad\n",
    }

    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.dir = Path(tempfile.mkdtemp(prefix="a37u3b-e2e-", dir=rutas.NVME_PRUEBAS))
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.catalogo = _aplicar_diff(self.dir)
        with open(self.catalogo, encoding="utf-8") as f:
            self.datos = json.load(f)
        self.bloque = self._bloque_sintetico()
        path = self.dir / "motores-sintetico.json"
        path.write_text(json.dumps(self.datos), encoding="utf-8")
        self.registro = str(path)

    def _bloque_sintetico(self) -> dict:
        bloque = None
        for e in self.datos.values():
            if not isinstance(e, dict):
                continue
            for b in e.get("pesos") or []:
                if b.get("repo") == DINOV3:
                    bloque = b
        self.assertIsNotNone(bloque)
        for a in bloque["archivos"]:
            datos = self.CONTENIDO[a["ruta"]]
            a.pop("sha256", None)
            a.pop("git_oid", None)
            a["bytes"] = len(datos)
            if a["ruta"].lower().endswith(".safetensors"):
                a["sha256"] = _sha(datos)
            else:
                a["git_oid"] = _oid(datos)
        return bloque

    def _plan(self) -> dict:
        archivos = [{"ruta": a["ruta"], "tam": a["bytes"], "sha256": a.get("sha256")}
                    for a in self.bloque["archivos"]]
        oids = [{"ruta": a["ruta"], "tam": a["bytes"], "oid": a["git_oid"]}
                for a in self.bloque["archivos"] if a.get("git_oid")]
        with parches_motores.parchear(motores, "REGISTRO", self.registro), \
                mock.patch.object(descargas, "_aceptacion_pendiente", return_value=None), \
                mock.patch.object(hf, "info_modelo", return_value={"repo": DINOV3, "sha": self.bloque["commit"],
                                                                  "licencia": "dinov3-license", "gated": "manual",
                                                                  "archivos": archivos}), \
                mock.patch.object(hf, "paths_info", return_value=oids):
            return descargas._preparar_pesos_motor(
                {"origen": "hf", "repo": DINOV3, "para_motor": "idol-sdk"}, "hf_" + "x" * 30)

    def _descargar(self, srv, cache: Path, plan: dict) -> str:
        with mock.patch.object(hf, "HOST", srv.url()), \
                mock.patch.object(hf, "_python_hf", return_value=sys.executable), \
                mock.patch.object(rutas, "exigir_nvme", return_value=None):
            return hf.descargar(DINOV3, plan["sha"], [], "hf_" + "x" * 30, str(cache),
                                exactos=descargas._archivos_exactos(plan), archivos=plan["archivos_info"])

    def test_lista_exacta_se_construye_y_descarga_con_acceso_confirmado(self):
        plan = self._plan()
        self.assertEqual(set(plan["plan"]["verificar_oid"]),
                         {"config.json", "preprocessor_config.json"})
        self.assertEqual(set(plan["plan"]["verificar_local"]), {"model.safetensors"})
        srv = ServidorRangos(self.CONTENIDO)
        self.addCleanup(srv.cerrar)
        cache = self.dir / "cache-e2e"
        self._descargar(srv, cache, plan)
        instantanea = cache / ("models--" + DINOV3.replace("/", "--")) / "snapshots" / plan["sha"]
        for ruta, datos in self.CONTENIDO.items():
            self.assertEqual((instantanea / ruta).read_bytes(), datos, ruta)
        self.assertEqual(len(list((cache / ("models--" + DINOV3.replace("/", "--")) / "blobs").iterdir())), 3)
        with mock.patch.object(rutas, "HF_HUB", str(cache)):
            self.assertEqual(descargas._verificar_catalogo(plan), [])

    def test_un_byte_alterado_en_cualquiera_da_integridad_y_cero_restos(self):
        plan = self._plan()
        exactos = {a["ruta"]: a for a in descargas._archivos_exactos(plan)}
        for ruta in self.CONTENIDO:
            with self.subTest(ruta=ruta):
                srv = ServidorRangos(self.CONTENIDO, corromper={ruta: len(self.CONTENIDO[ruta]) // 2})
                self.addCleanup(srv.cerrar)
                cache = self.dir / ("cache-corrupta-" + ruta.replace(".", "-"))
                with self.assertRaises(hf.ErrorIntegridad):
                    self._descargar(srv, cache, plan)
                carpeta = cache / ("models--" + DINOV3.replace("/", "--"))
                for nombre, archivo in exactos.items():
                    ref = archivo.get("sha256") or archivo["git_oid"]
                    blob = carpeta / "blobs" / ref
                    enlace = carpeta / "snapshots" / plan["sha"] / nombre
                    self.assertFalse(os.path.lexists(blob), f"blob de {nombre}")
                    self.assertFalse(os.path.lexists(enlace), f"enlace de {nombre}")
                    self.assertFalse(os.path.lexists(Path(str(blob) + ".parcial")), f"parcial de {nombre}")
                    self.assertFalse(os.path.lexists(Path(str(blob) + ".parcial.json")), f"estado parcial de {nombre}")
                self.assertEqual(list(cache.rglob("*.parcial*")), [], "temporales del archivo corrupto")
                self.assertFalse(cache.exists(), "la operación nueva no debe dejar ni la caché vacía")

    def test_reversion_conserva_blob_y_enlace_anteriores(self):
        plan = self._plan()
        exactos = {a["ruta"]: a for a in descargas._archivos_exactos(plan)}
        cache = self.dir / "cache-con-restos-previos"
        carpeta = cache / ("models--" + DINOV3.replace("/", "--"))
        primero = exactos["config.json"]
        referencia = primero.get("sha256") or primero["git_oid"]
        blob_previo = carpeta / "blobs" / referencia
        enlace_previo = carpeta / "snapshots" / plan["sha"] / "config.json"
        blob_previo.parent.mkdir(parents=True)
        blob_previo.write_bytes(self.CONTENIDO["config.json"])
        enlace_previo.parent.mkdir(parents=True)
        os.symlink(os.path.relpath(blob_previo, enlace_previo.parent), enlace_previo)

        servidor = ServidorRangos(self.CONTENIDO, corromper={"model.safetensors": 1})
        self.addCleanup(servidor.cerrar)
        with self.assertRaises(hf.ErrorIntegridad):
            self._descargar(servidor, cache, plan)

        self.assertEqual(blob_previo.read_bytes(), self.CONTENIDO["config.json"])
        self.assertTrue(enlace_previo.is_symlink())
        self.assertEqual(os.path.realpath(enlace_previo), os.path.realpath(blob_previo))
        for ruta, archivo in exactos.items():
            if ruta == "config.json":
                continue
            referencia = archivo.get("sha256") or archivo["git_oid"]
            self.assertFalse(os.path.lexists(carpeta / "blobs" / referencia), f"blob nuevo de {ruta}")
            self.assertFalse(os.path.lexists(carpeta / "snapshots" / plan["sha"] / ruta), f"enlace nuevo de {ruta}")
        self.assertEqual(list(cache.rglob("*.parcial*")), [])


class AutopilotoAceptacion(unittest.TestCase):
    """El autopiloto no planifica el componente con licencia pendiente y lo marca con su URL."""

    def setUp(self):
        from gestor_modelos import autopiloto
        self.ap = autopiloto
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.dir = Path(tempfile.mkdtemp(prefix="a37u3b-ap-", dir=rutas.NVME_PRUEBAS))
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.catalogo = _aplicar_diff(self.dir)

    def test_componente_con_aceptacion_bloquea_sin_descargar(self):
        with parches_motores.parchear(motores, "REGISTRO", str(self.catalogo)), \
                mock.patch.object(rutas, "HF_HUB", str(self.dir / "cache")), \
                parches_motores.parchear(motores, "instalado", return_value=False), \
                parches_motores.parchear(motores, "nvme_montado", return_value=True):
            g = {"elementos": [], "dependencias": [], "bloqueos": []}
            self.ap._grafo_motor("idol-sdk", g)
        dinov3 = next(e for e in g["elementos"] if e["id"].startswith(f"componente:{DINOV3}"))
        self.assertNotIn("entrada_b2", dinov3)
        self.assertIn("requiere_aceptacion", dinov3)
        codigos = [b["codigo"] for b in g["bloqueos"]]
        self.assertIn("requiere_aceptacion_licencia", codigos)
        self.assertNotIn(f"componente:{DINOV3}", [p.get("elemento") for p in self.ap._pasos(g)])

    def _datos(self) -> dict:
        return {"version_contrato": 1, "objetivo": {"tipo": "motor", "id": "idol-sdk"}, "accion": "preparar"}

    def test_grafo_con_acceso_confirmado_planifica_el_componente(self):
        with parches_motores.parchear(motores, "REGISTRO", str(self.catalogo)), \
                mock.patch.object(rutas, "HF_HUB", str(self.dir / "cache")), \
                parches_motores.parchear(motores, "instalado", return_value=False), \
                parches_motores.parchear(motores, "nvme_montado", return_value=True):
            g = {"elementos": [], "dependencias": [], "bloqueos": []}
            self.ap._grafo_motor("idol-sdk", g, acceso_confirmado={DINOV3})
        dinov3 = next(e for e in g["elementos"] if e["id"].startswith(f"componente:{DINOV3}"))
        self.assertIn("entrada_b2", dinov3)
        self.assertNotIn("requiere_aceptacion", dinov3)
        self.assertNotIn("requiere_aceptacion_licencia", [b["codigo"] for b in g["bloqueos"]])

    def test_plan_con_acceso_confirmado_conserva_precondiciones_de_volumen_y_espacio(self):
        grafo = {"elementos": [], "dependencias": [], "bloqueos": []}
        casos = (
            ({"codigo": "volumen", "cumple": False, "detalle": "volumen no disponible"},
             {"codigo": "espacio", "cumple": True, "detalle": "espacio disponible"}, "volumen_no_montado"),
            ({"codigo": "volumen", "cumple": True, "detalle": "volumen disponible"},
             {"codigo": "espacio", "cumple": False, "detalle": "espacio insuficiente"}, "sin_espacio"),
        )
        for volumen, espacio, codigo_bloqueo in casos:
            with self.subTest(codigo=codigo_bloqueo), \
                    mock.patch.object(self.ap, "grafo", return_value=grafo) as construir, \
                    mock.patch.object(self.ap, "_bytes_y_precondiciones",
                                      return_value=({"descarga": 0}, [volumen, espacio])), \
                    mock.patch.object(self.ap, "_pasos", return_value=[]), \
                    mock.patch.object(self.ap, "_canonico", return_value={}), \
                    parches_motores.parchear(self.ap.motores, "nvme_montado", return_value=False), \
                    mock.patch.object(self.ap.util, "guardar_json"):
                resultado = self.ap.plan(self._datos(), acceso_confirmado={DINOV3})
            construir.assert_called_once_with(self.ap.objetivo_de(self._datos()), b2=None, b9=None,
                                              acceso_confirmado={DINOV3})
            self.assertEqual(resultado["estado"], "bloqueado")
            self.assertIn(codigo_bloqueo, [b["codigo"] for b in resultado["bloqueos"]])

    def test_reintentar_sin_acceso_sigue_bloqueado(self):
        pendiente = {"url": f"https://huggingface.co/{DINOV3}", "licencia": "dinov3-license"}
        with parches_motores.parchear(motores, "REGISTRO", str(self.catalogo)), \
                mock.patch("gestor_modelos.credenciales.leer", return_value="hf_" + "x" * 30):
            sal = self.ap.reintentar(self._datos(), acceso=lambda bloque, token: pendiente)
        self.assertEqual(sal["estado"], "bloqueado")
        self.assertEqual(sal["bloqueos"][0]["codigo"], "requiere_aceptacion_licencia")
        self.assertEqual(sal["bloqueos"][0]["url"], pendiente["url"])
        self.assertIsNone(sal["plan_id"])

    def test_reintentar_con_acceso_planifica(self):
        with parches_motores.parchear(motores, "REGISTRO", str(self.catalogo)), \
                mock.patch("gestor_modelos.credenciales.leer", return_value="hf_" + "x" * 30), \
                mock.patch.object(self.ap, "plan", return_value={"estado": "listo"}) as planificar:
            sal = self.ap.reintentar(self._datos(), acceso=lambda bloque, token: None)
        self.assertEqual(sal["estado"], "listo")
        self.assertEqual(planificar.call_args.kwargs.get("acceso_confirmado"), {DINOV3})

    def test_comando_reintentar_por_la_via_existente(self):
        from gestor_modelos import app_api
        with mock.patch.object(self.ap, "reintentar", return_value={"estado": "bloqueado", "marca": "reintento"}) as r:
            sal = app_api.despachar(["autopiloto", "reintentar", "--json-stdin"],
                                    stdin=io.StringIO(json.dumps(self._datos())))
        self.assertEqual(sal["marca"], "reintento")
        self.assertEqual(r.call_args.args[0]["objetivo"]["id"], "idol-sdk")


if __name__ == "__main__":
    unittest.main()
