"""Imágenes similares con EmbeddingGemma 2. Sin servicio real: un `embed` doble con vectores fijos."""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
NVME = rutas.NVME
NVME_PRUEBAS = rutas.NVME_PRUEBAS
PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 32
JPG = b"\xff\xd8\xff\xe0" + b"\x00" * 32


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        sandbox = tempfile.mkdtemp(prefix="gestor-s53-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, sandbox, True)
        volumen = os.path.join(sandbox, "volumen")
        os.makedirs(volumen, exist_ok=True)
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_imagenes_similares", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, "GESTOR_PRUEBA": sandbox, "GESTOR_PRUEBA_RAIZ": volumen,
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestSimilares(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import imagenes_similares, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.s, self.rutas = imagenes_similares, rutas
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="s53-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.gen, self.cache = os.path.join(self.raiz, "gen"), os.path.join(self.raiz, "cache")
        for p in (mock.patch.object(rutas, "GENERACIONES", self.gen),
                  mock.patch.object(imagenes_similares, "raiz_cache", lambda: self.cache)):
            p.start()
            self.addCleanup(p.stop)
        if os.path.exists(imagenes_similares._indice()):
            os.unlink(imagenes_similares._indice())
        # Cada imagen «es» un color: su vector dice cuál. El texto «rojo» apunta al rojo.
        self.vectores = {"rojo": [1, 0, 0], "rojizo": [0.9, 0.1, 0], "azul": [0, 0, 1], "oculta": [1, 0, 0]}
        self.pedidas = []

        def embed(entradas):
            self.pedidas.append(len(entradas))
            sal = []
            for e in entradas:
                clave = os.path.basename(e["image"]).split(".")[0].split("-")[0] if "image" in e else e["text"].split()[-1]
                sal.append([*self.vectores.get(clave, [0, 1, 0]), *([0.0] * 253)])
            return {"embeddings": sal}
        self.embed = embed
        self.salud = {"engine": {"loaded": True}}
        self.rojo = self.imagen(os.path.join(self.gen, "imagen", "2026-11-25", "aaaaaa01", "rojo.png"), PNG)
        self.imagen(os.path.join(self.gen, "imagen", "2026-11-25", "bbbbbb02", "rojizo.png"), PNG)
        self.imagen(os.path.join(self.gen, ".efimeras", "cccccc03", "oculta.png"), PNG)      # nunca se indexa
        self.imagen(os.path.join(self.gen, "imagen", "2026-11-25", "aaaaaa01", "previas", "rojo-paso1.png"), PNG)
        self.imagen(os.path.join(self.gen, "imagen", "2026-11-25", "aaaaaa01", "entrada.png"), PNG)
        self.clave = "d" * 64
        self.imagen(os.path.join(self.cache, self.clave), JPG)                                 # «azul» por defecto no
        self.vectores[self.clave[:8]] = [0, 0, 1]

    def imagen(self, ruta, datos):
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        open(ruta, "wb").write(datos)
        return ruta

    def buscar(self, **datos):
        return self.s.buscar({"version_contrato": 1, **datos}, embed=self.embed, salud=self.salud)

    def test_por_imagen_texto_clave_y_job(self):
        r = self.buscar(consulta={"ruta": self.rojo})
        self.assertEqual(r["estado"], "ok", r)
        self.assertEqual([os.path.basename(x["ruta"]) for x in r["resultados"]][0], "rojizo.png")   # la propia no sale
        self.assertNotIn("oculta.png", str(r["resultados"]))
        self.assertEqual(r["resultados"][0]["job_id"], "bbbbbb02")
        self.assertEqual((r["indexadas"], r["pendientes"]), (3, 0))
        r = self.buscar(consulta={"texto": "algo rojo"}, ambitos=["generaciones"], limite=1)
        self.assertEqual(os.path.basename(r["resultados"][0]["ruta"]), "rojo.png")
        r = self.buscar(consulta={"job_id": "aaaaaa01"}, ambitos=["catalogo"])
        self.assertEqual([x["clave"] for x in r["resultados"]], [self.clave])
        r = self.buscar(consulta={"clave": self.clave}, umbral=0.5)
        self.assertEqual(r["resultados"], [])                                   # nada se le parece lo bastante

    def test_incremental_y_sin_salirse_de_sus_raices(self):
        self.buscar(consulta={"texto": "rojo"})
        antes = sum(self.pedidas)
        self.buscar(consulta={"texto": "rojo"})
        self.assertEqual(sum(self.pedidas) - antes, 1)                          # solo la consulta: nada que reindexar
        os.unlink(self.rojo)
        self.assertEqual(self.buscar(consulta={"texto": "rojo"})["indexadas"], 2)   # lo borrado sale del índice
        fuera = self.imagen(os.path.join(self.raiz, "fuera.png"), PNG)
        enlace = os.path.join(self.gen, "imagen", "2026-11-25", "bbbbbb02", "enlace.png")
        os.symlink(fuera, enlace)
        for consulta in ({"ruta": fuera}, {"ruta": enlace}, {"ruta": "/etc/hosts"}, {"clave": "../x"},
                         {"texto": "x\x00"}, {"ruta": 1}, {"texto": "a", "ruta": fuera}):
            self.assertEqual(self.buscar(consulta=consulta)["estado"], "error", consulta)
        self.assertEqual(oct(os.stat(self.s._indice()).st_mode & 0o777), "0o600")

    def test_presupuesto_pendientes_y_sin_memoria(self):
        for n in range(40):
            self.imagen(os.path.join(self.gen, "imagen", "2026-11-25", f"e{n:05d}", "x.png"), PNG)
        reloj = iter([0, 0, 100] + [100] * 50)
        r = self.s.buscar({"version_contrato": 1, "consulta": {"texto": "rojo"}}, embed=self.embed, salud=self.salud,
                          reloj=lambda: next(reloj))
        self.assertEqual((r["nuevas"], r["pendientes"]), (16, 27))              # un lote y se acabó el tiempo
        with mock.patch("gestor_modelos.procesos.presion_memoria", lambda: 1), \
                mock.patch("gestor_modelos.procesos.wired_gib", lambda: 125.0), \
                mock.patch("gestor_modelos.procesos.ram_total_gib", lambda: 128.0):
            r = self.s.buscar({"version_contrato": 1, "consulta": {"texto": "rojo"}}, embed=self.embed,
                              salud={"engine": {"loaded": False}})
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("aplazado", "servicio"))
        self.assertIn("GB libres", r["error"]["mensaje"])

    def test_lote_rechazado_va_una_a_una(self):
        def embed(entradas):
            if len(entradas) > 1:
                raise ValueError("400")
            return self.embed(entradas)
        r = self.s.buscar({"version_contrato": 1, "consulta": {"texto": "rojo"}}, embed=embed, salud=self.salud)
        self.assertEqual((r["estado"], r["indexadas"]), ("ok", 3))

    def test_url_de_prueba_solo_en_una_prueba_aislada(self):
        # La dirección del servicio se sustituye solo en una prueba aislada y solo por loopback.
        variable = self.s.VARIABLE_URL_PRUEBA
        with mock.patch.dict(os.environ, {variable: "http://127.0.0.1:9"}):
            self.assertEqual(self.s.url(), "http://127.0.0.1:9")
            self.assertEqual(self.s._salida("ok")["red"]["local"], "http://127.0.0.1:9")
            with mock.patch.object(self.rutas, "aislado", return_value=False):
                self.assertEqual(self.s.url(), "http://127.0.0.1:8737")
                self.assertEqual(self.s._salida("ok")["red"]["local"], "http://127.0.0.1:8737")
        for mala in ("http://example.com:80", "http://127.0.0.1:70000", "http://127.0.0.1:0", "https://127.0.0.1:9",
                     "http://127.0.0.1:9/", "http://127.0.0.1:09"):
            with mock.patch.dict(os.environ, {variable: mala}):
                self.assertEqual(self.s.url(), "http://127.0.0.1:8737", mala)


if __name__ == "__main__":
    unittest.main()
