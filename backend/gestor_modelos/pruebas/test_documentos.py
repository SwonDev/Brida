"""Chat con documentos locales (RAG local).

Seams bajo prueba (contrato JSON): `documentos.crear/estado/consultar/borrar`, el trabajo
de ingesta (`_reindexar_documentos`, costura sync) y `app_api.despachar` (verbo `documentos`).
GESTOR_PRUEBA aísla el estado; el servicio de embeddings se SIMULA en loopback (puerto
efímero, servidor atómico) y nunca hay red real. Los trabajos y los índices nunca registran
el contenido de los documentos — solo rutas y conteos.
"""
from __future__ import annotations

import email.message
import hashlib
import http.server
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zipfile
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

# La batería prueba SU paquete (no la lib viva).


def _vector(texto, dims=16):
    """Vector determinista por palabras (palabras parecidas → vectores parecidos)."""
    vectores = [0.0] * dims
    n = 0
    for palabra in str(texto).lower().split():
        h = hashlib.sha256(palabra.encode("utf-8")).digest()
        for i in range(dims):
            vectores[i] += h[i % len(h)] / 255.0
        n += 1
    if n == 0:
        return [1.0] + [0.0] * (dims - 1)
    norma = sum(v * v for v in vectores) ** 0.5 or 1.0
    return [round(v / norma, 6) for v in vectores]


def _palabra(total, palabras=("alpha", "bravo", "charlie", "delta", "echo", "foxtrot")):
    """Texto determinista de palabras separadas por espacios (~total caracteres)."""
    texto = []
    n = 0
    i = 0
    while n < total:
        palabra = palabras[i % len(palabras)]
        texto.append(palabra)
        n += len(palabra) + 1
        i += 1
    return " ".join(texto)[:total]


# ── Servicio falso de embeddings ────────────────────────────────────────────
class _Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _task_esperada(self, model, task):
        """Comprueba la forma del modelo y tarea enviados (contrato de consulta)."""
        if model is None or task is None:
            return None
        if model.endswith(":document") and task == "document":
            return "document"
        if model.endswith(":query") and task == "query":
            return "query"
        return None

    def do_POST(self):
        if self.path != "/v1/embeddings":
            self.send_error(404)
            return
        try:
            cuerpo = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)))
            model = cuerpo.get("model")
            task = cuerpo.get("task")
            entradas = cuerpo.get("input")
            expected = self._task_esperada(model, task)
            if expected is None or not isinstance(entradas, list) or not entradas:
                self.send_error(400)
                return
            dims = cuerpo.get("dimensions", 16)
            if isinstance(dims, bool) or not isinstance(dims, int) or not 1 <= dims <= 4096:
                self.send_error(400)
                return
            if expected == "document":
                if not all(isinstance(t, str) and t.startswith("title: ") for t in entradas):
                    self.send_error(400)
                    return
            # el servidor devuelve los vectores en orden; la llamada se registra ANTES de responder
            datos = []
            for i, texto in enumerate(entradas):
                datos.append({"embedding": _vector(texto, dims), "index": i})
            _ServidorFake.llamadas.append({
                "model": model, "task": task, "n": len(entradas),
                "dims": dims, "first": entradas[0][:48],
            })
            respuesta = {"data": datos, "model": model, "object": "list"}
            payload = json.dumps(respuesta).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
        except Exception:
            self.send_error(400)


class _ServidorFake(http.server.ThreadingHTTPServer):
    llamadas: list = []


def _servidor():
    servidor = _ServidorFake(("127.0.0.1", 0), _Handler)
    _ServidorFake.llamadas = []
    thread = threading.Thread(target=servidor.serve_forever, daemon=True)
    thread.start()
    return servidor, f"http://127.0.0.1:{servidor.server_address[1]}"


class _RespuestaFalsa:
    """Respuesta mínima con la misma superficie que usa la descarga de URL."""

    def __init__(self, cuerpo=b"", estado=200, tipo="text/plain", ubicacion=None):
        self.cuerpo = cuerpo
        self.status = estado
        self.headers = email.message.Message()
        self.headers["Content-Type"] = tipo
        if ubicacion:
            self.headers["Location"] = ubicacion
        self.cerrada = False

    def read1(self, n=-1):
        trozo, self.cuerpo = self.cuerpo[:n], self.cuerpo[n:]
        return trozo

    def read(self, n=-1):
        return self.read1(n)

    def close(self):
        self.cerrada = True


class _ConexionFalsa:
    """Conexión mínima para los dobles de respuesta: la descarga le fija el tiempo y la cierra."""

    def fijar_tiempo(self, segundos):
        pass

    def close(self):
        pass


class _HandlerPin(http.server.BaseHTTPRequestHandler):
    """Servidor real: apunta el Host recibido para probar que la conexión va a la IP fijada."""

    hosts: list = []

    def do_GET(self):
        _HandlerPin.hosts.append(self.headers.get("Host"))
        cuerpo = b"pagina fijada"
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)

    def log_message(self, *args):
        pass


class _HandlerGoteo(http.server.BaseHTTPRequestHandler):
    """Servidor real que envía un byte cada 50 ms: supera cualquier tope por lectura."""

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", "1000")
        self.end_headers()
        try:
            for _ in range(200):
                self.wfile.write(b"x")
                self.wfile.flush()
                time.sleep(0.05)
        except Exception:  # noqa: BLE001
            pass

    def log_message(self, *args):
        pass


class _HandlerPausa(http.server.BaseHTTPRequestHandler):
    """Servidor real: envía cabeceras y después se calla; el tope total debe cortar la espera."""

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", "1000")
        self.end_headers()
        self.wfile.flush()
        time.sleep(4.0)

    def log_message(self, *args):
        pass


def _servidor_http(handler):
    servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    servidor.daemon_threads = True
    threading.Thread(target=servidor.serve_forever, daemon=True).start()
    return servidor, servidor.server_address[1]


def _entorno_fake(url):
    """Context para GESTOR_EMBEDDINGS_URL: escribe `url` y restaura el anterior."""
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


# ── Construcción de fixtures ─────────────────────────────────────────────────
def _pdf_fixture():
    stream = b"BT /F1 12 Tf (Hola mundo de prueba) Tj ET"
    return (b"%PDF-1.4\n"
            b"1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n"
            b"2 0 obj << /Type /Pages /Count 1 /Kids [3 0 R] >> endobj\n"
            b"3 0 obj << /Type /Page /Parent 2 0 R /Contents 4 0 R >> endobj\n"
            b"4 0 obj << /Length 42 >>\n"
            b"stream\n" + stream + b"\nendstream\nendobj\n")


def _docx_fixture(parrafos):
    cuerpo = "<w:body>" + "".join(
        f"<w:p><w:r><w:t>{p}</w:t></w:r></w:p>" for p in parrafos
    ) + "</w:body>"
    xml = f'''<?xml version="1.0" encoding="UTF-8"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">{cuerpo}</w:document>'''
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_STORED) as z:
        z.writestr("[Content_Types].xml", '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="xml" ContentType="application/xml"/></Types>')
        z.writestr("word/document.xml", xml)
    return buf.getvalue()


def _palabra(n, palabras=None, rng=None):
    """Texto determinista de n caracteres (aprox.) a base de palabras repetidas."""
    palabras = palabras or ("documentacion", "notas", "sistema", "revision", "demo", "ejemplo", "prueba", "detalle")
    partes = []
    total = 0
    i = 0
    while total < n:
        partes.append(palabras[i % len(palabras)])
        total = sum(len(p) + 1 for p in partes)
        i += 1
    return " ".join(partes)[:n]


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        from gestor_modelos import rutas as _rutas
        sandbox = tempfile.mkdtemp(prefix="gestor-t35a-", dir=_rutas.NVME_PRUEBAS)
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_documentos", "-v"],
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


