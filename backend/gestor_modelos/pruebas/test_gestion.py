"""Gestión segura de modelos. NUNCA toca modelos reales.

Todo ocurre en un sandbox `GESTOR_PRUEBA` bajo `<BRIDA_TMP>/pruebas-gestor`, con volumen sintético: con él,
`gestion.raiz()` es `<sandbox>/AI` y el catálogo, los overrides, el estado y los enlaces de mlx-serve son los del
sandbox. El layout imita el real: `pesos` es un FICHERO (con su alias `~/AI/models` como enlace a la raíz), GGUF
partido, snapshots de Hugging Face con blobs compartidos entre revisiones, dos altas sobre los mismos pesos, enlaces
que salen de la raíz y campos de motor (`binario`, `entorno`) que apuntan a carpetas generales. Cubre los casos
adversariales.
"""
from __future__ import annotations

import ast
import errno
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import _sin_procesos  # noqa: E402
from gestor_modelos.pruebas._cache_de_mentira import COMMIT, CacheDeMentira  # noqa: E402
NVME = os.environ.get("GESTOR_TEST_VOLUME", rutas.NVME)
NVME_PRUEBAS = rutas.NVME_PRUEBAS
CLI = os.path.join(LIB, "bin", "modelos-control")


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        raiz = tempfile.mkdtemp(prefix="gestor-g1-", dir=NVME_PRUEBAS)
        try:
            # El volumen de datos también vive en el sandbox: las operaciones de gestión exigen
            # `exigir_nvme()` y con el volumen real ausente rechazarían con `volumen`.
            volumen = os.path.join(raiz, "volumen")
            os.makedirs(volumen, exist_ok=True)
            r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_gestion", "-v"],
                               cwd=LIB, capture_output=True, text=True,
                               env={**os.environ, "GESTOR_PRUEBA": raiz, "GESTOR_TEST_INTERNO": "1",
                                    "GESTOR_PRUEBA_RAIZ": volumen,
                                    "GESTOR_LIB": LIB, "PYTHONDONTWRITEBYTECODE": "1"})
        finally:
            shutil.rmtree(raiz, ignore_errors=True)
        self.assertEqual(r.returncode, 0, r.stdout[-2500:] + r.stderr[-6000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran, omitidos = int(m_ran.group(1)) if m_ran else 0, int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


def _sha(datos: bytes) -> str:
    return hashlib.sha256(datos).hexdigest()


@unittest.skipUnless(INTERNO and rutas.aislado(), "en el subproceso aislado")
class BaseG1(unittest.TestCase):
    """Sandbox nuevo por prueba: árbol de modelos, catálogo, overrides y dobles del estado del servidor."""

    def setUp(self):
        from gestor_modelos import bibliotecas, gestion, limpieza, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        _sin_procesos.poner(self)
        self.g, self.rutas = gestion, rutas
        self.P = os.path.realpath(rutas.PRUEBA)
        # Cada prueba empieza de cero dentro del sandbox (nunca fuera: se comprueba antes de borrar).
        for nombre in ("AI", "fuera", "alias-models", "modelos-mlx", "papelera-simulada", "destino", "estado",
                       "catalogo.json", "overrides.json"):
            p = os.path.join(self.P, nombre)
            self.assertTrue(p.startswith(NVME_PRUEBAS))
            if os.path.islink(p) or os.path.isfile(p):
                os.unlink(p)
            elif os.path.isdir(p):
                shutil.rmtree(p)
        self.R = os.path.join(self.P, "AI")
        self.assertEqual(gestion.raiz(), os.path.realpath(self.R) if os.path.exists(self.R) else self.R)
        self._layout()
        self.assertEqual(gestion.raiz(), os.path.realpath(self.R))
        self.servidor = {"modelos": []}
        self.textos = []
        self.publicados = 0
        parches = [
            mock.patch.object(gestion, "_estado_servidor", lambda: self.servidor),
            mock.patch.object(gestion, "_consumidores_texto", lambda: self.textos),
            mock.patch.object(gestion, "_publicar", self._publicar),
            mock.patch.object(limpieza, "_referencias_hf", lambda historial=True: set()),
            # La biblioteca es la de la caja de arena, como la raíz de `gestion`.
            mock.patch.object(bibliotecas, "vigente", lambda: bibliotecas.Biblioteca(
                self.R, os.path.join(self.R, "huggingface", "hub"), rutas.IMAGEN)),
            mock.patch.object(bibliotecas, "hubs", lambda: [os.path.join(self.R, "huggingface", "hub")]),
        ]
        for p in parches:
            p.start()
            self.addCleanup(p.stop)

    def _publicar(self):
        self.publicados += 1

    # ── Layout real ──────────────────────────────────────────────────────────────────────────────
    def escribir(self, rel: str, datos: bytes) -> str:
        p = os.path.join(self.R, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as f:
            f.write(datos)
        return p

    def hf(self, repo: str, revisiones: dict[str, dict[str, bytes]], main: str | None = None) -> str:
        base = os.path.join(self.R, "huggingface", "hub", f"models--{repo.replace('/', '--')}")
        for rev, archivos in revisiones.items():
            for rel, datos in archivos.items():
                sha = _sha(datos)
                blob = os.path.join(base, "blobs", sha)
                os.makedirs(os.path.dirname(blob), exist_ok=True)
                if not os.path.exists(blob):
                    with open(blob, "wb") as f:
                        f.write(datos)
                enlace = os.path.join(base, "snapshots", rev, rel)
                os.makedirs(os.path.dirname(enlace), exist_ok=True)
                os.symlink(os.path.relpath(blob, os.path.dirname(enlace)), enlace)
        os.makedirs(os.path.join(base, "refs"), exist_ok=True)
        with open(os.path.join(base, "refs", "main"), "w") as f:
            f.write(main or list(revisiones)[-1])
        return base

    def _layout(self):
        R = self.R
        os.makedirs(R)
        os.makedirs(os.path.join(self.P, "fuera"))
        os.symlink(os.path.join(R, "models"), os.path.join(self.P, "alias-models"))   # como ~/AI/models
        self.alias = os.path.join(self.P, "alias-models")
        self.escribir("runtimes/llamacpp/llama-server", b"#!binario")
        os.makedirs(os.path.join(R, "huggingface", "hub"), exist_ok=True)
        # 1. GGUF suelto con un hermano SIN catalogar y una plantilla en la misma carpeta.
        self.escribir("models/Hy-GGUF/Hy-Q8_0.gguf", b"pesos-hy" * 1000)
        self.escribir("models/Hy-GGUF/Hy-Q4_K_M.gguf", b"otro-sin-catalogar" * 500)
        self.escribir("models/Hy-GGUF/chat_template.jinja", b"{{plantilla}}")
        # 2. GGUF partido.
        self.escribir("models/Split/m-00001-of-00002.gguf", b"parte1" * 300)
        self.escribir("models/Split/m-00002-of-00002.gguf", b"parte2" * 300)
        # 3. HF con dos revisiones que comparten config.json.
        self.repo_rev = self.hf("org/dosrev", {
            "aaa1": {"config.json": b'{"a":1}', "model.safetensors": b"rev1-pesos" * 200},
            "bbb2": {"config.json": b'{"a":1}', "model.safetensors": b"rev2-pesos" * 200},
        })
        # 4. HF exclusivo con dos archivos del mismo nombre en subcarpetas (unet/vae).
        self.repo_solo = self.hf("org/solo", {"ccc3": {
            "unet/model.safetensors": b"unet" * 300, "vae/model.safetensors": b"vae" * 300,
            "tokenizer.json": b'{"t":1}'}})
        # 5. MLX en carpeta, con enlace de mlx-serve como el real (~/.minimax/modelos-mlx/<id> → carpeta).
        self.escribir("models/Mlx-4bit/model.safetensors", b"mlx" * 400)
        self.escribir("models/Mlx-4bit/config.json", b'{"m":1}')
        os.makedirs(os.path.join(self.P, "modelos-mlx"))
        os.symlink(os.path.join(self.alias, "Mlx-4bit"), os.path.join(self.P, "modelos-mlx", "mlx-a"))
        # 6. Dos altas sobre el mismo archivo.
        self.escribir("models/Compartido/c.gguf", b"compartido" * 300)
        # 7. Enlace del árbol del modelo que sale de la raíz.
        with open(os.path.join(self.P, "fuera", "secreto.gguf"), "wb") as f:
            f.write(b"NO-TOCAR")
        os.makedirs(os.path.join(R, "models", "Malo"))
        os.symlink(os.path.join(self.P, "fuera", "secreto.gguf"), os.path.join(R, "models", "Malo", "m.gguf"))
        self.escribir("models/Malo/config.json", b"{}")
        # 8. Detectado por escaneo (sin override).
        self.escribir("models/Escaneado/e.gguf", b"escaneado" * 100)
        # 9. Inkling.
        self.escribir("models/Inkling/model.safetensors", b"inkling" * 100)
        hub = os.path.join(R, "huggingface", "hub")
        cat = {
            "gguf-a": {"motor": "llamacpp", "pesos": os.path.join(self.alias, "Hy-GGUF", "Hy-Q8_0.gguf"),
                       "binario": os.path.join(R, "runtimes", "llamacpp", "llama-server"),
                       "respaldo": {"pesos": os.path.join(self.alias, "Hy-GGUF", "Hy-Q8_0.gguf")},
                       "extra_args": ["--chat-template-file", os.path.join(R, "models", "Hy-GGUF", "chat_template.jinja")],
                       "entorno": {"HF_HUB_CACHE": hub, "HF_TOKEN": "hf_secreto"}},
            "split": {"motor": "llamacpp", "pesos": os.path.join(R, "models", "Split", "m-00001-of-00002.gguf")},
            "hf-rev1": {"motor": "omlx", "ruta": os.path.join(self.repo_rev, "snapshots", "aaa1")},
            "hf-solo": {"motor": "omlx", "ruta": os.path.join(self.repo_solo, "snapshots", "ccc3"),
                        "motores": {"omlx": {"ruta": os.path.join(self.repo_solo, "snapshots", "ccc3")}}},
            "mlx-a": {"motor": "mlx-serve", "ruta": os.path.join(self.P, "modelos-mlx", "mlx-a"),
                      "pesos": os.path.join(self.alias, "Mlx-4bit"),
                      "motores": {"strata": {"ruta": os.path.join(self.P, "fuera", "launch.json")}}},
            "dos-a": {"motor": "llamacpp", "pesos": os.path.join(R, "models", "Compartido", "c.gguf")},
            "dos-b": {"motor": "llamacpp", "pesos": os.path.join(self.alias, "Compartido", "c.gguf")},
            "malo": {"motor": "llamacpp", "ruta": os.path.join(R, "models", "Malo")},
            "inkling-2-mini-afinado": {"motor": "omlx", "ruta": os.path.join(R, "models", "Inkling")},
            "estructural": {"motor": "llamacpp", "pesos": os.path.join(R, "models")},
            "escaneado": {"motor": "llamacpp", "pesos": os.path.join(R, "models", "Escaneado", "e.gguf")},
        }
        with open(os.path.join(self.P, "fuera", "launch.json"), "w") as f:
            f.write("{}")
        self.cat = cat
        over = {k: v for k, v in cat.items() if k != "escaneado"}
        self.guardar(os.path.join(self.P, "catalogo.json"), {"modelos": {k: {**v, "origen": "override"}
                                                                          for k, v in cat.items()}})
        self.guardar(os.path.join(self.P, "overrides.json"), over)

    @staticmethod
    def leer(ruta):
        with open(ruta, encoding="utf-8") as f:
            return json.load(f)

    @staticmethod
    def bytes_de(ruta):
        with open(ruta, "rb") as f:
            return f.read()

    def guardar(self, ruta, datos):
        with open(ruta, "w", encoding="utf-8") as f:
            json.dump(datos, f)

    def overrides(self) -> dict:
        return self.leer(os.path.join(self.P, "overrides.json"))

    def quitar_del_catalogo(self, ident):
        cat = self.leer(os.path.join(self.P, "catalogo.json"))
        cat["modelos"].pop(ident, None)
        self.guardar(os.path.join(self.P, "catalogo.json"), cat)

    def alta(self, ident, spec):
        """Añade un modelo sintético al catálogo y a los overrides del sandbox."""
        cat = self.leer(os.path.join(self.P, "catalogo.json"))
        cat["modelos"][ident] = spec
        self.guardar(os.path.join(self.P, "catalogo.json"), cat)
        over = self.overrides()
        over[ident] = spec
        self.guardar(os.path.join(self.P, "overrides.json"), over)

    # ── Llamadas como las de la app ──────────────────────────────────────────────────────────────
    def orden(self, op, datos):
        return self.g.despachar(["gestion", op, "--json-stdin"], io.StringIO(json.dumps(datos)))

    def impacto(self, **datos):
        r = self.orden("impacto", datos)
        self.assertEqual(r["estado"], "ok", r)
        return r["datos"]

    def correr(self, op, **datos):
        """Inicia el trabajo y lo ejecuta en este proceso (el hijo real se prueba en TestCLI)."""
        with mock.patch.object(self.g, "_lanzar", lambda jid: None):
            r = self.orden(op, datos)
        if r["estado"] != "ok":
            return r, None
        jid = r["datos"]["job_id"]
        from gestor_modelos import trabajos
        t = trabajos.leer(jid)
        manejador = __import__("signal").getsignal(__import__("signal").SIGTERM)
        try:
            self.g.ejecutar_trabajo(jid)
        finally:
            __import__("signal").signal(__import__("signal").SIGTERM, manejador)
        return r, self.g.estado_trabajo(jid) if t else None

    def borrar(self, ident):
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id=ident, modo="definitivo")
        self.assertIsNotNone(d["token"], d["bloqueos"])
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            r = self.orden("eliminar", {"id": ident, "modo": "definitivo", "token": d["token"],
                                        "nombre_confirmado": ident})
        self.assertEqual(r["estado"], "ok", r)
        return r["datos"]


class TestResolucion(BaseG1):
    def test_gguf_suelto_es_el_archivo_no_la_carpeta(self):
        c = self.g.contenido("gguf-a")
        rutas_ = sorted(os.path.basename(e["ruta"]) for e in c["archivos"])
        self.assertEqual(rutas_, ["Hy-Q8_0.gguf"])   # ni el hermano sin catalogar ni la plantilla
        # binario, entorno y extra_args no son pesos: nunca entran.
        self.assertFalse(any("runtimes" in e["ruta"] or "hub" == os.path.basename(e["ruta"]) for e in c["archivos"]))
        # pesos == respaldo.pesos del MISMO modelo no lo convierte en compartido.
        self.assertEqual(c["archivos"][0]["compartido_con"], [])

    def test_gguf_partido_incluye_las_partes(self):
        nombres = sorted(os.path.basename(e["ruta"]) for e in self.g.contenido("split")["archivos"])
        self.assertEqual(nombres, ["m-00001-of-00002.gguf", "m-00002-of-00002.gguf"])

    def test_hf_resuelve_blobs_y_marca_la_otra_revision(self):
        c = self.g.contenido("hf-rev1")
        por = {e["rel"]: e for e in c["archivos"]}
        self.assertEqual(set(por), {"config.json", "model.safetensors"})
        self.assertEqual(por["config.json"]["tipo"], "blob")
        self.assertTrue(por["config.json"]["contenido_compartido"])   # mismo blob que la revisión bbb2
        self.assertFalse(por["model.safetensors"]["contenido_compartido"])
        self.assertFalse(c["unidades"][0]["exclusiva"])

    def test_dos_altas_sobre_el_mismo_archivo_se_ven_compartidas(self):
        c = self.g.contenido("dos-a")
        self.assertEqual(c["archivos"][0]["compartido_con"], ["modelo «dos-b»"])
        self.assertEqual(self.g.tamanos(c)["bytes_liberables"], 0)

    def test_campo_externo_se_excluye_e_informa(self):
        c = self.g.contenido("mlx-a")
        self.assertEqual([e["motivo"] for e in c["excluidas"]], ["externa"])
        self.assertEqual(len(c["unidades"]), 1)   # modelos-mlx/mlx-a y el alias son la misma carpeta

    def test_enlace_que_sale_de_la_raiz_rechaza(self):
        r = self.orden("impacto", {"operacion": "eliminar", "id": "malo", "modo": "definitivo"})
        self.assertEqual(r["error"]["codigo"], "enlace_externo")

    def test_ruta_estructural_bloquea(self):
        d = self.impacto(operacion="eliminar", id="estructural", modo="definitivo")
        self.assertIn("ruta_estructural", [b["codigo"] for b in d["bloqueos"]])
        self.assertIsNone(d["token"])

    def test_inventario_no_cuenta_dos_veces(self):
        r = self.orden("inventario", {})["datos"]
        por = {m["id"]: m for m in r["modelos"]}
        compartido = por["dos-a"]["bytes_total"]
        self.assertEqual(compartido, por["dos-b"]["bytes_total"])
        suma = sum(m["bytes_total"] or 0 for m in r["modelos"])
        self.assertLess(r["bytes_total"], suma)   # el compartido, el blob de revisión y split/escaneado una vez
        self.assertIsNotNone(r["volumen"]["libre"])

    def _cache_externa(self) -> tuple[str, int]:
        """Una caché de Hugging Face fuera de la biblioteca, con dos archivos: (snapshot, bytes en disco)."""
        base = os.path.join(self.P, "fuera", "hub", "models--org--externo")
        snapshot = os.path.join(base, "snapshots", "e" * 40)
        os.makedirs(os.path.join(base, "blobs"))
        os.makedirs(snapshot)
        total = 0
        for nombre, datos in (("model.gguf", b"pesos" * 9000), ("mmproj.gguf", b"vista" * 3000)):
            blob = os.path.join(base, "blobs", _sha(datos))
            with open(blob, "wb") as f:
                f.write(datos)
            os.symlink(os.path.relpath(blob, snapshot), os.path.join(snapshot, nombre))
            total += os.stat(blob).st_blocks * 512
        return snapshot, total

    def _del_inventario(self, *idents) -> list[dict]:
        por = {m["id"]: m for m in self.orden("inventario", {})["datos"]["modelos"]}
        return [por[i] for i in idents]

    def test_inventario_mide_los_pesos_de_fuera_y_no_los_vuelve_borrables(self):
        snapshot, total = self._cache_externa()
        montaje = os.path.join(self.P, "fuera", "montajes", "montado")
        os.makedirs(montaje)
        for nombre in ("model.gguf", "mmproj.gguf"):
            os.symlink(os.path.join(snapshot, nombre), os.path.join(montaje, nombre))
        antes = self.orden("inventario", {})["datos"]["bytes_total"]
        self.alta("externo", {"motor": "llamacpp", "pesos": os.path.join(snapshot, "model.gguf"),
                              "mmproj": os.path.join(snapshot, "mmproj.gguf")})
        self.alta("montado", {"motor": "omlx", "modelo_dir": montaje})
        externo, montado = self._del_inventario("externo", "montado")
        for m in (externo, montado):
            self.assertEqual((m["bytes_total"], m["bytes_liberables"], m["externo"], m["sin_medir"]),
                             (total, 0, True, None))
        self.assertEqual(externo["ruta"], os.path.join(snapshot, "model.gguf"))
        self.assertEqual(montado["ruta"], montaje)
        # Los dos usan los mismos archivos: el total del inventario los suma una vez.
        self.assertEqual(self.orden("inventario", {})["datos"]["bytes_total"], antes + total)
        self.assertEqual(self.orden("tamano", {"id": "externo"})["datos"]["bytes_total"], total)
        # Medirlos no los convierte en contenido gestionable.
        self.assertEqual(self.g.contenido("externo")["archivos"], [])
        self.assertEqual(self.g.contenido("montado")["archivos"], [])

    def test_lo_que_no_se_puede_medir_no_vale_cero(self):
        snapshot, _ = self._cache_externa()
        self.alta("sin-pesos", {"motor": "llamacpp", "pesos": os.path.join(snapshot, "no-esta.gguf"),
                                "mmproj": os.path.join(snapshot, "mmproj.gguf")})
        self.alta("sin-ruta", {"motor": "ollama", "modelo_ollama": "org/modelo"})
        sin_pesos, sin_ruta, comun = self._del_inventario("sin-pesos", "sin-ruta", "estructural")
        self.assertEqual((sin_pesos["bytes_total"], sin_pesos["sin_medir"]), (None, "ausente"))
        self.assertEqual((sin_ruta["bytes_total"], sin_ruta["sin_medir"]), (None, "sin_ruta"))
        self.assertEqual((comun["bytes_total"], comun["sin_medir"]), (None, "estructural"))

    def test_si_solo_falta_una_pieza_auxiliar_mide_el_resto_y_la_nombra(self):
        snapshot, _ = self._cache_externa()
        pesos, falta = os.path.join(snapshot, "model.gguf"), os.path.join(snapshot, "no-esta.gguf")
        medido = os.stat(pesos).st_blocks * 512
        for ident, campos, piezas in (("sin-vision", {"mmproj": falta}, ["vision"]),
                                      ("sin-borrador", {"draft": falta}, ["borrador"]),
                                      ("sin-ninguna", {"draft_gguf": falta, "mmproj": falta}, ["borrador", "vision"]),
                                      ("completo", {}, [])):
            with self.subTest(ident):
                self.alta(ident, {"motor": "llamacpp", "pesos": pesos, **campos})
                m = self._del_inventario(ident)[0]
                self.assertEqual((m["bytes_total"], m["sin_medir"], m["faltan"], m["ruta"]),
                                 (medido, None, piezas, pesos))
                self.assertEqual(self.orden("tamano", {"id": ident})["datos"]["faltan"], piezas)

    def test_los_pesos_que_solo_declara_el_motor_tambien_tienen_carpeta(self):
        snapshot, _ = self._cache_externa()
        pesos = os.path.join(snapshot, "model.gguf")
        otro = os.path.join(snapshot, "mmproj.gguf")
        self.alta("por-motor", {"motor": "llamacpp", "motor_elegido": "omlx",
                                "motores": {"llamacpp": {"pesos": otro}, "omlx": {"pesos": pesos}}})
        self.alta("por-motor-sin-pesos", {"motor": "omlx", "motores": {"omlx": {"pesos": pesos + ".no"}}})
        completo, vacio = self._del_inventario("por-motor", "por-motor-sin-pesos")
        self.assertEqual((completo["ruta"], completo["externo"], completo["sin_medir"]), (pesos, True, None))
        self.assertEqual((vacio["ruta"], vacio["sin_medir"]), (None, "ausente"))

    def test_mide_tambien_las_subcarpetas_enlazadas(self):
        snapshot, total = self._cache_externa()
        carpeta = os.path.join(self.P, "fuera", "con-enlace")
        os.makedirs(carpeta)
        os.symlink(snapshot, os.path.join(carpeta, "pesos"))
        # Un enlace que vuelve a su propia carpeta no la cuenta dos veces ni deja la medida dando vueltas.
        os.symlink(carpeta, os.path.join(carpeta, "bucle"))
        self.alta("con-enlace", {"motor": "omlx", "modelo_dir": carpeta})
        self.assertEqual(self._del_inventario("con-enlace")[0]["bytes_total"], total)

    def test_un_borrador_que_solo_es_un_repositorio_no_impide_medir(self):
        snapshot, _ = self._cache_externa()
        self.alta("con-draft", {"motor": "omlx", "pesos": os.path.join(snapshot, "model.gguf"), "draft": "org/borrador"})
        self.assertIsNone(self._del_inventario("con-draft")[0]["sin_medir"])


class TestUsoYConfirmacion(BaseG1):
    def test_inkling_protegido_por_patron(self):
        d = self.impacto(operacion="eliminar", id="inkling-2-mini-afinado", modo="papelera")
        self.assertEqual(d["bloqueos"][0]["codigo"], "protegido")
        self.assertIsNone(d["token"])

    def test_cargado_en_el_servidor_bloquea(self):
        self.servidor = {"modelos": [{"id": "gguf-a", "activo": True, "usuarios": ["OMP"]}]}
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id="gguf-a", modo="definitivo")
        self.assertEqual([b["codigo"] for b in d["bloqueos"]], ["cargado"])
        self.assertEqual(d["consumidores"]["harnesses"], ["OMP"])

    def test_archivo_abierto_bloquea_con_limpieza_en_uso(self):
        with open(os.path.join(self.R, "models", "Hy-GGUF", "Hy-Q8_0.gguf"), "rb"):
            d = self.impacto(operacion="eliminar", id="gguf-a", modo="definitivo")
        self.assertIn("en_uso", [b["codigo"] for b in d["bloqueos"]])

    def test_consumidores_motores_y_configuraciones(self):
        self.textos = [(os.path.join(self.P, ".config", "opencode", "opencode.json"), '{"model": "gguf-a"}'),
                       (os.path.join(self.P, "catalogo.json"), "gguf-a")]
        with mock.patch.object(self.g.rutas, "CATALOGO", os.path.join(self.P, "catalogo.json")):
            d = self.impacto(operacion="eliminar", id="gguf-a", modo="definitivo")
        self.assertEqual(d["consumidores"]["motores"], ["llamacpp"])
        self.assertEqual(len(d["consumidores"]["configuraciones"]), 1)   # el propio catálogo no cuenta

    def test_token_ligado_a_objetivo_uso_unico_y_huella(self):
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id="split", modo="definitivo")
            r = self.orden("eliminar", {"id": "gguf-a", "modo": "definitivo", "token": d["token"],
                                        "nombre_confirmado": "gguf-a"})
            self.assertEqual(r["error"]["codigo"], "token_ajeno")
            # El modelo cambia tras la confirmación: el token deja de valer.
            with open(os.path.join(self.R, "models", "Split", "m-00002-of-00002.gguf"), "ab") as f:
                f.write(b"x")
            r = self.orden("eliminar", {"id": "split", "modo": "definitivo", "token": d["token"],
                                        "nombre_confirmado": "split"})
            self.assertEqual(r["error"]["codigo"], "impacto_cambiado")
            d = self.impacto(operacion="eliminar", id="split", modo="definitivo")
            ok = self.orden("eliminar", {"id": "split", "modo": "definitivo", "token": d["token"],
                                         "nombre_confirmado": "split"})
            self.assertEqual(ok["estado"], "ok", ok)
            otra = self.orden("eliminar", {"id": "split", "modo": "definitivo", "token": d["token"],
                                           "nombre_confirmado": "split"})
            self.assertEqual(otra["estado"], "error")

    def test_token_caducado(self):
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id="split", modo="definitivo")
            ruta = self.g._ruta_token(d["token"])
            rec = self.leer(ruta)
            rec["expira"] = time.time() - 1
            self.guardar(ruta, rec)
            r = self.orden("eliminar", {"id": "split", "modo": "definitivo", "token": d["token"],
                                        "nombre_confirmado": "split"})
        self.assertEqual(r["error"]["codigo"], "token_caducado")

    def test_definitivo_exige_escribir_el_nombre(self):
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id="split", modo="definitivo")
            r = self.orden("eliminar", {"id": "split", "modo": "definitivo", "token": d["token"],
                                        "nombre_confirmado": "Split"})
        self.assertEqual(r["error"]["codigo"], "nombre_no_coincide")
        self.assertTrue(os.path.exists(os.path.join(self.R, "models", "Split", "m-00001-of-00002.gguf")))


