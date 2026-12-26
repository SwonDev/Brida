"""Pruebas de Mistral Multimodal Embed (1,24B, Apache 2.0) vía MLX-VLM 0.8.5 y mcode-servidor.

Cubre:
1. Metadatos fijados (mlx-vlm 0.8.5, PR #2859, Apache 2.0, repositorios y SHA-256 de BF16 y 4 bits).
2. Adaptador loopback (`adaptador_mistral_embed.py`) con binario simulado real, /health, /v1/models,
   /v1/embeddings, /embed (texto, imagen, vídeo y fotograma), rechazo de Host no loopback y cierre SIGTERM sin huérfanos.
3. Despacho desde `modalidades.comando_mistral_embed` y `mcode-servidor` (`motor == "mlx-vlm-embed"`).
4. Selección BF16/4 bits por RAM libre y aplazamiento bajo 16 GiB o presión de memoria.
5. Índice único (`artefactos_busqueda.py`): imágenes, clips de vídeo, prompts y Documentos sin duplicar índices; búsqueda
   por texto, imagen, fotograma y «parecidos a este»; cambio de modelo sin mezclar vectores.
6. Convivencia en `documentos.py`, exposición en `estado_sistema.py` y benchmark multimodal en `probar_modelo.py`.
"""
from __future__ import annotations

import hashlib
import http.client
import json
import math
import os
import signal
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import types
import time
import unittest
import urllib.request
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock
from gestor_modelos.pruebas import _parches_motores as parches_motores

AISLADO = os.environ.get("GESTOR_TEST_INTERNO") == "1" or bool(os.environ.get("GESTOR_PRUEBA"))


def _png_minimo(rgb=(200, 40, 40), lado=8) -> bytes:
    r, g, b = rgb
    raw = (b"\x00" + bytes([r, g, b]) * lado) * lado

    def _chunk(tipo: bytes, datos: bytes) -> bytes:
        crc = zlib.crc32(tipo + datos) & 0xFFFFFFFF
        return struct.pack(">I", len(datos)) + tipo + datos + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", lado, lado, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + _chunk(b"IHDR", ihdr) + _chunk(b"IDAT", zlib.compress(raw)) + _chunk(b"IEND", b"")


def _puerto_libre() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def _vec_desde_texto(clave: str, dim: int = 1024) -> list[float]:
    """Vector determinista normalizado por palabras clave compartidas para probar ranking semántico."""
    v = [0.0] * dim
    tokens = [t.strip(".,:;!?()[]{}\"'").lower() for t in str(clave).replace("/", " ").replace("_", " ").replace("-", " ").split()]
    if not tokens:
        tokens = ["vacio"]
    for tok in tokens:
        if len(tok) < 2:
            continue
        h = int.from_bytes(hashlib.sha256(tok.encode("utf-8")).digest()[:4], "big")
        v[h % dim] += 1.0
    norma = math.sqrt(sum(x * x for x in v)) or 1.0
    return [x / norma for x in v]


class _ServidorEmbedFalso:
    """Servidor HTTP loopback simulado para Mistral (1024-d) o EmbeddingGemma (256-d)."""

    def __init__(self, dim: int = 1024, modelo: str = "mistral-multimodal-embed-1b", pausa_s: float = 0.0):
        self.dim = dim
        self.modelo = modelo
        self.pausa_s = pausa_s
        self.llamadas: list[dict] = []
        self.peticiones = self.llamadas
        self.primera_peticion = threading.Event()
        self._srv = None
        self._hilo = None
        self.url = ""

    def __enter__(self):
        padre = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, fmt, *a):
                return

            def do_GET(self):
                if self.path == "/health":
                    cuerpo = json.dumps({"status": "ok", "model": padre.modelo, "dimension": padre.dim}).encode()
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(cuerpo)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(cuerpo)
                    return
                self.send_response(404)
                self.end_headers()

            def do_POST(self):
                n = int(self.headers.get("Content-Length") or 0)
                datos = json.loads(self.rfile.read(n).decode("utf-8"))
                padre.llamadas.append({"path": self.path, "body": datos})
                padre.primera_peticion.set()
                if padre.pausa_s > 0:
                    time.sleep(padre.pausa_s)
                if self.path == "/embed":
                    entradas = datos.get("inputs") or []
                    vecs = [padre._vector_entrada(e) for e in entradas]
                    resp = {"embeddings": vecs, "dimension": padre.dim, "model": padre.modelo}
                elif self.path == "/v1/embeddings":
                    raw = datos.get("input")
                    entradas = raw if isinstance(raw, list) else [raw]
                    vecs = [padre._vector_entrada(e) for e in entradas]
                    resp = {
                        "object": "list",
                        "data": [{"object": "embedding", "index": i, "embedding": v} for i, v in enumerate(vecs)],
                        "model": padre.modelo,
                        "usage": {"prompt_tokens": len(entradas) * 4, "total_tokens": len(entradas) * 4},
                    }
                else:
                    self.send_response(404)
                    self.end_headers()
                    return
                cuerpo = json.dumps(resp).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)

        self._srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
        puerto = self._srv.server_address[1]
        self.url = f"http://127.0.0.1:{puerto}"
        self._hilo = threading.Thread(target=self._srv.serve_forever, daemon=True)
        self._hilo.start()
        return self

    def _vector_entrada(self, e) -> list[float]:
        if isinstance(e, str):
            return _vec_desde_texto(e, self.dim)
        if isinstance(e, dict):
            if "text" in e:
                return _vec_desde_texto(e["text"], self.dim)
            if "image" in e:
                return _vec_desde_texto(os.path.basename(str(e["image"])), self.dim)
            if "video" in e:
                v = e["video"]
                ruta = v.get("src") if isinstance(v, dict) else str(v)
                return _vec_desde_texto(os.path.basename(str(ruta)), self.dim)
            if "frame" in e:
                f = e["frame"]
                ruta = f.get("video") or f.get("ruta") or ""
                return _vec_desde_texto(os.path.basename(str(ruta)), self.dim)
        return _vec_desde_texto(str(e), self.dim)

    def __exit__(self, *a):
        if self._srv:
            self._srv.shutdown()
            self._srv.server_close()


