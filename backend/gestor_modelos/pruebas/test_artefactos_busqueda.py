"""Búsqueda por significado de las salidas generadas (backend).

Seams bajo prueba (contrato JSON): `artefactos.indexar`, `artefactos.estado`, `artefactos.consultar`,
`artefactos.raíces_listar`, `artefactos.raíces_anadir`, `artefactos.raíces_quitar`, `artefactos.borrar`,
el trabajo de indexado (`_reindexar_artefactos`) y `app_api.despachar` (verbo `artefactos`).
GESTOR_PRUEBA aísla el estado; el servicio de embeddings se SIMULA en loopback (puerto efímero);
naunca hay red real. Los trabajos y los índices nunca registran el contenido de las salidas — solo
rutas y conteos.
"""
from __future__ import annotations

import hashlib
import http.server
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
from unittest import mock
from pathlib import Path

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402


def _vector(texto, dims=16):
    """Vector determinista por palabras (palabras parecidas → vectores parecidos)."""
    vectores = [0.0] * dims
    for palabra in str(texto).lower().split():
        h = hashlib.sha256(palabra.encode("utf-8")).digest()
        for i in range(dims):
            vectores[i] += (h[i % len(h)] - 128) / 128.0
    norma = sum(v * v for v in vectores) ** 0.5
    if norma == 0:
        return [1.0] + [0.0] * (dims - 1)
    return [round(v / norma, 6) for v in vectores]


def _leer_texto(ruta, limite=512):
    try:
        with open(ruta, "rb") as f:
            return f.read(limite).decode("utf-8", errors="replace")
    except OSError:
        return ""


# ── Servicio falso de embeddings ─────────────────────────────────────────────
class _Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _texto_entrada(self, item):
        if isinstance(item, str):
            return item
        if not isinstance(item, dict):
            return ""
        if "text" in item:
            texto = str(item["text"])
            prefijo = "task: search result | query: "
            if texto.startswith(prefijo):
                texto = texto[len(prefijo):]
            return texto
        if "image" in item:
            ruta = item.get("image")
            return _leer_texto(str(ruta or ""))
        if "video" in item:
            video = item.get("video")
            if isinstance(video, dict):
                # Forma antigua {"video":{src,start,end}}: rechazada en do_POST antes de calcular.
                return ""
            return _leer_texto(str(video or ""))
        if "audio" in item:
            audio = item.get("audio")
            src = audio.get("src") if isinstance(audio, dict) else audio
            texto = _leer_texto(str(src or ""))
            if isinstance(audio, dict) and "start" in audio:
                texto = f"{texto} tramo_{int(audio['start'])}"
            return texto
        return ""

    def do_POST(self):
        try:
            cuerpo_raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
            cuerpo = json.loads(cuerpo_raw)
        except Exception:
            self.send_error(400)
            return
        if self.path != "/embed":
            self.send_error(404)
            return
        if self.server.fallo_http is not None:
            self.send_error(self.server.fallo_http)
            return
        entradas = cuerpo.get("inputs")
        if not isinstance(entradas, list) or not entradas:
            self.send_error(400)
            return
        # El vídeo solo admite string como input; un dict con src/start/end se rechaza.
        for item in entradas:
            if isinstance(item, dict) and isinstance(item.get("video"), dict):
                self.send_error(400)
                return
        dims = cuerpo.get("dimensions", 16)
        if isinstance(dims, bool) or not isinstance(dims, int) or not 1 <= dims <= 4096:
            self.send_error(400)
            return
        vectores = [_vector(self._texto_entrada(item), dims) for item in entradas]
        self.server.llamadas.append({
            "n": len(entradas),
            "dims": dims,
            "task": cuerpo.get("task"),
            "inputs": entradas,
            "video_max_frames": cuerpo.get("video_max_frames"),
            "video_overflow": cuerpo.get("video_overflow"),
        })
        respuesta = {
            "embeddings": vectores,
            "modalities": ["text"] * len(vectores),
        }
        payload = json.dumps(respuesta).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


class _ServidorFake(http.server.ThreadingHTTPServer):
    def __init__(self, addr):
        super().__init__(addr, _Handler)
        self.fallo_http = None
        self.llamadas = []


def _servidor():
    servidor = _ServidorFake(("127.0.0.1", 0))
    thread = threading.Thread(target=servidor.serve_forever, daemon=True)
    thread.start()
    return servidor, f"http://127.0.0.1:{servidor.server_address[1]}"


def _entorno_fake(url):
    import contextlib

    @contextlib.contextmanager
    def _ctx():
        anterior = os.environ.get("GESTOR_EMBEDDINGS_URL")
        os.environ["GESTOR_EMBEDDINGS_URL"] = url
        try:
            yield
        finally:
            if anterior is None:
                os.environ.pop("GESTOR_EMBEDDINGS_URL", None)
            else:
                os.environ["GESTOR_EMBEDDINGS_URL"] = anterior

    return _ctx()


def _mime_de(ext):
    return {
        ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
        ".webp": "image/webp", ".gif": "image/gif", ".avif": "image/avif",
        ".wav": "audio/wav", ".flac": "audio/flac", ".mp3": "audio/mpeg",
        ".m4a": "audio/mp4", ".ogg": "audio/ogg", ".opus": "audio/opus",
        ".aac": "audio/aac", ".wma": "audio/x-ms-wma", ".aiff": "audio/aiff",
        ".mp4": "video/mp4", ".mov": "video/quicktime", ".mkv": "video/x-matroska",
        ".webm": "video/webm", ".m4v": "video/mp4", ".avi": "video/x-msvideo",
        ".mpg": "video/mpeg", ".mpeg": "video/mpeg",
        ".ply": "model/ply", ".glb": "model/gltf-binary", ".gltf": "model/gltf+json",
        ".obj": "model/obj", ".fbx": "model/fbx",
    }.get(ext.lower(), "application/octet-stream")


def _guardar_json(ruta, datos):
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "w", encoding="utf-8") as f:
        json.dump(datos, f, ensure_ascii=False, indent=2)