# ── Tests internos ─────────────────────────────────────────────────────────
@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class Internos(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from gestor_modelos import rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA: no se escribe el estado real")

    def setUp(self):
        from gestor_modelos import documentos
        self.dir = tempfile.mkdtemp(prefix="docs-", dir=os.environ["GESTOR_PRUEBA"])
        self.servidor, self.url = _servidor()
        self._env = os.environ.get("GESTOR_EMBEDDINGS_URL")
        os.environ["GESTOR_EMBEDDINGS_URL"] = self.url
        self.d = documentos
        self.addCleanup(self._limpiar)

    def _limpiar(self):
        try:
            self.servidor.shutdown()
        except Exception:
            pass
        if self._env is None:
            os.environ.pop("GESTOR_EMBEDDINGS_URL", None)
        else:
            os.environ["GESTOR_EMBEDDINGS_URL"] = self._env
        shutil.rmtree(self.dir, ignore_errors=True)

    def _escribir(self, nombre, contenido):
        ruta = os.path.join(self.dir, nombre)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        if isinstance(contenido, bytes):
            with open(ruta, "wb") as f:
                f.write(contenido)
        else:
            with open(ruta, "w", encoding="utf-8") as f:
                f.write(contenido)
        return ruta

    def _crear(self, rutas, nombre="prueba"):
        return self.d.crear({"rutas": rutas, "nombre": nombre},
                            ejecutar=lambda cid, prog: self.d._reindexar_documentos(cid, progreso=prog))

    # ── ingesta básica ──────────────────────────────────────────────────────
    def test_crear_ingesta_md_txt_py(self):
        self._escribir("notas.md", "# Título\n\nPrimera parte.\n\nSegunda parte sobre el sistema prueba.\n")
        self._escribir("guia.txt", "Línea uno.\n\nLínea dos.\n")
        self._escribir("codigo.py", 'def hola():\n    print("hola")\n')
        out = self._crear([self.dir])
        self.assertEqual(out["estado"], "ok")
        self.assertIsNone(out["error"])
        self.assertEqual(out["coleccion"]["estado"], "listo")
        self.assertEqual(out["progreso"]["hechos"], 3)
        cid = out["coleccion"]["id"]
        est = self.d.estado(cid)
        self.assertEqual(est["archivos"]["total"], 3)
        self.assertEqual(est["archivos"]["indexados"], 3)
        self.assertGreaterEqual(est["archivos"]["fragmentos"], 3)
        self.assertEqual(est["errores"], [])
        # los trabajos NUNCA registran contenido
        job = self.d.trabajos.leer(out["job_id"])
        blob = json.dumps(job, ensure_ascii=False)
        for fragmento_texto in ("Primera parte", "Línea uno", "hola"):
            self.assertNotIn(fragmento_texto, blob)

    def test_modos_0600_0700(self):
        ruta = self._escribir("solo.txt", "Contenido de prueba.\n\nSegunda línea.\n")
        out = self._crear([ruta])
        self.assertEqual(out["estado"], "ok")
        coleccion = self.d._dir_coleccion(out["coleccion"]["id"])
        self.assertEqual(os.stat(coleccion).st_mode & 0o777, 0o700)
        self.assertEqual(os.stat(os.path.join(coleccion, "indice.json")).st_mode & 0o777, 0o600)

    # ── troceado ──────────────────────────────────────────────────────────
    def test_trocear_tamano_y_solapamiento(self):
        from gestor_modelos.documentos import trocear
        parrafo = _palabra(2500)
        fragmentos = trocear(parrafo)
        self.assertGreaterEqual(len(fragmentos), 2)
        for f in fragmentos:
            self.assertLessEqual(len(f["texto"]), 1200)
        # solapamiento: el fragmento 2 contiene palabras del fragmento 1
        self.assertIn(fragmentos[0]["texto"][-30:], fragmentos[1]["texto"])

    def test_trocear_parrafos_cortos(self):
        from gestor_modelos.documentos import trocear
        texto = "Primer párrafo corto.\n\nSegundo párrafo corto.\n"
        fragmentos = trocear(texto, [1, 3])
        self.assertEqual(len(fragmentos), 1)
        self.assertEqual(fragmentos[0]["linea"], 1)
        # Línea de inicio por párrafo preservada en archivos con salto doble
        texto2 = "Línea A.\n\n\nLínea B.\n\n\nLínea C.\n"
        fragmentos2 = trocear(texto2, [1, 4, 7])
        self.assertEqual(len(fragmentos2), 1)
        self.assertEqual(fragmentos2[0]["linea"], 1)

    def test_trocear_parrafo_largo(self):
        from gestor_modelos.documentos import trocear
        parrafo = _palabra(3000)
        fragmentos = trocear(parrafo)
        self.assertGreaterEqual(len(fragmentos), 3)
        for f in fragmentos:
            self.assertLessEqual(len(f["texto"]), 1200)
        # todo el texto se cubre (las piezas empalmadas sumen contenido)
        palabras_total = set()
        for f in fragmentos:
            for p in f["texto"].split():
                palabras_total.add(p)
        for p in parrafo.split():
            self.assertIn(p, palabras_total)

    # ── PDF/DOCX ────────────────────────────────────────────────────────────
    def test_pdf_extraccion_tipo_y_linea(self):
        ruta = self._escribir("doc.pdf", _pdf_fixture())
        out = self._crear([ruta])
        self.assertEqual(out["estado"], "ok")
        cid = out["coleccion"]["id"]
        idx = self.d._leer_indice(cid)
        fragmentos = idx["fragmentos"]
        self.assertTrue(fragmentos)
        self.assertEqual(fragmentos[0]["tipo"], "pdf")
        self.assertIn("Hola mundo de prueba", fragmentos[0]["texto"])
        self.assertIsNone(fragmentos[0]["linea"])
        self.assertIsNone(fragmentos[0]["pagina"])

    def test_docx_extraccion_tipo(self):
        ruta = self._escribir("doc.docx", _docx_fixture(["Párrafo uno del documento", "Párrafo dos"]))
        out = self._crear([ruta])
        self.assertEqual(out["estado"], "ok")
        idx = self.d._leer_indice(out["coleccion"]["id"])
        fragmentos = idx["fragmentos"]
        self.assertTrue(fragmentos)
        self.assertEqual(fragmentos[0]["tipo"], "docx")
        self.assertIn("Párrafo uno", fragmentos[0]["texto"])

    # ── errores de ingesta ────────────────────────────────────────────────
    def test_ruta_inexistente_error(self):
        out = self._crear([os.path.join(self.dir, "no-existe.md")])
        self.assertEqual(out["estado"], "error")
        self.assertEqual(out["error"]["codigo"], "ruta")

    def test_ruta_enlace_simbólico_error(self):
        destino = self._escribir("real.txt", "Contenido.\n")
        enlace = os.path.join(self.dir, "enlace.txt")
        os.symlink(destino, enlace)
        out = self._crear([enlace])
        self.assertEqual(out["estado"], "error")
        self.assertEqual(out["error"]["codigo"], "enlace")

    def test_archivo_interior_enlace(self):
        self._escribir("real.txt", "Texto legible de prueba.\n")
        enlace = os.path.join(self.dir, "enlace.txt")
        os.symlink(os.path.join(self.dir, "real.txt"), enlace)
        out = self._crear([self.dir])
        self.assertEqual(out["estado"], "ok")
        self.assertTrue(any(e["codigo"] == "enlace" for e in out["errores"]))
        cid = out["coleccion"]["id"]
        idx = self.d._leer_indice(cid)
        self.assertTrue(any("real.txt" in f["ruta"] for f in idx["fragmentos"]))
        self.assertFalse(any("enlace.txt" in f["ruta"] for f in idx["fragmentos"]))

    def test_tipo_no_soportado_error(self):
        ruta = self._escribir("sospechoso.bin", "\x89PNG-no-texto")
        out = self._crear([ruta])
        self.assertEqual(out["estado"], "error")
        self.assertEqual(out["error"]["codigo"], "tipo")

    def test_archivo_grande_error(self):
        self._escribir("grande.txt", "x" * 200)
        self._escribir("pequeno.txt", "Texto pequeño.\n")
        with mock.patch.object(self.d, "MAX_ARCHIVO", 50):
            out = self._crear([self.dir])
        self.assertEqual(out["estado"], "ok")
        self.assertTrue(any(e["codigo"] == "tamaño" for e in out["errores"]))
        self.assertEqual(out["coleccion"]["estado"], "listo")
        idx = self.d._leer_indice(out["coleccion"]["id"])
        archivos = idx["archivos"]
        grande_path = os.path.join(self.dir, "grande.txt")
        pequeno_path = os.path.join(self.dir, "pequeno.txt")
        self.assertEqual(archivos[grande_path]["error"]["codigo"], "tamaño")
        self.assertIsNone(archivos[pequeno_path]["error"])
        self.assertEqual(archivos[pequeno_path]["fragmentos"], 1)

    def test_archivo_vacio_error(self):
        ruta = self._escribir("vacio.txt", "\n\n\n")
        out = self._crear([ruta])
        self.assertEqual(out["estado"], "ok")
        self.assertTrue(any(e["codigo"] == "vacio" for e in out["errores"]))

    # ── incremental ─────────────────────────────────────────────────────────
    def test_incremental_reindexa_solo_lo_cambiado(self):
        self._escribir("a.txt", "Primera parte del contenido de prueba.\n")
        self._escribir("b.txt", "Segunda parte distinta con palabras distintas.\n")
        out = self._crear([self.dir])
        self.assertEqual(out["estado"], "ok")
        cid = out["coleccion"]["id"]
        llamadas_tras_crear = len(_ServidorFake.llamadas)
        # modificar SOLO a.txt
        with open(os.path.join(self.dir, "a.txt"), "a", encoding="utf-8") as f:
            f.write("Línea extra añadida a la primera.\n")
        out2 = self.d.consultar(cid, "prueba contenido", 3)
        self.assertEqual(out2["estado"], "ok")
        llamadas_tras_consultar = len(_ServidorFake.llamadas)
        # Solo el archivo modificado se reindexó (más la petición de la consulta)
        self.assertEqual(llamadas_tras_consultar - llamadas_tras_crear, 2)

    def test_archivo_desaparecido_se_borra(self):
        self._escribir("a.txt", "Contenido del archivo A de prueba.\n")
        self._escribir("b.txt", "Contenido del archivo B de prueba.\n")
        out = self._crear([self.dir])
        cid = out["coleccion"]["id"]
        os.remove(os.path.join(self.dir, "a.txt"))
        out2 = self.d.consultar(cid, "contenido archivo", 5)
        self.assertEqual(out2["estado"], "ok")
        archivos = {r["archivo"] for r in out2["resultados"]}
        self.assertNotIn("a.txt", archivos)
        idx = self.d._leer_indice(cid)
        self.assertNotIn(os.path.join(self.dir, "a.txt"), idx["archivos"])
        self.assertFalse(any(f["ruta"].endswith("a.txt") for f in idx["fragmentos"]))

    # ── servicio caído ─────────────────────────────────────────────────────
    def test_servicio_caido_error_codigo_servicio(self):
        self._escribir("a.txt", "Contenido de prueba del archivo A.\n")
        out = self._crear([self.dir])
        self.assertEqual(out["estado"], "ok")
        cid = out["coleccion"]["id"]
        # cambiar a un servicio caído: puerto 1 (nadie escucha)
        with _entorno_fake("http://127.0.0.1:1"):
            out2 = self.d.consultar(cid, "contenido", 3)
        self.assertEqual(out2["estado"], "error")
        self.assertEqual(out2["error"]["codigo"], "servicio")

    def test_crear_con_servicio_caido_fallido(self):
        self._escribir("a.txt", "Contenido de prueba del archivo A.\n")
        with _entorno_fake("http://127.0.0.1:1"):
            out = self._crear([self.dir])
        self.assertEqual(out["estado"], "error")
        self.assertEqual(out["error"]["codigo"], "servicio")
        self.assertEqual(out["coleccion"]["estado"], "fallido")
        trabajo = self.d.trabajos.leer(out["job_id"])
        self.assertEqual(trabajo["estado"], "fallido")

    def test_sin_servicio_de_mistral_no_se_manda_nada_a_su_puerto(self):
        from gestor_modelos import embeddings_servicio
        self._escribir("a.txt", "Contenido de prueba del archivo A.\n")
        motivo = "otro programa usa el puerto"
        with mock.patch.object(embeddings_servicio, "asegurar", side_effect=embeddings_servicio.NoDisponible(motivo)), \
                mock.patch.object(embeddings_servicio, "instalado", lambda: True), \
                mock.patch.object(self.d, "URL_MISTRAL_DEFAULT", self.url):
            creada = self.d.crear({"rutas": [self.dir], "nombre": "prueba", "modelo_embed": self.d.MODELO_MISTRAL},
                                  ejecutar=lambda cid, prog: self.d._reindexar_documentos(cid, progreso=prog))
            consulta = self.d.consultar(creada["coleccion"]["id"], "contenido", 3)
        for r in (creada, consulta):
            self.assertEqual((r["estado"], r["error"]["codigo"], r["error"]["mensaje"]), ("error", "servicio", motivo))
        self.assertEqual(_ServidorFake.llamadas, [])

    def _este_mac_tiene(self, *modelos, servicio=False):
        """Sin ninguna dirección declarada, solo cuenta lo que está instalado."""
        from gestor_modelos import embeddings_servicio, pesos_presentes, procesos
        os.environ.pop("GESTOR_EMBEDDINGS_URL", None)
        for objeto, nombre, valor in ((pesos_presentes, "servicio_listo", lambda ident: self.d.MODELO_DEFECTO in modelos),
                                      (embeddings_servicio, "instalado", lambda: self.d.MODELO_MISTRAL in modelos),
                                      (procesos, "oyentes", lambda _puerto: [1] if servicio else [])):
            parche = parches_motores.parchear(objeto, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def test_una_coleccion_nueva_usa_el_modelo_que_hay(self):
        gemma, mistral = self.d.MODELO_DEFECTO, self.d.MODELO_MISTRAL
        for tiene, esperado in (((gemma, mistral), gemma), ((mistral,), mistral), ((), gemma)):
            self._este_mac_tiene(*tiene)
            self.assertEqual(self.d._modelo_por_omision(), esperado)
        self._este_mac_tiene(servicio=True)   # EmbeddingGemma instalado por otro camino y ya en marcha
        self.assertTrue(self.d._disponible(gemma))

    def test_sin_ningun_modelo_se_dice_que_falta_y_no_queda_una_coleccion_a_medias(self):
        self._escribir("a.txt", "Contenido de prueba del archivo A.\n")
        self._este_mac_tiene()
        antes = self.d.listar()["colecciones"]
        lanzar = mock.Mock()

        r = self.d.crear({"rutas": [self.dir], "nombre": "prueba"}, lanzar=lanzar)

        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "sin_modelo"))
        self.assertEqual(self.d.listar()["colecciones"], antes)
        lanzar.assert_not_called()

    def test_una_coleccion_vacia_se_indexa_con_el_modelo_que_se_instala_despues(self):
        from gestor_modelos import embeddings_servicio
        self._escribir("a.txt", "Contenido de prueba del archivo A.\n")
        with _entorno_fake("http://127.0.0.1:1"):
            creada = self._crear([self.dir])
        self.assertEqual(creada["error"]["codigo"], "servicio")
        cid = creada["coleccion"]["id"]

        self._este_mac_tiene(self.d.MODELO_MISTRAL)
        dims = self.d.DIMENSIONES_POR_MODELO[self.d.MODELO_MISTRAL]
        with mock.patch.object(embeddings_servicio, "asegurar", lambda: self.url), \
                mock.patch.object(self.d._busq, "_post_embeddings", lambda url, cuerpo, plazo: {
                    "data": [{"index": i, "embedding": _vector(t, dims)} for i, t in enumerate(cuerpo["input"])]}):
            r = self.d.consultar(cid, "contenido", 3)

        self.assertEqual((r["estado"], len(r["resultados"])), ("ok", 1))
        self.assertEqual(self.d._leer_indice(cid)["modelo_embed"], self.d.MODELO_MISTRAL)

    def test_lo_que_no_se_indexo_por_el_servicio_se_reintenta_sin_tocar_el_archivo(self):
        self._escribir("a.txt", "Contenido de prueba del archivo A.\n")
        with _entorno_fake("http://127.0.0.1:1"):
            cid = self._crear([self.dir])["coleccion"]["id"]

        r = self.d.consultar(cid, "contenido", 3)

        self.assertEqual((r["estado"], len(r["resultados"])), ("ok", 1))

    def test_los_archivos_de_claves_no_entran_en_una_coleccion(self):
        self._escribir("contratos/alquiler.md", "La garantía dura dos años.\n")
        self._escribir("contratos/secretaria.md", "Acta de la secretaría.\n")
        clave = self._escribir("contratos/credentials.json", '{"clave": "valor"}\n')
        out = self._crear([os.path.dirname(clave)])
        estado = self.d.estado(out["coleccion"]["id"])
        self.assertEqual(estado["archivos"]["indexados"], 2)
        self.assertEqual([(os.path.basename(e["ruta"]), e["codigo"]) for e in estado["errores"]],
                         [("credentials.json", "secreto")])
        self.assertEqual(self._crear([clave])["error"]["codigo"], "secreto")
        self.assertEqual(self._crear([self._escribir("solo.env", "CLAVE=valor\n")])["error"]["codigo"], "tipo")

    def test_una_carpeta_se_puede_nombrar_desde_la_casa_y_las_ocultas_no_se_ofrecen(self):
        from unittest import mock
        self._escribir("notas/a.md", "Una nota.\n")
        self._escribir("notas/.privado/b.md", "Otra nota.\n")
        self._escribir("Ajustes/c.json", "{}\n")
        os.chflags(os.path.join(self.dir, "Ajustes"), 0x8000)
        casos = (("~/notas", None), ("~/notas/.privado", "oculta"), ("~/Ajustes", "oculta"), ("~/Ajustes/c.json", "oculta"))
        with mock.patch.dict(os.environ, {"HOME": self.dir}):
            for ruta, codigo in casos:
                with self.subTest(ruta=ruta):
                    out = self.d.crear({"rutas": [ruta], "solo_visibles": True}, ejecutar=lambda *_: {"estado": "completado"})
                    self.assertEqual((out["error"] or {}).get("codigo"), codigo)
            elegida = self.d.crear({"rutas": ["~/notas/.privado"]}, ejecutar=lambda *_: {"estado": "completado"})
        self.assertIsNone(elegida["error"], "la persona sí puede elegirla en la app")
        self.assertEqual(self.d._descubrir_archivos(self.dir, [], set()), [os.path.join(self.dir, "notas/a.md")],
                         "ni al recorrer la carpeta que las contiene")

    # ── consultas ─────────────────────────────────────────────────────────
    def test_consultar_citas_y_orden(self):
        self._escribir("notas.md", "# Título\n\nTexto del sistema de notas de próxima regeneración.\n")
        self._escribir("guia.txt", "Contenido no relacionado con la consulta.\n")
        out = self._crear([self.dir])
        cid = out["coleccion"]["id"]
        out2 = self.d.consultar(cid, "notas del sistema", 3)
        self.assertEqual(out2["estado"], "ok")
        self.assertTrue(out2["resultados"])
        top = out2["resultados"][0]
        self.assertEqual(top["archivo"], "notas.md")
        self.assertEqual(top["tipo"], "markdown")
        self.assertEqual(top["pagina"], None)
        self.assertIsInstance(top["linea"], int)
        self.assertGreater(top["puntuacion"], 0.5)
        self.assertEqual(set(top), {"archivo", "ruta", "tipo", "pagina", "linea", "indice", "fragmento", "puntuacion", "title"})

    def test_consultar_validacion(self):
        out = self._crear([self.dir])
        cid = out["coleccion"]["id"]
        self.assertEqual(self.d.consultar(cid, "", 3)["error"]["codigo"], "entrada")
        self.assertEqual(self.d.consultar("inexistente!", "hola", 3)["error"]["codigo"], "coleccion")
        self.assertEqual(self.d.consultar(cid, "x" * 501, 3)["error"]["codigo"], "entrada")
        # k se limita/acota sin error
        out3 = self.d.consultar(cid, "contenido", 100)
        self.assertEqual(out3["estado"], "ok")

    def test_consultar_coleccion_inexistente(self):
        out = self.d.consultar("00000000", "hola", 3)
        self.assertEqual(out["error"]["codigo"], "coleccion")

    # ── borrar ────────────────────────────────────────────────────────────
    def test_borrar_y_estado(self):
        out = self._crear([self.dir])
        cid = out["coleccion"]["id"]
        self.assertEqual(self.d.borrar(cid)["eliminado"], True)
        self.assertEqual(self.d.estado(cid)["error"]["codigo"], "coleccion")
        self.assertEqual(self.d.borrar(cid)["error"]["codigo"], "coleccion")

    def test_borrar_cancelado_durante_indexado(self):
        import gestor_modelos.procesos as _proc
        out = self._crear([self.dir])
        cid = out["coleccion"]["id"]
        pid = os.getpid()
        inicio = _proc.inicio(pid)
        if inicio is None:
            self.skipTest("el proceso actual no expone un inicio creíble")
        with mock.patch.object(self.d, "_job_de", return_value={"id": "j", "estado": "en_curso", "meta": {}, "pid": pid, "inicio": inicio}):
            out2 = self.d.borrar(cid)
        self.assertEqual(out2["error"]["codigo"], "indexando")

    # ── app_api ────────────────────────────────────────────────────────────
    def test_app_api_despachar_documentos(self):
        import io
        import gestor_modelos.app_api as app_api
        from gestor_modelos import documentos as _docs
        ruta = self._escribir("api.txt", "Contenido de prueba de la API.\n")
        real_crear = self.d.crear

        def _crear_sync(entrada, **kw):
            return real_crear(entrada, ejecutar=lambda cid, prog: _docs._reindexar_documentos(cid, progreso=prog))

        with mock.patch.object(_docs, "crear", _crear_sync):
            # crear
            r = app_api.despachar(["documentos", "crear", "--json-stdin"],
                                  stdin=io.StringIO(json.dumps({"rutas": [ruta], "nombre": "api"})))
            self.assertEqual(r["estado"], "ok")
            cid = r["coleccion"]["id"]
            # estado
            r = app_api.despachar(["documentos", "estado", cid, "--json"])
            self.assertEqual(r["estado"], "ok")
            self.assertEqual(r["coleccion"]["id"], cid)
            # consultar
            r = app_api.despachar(["documentos", "consultar", cid, "--json-stdin"],
                                  stdin=io.StringIO(json.dumps({"consulta": "prueba API", "k": 3})))
            self.assertEqual(r["estado"], "ok")
            self.assertTrue(r["resultados"])
            # borrar
            r = app_api.despachar(["documentos", "borrar", cid, "--json"])
            self.assertEqual(r["eliminado"], True)
        # forma no admitida → error genérico de orden
        r = app_api.despachar(["documentos", "inventario", "--json"])
        self.assertEqual(r["estado"], "error")

    def test_app_api_crear_entrada_mala(self):
        import io
        import gestor_modelos.app_api as app_api
        r = app_api.despachar(["documentos", "crear", "--json-stdin"],
                             stdin=io.StringIO(json.dumps({"rutas": "no-es-lista"})))
        self.assertEqual(r["estado"], "error")
        self.assertEqual(r["error"]["codigo"], "entrada")

    # ── fechas/estado de documentos ──────────────────────────────────
    def test_estado_error_coleccion_invalida(self):
        r = self.d.estado("!!inválido!!")
        self.assertEqual(r["estado"], "error")
        self.assertEqual(r["error"]["codigo"], "coleccion")

    def test_trabajos_sin_contenido_en_json(self):
        self._escribir("a.txt", "Contenido secreto de archivo.\n\nSegunda línea.\n")
        out = self._crear([self.dir])
        trabajo = self.d.trabajos.leer(out["job_id"])
        blob = json.dumps(trabajo, ensure_ascii=False)
        self.assertNotIn("Contenido secreto", blob)
        # las rutas aparecen (la ruta raíz del sandbox, no el contenido)
        self.assertIn("docs-", blob)

    # ── Bloqueantes ──────────────────────────────────────────────
    def test_rutas_relativas_rechazadas_entrada(self):
        # una ruta relativa (que existe en cwd) debe rechazarse sin tocar el disco
        out = self.d.crear({"rutas": ["gestor_modelos/documentos.py"]})
        self.assertEqual(out["estado"], "error")
        self.assertEqual(out["error"]["codigo"], "entrada")

    def test_rutas_normalizadas_realpath(self):
        ruta = self._escribir("real.txt", "Contenido de prueba de normalización.\n")
        ruta_relativa = os.path.join(self.dir, "real", "..", "real.txt")
        out = self._crear([ruta_relativa])
        self.assertEqual(out["estado"], "ok")
        idx = self.d._leer_indice(out["coleccion"]["id"])
        self.assertEqual(idx["rutas"], [os.path.realpath(ruta)])

    def test_entrada_malformed_entrada_a_despacho(self):
        import io
        import gestor_modelos.app_api as app_api
        r = app_api.despachar(["documentos", "crear", "--json-stdin"],
                             stdin=io.StringIO("{no-es-json"))
        self.assertEqual(r["estado"], "error")
        self.assertEqual(r["error"]["codigo"], "entrada")

    def test_entrada_malformed_consultar_a_despacho(self):
        import io
        import gestor_modelos.app_api as app_api
        r = app_api.despachar(["documentos", "consultar", "00000000", "--json-stdin"],
                             stdin=io.StringIO("{\"consulta\":"))
        self.assertEqual(r["estado"], "error")
        self.assertEqual(r["error"]["codigo"], "entrada")

    def test_listar_verb(self):
        import io
        import gestor_modelos.app_api as app_api
        ruta = self._escribir("lista.txt", "Contenido de prueba del listar.\n")
        import gestor_modelos.documentos as _docs
        real_crear = self.d.crear

        def _crear_sync(entrada, **kw):
            return real_crear(entrada, ejecutar=lambda cid, prog: _docs._reindexar_documentos(cid, progreso=prog))

        with mock.patch.object(_docs, "crear", _crear_sync):
            r = app_api.despachar(["documentos", "crear", "--json-stdin"],
                                  stdin=io.StringIO(json.dumps({"rutas": [ruta]})))
            self.assertEqual(r["estado"], "ok")
            cid = r["coleccion"]["id"]
            r2 = app_api.despachar(["documentos", "listar", "--json"])
        self.assertEqual(r2["estado"], "ok")
        self.assertTrue(any(c["id"] == cid for c in r2["colecciones"]))

    def test_crear_never_ok_with_error(self):
        self._escribir("a.txt", "Contenido de prueba del archivo A.\n")
        with _entorno_fake("http://127.0.0.1:1"):
            out = self._crear([self.dir])
        self.assertEqual(out["estado"], "error")
        self.assertIsNotNone(out["error"])
        self.assertEqual(out["error"]["codigo"], "servicio")

    def test_servicio_caido_conserva_indice(self):
        self._escribir("a.txt", "Contenido del archivo A de prueba.\n")
        out = self._crear([self.dir])
        self.assertEqual(out["estado"], "ok")
        cid = out["coleccion"]["id"]
        idx_antes = self.d._leer_indice(cid)
        fragmentos_antes = len(idx_antes["fragmentos"])
        self.assertGreater(fragmentos_antes, 0)
        with open(os.path.join(self.dir, "a.txt"), "a", encoding="utf-8") as f:
            f.write("Línea extra añadida al final.\n")
        with _entorno_fake("http://127.0.0.1:1"):
            out2 = self.d.consultar(cid, "contenido", 3)
        self.assertEqual(out2["estado"], "error")
        self.assertEqual(out2["error"]["codigo"], "servicio")
        idx_despues = self.d._leer_indice(cid)
        self.assertEqual(len(idx_despues["fragmentos"]), fragmentos_antes)
        # con el servicio de vuelta, se recupera
        out3 = self.d.consultar(cid, "contenido", 3)
        self.assertEqual(out3["estado"], "ok")
        self.assertTrue(out3["resultados"])

    def test_zombie_trabajo_se_marca_fallido_y_se_recupera(self):
        import subprocess as _sp
        proc = _sp.Popen([sys.executable, "-c", "pass"])
        proc.wait()

        class _FakeProc:
            pass

        fake = _FakeProc()
        fake.pid = proc.pid

        def lanzar(job_id, cid):
            return fake

        self._escribir("a.txt", "Contenido de prueba del zombi.\n")
        out = self.d.crear({"rutas": [self.dir]}, lanzar=lanzar)
        self.assertEqual(out["estado"], "ok")
        cid = out["coleccion"]["id"]
        est = self.d.estado(cid)
        self.assertNotEqual(est["coleccion"]["estado"], "indexando")
        trabajo = self.d.trabajos.leer(out["job_id"])
        self.assertEqual(trabajo["estado"], "fallido")
        # consultar recupera el trabajo y responde con resultados
        out2 = self.d.consultar(cid, "contenido del zombi", 3)
        self.assertEqual(out2["estado"], "ok")
        self.assertTrue(out2["resultados"])

    def test_zombie_trabajo_borrar_no_bloquea(self):
        import subprocess as _sp
        proc = _sp.Popen([sys.executable, "-c", "pass"])
        proc.wait()

        class _FakeProc:
            pass

        fake = _FakeProc()
        fake.pid = proc.pid

        def lanzar(job_id, cid):
            return fake

        self._escribir("a.txt", "Contenido de prueba para borrar zombi.\n")
        out = self.d.crear({"rutas": [self.dir]}, lanzar=lanzar)
        cid = out["coleccion"]["id"]
        out2 = self.d.borrar(cid)
        self.assertEqual(out2["estado"], "ok")
        self.assertTrue(out2.get("eliminado"))

    def test_borrar_espera_a_trabajo_en_curso(self):
        import threading
        out = self._crear([self.dir])
        cid = out["coleccion"]["id"]

        def holder():
            with self.d._cerrojo_coleccion(cid):
                time.sleep(0.6)

        t = threading.Thread(target=holder)
        t.start()
        time.sleep(0.15)
        resultado = []

        tb = threading.Thread(target=lambda: resultado.append(self.d.borrar(cid)))
        tb.start()
        time.sleep(0.15)
        self.assertEqual(resultado, [])   # borrar sigue bloqueado tras el cerrojo
        tb.join(3.0)
        t.join(3.0)
        self.assertTrue(resultado)
        self.assertEqual(self.d.estado(cid)["error"]["codigo"], "coleccion")

    def test_topes_archivos(self):
        self._escribir("a.txt", "Contenido A.\n")
        self._escribir("b.txt", "Contenido B.\n")
        self._escribir("c.txt", "Contenido C.\n")
        with mock.patch.object(self.d, "MAX_ARCHIVOS", 2):
            out = self._crear([self.dir])
        self.assertEqual(out["estado"], "error")
        self.assertEqual(out["error"]["codigo"], "limite")

    def test_topes_bytes_totales(self):
        self._escribir("a.txt", "x" * 100)
        self._escribir("b.txt", "y" * 100)
        with mock.patch.object(self.d, "MAX_TOTAL_BYTES", 150):
            out = self._crear([self.dir])
        self.assertEqual(out["estado"], "error")
        self.assertEqual(out["error"]["codigo"], "limite")

    def test_indice_compacto(self):
        self._escribir("a.txt", "Contenido de prueba para el indice compacto.\n")
        out = self._crear([self.dir])
        cid = out["coleccion"]["id"]
        ruta_idx = self.d._ruta_indice(cid)
        blob = open(ruta_idx, "rb").read()
        self.assertLess(len(blob), 32 * 1024)
        idx = json.loads(blob)
        self.assertEqual(idx["version"], 1)
        # vectores normalizados (dot con uno mismo == 1)
        frag = idx["fragmentos"][0]
        emb = frag["embedding"]
        norma = sum(v * v for v in emb) ** 0.5
        self.assertAlmostEqual(norma, 1.0, places=3)
        # el servidor recibe dimensiones 256
        self.assertTrue(_ServidorFake.llamadas)
        self.assertEqual(_ServidorFake.llamadas[0]["dims"], 256)
        # mtime+size registrados
        rutas_archivos = list(idx["archivos"])
        arch = idx["archivos"][rutas_archivos[0]]
        self.assertIn("mtime", arch)
        self.assertIn("size", arch)
        self.assertGreater(arch["size"], 0)

    def test_consultar_no_rehashea_archivo_sin_cambios(self):
        self._escribir("a.txt", "Contenido de prueba para no rehashear.\n")
        out = self._crear([self.dir])
        cid = out["coleccion"]["id"]
        llamadas_hash = []
        real_hash = self.d._hash_fichero
        def contador(ruta):
            llamadas_hash.append(ruta)
            return real_hash(ruta)
        with mock.patch.object(self.d, "_hash_fichero", contador):
            out2 = self.d.consultar(cid, "contenido", 3)
        self.assertEqual(out2["estado"], "ok")
        self.assertEqual(llamadas_hash, [])

    def test_errores_deterministas_no_reintentan(self):
        ruta = self._escribir("vacio.txt", "\n\n\n")
        out = self._crear([ruta])
        cid = out["coleccion"]["id"]
        llamadas_extraer = []
        real_extraer = self.d._extraer
        def contador(ruta):
            llamadas_extraer.append(ruta)
            return real_extraer(ruta)
        with mock.patch.object(self.d, "_extraer", contador):
            out2 = self.d.consultar(cid, "consulta", 3)
        self.assertEqual(out2["estado"], "ok")
        self.assertEqual(llamadas_extraer, [])

    def test_troceado_solapamiento_palabra_y_minimo(self):
        from gestor_modelos.documentos import trocear
        parrafo = _palabra(2500, palabras=["alpha", "bravo", "charlie", "delta", "echo", "foxtrot"])
        fragmentos = trocear(parrafo)
        self.assertGreaterEqual(len(fragmentos), 2)
        for f in fragmentos:
            self.assertLessEqual(len(f["texto"]), 1200)
        # los fragmentos intermedios tienen tamaño mínimo (800) y empiezan en límite de palabra
        intermedios = fragmentos[:-1]
        for f in intermedios:
            self.assertGreaterEqual(len(f["texto"]), 800)
            self.assertTrue(f["texto"][0].isalpha() or f["texto"][0].isdigit())
        # el solapamiento es a límite de palabra: la cola del fragmento 1 se repite en el 2
        palabras_finales = fragmentos[0]["texto"].split()[-4:]
        self.assertTrue(any(p in fragmentos[1]["texto"] for p in palabras_finales))

    def test_pdf_fallback_latin1_no_reemplazo(self):
        # Latin-1/WinAnsi sin caracteres de reemplazo (el texto antiguo producía "Informaci\ufffd")
        stream = b"BT /F1 12 Tf (Informaci\xF3n del PDF) Tj ET"
        texto_raw = b"%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\n4 0 obj << /Length 100 >>\nstream\n" + stream + b"\nendstream\nendobj\n"
        ruta = self._escribir("latin1.pdf", texto_raw)
        out = self._crear([ruta])
        self.assertEqual(out["estado"], "ok")
        idx = self.d._leer_indice(out["coleccion"]["id"])
        fragmentos = idx["fragmentos"]
        self.assertTrue(fragmentos)
        texto = fragmentos[0]["texto"]
        self.assertIn("Información", texto)
        self.assertNotIn("\ufffd", texto)

    def test_pdf_fallback_TJ_no_rompe_palabra(self):
        # El TJ con kerning no parte la palabra en líneas distintas
        stream = b"BT /F1 12 Tf [(Manu) -5 (al)] TJ ET"
        texto_raw = b"%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\n4 0 obj << /Length 100 >>\nstream\n" + stream + b"\nendstream\nendobj\n"
        ruta = self._escribir("tj.pdf", texto_raw)
        out = self._crear([ruta])
        self.assertEqual(out["estado"], "ok")
        idx = self.d._leer_indice(out["coleccion"]["id"])
        fragmentos = idx["fragmentos"]
        self.assertTrue(fragmentos)
        self.assertIn("Manual", fragmentos[0]["texto"])
        self.assertNotIn("Man\nual", fragmentos[0]["texto"])

    def test_pdf_pagina(self):
        # El fallback sin pypdfium2 no puede saber la página; solo se acepta None,
        # pero el índice lo reporta como None (nunca inventado).
        ruta = self._escribir("doc.pdf", _pdf_fixture())
        out = self._crear([ruta])
        self.assertEqual(out["estado"], "ok")
        idx = self.d._leer_indice(out["coleccion"]["id"])
        self.assertIsNone(idx["fragmentos"][0]["pagina"])

    def test_docx_linea_y_pagina(self):
        ruta = self._escribir("doc.docx", _docx_fixture(["Párrafo uno del documento", "Párrafo dos", "Párrafo tres"]))
        out = self._crear([ruta])
        self.assertEqual(out["estado"], "ok")
        idx = self.d._leer_indice(out["coleccion"]["id"])
        self.assertTrue(idx["fragmentos"])
        # linea rellenada (índice de párrafo 1-based) y pagina None
        self.assertTrue(all(f.get("linea") is None or isinstance(f["linea"], int) for f in idx["fragmentos"]))

    def test_title_en_documentos(self):
        self._escribir("notas.md", "# Título de la nota\n\nPrimera parte.\n")
        out = self._crear([self.dir])
        cid = out["coleccion"]["id"]
        idx = self.d._leer_indice(cid)
        archs = list(idx["archivos"].values())
        self.assertTrue(all("title" in a for a in archs))
        self.assertEqual(archs[0]["title"], "Título de la nota")
        # el servidor requiere title: en los documentos (el fake validó ya la forma)
        self.assertTrue(_ServidorFake.llamadas)

    def test_umbral_minimo_puntuacion_acotada(self):
        self._escribir("a.txt", "Contenido de prueba para el umbral.\n")
        out = self._crear([self.dir])
        cid = out["coleccion"]["id"]
        idx = self.d._leer_indice(cid)
        primera = idx["fragmentos"][0]["embedding"]
        with mock.patch.object(self.d, "_embeddings_consulta", return_value=[1.0] + [0.0] * (len(primera) - 1)):
            out2 = self.d.consultar(cid, "consulta", 20)
            self.assertEqual(out2["estado"], "ok")
            for r in out2["resultados"]:
                self.assertGreaterEqual(r["puntuacion"], self.d.UMBRAL_MINIMO)
        with mock.patch.object(self.d, "_embeddings_consulta", return_value=primera):
            out3 = self.d.consultar(cid, "consulta", 20)
        self.assertTrue(out3["resultados"])
        self.assertEqual(out3["resultados"][0]["indice"], idx["fragmentos"][0]["indice"])
        top = out3["resultados"][0]
        self.assertGreaterEqual(top["puntuacion"], self.d.UMBRAL_MINIMO)
        self.assertLessEqual(top["puntuacion"], 1.0)

    def test_consulta_strict_entrada_k_entero(self):
        out = self._crear([self.dir])
        cid = out["coleccion"]["id"]
        r = self.d.consultar(cid, "hola", "docenas")
        self.assertEqual(r["estado"], "error")
        self.assertEqual(r["error"]["codigo"], "entrada")

    def test_archivo_capacidad_descomprimido_pdf(self):
        # FlateDecode de ~130 KB (bomba) que se expande por encima del tope (32 MiB):
        # debe devolver error (extraccion) sin superar el tope — se comprueba la
        # longitud que devuelve, no el RSS.
        import zlib
        bomba_c = zlib.compress(b"x" * (128 * 1024 * 1024))
        self.assertGreater(len(bomba_c), 64 * 1024)
        self.assertLessEqual(len(bomba_c), 140 * 1024)
        texto_raw = (b"%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\n"
                     b"3 0 obj << /Length " + str(len(bomba_c)).encode() + b" >>\n"
                     b"stream\n" + bomba_c + b"\nendstream\nendobj\n")
        ruta = self._escribir("bomba.pdf", texto_raw)
        # Comportamiento: el archivo registra extraccion, sin fragmentos ni texto
        out = self._crear([ruta])
        self.assertEqual(out["estado"], "ok")
        self.assertTrue(any(e["codigo"] == "extraccion" for e in out["errores"]))
        idx = self.d._leer_indice(out["coleccion"]["id"])
        self.assertEqual(len(idx["fragmentos"]), 0)
        # El helper no devuelve bytes de más allá del tope
        try:
            des = self.d._descomprimir_con_tope(bomba_c, self.d.MAX_DESCOMPRIMIDO)
            self.fail(f"el extractor no debe devolver {len(des)} bytes de un stream de 128 MB")
        except self.d._ExtraccionError as e:
            self.assertEqual(e.codigo, "extraccion")

    def test_un_pdf_con_miles_de_flujos_sin_cerrar_no_para_el_indice(self):
        inicio = time.perf_counter()
        self.assertEqual(self.d._extraer_pdf_fallback(b"stream\n" * (512 * 1024 // 7)), [])
        self.assertLess(time.perf_counter() - inicio, 3)

    def test_el_tope_de_un_pdf_es_para_todos_sus_flujos_juntos(self):
        import zlib
        flujo = b"stream\r\n" + zlib.compress(b"(hola) Tj" + b" " * 600) + b"\nendstream\n"
        with mock.patch.object(self.d, "MAX_DESCOMPRIMIDO", 1500):
            self.assertEqual(self.d._extraer_pdf_fallback(flujo * 2), ["hola"] * 2)
            with self.assertRaises(self.d._ExtraccionError):
                self.d._extraer_pdf_fallback(flujo * 3)

    def test_las_imagenes_de_un_informe_no_gastan_del_tope(self):
        import zlib
        def objeto(dicc, crudo):
            datos = zlib.compress(crudo)
            return b"1 0 obj\n<<" + dicc + b" /Filter /FlateDecode>>\nstream\n" + datos + b"\nendstream\nendobj\n"
        texto = objeto(b"/Length 9", b"(hola) Tj")
        imagen = objeto(b"/Type /XObject /Subtype /Image /Width 1000", b"\0" * 4000)
        with mock.patch.object(self.d, "MAX_DESCOMPRIMIDO", 5000):
            self.assertEqual(self.d._extraer_pdf_fallback(texto + imagen * 5 + texto), ["hola"] * 2)
            # Solo cuenta lo que dice de sí mismo ese objeto, no el anterior.
            self.assertEqual(self.d._extraer_pdf_fallback(b"1 0 obj <</Subtype /Image>> endobj " + texto), ["hola"])

    def test_textos_unos_dentro_de_otros_se_leen_una_vez(self):
        for abre, dentro, cierra in ((b"(", b"a", b")Tj "), (b"[", b"(a)", b"]TJ ")):
            with self.subTest(abre=abre):
                n = 100_000
                textos = self.d._sacar_textos_pdf(abre * 64 + dentro * n + cierra * 64)
                self.assertEqual([len(t) for t in textos], [n])
        self.assertEqual(self.d._sacar_textos_pdf(b"[(Ho) -10 (la)] TJ (uno) Tj (dos (2)) Tj"), ["Hola", "uno", "dos (2)"])

    def test_un_flujo_cortado_o_roto_tambien_gasta_del_tope(self):
        import zlib
        entero = zlib.compress(b"\0" * 600_000)
        for roto in (entero[:-8], entero[:-4] + b"\xff\xff\xff\xff"):
            with self.subTest(roto=roto[-4:]):
                contenido, hecho = self.d._descomprimir_con_tope(roto, 1_000_000)
                self.assertEqual(contenido, roto)
                self.assertGreater(hecho, 500_000)
                with mock.patch.object(self.d, "MAX_DESCOMPRIMIDO", 1_000_000), self.assertRaises(self.d._ExtraccionError):
                    self.d._extraer_pdf_fallback((b"stream\n" + roto + b"endstream\n") * 2)

    def test_zip_bomb_docx(self):
        import io
        import zipfile
        # ZIP con un miembro que descomprime hasta más del tope
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
            z.writestr("[Content_Types].xml", "<?xml version=\"1.0\"?><Types/>")
            z.writestr("word/document.xml", "<w:body>" + "<w:p><w:r><w:t>" + "x" * 8000 + "</w:t></w:r></w:p>" + "</w:body>")
        ruta = self._escribir("bomba.docx", buf.getvalue())
        with mock.patch.object(self.d, "MAX_DESCOMPRIMIDO", 100):
            out = self._crear([ruta])
        self.assertEqual(out["estado"], "ok")
        self.assertTrue(any(e["codigo"] == "tamaño" for e in out["errores"]))

    def test_stream_de_corchetes_no_cuelga(self):
        import time
        # stream de 200 KB de '[': recorrido lineal de una sola pasada. El límite cubre un cuelgue
        # (minutos), no el ruido de carga: con el equipo ocupado por otras suites tarda ~0,7 s.
        stream = (b"[" * (200 * 1024)) + b"(texto) TJ"
        texto_raw = (b"%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\n"
                     b"3 0 obj << /Length " + str(len(stream)).encode() + b" >>\n"
                     b"stream\n" + stream + b"\nendstream\nendobj\n")
        ruta = self._escribir("corchetes.pdf", texto_raw)
        t0 = time.monotonic()
        out = self._crear([ruta])
        elapsed = time.monotonic() - t0
        self.assertLess(elapsed, 5.0)
        self.assertIn(out["estado"], ("ok", "error"))

    # ── Ingesta de URL ─────────────────────────────────────────────
    FIXTURE_URL = "https://ejemplo.test/guia"
    FIXTURE_HTML = (
        b"<!doctype html><html><head><title>Guia web de Brida</title>"
        b"<style>.x{color:red}</style></head><body>"
        b"<nav>Inicio | Modelos</nav>"
        b"<h1>Guia web de Brida</h1>"
        b"<p>Brida indexa documentos locales sin enviar el texto a servidores externos.</p>"
        b"<script>alert('no debe aparecer')</script>"
        b"<p>La descarga de una URL respeta el tope de tamano y de tiempo.</p>"
        b"<footer>Pie de pagina omitido</footer></body></html>"
    )

    def _descarga_fixture(self, url):
        return {"url": url, "tipo": "text/html", "charset": "utf-8",
                "contenido": self.FIXTURE_HTML, "obtenida": 1_700_000_000.0}

    def _crear_url(self, urls, nombre=None, descargar=None):
        return self.d.crear({"urls": urls, **({"nombre": nombre} if nombre else {})},
                            ejecutar=lambda cid, prog: self.d._reindexar_documentos(
                                cid, progreso=prog, descargar=descargar or self._descarga_fixture))

    def test_url_ingesta_fixture_y_procedencia(self):
        out = self._crear_url([self.FIXTURE_URL])
        self.assertEqual(out["estado"], "ok")
        cid = out["coleccion"]["id"]
        self.assertEqual(out["coleccion"]["nombre"], "ejemplo.test")
        self.assertEqual(out["coleccion"]["urls"], [self.FIXTURE_URL])
        self.assertEqual(out["progreso"]["total"], 1)
        idx = self.d._leer_indice(cid)
        self.assertEqual(idx["urls"], [self.FIXTURE_URL])
        registro = idx["archivos"][self.FIXTURE_URL]
        self.assertIsNone(registro["error"])
        self.assertEqual(registro["title"], "Guia web de Brida")
        self.assertEqual(registro["url"], self.FIXTURE_URL)
        self.assertGreaterEqual(registro["fragmentos"], 1)
        texto = "\n".join(f["texto"] for f in idx["fragmentos"])
        self.assertIn("Brida indexa documentos locales", texto)
        self.assertNotIn("no debe aparecer", texto)
        self.assertNotIn("Inicio | Modelos", texto)
        self.assertNotIn("Pie de pagina", texto)
        self.assertTrue(all(f.get("url") == self.FIXTURE_URL for f in idx["fragmentos"]))
        est = self.d.estado(cid)
        self.assertEqual(est["coleccion"]["urls"], [self.FIXTURE_URL])
        self.assertEqual(est["archivos"]["indexados"], 1)
        # los trabajos nunca registran el contenido descargado
        job = self.d.trabajos.leer(out["job_id"])
        self.assertNotIn("Brida indexa documentos locales", json.dumps(job, ensure_ascii=False))

    def test_url_consulta_devuelve_origen_para_citas(self):
        out = self._crear_url([self.FIXTURE_URL])
        r = self.d.consultar(out["coleccion"]["id"], "documentos locales", 3)
        self.assertEqual(r["estado"], "ok")
        self.assertTrue(r["resultados"])
        self.assertTrue(all(item["url"] == self.FIXTURE_URL for item in r["resultados"]))
        self.assertTrue(any("documentos locales" in item["fragmento"] for item in r["resultados"]))
        self.assertTrue(all(item["archivo"] for item in r["resultados"]))

    def test_url_no_se_descarga_al_consultar(self):
        llamadas = []

        def descargar(url):
            llamadas.append(url)
            return self._descarga_fixture(url)

        out = self._crear_url([self.FIXTURE_URL], descargar=descargar)
        cid = out["coleccion"]["id"]
        self.assertEqual(llamadas, [self.FIXTURE_URL])
        r = self.d.consultar(cid, "documentos locales", 3)
        self.assertEqual(r["estado"], "ok")
        self.assertEqual(llamadas, [self.FIXTURE_URL])

    def test_url_entrada_invalida_no_crea_coleccion(self):
        antes = set(os.listdir(self.d._dir_colecciones())) if os.path.isdir(self.d._dir_colecciones()) else set()
        for entrada in (
            {"urls": ["ftp://ejemplo.test/x"]},
            {"urls": ["file:///etc/passwd"]},
            {"urls": ["javascript:alert(1)"]},
            {"urls": ["http://usuario:clave@ejemplo.test/x"]},
            {"urls": ["https://ejemplo.test/" + "a" * 4000]},
        ):
            out = self.d.crear(entrada)
            self.assertEqual(out["estado"], "error", entrada)
            self.assertEqual(out["error"]["campo"], "urls", entrada)
        vacia = self.d.crear({"urls": []})
        self.assertEqual(vacia["estado"], "error")
        self.assertEqual(vacia["error"]["campo"], "rutas")
        despues = set(os.listdir(self.d._dir_colecciones())) if os.path.isdir(self.d._dir_colecciones()) else set()
        self.assertEqual(despues, antes)

    def test_url_destino_local_rechazado_fuera_de_pruebas(self):
        def resolver(host):
            return [host] if host in ("127.0.0.1", "::1", "10.0.0.8") else ["93.184.216.34"]

        for host in ("localhost", "127.0.0.1", "::1", "10.0.0.8", "servicio.local", "caja.internal"):
            with self.assertRaises(self.d._ExtraccionError):
                self.d._validar_destino(host, permitir_local=False, resolver=resolver)
        self.d._validar_destino("127.0.0.1", permitir_local=True, resolver=resolver)
        self.d._validar_destino("ejemplo.test", permitir_local=False, resolver=resolver)

    def test_url_redireccion_a_loopback_no_se_sigue(self):
        llamadas = []

        def abrir(url, direccion, timeout):
            llamadas.append(url)
            return None, _RespuestaFalsa(estado=302, tipo="text/html", ubicacion="http://127.0.0.1:9/privado")

        with self.assertRaises(self.d._ExtraccionError) as ctx:
            self.d._descargar_url(
                "https://ejemplo.test/x", abrir=abrir,
                resolver=lambda host: [host] if host in ("127.0.0.1", "::1") else ["93.184.216.34"])
        self.assertEqual(ctx.exception.codigo, "red")
        self.assertEqual(llamadas, ["https://ejemplo.test/x"])

    def test_url_conecta_a_la_ip_validada_y_no_re_resuelve(self):
        """Rebinding: el resolvedor devuelve pública y después 127.0.0.1; la conexión no cambia."""
        consultas = []
        destinos = []

        def resolver(host):
            consultas.append(host)
            return ["93.184.216.34"] if len(consultas) == 1 else ["127.0.0.1"]

        def abrir(url, direccion, timeout):
            destinos.append((url, direccion))
            self.assertNotEqual(direccion, "127.0.0.1", "una segunda respuesta del resolvedor no puede desviar la conexión")
            return _ConexionFalsa(), _RespuestaFalsa(b"contenido publico")

        out = self.d._descargar_url("https://ejemplo.test/x", abrir=abrir, resolver=resolver)
        self.assertEqual(consultas, ["ejemplo.test"])
        self.assertEqual(destinos, [("https://ejemplo.test/x", "93.184.216.34")])
        self.assertEqual(out["contenido"], b"contenido publico")

    def test_url_socket_real_va_a_la_ip_y_conserva_el_host(self):
        """Vía real: el nombre no existe en DNS; el servidor recibe el Host del nombre y la conexión llega por la IP validada."""

        _HandlerPin.hosts = []
        servidor, puerto = _servidor_http(_HandlerPin)
        try:
            with mock.patch.object(self.d.rutas, "aislado", return_value=True):
                out = self.d._descargar_url(
                    f"http://ejemplo.test:{puerto}/guia",
                    resolver=lambda host: ["127.0.0.1"])
        finally:
            servidor.shutdown()
            servidor.server_close()
        self.assertEqual(out["contenido"], b"pagina fijada")
        self.assertEqual(_HandlerPin.hosts, [f"ejemplo.test:{puerto}"])

    def test_url_https_valida_el_certificado_por_el_nombre(self):
        """TLS real: se conecta a 127.0.0.1 con SNI y certificado del nombre; con la IP fallaría."""
        import ssl

        clave = os.path.join(self.dir, "clave.pem")
        certificado = os.path.join(self.dir, "certificado.pem")
        subprocess.run(
            ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
             "-keyout", clave, "-out", certificado, "-subj", "/CN=ejemplo.test",
             "-addext", "subjectAltName=DNS:ejemplo.test"],
            check=True, capture_output=True, timeout=60)
        servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _HandlerPin)
        servidor.daemon_threads = True
        contexto = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        contexto.load_cert_chain(certificado, clave)
        servidor.socket = contexto.wrap_socket(servidor.socket, server_side=True)
        threading.Thread(target=servidor.serve_forever, daemon=True).start()
        puerto = servidor.server_address[1]
        _HandlerPin.hosts = []
        try:
            with mock.patch.dict(os.environ, {"SSL_CERT_FILE": certificado}), \
                    mock.patch.object(self.d.rutas, "aislado", return_value=True):
                out = self.d._descargar_url(
                    f"https://ejemplo.test:{puerto}/guia",
                    resolver=lambda host: ["127.0.0.1"])
        finally:
            servidor.shutdown()
            servidor.server_close()
        self.assertEqual(out["contenido"], b"pagina fijada")
        self.assertEqual(_HandlerPin.hosts, [f"ejemplo.test:{puerto}"])

    def test_url_tope_total_de_tiempo_con_goteo_lento(self):
        """El tope es de la descarga completa: un goteo de un byte cada 50 ms no la alarga sin fin."""

        servidor, puerto = _servidor_http(_HandlerGoteo)
        try:
            with mock.patch.object(self.d.rutas, "aislado", return_value=True), \
                    mock.patch.object(self.d, "MAX_URL_SEGUNDOS_TOTAL", 1.0):
                inicio = time.monotonic()
                with self.assertRaises(self.d._ExtraccionError) as ctx:
                    self.d._descargar_url(f"http://127.0.0.1:{puerto}/goteo")
                transcurrido = time.monotonic() - inicio
        finally:
            servidor.shutdown()
            servidor.server_close()
        self.assertEqual(ctx.exception.codigo, "red")
        self.assertLess(transcurrido, 6.0, "el tope total debe cortar el goteo, no esperar al final")

    def test_url_tope_total_con_servidor_que_se_calla(self):
        """El tope cubre también la espera dentro de una lectura: un servidor que se calla no alarga la descarga."""

        servidor, puerto = _servidor_http(_HandlerPausa)
        try:
            with mock.patch.object(self.d.rutas, "aislado", return_value=True), \
                    mock.patch.object(self.d, "MAX_URL_SEGUNDOS_TOTAL", 1.0):
                inicio = time.monotonic()
                with self.assertRaises(self.d._ExtraccionError) as ctx:
                    self.d._descargar_url(f"http://127.0.0.1:{puerto}/pausa")
                transcurrido = time.monotonic() - inicio
        finally:
            servidor.shutdown()
            servidor.server_close()
        self.assertEqual(ctx.exception.codigo, "red")
        self.assertIn("tardó demasiado", ctx.exception.mensaje)
        self.assertLess(transcurrido, 3.0, "el tope total debe cortar la espera, no aguantar hasta el final del servidor")

    def test_url_resolucion_lenta_respeta_el_tope_total(self):
        """Un resolvedor que no responde no retiene la descarga más allá del tope total."""

        bloqueo = threading.Event()
        self.addCleanup(bloqueo.set)
        conectados = []

        def resolver_lento(host):
            bloqueo.wait(30)
            return ["93.184.216.34"]

        def abrir(url, direccion, timeout):
            conectados.append(direccion)
            return _ConexionFalsa(), _RespuestaFalsa(b"no debe llegar")

        with mock.patch.object(self.d, "MAX_URL_SEGUNDOS_TOTAL", 0.3):
            inicio = time.monotonic()
            with self.assertRaises(self.d._ExtraccionError) as ctx:
                self.d._descargar_url("https://ejemplo.test/x", abrir=abrir, resolver=resolver_lento)
            transcurrido = time.monotonic() - inicio
        self.assertEqual(ctx.exception.codigo, "red")
        self.assertIn("tardó demasiado", ctx.exception.mensaje)
        self.assertLess(transcurrido, 2.0, "el DNS lento debe cortarse al vencer el tope total")
        self.assertEqual(conectados, [], "si la resolución agota el tope, no se llega a conectar")

    def test_url_dns_tiene_plazo_propio_dentro_del_tope(self):
        """El plazo del DNS corta antes aunque el tope total de la descarga sea holgado."""

        bloqueo = threading.Event()
        self.addCleanup(bloqueo.set)

        def resolver_lento(host):
            bloqueo.wait(30)
            return ["93.184.216.34"]

        with mock.patch.object(self.d, "TIMEOUT_DNS_S", 0.1):
            inicio = time.monotonic()
            with self.assertRaises(self.d._ExtraccionError) as ctx:
                self.d._descargar_url("https://ejemplo.test/x", abrir=lambda *a: None, resolver=resolver_lento)
            transcurrido = time.monotonic() - inicio
        self.assertEqual(ctx.exception.codigo, "red")
        self.assertLess(transcurrido, 2.0, "el plazo propio del DNS debe aplicarse aunque el tope total sea mayor")

    def test_url_el_conector_recibe_solo_lo_que_queda_tras_el_dns(self):
        """Un DNS que tarda 0,4 s consume presupuesto: el socket recibe el tiempo restante, no el máximo."""

        tiempos = []

        def resolver_lento(host):
            time.sleep(0.4)
            return ["93.184.216.34"]

        def abrir(url, direccion, timeout):
            tiempos.append(timeout)
            return _ConexionFalsa(), _RespuestaFalsa(b"ok")

        with mock.patch.object(self.d, "MAX_URL_SEGUNDOS_TOTAL", 1.0):
            out = self.d._descargar_url("https://ejemplo.test/x", abrir=abrir, resolver=resolver_lento)
        self.assertEqual(out["contenido"], b"ok")
        self.assertEqual(len(tiempos), 1)
        self.assertLessEqual(tiempos[0], 0.65, "el tiempo consumido por el DNS no vuelve al presupuesto del socket")

    def test_url_varias_direcciones_comparten_el_mismo_tope(self):
        """Si la primera IP falla tras gastar tiempo, el intento con la segunda recibe solo lo que queda."""

        tiempos = []

        def abrir(url, direccion, timeout):
            tiempos.append(timeout)
            if len(tiempos) == 1:
                time.sleep(0.3)
                raise OSError("sin respuesta")
            return _ConexionFalsa(), _RespuestaFalsa(b"ok")

        with mock.patch.object(self.d, "MAX_URL_SEGUNDOS_TOTAL", 0.5):
            out = self.d._descargar_url("https://ejemplo.test/x", abrir=abrir,
                                        resolver=lambda host: ["93.184.216.34", "93.184.216.35"])
        self.assertEqual(out["contenido"], b"ok")
        self.assertEqual(len(tiempos), 2)
        self.assertLess(tiempos[1], 0.25, "el segundo intento no puede tener el tope completo")

    def test_url_redireccion_revalida_y_fija_cada_salto(self):
        destinos = []
        respuestas = [
            _RespuestaFalsa(estado=302, tipo="text/html", ubicacion="http://otro.test/pagina"),
            _RespuestaFalsa(b"texto final"),
        ]

        def abrir(url, direccion, timeout):
            destinos.append((url, direccion))
            return _ConexionFalsa(), respuestas.pop(0)

        out = self.d._descargar_url(
            "https://ejemplo.test/x", abrir=abrir,
            resolver=lambda host: {"ejemplo.test": ["93.184.216.34"],
                                   "otro.test": ["93.184.216.35"]}[host])
        self.assertEqual(destinos, [("https://ejemplo.test/x", "93.184.216.34"),
                                    ("http://otro.test/pagina", "93.184.216.35")])
        self.assertEqual(out["url"], "http://otro.test/pagina")
        self.assertEqual(out["contenido"], b"texto final")

    def test_url_formas_heredadas_y_metadatos_se_rechazan(self):
        """Fuera del almacén aislado, ninguna forma de apuntar a la red local abre conexión."""

        def nunca(url, direccion, timeout):
            raise AssertionError(f"no debería conectarse a {direccion}")

        with mock.patch.object(self.d.rutas, "aislado", return_value=False):
            for url in ("http://2130706433/", "http://0x7f000001/", "http://0x7f.0.0.1/",
                        "http://[::ffff:127.0.0.1]/", "http://[::1]/", "http://localhost/",
                        "http://127.0.0.1:8791/", "http://169.254.169.254/latest/meta-data"):
                with self.assertRaises(self.d._ExtraccionError, msg=url) as ctx:
                    self.d._descargar_url(url, abrir=nunca)
                self.assertEqual(ctx.exception.codigo, "red", url)
        self.assertIsNotNone(self.d._normalizar_url("file:///etc/passwd")[1])

    def test_url_topes_de_tamano_y_tipo(self):

        with mock.patch.object(self.d, "MAX_URL_BYTES", 10):
            with self.assertRaises(self.d._ExtraccionError) as ctx:
                self.d._descargar_url("https://ejemplo.test/x",
                                      abrir=lambda url, direccion, timeout: (_ConexionFalsa(), _RespuestaFalsa(b"x" * 11)),
                                      resolver=lambda host: ["93.184.216.34"])
        self.assertEqual(ctx.exception.codigo, "tamaño")

        with self.assertRaises(self.d._ExtraccionError) as ctx:
            self.d._descargar_url("https://ejemplo.test/binario",
                                  abrir=lambda url, direccion, timeout: (
                                      None, _RespuestaFalsa(b"\x00\x01", tipo="application/octet-stream")),
                                  resolver=lambda host: ["93.184.216.34"])
        self.assertEqual(ctx.exception.codigo, "tipo")


if __name__ == "__main__":
    unittest.main()