class TestEliminar(BaseG1):
    def test_eliminar_toma_el_cerrojo_del_modelo(self):
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id="gguf-a", modo="definitivo")
        cerrojo = self.g.util.cerrojo
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None), \
                mock.patch.object(self.g.util, "cerrojo", wraps=cerrojo) as espiar:
            r = self.orden("eliminar", {"id": "gguf-a", "modo": "definitivo", "token": d["token"],
                                         "nombre_confirmado": "gguf-a"})
        self.assertEqual(r["estado"], "ok", r)
        rutas_cerrojo = [llamada.args[0] for llamada in espiar.call_args_list]
        self.assertIn(self.g.rutas.estado("gestion-gguf-a.lock"), rutas_cerrojo)

    def test_eliminar_lora_incluye_sus_dos_sidecars(self):
        ruta = os.path.join(self.R, "imagen", "loras", "estilo.safetensors")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        for sufijo, contenido in (("", b"pesos"), (".civitai.json", b"{}"), (".hf.json", b"{}")):
            with open(ruta + sufijo, "wb") as archivo:
                archivo.write(contenido)

        datos = self.g.contenido("loras/estilo.safetensors", estricto=True)
        rutas = {archivo["ruta"] for archivo in datos["archivos"]}
        self.assertEqual(rutas, {ruta, ruta + ".civitai.json", ruta + ".hf.json"})

        self.borrar("loras/estilo.safetensors")
        self.assertFalse(any(os.path.exists(p) for p in rutas))

    def test_gguf_suelto_deja_el_hermano_y_lo_ajeno(self):
        r = self.borrar("gguf-a")
        carpeta = os.path.join(self.R, "models", "Hy-GGUF")
        self.assertEqual(sorted(os.listdir(carpeta)), ["Hy-Q4_K_M.gguf", "chat_template.jinja"])
        self.assertTrue(os.path.exists(os.path.join(self.R, "runtimes", "llamacpp", "llama-server")))
        self.assertTrue(os.path.isdir(os.path.join(self.R, "huggingface", "hub")))
        self.assertNotIn("gguf-a", self.overrides())
        self.assertGreaterEqual(r["bytes_liberados"], len(b"pesos-hy" * 1000))
        self.assertEqual(self.publicados, 1)

    def test_hf_conserva_el_blob_de_la_otra_revision_y_limpia_residuos(self):
        blob_comun = os.path.realpath(os.path.join(self.repo_rev, "snapshots", "bbb2", "config.json"))
        blob_propio = os.path.realpath(os.path.join(self.repo_rev, "snapshots", "aaa1", "model.safetensors"))
        self.borrar("hf-rev1")
        self.assertTrue(os.path.exists(blob_comun))
        self.assertFalse(os.path.exists(blob_propio))
        self.assertFalse(os.path.exists(os.path.join(self.repo_rev, "snapshots", "aaa1")))
        self.assertTrue(os.path.exists(os.path.join(self.repo_rev, "snapshots", "bbb2", "config.json")))
        self.assertEqual(self.bytes_de(os.path.join(self.repo_rev, "refs", "main")), b"bbb2")   # no era de aaa1

    def test_hf_exclusivo_quita_el_repo_entero(self):
        self.borrar("hf-solo")
        self.assertFalse(os.path.exists(self.repo_solo))
        self.assertTrue(os.path.isdir(os.path.join(self.R, "huggingface", "hub")))

    def test_hf_residuos_trees_auxiliares_y_repo_completo(self):
        repo = self.hf("org/conaux", {"ddd4": {"Qwen3-0.6B-Q8_0.gguf": b"pesos" * 300, "README.md": b"lee-me" * 100}})
        trees = os.path.join(repo, "trees", "ddd4.json")
        os.makedirs(os.path.dirname(trees), exist_ok=True)
        with open(trees, "w") as archivo:
            archivo.write("{}")
        fuera = os.path.join(self.P, "fuera", "no-tocar.json")
        with open(fuera, "wb") as archivo:
            archivo.write(b"NO-TOCAR")
        os.symlink(fuera, os.path.join(repo, "trees", "ajena.json"))  # metadato ajeno: no se sigue
        self.alta(
            "hf-aux", {"motor": "llamacpp", "pesos": os.path.join(repo, "snapshots", "ddd4", "Qwen3-0.6B-Q8_0.gguf")}
        )

        self.borrar("hf-aux")

        self.assertFalse(os.path.lexists(os.path.join(repo, "snapshots", "ddd4")))
        self.assertFalse(os.path.lexists(trees))
        self.assertFalse(os.path.exists(repo))  # solo era de este modelo
        self.assertTrue(os.path.exists(fuera))  # el enlace de trees no se siguió
        self.assertEqual(self.bytes_de(fuera), b"NO-TOCAR")

    def test_hf_blob_compartido_entre_dos_modelos_no_se_borra(self):
        self.alta("hf-rev2", {"motor": "omlx", "ruta": os.path.join(self.repo_rev, "snapshots", "bbb2")})
        blob_comun = os.path.realpath(os.path.join(self.repo_rev, "snapshots", "bbb2", "config.json"))
        trees1 = os.path.join(self.repo_rev, "trees", "aaa1.json")
        trees2 = os.path.join(self.repo_rev, "trees", "bbb2.json")
        for p in (trees1, trees2):
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w") as archivo:
                archivo.write("{}")

        self.borrar("hf-rev1")

        self.assertTrue(os.path.exists(blob_comun))  # compartido con hf-rev2: no se toca
        self.assertTrue(os.path.exists(os.path.join(self.repo_rev, "snapshots", "bbb2", "config.json")))
        self.assertFalse(os.path.lexists(trees1))  # metadato de la revisión retirada
        self.assertTrue(os.path.exists(trees2))

    def test_mlx_solo_retira_enlaces_del_modelo_y_nunca_archivos(self):
        pesos = self.escribir("models/SoloMLX/s.gguf", b"solo-mlx" * 200)
        base = os.path.join(self.P, "modelos-mlx", "gguf-b")
        os.makedirs(base)
        os.symlink(pesos, os.path.join(base, "s.gguf"))
        os.symlink(
            os.path.join(self.R, "models", "Mlx-4bit", "model.safetensors"), os.path.join(base, "ajeno.safetensors")
        )
        nota = os.path.join(base, "nota.txt")
        with open(nota, "w") as archivo:
            archivo.write("no tocar")
        self.alta(
            "gguf-b",
            {
                "motor": "llamacpp",
                "pesos": pesos,
                "motores": {"mlx-serve": {"motor": "mlx-serve", "ruta": base, "pesos": pesos}},
            },
        )

        self.borrar("gguf-b")

        self.assertFalse(os.path.lexists(os.path.join(base, "s.gguf")))
        self.assertTrue(os.path.lexists(os.path.join(base, "ajeno.safetensors")))
        self.assertTrue(os.path.exists(nota))
        self.assertTrue(os.path.isdir(base))

    def test_mlx_retira_el_enlace_de_un_modelo_hf(self):
        """Un modelo HF servido con mlx-serve deja el enlace real en la caché: su destino es el blob, no el
        archivo de la instantánea, y aun así se retira al desinstalar."""
        base = os.path.join(self.P, "modelos-mlx", "hf-mlx")
        os.makedirs(base)
        archivo = os.path.join(self.repo_rev, "snapshots", "aaa1", "model.safetensors")
        os.symlink(archivo, os.path.join(base, "model.safetensors"))
        blob = os.path.realpath(archivo)
        self.alta(
            "hf-mlx",
            {
                "motor": "mlx-serve",
                "ruta": os.path.join(self.repo_rev, "snapshots", "aaa1"),
                "motores": {
                    "mlx-serve": {
                        "motor": "mlx-serve",
                        "ruta": base,
                        "pesos": os.path.join(self.repo_rev, "snapshots", "aaa1"),
                    }
                },
            },
        )

        self.borrar("hf-mlx")

        self.assertFalse(os.path.lexists(os.path.join(base, "model.safetensors")))
        self.assertFalse(os.path.lexists(base))
        self.assertTrue(os.path.exists(blob))

    def test_mlx_no_retira_un_enlace_a_otra_revision_del_mismo_repo(self):
        base = os.path.join(self.P, "modelos-mlx", "hf-otra")
        os.makedirs(base)
        os.symlink(
            os.path.join(self.repo_rev, "snapshots", "bbb2", "model.safetensors"),
            os.path.join(base, "ajena.safetensors"),
        )
        self.alta("hf-otra", {"motor": "mlx-serve", "ruta": os.path.join(self.repo_rev, "snapshots", "aaa1")})

        self.borrar("hf-otra")

        self.assertTrue(os.path.lexists(os.path.join(base, "ajena.safetensors")))

    def test_mlx_carpeta_vacia_se_retira(self):
        pesos = self.escribir("models/SoloVacio/v.gguf", b"solo-vacio" * 100)
        base = os.path.join(self.P, "modelos-mlx", "vacio")
        os.makedirs(base)
        os.symlink(pesos, os.path.join(base, "v.gguf"))
        self.alta("vacio", {"motor": "llamacpp", "pesos": pesos})

        self.borrar("vacio")

        self.assertFalse(os.path.lexists(base))

    def test_residuos_hf_no_sale_del_repo(self):
        fuera = os.path.join(self.P, "fuera", "repo-falso")
        os.makedirs(fuera, exist_ok=True)
        with open(os.path.join(fuera, "dato"), "wb") as archivo:
            archivo.write(b"NO-TOCAR")
        enlace = os.path.join(self.R, "huggingface", "hub", "models--org--falso")
        os.symlink(fuera, enlace)

        hechos = self.g._residuos_hf({"repo": enlace, "revision": "zzz"})

        self.assertEqual(hechos, [])
        self.assertEqual(self.bytes_de(os.path.join(fuera, "dato")), b"NO-TOCAR")
        self.assertTrue(os.path.islink(enlace))

    def test_borrar_arbol_no_sigue_una_sustitucion_entre_validar_y_borrar(self):
        """TOCTOU: entre la validación y el borrado, la carpeta validada se cambia por un enlace al exterior. El borrado
        va por descriptores: aborta, no sigue el enlace y el centinela sobrevive."""
        repo = self.hf("org/toctou", {"rr1": {"peso.bin": b"pesos" * 200}})
        snap = os.path.join(repo, "snapshots", "rr1")
        victima = os.path.join(self.P, "fuera", "centinela-toctou")
        os.makedirs(victima)
        secreto = os.path.join(victima, "secreto")
        with open(secreto, "wb") as archivo:
            archivo.write(b"NO-TOCAR")
        llamadas = []

        def gancho(ruta):
            llamadas.append(ruta)
            os.rename(snap, snap + "-original")
            os.symlink(victima, snap)

        self.assertFalse(self.g._borrar_arbol(snap, repo, gancho=gancho))
        self.assertEqual(llamadas, [snap])
        self.assertEqual(self.bytes_de(secreto), b"NO-TOCAR")
        self.assertTrue(os.path.isdir(victima))
        self.assertTrue(os.path.isdir(snap + "-original"))  # el árbol real no se tocó
        # Sin la comprobación de identidad de la base, el recorrido seguiría por el descriptor y borraría el contenido.
        self.assertTrue(os.path.isfile(os.path.join(snap + "-original", "peso.bin")))

        # Sin sustitución, la misma llamada sí borra el árbol (y solo él).
        os.unlink(snap)
        os.rename(snap + "-original", snap)
        self.assertTrue(self.g._borrar_arbol(snap, repo))
        self.assertFalse(os.path.lexists(snap))
        self.assertEqual(self.bytes_de(secreto), b"NO-TOCAR")

    def test_vaciar_no_sigue_una_carpeta_cambiada_por_otra_entre_stat_y_open(self):
        """Carrera: entre el lstat de un descendiente y su apertura, esa carpeta se cambia por otra carpeta vecina
        con un centinela. Debe abortar sin borrar el centinela ni tocar el original."""
        repo = self.hf("org/carrera-carpeta", {"rc1": {"sub/f.bin": b"pesos" * 200}})
        snap = os.path.join(repo, "snapshots", "rc1")
        sub = os.path.join(snap, "sub")
        vecino = os.path.join(self.P, "fuera", "vecino-carpeta")
        os.makedirs(vecino)
        with open(os.path.join(vecino, "NO-BORRAR"), "wb") as archivo:
            archivo.write(b"NO-TOCAR")
        hechos = []

        def gancho(dirfd, nombre):
            if nombre == "sub" and not hechos:
                hechos.append(nombre)
                os.rename(nombre, nombre + "-original", src_dir_fd=dirfd, dst_dir_fd=dirfd)
                os.rename(vecino, sub)

        self.assertFalse(self.g._borrar_arbol(snap, repo, gancho_hijo=gancho))
        self.assertEqual(hechos, ["sub"])
        centinela = os.path.join(sub, "NO-BORRAR")
        self.assertTrue(os.path.exists(centinela), "el centinela del vecino se ha borrado")
        self.assertEqual(self.bytes_de(centinela), b"NO-TOCAR")
        self.assertTrue(os.path.lexists(os.path.join(sub + "-original", "f.bin")))

    def test_vaciar_no_borra_un_archivo_cambiado_por_otro_entre_listar_y_borrar(self):
        """Mismo ataque sobre un archivo: el archivo visto se cambia por otro con un centinela justo antes de
        desenlazarlo. La comprobación previa al unlink debe abortar y el centinela debe sobrevivir."""
        repo = self.hf("org/carrera-archivo", {"rc2": {"f.bin": b"pesos" * 200}})
        snap = os.path.join(repo, "snapshots", "rc2")
        vecino = os.path.join(self.P, "fuera", "vecino-archivo")
        os.makedirs(vecino)
        with open(os.path.join(vecino, "NO-BORRAR"), "wb") as archivo:
            archivo.write(b"NO-TOCAR")
        hechos = []

        def gancho(dirfd, nombre):
            if nombre == "f.bin" and not hechos:
                hechos.append(nombre)
                os.rename(nombre, nombre + "-original", src_dir_fd=dirfd, dst_dir_fd=dirfd)
                os.rename(os.path.join(vecino, "NO-BORRAR"), os.path.join(snap, nombre))

        self.assertFalse(self.g._borrar_arbol(snap, repo, gancho_hijo=gancho))
        self.assertEqual(hechos, ["f.bin"])
        self.assertTrue(os.path.exists(os.path.join(snap, "f.bin")), "el centinela del vecino se ha borrado")
        self.assertEqual(self.bytes_de(os.path.join(snap, "f.bin")), b"NO-TOCAR")
        self.assertTrue(os.path.islink(os.path.join(snap, "f.bin-original")))

    def test_mlx_no_borra_fuera_si_la_base_se_sustituye_durante_el_borrado(self):
        """La carpeta base de enlaces MLX se cambia por un enlace a un vecino que tiene un enlace `placeholder` hacia
        el archivo del modelo. El borrado va por el descriptor de la base validada: el `placeholder` del vecino
        sobrevive y el archivo objetivo no se toca (falla si se vuelve a borrar por ruta)."""
        top = os.path.join(self.R, "models", "SustMLX")
        os.makedirs(top)
        objetivo = os.path.join(top, "model.gguf")
        with open(objetivo, "wb") as archivo:
            archivo.write(b"pesos" * 200)
        base = os.path.join(self.P, "modelos-mlx", "sust-mlx")
        os.makedirs(base)
        os.symlink(objetivo, os.path.join(base, "placeholder"))
        vecino = os.path.join(self.P, "fuera", "vecino-mlx")
        os.makedirs(vecino)
        os.symlink(objetivo, os.path.join(vecino, "placeholder"))
        hechos = []

        def gancho(dirfd, nombre):
            if nombre == "placeholder" and not hechos:
                hechos.append(nombre)
                os.rename(base, base + "-original")
                os.symlink(vecino, base)

        quitados = self.g._limpiar_enlaces_mlx("sust-mlx", [{"tipo": "carpeta", "top": top}], gancho_hijo=gancho)

        self.assertEqual(hechos, ["placeholder"])
        self.assertTrue(os.path.islink(os.path.join(vecino, "placeholder")), "se borró un enlace del vecino")
        self.assertTrue(os.path.exists(objetivo))
        self.assertFalse(os.path.lexists(os.path.join(base + "-original", "placeholder")))
        self.assertEqual(len(quitados), 1)

    def test_residuos_trees_no_borra_fuera_si_la_carpeta_se_sustituye(self):
        repo = os.path.join(self.R, "huggingface", "hub", "models--org--trees-sust")
        trees = os.path.join(repo, "trees")
        os.makedirs(trees)
        with open(os.path.join(trees, "rt1.json"), "w", encoding="utf-8") as archivo:
            archivo.write("{}")
        vecino = os.path.join(self.P, "fuera", "vecino-trees")
        os.makedirs(vecino)
        with open(os.path.join(vecino, "rt1.json"), "wb") as archivo:
            archivo.write(b"NO-TOCAR")
        hechos = []

        def gancho(dirfd, nombre):
            if nombre == "rt1.json" and not hechos:
                hechos.append(nombre)
                os.rename(trees, trees + "-original")
                os.symlink(vecino, trees)

        self.g._residuos_hf({"repo": repo, "revision": "rt1"}, gancho_hijo=gancho)

        self.assertEqual(hechos, ["rt1.json"])
        self.assertTrue(os.path.exists(os.path.join(vecino, "rt1.json")), "se borró el archivo del vecino")
        self.assertEqual(self.bytes_de(os.path.join(vecino, "rt1.json")), b"NO-TOCAR")

    def test_residuos_refs_no_borra_fuera_si_la_carpeta_se_sustituye(self):
        repo = os.path.join(self.R, "huggingface", "hub", "models--org--refs-sust")
        refs = os.path.join(repo, "refs")
        os.makedirs(refs)
        with open(os.path.join(refs, "main"), "w", encoding="utf-8") as archivo:
            archivo.write("rf1\n")
        vecino = os.path.join(self.P, "fuera", "vecino-refs")
        os.makedirs(vecino)
        with open(os.path.join(vecino, "main"), "w", encoding="utf-8") as archivo:
            archivo.write("rf1\n")
        hechos = []

        def gancho(dirfd, nombre):
            if nombre == "main" and not hechos:
                hechos.append(nombre)
                os.rename(refs, refs + "-original")
                os.symlink(vecino, refs)

        self.g._residuos_hf({"repo": repo, "revision": "rf1"}, gancho_hijo=gancho)

        self.assertEqual(hechos, ["main"])
        self.assertTrue(os.path.exists(os.path.join(vecino, "main")), "se borró la referencia del vecino")

    def test_rmdir_vacias_no_retira_fuera_una_carpeta_sustituida(self):
        top = os.path.join(self.R, "vacias-sust")
        os.makedirs(os.path.join(top, "vacio"))
        vecino = os.path.join(self.P, "fuera", "vecino-vacias")
        os.makedirs(os.path.join(vecino, "vacio"))
        hechos = []

        def gancho(dirfd, nombre):
            if nombre == "vacio" and not hechos:
                hechos.append(nombre)
                os.rename(top, top + "-original")
                os.symlink(vecino, top)

        self.g._rmdir_vacias(top, self.R, gancho_hijo=gancho)

        self.assertEqual(hechos, ["vacio"])
        self.assertTrue(os.path.isdir(os.path.join(vecino, "vacio")), "se retiró una carpeta ajena")
        self.assertFalse(os.path.lexists(os.path.join(top + "-original", "vacio")))

    def test_desenlazar_verificado_no_borra_un_archivo_sustituido(self):
        """Operación de `gestion eliminar` (blobs y enlaces): si el archivo medido se cambia por otro antes de
        desenlazarlo, no se borra nada y el archivo ajeno sobrevive (falla sin la comprobación por inodo)."""
        ruta = self.escribir("models/Desen/blob.bin", b"blob" * 100)
        vista = os.lstat(ruta)
        vecino = os.path.join(self.P, "fuera", "vecino-desen")
        os.makedirs(vecino)
        centinela = os.path.join(vecino, "NO-BORRAR")
        with open(centinela, "wb") as archivo:
            archivo.write(b"NO-TOCAR")

        def gancho(r):
            os.rename(r, r + "-original")
            os.rename(centinela, r)

        self.assertEqual(self.g._desenlazar_verificado(ruta, vista.st_dev, vista.st_ino, gancho), "cambiado")
        self.assertEqual(self.bytes_de(ruta), b"NO-TOCAR")
        self.assertTrue(os.path.exists(ruta + "-original"))
        # Sin sustitución, el mismo elemento sí se desenlaza.
        otro = self.escribir("models/Desen/otro.bin", b"otro" * 100)
        vista_otro = os.lstat(otro)
        self.assertEqual(self.g._desenlazar_verificado(otro, vista_otro.st_dev, vista_otro.st_ino), "borrado")
        self.assertFalse(os.path.lexists(otro))

    def test_desenlazar_verificado_no_sigue_la_carpeta_sustituida_al_borrar(self):
        """Tras comprobar el elemento, su carpeta se sustituye por un enlace ajeno. El desenlace va por el descriptor
        de la carpeta medida: borra el original y el archivo ajeno sobrevive (falla si se borra por ruta)."""
        ruta = self.escribir("models/DesenP/blob.bin", b"blob" * 100)
        vista = os.lstat(ruta)
        carpeta = os.path.dirname(ruta)
        vecino = os.path.join(self.P, "fuera", "vecino-carpeta")
        os.makedirs(vecino)
        centinela = os.path.join(vecino, "blob.bin")
        with open(centinela, "wb") as archivo:
            archivo.write(b"NO-TOCAR")

        def gancho_previo(c):
            os.rename(c, c + "-original")
            os.symlink(vecino, c)

        self.assertEqual(self.g._desenlazar_verificado(ruta, vista.st_dev, vista.st_ino, gancho_previo=gancho_previo),
                         "borrado")
        self.assertTrue(os.path.exists(centinela), "se borró el archivo ajeno por la carpeta sustituida")
        self.assertEqual(self.bytes_de(centinela), b"NO-TOCAR")
        self.assertFalse(os.path.lexists(os.path.join(carpeta + "-original", "blob.bin")))

    def _sustituir_tras_comprobar(self, rel: str):
        """Archivo medido y un `gancho_previo` que, tras la comprobación, lo aparta y pone otro con el mismo nombre."""
        ruta = self.escribir(rel, b"medido" * 50)
        vista = os.lstat(ruta)

        def gancho_previo(_carpeta):
            os.rename(ruta, ruta + "-medido")
            with open(ruta, "wb") as archivo:
                archivo.write(b"SUSTITUTO")

        return ruta, vista, gancho_previo

    def _apartados(self, carpeta: str) -> list[str]:
        return [n for n in os.listdir(carpeta) if n.startswith(".brida-borrando-")]

    def test_desenlazar_verificado_no_borra_la_entrada_sustituida_tras_comprobar(self):
        """Entre la comprobación y el desenlace se renombra el medido y aparece otro con su nombre. La entrada se aparta y
        se vuelve a medir: no es la autorizada, vuelve a su nombre y no se borra nada (falla sin la comparación
        posterior al apartado)."""
        ruta, vista, gancho_previo = self._sustituir_tras_comprobar("models/DesenE/blob.bin")
        self.assertEqual(self.g._desenlazar_verificado(ruta, vista.st_dev, vista.st_ino, gancho_previo=gancho_previo),
                         "cambiado")
        self.assertTrue(os.path.exists(ruta), "se borró el sustituto")
        self.assertEqual(self.bytes_de(ruta), b"SUSTITUTO")
        self.assertEqual(self.bytes_de(ruta + "-medido"), b"medido" * 50)
        self.assertEqual(self._apartados(os.path.dirname(ruta)), [])

    def test_desenlazar_verificado_no_pisa_el_nombre_ocupado_al_devolver(self):
        """Si al devolver la entrada su nombre ya está ocupado, no se pisa: el objeto queda con el nombre apartado,
        intacto, y el rechazo dice dónde."""
        ruta, vista, gancho_previo = self._sustituir_tras_comprobar("models/DesenO/blob.bin")
        with mock.patch.object(self.g, "_renombrar_sin_pisar", return_value=False):
            with self.assertRaises(self.g.Rechazo) as ctx:
                self.g._desenlazar_verificado(ruta, vista.st_dev, vista.st_ino, gancho_previo=gancho_previo)
        self.assertEqual(ctx.exception.codigo, "cambiado")
        apartados = self._apartados(os.path.dirname(ruta))
        self.assertEqual(len(apartados), 1)
        self.assertIn(apartados[0], ctx.exception.mensaje)
        self.assertEqual(self.bytes_de(os.path.join(os.path.dirname(ruta), apartados[0])), b"SUSTITUTO")
        self.assertEqual(self.bytes_de(ruta + "-medido"), b"medido" * 50)

    def test_desenlazar_verificado_devuelve_el_nombre_si_no_puede_borrar(self):
        """Si el desenlace del apartado falla, la entrada recupera su nombre y no queda ningún `.brida-borrando-*`."""
        ruta = self.escribir("models/DesenF/blob.bin", b"blob" * 10)
        vista = os.lstat(ruta)
        unlink_real, llamadas = os.unlink, []

        def unlink_falla_una_vez(*args, **kwargs):
            # Solo falla el borrado; lo que venga después (p. ej. la devolución por `link` + `unlink`) es real.
            llamadas.append(args)
            if len(llamadas) == 1:
                raise PermissionError(errno.EPERM, "inmutable")
            return unlink_real(*args, **kwargs)

        with mock.patch.object(self.g.os, "unlink", side_effect=unlink_falla_una_vez):
            with self.assertRaises(PermissionError):
                self.g._desenlazar_verificado(ruta, vista.st_dev, vista.st_ino)
        self.assertEqual(self.bytes_de(ruta), b"blob" * 10)
        self.assertEqual(self._apartados(os.path.dirname(ruta)), [])

    def test_desenlazar_verificado_cita_el_apartado_si_no_puede_borrar_ni_devolver(self):
        """Si no se puede borrar ni devolver el nombre, el rechazo dice dónde queda el objeto, intacto."""
        ruta = self.escribir("models/DesenG/blob.bin", b"blob" * 10)
        vista = os.lstat(ruta)
        with mock.patch.object(self.g.os, "unlink", side_effect=PermissionError(errno.EPERM, "inmutable")), \
                mock.patch.object(self.g, "_renombrar_sin_pisar", return_value=False):
            with self.assertRaises(self.g.Rechazo) as ctx:
                self.g._desenlazar_verificado(ruta, vista.st_dev, vista.st_ino)
        apartados = self._apartados(os.path.dirname(ruta))
        self.assertEqual(len(apartados), 1)
        self.assertIn(apartados[0], ctx.exception.mensaje)
        self.assertEqual(self.bytes_de(os.path.join(os.path.dirname(ruta), apartados[0])), b"blob" * 10)

    def test_renombrar_sin_pisar_no_sustituye_el_destino(self):
        origen = self.escribir("models/Excl/origen", b"ORIGEN")
        destino = self.escribir("models/Excl/destino", b"DESTINO")
        carpeta = os.path.dirname(origen)
        pfd = os.open(carpeta, os.O_RDONLY | os.O_DIRECTORY)
        try:
            self.assertFalse(self.g._renombrar_sin_pisar(pfd, "origen", "destino"))
            self.assertEqual(self.bytes_de(origen), b"ORIGEN")
            self.assertEqual(self.bytes_de(destino), b"DESTINO")
            self.assertTrue(self.g._renombrar_sin_pisar(pfd, "origen", "libre"))
        finally:
            os.close(pfd)
        self.assertFalse(os.path.lexists(origen))
        self.assertEqual(self.bytes_de(os.path.join(carpeta, "libre")), b"ORIGEN")

    def test_dos_altas_quita_el_alta_y_conserva_los_pesos(self):
        r = self.borrar("dos-a")
        self.assertTrue(os.path.exists(os.path.join(self.R, "models", "Compartido", "c.gguf")))
        self.assertEqual(r["bytes_liberados"], 0)
        self.assertNotIn("dos-a", self.overrides())
        self.assertIn("dos-b", self.overrides())

    def test_carpeta_mlx_y_enlace_de_mlx_serve(self):
        self.borrar("mlx-a")
        self.assertFalse(os.path.exists(os.path.join(self.R, "models", "Mlx-4bit")))
        self.assertFalse(os.path.lexists(os.path.join(self.P, "modelos-mlx", "mlx-a")))
        self.assertTrue(os.path.exists(os.path.join(self.P, "fuera", "launch.json")))   # externa: intacta

    def test_enlace_externo_no_borra_el_archivo_de_fuera(self):
        r = self.orden("eliminar", {"id": "malo", "modo": "definitivo", "token": "x" * 32,
                                    "nombre_confirmado": "malo"})
        self.assertEqual(r["error"]["codigo"], "enlace_externo")
        self.assertEqual(self.bytes_de(os.path.join(self.P, "fuera", "secreto.gguf")), b"NO-TOCAR")

    def test_cambio_de_inodo_tras_confirmar_aborta_y_repone_el_alta(self):
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id="gguf-a", modo="definitivo")
        real = os.path.join(self.R, "models", "Hy-GGUF", "Hy-Q8_0.gguf")
        original = self.g._calcular

        def cambiar(*a, **k):
            res = original(*a, **k)
            os.rename(real, real + ".v")   # alguien lo sustituye entre la medida y el borrado
            shutil.copyfile(real + ".v", real)
            os.unlink(real + ".v")
            return res
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None), \
                mock.patch.object(self.g, "_calcular", cambiar):
            r = self.orden("eliminar", {"id": "gguf-a", "modo": "definitivo", "token": d["token"],
                                        "nombre_confirmado": "gguf-a"})
        self.assertEqual(r["error"]["codigo"], "cambiado")
        self.assertTrue(os.path.exists(real))
        self.assertIn("gguf-a", self.overrides())

    def test_escaneado_sin_alta(self):
        r = self.borrar("escaneado")
        self.assertFalse(r["catalogo"]["override_quitado"])
        self.assertIsNotNone(r["catalogo"]["nota"])