def _fixture_gallery(generaciones, *, tipo="imagen", job_id="a1b2c3d4e5f60001",
                     fecha="2026-11-28", files=None, prompt="", modo=None, motor="mflux",
                     duracion_s=12.5, modelo=None, proyecto=None, terminada="2026-11-28 10:00:00"):
    """Crea una generación en GENERACIONES con sus salidas y receta.json."""
    files = files if files is not None else [("salida.png", b"galletas de manzana con avena")]
    carpeta = os.path.join(generaciones, tipo, fecha, job_id)
    os.makedirs(carpeta, exist_ok=True)
    salidas = []
    for rel, contenido in files:
        ruta = os.path.join(carpeta, rel)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(contenido)
        salidas.append({"ruta": ruta, "mime": _mime_de(os.path.splitext(rel)[1]),
                        "bytes": len(contenido), "sha256": None})
    receta = {
        "tipo": tipo,
        "modo": modo if modo is not None else ({"imagen": "txt2img", "video": "txt2vid",
                                                "audio_voz": "tts", "musica": "txt2music",
                                                "3d": "img2splat"}.get(tipo, "otros")),
        "motor_id": motor,
        "motor_version": "2.1.0",
        "modelo": modelo if modelo is not None else {
            "id": "mlx-community/modelo-prueba",
            "familia": "Flux",
            "base": "base",
            "revision": "abcdef1234567890",
            "sha256": "0" * 64,
        },
        "prompt": prompt,
        "duracion_s": duracion_s,
        "terminada": terminada,
        "salidas": salidas,
    }
    if proyecto is not None:
        receta["proyecto"] = proyecto
    _guardar_json(os.path.join(carpeta, "receta.json"), receta)
    return {"carpeta": carpeta, "job_id": job_id, "tipo": tipo, "fecha": fecha, "receta": receta}


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        from gestor_modelos import rutas as _rutas
        sandbox = tempfile.mkdtemp(prefix="gestor-r3p1b-", dir=_rutas.NVME_PRUEBAS)
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_artefactos_busqueda", "-v"],
            cwd=LIB,
            capture_output=True,
            text=True,
            env=entorno.entorno_aislado(sandbox=sandbox, GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"),
        )
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])
        import re
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")
        shutil.rmtree(sandbox, ignore_errors=True)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class Internos(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from gestor_modelos import rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA: no se escribe el estado real")

    def setUp(self):
        from gestor_modelos import rutas, artefactos_busqueda
        self.generaciones = rutas.GENERACIONES
        os.makedirs(self.generaciones, exist_ok=True)
        self.servidor, self.url = _servidor()
        self._env = os.environ.get("GESTOR_EMBEDDINGS_URL")
        os.environ["GESTOR_EMBEDDINGS_URL"] = self.url
        self.a = artefactos_busqueda
        self.addCleanup(self._limpiar)

    def _limpiar(self):
        # Limpia el estado de artefactos del sandbox compartido (la PIDs de proceso es única por subproceso)
        from gestor_modelos import rutas
        import shutil as _sh
        estado_dir = rutas.estado("artefactos-busqueda")
        _sh.rmtree(estado_dir, ignore_errors=True)
        _sh.rmtree(self.generaciones, ignore_errors=True)
        try:
            self.servidor.shutdown()
            self.servidor.server_close()
        except Exception:
            pass
        if self._env is None:
            os.environ.pop("GESTOR_EMBEDDINGS_URL", None)
        else:
            os.environ["GESTOR_EMBEDDINGS_URL"] = self._env

    # Lechos de generación y helpers
    def _idx(self):
        return self.a._leer_indice()

    def _hacer_raiz_extra(self, nombre="extra"):
        raiz = tempfile.mkdtemp(prefix=f"r3p1b-{nombre}-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(lambda: shutil.rmtree(raiz, ignore_errors=True))
        return raiz

    # ── Al día sola ────────────────────────────────────────────────────────
    def _imagen(self, raiz, nombre="foto.png", semilla=b"a"):
        ruta = os.path.join(raiz, nombre)
        with open(ruta, "wb") as f:
            f.write(b"\x89PNG\r\n\x1a\n" + semilla * 64)
        return ruta

    def test_se_pone_al_dia_sola_solo_con_algo_que_cambiar_y_el_mac_en_reposo(self):
        raiz = self._hacer_raiz_extra()
        self.a.raíces_anadir({"ruta": raiz})
        lanzados = []
        lanzar = lambda job: lanzados.append(job) or types.SimpleNamespace(pid=os.getpid())   # noqa: E731
        self.assertFalse(self.a.conviene_indexar(), "una Galería vacía no necesita nada")
        ruta = self._imagen(raiz)
        self.assertTrue(self.a.conviene_indexar())
        self.assertFalse(self.a.quizas_indexar(False, lanzar=lanzar), "con el Mac ocupado espera")
        self.assertEqual(lanzados, [])
        self.assertTrue(self.a.quizas_indexar(True, lanzar=lanzar))
        self.assertEqual(len(lanzados), 1)
        shutil.rmtree(self.a._dir_estado(), ignore_errors=True)
        self.a.raíces_anadir({"ruta": raiz})
        self.a._reindexar_artefactos_inner(servicio=self.url)
        self.assertFalse(self.a.conviene_indexar(), "ya está al día")
        self.assertIsNotNone(self.a.estado()["comprobado"])
        os.unlink(ruta)
        self.assertTrue(self.a.conviene_indexar(), "lo borrado también se pone al día")

    def test_un_disco_ausente_no_hace_olvidar_lo_que_guarda(self):
        raiz = self._hacer_raiz_extra()
        self.a.raíces_anadir({"ruta": raiz})
        self._imagen(raiz)
        self.a._reindexar_artefactos_inner(servicio=self.url)
        os.rename(raiz, raiz + "-fuera")
        self.addCleanup(shutil.rmtree, raiz + "-fuera", True)
        self.assertFalse(self.a.conviene_indexar())

    def test_lo_que_fallo_se_cuenta_por_causa_y_se_reintenta_una_vez_al_dia(self):
        idx = {"archivos": {"/a": {"error": {"codigo": "servicio"}}, "/b": {"error": {"codigo": "servicio"}},
                            "/c": {"error": {"codigo": "tamaño"}}, "/d": {"error": None}}}
        vistos = self.a.problemas(idx)
        self.assertEqual([(p["causa"], p["archivos"], p["reintentable"]) for p in vistos],
                         [("servicio", 2, True), ("tamano", 1, False)])
        self.assertTrue(vistos[0]["texto"].startswith("2 archivos se quedaron sin preparar"), vistos[0]["texto"])
        with mock.patch.object(self.a, "_cargar_indice", lambda: {**idx, "archivos": {}, "comprobado": time.time()}), \
                mock.patch.object(self.a, "problemas", lambda _i: vistos):
            self.assertFalse(self.a.conviene_indexar(), "acaba de probarse")
        with mock.patch.object(self.a, "_cargar_indice", lambda: {**idx, "archivos": {}, "comprobado": time.time() - 90_000}), \
                mock.patch.object(self.a, "problemas", lambda _i: vistos):
            self.assertTrue(self.a.conviene_indexar(), "al día siguiente se vuelve a probar")

    # ── Contrato general ───────────────────────────────────────────────────
    def test_version_contrato_y_raices_por_defecto(self):
        out = self.a.raíces_listar()
        self.assertEqual(out["version_contrato"], 1)
        self.assertEqual(out["estado"], "ok")
        raices = [r["ruta"] for r in out["raíces"]]
        self.assertIn(self.generaciones, raices)
        self.assertEqual(out["raíces"][0]["origen"], "defecto")

    def test_raices_anadir_quitar(self):
        raiz = self._hacer_raiz_extra()
        out = self.a.raíces_anadir({"ruta": raiz})
        self.assertEqual(out["estado"], "ok")
        out = self.a.raíces_listar()
        raices = [r["ruta"] for r in out["raíces"]]
        self.assertIn(raiz, raices)
        out = self.a.raíces_quitar({"ruta": raiz})
        self.assertEqual(out["estado"], "ok")
        out = self.a.raíces_listar()
        self.assertNotIn(raiz, [r["ruta"] for r in out["raíces"]])

    def test_raices_anadir_tipos_invalidos(self):
        raiz = self._hacer_raiz_extra()
        missing = os.path.join(raiz, "no-existo")
        archivo = os.path.join(raiz, "archivo.txt")
        with open(archivo, "w") as f:
            f.write("x")
        for args, codigo in [
            ({}, "entrada"),
            ({"ruta": ""}, "entrada"),
            ({"ruta": "relative/ruta"}, "entrada"),
            ({"ruta": missing}, "ruta"),
            ({"ruta": archivo}, "ruta"),
            ({"ruta": "/"}, "ruta"),
        ]:
            out = self.a.raíces_anadir(args)
            self.assertEqual(out["estado"], "error", args)
            self.assertEqual(out["error"]["codigo"], codigo, args)

    def test_raiz_ancestro_del_estado_rechazada(self):
        from gestor_modelos import rutas
        out = self.a.raíces_anadir({"ruta": rutas.estado("")})
        self.assertEqual(out["estado"], "error")
        self.assertEqual(out["error"]["codigo"], "ruta")

    def test_raiz_default_no_eliminable(self):
        out = self.a.raíces_quitar({"ruta": self.generaciones})
        self.assertEqual(out["estado"], "error")
        self.assertEqual(out["error"]["codigo"], "permisos")

    # ── Indexado ───────────────────────────────────────────────────────────
    def test_indexar_basic_y_estado(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         prompt="galletas de manzana", modelo={"id": "mlx-community/modelo-a",
                                                                "familia": "Flux", "base": "base",
                                                                "revision": "1"})
        _fixture_gallery(self.generaciones, tipo="video", job_id="a1b2c3d4e5f60002",
                         files=[("clip.mp4", b"perros negros en la playa al amanecer")],
                         prompt="perros en la playa")
        _fixture_gallery(self.generaciones, tipo="3d", job_id="a1b2c3d4e5f60003",
                         files=[("modelo.glb", b"")], prompt="silla minimalista")
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok", out.get("error"))
        self.assertEqual(out["total"], 3)
        idx = self._idx()
        self.assertIsNotNone(idx)
        self.assertEqual(idx["estado"], "listo")
        ruta_abc = os.path.join(self.generaciones, "imagen", "2026-11-28", "a1b2c3d4e5f60001", "salida.png")
        self.assertEqual(idx["archivos"][ruta_abc]["modalidad"], "imagen")
        self.servidor.llamadas.clear()
        out = self.a.estado()
        self.assertEqual(out["estado"], "ok")
        self.assertEqual(out["trabajo"]["estado"], "completado")
        self.assertEqual(out["archivos"]["total"], 3)
        self.assertEqual(out["archivos"]["indexados"], 3)

    def test_indexar_sin_salidas_es_ok_vacio(self):
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        self.assertEqual(out["total"], 0)

    # ── Consultas ──────────────────────────────────────────────────────────
    def test_consulta_texto_ranking(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("galletas.png", b"galletas de manzana con avena y miel")],
                         prompt="galletas de manzana")
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60002",
                         files=[("perros.png", b"perros negros persiguen zorros en el bosque")],
                         prompt="perros en el bosque")
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        out2 = self.a.consultar({"consulta": {"texto": "galletas de manzana"}})
        self.assertEqual(out2["estado"], "ok", out2.get("error"))
        resultados = out2["resultados"]
        self.assertTrue(resultados)
        primero = resultados[0]
        self.assertIn("galletas", primero["ruta_logica"])
        self.assertGreater(primero["score"], 0.0)
        self.assertEqual(primero["modo"], "semantico")
        # la desordenada perros queda de fondo
        self.assertIn("perros", resultados[-1]["ruta_logica"])

    def test_consulta_3d_por_ficha(self):
        _fixture_gallery(self.generaciones, tipo="3d", job_id="a1b2c3d4e5f60003",
                         files=[("silla.glb", b"")], prompt="silla minimalista de madera",
                         modelo={"id": "mlx-community/hid-3d", "familia": "HID", "base": "base", "revision": "1"})
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        out2 = self.a.consultar({"consulta": {"texto": "silla madera"}})
        self.assertEqual(out2["estado"], "ok")
        self.assertTrue(out2["resultados"])
        r = out2["resultados"][0]
        self.assertEqual(r["modalidad"], "3d")
        self.assertEqual(r["modo"], "metadato")

    def test_consulta_archivo(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("archi.png", b"galletas de manzana con avena")],
                         prompt="galletas de manzana")
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60002",
                         files=[("otro.png", b"galletas de pera con miel")],
                         prompt="galletas de pera")
        ruta = os.path.join(self.generaciones, "imagen", "2026-11-28", "a1b2c3d4e5f60001", "archi.png")
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        out2 = self.a.consultar({"consulta": {"archivo": ruta}})
        self.assertEqual(out2["estado"], "ok", out2.get("error"))
        rutas_resultados = [r["ruta"] for r in out2["resultados"]]
        self.assertNotIn(ruta, rutas_resultados)
        self.assertEqual(out2["total"], 1)
        self.assertIn("otro.png", out2["resultados"][0]["ruta_logica"])
        self.assertIn("galletas", out2["resultados"][0]["prompt"] or "")

    def test_consulta_archivo_fuera_de_raiz_rechazada(self):
        fuera = tempfile.mkdtemp(prefix="fuera-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(lambda: shutil.rmtree(fuera, ignore_errors=True))
        ruta = os.path.join(fuera, "otra.png")
        with open(ruta, "wb") as f:
            f.write(b"galletas")
        out = self.a.consultar({"consulta": {"archivo": ruta}})
        self.assertEqual(out["estado"], "error")
        self.assertEqual(out["error"]["codigo"], "raiz")

    def test_consulta_archivo_3d_rechazado(self):
        _fixture_gallery(self.generaciones, tipo="3d", job_id="a1b2c3d4e5f60003",
                         files=[("silla.glb", b"")])
        ruta = os.path.join(self.generaciones, "3d", "2026-11-28", "a1b2c3d4e5f60003", "silla.glb")
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        out2 = self.a.consultar({"consulta": {"archivo": ruta}})
        self.assertEqual(out2["estado"], "error")
        self.assertEqual(out2["error"]["codigo"], "entrada")

    def test_consulta_invalida(self):
        for datos in [{}, {"consulta": {}}, {"consulta": {"texto": ""}},
                      {"consulta": {"archivo": None}}, {"consulta": {"otra": 1}}]:
            out = self.a.consultar(datos)
            self.assertEqual(out["estado"], "error", datos)
            self.assertEqual(out["error"]["codigo"], "entrada", datos)

    def test_consulta_limite_y_umbral(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("a.png", b"galletas de manzana")])
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60002",
                         files=[("b.png", b"perros negros en la playa")])
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        out2 = self.a.consultar({"consulta": {"texto": "galletas"}, "limite": 1})
        self.assertEqual(out2["estado"], "ok")
        self.assertEqual(len(out2["resultados"]), 1)
        out3 = self.a.consultar({"consulta": {"texto": "galletas"}, "limite": 0})
        self.assertEqual(out3["estado"], "error")
        out4 = self.a.consultar({"consulta": {"texto": "galletas"}, "umbral": 1.5})
        self.assertEqual(out4["estado"], "error")

    # ── Filtros ────────────────────────────────────────────────────────────
    def test_filtro_modalidad(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("a.png", b"galletas de manzana")])
        _fixture_gallery(self.generaciones, tipo="video", job_id="a1b2c3d4e5f60002",
                         files=[("b.mp4", b"perros negros en la playa al amanecer")])
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        out2 = self.a.consultar({"consulta": {"texto": "perros"}, "modalidad": "video"})
        self.assertEqual(out2["estado"], "ok")
        self.assertEqual(out2["resultados"][0]["modalidad"], "video")
        out3 = self.a.consultar({"consulta": {"texto": "perros"}, "modalidad": ["imagen", "video"]})
        self.assertEqual(out3["estado"], "ok")
        self.assertTrue(out3["resultados"])
        self.assertEqual(out3["resultados"][0]["modalidad"], "video")
        out4 = self.a.consultar({"consulta": {"texto": "perros"}, "modalidad": "desconocido"})
        self.assertEqual(out4["estado"], "error")
        self.assertEqual(out4["error"]["codigo"], "entrada")

    def test_filtro_modelo_y_fecha(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("a.png", b"galletas de manzana")],
                         modelo={"id": "mlx-community/modelo-a", "familia": "Flux", "base": "base", "revision": "1"},
                         fecha="2026-11-20", terminada="2026-11-20 09:00:00")
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60002",
                         files=[("b.png", b"perros en el bosque")],
                         modelo={"id": "mlx-community/modelo-b", "familia": "SDXL", "base": "base", "revision": "2"},
                         fecha="2026-11-25", terminada="2026-11-25 09:00:00")
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        out2 = self.a.consultar({"consulta": {"texto": "perros"}, "modelo": "modelo-b"})
        self.assertEqual(out2["estado"], "ok")
        self.assertTrue(out2["resultados"])
        self.assertEqual(out2["resultados"][0]["modelo"]["id"], "mlx-community/modelo-b")
        out3 = self.a.consultar({"consulta": {"texto": "galletas"}, "desde": "2026-11-24"})
        self.assertEqual(out3["estado"], "ok")
        self.assertEqual(len(out3["resultados"]), 0)
        out4 = self.a.consultar({"consulta": {"texto": "galletas"}, "hasta": "2026-11-22"})
        self.assertEqual(out4["estado"], "ok")
        self.assertTrue(out4["resultados"])
        self.assertEqual(out4["resultados"][0]["fecha"], "2026-11-20")

    def test_filtro_fechario_desordenada(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("a.png", b"galletas")], fecha="2026-11-20", terminada="2026-11-20 09:00:00")
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        out2 = self.a.consultar({"consulta": {"texto": "galletas"}, "desde": "2026/13/99"})
        self.assertEqual(out2["estado"], "error")
        self.assertEqual(out2["error"]["codigo"], "entrada")

    # ── Incremental / errores / índice ─────────────────────────────────────
    def test_incremental_no_re_embed(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("a.png", b"galletas de manzana")])
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        self.assertEqual(out["total"], 1)
        llamadas_antes = len(self.servidor.llamadas)
        out2 = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out2["estado"], "ok")
        self.assertEqual(len(self.servidor.llamadas), llamadas_antes)
        # un segundo indexador no vuelve a mandar el artefacto al servicio
        idx = self._idx()
        self.assertEqual(len(idx["archivos"]), 1)

    def test_enlace_simbolo_sale_de_raiz(self):
        raiz = self._hacer_raiz_extra("enlace")
        destino = tempfile.mkdtemp(prefix="fuera-raiz-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(lambda: shutil.rmtree(destino, ignore_errors=True))
        _mime = _mime_de(".png")
        with open(os.path.join(destino, "real.png"), "wb") as f:
            f.write(b"galletas de manzana")
        os.symlink(os.path.join(destino, "real.png"), os.path.join(raiz, "enlace.png"))
        out = self.a.raíces_anadir({"ruta": raiz})
        self.assertEqual(out["estado"], "ok")
        self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        idx = self._idx()
        self.assertFalse(any(t.endswith("enlace.png") or t.endswith("real.png") for t in idx["archivos"]))

    def test_peso_y_secreto_excluidos(self):
        raiz = self._hacer_raiz_extra("expersi")
        with open(os.path.join(raiz, "modelo.gguf"), "wb") as f:
            f.write(b"x" * 1024)
        with open(os.path.join(raiz, "secreto.pem"), "wb") as f:
            f.write(b"-----BEGIN PRIVATE KEY-----")
        with open(os.path.join(raiz, "notas.png"), "wb") as f:
            f.write(b"galletas de manzana")
        out = self.a.raíces_anadir({"ruta": raiz})
        self.assertEqual(out["estado"], "ok")
        self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        idx = self._idx()
        rutas = set(idx["archivos"])
        self.assertFalse(any(t.endswith(".gguf") for t in rutas))
        self.assertFalse(any(t.endswith(".pem") for t in rutas))
        self.assertTrue(any(t.endswith("notas.png") for t in rutas))

    def test_servicio_caido_preserva_indice(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("a.png", b"galletas de manzana")])
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        self.servidor.fallo_http = 500
        # un archivo nuevo no debe perder el índice anterior
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60002",
                         files=[("b.png", b"perros negros")])
        out2 = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out2["estado"], "error")
        self.assertEqual(out2["error"]["codigo"], "servicio")
        idx = self._idx()
        # el índice anterior se preserva: el artefacto viejo permanece
        self.assertTrue(any(t.endswith("a.png") for t in idx["archivos"]))
        self.assertFalse(any(t.endswith("b.png") for t in idx["archivos"]))

    def test_bomba_de_medida_descarta_sin_embedding(self):
        from unittest import mock
        self.addCleanup(lambda: None)
        _fixture_gallery(self.generaciones, tipo="video", job_id="a1b2c3d4e5f60002",
                         files=[("grande.mp4", b"x" * 1024)])
        with mock.patch.object(self.a, "MAX_MEDIA_BYTES", 10):
            out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        self.assertEqual(out["total"], 1)
        idx = self._idx()
        self.assertTrue(any(e["codigo"] == "tamaño" for e in idx["errores"]))
        # el artefacto no tiene embedding
        rutas = list(idx["archivos"])
        self.assertEqual(len(rutas), 1)
        self.assertEqual(idx["archivos"][rutas[0]]["error"]["codigo"], "tamaño")

    def test_concurrencia_no_corrupto(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("a.png", b"galletas de manzana")])
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        self.servidor.llamadas.clear()
        resultados = []
        errores = []

        def worker():
            try:
                resultados.append(self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog)))
            except Exception as e:
                errores.append(e)

        hilos = [threading.Thread(target=worker) for _ in range(4)]
        for t in hilos:
            t.start()
        for t in hilos:
            t.join(20.0)
        self.assertEqual(errores, [])
        self.assertEqual(len(resultados), 4)
        for r in resultados:
            self.assertEqual(r["estado"], "ok", r.get("error"))
        idx = self._idx()
        self.assertEqual(len(idx["archivos"]), 1)

    def test_dedupe_por_realpath(self):
        raiz_a = self._hacer_raiz_extra("dedupe-a")
        sub = os.path.join(raiz_a, "sub")
        os.makedirs(sub)
        with open(os.path.join(sub, "mismo.png"), "wb") as f:
            f.write(b"galletas de manzana")
        raiz_b = sub
        self.a.raíces_anadir({"ruta": raiz_a})
        self.a.raíces_anadir({"ruta": raiz_b})
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        idx = self._idx()
        self.assertEqual(len(idx["archivos"]), 1)

    def test_borrar_indice(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("a.png", b"galletas de manzana")])
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        out2 = self.a.borrar()
        self.assertEqual(out2["estado"], "ok")
        self.assertTrue(out2["eliminado"])
        out3 = self.a.estado()
        self.assertEqual(out3["estado"], "ok")
        self.assertEqual(out3["archivos"]["total"], 0)

    def test_la_consulta_dice_de_cuando_es_el_indice(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("a.png", b"galletas de manzana")])
        self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        out = self.a.consultar({"consulta": {"texto": "manzana"}})
        self.assertEqual(out["estado"], "ok", out["error"])
        self.assertEqual(out["actualizado"], self.a.estado()["actualizado"])
        self.assertIsInstance(out["actualizado"], float)

    def test_una_carpeta_se_puede_nombrar_desde_la_casa(self):
        from unittest import mock
        raiz = self._hacer_raiz_extra("fotos-de-casa")
        with mock.patch.dict(os.environ, {"HOME": os.path.dirname(raiz)}):
            corta = "~/" + os.path.basename(raiz)
            self.assertIn(os.path.realpath(raiz), [r["ruta"] for r in self.a.raíces_anadir({"ruta": corta})["raíces"]])
            self.assertNotIn(os.path.realpath(raiz), [r["ruta"] for r in self.a.raíces_quitar({"ruta": corta})["raíces"]])

    # ── Zombie ─────────────────────────────────────────────────────────────
    def test_zombie_trabajo_se_marca_fallido(self):
        import subprocess as _sp
        proc = _sp.Popen([sys.executable, "-c", "pass"])
        proc.wait()

        class _FakeProc:
            pass

        fake = _FakeProc()
        fake.pid = proc.pid

        def lanzar(job_id):
            return fake

        out = self.a.indexar({}, lanzar=lanzar)
        self.assertEqual(out["estado"], "ok")
        self.a.estado()
        trabajo = self.a.trabajos.leer(out["job_id"])
        self.assertEqual(trabajo["estado"], "fallido")

    # ── app_api ────────────────────────────────────────────────────────────
    def test_app_api_despachar_artefactos(self):
        from unittest import mock
        from gestor_modelos import app_api, artefactos_busqueda as _a
        import io as _io
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("a.png", b"galletas de manzana")])
        real_indexar = _a.indexar

        def _indexar_sync(entrada, **kw):
            return real_indexar(entrada, ejecutar=lambda prog: _a._reindexar_artefactos(progreso=prog))

        with mock.patch.object(_a, "indexar", _indexar_sync):
            out = app_api.despachar(["artefactos", "indexar", "--json-stdin"],
                                   stdin=_io.StringIO("{}"))
            self.assertEqual(out["estado"], "ok", out.get("error"))
            out = app_api.despachar(["artefactos", "raices", "listar", "--json"])
            self.assertEqual(out["estado"], "ok")
            self.assertTrue(out["raíces"])
            out = app_api.despachar(["artefactos", "borrar", "--json"])
            self.assertEqual(out["estado"], "ok")
        # forma no admitida → error genérico de orden
        out = app_api.despachar(["artefactos", "inventario", "--json"])
        self.assertEqual(out["estado"], "error")

    # ── Bloqueantes ─────────────────────────────────
    def test_raices_no_mutan_permisos_carpeta_ajena(self):
        import stat as _stat
        raiz = self._hacer_raiz_extra("permisos")
        os.chmod(raiz, 0o755)
        modo_antes = _stat.S_IMODE(os.stat(raiz).st_mode)
        self.assertEqual(modo_antes, 0o755)
        out = self.a.raíces_anadir({"ruta": raiz})
        self.assertEqual(out["estado"], "ok")
        self.a.raíces_listar()
        self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        modo_despues = _stat.S_IMODE(os.stat(raiz).st_mode)
        self.assertEqual(modo_despues, 0o755, "no se debe ejecutar chmod sobre carpetas del usuario")
        modo_estado = _stat.S_IMODE(os.stat(self.a._dir_estado()).st_mode)
        self.assertEqual(modo_estado, 0o700)

    def test_enlaces_simbolicos_raiz_y_consulta_rechazados(self):
        raiz = self._hacer_raiz_extra("symraiz")
        fuera = tempfile.mkdtemp(prefix="sym-fuera-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(lambda: shutil.rmtree(fuera, ignore_errors=True))
        sub_fuera = os.path.join(fuera, "sub")
        os.makedirs(sub_fuera)
        img_fuera = os.path.join(fuera, "secreto.png")
        with open(img_fuera, "wb") as f:
            f.write(b"galletas de manzana")

        # 1) Raíz que es un symlink directo
        link_raiz = os.path.join(os.environ["GESTOR_PRUEBA"], "link-raiz-test")
        if os.path.lexists(link_raiz):
            os.unlink(link_raiz)
        os.symlink(fuera, link_raiz)
        self.addCleanup(lambda: os.unlink(link_raiz) if os.path.lexists(link_raiz) else None)
        out_r = self.a.raíces_anadir({"ruta": link_raiz})
        self.assertEqual(out_r["estado"], "error", "no debe aceptar una raíz symlink")

        # 2) Raíz hija a través de un padre symlink
        out_sub = self.a.raíces_anadir({"ruta": os.path.join(link_raiz, "sub")})
        self.assertEqual(out_sub["estado"], "error", "no debe aceptar una ruta con ancestro symlink")

        # 3) Añadir raíz real, meter un symlink hacia fuera y un dir symlink hacia fuera
        out_ok = self.a.raíces_anadir({"ruta": raiz})
        self.assertEqual(out_ok["estado"], "ok")
        link_img = os.path.join(raiz, "enlace_fuera.png")
        os.symlink(img_fuera, link_img)
        link_dir = os.path.join(raiz, "dir_fuera")
        os.symlink(fuera, link_dir)

        # Consulta por archivo sobre symlink directo hacia fuera
        out_c1 = self.a.consultar({"consulta": {"archivo": link_img}})
        self.assertEqual(out_c1["estado"], "error")
        self.assertEqual(out_c1["error"]["codigo"], "enlace")

        # Consulta por archivo a través de un subdirectorio symlink hacia fuera
        out_c2 = self.a.consultar({"consulta": {"archivo": os.path.join(link_dir, "secreto.png")}})
        self.assertEqual(out_c2["estado"], "error")
        self.assertEqual(out_c2["error"]["codigo"], "enlace")

        # Indexado con os.walk(followlinks=False): no entra en dir_fuera ni indexa secreto.png
        self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        idx = self._idx()
        self.assertFalse(any("secreto.png" in k or "enlace_fuera.png" in k for k in idx["archivos"]))

    def test_servicio_caido_con_archivo_modificado_preserva_indice(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("a.png", b"galletas de manzana")])
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        ruta = os.path.realpath(os.path.join(self.generaciones, "imagen", "2026-11-28", "a1b2c3d4e5f60001", "a.png"))
        emb_antes = list(self._idx()["archivos"][ruta]["embedding"])

        # Caída del servicio + modificación del archivo ya indexado
        self.servidor.fallo_http = 500
        with open(ruta, "wb") as f:
            f.write(b"perros negros modificados con otro tamano")
        out2 = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out2["estado"], "error")
        self.assertEqual(out2["error"]["codigo"], "servicio", f"esperado servicio, recibido {out2.get('error')}")
        idx_despues = self._idx()
        self.assertIn(ruta, idx_despues["archivos"])
        self.assertEqual(idx_despues["archivos"][ruta]["embedding"], emb_antes)

    def test_main_subproceso_usa_cerrojo_progreso_y_raices_explicitas(self):
        import contextlib as _cl
        from unittest import mock
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60001",
                         files=[("gal.png", b"galletas de manzana")])
        raiz_extra = self._hacer_raiz_extra("expl")
        with open(os.path.join(raiz_extra, "solo_extra.png"), "wb") as f:
            f.write(b"sol y luna")

        # 1) _main() debe adquirir _cerrojo()
        t = self.a.trabajos.registrar(self.a.TIPO_TRABAJO, {"fase": "aceptado", "raíces": [raiz_extra],
                                                            "raíces_explicitas": [raiz_extra]})
        cerrojo_usado = {"n": 0}
        real_cerrojo = self.a._cerrojo

        @_cl.contextmanager
        def _cerrojo_espia():
            cerrojo_usado["n"] += 1
            with real_cerrojo():
                yield

        with mock.patch.object(self.a, "_cerrojo", _cerrojo_espia), \
             mock.patch.object(sys, "argv", ["artefactos_busqueda", "indexar", t["id"]]):
            rc = self.a._main()
        self.assertEqual(rc, 0)
        self.assertGreaterEqual(cerrojo_usado["n"], 1, "_main() debe adquirir _cerrojo()")

        # 2) El trabajo actualizó progreso y respetó las raíces explícitas
        trabajo_final = self.a.trabajos.leer(t["id"])
        self.assertEqual(trabajo_final["estado"], "completado")
        self.assertGreaterEqual(trabajo_final["meta"]["progreso"]["hechos"], 1)
        idx = self._idx()
        self.assertTrue(any(k.endswith("solo_extra.png") for k in idx["archivos"]))
        self.assertFalse(any(k.endswith("gal.png") for k in idx["archivos"]),
                         "raíces explícitas no debe indexar la galería si no se pidió")

    def test_ocultos_excluidos_max_archivos_y_bomba_pixeles(self):
        import struct as _struct
        from unittest import mock
        raiz = self._hacer_raiz_extra("topes")
        # Ocultos (archivo y directorio)
        with open(os.path.join(raiz, ".oculto.png"), "wb") as f:
            f.write(b"oculto")
        os.makedirs(os.path.join(raiz, ".carpeta_oculta"))
        with open(os.path.join(raiz, ".carpeta_oculta", "dentro.png"), "wb") as f:
            f.write(b"dentro oculto")
        # 5 imágenes visibles normales
        for i in range(5):
            with open(os.path.join(raiz, f"img_{i}.png"), "wb") as f:
                f.write(f"imagen numero {i}".encode())
        # Bomba de píxeles PNG (cabecera IHDR válida de 50000x50000, < 64 bytes)
        bomba_png = b"\x89PNG\r\n\x1a\n" + _struct.pack(">I", 13) + b"IHDR" + _struct.pack(">II", 50000, 50000) + b"\x08\x02\x00\x00\x00"
        with open(os.path.join(raiz, "bomba.png"), "wb") as f:
            f.write(bomba_png)

        self.assertEqual(self.a.raíces_anadir({"ruta": raiz})["estado"], "ok")
        with mock.patch.object(self.a, "MAX_ARCHIVOS", 3):
            out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        idx = self._idx()
        rutas = list(idx["archivos"])
        self.assertFalse(any(".oculto.png" in r or ".carpeta_oculta" in r for r in rutas),
                         "archivos y directorios ocultos deben excluirse")
        sanos = [a for a in idx["archivos"].values() if not a.get("error")]
        self.assertLessEqual(len(sanos), 3, "MAX_ARCHIVOS debe limitar los archivos procesados")
        self.assertTrue(any(e.get("codigo") == "limite" for e in idx["errores"]),
                        "debe registrar error/aviso cuando se supera MAX_ARCHIVOS")

        # Verificar por separado la bomba de píxeles sin el corte de MAX_ARCHIVOS
        raiz2 = self._hacer_raiz_extra("bomba")
        with open(os.path.join(raiz2, "bomba.png"), "wb") as f:
            f.write(bomba_png)
        self.a.borrar()
        self.a.raíces_quitar({"ruta": raiz})
        self.assertEqual(self.a.raíces_anadir({"ruta": raiz2})["estado"], "ok")
        out2 = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out2["estado"], "ok")
        idx2 = self._idx()
        self.assertTrue(any(e.get("codigo") == "tamaño" for e in idx2["errores"]),
                        "una bomba de píxeles PNG debe rechazarse con código tamaño")

    def test_embeddinggemma_v1_task_query_ventanas_y_contrato(self):
        # 1) URL con /v1 debe resolver a /embed sin 404
        with _entorno_fake(self.url + "/v1"):
            _fixture_gallery(self.generaciones, tipo="audio_voz", job_id="a1b2c3d4e5f60001",
                             files=[("charla.wav", b"receta cocina")],
                             prompt="charla cocina", duracion_s=95.0, fecha="2026-11-20")
            _fixture_gallery(self.generaciones, tipo="video", job_id="a1b2c3d4e5f60002",
                             files=[("clip.mp4", b"bosque verde")],
                             prompt="bosque", duracion_s=70.0, fecha="2026-11-25")
            out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
            self.assertEqual(out["estado"], "ok", out.get("error"))

            # Verificar ventanas de audio (30s, solape 5s) y vídeo (32s, lote 1)
            entradas_audio = []
            lotes_video = []
            for ll in self.servidor.llamadas:
                for inp in ll["inputs"]:
                    if isinstance(inp, dict) and "audio" in inp:
                        entradas_audio.append(inp["audio"])
                if all(isinstance(inp, dict) and "video" in inp for inp in ll["inputs"]):
                    lotes_video.append(ll["n"])
            self.assertGreater(len(entradas_audio), 1, "audio largo debe trocearse en ventanas de 30s")
            self.assertIn("start", entradas_audio[0])
            self.assertIn("end", entradas_audio[0])
            self.assertTrue(lotes_video and all(n == 1 for n in lotes_video),
                            "vídeo debe enviarse en lotes de 1")

            # 2) Consulta texto usa task="query" y sin prefijo manual duplicado
            self.servidor.llamadas.clear()
            out_q = self.a.consultar({"consulta": {"texto": "receta cocina tramo_75"}})
            self.assertEqual(out_q["estado"], "ok", out_q.get("error"))
            self.assertTrue(self.servidor.llamadas)
            ult = self.servidor.llamadas[-1]
            self.assertEqual(ult["task"], "query", "consulta texto debe enviar task='query'")
            inp0 = ult["inputs"][0]
            texto_enviado = inp0["text"] if isinstance(inp0, dict) else inp0
            self.assertFalse(str(texto_enviado).startswith("task:"),
                             "no debe anteponer manualmente el prefijo task:")
            # El tramo ganador en 75s corresponde al minuto 1
            audio_res = [r for r in out_q["resultados"] if r["modalidad"] == "audio"]
            self.assertTrue(audio_res)
            self.assertEqual(audio_res[0]["minuto"], 1)

        # 3) Consultar con servicio caído devuelve error tipado "servicio"
        self.servidor.fallo_http = 500
        out_fail = self.a.consultar({"consulta": {"texto": "receta cocina"}})
        self.assertEqual(out_fail["estado"], "error", "consultar no debe silenciar fallos del servicio")
        self.assertEqual(out_fail["error"]["codigo"], "servicio")
        self.servidor.fallo_http = None

        # 4) Desempate por fecha DESCENDENTE y filtro desde excluye fecha=None
        self.a.borrar()
        raiz_extra = self._hacer_raiz_extra("sinfecha")
        with open(os.path.join(raiz_extra, "extra.png"), "wb") as f:
            f.write(b"mismo texto exacto")
        self.a.raíces_anadir({"ruta": raiz_extra})
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60010",
                         files=[("vieja.png", b"mismo texto exacto")], fecha="2026-11-10")
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60011",
                         files=[("nueva.png", b"mismo texto exacto")], fecha="2026-11-28")
        self.assertEqual(self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))["estado"], "ok")
        out_ord = self.a.consultar({"consulta": {"texto": "mismo texto exacto"}, "modalidad": "imagen", "desde": "2026-11-01"})
        self.assertEqual(out_ord["estado"], "ok")
        # extra.png (fecha=None) debe excluirse cuando hay filtro desde
        self.assertFalse(any(r["fecha"] is None for r in out_ord["resultados"]),
                         "filtro desde debe excluir artefactos sin fecha")
        fechas = [r["fecha"] for r in out_ord["resultados"]]
        self.assertEqual(fechas, ["2026-11-28", "2026-11-10"], "el desempate por fecha debe ser descendente")

        # 5) borrar() limpia el índice pero conserva raices.json
        out_del = self.a.borrar()
        self.assertEqual(out_del["estado"], "ok")
        raices_despues = [r["ruta"] for r in self.a.raíces_listar()["raíces"]]
        self.assertIn(os.path.realpath(raiz_extra), raices_despues,
                      "borrar() no debe eliminar las raíces extra del usuario")


    # ── Ronda final ────────────────────────────────────
    def test_ronda_final_ambito_artefactos_delegado(self):
        from unittest import mock
        from gestor_modelos import busqueda_semantica, artefactos_busqueda as _art
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60071",
                         files=[("galletas.png", b"galletas de manzana con avena")],
                         prompt="galletas de manzana con avena")
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok", out.get("error"))
        llamadas_estado = []
        estado_real = _art.estado

        def _spy():
            llamadas_estado.append(1)
            return estado_real()

        with mock.patch.object(_art, "estado", _spy):
            salida = busqueda_semantica.buscar({"consulta": "galletas de manzana",
                                                "ambitos": ["artefactos"], "limite": 5})
        self.assertIsNone(salida["error"], salida.get("error"))
        self.assertEqual(salida["modo"], "semantico", salida.get("modo"))
        self.assertEqual(llamadas_estado, [1], "buscar debe delegar el estado en artefactos_busqueda")
        self.assertTrue(salida["resultados"], salida)
        self.assertIn("galletas.png", salida["resultados"][0]["titulo"])
        for r in salida["resultados"]:
            self.assertEqual(r["ambito"], "artefactos")
            self.assertEqual(r["ambitos"], ["artefactos"])
            for k in ("id", "titulo", "puntuacion", "procedencia", "fragmento", "facetas"):
                self.assertIn(k, r, f"clave ausente: {k}")
        self.assertIn(salida["resultados"][0]["facetas"].get("modalidad"), ("imagen",),
                      "la faceta de modalidad debe venir del índice de artefactos")

    def test_ronda_final_ambito_artefactos_aviso_sin_indice(self):
        from gestor_modelos import busqueda_semantica
        out = busqueda_semantica.buscar({"consulta": "galletas", "ambitos": ["artefactos"], "limite": 5})
        self.assertIsNone(out["error"], out.get("error"))
        self.assertEqual(out["resultados"], [])
        self.assertIsNotNone(out["aviso"], "el índice ausente debe generar un aviso honesto")

    def test_ronda_final_video_un_embedding_uniforme(self):
        _fixture_gallery(self.generaciones, tipo="video", job_id="a1b2c3d4e5f60072",
                         files=[("largo.mp4", b"bosque de pino")], prompt="bosque de pino",
                         duracion_s=95.0, fecha="2026-11-24")
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok", out.get("error"))
        llamadas_video = [ll for ll in self.servidor.llamadas
                          if any(isinstance(i, dict) and "video" in i for i in ll["inputs"])]
        # un único lote con UN solo input de vídeo (el vídeo entero como un embedding uniforme)
        self.assertEqual(len(llamadas_video), 1,
                         f"vídeo largo debe enviarse como un solo embedding, no troceado: {llamadas_video}")
        lote = llamadas_video[0]
        self.assertEqual(lote["n"], 1)
        self.assertEqual(len(lote["inputs"]), 1)
        entrada = lote["inputs"][0]
        self.assertTrue(isinstance(entrada, dict) and isinstance(entrada.get("video"), str),
                        f"vídeo debe enviarse como {str(entrada)!r}, no como dict con src/start/end")
        self.assertEqual(lote.get("video_max_frames"), 114)
        self.assertEqual(lote.get("video_overflow"), "uniform")
        # el índice no guarda vectores por tramo ni minuto fingido: tramos None
        idx = self._idx()
        arq = [a for a in idx["archivos"].values() if a.get("modalidad") == "video"]
        self.assertEqual(len(arq), 1)
        self.assertFalse(arq[0].get("tramos"), "el vídeo no debe guardar vectores por tramo")
        self.assertIsNone(arq[0].get("minuto"), "el vídeo no tiene minuto honesto con embedding uniforme")

    def test_ronda_final_servidor_falso_rechaza_video_dict(self):
        # El servidor falso debe rechazar {"video":{src,start,end}} (forma vieja):
        # si el código siguiera enviando ese formato, el índice fallaría y la prueba no pasaría.
        import urllib.request
        import json as _json
        ruta = os.path.join(self.generaciones, "largo.mp4")
        cuerpo = {"inputs": [{"video": {"src": ruta, "start": 0.0, "end": 32.0}}], "dimensions": 16}
        req = urllib.request.Request(self.url + "/embed", data=_json.dumps(cuerpo).encode(),
                                     method="POST",
                                     headers={"Content-Type": "application/json"})
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            urllib.request.urlopen(req, timeout=5)
        self.assertEqual(ctx.exception.code, 400)

    def test_ronda_final_env_media_excluida(self):
        self.assertTrue(self.a.es_secreto(".env.png"), ".env* con extensión de medio es secreto")
        self.assertTrue(self.a.es_secreto(".env.mp4"), ".env* con extensión de vídeo es secreto")
        self.assertTrue(self.a.es_secreto(".env.glb"), ".env* con extensión 3D es secreto")
        self.assertFalse(self.a.es_secreto("normal.png"))

    def test_ronda_final_http_error_cerrado(self):
        from urllib.error import HTTPError
        self.servidor.fallo_http = 500
        try:
            with self.assertRaises(HTTPError) as ctx:
                self.a._pedir_embed(self.url, {"inputs": ["texto"], "dimensions": 16}, 5)
            err = ctx.exception
            self.assertTrue(err.fp.closed, "el HTTPError no debe dejar el socket abierto (ResourceWarning)")
        finally:
            self.servidor.fallo_http = None

    def test_ronda_final_indice_pruned_servicio_caido(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60073",
                         files=[("a.png", b"galletas de manzana")], fecha="2026-11-28")
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok")
        carpeta = os.path.join(self.generaciones, "imagen", "2026-11-28", "a1b2c3d4e5f60073")
        ruta_a = os.path.join(carpeta, "a.png")
        # se borra el archivo, aparece una generación nueva y el servicio cae antes del reindexado
        os.remove(ruta_a)
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60076",
                         files=[("b.png", b"perros negros")], fecha="2026-11-29")
        self.servidor.fallo_http = 500
        out2 = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out2["estado"], "error", "servicio caído debe propagar el fallo")
        idx = self._idx()
        self.assertFalse(any(t.endswith("a.png") for t in idx["archivos"]),
                         "el índice no debe conservar registros cuyos archivos ya no existen")
        self.assertFalse(any(t.endswith("b.png") for t in idx["archivos"]),
                         "el servicio caído no debe indexar lo nuevo")

    def test_ronda_final_indexar_stdin_opcional(self):
        from unittest import mock
        from gestor_modelos import app_api, artefactos_busqueda as _a
        import io as _io
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60074",
                         files=[("a.png", b"galletas de manzana")])
        real_indexar = _a.indexar

        def _indexar_sync(entrada, **kw):
            return real_indexar(entrada, ejecutar=lambda prog: _a._reindexar_artefactos(progreso=prog))

        with mock.patch.object(_a, "indexar", _indexar_sync):
            out = app_api.despachar(["artefactos", "indexar", "--json-stdin"],
                                    stdin=_io.StringIO(""))
            self.assertEqual(out["estado"], "ok", out.get("error"))
            out = app_api.despachar(["artefactos", "indexar", "--json-stdin"],
                                    stdin=_io.StringIO("   "))
            self.assertEqual(out["estado"], "ok", out.get("error"))

    def test_ronda_final_modelo_base_nombre_filtro(self):
        _fixture_gallery(self.generaciones, tipo="imagen", job_id="a1b2c3d4e5f60075",
                         files=[("a.png", b"galletas de manzana")],
                         modelo={"id": "mlx-community/modelo-a", "familia": "Flux",
                                 "base": "base-rara", "nombre": "Galleta Pro", "revision": "1"},
                         fecha="2026-11-20")
        out = self.a.indexar({}, ejecutar=lambda prog: self.a._reindexar_artefactos(progreso=prog))
        self.assertEqual(out["estado"], "ok", out.get("error"))
        out2 = self.a.consultar({"consulta": {"texto": "galletas"}, "modelo": "base-rara"})
        self.assertEqual(out2["estado"], "ok", out2.get("error"))
        self.assertTrue(out2["resultados"], "filtro modelo sobre base debe coincidir")
        out3 = self.a.consultar({"consulta": {"texto": "galletas"}, "modelo": "Galleta Pro"})
        self.assertEqual(out3["estado"], "ok", out3.get("error"))
        self.assertTrue(out3["resultados"], "filtro modelo sobre nombre debe coincidir")


if __name__ == "__main__":

    unittest.main()

# portabilidad: fixture sintético — valores de mentira para las pruebas de redacción.