class TestEMB01MetadatosYRam(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import adaptador_mistral_embed, modalidades, motores
        self.ad = adaptador_mistral_embed
        self.mod = modalidades
        self.mot = motores

    def test_metadatos_fijados_y_licencia_apache(self):
        meta = self.ad.metadatos_fijados()
        self.assertEqual(meta["licencia"], "apache-2.0")
        self.assertEqual(meta["dimension"], 1024)
        self.assertEqual(meta["repo_oficial"], "mistralai/Mistral-Multimodal-Embed-1B")
        self.assertEqual(meta["runtime"]["paquete"], "mlx-vlm")
        self.assertEqual(meta["runtime"]["version"], "0.8.5")
        self.assertEqual(meta["runtime"]["pr"], 2859)
        self.assertEqual(len(meta["runtime"]["merge_commit"]), 40)
        self.assertEqual(
            meta["runtime"]["wheel_sha256"],
            "7c5220d0d69191fca2c1d26713307002fd1a5cf24d32e740a404ed2dc56010e8",
        )
        self.assertEqual(
            meta["runtime"]["sdist_sha256"],
            "5754d4d75dbfc608fd2836d211d75db039cd506481f7f1000baf038d7126cb29",
        )
        motores = self.mot.registro()
        self.assertEqual(motores["mlx-vlm-embed"]["origen"]["version_minima"], meta["runtime"]["version"])
        self.assertEqual(motores["mlx-vlm-embed"]["origen"]["wheel_sha256"], meta["runtime"]["wheel_sha256"])
        for v in ("bf16", "4bit"):
            self.assertEqual(meta["variantes"][v]["licencia"], "apache-2.0")
            self.assertEqual(len(meta["variantes"][v]["revision"]), 40)
            self.assertEqual(len(meta["variantes"][v]["sha256_safetensors"]), 64)

    def test_ejecutor_usa_api_mlx_vlm_085_con_modelo_falso(self):
        llamadas_load = []

        class Matriz(list):
            def sum(self):
                return sum(sum(fila) for fila in self)

            def tolist(self):
                return list(self)

        class Tokenizador:
            model_max_length = 8

            def __call__(self, textos, **_opciones):
                self.textos = textos
                return {
                    "input_ids": Matriz([[11, 12]]),
                    "attention_mask": Matriz([[1, 1]]),
                }

        class ModeloFalso:
            config = types.SimpleNamespace(embed_dim=3)

            def __call__(self, **entradas):
                self.entradas = entradas
                return types.SimpleNamespace(text_embeds=Matriz([[3.0, 4.0, 0.0]]))

        class ProcesadorFalso:
            def __init__(self):
                self.tokenizer = Tokenizador()

        modelo = ModeloFalso()
        procesador = ProcesadorFalso()

        def cargar(modelo_path, **opciones):
            llamadas_load.append((modelo_path, opciones))
            return modelo, procesador

        mx_falso = types.ModuleType("mlx.core")
        mx_falso.array = lambda datos: datos
        mx_falso.eval = lambda _datos: None
        mx_falso.clear_cache = lambda: None
        mlx_falso = types.ModuleType("mlx")
        mlx_falso.__path__ = []
        mlx_falso.core = mx_falso
        vlm_falso = types.ModuleType("mlx_vlm")
        vlm_falso.__version__ = "0.8.5"
        vlm_falso.load = cargar

        with mock.patch.dict(sys.modules, {
            "mlx": mlx_falso,
            "mlx.core": mx_falso,
            "mlx_vlm": vlm_falso,
        }):
            motor = self.ad._MotorMistralEmbed(
                "modelo-falso-sin-pesos", "mistral-falso", "4bit"
            )
            vectores, tokens = motor.embeber(["texto de prueba"])

        self.assertEqual(llamadas_load, [
            ("modelo-falso-sin-pesos", {"trust_remote_code": False})
        ])
        self.assertEqual(motor.version_mlx_vlm, "0.8.5")
        self.assertEqual(vectores, [[0.6, 0.8, 0.0]])
        self.assertEqual(tokens, 2)
        self.assertEqual(procesador.tokenizer.textos, ["texto de prueba"])
        self.assertEqual(set(modelo.entradas), {"input_ids", "attention_mask"})

    def test_encuentra_el_modelo_en_la_cache_elegida(self):
        from gestor_modelos import adaptador_mistral_embed as ad, rutas
        spec = ad.VARIANTES["4bit"]
        with tempfile.TemporaryDirectory() as hub:
            snapshot = os.path.join(hub, "models--" + spec["repo"].replace("/", "--"), "snapshots", spec["revision"])
            os.makedirs(snapshot)
            open(os.path.join(snapshot, "model.safetensors"), "wb").close()
            with mock.patch.object(rutas, "HF_HUB", hub):
                self.assertEqual(ad.snapshot_local("4bit"), snapshot)

    def test_seleccion_bf16_4bit_y_suelo_ram(self):
        v, mot_bf = self.ad.elegir_variante(disponible_gib=32.0, presion=1)
        self.assertEqual(v, "bf16")
        self.assertNotIn("bf16", mot_bf.lower())
        v, mot_4b = self.ad.elegir_variante(disponible_gib=20.0, presion=1)
        self.assertEqual(v, "4bit")
        self.assertNotIn("4bit", mot_4b.lower())
        v, motivo = self.ad.elegir_variante(disponible_gib=12.0, presion=1)
        self.assertIsNone(v)
        self.assertIn("poca memoria libre", motivo.lower())
        self.assertNotIn("suelo", motivo.lower())
        v, motivo = self.ad.elegir_variante(disponible_gib=40.0, presion=2)
        self.assertIsNone(v)
        self.assertIn("en pausa", motivo.lower())
        self.assertNotIn("nivel 2", motivo.lower())

    def test_entorno_aisla_uv_cache_dir_y_caches_en_el_almacenamiento(self):
        from gestor_modelos import rutas
        sandbox = tempfile.mkdtemp(prefix="emb01-env-", dir=rutas.PRUEBA or rutas.NVME_PRUEBAS)
        try:
            env = self.ad.entorno_mistral_embed(sandbox, rutas_mod=rutas)
            for clave in ("HOME", "TMPDIR", "XDG_CACHE_HOME", "UV_CACHE_DIR", "PIP_CACHE_DIR", "TORCH_HOME", "HF_HOME"):
                self.assertIn(clave, env)
                self.assertTrue(env[clave].startswith(os.path.realpath(sandbox)), f"{clave}={env[clave]}")
                self.assertFalse(env[clave].startswith(os.path.expanduser("~/.cache")), f"{clave} apunta a ~/.cache")
        finally:
            import shutil
            shutil.rmtree(sandbox, ignore_errors=True)

    def test_comando_modalidades_y_registro_motores(self):
        from gestor_modelos import rutas

        base_temporal = rutas.PRUEBA or rutas.NVME_PRUEBAS
        cache = os.path.join(base_temporal, "simulados", "AI", "m")
        cmd = self.mod.comando_mistral_embed("/bin/sim", cache, 8829, variante="4bit")
        self.assertIn("adaptador_mistral_embed.py", cmd[1])
        self.assertIn("--puerto", cmd)
        self.assertIn("8829", cmd)
        self.assertIn("--variante", cmd)
        self.assertIn("4bit", cmd)
        reg = self.mot.registro()
        self.assertIn("mlx-vlm-embed", reg)
        self.assertEqual(reg["mlx-vlm-embed"]["licencia"], "apache-2.0")
        self.assertEqual(reg["mlx-vlm-embed"]["modelo"]["dimension"], 1024)
        self.assertEqual(self.mot.PREFERENCIA["embeddings"], ["egemma"])


@unittest.skipUnless(AISLADO, "requiere GESTOR_PRUEBA (se ejecuta completo en suite_pruebas.py)")
class TestEMB01AdaptadorYUnifiedIndex(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import adaptador_mistral_embed, artefactos_busqueda, documentos, estado_sistema, probar_modelo, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.ad = adaptador_mistral_embed
        self.ab = artefactos_busqueda
        self.doc = documentos
        self.es = estado_sistema
        self.pm = probar_modelo
        self.rutas = rutas
        # Limpiar estado de artefactos y documentos dentro del sandbox
        self._limpiar_estado()
        self.addCleanup(self._limpiar_estado)

    def _limpiar_estado(self):
        import shutil
        for sub in ("artefactos-busqueda", "documentos"):
            d = self.rutas.estado(sub)
            if os.path.isdir(d):
                shutil.rmtree(d)

    def test_el_servicio_arranca_al_usarlo_se_reconoce_y_se_apaga_solo(self):
        from gestor_modelos import embeddings_servicio as servicio, motores
        sandbox = tempfile.mkdtemp(prefix="emb01-reposo-", dir=self.rutas.PRUEBA)
        binario, modelo, _ = self._motor_simulado(sandbox)
        puerto = self.ad._puerto_libre(20_000 + os.getpid() % 10_000)
        lanzados = []

        def lanzar(orden):
            lanzados.append(servicio._lanzar(orden))
            return lanzados[-1]
        with mock.patch.multiple(servicio, PUERTO=puerto, REPOSO_S=3, instalado=lambda: True, _carpeta=lambda: modelo), \
                parches_motores.parchear(motores, "binario", lambda *a, **k: binario):
            url = servicio.asegurar(lanzar=lanzar)
            self.assertEqual(servicio.asegurar(lanzar=lanzar), url)
        [proceso] = lanzados
        self.addCleanup(lambda: proceso.poll() is None and proceso.kill())
        self.assertEqual(proceso.wait(timeout=60), 0)

    def _motor_simulado(self, sandbox):
        """El programa que carga los pesos, de mentira: responde como el real sin leerlos."""
        modelo_dir = os.path.join(sandbox, "pesos")
        os.makedirs(modelo_dir, exist_ok=True)
        bin_sim = os.path.join(sandbox, "mlx-vlm-embed-sim")
        pid_hijo_file = os.path.join(sandbox, "hijo.pid")
        script = f"""#!{sys.executable}
import argparse, json, os, signal, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

p = argparse.ArgumentParser()
p.add_argument("--host", default="127.0.0.1")
p.add_argument("--puerto", type=int, required=True)
p.add_argument("--modelo", required=True)
p.add_argument("--id", required=True)
p.add_argument("--variante", required=True)
p.add_argument("--raices", default="")
a = p.parse_args()
with open({pid_hijo_file!r}, "w") as f:
    f.write(str(os.getpid()))

class H(BaseHTTPRequestHandler):
    def log_message(self, *args): return
    def _j(self, code, obj):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)
    def do_GET(self):
        if self.path == "/health":
            return self._j(200, {{"status": "ok", "model": "interno", "dimension": 1024, "quant": a.variante}})
        return self._j(404, {{"error": "no"}})
    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        d = json.loads(self.rfile.read(n).decode())
        if self.path == "/embed":
            ins = d.get("inputs") or []
            vecs = [[1.0] + [0.0]*1023 for _ in ins]
            return self._j(200, {{"embeddings": vecs, "dimension": 1024, "model": "interno"}})
        if self.path == "/v1/embeddings":
            raw = d.get("input")
            ins = raw if isinstance(raw, list) else [raw]
            return self._j(200, {{"object": "list", "data": [{{"object": "embedding", "index": i, "embedding": [1.0] + [0.0]*1023}} for i in range(len(ins))], "model": "interno", "usage": {{"prompt_tokens": 2, "total_tokens": 2}}}})
        return self._j(404, {{"error": "no"}})

srv = HTTPServer((a.host, a.puerto), H)
signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
srv.serve_forever()
"""
        with open(bin_sim, "w", encoding="utf-8") as f:
            f.write(script)
        os.chmod(bin_sim, 0o755)
        return bin_sim, modelo_dir, pid_hijo_file

    def test_adaptador_con_binario_simulado_loopback_y_sigterm(self):
        """Adaptador en loopback con binario simulado, /health, /v1/models, /v1/embeddings, /embed y SIGTERM."""
        sandbox = tempfile.mkdtemp(prefix="emb01-sim-", dir=self.rutas.PRUEBA)
        bin_sim, modelo_dir, pid_hijo_file = self._motor_simulado(sandbox)

        puerto = _puerto_libre()
        interno = _puerto_libre()
        adaptador_path = os.path.realpath(self.ad.__file__)
        proc = subprocess.Popen(
            [sys.executable, adaptador_path,
             "--puerto", str(puerto), "--interno", str(interno),
             "--binario", bin_sim, "--id", "mistral-multimodal-embed-1b",
             "--modelo", modelo_dir, "--variante", "4bit", "--sandbox", sandbox],
            env={**os.environ, "GESTOR_PRUEBA": self.rutas.PRUEBA},
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        try:
            # Esperar /health
            salud = None
            for _ in range(60):
                try:
                    with urllib.request.urlopen(f"http://127.0.0.1:{puerto}/health", timeout=1) as r:
                        salud = json.load(r)
                        break
                except Exception:
                    time.sleep(0.1)
            self.assertIsNotNone(salud, f"adaptador no arrancó: {proc.poll()}")
            self.assertEqual(salud["status"], "ok")
            self.assertEqual(salud["model"], "mistral-multimodal-embed-1b")
            self.assertEqual(salud["dimension"], 1024)
            self.assertEqual(salud["quant"], "4bit")
            self.assertEqual(salud["license"], "apache-2.0")

            # /v1/models devuelve nuestro ID de catálogo
            with urllib.request.urlopen(f"http://127.0.0.1:{puerto}/v1/models", timeout=2) as r:
                mods = json.load(r)
            self.assertEqual(mods["data"][0]["id"], "mistral-multimodal-embed-1b")

            # /v1/embeddings reescribe model al ID del catálogo
            req = urllib.request.Request(
                f"http://127.0.0.1:{puerto}/v1/embeddings",
                data=json.dumps({"model": "mistral-multimodal-embed-1b", "input": "zorro en la nieve"}).encode(),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=2) as r:
                out_v1 = json.load(r)
            self.assertEqual(out_v1["model"], "mistral-multimodal-embed-1b")
            self.assertEqual(len(out_v1["data"][0]["embedding"]), 1024)

            # /embed acepta texto, imagen, vídeo y fotograma
            req2 = urllib.request.Request(
                f"http://127.0.0.1:{puerto}/embed",
                data=json.dumps({"inputs": [
                    "texto",
                    {"image": "/tmp/a.png"},
                    {"video": "/tmp/b.mp4"},
                    {"frame": {"video": "/tmp/b.mp4", "timestamp_s": 1.2}},
                ]}).encode(),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req2, timeout=2) as r:
                out_e = json.load(r)
            self.assertEqual(len(out_e["embeddings"]), 4)
            self.assertEqual(len(out_e["embeddings"][0]), 1024)

            # Host externo rechazado con 403
            conn = http.client.HTTPConnection("127.0.0.1", puerto, timeout=2)
            conn.request("GET", "/health", headers={"Host": "evil.example:80"})
            resp_evil = conn.getresponse()
            resp_evil.read()
            conn.close()
            self.assertEqual(resp_evil.status, 403)
        finally:
            proc.terminate()
            # Tope amplio: el adaptador para a su hijo (5 s + 2 s) y bajo carga extrema puede tardar más de 8 s en
            # salir; la prueba no debe convertir esa espera en un fallo.
            try:
                proc.wait(timeout=30)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=10)
            if proc.stdout:
                proc.stdout.close()
            if proc.stderr:
                proc.stderr.close()

        # El proceso hijo tampoco debe quedar vivo
        with open(pid_hijo_file) as f:
            pid_hijo = int(f.read().strip())
        time.sleep(0.2)
        with self.assertRaises(ProcessLookupError):
            os.kill(pid_hijo, 0)

    def test_indice_unico_imagenes_clips_prompts_documentos_y_fotograma(self):
        """Un solo índice para Galería, clips, prompts y Documentos; texto, imagen, fotograma y parecidos."""
        gen = self.rutas.GENERACIONES
        # 1) Imagen de faro en tormenta + imagen parecida de faro + imagen distinta de bosque
        c1 = os.path.join(gen, "imagen", "2026-12-02", "aaaa1111")
        c2 = os.path.join(gen, "imagen", "2026-12-02", "aaaa2222")
        c3 = os.path.join(gen, "imagen", "2026-12-02", "aaaa3333")
        cv = os.path.join(gen, "video", "2026-12-02", "bbbb1111")
        for d in (c1, c2, c3, cv):
            os.makedirs(d, exist_ok=True)
        img_faro = os.path.join(c1, "faro_tormenta_mar.png")
        img_faro2 = os.path.join(c2, "faro_costa_mar.png")
        img_bosque = os.path.join(c3, "bosque_pino_niebla.png")
        vid_faro = os.path.join(cv, "faro_olas_video.mp4")
        for p in (img_faro, img_faro2, img_bosque):
            with open(p, "wb") as f:
                f.write(_png_minimo())
        with open(vid_faro, "wb") as f:
            f.write(b"\x00\x00\x00\x18ftypmp42" + b"\x00" * 64)
        with open(os.path.join(c1, "receta.json"), "w", encoding="utf-8") as f:
            json.dump({"estado": "completado", "prompt": "faro iluminado en acantilado durante tormenta",
                       "modelo": {"id": "flux-2"}, "salidas": [{"ruta": img_faro}]}, f)
        with open(os.path.join(c2, "receta.json"), "w", encoding="utf-8") as f:
            json.dump({"estado": "completado", "prompt": "faro costero con olas del mar",
                       "modelo": {"id": "flux-2"}, "salidas": [{"ruta": img_faro2}]}, f)
        with open(os.path.join(c3, "receta.json"), "w", encoding="utf-8") as f:
            json.dump({"estado": "completado", "prompt": "sendero silencioso entre pinos con niebla",
                       "modelo": {"id": "flux-2"}, "salidas": [{"ruta": img_bosque}]}, f)
        with open(os.path.join(cv, "receta.json"), "w", encoding="utf-8") as f:
            json.dump({"estado": "completado", "prompt": "clip de olas rompiendo contra el faro",
                       "duracion_s": 4.0, "salidas": [{"ruta": vid_faro}]}, f)

        # 2) Colección de Documentos reutilizada en el índice único
        docs_dir = os.path.join(self.rutas.PRUEBA, "mis-docs")
        os.makedirs(docs_dir, exist_ok=True)
        doc_path = os.path.join(docs_dir, "guia_faros.md")
        with open(doc_path, "w", encoding="utf-8") as f:
            f.write("# Guía de faros marítimos\n\nManual técnico sobre lentes Fresnel y señales de tormenta.\n")

        with _ServidorEmbedFalso(dim=1024, modelo="mistral-multimodal-embed-1b") as srv:
            # Crear colección de documentos con Mistral
            with mock.patch.dict(os.environ, {"GESTOR_MISTRAL_EMBED_URL": srv.url}):
                res_doc = self.doc.crear(
                    {"nombre": "Manuales", "rutas": [docs_dir], "modelo_embed": "mistral-multimodal-embed-1b"},
                    ejecutar=lambda cid, prog: self.doc._reindexar_documentos(cid, progreso=prog, servicio=srv.url),
                )
                self.assertEqual(res_doc["estado"], "ok", res_doc)

                # Indexar el índice único con Mistral (32 GiB -> bf16)
                out_idx = self.ab.indexar(
                    {"modelo_embed": "mistral-multimodal-embed-1b"},
                    ejecutar=lambda prog: self.ab._reindexar_artefactos(
                        progreso=prog, servicio=srv.url,
                        modelo_embed="mistral-multimodal-embed-1b",
                        disponible_gib=32.0, presion=1,
                    ),
                )
                self.assertEqual(out_idx["estado"], "ok", out_idx)
                self.assertEqual(out_idx["modelo_embed"], "mistral-multimodal-embed-1b")
                self.assertEqual(out_idx["dimension"], 1024)
                self.assertEqual(out_idx["cuantizacion_embed"], "bf16")
                # 3 imágenes + 1 vídeo + 1 documento = 5 entradas en el MISMO índice único
                self.assertEqual(out_idx["indexados"], 5)

                # Estado expone el modelo, dimensión y modelos disponibles
                est = self.ab.estado()
                self.assertEqual(est["modelo_embed"], "mistral-multimodal-embed-1b")
                self.assertEqual(est["dimension"], 1024)
                self.assertEqual(est["cuantizacion_embed"], "bf16")
                self.assertEqual(len(est["modelos_disponibles"]), 2)

                # Consulta por texto: devuelve imágenes, vídeo y documento de faros
                q_txt = self.ab.consultar({"consulta": {"texto": "faro tormenta mar"}}, servicio=srv.url)
                self.assertEqual(q_txt["estado"], "ok", q_txt)
                self.assertEqual(q_txt["modelo_embed"], "mistral-multimodal-embed-1b")
                mods = {r["modalidad"] for r in q_txt["resultados"]}
                self.assertIn("imagen", mods)
                self.assertIn("video", mods)
                self.assertIn("documento", mods)

                # Consulta filtrada por modalidad «documento»
                q_doc = self.ab.consultar({"consulta": {"texto": "lentes Fresnel faros"}, "modalidad": ["documento"]}, servicio=srv.url)
                self.assertEqual(q_doc["estado"], "ok", q_doc)
                self.assertEqual(len(q_doc["resultados"]), 1)
                self.assertEqual(q_doc["resultados"][0]["modalidad"], "documento")

                # Consulta filtrada por modalidad «prompt»
                q_pr = self.ab.consultar({"consulta": {"texto": "sendero pinos niebla"}, "modalidad": ["prompt"]}, servicio=srv.url)
                self.assertEqual(q_pr["estado"], "ok", q_pr)
                self.assertTrue(q_pr["resultados"])
                self.assertEqual(q_pr["resultados"][0]["modalidad"], "prompt")
                self.assertIn("pinos", q_pr["resultados"][0]["prompt"])

                # Consulta por imagen («parecidos a este»): excluye la propia imagen
                q_img = self.ab.consultar({"consulta": {"archivo": img_faro}}, servicio=srv.url)
                self.assertEqual(q_img["estado"], "ok", q_img)
                rutas_res = [os.path.realpath(r["ruta"]) for r in q_img["resultados"]]
                self.assertNotIn(os.path.realpath(img_faro), rutas_res)
                self.assertIn(os.path.realpath(img_faro2), rutas_res[:2])

                # Consulta por fotograma de vídeo
                q_frame = self.ab.consultar({"consulta": {"fotograma": {"ruta": vid_faro, "segundo": 1.5}}}, servicio=srv.url)
                self.assertEqual(q_frame["estado"], "ok", q_frame)
                self.assertEqual(q_frame["consulta"]["tipo"], "fotograma")
                self.assertEqual(q_frame["consulta"]["segundo"], 1.5)
                self.assertTrue(q_frame["resultados"])
                # Comprobar que envió entrada `frame` con timestamp_s=1.5 al adaptador
                ult_body = srv.llamadas[-1]["body"]
                self.assertIn("frame", ult_body["inputs"][0])
                self.assertEqual(ult_body["inputs"][0]["frame"]["timestamp_s"], 1.5)

                # Indexado incremental: sin cambios NO re-embebe
                llamadas_antes = len(srv.llamadas)
                out_inc = self.ab.indexar(
                    {"modelo_embed": "mistral-multimodal-embed-1b"},
                    ejecutar=lambda prog: self.ab._reindexar_artefactos(
                        progreso=prog, servicio=srv.url,
                        modelo_embed="mistral-multimodal-embed-1b",
                        disponible_gib=32.0, presion=1,
                    ),
                )
                self.assertEqual(out_inc["estado"], "ok")
                self.assertEqual(len(srv.llamadas), llamadas_antes)

                # Aplazamiento por RAM < 16 GiB: conserva el índice intacto
                out_ram = self.ab._reindexar_artefactos(
                    servicio=srv.url,
                    modelo_embed="mistral-multimodal-embed-1b",
                    disponible_gib=11.5, presion=1,
                )
                self.assertEqual(out_ram["estado"], "aplazado")
                self.assertIn("poca memoria libre", out_ram["aplazado_ram"].lower())
                self.assertEqual(self.ab.estado()["archivos"]["indexados"], 5)

        # Cambio de modelo (de Mistral 1024-d a EmbeddingGemma 256-d): nunca mezcla vectores
        with _ServidorEmbedFalso(dim=256, modelo="embeddinggemma-2") as srv_eg:
            out_sw = self.ab.indexar(
                {"modelo_embed": "embeddinggemma-2"},
                ejecutar=lambda prog: self.ab._reindexar_artefactos(
                    progreso=prog, servicio=srv_eg.url, modelo_embed="embeddinggemma-2",
                ),
            )
            self.assertEqual(out_sw["estado"], "ok", out_sw)
            self.assertEqual(out_sw["dimension"], 256)
            idx_datos = self.ab._cargar_indice()
            for reg in idx_datos["archivos"].values():
                if reg.get("embedding"):
                    self.assertEqual(len(reg["embedding"]), 256)

    def test_benchmark_multimodal_y_estado_sistema(self):
        """probar_modelo mide imágenes/s, clips/s y top-1; estado_sistema lista ambos modelos."""
        with _ServidorEmbedFalso(dim=1024, modelo="mistral-multimodal-embed-1b") as srv:
            def pedir_fake(url, cuerpo):
                ins = cuerpo.get("inputs") or []
                vecs = []
                for inp in ins:
                    if isinstance(inp, dict) and "image" in inp:
                        nombre = os.path.basename(inp["image"]).lower()
                        if "rojo" in nombre:
                            vecs.append(_vec_desde_texto("rojo", 1024))
                        elif "azul" in nombre:
                            vecs.append(_vec_desde_texto("azul", 1024))
                        else:
                            vecs.append(_vec_desde_texto("verde", 1024))
                    elif isinstance(inp, dict) and "video" in inp:
                        nombre = os.path.basename(inp["video"]).lower()
                        vecs.append(_vec_desde_texto("rojo" if "rojo" in nombre else "azul", 1024))
                    else:
                        t = str(inp).lower()
                        clave = "rojo" if "roj" in t else ("azul" if "azul" in t else "verde")
                        vecs.append(_vec_desde_texto(clave, 1024))
                return {"embeddings": vecs, "dimension": 1024}

            with parches_motores.parchear_motores('instalado', lambda i: True):
                prueba = self.pm.validar({
                    "version_contrato": 1,
                    "tipo": "embeddings",
                    "accion": "benchmark",
                    "motor_id": "mlx-vlm-embed",
                    "prueba_id": "embedding-multimodal-v1",
                    "opciones": {"repeticiones": 2},
                })
                res = self.pm.medir_embeddings(prueba, pedir=pedir_fake)
                self.assertEqual(res["modelo"], "mistral-multimodal-embed-1b")
                self.assertEqual(res["motor"], "mlx-vlm-embed")
                self.assertEqual(res["dimension"], 1024)
                self.assertEqual(res["top1"], 1.0)
                self.assertGreater(res["imagenes_s"], 0)
                self.assertGreater(res["clips_s"], 0)

                salud = {"status": "ok", "engine": {"worker": {"revision": "abc"}}}
                filas = {f["id"]: f for f in self.es.modelos_servicio(pedir=lambda u: salud, proceso=lambda srv: None)}
                self.assertIn("embeddinggemma-2", filas)
                self.assertIn("mistral-multimodal-embed-1b", filas)
                self.assertEqual(filas["mistral-multimodal-embed-1b"]["dimension"], 1024)

    def test_ram_pausa_durante_bucle_indexado_y_reanuda_incremental(self):
        """La regla de RAM se comprueba en cada lote durante el indexado, pausa guardando avance y reanuda."""
        raiz = tempfile.mkdtemp(prefix="emb01-ram-", dir=self.rutas.PRUEBA)
        for i in range(1, 6):
            with open(os.path.join(raiz, f"foto_{i}.png"), "wb") as f:
                f.write(_png_minimo((30 * i, 100, 180)))

        # Secuencia de lecturas de RAM: 40 GiB al inicio, 40 GiB en lote 1 (2 fotos), 11 GiB antes del lote 2 -> pausa.
        lecturas = iter([(40.0, 1), (40.0, 1), (11.0, 1)])
        with _ServidorEmbedFalso(dim=1024, modelo="mistral-multimodal-embed-1b") as srv:
            with mock.patch.dict(self.ab.LOTE_POR_MODALIDAD, {"imagen": 2}):
                res_pausa = self.ab._reindexar_artefactos(
                    servicio=srv.url,
                    raices=[raiz],
                    modelo_embed="mistral-multimodal-embed-1b",
                    comprobar_ram=lambda: next(lecturas, (11.0, 1)),
                )
            self.assertEqual(res_pausa["estado"], "aplazado")
            self.assertTrue(res_pausa.get("pausado_durante_indexado"))
            self.assertEqual(res_pausa["archivos"]["indexados"], 2)
            est = self.ab.estado()
            self.assertEqual(est["archivos"]["indexados"], 2)
            self.assertTrue(est["aplazado_ram"])

            # Al recuperarse la RAM, reanuda incrementalmente indexando solo los 3 pendientes (sin re-embeber los 2 ya hechos).
            peticiones_antes = len(srv.peticiones)
            res_fin = self.ab._reindexar_artefactos(
                servicio=srv.url,
                raices=[raiz],
                modelo_embed="mistral-multimodal-embed-1b",
                disponible_gib=32.0,
                presion=1,
            )
            self.assertEqual(res_fin["estado"], "completado")
            self.assertEqual(res_fin["archivos"]["indexados"], 5)
            entradas_reanudadas = sum(
                len((p["body"].get("inputs") or []))
                for p in srv.peticiones[peticiones_antes:]
                if p["path"] == "/embed"
            )
            self.assertEqual(entradas_reanudadas, 3)

    def test_sin_fallback_a_gestor_embeddings_url_y_rechaza_no_loopback(self):
        """Mistral no cae silenciosamente a GESTOR_EMBEDDINGS_URL y rechaza URLs fuera de loopback."""
        env_sin_mistral = dict(os.environ)
        env_sin_mistral.pop("GESTOR_MISTRAL_EMBED_URL", None)
        env_sin_mistral["GESTOR_EMBEDDINGS_URL"] = "http://127.0.0.1:9999"
        with mock.patch.dict(os.environ, env_sin_mistral, clear=True):
            self.assertEqual(self.ab._url_servicio("mistral-multimodal-embed-1b"), self.ab.URL_MISTRAL_DEFAULT)
            self.assertEqual(self.doc._url_servicio("mistral-multimodal-embed-1b"), self.doc.URL_MISTRAL_DEFAULT)
            self.assertEqual(self.ab._url_servicio("embeddinggemma-2"), "http://127.0.0.1:9999")

        env_externo = dict(os.environ)
        env_externo["GESTOR_MISTRAL_EMBED_URL"] = "https://externo.ejemplo:8829"
        with mock.patch.dict(os.environ, env_externo, clear=True):
            res = self.ab._reindexar_artefactos(modelo_embed="mistral-multimodal-embed-1b", disponible_gib=40.0, presion=1)
            self.assertEqual(res["estado"], "fallido")
            self.assertIn("solo puede usar un servicio en este mac", res["error"]["mensaje"].lower())

    def test_ram_no_medible_aplaza_sin_fallback_silencioso(self):
        """Si la RAM o la presión no se pueden medir, aplaza con aviso visible y nunca cae a 4 bits."""
        raiz = tempfile.mkdtemp(prefix="emb01-ram-none-", dir=self.rutas.PRUEBA)
        with open(os.path.join(raiz, "muestra.png"), "wb") as f:
            f.write(_png_minimo((120, 80, 40)))

        with mock.patch.object(self.ad, "memoria_disponible_gib", return_value=None), \
             mock.patch.object(self.ad, "presion_memoria_nivel", return_value=1):
            var, mot = self.ad.elegir_variante(exigir_local=False)
            self.assertIsNone(var)
            self.assertIn("no se pudo medir", mot.lower())
            with _ServidorEmbedFalso(dim=1024, modelo="mistral-multimodal-embed-1b") as srv:
                res = self.ab._reindexar_artefactos(
                    servicio=srv.url, raices=[raiz], modelo_embed="mistral-multimodal-embed-1b",
                )
                self.assertEqual(res["estado"], "aplazado")
                self.assertIn("no se pudo medir", res["aplazado_ram"].lower())
                self.assertEqual(len(srv.llamadas), 0)
                est = self.ab.estado()
                self.assertTrue(est["aplazado_ram"])
                self.assertIn("no se pudo medir", est["aplazado_ram"].lower())

        with mock.patch.object(self.ad, "memoria_disponible_gib", return_value=48.0), \
             mock.patch.object(self.ad, "presion_memoria_nivel", return_value=None):
            var_p, mot_p = self.ad.elegir_variante(exigir_local=False)
            self.assertIsNone(var_p)
            self.assertIn("no se pudo comprobar", mot_p.lower())

        # comprobar_ram inyectado con None no vuelve a medir con vm_stat real.
        with _ServidorEmbedFalso(dim=1024, modelo="mistral-multimodal-embed-1b") as srv:
            res_iny = self.ab._reindexar_artefactos(
                servicio=srv.url, raices=[raiz], modelo_embed="mistral-multimodal-embed-1b",
                comprobar_ram=lambda: (None, 1),
            )
            self.assertEqual(res_iny["estado"], "aplazado")
            self.assertIn("no se pudo medir", res_iny["aplazado_ram"].lower())
            self.assertEqual(len(srv.llamadas), 0)

    def test_cambio_variante_bf16_a_4bit_en_mitad_pausa_y_reanuda_sin_mezclar(self):
        """Si RAM cruza de >=24 GiB (BF16) a 16-24 GiB (4bit) a mitad, pausa y al reanudar no mezcla."""
        raiz = tempfile.mkdtemp(prefix="emb01-bf16-4b-", dir=self.rutas.PRUEBA)
        for i in range(1, 6):
            with open(os.path.join(raiz, f"faro_{i}.png"), "wb") as f:
                f.write(_png_minimo((25 * i, 120, 200)))

        # Inicio 32 GiB (bf16), lote 1 a 32 GiB (2 fotos en bf16), antes de lote 2 baja a 20 GiB (4bit) -> pausa.
        lecturas = iter([(32.0, 1), (32.0, 1), (20.0, 1)])
        with _ServidorEmbedFalso(dim=1024, modelo="mistral-multimodal-embed-1b") as srv:
            with mock.patch.dict(self.ab.LOTE_POR_MODALIDAD, {"imagen": 2}):
                res_pausa = self.ab._reindexar_artefactos(
                    servicio=srv.url,
                    raices=[raiz],
                    modelo_embed="mistral-multimodal-embed-1b",
                    comprobar_ram=lambda: next(lecturas, (20.0, 1)),
                )
            self.assertEqual(res_pausa["estado"], "aplazado")
            self.assertTrue(res_pausa.get("pausado_durante_indexado"))
            self.assertTrue(res_pausa.get("cambio_variante_ram"))
            self.assertEqual(res_pausa.get("cuantizacion_recomendada"), "4bit")
            self.assertEqual(res_pausa["cuantizacion_embed"], "bf16")
            self.assertEqual(res_pausa["archivos"]["indexados"], 2)
            idx_pausa = self.ab._cargar_indice()
            self.assertEqual(idx_pausa["cuantizacion_embed"], "bf16")
            self.assertEqual(len(idx_pausa["archivos"]), 2)

            # Al reanudar con 20 GiB (4bit), detecta cambio de cuantización y reindexa los 5 en 4bit sin mezclar BF16.
            llamadas_antes = len(srv.llamadas)
            res_fin = self.ab._reindexar_artefactos(
                servicio=srv.url,
                raices=[raiz],
                modelo_embed="mistral-multimodal-embed-1b",
                disponible_gib=20.0,
                presion=1,
            )
            self.assertEqual(res_fin["estado"], "completado")
            self.assertEqual(res_fin["archivos"]["indexados"], 5)
            idx_fin = self.ab._cargar_indice()
            self.assertEqual(idx_fin["cuantizacion_embed"], "4bit")
            self.assertIsNone(idx_fin.get("aplazado_ram"))
            entradas_reanudadas = sum(
                len((p["body"].get("inputs") or []))
                for p in srv.llamadas[llamadas_antes:]
                if p["path"] == "/embed"
            )
            self.assertEqual(entradas_reanudadas, 5)

    def test_cancelar_indexado_mistral_en_curso(self):
        """Cancelar el indexado de Mistral detiene el subproceso, deja indice.json íntegro y consultable."""
        from gestor_modelos import trabajos
        raiz = tempfile.mkdtemp(prefix="emb01-cancel-", dir=self.rutas.PRUEBA)
        base_png = os.path.join(raiz, "faro_base.png")
        with open(base_png, "wb") as f:
            f.write(_png_minimo((220, 60, 40)))

        # 1) Índice previo sano con 1 archivo
        with _ServidorEmbedFalso(dim=1024, modelo="mistral-multimodal-embed-1b") as srv_base:
            res_base = self.ab._reindexar_artefactos(
                servicio=srv_base.url, raices=[raiz], modelo_embed="mistral-multimodal-embed-1b",
                disponible_gib=40.0, presion=1,
            )
            self.assertEqual(res_base["estado"], "completado")

        # 2) Añadir archivos nuevos y cancelar el trabajo en segundo plano en mitad del indexado
        for i in range(1, 5):
            with open(os.path.join(raiz, f"cancel_{i}.png"), "wb") as f:
                f.write(_png_minimo((40 * i, 60, 120)))

        with _ServidorEmbedFalso(dim=1024, modelo="mistral-multimodal-embed-1b", pausa_s=1.2) as srv:
            # La RAM se fija (40 GiB, presión 1) para que el trabajador no se aplaza por la carga real del equipo:
            # esta prueba mide la cancelación, no la selección BF16/4 bits (que tiene sus propias pruebas). El
            # trabajador hereda estas variables al ser un subproceso.
            with mock.patch.dict(os.environ, {"GESTOR_MISTRAL_EMBED_URL": srv.url,
                                              "GESTOR_RAM_LIBRE_GIB": "40.0",
                                              "GESTOR_PRESION_MEMORIA": "1"}):
                r_ini = self.ab.indexar({"modelo_embed": "mistral-multimodal-embed-1b", "raíces": [raiz]})
                self.assertEqual(r_ini["estado"], "ok", r_ini)
                job_id = r_ini["job_id"]
                # Espera activa a la señal real de /embed, con un tope amplio (180 s): el arranque del subproceso
                # bajo carga se midió en 22 s y 53,8 s. Un trabajador muerto se detecta enseguida.
                inicio_espera = time.monotonic()
                deadline = inicio_espera + 180.0
                while True:
                    if srv.primera_peticion.wait(timeout=0.25):
                        break
                    trabajo = trabajos.leer(job_id)
                    if trabajo is not None and not trabajos.vivo(trabajo):
                        self.fail(f"el trabajador Mistral murió antes de llegar a /embed (estado: {trabajo.get('estado')})")
                    if time.monotonic() >= deadline:
                        self.fail("el trabajador Mistral no llegó a /embed")
                llegada_embed_s = time.monotonic() - inicio_espera
                print(f"EMB01: /embed recibido en {llegada_embed_s:.3f}s (plazo original: 10.000s)")
                cancelado = trabajos.cancelar(job_id)
                self.assertIsNotNone(cancelado)
                self.assertIn(cancelado["estado"], ("cancelando", "cancelado"))
                final = trabajos.confirmar_cancelacion(job_id, esperar=5.0)
                self.assertIsNotNone(final)
                self.assertEqual(final["estado"], "cancelado")
                self.assertFalse(trabajos.vivo(final))
                est = self.ab.estado()
                self.assertEqual(est["estado"], "ok")
                self.assertFalse(est["trabajando"])

                # 3) Comprobar integridad real del indice.json en disco y que consultar sigue funcionando
                ruta_idx = self.ab._ruta_indice()
                self.assertTrue(os.path.isfile(ruta_idx))
                with open(ruta_idx, "r", encoding="utf-8") as fh:
                    crudo = json.load(fh)
                self.assertEqual(crudo.get("modelo_embed"), "mistral-multimodal-embed-1b")
                self.assertEqual(crudo.get("dimension"), 1024)
                self.assertIn(os.path.realpath(base_png), crudo.get("archivos") or {})
                for reg in (crudo.get("archivos") or {}).values():
                    emb = reg.get("embedding")
                    if emb is not None:
                        self.assertEqual(len(emb), 1024)

            with _ServidorEmbedFalso(dim=1024, modelo="mistral-multimodal-embed-1b") as srv_q:
                q = self.ab.consultar(
                    {"version_contrato": 1, "consulta": {"texto": "faro"}, "limite": 5},
                    servicio=srv_q.url,
                )
                self.assertEqual(q["estado"], "ok", q)
                self.assertGreaterEqual(len(q["resultados"]), 1)

    def test_trabajador_aplazado_por_ram_termina_completado_y_no_fallido(self):
        """Un aplazamiento por RAM no es un trabajo fallido: «completado» con `meta.aplazado` como objeto."""
        from gestor_modelos import operaciones, trabajos

        raiz = tempfile.mkdtemp(prefix="emb01-aplazado-", dir=self.rutas.PRUEBA)
        with open(os.path.join(raiz, "aplazado.png"), "wb") as f:
            f.write(_png_minimo((10, 20, 30)))

        with mock.patch.dict(os.environ, {"GESTOR_MISTRAL_EMBED_URL": "http://127.0.0.1:9",
                                          "GESTOR_RAM_LIBRE_GIB": "8.0",
                                          "GESTOR_PRESION_MEMORIA": "1"}):
            r = self.ab.indexar({"modelo_embed": "mistral-multimodal-embed-1b", "raíces": [raiz]})
            self.assertEqual(r["estado"], "ok", r)
            job_id = r["job_id"]
            # Espera activa al estado final con un tope amplio (180 s): no se exige que el proceso ya haya salido
            # ni se usa un plazo fijo corto, que es lo que fallaba bajo carga.
            limite = time.monotonic() + 180.0
            trabajo = trabajos.leer(job_id)
            while time.monotonic() < limite:
                trabajo = trabajos.leer(job_id)
                if trabajo is not None and trabajo.get("estado") in ("completado", "fallido", "cancelado"):
                    break
                time.sleep(0.25)

        self.assertIsNotNone(trabajo)
        self.assertEqual(trabajo["estado"], "completado", trabajo)
        self.assertEqual(trabajo["meta"]["fase"], "completado")
        self.assertIsNone(trabajo["meta"]["error"], "un completado-aplazado no conserva el error de memoria")
        self.assertIsInstance(trabajo["meta"]["aplazado"], dict, trabajo["meta"].get("aplazado"))
        self.assertIn("memoria", trabajo["meta"]["aplazado"]["motivo"].lower())

        # El historial de operaciones lee `aplazado.motivo` de TODOS los trabajos: un texto lo rompería entero.
        historial = operaciones.historial()
        self.assertIsNone(historial["fuentes"]["trabajos"]["error"], historial["fuentes"])
        self.assertTrue(any(e.get("job_id") == job_id for e in historial["entradas"]), "el trabajo aplazado falta")

        # Limpieza: se espera a que el subproceso salga (hasta 10 s) para no dejar un trabajador vivo; la prueba no
        # depende de ello: el estado ya se comprobó arriba.
        limite_salida = time.monotonic() + 10.0
        while time.monotonic() < limite_salida and trabajos.vivo(trabajo):
            time.sleep(0.1)

    def test_indexar_ejecutar_aplazado_responde_ok_sin_error(self):
        """La ruta `ejecutar` (en proceso) informa el aplazamiento como éxito, igual que el registro."""
        from gestor_modelos import trabajos

        raiz = tempfile.mkdtemp(prefix="emb01-aplazado-ej-", dir=self.rutas.PRUEBA)

        def aplazado(_progreso):
            return {"estado": "aplazado", "error": {"codigo": "memoria", "mensaje": "poca memoria libre"},
                    "aplazado_ram": "poca memoria libre", "hechos": 0, "total": 1,
                    "archivos": {"total": 1, "indexados": 0, "con_error": 0}, "errores": []}

        r = self.ab.indexar({"modelo_embed": "mistral-multimodal-embed-1b", "raíces": [raiz]}, ejecutar=aplazado)
        self.assertEqual(r["estado"], "ok", r)
        self.assertIsNone(r["error"])
        self.assertEqual(r["aplazado"], {"motivo": "poca memoria libre"})
        trabajo = trabajos.leer(r["job_id"])
        self.assertEqual(trabajo["estado"], "completado")
        self.assertIsNone(trabajo["meta"]["error"])
        self.assertEqual(trabajo["meta"]["aplazado"], {"motivo": "poca memoria libre"})

    def test_la_medida_de_ram_se_ignora_fuera_del_aislamiento_validado(self):
        """`GESTOR_RAM_LIBRE_GIB` y `GESTOR_PRESION_MEMORIA` solo valen con `rutas.PRUEBA`, no con la variable cruda."""
        fuera = mock.Mock(PRUEBA=False)
        dentro = mock.Mock(PRUEBA=True)
        with mock.patch.dict(os.environ, {"GESTOR_RAM_LIBRE_GIB": "999", "GESTOR_PRESION_MEMORIA": "4"}), \
                mock.patch.object(self.ad.subprocess, "check_output", side_effect=OSError):
            with mock.patch.object(self.ad, "_importar_rutas", return_value=fuera):
                self.assertIsNone(self.ad.memoria_disponible_gib())
                self.assertIsNone(self.ad.presion_memoria_nivel())
            with mock.patch.object(self.ad, "_importar_rutas", return_value=dentro):
                self.assertEqual(self.ad.memoria_disponible_gib(), 999.0)
                self.assertEqual(self.ad.presion_memoria_nivel(), 4)


if __name__ == "__main__":
    unittest.main()