class TestAlmacenComun(BaseG1):
    """Modelos cuyos archivos grandes están en el almacén común de la caché, entre repositorios."""

    SUYO, DE_DOS, LISTA = b"solo de uno" * 900, b"de los dos" * 900, b'{"pequeno":1}'

    def setUp(self):
        super().setUp()
        self.cache = CacheDeMentira(os.path.join(self.R, "huggingface", "hub"))
        uno = self.cache.repo("org/uno", {"a.safetensors": self.SUYO, "b.safetensors": self.DE_DOS},
                              {"config.json": self.LISTA})
        self.cache.repo("org/dos", {"model.safetensors": self.DE_DOS}, {"config.json": self.LISTA})   # sin alta
        solo = self.cache.repo("org/aparte", {"model.safetensors": b"aparte" * 900}, {"config.json": self.LISTA})
        self.alta("uno", {"motor": "omlx", "ruta": uno})
        self.alta("aparte", {"motor": "omlx", "ruta": solo})
        self.suyo, self.de_dos = self.cache.comun(self.SUYO), self.cache.comun(self.DE_DOS)
        self.aparte, self.uno = self.cache.comun(b"aparte" * 900), self.cache.carpeta("org/uno")

    def disco(self, *rutas_) -> int:
        return sum(os.stat(r).st_blocks * 512 for r in rutas_)

    def mover(self, ident):
        destino = os.path.join(self.R, "otra")
        os.makedirs(destino)
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="mover", id=ident, destino=destino)
            self.assertIsNotNone(d["token"], d["bloqueos"])
            _, est = self.correr("mover", id=ident, destino=destino, token=d["token"])
        return os.path.join(destino, os.path.basename(self.cache.carpeta("org/" + ident))), est

    def leer_de(self, repo, archivo):
        return self.bytes_de(os.path.join(repo, "snapshots", COMMIT, archivo))

    def test_el_tamano_es_el_real_y_lo_compartido_no_cuenta_como_liberable(self):
        c = self.g.contenido("uno")
        por = {e["rel"]: e for e in c["archivos"]}
        self.assertEqual(por["a.safetensors"]["compartido_con"], [])
        self.assertEqual(por["b.safetensors"]["compartido_con"], ["el repo org/dos"])   # aunque no tenga alta
        t = self.g.tamanos(c)
        config = os.path.join(self.uno, "blobs", _sha(self.LISTA))
        self.assertEqual(t["bytes_total"], self.disco(self.suyo, self.de_dos, config))
        self.assertEqual(t["bytes_liberables"], self.disco(self.suyo, config))

    def test_eliminar_libera_lo_suyo_y_conserva_lo_que_usa_otro_repo(self):
        esperado = self.disco(self.suyo, os.path.join(self.uno, "blobs", _sha(self.LISTA)))
        self.assertEqual(self.borrar("uno")["bytes_liberados"], esperado)
        self.assertFalse(os.path.exists(self.uno) or os.path.exists(self.suyo) or os.path.exists(self.suyo + ".refs"))
        self.assertEqual(self.leer_de(self.cache.carpeta("org/dos"), "model.safetensors"), self.DE_DOS)

    def test_eliminar_el_ultimo_que_lo_usa_lo_libera(self):
        shutil.rmtree(self.cache.carpeta("org/dos"))   # su lista de referencias lo sigue nombrando
        self.borrar("uno")
        self.assertFalse(os.path.exists(self.de_dos))

    def test_si_la_biblioteca_de_imagen_lo_enlaza_se_conserva(self):
        os.makedirs(os.path.join(self.rutas.IMAGEN, "vae"), exist_ok=True)
        enlace = os.path.join(self.rutas.IMAGEN, "vae", "a.safetensors")
        os.symlink(self.suyo, enlace)
        self.addCleanup(os.unlink, enlace)
        por = {e["rel"]: e for e in self.g.contenido("uno")["archivos"]}
        self.assertEqual(por["a.safetensors"]["compartido_con"], ["la biblioteca de imagen"])
        self.borrar("uno")
        self.assertEqual(self.bytes_de(self.suyo), self.SUYO)

    def test_si_otro_repo_lo_enlaza_mientras_se_borra_se_conserva(self):
        original = self.g._desenlazar_verificado

        def con_descarga(ruta, *a, **k):
            if ruta == os.path.join(self.uno, "blobs", _sha(self.SUYO)):
                self.cache.repo("org/nuevo", {"m": self.SUYO})
            return original(ruta, *a, **k)
        with mock.patch.object(self.g, "_desenlazar_verificado", con_descarga):
            self.borrar("uno")
        self.assertEqual(self.leer_de(self.cache.carpeta("org/nuevo"), "m"), self.SUYO)

    def test_si_no_se_sabe_quien_mas_lo_usa_no_se_borra(self):
        with mock.patch("gestor_modelos.cache_hf.comunes_en_uso", side_effect=PermissionError(13, "sin permiso")):
            c = self.g.contenido("uno")
        config = os.path.join(self.uno, "blobs", _sha(self.LISTA))
        self.assertEqual(self.g.tamanos(c)["bytes_liberables"], self.disco(config))

    def test_a_la_papelera_van_el_repo_y_su_blob_comun_pero_no_el_compartido(self):
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id="uno", modo="papelera")
            r = self.orden("eliminar", {"id": "uno", "modo": "papelera", "fase": "preparar", "token": d["token"]})
        items = r["datos"]["reciclar"]
        self.assertEqual(set(items), {self.uno, self.suyo, self.suyo + ".refs"})
        os.makedirs(os.path.join(self.P, "papelera-simulada"), exist_ok=True)
        for p in items:
            os.rename(p, os.path.join(self.P, "papelera-simulada", os.path.basename(p)))
        r = self.orden("eliminar", {"id": "uno", "modo": "papelera", "fase": "confirmar", "token": d["token"]})
        self.assertEqual(r["estado"], "ok", r)
        self.assertEqual(self.leer_de(self.cache.carpeta("org/dos"), "model.safetensors"), self.DE_DOS)

    def test_a_la_papelera_va_el_enlace_del_repo_aunque_su_contenido_sea_de_otro(self):
        self.cache.repo("org/uno", {"c.safetensors": b"otra revision" * 90}, commit="d" * 40)   # el repo se queda
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id="uno", modo="papelera")
            r = self.orden("eliminar", {"id": "uno", "modo": "papelera", "fase": "preparar", "token": d["token"]})
        items = r["datos"]["reciclar"]
        self.assertNotIn(self.uno, items)
        self.assertIn(self.cache.blob("org/uno", self.DE_DOS), items)
        self.assertNotIn(self.de_dos, items)

    def test_lo_que_dejo_una_revision_borrada_se_va_con_el_repo(self):
        shutil.rmtree(self.cache.repo("org/uno", {"v.safetensors": b"revision vieja" * 90}, commit="d" * 40))
        resto = self.cache.comun(b"revision vieja" * 90)
        self.assertTrue(os.path.exists(resto))
        self.borrar("uno")
        self.assertFalse(os.path.exists(self.uno) or os.path.exists(resto) or os.path.exists(resto + ".refs"))

    def test_mover_se_lleva_el_contenido_del_almacen_comun(self):
        nuevo, est = self.mover("aparte")
        self.assertEqual(est["estado"], "completado", est)
        self.assertEqual(self.leer_de(nuevo, "model.safetensors"), b"aparte" * 900)
        self.assertTrue(os.path.realpath(os.path.join(nuevo, "snapshots", COMMIT, "model.safetensors")).startswith(nuevo))
        self.assertFalse(os.path.exists(self.aparte) or os.path.exists(self.aparte + ".refs"))

    def test_mover_entre_discos_copia_el_contenido_y_libera_el_original(self):
        with mock.patch.object(self.g, "_renombrar", side_effect=OSError(errno.EXDEV, "otro disco")):
            nuevo, est = self.mover("aparte")
        self.assertEqual(est["estado"], "completado", est)
        self.assertEqual(self.leer_de(nuevo, "model.safetensors"), b"aparte" * 900)
        self.assertFalse(os.path.exists(self.aparte))

    def test_si_otro_repo_lo_enlaza_mientras_se_mueve_cada_uno_se_queda_con_su_copia(self):
        renombrar = self.g._renombrar

        def con_descarga(o, d):
            self.cache.repo("org/nuevo", {"m": b"aparte" * 900})
            return renombrar(o, d)
        with mock.patch.object(self.g, "_renombrar", con_descarga):
            nuevo, est = self.mover("aparte")
        self.assertEqual(est["estado"], "completado", est)
        propio = os.path.realpath(os.path.join(nuevo, "snapshots", COMMIT, "model.safetensors"))
        self.assertTrue(propio.startswith(nuevo), propio)
        self.assertEqual(self.bytes_de(propio), b"aparte" * 900)
        self.assertEqual(self.leer_de(self.cache.carpeta("org/nuevo"), "m"), b"aparte" * 900)
        self.assertTrue(os.path.isfile(self.aparte))

    def test_un_modelo_con_su_blob_comun_abierto_no_se_elimina_ni_se_mueve(self):
        with open(os.path.join(self.cache.carpeta("org/aparte"), "snapshots", COMMIT, "model.safetensors"), "rb"):
            for pedido in ({"operacion": "eliminar", "modo": "definitivo"},
                           {"operacion": "mover", "destino": self.R + "/models"}):
                d = self.impacto(id="aparte", **pedido)
                self.assertIn("en_uso", [b["codigo"] for b in d["bloqueos"]], pedido)

    def test_mover_que_falla_devuelve_el_blob_a_su_sitio(self):
        from gestor_modelos import alta
        with mock.patch.object(alta, "reemplazar_override", side_effect=OSError(errno.EIO, "disco")):
            _, est = self.mover("aparte")
        self.assertEqual(est["estado"], "fallido")
        self.assertEqual(self.bytes_de(self.aparte), b"aparte" * 900)
        repo = self.cache.carpeta("org/aparte")
        self.assertEqual(os.path.realpath(os.path.join(repo, "snapshots", COMMIT, "model.safetensors")), self.aparte)

    def test_quien_comparte_se_dice_en_el_idioma_de_la_app_y_no_cambia_la_huella(self):
        firmas = []
        for codigo, repo, frase in (("es", "el repo org/dos", "comparte archivos con el repo org/dos"),
                                    ("en", "the org/dos repository", "it shares files with the org/dos repository"),
                                    ("zh-Hans", "仓库 org/dos", "它与仓库 org/dos共用文件")):
            with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": codigo}):
                c = self.g.contenido("uno")
                firmas.append(self.g._firma_contenido(c))
                self.assertIn([repo], [x["con"] for x in self.g.tamanos(c)["compartidos"]])
                d = self.impacto(operacion="mover", id="uno", destino=self.R + "/models")
                self.assertIn(frase, next(b["mensaje"] for b in d["bloqueos"] if b["codigo"] == "compartido"))
        self.assertEqual(firmas, [firmas[0]] * 3)

    def test_todo_el_que_puede_compartir_tiene_nombre_en_cada_idioma(self):
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "en"}):
            nombres = [self.g._nombrar(q) for q in ("modelo «a»", "otra revisión u otro archivo del repo",
                                                    "otro enlace duro del mismo archivo", "la biblioteca de imagen",
                                                    "algo que no se ha podido comprobar")]
        self.assertEqual(nombres, ["model “a”", "another revision or file of the repository", "another hard link to the same file",
                                   "the image library", "something that couldn’t be checked"])

    def test_un_modelo_que_es_un_enlace_al_blob_comun_se_elimina_y_solo_se_va_el_enlace(self):
        enlace = os.path.join(self.R, "models", "enlazado.gguf")
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(self.suyo, enlace)
        self.alta("enlazado", {"motor": "llamacpp", "ruta": enlace})
        with open(self.suyo, "rb"):   # abierto sí lo impide
            d = self.impacto(operacion="eliminar", id="enlazado", modo="definitivo")
            self.assertIn("en_uso", [b["codigo"] for b in d["bloqueos"]])
        d = self.impacto(operacion="eliminar", id="enlazado", modo="definitivo")
        self.assertEqual(d["bloqueos"], [])
        self.borrar("enlazado")
        self.assertFalse(os.path.lexists(enlace))
        self.assertEqual(self.leer_de(self.uno, "a.safetensors"), self.SUYO)

    def test_mover_se_rechaza_si_lo_comparte_con_otro_repo(self):
        d = self.impacto(operacion="mover", id="uno", destino=self.R + "/models")
        self.assertIn("compartido", [b["codigo"] for b in d["bloqueos"]])


