"""Vigila carpetas de RAG local (`documentos.pasada_vigilancia`).

La punta a punta ejecuta `documentos vigilar <id> --json` por el CLI del borrador, el gancho
`vigilar_documentos` del vigilante con `con_plazo` y la comprobación de que un montaje inaccesible
deja la colección en `no_responde` con el índice intacto.

Seams bajo prueba: `documentos.crear` (campo aditivo `vigilancia`), `documentos.estado` y
`documentos.listar` (vista aditiva `vigilancia`) y `documentos.pasada_vigilancia` con su costura
`ejecutar` en proceso. El caso mixto (raíz muerta + cambios en otra) comprueba que el trabajo
lanzado conserva la parte del índice de la raíz ausente y que el trabajador la sondea antes de
tocarla (sonda doble con la pasada). GESTOR_PRUEBA aísla el estado; el servicio de embeddings se
SIMULA en loopback (puerto efímero) y nunca hay red real. La sonda de raíces se sustituye por un
doble para probar un montaje que no responde sin tocar ningún volumen.

Contrato: `version_contrato: 1` y solo campos aditivos; una colección sin `vigilancia` se comporta
exactamente igual que antes.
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
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402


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


class _Handler(http.server.BaseHTTPRequestHandler):
    """Servicio de embeddings falso: valida modelo/tarea y devuelve vectores deterministas."""

    def log_message(self, *a):
        pass

    def do_POST(self):
        if self.path != "/v1/embeddings":
            self.send_error(404)
            return
        try:
            cuerpo = json.loads(
                self.rfile.read(int(self.headers.get("Content-Length") or 0))
            )
            modelo = cuerpo.get("model") or ""
            tarea = cuerpo.get("task")
            entradas = cuerpo.get("input")
            dims = cuerpo.get("dimensions", 16)
            if (
                tarea not in ("document", "query")
                or not isinstance(entradas, list)
                or not entradas
            ):
                self.send_error(400)
                return
            if tarea == "document" and not str(modelo).endswith(":document"):
                self.send_error(400)
                return
            if tarea == "query" and not str(modelo).endswith(":query"):
                self.send_error(400)
                return
            if (
                isinstance(dims, bool)
                or not isinstance(dims, int)
                or not 1 <= dims <= 4096
            ):
                self.send_error(400)
                return
            datos = [
                {"embedding": _vector(texto, dims), "index": i}
                for i, texto in enumerate(entradas)
            ]
            payload = json.dumps(
                {"data": datos, "model": modelo, "object": "list"}
            ).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
        except Exception:  # noqa: BLE001
            self.send_error(400)


def _servidor():
    servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
    servidor.daemon_threads = True
    threading.Thread(target=servidor.serve_forever, daemon=True).start()
    return servidor, f"http://127.0.0.1:{servidor.server_address[1]}"


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        from gestor_modelos import rutas as _rutas

        sandbox = tempfile.mkdtemp(prefix="gestor-u6b1-", dir=_rutas.NVME_PRUEBAS)
        r = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "gestor_modelos.pruebas.test_documentos_vigilancia",
                "-v",
            ],
            cwd=LIB,
            capture_output=True,
            text=True,
            env=entorno.entorno_aislado(sandbox=sandbox, GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"),
        )
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        import re

        corridos = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        omitidos = re.search(r"skipped=(\d+)", r.stderr)
        ejecutados = int(corridos.group(1)) if corridos else 0
        saltados = int(omitidos.group(1)) if omitidos else 0
        self.assertGreater(
            ejecutados - saltados,
            0,
            f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}",
        )
        print(f"INTERNO: Ran {ejecutados} tests (omitidos={saltados})")

        shutil.rmtree(sandbox, ignore_errors=True)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class CasosInternos(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from gestor_modelos import rutas

        if not rutas.aislado():
            raise AssertionError(
                "prueba sin GESTOR_PRUEBA: no se escribe el estado real"
            )

    def setUp(self):
        from gestor_modelos import documentos

        self.d = documentos
        self.dir = tempfile.mkdtemp(prefix="docs-vig-", dir=os.environ["GESTOR_PRUEBA"])
        self.servidor, self.url = _servidor()
        self._env = os.environ.get("GESTOR_EMBEDDINGS_URL")
        os.environ["GESTOR_EMBEDDINGS_URL"] = self.url
        self.addCleanup(self._limpiar)

    def _limpiar(self):
        try:
            self.servidor.shutdown()
        except Exception:  # noqa: BLE001
            pass
        self.servidor.server_close()
        if self._env is None:
            os.environ.pop("GESTOR_EMBEDDINGS_URL", None)
        else:
            os.environ["GESTOR_EMBEDDINGS_URL"] = self._env
        shutil.rmtree(self.dir, ignore_errors=True)

    # ── Utilidades ──────────────────────────────────────────────────────────
    def _escribir(self, nombre, contenido):
        ruta = os.path.join(self.dir, nombre)
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(contenido)
        return ruta

    def _crear(self, rutas, *, vigilancia=None, nombre="prueba"):
        entrada = {"rutas": rutas, "nombre": nombre}
        if vigilancia is not None:
            entrada["vigilancia"] = vigilancia
        return self.d.crear(
            entrada,
            ejecutar=lambda cid, prog: self.d._reindexar_documentos(cid, progreso=prog),
        )

    def _pasada(self, coleccion_id=None, *, ahora=None):
        return self.d.pasada_vigilancia(
            coleccion_id,
            ahora=ahora,
            # Mismo trabajo que lanza la vigilancia: conserva el índice de raíces ausentes.
            ejecutar=lambda cid, prog: self.d._reindexar_documentos(
                cid, progreso=prog, conservar_ausentes=True
            ),
        )

    def _con_vigilancia(self, activa=True, intervalo_s=60):
        self._escribir("base.md", "alpha documento base")
        out = self._crear(
            [self.dir], vigilancia={"activa": activa, "intervalo_s": intervalo_s}
        )
        self.assertEqual(out["estado"], "ok", out)
        return out["coleccion"]["id"]

    # ── Contrato aditivo ────────────────────────────────────────────────────
    def test_crear_guarda_vigilancia_y_estado_la_publica(self):
        cid = self._con_vigilancia(intervalo_s=120)
        idx = self.d._leer_indice(cid)
        self.assertTrue(idx["vigilancia"]["activa"])
        self.assertEqual(idx["vigilancia"]["intervalo_s"], 120)
        self.assertEqual(
            idx["vigilancia"]["cambios"], {"altas": 0, "cambios": 0, "bajas": 0}
        )

        est = self.d.estado(cid)
        self.assertEqual(est["version_contrato"], 1)
        vig = est["coleccion"]["vigilancia"]
        self.assertTrue(vig["activa"])
        self.assertEqual(vig["intervalo_s"], 120)
        self.assertIsNone(vig["ultima"])
        self.assertEqual(vig["estado"], "pendiente")
        self.assertEqual(vig["sin_respuesta"], [])

        lista = self.d.listar()
        fila = [c for c in lista["colecciones"] if c["id"] == cid][0]
        self.assertEqual(fila["vigilancia"]["intervalo_s"], 120)

    def test_intervalo_por_defecto_y_activa_por_defecto(self):
        ruta = self._escribir("uno.md", "alpha uno")
        out = self._crear([ruta], vigilancia={"intervalo_s": 300})
        self.assertEqual(out["estado"], "ok", out)
        vig = self.d.estado(out["coleccion"]["id"])["coleccion"]["vigilancia"]
        self.assertTrue(vig["activa"])
        self.assertEqual(vig["intervalo_s"], 300)

    def test_vigilancia_se_valida(self):
        ruta = self._escribir("uno.md", "alpha uno")
        casos = [
            ({"activa": "sí"}, "activa"),
            ({"intervalo_s": 30}, "intervalo"),
            ({"intervalo_s": 60.5}, "intervalo"),
            ({"intervalo_s": True}, "intervalo"),
            (["no", "objeto"], "objeto"),
        ]
        for vigilancia, esperado in casos:
            out = self._crear([ruta], vigilancia=vigilancia)
            self.assertEqual(out["estado"], "error", vigilancia)
            self.assertIn(esperado, out["error"]["mensaje"].lower(), out)
            self.assertEqual(out["error"]["campo"], "vigilancia")

    def test_coleccion_sin_vigilancia_no_cambia(self):
        ruta = self._escribir("uno.md", "alpha uno")
        out = self._crear([ruta])
        self.assertEqual(out["estado"], "ok", out)
        cid = out["coleccion"]["id"]
        self.assertNotIn("vigilancia", self.d._leer_indice(cid))
        self.assertNotIn("vigilancia", self.d.estado(cid)["coleccion"])
        self.assertNotIn(
            "vigilancia", [c for c in self.d.listar()["colecciones"] if c["id"] == cid][0]
        )
        # La pasada no toca esta colección: no aparece en el barrido.
        self.assertEqual([c for c in self._pasada()["colecciones"] if c["id"] == cid], [])

    def test_vigilancia_inactiva_no_se_barre(self):
        cid = self._con_vigilancia(activa=False)
        self._escribir("nuevo.md", "alpha nuevo")
        self.assertEqual(self._pasada(cid)["colecciones"], [])
        self.assertFalse(self.d.estado(cid)["coleccion"]["vigilancia"]["activa"])
        idx = self.d._leer_indice(cid)
        self.assertIsNone(idx["vigilancia"]["ultima"])
        self.assertEqual(len(idx["archivos"]), 1)

    # ── Diferencial altas / cambios / bajas ─────────────────────────────────
    def test_altas_cambios_bajas_y_consultar_actualizado(self):
        a = self._escribir("a.md", "alpha contenido original")
        self._escribir("b.md", "bravo contenido intacto")
        c = self._escribir("c.md", "charlie se va a borrar")
        out = self._crear([self.dir], vigilancia={"activa": True, "intervalo_s": 60})
        self.assertEqual(out["estado"], "ok", out)
        cid = out["coleccion"]["id"]

        # Un archivo nuevo, otro modificado con contenido y mtime posteriores, y uno borrado.
        nuevo = self._escribir("d.md", "delta archivo nuevo")
        with open(a, "w", encoding="utf-8") as f:
            f.write("alpha contenido renovado")
        t = time.time() + 5
        os.utime(a, (t, t))
        os.remove(c)

        extraidos: list[str] = []
        original = self.d._extraer

        def _espia(ruta):
            extraidos.append(ruta)
            return original(ruta)

        with mock.patch.object(self.d, "_extraer", _espia):
            res = self._pasada(cid)

        fila = res["colecciones"][0]
        self.assertEqual(res["version_contrato"], 1)
        self.assertTrue(fila["revisada"])
        self.assertEqual(
            (fila["altas"], fila["cambios"], fila["bajas"]), (1, 1, 1), fila
        )
        self.assertEqual(fila["estado"], "ok")
        self.assertIsNotNone(fila["trabajo_id"])
        # Solo se re-extraen el alta y el cambio: ni el intacto ni el borrado.
        self.assertEqual(sorted(extraidos), sorted([nuevo, a]), extraidos)

        est = self.d.estado(cid)
        self.assertEqual(
            est["coleccion"]["vigilancia"]["cambios"],
            {"altas": 1, "cambios": 1, "bajas": 1},
        )
        self.assertEqual(est["archivos"]["total"], 3)
        self.assertNotIn(c, self.d._leer_indice(cid)["archivos"])

        consulta = self.d.consultar(cid, "alpha", k=20)
        self.assertEqual(consulta["estado"], "ok", consulta)
        rutas = [r["ruta"] for r in consulta["resultados"]]
        self.assertIn(a, rutas)
        self.assertNotIn(c, rutas)
        textos = [r["fragmento"] for r in consulta["resultados"] if r["ruta"] == a]
        self.assertTrue(any("renovado" in t for t in textos), textos)

    def test_tocar_sin_cambiar_contenido_no_cuenta(self):
        ruta = self._escribir("a.md", "alpha contenido estable")
        out = self._crear([self.dir], vigilancia={"activa": True, "intervalo_s": 60})
        cid = out["coleccion"]["id"]
        t = time.time() + 5
        os.utime(ruta, (t, t))
        res = self._pasada(cid)
        fila = res["colecciones"][0]
        self.assertEqual(
            (fila["altas"], fila["cambios"], fila["bajas"]), (0, 0, 0), fila
        )
        self.assertEqual(fila["estado"], "sin_cambios")
        self.assertIsNone(fila["trabajo_id"])

    def test_intervalo_e_idempotencia(self):
        cid = self._con_vigilancia(intervalo_s=60)
        self._escribir("nuevo.md", "alpha nuevo")
        primera = self._pasada(cid, ahora=1000.0)["colecciones"][0]
        self.assertEqual(primera["altas"], 1)
        self.assertTrue(primera["revisada"])
        # Segunda pasada dentro del intervalo: no revisa ni lanza trabajo.
        segunda = self._pasada(cid, ahora=1030.0)["colecciones"][0]
        self.assertFalse(segunda["revisada"])
        self.assertEqual(segunda["estado"], "esperando")
        self.assertEqual(
            (segunda["altas"], segunda["cambios"], segunda["bajas"]), (0, 0, 0)
        )
        # Pasado el intervalo y sin diferencias: sin_cambios, sin trabajo nuevo.
        tercera = self._pasada(cid, ahora=1061.0)["colecciones"][0]
        self.assertTrue(tercera["revisada"])
        self.assertEqual(tercera["estado"], "sin_cambios")
        self.assertIsNone(tercera["trabajo_id"])

    # ── Montajes que no responden y raíces que faltan ──────────────────────
    def test_raiz_inaccesible_conserva_indice_y_no_bloquea(self):
        cid = self._con_vigilancia()
        idx_antes = self.d._leer_indice(cid)
        job_creacion = self.d._job_de(cid)["id"]
        with mock.patch.object(
            self.d._almac, "estado_ruta", return_value=(self.d._almac.INACCESIBLE, None)
        ):
            t0 = time.monotonic()
            res = self._pasada(cid)
            transcurrido = time.monotonic() - t0
        fila = res["colecciones"][0]
        self.assertLess(transcurrido, 2.0)
        self.assertTrue(fila["revisada"])
        self.assertEqual(fila["estado"], "no_responde")
        self.assertEqual(len(fila["sin_respuesta"]), 1)
        self.assertIsNone(fila["trabajo_id"])
        idx_despues = self.d._leer_indice(cid)
        self.assertEqual(idx_despues["archivos"], idx_antes["archivos"])
        self.assertEqual(len(idx_despues["fragmentos"]), len(idx_antes["fragmentos"]))
        self.assertEqual(idx_despues["vigilancia"]["estado"], "no_responde")
        self.assertEqual(len(idx_despues["vigilancia"]["sin_respuesta"]), 1)
        # No se lanzó ningún trabajo nuevo: el único es el de la creación, ya terminado.
        self.assertEqual(self.d._job_de(cid)["id"], job_creacion)

    def test_raiz_que_falta_conserva_indice(self):
        cid = self._con_vigilancia()
        idx_antes = self.d._leer_indice(cid)
        shutil.rmtree(self.dir)
        res = self._pasada(cid)
        fila = res["colecciones"][0]
        self.assertEqual(fila["estado"], "falta")
        self.assertEqual(len(fila["faltan"]), 1)
        self.assertIsNone(fila["trabajo_id"])
        idx_despues = self.d._leer_indice(cid)
        self.assertEqual(idx_despues["archivos"], idx_antes["archivos"])
        self.assertEqual(len(idx_despues["fragmentos"]), len(idx_antes["fragmentos"]))

    def test_una_raiz_caida_no_borra_sus_archivos(self):
        # Dos raíces: una responde y otra no. Las bajas solo se cuentan bajo raíces vistas.
        otra = tempfile.mkdtemp(prefix="docs-vig2-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, otra, True)
        self._escribir("a.md", "alpha uno")
        with open(os.path.join(otra, "b.md"), "w", encoding="utf-8") as f:
            f.write("bravo dos")
        out = self._crear(
            [self.dir, otra], vigilancia={"activa": True, "intervalo_s": 60}
        )
        self.assertEqual(out["estado"], "ok", out)
        cid = out["coleccion"]["id"]
        real_estado = self.d._almac.estado_ruta

        def _sonda(ruta, **kw):
            if str(ruta) == os.path.realpath(otra):
                return self.d._almac.INACCESIBLE, None
            return real_estado(ruta, **kw)

        with mock.patch.object(self.d._almac, "estado_ruta", _sonda):
            fila = self._pasada(cid)["colecciones"][0]
        self.assertEqual(fila["bajas"], 0, fila)
        self.assertEqual(fila["estado"], "sin_cambios", fila)
        self.assertEqual(len(self.d._leer_indice(cid)["archivos"]), 2)

    def test_raiz_que_falta_con_cambios_en_otra_conserva_su_indice(self):
        """Caso mixto: raíz muerta + alta en la raíz visible. El trabajo no descarta la muerta."""
        otra = tempfile.mkdtemp(prefix="docs-vig2-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, otra, True)
        real_otra = os.path.realpath(otra)
        self._escribir("a.md", "alpha uno")
        b = os.path.join(real_otra, "b.md")
        with open(b, "w", encoding="utf-8") as f:
            f.write("bravo dos")
        out = self._crear(
            [self.dir, otra], vigilancia={"activa": True, "intervalo_s": 60}
        )
        self.assertEqual(out["estado"], "ok", out)
        cid = out["coleccion"]["id"]
        idx_antes = self.d._leer_indice(cid)
        self.assertIn(b, idx_antes["archivos"])
        self.assertEqual(
            len([f for f in idx_antes["fragmentos"] if f.get("ruta") == b]), 1
        )

        # La raíz B desaparece y en la raíz A se añade un archivo: la pasada lanza trabajo.
        shutil.rmtree(otra)
        nuevo = self._escribir("nuevo.md", "alpha nuevo")

        fila = self._pasada(cid)["colecciones"][0]
        self.assertTrue(fila["revisada"], fila)
        self.assertEqual(
            (fila["altas"], fila["cambios"], fila["bajas"]), (1, 0, 0), fila
        )
        self.assertEqual(fila["estado"], "ok", fila)
        self.assertEqual(len(fila["faltan"]), 1, fila)
        self.assertIsNotNone(fila["trabajo_id"], fila)

        idx = self.d._leer_indice(cid)
        self.assertIn(b, idx["archivos"], "el archivo de la raíz ausente salió del índice")
        self.assertIn(nuevo, idx["archivos"])
        self.assertEqual(
            len([f for f in idx["fragmentos"] if f.get("ruta") == b]), 1,
            "el fragmento de la raíz ausente salió del índice",
        )
        self.assertEqual(
            len([f for f in idx["fragmentos"] if f.get("ruta") == nuevo]), 1
        )

    def test_montaje_inaccesible_en_el_trabajador_conserva_y_no_bloquea(self):
        """Sonda doble (pasada y trabajador) y el trabajador nunca toca la raíz caída."""
        otra = tempfile.mkdtemp(prefix="docs-vig2-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, otra, True)
        real_otra = os.path.realpath(otra)
        real_dir = os.path.realpath(self.dir)
        self._escribir("a.md", "alpha uno")
        b = os.path.join(real_otra, "b.md")
        with open(b, "w", encoding="utf-8") as f:
            f.write("bravo dos")
        out = self._crear(
            [self.dir, otra], vigilancia={"activa": True, "intervalo_s": 60}
        )
        self.assertEqual(out["estado"], "ok", out)
        cid = out["coleccion"]["id"]
        nuevo = self._escribir("nuevo.md", "alpha nuevo")

        real_estado = self.d._almac.estado_ruta
        sondas: dict[str, int] = {}

        def _sonda(ruta, **kw):
            clave = os.path.realpath(str(ruta))
            sondas[clave] = sondas.get(clave, 0) + 1
            if clave == real_otra:
                return self.d._almac.INACCESIBLE, None
            return real_estado(ruta, **kw)

        original = self.d._descubrir_archivos
        tocadas: list[str] = []

        def _espia(ruta, errores, visto):
            tocadas.append(os.path.realpath(str(ruta)))
            return original(ruta, errores, visto)

        with mock.patch.object(self.d._almac, "estado_ruta", _sonda), \
                mock.patch.object(self.d, "_descubrir_archivos", _espia):
            t0 = time.monotonic()
            fila = self._pasada(cid)["colecciones"][0]
            transcurrido = time.monotonic() - t0

        self.assertLess(transcurrido, 2.0, "el trabajador se quedó esperando el montaje")
        print(f"INTERNO: montaje inaccesible: {transcurrido * 1000:.1f} ms, sondas={sondas}")
        self.assertEqual(fila["estado"], "ok", fila)
        self.assertEqual((fila["altas"], fila["bajas"]), (1, 0), fila)
        self.assertEqual(fila["sin_respuesta"], [real_otra], fila)
        # Sonda doble: una vez en la pasada y otra en el trabajador, por raíz.
        self.assertEqual(sondas.get(real_otra), 2, sondas)
        self.assertEqual(sondas.get(real_dir), 2, sondas)
        # El descubrimiento del trabajador no recibe la raíz caída.
        self.assertNotIn(real_otra, tocadas, tocadas)
        idx = self.d._leer_indice(cid)
        self.assertIn(b, idx["archivos"])
        self.assertIn(nuevo, idx["archivos"])
        self.assertEqual(
            len([f for f in idx["fragmentos"] if f.get("ruta") == b]), 1
        )

    def test_el_trabajo_de_la_vigilancia_pide_conservar_y_el_hijo_lo_respeta(self):
        """La meta del trabajo lleva la petición y `_main` (el hijo real) la aplica."""
        otra = tempfile.mkdtemp(prefix="docs-vig2-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, otra, True)
        real_otra = os.path.realpath(otra)
        self._escribir("a.md", "alpha uno")
        b = os.path.join(real_otra, "b.md")
        with open(b, "w", encoding="utf-8") as f:
            f.write("bravo dos")
        out = self._crear(
            [self.dir, otra], vigilancia={"activa": True, "intervalo_s": 60}
        )
        cid = out["coleccion"]["id"]

        shutil.rmtree(otra)
        nuevo = self._escribir("nuevo.md", "alpha nuevo")

        # La pasada sin costura `ejecutar` lanza el trabajo real: la meta debe pedir conservar.
        lanzado = []

        class _Proceso:
            pid = os.getpid()

        def _lanzar(job_id, coleccion_id):
            lanzado.append(job_id)
            return _Proceso()

        fila = self.d.pasada_vigilancia(cid, lanzar=_lanzar)["colecciones"][0]
        self.assertEqual(len(lanzado), 1, fila)
        meta = self.d.trabajos.leer(lanzado[0])["meta"]
        self.assertTrue(meta.get("conservar_ausentes"), meta)
        self.assertIn(real_otra, meta.get("raices_ausentes") or [])

        # El hijo (`_main`) lee esa meta y conserva la raíz ausente al reindexar.
        with mock.patch.object(sys, "argv", ["documentos", cid, lanzado[0]]):
            self.assertEqual(self.d._main(), 0)
        idx = self.d._leer_indice(cid)
        self.assertIn(b, idx["archivos"], "el hijo descartó la raíz ausente")
        self.assertIn(nuevo, idx["archivos"])
        self.assertEqual(
            len([f for f in idx["fragmentos"] if f.get("ruta") == b]), 1
        )

    # ── Pasada dirigida a una colección ─────────────────────────────────────
    def test_pasada_dirigida_valida_el_id(self):
        out = self._pasada("../mal")
        self.assertEqual(out["estado"], "error")
        self.assertEqual(out["error"]["codigo"], "coleccion")
        self.assertEqual(self._pasada("noexiste")["colecciones"], [])

    # ── Verbo, vigilante con plazo y punta a punta ──────────────────────────
    def test_cli_documentos_vigilar_responde_el_contrato(self):
        cid = self._con_vigilancia()
        cli = os.path.join(LIB, "bin", "modelos-control")
        entorno = {
            **os.environ,
            "GESTOR_LIB": LIB,
            "PYTHONPATH": LIB,
            "PYTHONDONTWRITEBYTECODE": "1",
        }
        r = subprocess.run(
            [sys.executable, cli, "documentos", "vigilar", cid, "--json"],
            capture_output=True,
            text=True,
            env=entorno,
            timeout=120,
        )
        self.assertEqual(r.returncode, 0, r.stderr[-2000:])
        datos = json.loads(r.stdout)
        self.assertEqual(datos["version_contrato"], 1)
        self.assertEqual(datos["estado"], "ok")
        self.assertEqual([f["id"] for f in datos["colecciones"]], [cid])
        # La tabla de órdenes se cargó sin error de forma al arrancar el CLI.
        self.assertIn('"estado": "ok"', r.stdout)

    def test_el_vigilante_no_se_cuelga_si_la_pasada_no_termina(self):
        vg = _cargar_vigilante()
        vg.PLAZO_DOCUMENTOS_S = 0.1
        with mock.patch.object(vg, "log") as registro:
            t0 = time.monotonic()
            resultado = vg.vigilar_documentos(lambda: time.sleep(3))
            transcurrido = time.monotonic() - t0
        self.assertIsNone(resultado)
        self.assertLess(transcurrido, 1.5)
        self.assertTrue(
            any("no terminó en plazo" in str(c.args[0]) for c in registro.call_args_list),
            registro.call_args_list,
        )

    def test_el_vigilante_avisa_si_una_raiz_esta_caida_aunque_no_haya_cambios(self):
        vg = _cargar_vigilante()

        def pasada_falsa():
            return {"colecciones": [{
                "id": "coleccion-x", "estado": "sin_cambios",
                "sin_respuesta": ["/Volumes/Privado/raiz"], "faltan": ["/Users/alguien/datos"]}]}

        with mock.patch.object(vg, "log") as registro:
            vg.vigilar_documentos(pasada_falsa)
        texto = " ".join(str(c.args[0]) for c in registro.call_args_list)
        self.assertIn("1 raíz(es) sin respuesta", texto)
        self.assertIn("1 ausente(s)", texto)
        self.assertNotIn("/Volumes/Privado", texto)
        self.assertNotIn("/Users/alguien", texto)

    def test_una_segunda_pasada_no_lanza_otro_hilo_si_el_anterior_sigue_vivo(self):
        vg = _cargar_vigilante()
        vg.PLAZO_DOCUMENTOS_S = 0.05
        llamadas: list[int] = []

        def pasada_lenta():
            llamadas.append(1)
            time.sleep(0.6)
            return {"colecciones": []}

        with mock.patch.object(vg, "log"):
            primera = vg.vigilar_documentos(pasada_lenta)
            segunda = vg.vigilar_documentos(pasada_lenta)
        self.assertIsNone(primera)
        self.assertIsNone(segunda)
        self.assertEqual(len(llamadas), 1, "la segunda pasada lanzó otro hilo")

    def test_el_vigilante_deja_la_coleccion_en_no_responde_con_el_indice_intacto(self):
        cid = self._con_vigilancia()
        antes = self.d._leer_indice(cid)
        vg = _cargar_vigilante()
        vg.PLAZO_DOCUMENTOS_S = 2
        with (
            mock.patch.object(self.d._almac, "estado_ruta", return_value=(self.d._almac.INACCESIBLE, None)),
            mock.patch.object(vg, "log"),
        ):
            t0 = time.monotonic()
            res = vg.vigilar_documentos(lambda: self._pasada(cid, ahora=time.time() + 10**6))
            transcurrido = time.monotonic() - t0
        fila = res["colecciones"][0]
        self.assertLess(transcurrido, 2.0)
        self.assertEqual(fila["estado"], "no_responde")
        self.assertEqual(len(fila["sin_respuesta"]), 1)
        self.assertIsNone(fila["trabajo_id"])
        despues = self.d._leer_indice(cid)
        self.assertEqual(despues["archivos"], antes["archivos"])
        self.assertEqual(len(despues["fragmentos"]), len(antes["fragmentos"]))
        self.assertEqual(despues["vigilancia"]["estado"], "no_responde")


def _cargar_vigilante():
    """Carga el vigilante con un HOME temporal propio: nada se abre bajo el HOME real.

    No se usa `pwd` ni el HOME de la cuenta. Se inyecta un HOME temporal bajo el TMPDIR de la
    prueba y se prepara ahí lo que el módulo lee al cargarse (`modelos-control`);
    `gestor_modelos` resuelve por `sys.path`, que ya lleva el backend. Al salir se restauran el
    HOME y el `sys.path` previos.
    """
    import importlib.util
    from importlib.machinery import SourceFileLoader

    previo_home = os.environ.get("HOME")
    previo_path = list(sys.path)
    home_tmp = tempfile.mkdtemp(prefix="vigilante-home-", dir=os.environ.get("TMPDIR"))
    os.environ["HOME"] = home_tmp
    try:
        _cargador = SourceFileLoader("modelos_vigilante_u6b2", os.path.join(LIB, "bin", "modelos-vigilante"))
        modulo = importlib.util.module_from_spec(
            importlib.util.spec_from_loader("modelos_vigilante_u6b2", _cargador))
        _cargador.exec_module(modulo)
        return modulo
    finally:
        shutil.rmtree(home_tmp, ignore_errors=True)
        if previo_home is None:
            os.environ.pop("HOME", None)
        else:
            os.environ["HOME"] = previo_home
        sys.path[:] = previo_path


if __name__ == "__main__":
    unittest.main()