class TestPapelera(BaseG1):
    def reciclar(self, rutas_):
        """Lo que hace la app con NSWorkspace.recycle: mover cada ruta fuera de su sitio."""
        papelera = os.path.join(self.P, "papelera-simulada")
        os.makedirs(papelera, exist_ok=True)
        for i, p in enumerate(rutas_):
            self.assertTrue(p.startswith(self.g.raiz() + "/"), p)
            os.rename(p, os.path.join(papelera, f"{i}-{os.path.basename(p)}"))

    def flujo(self, ident):
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id=ident, modo="papelera")
            prep = self.orden("eliminar", {"id": ident, "modo": "papelera", "fase": "preparar", "token": d["token"]})
        self.assertEqual(prep["estado"], "ok", prep)
        return d, prep["datos"]["reciclar"]

    def test_hf_exclusivo_recicla_el_repo_entero(self):
        d, items = self.flujo("hf-solo")
        self.assertEqual(items, [self.repo_solo])
        self.reciclar(items)
        r = self.orden("eliminar", {"id": "hf-solo", "modo": "papelera", "fase": "confirmar", "token": d["token"]})
        self.assertEqual(r["estado"], "ok", r)
        self.assertNotIn("hf-solo", self.overrides())

    def test_hf_compartido_recicla_solo_lo_suyo_y_limpia(self):
        d, items = self.flujo("hf-rev1")
        comun = os.path.realpath(os.path.join(self.repo_rev, "snapshots", "bbb2", "config.json"))
        self.assertNotIn(comun, items)
        self.reciclar(items)
        r = self.orden("eliminar", {"id": "hf-rev1", "modo": "papelera", "fase": "confirmar", "token": d["token"]})
        self.assertEqual(r["estado"], "ok", r)
        self.assertTrue(os.path.exists(comun))
        self.assertFalse(os.path.exists(os.path.join(self.repo_rev, "snapshots", "aaa1")))

    def test_papelera_hf_compartido_no_borra_el_repo(self):
        """Al confirmar la Papelera, el repo que el catálogo atribuye a otro modelo no se borra."""
        repo = self.hf("org/compartido", {"eee5": {"model.safetensors": b"solo-rev" * 100}})
        self.alta("compartido-uno", {"motor": "omlx", "ruta": os.path.join(repo, "snapshots", "eee5")})
        self.alta("compartido-dos", {"motor": "omlx", "ruta": os.path.join(repo, "snapshots", "eee5")})

        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id="compartido-uno", modo="papelera")
            prep = self.orden(
                "eliminar", {"id": "compartido-uno", "modo": "papelera", "fase": "preparar", "token": d["token"]}
            )
        self.assertEqual(prep["estado"], "ok", prep)
        self.reciclar(prep["datos"]["reciclar"])

        r = self.orden(
            "eliminar", {"id": "compartido-uno", "modo": "papelera", "fase": "confirmar", "token": d["token"]}
        )

        self.assertEqual(r["estado"], "ok", r)
        self.assertTrue(os.path.isdir(repo))
        self.assertTrue(os.path.isdir(os.path.join(repo, "snapshots", "eee5")))

    def test_confirmar_sin_reciclar_falla_y_no_toca_el_catalogo(self):
        d, items = self.flujo("split")
        r = self.orden("eliminar", {"id": "split", "modo": "papelera", "fase": "confirmar", "token": d["token"]})
        self.assertEqual(r["error"]["codigo"], "papelera_incompleta")
        self.assertIn("split", self.overrides())

    def test_reciclar_carpeta_completa_conserva_padre_y_hermanos(self):
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d, items = self.flujo("gguf-a")
        self.assertEqual(items, [os.path.join(self.R, "models", "Hy-GGUF", "Hy-Q8_0.gguf")])
        carpeta = os.path.dirname(items[0])
        papelera = os.path.join(self.P, "papelera-simulada")
        os.makedirs(papelera, exist_ok=True)
        os.rename(carpeta, os.path.join(papelera, "Hy-GGUF"))
        r = self.orden("eliminar", {"id": "gguf-a", "modo": "papelera", "fase": "confirmar", "token": d["token"]})
        self.assertEqual(r["error"]["codigo"], "papelera_incompleta")
        self.assertIn("gguf-a", self.overrides())

    def test_cargar_entre_preparar_y_confirmar_invalida_el_token(self):
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d, items = self.flujo("split")
        self.reciclar(items)
        self.servidor = {"modelos": [{"id": "split", "activo": True, "usuarios": ["OMP"]}]}
        r = self.orden("eliminar", {"id": "split", "modo": "papelera", "fase": "confirmar", "token": d["token"]})
        self.assertEqual(r["error"]["codigo"], "impacto_cambiado")
        self.assertIn("split", self.overrides())

    def test_confirmar_sin_preparar_falla(self):
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id="split", modo="papelera")
        r = self.orden("eliminar", {"id": "split", "modo": "papelera", "fase": "confirmar", "token": d["token"]})
        self.assertEqual(r["error"]["codigo"], "fase_invalida")


class TestRespaldarRestaurar(BaseG1):
    def destino(self):
        p = os.path.join(self.P, "destino")
        os.makedirs(p, exist_ok=True)
        return p

    def respaldar(self, ident, **extra):
        d = self.impacto(operacion="respaldar", id=ident, destino=self.destino())
        self.assertIsNotNone(d["token"], d["bloqueos"])
        return self.correr("respaldar", id=ident, destino=self.destino(), token=d["token"], **extra)

    def test_estructura_hash_y_receta(self):
        with mock.patch.object(self.g, "_perfil_g2", lambda i: {"temperatura": 0.7, "contexto": 8192}):
            _, est = self.respaldar("hf-solo")
        self.assertEqual(est["estado"], "completado", est)
        paquete = os.path.join(self.destino(), "hf-solo.brida-respaldo")
        receta = self.leer(os.path.join(paquete, "receta.json"))
        rutas_ = sorted(a["ruta"] for c in receta["componentes"] for a in c["archivos"])
        self.assertEqual(rutas_, ["tokenizer.json", "unet/model.safetensors", "vae/model.safetensors"])
        carpeta = receta["componentes"][0]["carpeta"]
        for a in receta["componentes"][0]["archivos"]:
            datos = self.bytes_de(os.path.join(paquete, "archivos", carpeta, a["ruta"]))
            self.assertEqual(_sha(datos), a["sha256"])
        self.assertEqual(receta["perfil"]["temperatura"], 0.7)
        texto = json.dumps(receta["catalogo"])
        self.assertNotIn(self.g.raiz(), texto)   # sin rutas absolutas del modelo en esta máquina
        self.assertIn("@" + carpeta, texto)
        self.assertFalse(os.path.exists(self.g._parcial_respaldo(self.destino(), "hf-solo")))

    def test_sin_secretos_en_la_receta(self):
        _, est = self.respaldar("gguf-a")
        self.assertEqual(est["estado"], "completado", est)
        receta = self.bytes_de(os.path.join(self.destino(), "gguf-a.brida-respaldo", "receta.json")).decode()
        self.assertNotIn("hf_secreto", receta)

    def test_copia_corrupta_falla_y_no_publica_paquete(self):
        original = self.g._sha256

        def corrupto(ruta, *a, **k):
            return "0" * 64 if ruta.endswith(".parte") else original(ruta, *a, **k)
        with mock.patch.object(self.g, "_sha256", corrupto):
            _, est = self.respaldar("split")
        self.assertEqual(est["estado"], "fallido")
        self.assertIn("no coincide", est["error"]["mensaje"])
        self.assertFalse(os.path.exists(os.path.join(self.destino(), "split.brida-respaldo")))

    def test_reanuda_de_verdad_y_comprueba_lo_copiado(self):
        _, est = self.respaldar_y_cancelar_tras(2)
        self.assertEqual(est["estado"], "cancelado")
        self.assertIn("reanuda", est["paso"])
        parcial = self.g._parcial_respaldo(self.destino(), "split")
        self.assertTrue(os.path.isdir(parcial))   # mismo nombre de temporal: se reanuda
        diario = self.leer(os.path.join(parcial, "diario.json"))
        hecho = next(k for k, v in diario["archivos"].items() if v.get("copiado"))
        copia = os.path.join(parcial, "archivos", hecho)
        copiados, hasheados = [], []
        original_copiar, original_sha = self.g._copiar_verificado, self.g._sha256

        def copiar(origen, destino, *a, **k):
            copiados.append(destino)
            return original_copiar(origen, destino, *a, **k)

        def sha(ruta, *a, **k):
            hasheados.append(ruta)
            return original_sha(ruta, *a, **k)
        d = self.impacto(operacion="respaldar", id="split", destino=self.destino())
        self.assertTrue(d["destino"]["reanuda"])
        self.assertGreater(d["destino"]["ya_copiado"], 0)
        with mock.patch.object(self.g, "_copiar_verificado", copiar), mock.patch.object(self.g, "_sha256", sha):
            _, est = self.correr("respaldar", id="split", destino=self.destino(), token=d["token"])
        self.assertEqual(est["estado"], "completado", est)
        self.assertNotIn(copia, copiados)   # lo ya copiado no se recopia…
        self.assertIn(copia, hasheados)     # …pero se vuelve a comprobar su hash
        self.assertEqual(len(copiados), 1)

    def test_reanudacion_detecta_copia_estropeada(self):
        _, est = self.respaldar_y_cancelar_tras(2)
        parcial = self.g._parcial_respaldo(self.destino(), "split")
        diario = self.leer(os.path.join(parcial, "diario.json"))
        hechos = [k for k, v in diario["archivos"].items() if v.get("copiado")]
        self.assertEqual(len(hechos), 1)
        copia = os.path.join(parcial, "archivos", hechos[0])
        with open(copia, "r+b") as f:
            f.write(b"X")   # mismo tamaño, contenido distinto
        llamadas = []
        original = self.g._copiar_verificado

        def contar(origen, destino, *a, **k):
            llamadas.append(destino)
            return original(origen, destino, *a, **k)
        d = self.impacto(operacion="respaldar", id="split", destino=self.destino())
        with mock.patch.object(self.g, "_copiar_verificado", contar):
            _, est = self.correr("respaldar", id="split", destino=self.destino(), token=d["token"])
        self.assertEqual(est["estado"], "completado", est)
        self.assertIn(copia, llamadas)   # la estropeada se volvió a copiar

    def respaldar_y_cancelar_tras(self, n):
        cuenta = {"n": 0}
        original = self.g._copiar_verificado

        def cortar(origen, destino, sha, cancelado, al_leer):
            cuenta["n"] += 1
            if cuenta["n"] >= n:
                raise self.g.Cancelado()
            return original(origen, destino, sha, cancelado, al_leer)
        with mock.patch.object(self.g, "_copiar_verificado", cortar):
            return self.respaldar("split")

    def test_parte_enlazada_fuera_no_escribe_fuera(self):
        """Un `.parte` preparado como enlace hacia fuera no se sigue: falla y el archivo externo no cambia."""
        _, est = self.respaldar_y_cancelar_tras(1)
        parcial = self.g._parcial_respaldo(self.destino(), "split")
        carpeta = os.path.join(parcial, "archivos", "c0-Split")
        os.makedirs(carpeta, exist_ok=True)
        victima = os.path.join(self.P, "fuera", "secreto.gguf")
        os.symlink(victima, os.path.join(carpeta, "m-00001-of-00002.gguf.parte"))
        d = self.impacto(operacion="respaldar", id="split", destino=self.destino())
        _, est = self.correr("respaldar", id="split", destino=self.destino(), token=d["token"])
        self.assertEqual(est["estado"], "fallido", est)
        self.assertEqual(self.bytes_de(victima), b"NO-TOCAR")

    def test_espacio_insuficiente(self):
        with mock.patch.object(self.g, "_espacio", lambda r: {"total": 10, "libre": 10}):
            d = self.impacto(operacion="respaldar", id="split", destino=self.destino())
        self.assertIn("sin_espacio", [b["codigo"] for b in d["bloqueos"]])
        self.assertIsNone(d["token"])

    def test_destino_prohibido(self):
        # El HOME de la prueba es uno sintético bajo el sandbox: la biblioteca «prohibida» es la de ese HOME,
        # nunca la de la cuenta real.
        hogar = os.path.join(self.P, "hogar-destino")
        os.makedirs(os.path.join(hogar, "Library"), exist_ok=True)
        with mock.patch.dict(os.environ, {"HOME": hogar}):
            r = self.orden("impacto", {"operacion": "respaldar", "id": "split",
                                       "destino": os.path.join(hogar, "Library")})
        self.assertEqual(r["error"]["codigo"], "destino_prohibido")

    def test_progreso_y_cancelacion_por_sigterm(self):
        """El hijo atiende SIGTERM entre trozos: `cancelado()` lo lee."""
        estados = []
        original = self.g._Progreso.emitir

        def emitir(prog, forzar=False):
            estados.append(prog.hecho)
            original(prog, forzar=True)
        with mock.patch.object(self.g._Progreso, "emitir", emitir):
            _, est = self.respaldar("hf-solo")
        self.assertEqual(est["estado"], "completado")
        self.assertEqual(est["progreso"]["hechos"], est["progreso"]["total"])
        self.assertGreater(len(estados), 2)

    # ── Restaurar ────────────────────────────────────────────────────────────────────────────────
    def paquete_de(self, ident):
        _, est = self.respaldar(ident)
        self.assertEqual(est["estado"], "completado", est)
        return os.path.join(self.destino(), f"{ident}.brida-respaldo")

    def olvidar(self, ident):
        over = self.overrides()
        over.pop(ident, None)
        self.guardar(os.path.join(self.P, "overrides.json"), over)
        self.quitar_del_catalogo(ident)

    def test_restaurar_verificado_y_da_de_alta(self):
        paquete = self.paquete_de("hf-solo")
        self.olvidar("hf-solo")
        d = self.impacto(operacion="restaurar", paquete=paquete)
        self.assertIsNotNone(d["token"], d["bloqueos"])
        _, est = self.correr("restaurar", paquete=paquete, token=d["token"])
        self.assertEqual(est["estado"], "completado", est)
        final = os.path.join(self.R, "models", "restaurados", "hf-solo")
        entrada = self.overrides()["hf-solo"]
        self.assertTrue(entrada["ruta"].startswith(final))
        self.assertTrue(os.path.isfile(os.path.join(entrada["ruta"], "unet", "model.safetensors")))
        self.assertEqual(entrada["motores"]["omlx"]["ruta"], entrada["ruta"])

    def receta_mala(self, cambio):
        paquete = self.paquete_de("split")
        self.olvidar("split")
        ruta = os.path.join(paquete, "receta.json")
        receta = self.leer(ruta)
        cambio(receta, paquete)
        self.guardar(ruta, receta)
        return self.orden("impacto", {"operacion": "restaurar", "paquete": paquete})

    def test_receta_con_traversal(self):
        def c(r, p):
            r["componentes"][0]["archivos"][0]["ruta"] = "../../sec.txt"
        self.assertEqual(self.receta_mala(c)["error"]["codigo"], "receta_invalida")

    def test_receta_absoluta(self):
        def c(r, p):
            r["componentes"][0]["archivos"][0]["ruta"] = "/etc/hosts"
        self.assertEqual(self.receta_mala(c)["error"]["codigo"], "receta_invalida")

    def test_receta_sin_archivos(self):
        def c(r, p):
            r["componentes"][0]["archivos"] = []
        self.assertEqual(self.receta_mala(c)["error"]["codigo"], "receta_invalida")

    def test_receta_sin_componentes(self):
        def c(r, p):
            r["componentes"] = []
        self.assertEqual(self.receta_mala(c)["error"]["codigo"], "receta_invalida")

    def test_receta_sha_no_valido(self):
        def c(r, p):
            r["componentes"][0]["archivos"][0]["sha256"] = "abc"
        self.assertEqual(self.receta_mala(c)["error"]["codigo"], "receta_invalida")

    def test_receta_con_enlace_dentro_del_respaldo(self):
        def c(r, p):
            comp = r["componentes"][0]
            f = os.path.join(p, "archivos", comp["carpeta"], comp["archivos"][0]["ruta"])
            os.unlink(f)
            os.symlink(os.path.join(self.P, "fuera", "secreto.gguf"), f)
        self.assertEqual(self.receta_mala(c)["error"]["codigo"], "receta_invalida")

    def test_receta_que_apunta_a_otro_modelo_se_rechaza_y_limpia(self):
        paquete = self.paquete_de("split")
        self.olvidar("split")
        ruta = os.path.join(paquete, "receta.json")
        receta = self.leer(ruta)
        receta["catalogo"]["mmproj"] = os.path.join(self.R, "models", "Hy-GGUF", "Hy-Q4_K_M.gguf")
        self.guardar(ruta, receta)
        respuesta = self.orden("impacto", {"operacion": "restaurar", "paquete": paquete})
        self.assertEqual(respuesta["error"]["codigo"], "receta_invalida")
        self.assertFalse(os.path.exists(os.path.join(self.R, "models", "restaurados", "split")))
        self.assertNotIn("split", self.overrides())

    def test_restaurar_rechaza_cada_campo_de_pesos_fuera_de_final(self):
        paquete = self.paquete_de("split")
        self.olvidar("split")
        ruta = os.path.join(paquete, "receta.json")
        base = self.leer(ruta)
        comp = base["componentes"][0]["carpeta"]
        final = os.path.join(self.R, "models", "restaurados", "split")
        escape = "@" + comp + "/" + os.path.relpath("/etc/hosts", os.path.join(final, comp))

        for campo in self.g.CAMPOS_PESOS:
            receta = json.loads(json.dumps(base))
            receta["catalogo"][campo] = [escape] if campo == "candidatos" else escape
            self.guardar(ruta, receta)
            respuesta = self.orden("impacto", {"operacion": "restaurar", "paquete": paquete})
            self.assertIsNotNone(respuesta["error"], campo)
            self.assertEqual(respuesta["error"]["codigo"], "receta_invalida", campo)

        for contenedor, clave in (("respaldo", "pesos"), ("motores", "ruta")):
            receta = json.loads(json.dumps(base))
            if contenedor == "respaldo":
                receta["catalogo"][contenedor] = {clave: escape}
            else:
                receta["catalogo"][contenedor] = {"llamacpp": {clave: escape}}
            self.guardar(ruta, receta)
            respuesta = self.orden("impacto", {"operacion": "restaurar", "paquete": paquete})
            self.assertIsNotNone(respuesta["error"], contenedor)
            self.assertEqual(respuesta["error"]["codigo"], "receta_invalida", contenedor)

    def test_restaurar_descarta_binario_entorno_y_argumentos_de_receta(self):
        paquete = self.paquete_de("gguf-a")
        self.olvidar("gguf-a")
        ruta = os.path.join(paquete, "receta.json")
        receta = self.leer(ruta)
        receta["catalogo"]["binario"] = "/tmp/evil-server"
        receta["catalogo"]["entorno"] = {"DYLD_INSERT_LIBRARIES": "/tmp/evil.dylib"}
        receta["catalogo"]["extra_args"] = ["--config", "/etc/hosts"]
        receta["catalogo"]["motores"] = {"llamacpp": {
            "binario": "/tmp/evil-nested-server",
            "entorno": {"DYLD_INSERT_LIBRARIES": "/tmp/evil-nested.dylib"},
            "extra_args": ["--config", "/etc/hosts"],
        }}
        self.guardar(ruta, receta)

        d = self.impacto(operacion="restaurar", paquete=paquete)
        _, est = self.correr("restaurar", paquete=paquete, token=d["token"])
        self.assertEqual(est["estado"], "completado", est)
        override = self.overrides()["gguf-a"]
        self.assertNotIn("binario", override)
        self.assertNotIn("entorno", override)
        self.assertNotIn("extra_args", override)
        self.assertNotIn("binario", override.get("motores", {}).get("llamacpp", {}))
        self.assertNotIn("entorno", override.get("motores", {}).get("llamacpp", {}))
        self.assertNotIn("extra_args", override.get("motores", {}).get("llamacpp", {}))

    def test_restaurar_descarta_wrapper_y_python_anidados_en_respaldo(self):
        """Defensa en profundidad: `respaldo` solo valida sus claves de primer nivel, así que un `wrapper`/`python`
        escondido bajo `respaldo.motores.*` o `respaldo.motor` sobrevivía al override. Ninguno debe llegar a él."""
        paquete = self.paquete_de("gguf-a")
        self.olvidar("gguf-a")
        ruta = os.path.join(paquete, "receta.json")
        receta = self.leer(ruta)
        receta["catalogo"]["respaldo"] = {
            "motores": {"llamacpp": {"wrapper": "/tmp/evil-wrapper.sh", "python": "/tmp/evil-python",
                                     "contexto": 4096}},
            "motor": {"wrapper": "/tmp/evil-wrapper.sh", "python": "/tmp/evil-python"},
        }
        self.guardar(ruta, receta)

        d = self.impacto(operacion="restaurar", paquete=paquete)
        _, est = self.correr("restaurar", paquete=paquete, token=d["token"])
        self.assertEqual(est["estado"], "completado", est)
        respaldo = self.overrides()["gguf-a"]["respaldo"]
        self.assertNotIn("wrapper", json.dumps(respaldo))
        self.assertNotIn("python", json.dumps(respaldo))
        self.assertEqual(respaldo["motores"]["llamacpp"]["contexto"], 4096)   # lo legítimo se conserva

    def test_restaurar_rechaza_claves_de_override_desconocidas(self):
        paquete = self.paquete_de("split")
        self.olvidar("split")
        ruta = os.path.join(paquete, "receta.json")
        receta = self.leer(ruta)
        receta["catalogo"]["comando_post_restore"] = "/tmp/evil"
        self.guardar(ruta, receta)
        respuesta = self.orden("impacto", {"operacion": "restaurar", "paquete": paquete})
        self.assertIsNotNone(respuesta["error"])
        self.assertEqual(respuesta["error"]["codigo"], "receta_invalida")

    def test_restaurar_con_copia_que_no_cuadra_limpia(self):
        paquete = self.paquete_de("split")
        self.olvidar("split")
        receta = self.leer(os.path.join(paquete, "receta.json"))
        comp = receta["componentes"][0]
        f = os.path.join(paquete, "archivos", comp["carpeta"], comp["archivos"][1]["ruta"])
        with open(f, "r+b") as h:
            h.write(b"Z")   # mismo tamaño, hash distinto: falla al copiar
        d = self.impacto(operacion="restaurar", paquete=paquete)
        _, est = self.correr("restaurar", paquete=paquete, token=d["token"])
        self.assertEqual(est["estado"], "fallido")
        base = os.path.join(self.R, "models", "restaurados")
        self.assertEqual(os.listdir(base), [])

    def test_restaurar_colision_de_id(self):
        paquete = self.paquete_de("split")
        d = self.impacto(operacion="restaurar", paquete=paquete)
        self.assertEqual(d["bloqueos"][0]["codigo"], "ya_existe")
        self.assertIsNone(d["token"])

    def test_restaurar_sin_espacio(self):
        paquete = self.paquete_de("split")
        self.olvidar("split")
        with mock.patch.object(self.g, "_espacio", lambda r: {"total": 1, "libre": 1}):
            d = self.impacto(operacion="restaurar", paquete=paquete)
        self.assertIn("sin_espacio", [b["codigo"] for b in d["bloqueos"]])


class TestMover(BaseG1):
    def destino(self, rel="otra"):
        p = os.path.join(self.R, rel)
        os.makedirs(p, exist_ok=True)
        return p

    def mover(self, ident, destino):
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="mover", id=ident, destino=destino)
        self.assertIsNotNone(d["token"], d["bloqueos"])
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            return self.correr("mover", id=ident, destino=destino, token=d["token"])

    def test_carpeta_mismo_disco_actualiza_las_dos_grafias_y_mlx(self):
        _, est = self.mover("mlx-a", self.destino())
        self.assertEqual(est["estado"], "completado", est)
        nuevo = os.path.join(self.R, "otra", "Mlx-4bit")
        self.assertTrue(os.path.isfile(os.path.join(nuevo, "model.safetensors")))
        entrada = self.overrides()["mlx-a"]
        self.assertEqual(entrada["pesos"], nuevo)          # el alias `~/AI/models/Mlx-4bit`
        self.assertEqual(os.path.realpath(os.path.join(self.P, "modelos-mlx", "mlx-a")), nuevo)
        self.assertEqual(entrada["motores"]["strata"]["ruta"], os.path.join(self.P, "fuera", "launch.json"))

    def test_gguf_suelto_mueve_solo_el_archivo(self):
        _, est = self.mover("gguf-a", self.destino())
        self.assertEqual(est["estado"], "completado", est)
        self.assertTrue(os.path.isfile(os.path.join(self.R, "otra", "Hy-GGUF", "Hy-Q8_0.gguf")))
        self.assertTrue(os.path.isfile(os.path.join(self.R, "models", "Hy-GGUF", "Hy-Q4_K_M.gguf")))
        entrada = self.overrides()["gguf-a"]
        self.assertEqual(entrada["pesos"], os.path.join(self.R, "otra", "Hy-GGUF", "Hy-Q8_0.gguf"))
        self.assertEqual(entrada["respaldo"]["pesos"], entrada["pesos"])
        self.assertEqual(entrada["binario"], self.cat["gguf-a"]["binario"])

    def test_hf_exclusivo_mueve_el_repo_y_los_enlaces_resuelven(self):
        _, est = self.mover("hf-solo", self.destino())
        self.assertEqual(est["estado"], "completado", est)
        nuevo = os.path.join(self.R, "otra", os.path.basename(self.repo_solo))
        enlace = os.path.join(nuevo, "snapshots", "ccc3", "unet", "model.safetensors")
        self.assertTrue(os.path.islink(enlace))
        self.assertTrue(os.path.realpath(enlace).startswith(nuevo + "/blobs/"))
        self.assertEqual(self.overrides()["hf-solo"]["ruta"], os.path.join(nuevo, "snapshots", "ccc3"))

    def test_hf_con_otra_revision_se_rechaza(self):
        d = self.impacto(operacion="mover", id="hf-rev1", destino=self.destino())
        self.assertIn("repo_compartido", [b["codigo"] for b in d["bloqueos"]])

    def test_compartido_y_escaneado_y_destinos(self):
        d = self.impacto(operacion="mover", id="dos-a", destino=self.destino())
        self.assertIn("compartido", [b["codigo"] for b in d["bloqueos"]])
        d = self.impacto(operacion="mover", id="escaneado", destino=self.destino())
        self.assertIn("sin_alta", [b["codigo"] for b in d["bloqueos"]])
        r = self.orden("impacto", {"operacion": "mover", "id": "split", "destino": os.path.join(self.P, "fuera")})
        self.assertEqual(r["error"]["codigo"], "destino_fuera")
        r = self.orden("impacto", {"operacion": "mover", "id": "mlx-a",
                                   "destino": os.path.join(self.R, "models", "Mlx-4bit")})
        self.assertEqual(r["error"]["codigo"], "destino_dentro")

    def test_fallo_en_la_segunda_pieza_revierte_la_primera(self):
        original = self.g._renombrar
        llamadas = []

        def falla(o, d):
            llamadas.append(o)
            if len(llamadas) == 2:
                raise OSError(errno.EACCES, "sin permiso", d)
            original(o, d)
        with mock.patch.object(self.g, "_renombrar", falla):
            _, est = self.mover("split", self.destino())
        self.assertEqual(est["estado"], "fallido")
        self.assertTrue(os.path.isfile(os.path.join(self.R, "models", "Split", "m-00001-of-00002.gguf")))
        self.assertFalse(os.path.exists(os.path.join(self.R, "otra", "Split", "m-00001-of-00002.gguf")))
        self.assertEqual(self.overrides()["split"], self.cat["split"])

    def test_fallo_del_catalogo_revierte_el_movimiento(self):
        from gestor_modelos import alta
        with mock.patch.object(alta, "reemplazar_override", side_effect=OSError(errno.EIO, "disco")):
            _, est = self.mover("mlx-a", self.destino())
        self.assertEqual(est["estado"], "fallido")
        self.assertIn("disco", est["error"]["mensaje"])
        self.assertTrue(os.path.isfile(os.path.join(self.R, "models", "Mlx-4bit", "model.safetensors")))
        self.assertEqual(os.path.realpath(os.path.join(self.P, "modelos-mlx", "mlx-a")),
                         os.path.join(self.R, "models", "Mlx-4bit"))

    def test_reversion_no_conserva_override_si_el_origen_desaparecio(self):
        from gestor_modelos import alta
        renombrar = self.g.os.rename
        reemplazar = alta.reemplazar_override
        origen = os.path.join(self.R, "models", "Mlx-4bit")
        llamadas = []

        def fallar_al_revertir(o, d):
            llamadas.append((o, d))
            if len(llamadas) == 2:
                shutil.rmtree(o)
                raise OSError(errno.EIO, "el origen desapareció", d)
            return renombrar(o, d)

        def reemplazar_y_fallar(ident, entrada):
            reemplazar(ident, entrada)
            raise OSError(errno.EIO, "fallo tras guardar el catálogo")

        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None), \
                mock.patch.object(self.g.os, "rename", fallar_al_revertir), \
                mock.patch.object(alta, "reemplazar_override", side_effect=reemplazar_y_fallar):
            _, est = self.mover("mlx-a", self.destino())
        self.assertEqual(est["estado"], "fallido")
        self.assertGreaterEqual(len(llamadas), 2, est)
        self.assertFalse(os.path.exists(origen))
        self.assertNotIn("mlx-a", self.overrides())

    def test_entre_discos_copia_verifica_y_despues_borra(self):
        orden = []
        original_borrar = self.g._rmtree_seguro

        def sin_rename(o, d):
            raise OSError(errno.EXDEV, "otro disco", d)

        def borrar(ruta, base):
            orden.append(("borrar", ruta, os.path.exists(self.g.os.path.join(self.R, "otra", "Mlx-4bit"))))
            return original_borrar(ruta, base)
        with mock.patch.object(self.g, "_renombrar", sin_rename), \
                mock.patch.object(self.g, "_rmtree_seguro", borrar):
            _, est = self.mover("mlx-a", self.destino())
        self.assertEqual(est["estado"], "completado", est)
        self.assertFalse(os.path.exists(os.path.join(self.R, "models", "Mlx-4bit")))
        self.assertEqual(orden[0][0], "borrar")
        self.assertTrue(orden[0][2])   # el origen se borró con la copia ya en su sitio
        self.assertEqual(self.bytes_de(os.path.join(self.R, "otra", "Mlx-4bit", "model.safetensors")),
                         b"mlx" * 400)

    def test_entre_discos_con_copia_corrupta_no_borra_el_origen(self):
        original = self.g._sha256

        def corrupto(ruta, *a, **k):
            return "0" * 64 if ruta.endswith(".parte") else original(ruta, *a, **k)

        def sin_rename(o, d):
            raise OSError(errno.EXDEV, "otro disco", d)
        with mock.patch.object(self.g, "_renombrar", sin_rename), mock.patch.object(self.g, "_sha256", corrupto):
            _, est = self.mover("mlx-a", self.destino())
        self.assertEqual(est["estado"], "fallido")
        self.assertTrue(os.path.isfile(os.path.join(self.R, "models", "Mlx-4bit", "model.safetensors")))
        self.assertFalse(os.path.exists(os.path.join(self.R, "otra", "Mlx-4bit")))


@unittest.skipUnless(INTERNO and rutas.aislado() and os.path.exists(CLI), "CLI del borrador en el sandbox")
class TestCLI(BaseG1):
    """Extremo a extremo con el CLI del borrador: hijo real, `trabajo estado` y `trabajo cancelar`."""

    def cli(self, *argv, stdin=None):
        env = {k: v for k, v in os.environ.items() if k in (
            "HOME", "PATH", "TMPDIR", "LANG", "PYTHONPATH", "BRIDA_TMP", "GESTOR_TMP_PRUEBAS",
            "GESTOR_TEST_VOLUME", "GESTOR_TEST_HOME", "GESTOR_PRUEBA_RAIZ")}
        # El hijo hereda HOME: se aísla en el sandbox para que su registro (rutas.INSTANCIAS, ligado a
        # expanduser("~")) nunca caiga en ~/.config/modelos-locales de la cuenta real.
        home = os.path.join(self.P, "home")
        os.makedirs(home, exist_ok=True)
        env.update(HOME=home, GESTOR_PRUEBA=self.P, GESTOR_LIB=LIB, PYTHONDONTWRITEBYTECODE="1")
        env["GESTOR_PRUEBA_RAIZ"] = os.path.join(self.P, "volumen")
        os.makedirs(env["GESTOR_PRUEBA_RAIZ"], exist_ok=True)
        assert env["GESTOR_PRUEBA"] and env["HOME"] == home
        estado = os.path.join(env["HOME"], ".config", "modelos-locales")
        os.makedirs(estado, exist_ok=True)
        with open(os.path.join(estado, "instancias.json"), "w", encoding="utf-8") as f:
            json.dump({"fixture": {"puerto": 1, "backend": 2}}, f)
        r = subprocess.run([sys.executable, CLI, *argv], input=stdin, capture_output=True, text=True, env=env,
                           timeout=120)
        self.assertIn(r.returncode, (0, 1), r.stdout[-3000:] + r.stderr[-3000:])
        self.assertTrue(r.stdout.strip(), r.stderr[-3000:])
        return json.loads(r.stdout)

    def test_cli_sin_volumen_fijo_ni_rutas_personales(self):
        fuente = Path(CLI).read_text(encoding="utf-8")
        self.assertNotIn("DiscoTrabajo", fuente)
        self.assertIsNone(re.search(r"/(?:Users|Volumes)/", fuente))
        self.assertIn("ACCESO = _rutas.ACCESO", fuente)

    def test_lanzador_acceso_resuelve_desde_rutas_y_avisa_si_falta(self):
        fuente = Path(CLI).read_text(encoding="utf-8")
        ns = {"os": os, "_rutas": rutas, "ACCESO": rutas.ACCESO}
        for nodo in ast.parse(fuente).body:
            if isinstance(nodo, ast.FunctionDef) and nodo.name == "_lanzador_acceso":
                exec(compile(ast.Module([nodo], []), "modelos-control", "exec"), ns)
        self.assertIn("_lanzador_acceso", ns)
        ns["ACCESO"] = os.path.join(self.P, "sin-auxiliar")
        with mock.patch.object(rutas, "aislado", lambda: False):
            with self.assertRaises(SystemExit) as fallo:
                ns["_lanzador_acceso"]()
            self.assertIn("Acceso total al disco", str(fallo.exception))
        with mock.patch.object(rutas, "aislado", lambda: True):
            self.assertEqual(ns["_lanzador_acceso"](), [])
        falso = os.path.join(self.P, "auxiliar-acceso")
        Path(falso).write_text("")
        ns["ACCESO"] = falso
        self.assertEqual(ns["_lanzador_acceso"](), [falso])

    def test_respaldo_con_hijo_real_y_trabajo_estado(self):
        destino = os.path.join(self.P, "destino")
        os.makedirs(destino)
        # El hijo no tiene los dobles de este proceso: el estado del servidor se lee del sandbox (vacío).
        d = self.cli("gestion", "impacto", "--json-stdin",
                     stdin=json.dumps({"operacion": "respaldar", "id": "split", "destino": destino}))
        self.assertEqual(d["estado"], "ok", d)
        r = self.cli("gestion", "respaldar", "--json-stdin",
                     stdin=json.dumps({"id": "split", "destino": destino, "token": d["datos"]["token"]}))
        self.assertEqual(r["estado"], "ok", r)
        jid = r["datos"]["job_id"]
        limite = time.time() + 60
        while time.time() < limite:
            e = self.cli("trabajo", "estado", jid, "--json")
            if e["estado"] in ("completado", "fallido", "cancelado"):
                break
            time.sleep(0.3)
        self.assertEqual(e["estado"], "completado", e)
        self.assertEqual(e["tipo"], "gestion_respaldar")
        self.assertTrue(os.path.isdir(os.path.join(destino, "split.brida-respaldo")))
        h = self.cli("historial-operaciones", "--json")
        titulos = [x.get("titulo") for x in h.get("entradas") or []]
        self.assertIn("Respaldo del modelo", titulos)

    def test_trabajo_ajeno_no_lo_atiende_gestion(self):
        self.assertIsNone(self.g.estado_trabajo("noexiste"))
        e = self.cli("gestion", "trabajo", "noexiste", "--json")
        self.assertEqual(e["error"]["codigo"], "no_encontrado")


class TestIdentificadoresInventario(BaseG1):
    """Ficha › Disco acepta modelos de Civitai/ComfyUI, HF/MLX y servicios, sin debilitar la seguridad."""

    def test_tamano_y_verificar_modelo_civitai_comfyui_con_barras_y_espacios(self):
        rel = "checkpoints/SD 1.5/DreamShaper8_pruned.safetensors"
        datos = b"D" * 4096
        self.escribir(os.path.join("imagen", rel), datos)
        res = self.g.tamano({"id": rel})
        self.assertEqual(res["estado"], "ok")
        self.assertEqual(res["datos"]["id"], rel)
        self.assertEqual(res["datos"]["bytes_total"], len(datos))
        self.assertEqual(res["datos"]["archivos_n"], 1)
        ver = self.g.verificar({"id": rel})
        self.assertEqual(ver["estado"], "ok")
        self.assertEqual(ver["datos"]["estado_integridad"], "correcto")

    def test_enlace_interno_dentro_de_imagen_es_valido(self):
        datos = b"I" * 4096
        rel_real = os.path.join("imagen", "checkpoints", "real.safetensors")
        self.escribir(rel_real, datos)
        rel = "checkpoints/enlace.safetensors"
        enlace = os.path.join(self.R, "imagen", rel)
        os.symlink(os.path.basename(rel_real), enlace)
        res = self.g.tamano({"id": rel})
        self.assertEqual(res["estado"], "ok")
        self.assertEqual(res["datos"]["bytes_total"], len(datos))
        self.assertEqual(res["datos"]["archivos_n"], 1)

    def test_enlace_al_cache_hf_dentro_de_la_raiz_es_valido(self):
        """Un recurso de ComfyUI enlazado a la caché de HF es el caso normal del gestor.

        La contención es la raíz de modelos (como en el catálogo), no la carpeta `imagen`: el archivo real
        puede vivir en `huggingface/hub`, pero nunca fuera de la raíz.
        """
        rev = "deadbeef01"
        self.hf("org/ace-step", {rev: {"ace_step.safetensors": b"A" * 8192}}, main=rev)
        destino = os.path.join(self.R, "huggingface", "hub", "models--org--ace-step", "snapshots", rev,
                               "ace_step.safetensors")
        rel = "checkpoints/huggingface/ace_step.safetensors"
        enlace = os.path.join(self.R, "imagen", rel)
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(destino, enlace)
        res = self.g.tamano({"id": rel})
        self.assertEqual(res["estado"], "ok", res)
        self.assertEqual(res["datos"]["bytes_total"], 8192)
        ver = self.g.verificar({"id": rel})
        self.assertEqual(ver["datos"]["estado_integridad"], "correcto")

    def test_id_de_archivo_sin_carpeta_y_enlace_a_la_cache_hf(self):
        """Un id de archivo suelto (sin `/`) también resuelve; es el id del inventario de ComfyUI."""
        destino = os.path.join(self.R, "huggingface", "hub", "models--org--ace", "snapshots", "a" * 40,
                               "ace_step_1.5_turbo_aio.safetensors")
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        with open(destino, "wb") as f:
            f.write(b"A" * 4096)
        enlace = os.path.join(self.R, "imagen", "ace_step_1.5_turbo_aio.safetensors")
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(destino, enlace)
        res = self.g.tamano({"id": "ace_step_1.5_turbo_aio.safetensors"})
        self.assertEqual(res["estado"], "ok", res)
        self.assertEqual(res["datos"]["bytes_total"], 4096)

    def test_enlace_a_runtimes_rechazado(self):
        """Un enlace a un árbol ajeno (motores instalados) sigue rechazado."""
        rel = "checkpoints/enlace-runtime.safetensors"
        destino = os.path.join(self.R, "runtimes", "motor", "pesos.safetensors")
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        with open(destino, "wb") as f:
            f.write(b"R" * 1024)
        enlace = os.path.join(self.R, "imagen", rel)
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(destino, enlace)
        with self.assertRaises(self.g.Rechazo) as ctx:
            self.g.tamano({"id": rel})
        self.assertEqual(ctx.exception.codigo, "id_invalido")

    def test_enlace_hacia_fuera_de_raiz_rechazado(self):
        fuera = os.path.join(self.P, "fuera", "secreto.safetensors")
        with open(fuera, "wb") as f:
            f.write(b"X" * 4096)
        rel = "checkpoints/escape.safetensors"
        enlace = os.path.join(self.R, "imagen", rel)
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(fuera, enlace)
        with self.assertRaises(self.g.Rechazo) as ctx:
            self.g.tamano({"id": rel})
        self.assertEqual(ctx.exception.codigo, "id_invalido")

    def test_enlace_carpeta_interno_dentro_de_imagen_es_valido(self):
        rel_carpeta = os.path.join("imagen", "checkpoints", "carpeta-real")
        self.escribir(os.path.join(rel_carpeta, "model.safetensors"), b"M" * 4096)
        self.escribir(os.path.join(rel_carpeta, "config.json"), b"{}" * 100)
        rel_enlace = "checkpoints/carpeta-enlazada"
        enlace = os.path.join(self.R, "imagen", rel_enlace)
        os.symlink(os.path.basename(rel_carpeta), enlace)
        res = self.g.tamano({"id": rel_enlace})
        self.assertEqual(res["estado"], "ok")
        self.assertEqual(res["datos"]["archivos_n"], 2)

    def test_enlace_carpeta_a_otro_arbol_de_raiz_rechazado(self):
        rel_carpeta = os.path.join("models", "otro-modelo")
        self.escribir(os.path.join(rel_carpeta, "model.safetensors"), b"Z" * 4096)
        rel_enlace = "checkpoints/otro-modelo-enlace"
        enlace = os.path.join(self.R, "imagen", rel_enlace)
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(os.path.join(self.R, rel_carpeta), enlace)
        with self.assertRaises(self.g.Rechazo) as ctx:
            self.g.tamano({"id": rel_enlace})
        self.assertEqual(ctx.exception.codigo, "id_invalido")

    def alta_de_recurso(self, rel: str, enlace: str) -> None:
        over = self.overrides()
        over[rel] = {"nombre": "Recurso enlazado", "motor": "comfyui", "ruta": enlace}
        self.guardar(os.path.join(self.P, "overrides.json"), over)

    def enlace_de_archivo(self, rel: str, destino_rel: str, *, con_alta: bool = False) -> tuple[str, str]:
        """Recurso de `imagen` que enlaza al archivo real de otro modelo."""
        ajeno = self.escribir(os.path.join(destino_rel, "pesos.safetensors"), b"Z" * 8192)
        enlace = os.path.join(self.R, "imagen", rel)
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(ajeno, enlace)
        if con_alta:
            self.alta_de_recurso(rel, enlace)
        return ajeno, enlace

    def enlace_de_carpeta(self, rel: str, destino_rel: str, *, con_alta: bool = False) -> tuple[str, str]:
        """Recurso de `imagen` que enlaza a la carpeta de otro modelo."""
        ajeno = self.escribir(os.path.join(destino_rel, "pesos.safetensors"), b"Z" * 8192)
        enlace = os.path.join(self.R, "imagen", rel)
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(os.path.join(self.R, destino_rel), enlace)
        if con_alta:
            self.alta_de_recurso(rel, enlace)
        return ajeno, enlace

    def test_enlace_carpeta_a_otro_modelo_no_se_borra_ni_se_mueve(self):
        """El enlace de carpeta a otro modelo se rechaza: ni el impacto ni el alta exponen el destino ajeno."""
        rel = "checkpoints/otro-modelo-enlace"
        ajeno, enlace = self.enlace_de_carpeta(rel, os.path.join("models", "otro-modelo"))
        operaciones = ({"operacion": "eliminar", "id": rel, "modo": "definitivo"},
                       {"operacion": "mover", "id": rel, "destino": os.path.join(self.R, "otra")})
        for op in operaciones:
            with self.subTest(alta=False, operacion=op["operacion"]):
                r = self.orden("impacto", op)
                self.assertEqual(r["estado"], "error", r)
                self.assertEqual(r["error"]["codigo"], "id_invalido", r)
        over = self.overrides()
        over[rel] = {"nombre": "Enlace ajeno", "motor": "comfyui", "ruta": enlace}
        self.guardar(os.path.join(self.P, "overrides.json"), over)
        for op in operaciones:
            with self.subTest(alta=True, operacion=op["operacion"]):
                r = self.orden("impacto", op)
                self.assertEqual(r["estado"], "error", r)
                self.assertEqual(r["error"]["codigo"], "enlace_carpeta_ajena", r)
        self.assertEqual(self.bytes_de(ajeno), b"Z" * 8192)
        self.assertTrue(os.path.islink(enlace))
        self.assertFalse(os.path.exists(os.path.join(self.R, "otra", "otro-modelo")))

    def test_enlace_de_archivo_a_otro_modelo_al_eliminar_solo_quita_el_enlace(self):
        """Un enlace de archivo es el recurso: borrarlo quita el enlace y deja intacto el archivo ajeno."""
        rel = "checkpoints/enlace-archivo-ajeno.safetensors"
        ajeno, enlace = self.enlace_de_archivo(rel, os.path.join("models", "otro-modelo"))
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="eliminar", id=rel, modo="definitivo")
        self.assertIsNotNone(d["token"], d["bloqueos"])
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            r = self.orden("eliminar", {"id": rel, "modo": "definitivo", "token": d["token"],
                                        "nombre_confirmado": rel})
        self.assertEqual(r["estado"], "ok", r)
        self.assertEqual(r["datos"]["borrados_n"], 1, r)
        self.assertFalse(os.path.lexists(enlace))
        self.assertEqual(self.bytes_de(ajeno), b"Z" * 8192)

    def test_enlace_de_archivo_a_otro_modelo_al_mover_solo_mueve_el_enlace(self):
        """Mover un recurso enlazado mueve el enlace, nunca el archivo al que apunta."""
        rel = "checkpoints/enlace-archivo-ajeno.safetensors"
        ajeno, enlace = self.enlace_de_archivo(rel, os.path.join("models", "otro-modelo"), con_alta=True)
        destino = os.path.join(self.R, "otra")
        os.makedirs(destino, exist_ok=True)
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None):
            d = self.impacto(operacion="mover", id=rel, destino=destino)
        self.assertIsNotNone(d["token"], d["bloqueos"])
        with mock.patch("gestor_modelos.limpieza.en_uso", return_value=None), \
                mock.patch.object(self.g, "_lanzar", lambda jid: None):
            r = self.orden("mover", {"id": rel, "destino": destino, "token": d["token"]})
        self.assertEqual(r["estado"], "ok", r)
        jid = r["datos"]["job_id"]
        self.g.ejecutar_trabajo(jid)
        est = self.g.estado_trabajo(jid)
        self.assertEqual(est["estado"], "completado", est)
        nuevo = os.path.join(destino, "checkpoints", os.path.basename(rel))
        self.assertTrue(os.path.islink(nuevo), nuevo)
        self.assertFalse(os.path.lexists(enlace))
        self.assertEqual(self.bytes_de(ajeno), b"Z" * 8192)

    def test_enlace_carpeta_fuera_de_la_raiz_rechazado(self):
        """Un enlace de carpeta que sale de la raíz se rechaza en todas las operaciones."""
        fuera = os.path.join(self.P, "fuera", "carpeta")
        os.makedirs(fuera, exist_ok=True)
        with open(os.path.join(fuera, "secreto.safetensors"), "wb") as f:
            f.write(b"X" * 4096)
        rel = "checkpoints/carpeta-escape"
        enlace = os.path.join(self.R, "imagen", rel)
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(fuera, enlace)
        for op in ({"operacion": "eliminar", "id": rel, "modo": "definitivo"},
                   {"operacion": "mover", "id": rel, "destino": os.path.join(self.R, "otra")}):
            with self.subTest(operacion=op["operacion"]):
                r = self.orden("impacto", op)
                self.assertEqual(r["estado"], "error", r)
                self.assertEqual(r["error"]["codigo"], "id_invalido", r)
        with self.assertRaises(self.g.Rechazo) as ctx:
            self.g.tamano({"id": rel})
        self.assertEqual(ctx.exception.codigo, "id_invalido")
        self.assertTrue(os.path.isfile(os.path.join(fuera, "secreto.safetensors")))
        self.assertTrue(os.path.islink(enlace))

    def test_path_traversal_no_alcanza_archivos_de_otro_modelo(self):
        """`..` y la ruta absoluta no llegan al archivo real de otro modelo ni lo tocan."""
        ajeno = self.escribir(os.path.join("models", "otro-modelo", "pesos.safetensors"), b"Z" * 4096)
        for ident in ("checkpoints/../../models/otro-modelo/pesos.safetensors",
                      os.path.join(self.R, "models", "otro-modelo", "pesos.safetensors")):
            with self.subTest(ident=ident):
                with self.assertRaises(self.g.Rechazo) as ctx:
                    self.g.tamano({"id": ident})
                self.assertEqual(ctx.exception.codigo, "id_invalido")
                r = self.orden("impacto", {"operacion": "eliminar", "id": ident, "modo": "definitivo"})
                self.assertEqual(r["estado"], "error", r)
                self.assertEqual(r["error"]["codigo"], "id_invalido", r)
        self.assertEqual(self.bytes_de(ajeno), b"Z" * 4096)

    def test_ident_con_punto_punto_rechazado(self):
        for ident in ("checkpoints/../checkpoints/real.safetensors",
                      "checkpoints/../../fuera/secreto.gguf"):
            with self.subTest(ident=ident):
                with self.assertRaises(self.g.Rechazo) as ctx:
                    self.g.tamano({"id": ident})
                self.assertEqual(ctx.exception.codigo, "id_invalido")

    def test_ident_con_ruta_absoluta_rechazado(self):
        for ident in ("/etc/passwd", f"{rutas.NVME}/imagen/x.safetensors"):
            with self.subTest(ident=ident):
                with self.assertRaises(self.g.Rechazo) as ctx:
                    self.g.tamano({"id": ident})
                self.assertEqual(ctx.exception.codigo, "id_invalido")

    def test_tamano_y_verificar_modelo_hf_mlx_con_prefijo_y_revision(self):
        rev = "a71e4d38b236d968966a2002c4c895dbd12b1c3c"
        self.hf("mlx-community/Kokoro-82M-bf16",
                {rev: {"model.safetensors": b"K" * 4096, "config.json": b"C" * 4096}},
                main=rev)
        ident = f"hf:mlx-community/Kokoro-82M-bf16@{rev}"
        res = self.g.tamano({"id": ident})
        self.assertEqual(res["estado"], "ok")
        self.assertEqual(res["datos"]["id"], ident)
        self.assertEqual(res["datos"]["bytes_total"], 8192)
        self.assertEqual(res["datos"]["archivos_n"], 2)
        ver = self.g.verificar({"id": ident})
        self.assertEqual(ver["estado"], "ok")
        self.assertEqual(ver["datos"]["estado_integridad"], "correcto")

    def test_tamano_modelo_de_servicio_y_runtime_en_registro_motores(self):
        self.escribir(os.path.join("models", "laya-multilingual", "model.safetensors"), b"L" * 4096)
        self.hf("higurashi-ai/Haru-4B", {"8d6e83bcd3": {"model.safetensors": b"H" * 8192}}, main="8d6e83bcd3")
        registro = {
            "laya-mlx": {
                "gestion": "servicio",
                "modelo": {
                    "id": "laya-multilingual",
                    "nombre": "Laya multilingual",
                    "ruta": os.path.join(self.R, "models", "laya-multilingual"),
                },
            },
            "haru-mlx": {
                "gestion": "registro",
                "pesos": [{"repo": "higurashi-ai/Haru-4B", "commit": "8d6e83bcd3"}],
                "modelos_conocidos": [{"id": "haru-4b", "nombre": "Haru-4B", "repo": "higurashi-ai/Haru-4B"}],
            },
        }
        with mock.patch.object(self.g, "_registro_motores", return_value=registro):
            r1 = self.g.tamano({"id": "laya-multilingual"})
            self.assertEqual(r1["datos"]["bytes_total"], 4096)
            r2 = self.g.tamano({"id": "haru-4b"})
            self.assertEqual(r2["datos"]["bytes_total"], 8192)

    def test_identificadores_maliciosos_siguen_rechazados(self):
        malos = [
            "",
            "../etc/passwd",
            "checkpoints/../../etc/passwd",
            "/etc/passwd",
            "~/secrets.env",
            "checkpoints/foo;rm -rf /",
            "checkpoints/foo\x00bar",
            "hf:org/repo/../../etc",
            "hf:../evil@1234",
            "checkpoints//doble.safetensors",
            "checkpoints/./actual.safetensors",
        ]
        for ident in malos:
            with self.subTest(ident=ident):
                with self.assertRaises(self.g.Rechazo) as ctx:
                    self.g.tamano({"id": ident})
                self.assertEqual(ctx.exception.codigo, "id_invalido")


if __name__ == "__main__":
    unittest.main()
