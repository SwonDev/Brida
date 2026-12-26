"""Versión o revisión disponible por modelo instalado. En un subproceso con GESTOR_PRUEBA; HF y Civitai son
dobles: ni red ni descargas."""

from __future__ import annotations

import io
import os
import subprocess
import sys
import time
import unittest

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import borrado_temporales, rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

A, B = "a" * 40, "b" * 40
SHA1, SHA2 = "1" * 64, "2" * 64


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "gestor_modelos.pruebas.test_actualizaciones",
                "-v",
            ],
            cwd=LIB,
            capture_output=True,
            text=True,
            env=entorno.entorno_aislado(sandbox=borrado_temporales.sandbox_fresca(self, "gestor-b18-", rutas.NVME_PRUEBAS), GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"),
        )
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(
            ran - omitidos,
            0,
            f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}",
        )
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class ErrorHttp(RuntimeError):
    pass


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestActualizaciones(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import actualizaciones, rutas

        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.a = actualizaciones
        if os.path.exists(actualizaciones.CACHE):
            os.remove(actualizaciones.CACHE)
        # Una instantánea con la estructura real de la caché de HF: los pesos son enlaces a blobs con su SHA-256.
        self.hub = borrado_temporales.sandbox_fresca(self, "hub-", rutas.NVME_PRUEBAS)
        snap = os.path.join(self.hub, "models--org--modelo", "snapshots", A)
        blobs = os.path.join(self.hub, "models--org--modelo", "blobs")
        os.makedirs(snap)
        os.makedirs(blobs)
        with open(os.path.join(blobs, SHA1), "wb") as fh:
            fh.write(b"pesos")
        os.symlink(
            os.path.join("..", "..", "blobs", SHA1),
            os.path.join(snap, "model.safetensors"),
        )
        with open(os.path.join(snap, "README.md"), "w", encoding="utf-8") as fh:
            fh.write("x")
        self.catalogo = {
            "modelo": {"nombre": "Modelo", "ruta": snap},
            "otro-igual": {
                "origen_descarga": {
                    "fuente": "huggingface",
                    "repo": "org/modelo",
                    "commit": A,
                }
            },
            "pack": {"ruta": "/home/x/.local/state/strata/launch/pack.json"},
        }
        self.sidecars = [
            {
                "modelo_id": 16014,
                "version_id": 28907,
                "nombre": "LoRA",
                "baseModel": "SD 1.5",
            }
        ]

    def llamadas(self, sha=A, archivos=None, cv=None, errores=None, token="tok"):
        self.pedidas = []

        def info_hf(repo, tok):
            self.pedidas.append(("hf", repo, tok))
            if errores and errores.get(("hf", tok)):
                raise errores[("hf", tok)]
            return {
                "sha": sha,
                "modificado": "2026-11-24T00:00:00.000Z",
                "archivos": archivos
                if archivos is not None
                else [{"ruta": "model.safetensors", "sha256": SHA1}],
            }

        def modelo_cv(ident, tok):
            self.pedidas.append(("cv", ident, tok))
            if errores and errores.get(("cv", None)):
                raise errores[("cv", None)]
            return cv or {
                "id": ident,
                "modelVersions": [
                    {"id": 28907, "publishedAt": "2023-03-25"},
                    {"id": 19075, "publishedAt": "2023-03-05"},
                ],
            }

        return {"info_hf": info_hf, "modelo_cv": modelo_cv, "token": lambda p: token}

    def _comprobar(self, **kw):
        datos = self.a.comprobar(
            llamadas=self.llamadas(**kw), catalogo=self.catalogo, sidecars=self.sidecars
        )
        return {m["id"]: m for m in datos["modelos"]}

    def test_al_dia_sin_origen_y_una_peticion_por_repo(self):
        m = self._comprobar()
        self.assertEqual(
            {k: v["estado"] for k, v in m.items()},
            {
                "modelo": "al_dia",
                "otro-igual": "al_dia",
                "pack": "sin_origen",
                "civitai:16014:28907": "al_dia",
            },
        )
        self.assertEqual(
            [p[:2] for p in self.pedidas], [("hf", "org/modelo"), ("cv", 16014)]
        )  # sin repetir repo
        self.assertEqual(
            m["modelo"]["instalado"], {"repo": "org/modelo", "revision": A}
        )
        self.assertTrue(all("_pesos" not in v and v["comprobado"] for v in m.values()))

    def test_revision_nueva_con_y_sin_cambio_de_pesos(self):
        m = self._comprobar(
            sha=B,
            archivos=[
                {"ruta": "model.safetensors", "sha256": SHA2},
                {"ruta": "README.md"},
            ],
        )
        d = m["modelo"]["disponible"]
        self.assertEqual(
            (
                m["modelo"]["estado"],
                d["revision"],
                d["cambia_pesos"],
                d["archivos_cambiados"],
            ),
            ("actualizacion", B, True, ["model.safetensors"]),
        )
        m = self._comprobar(
            sha=B,
            archivos=[
                {"ruta": "model.safetensors", "sha256": SHA1},
                {"ruta": "README.md"},
            ],
        )
        self.assertIs(
            m["modelo"]["disponible"]["cambia_pesos"], False
        )  # solo cambió la card
        m = self._comprobar(
            sha=B, archivos=[{"ruta": "otro.safetensors", "sha256": SHA2}]
        )
        self.assertEqual(
            m["modelo"]["disponible"]["archivos_cambiados"], ["model.safetensors"]
        )  # desaparecido

    def test_errores_retirado_y_cuenta(self):
        m = self._comprobar(
            errores={
                ("hf", None): ErrorHttp("Hugging Face respondió 404 tras reintentos")
            }
        )
        self.assertEqual(m["modelo"]["estado"], "retirado")
        m = self._comprobar(
            errores={
                ("hf", None): ErrorHttp("Hugging Face respondió 401 tras reintentos")
            }
        )
        self.assertEqual(
            m["modelo"]["estado"], "al_dia"
        )  # gated: segunda vez, con la cuenta
        self.assertEqual([p[2] for p in self.pedidas if p[0] == "hf"], [None, "tok"])
        m = self._comprobar(
            errores={
                ("hf", None): ErrorHttp("Hugging Face respondió 403 tras reintentos")
            },
            token=None,
        )
        self.assertEqual(m["modelo"]["estado"], "requiere_cuenta")
        m = self._comprobar(
            errores={("cv", None): ErrorHttp("Civitai: no se pudo conectar")}
        )
        self.assertEqual(
            (m["civitai:16014:28907"]["estado"], m["modelo"]["estado"]),
            ("error", "al_dia"),
        )

    def test_civitai_version_nueva_y_marcado(self):
        cv = {
            "id": 16014,
            "modelVersions": [
                {
                    "id": 30000,
                    "name": "v4",
                    "publishedAt": "2026-11-01",
                    "baseModel": "SDXL 1.0",
                },
                {"id": 28907, "publishedAt": "2023-03-25"},
            ],
        }
        m = self._comprobar(cv=cv)["civitai:16014:28907"]
        notas = m["disponible"].pop("notas")
        self.assertEqual(
            (m["estado"], m["disponible"]),
            (
                "actualizacion",
                {
                    "version_id": 30000,
                    "nombre": "v4",
                    "publicada": "2026-11-01",
                    "base_model": "SDXL 1.0",
                    "mismo_base": False,
                },
            ),
        )
        self.assertEqual(
            (notas["fuente"], [e["id"] for e in notas["entradas"]], notas["completas"]),
            ("civitai", ["30000"], True),
        )
        m = self._comprobar(cv={**cv, "minor": True})["civitai:16014:28907"]
        self.assertEqual(
            (m["estado"], m["disponible"]), ("retirado", None)
        )  # minor: nunca se ofrece

    def test_la_historia_de_commits_usa_el_espejo_configurado(self):
        """El espejo de descargas cubre también la consulta de commits."""
        from gestor_modelos import explorar, rutas
        from gestor_modelos.pruebas import entorno
        from unittest import mock

        entorno.nombres_publicos(self, "hf-mirror.example")
        rutas.guardar_ajuste("hf_endpoint", "https://hf-mirror.example")
        self.addCleanup(rutas.guardar_ajuste, "hf_endpoint", "https://huggingface.co")
        urls = []

        def json_url(abrir, url, token, plazo, servicio):
            urls.append(url)
            return []

        with mock.patch.object(explorar, "_json_url", json_url):
            commits = self.a._llamadas_por_defecto()["commits_hf"](
                "org/modelo", B, None
            )
        self.assertEqual(commits, [])
        self.assertEqual(
            urls, [f"https://hf-mirror.example/api/models/org/modelo/commits/{B}"]
        )

    def test_notas_de_version_de_hf_y_civitai(self):
        """Los commits desde la revisión instalada y las descripciones de las versiones nuevas."""
        commits = [
            {
                "id": B,
                "title": "Arregla la plantilla",
                "message": "Detalle\x07 del cambio",
                "date": "2026-11-20",
            },
            {
                "id": "c" * 40,
                "title": "Sube pesos",
                "message": "",
                "date": "2026-11-10",
            },
            {"id": A, "title": "Instalada", "date": "2026-10-01"},
            {"id": "d" * 40, "title": "Anterior"},
        ]
        ll = self.llamadas(
            sha=B, archivos=[{"ruta": "model.safetensors", "sha256": SHA2}]
        )
        pedidas_commits = []
        ll["commits_hf"] = lambda repo, sha, tok: (
            pedidas_commits.append((repo, sha)),
            commits,
        )[1]
        datos = self.a.comprobar(
            llamadas=ll, catalogo=self.catalogo, sidecars=self.sidecars
        )
        m = {x["id"]: x for x in datos["modelos"]}
        n = m["modelo"]["disponible"]["notas"]
        self.assertEqual(
            [e["titulo"] for e in n["entradas"]], ["Arregla la plantilla", "Sube pesos"]
        )
        self.assertEqual(
            (n["fuente"], n["completas"], n["entradas"][0]["texto"]),
            ("huggingface", True, "Detalle del cambio"),
        )
        self.assertEqual(
            pedidas_commits, [("org/modelo", B)]
        )  # una vez por repo y revisión
        self.assertEqual(m["otro-igual"]["disponible"]["notas"], n)
        # Repo con acceso restringido: info_hf solo va con la cuenta y las notas reutilizan esa misma cuenta.
        ll = self.llamadas(
            sha=B,
            archivos=[{"ruta": "model.safetensors", "sha256": SHA2}],
            errores={
                ("hf", None): ErrorHttp("Hugging Face respondió 401 tras reintentos")
            },
        )
        tokens = []
        ll["commits_hf"] = lambda repo, sha, tok: (tokens.append(tok), commits)[1]
        self.a.comprobar(llamadas=ll, catalogo=self.catalogo, sidecars=self.sidecars)
        self.assertEqual(tokens, ["tok"])
        ll["commits_hf"] = lambda repo, sha, tok: commits[
            :2
        ]  # la instalada no está en la página
        n = {
            x["id"]: x
            for x in self.a.comprobar(
                llamadas=ll, catalogo=self.catalogo, sidecars=self.sidecars
            )["modelos"]
        }["modelo"]["disponible"]["notas"]
        self.assertIs(n["completas"], False)
        cv = {
            "id": 16014,
            "modelVersions": [
                {
                    "id": 30001,
                    "name": "v5",
                    "publishedAt": "2026-11-20",
                    "description": "<p>Más <b>nítido</b></p><script>x</script>",
                },
                {
                    "id": 30000,
                    "name": "v4",
                    "publishedAt": "2026-11-01",
                    "description": "<p>Cambios</p>",
                },
                {
                    "id": 28907,
                    "publishedAt": "2023-03-25",
                    "description": "<p>la instalada</p>",
                },
            ],
        }
        n = self._comprobar(cv=cv)["civitai:16014:28907"]["disponible"]["notas"]
        self.assertEqual(
            [(e["titulo"], e["texto"]) for e in n["entradas"]],
            [("v5", "Más nítido"), ("v4", "Cambios")],
        )
        # Una caché de antes de las notas: la clave sale igualmente (null).
        from gestor_modelos import util

        util.guardar_json(
            self.a.CACHE,
            {
                "ts": __import__("time").time(),
                "peticiones": 1,
                "modelos": [
                    {
                        "id": "x",
                        "estado": "actualizacion",
                        "disponible": {"revision": B},
                    }
                ],
            },
        )
        self.assertIsNone(self.a.actualizaciones()["modelos"][0]["disponible"]["notas"])

    def test_plazo_total(self):
        tiempos = iter([0] + [1000] * 20)
        datos = self.a.comprobar(
            llamadas=self.llamadas(),
            catalogo=self.catalogo,
            sidecars=self.sidecars,
            reloj=lambda: next(tiempos),
        )
        self.assertTrue(
            all(m["estado"] in ("error", "sin_origen") for m in datos["modelos"])
        )
        self.assertEqual(self.pedidas, [])

    def test_cache_un_dia_y_comprobar_una_vez_por_hora(self):
        kw = {
            "llamadas": self.llamadas(),
            "catalogo": self.catalogo,
            "sidecars": self.sidecars,
        }
        sal = self.a.actualizaciones(ahora=1_000_000.0, **kw)
        self.assertEqual(
            (sal["desde_cache"], sal["resumen"]),
            (
                False,
                {
                    "al_dia": 3,
                    "actualizacion": 0,
                    "ausente": 0,
                    "sin_origen": 1,
                    "desconocido": 0,
                    "otros": 0,
                },
            ),
        )
        n = len(self.pedidas)
        sal = self.a.actualizaciones(ahora=1_000_000.0 + 3600 * 5, **kw)
        self.assertEqual((sal["desde_cache"], len(self.pedidas)), (True, n))
        sal = self.a.actualizaciones(refrescar=True, ahora=1_000_000.0 + 1800, **kw)
        self.assertEqual(sal["aviso"], "solo se puede comprobar una vez por hora")
        sal = self.a.actualizaciones(refrescar=True, ahora=1_000_000.0 + 3601, **kw)
        self.assertFalse(sal["desde_cache"])
        self.assertTrue(sal["lee_llavero"])

    def test_dice_que_no_se_comprobo_nada_con_el_disco_sin_responder(self):
        from gestor_modelos import util

        guardado = {"ts": 1000.0, "modelos": [{"id": "m", "estado": "al_dia"}]}
        util.guardar_json(self.a.CACHE, guardado)
        self.assertNotIn("omitida", self.a.actualizaciones(ahora=1060.0))
        util.guardar_json(self.a.CACHE, {**guardado, "omitida": "el almacenamiento de datos no responde"})
        self.assertTrue(self.a.actualizaciones(ahora=1060.0)["omitida"])

    def test_vigilante_una_vez_al_dia_con_cerrojo(self):
        from gestor_modelos import util

        hijos = []

        def lanzar(orden, **kw):
            hijos.append((orden, os.dup(kw["pass_fds"][0]), kw["env"]))

        # La caché vigente incluye su generación; con la misma, la pasada espera 24 h.
        util.guardar_json(
            self.a.CACHE, {"ts": 10.0, "modelos": [], "generacion": self.a.generacion()}
        )
        self.assertFalse(
            self.a.quizas_comprobar(False, ahora=10.0 + 2 * 86400, lanzar=lanzar)
        )
        self.assertFalse(
            self.a.quizas_comprobar(True, ahora=10.0 + 3600, lanzar=lanzar)
        )
        self.assertTrue(
            self.a.quizas_comprobar(True, ahora=10.0 + 86401, lanzar=lanzar)
        )
        self.assertFalse(
            self.a.quizas_comprobar(True, ahora=10.0 + 86401, lanzar=lanzar)
        )  # el hijo tiene el cerrojo
        self.assertEqual(
            hijos[0][0][-2:], ["gestor_modelos.actualizaciones", "--comprobar"]
        )
        self.assertNotIn("HF_TOKEN", hijos[0][2])
        os.close(hijos[0][1])
        # Un cambio de generación adelanta la pasada aunque no hayan pasado 24 h.
        util.guardar_json(
            self.a.CACHE, {"ts": 10.0, "modelos": [], "generacion": "otra"}
        )
        self.assertTrue(self.a.quizas_comprobar(True, ahora=10.0 + 3600, lanzar=lanzar))
        os.close(hijos[-1][1])

    def test_reloj_atrasado_no_para_el_vigilante_de_actualizaciones(self):
        from gestor_modelos import util
        hijos = []

        def lanzar(orden, **kw):
            hijos.append((orden, os.dup(kw["pass_fds"][0])))

        util.guardar_json(self.a.CACHE, {"ts": time.time() + 7200, "modelos": [],
                                         "generacion": self.a.generacion()})
        self.assertTrue(self.a.quizas_comprobar(True, ahora=time.time(), lanzar=lanzar))
        self.assertEqual(len(hijos), 1)
        os.close(hijos[0][1])

    def test_despacho(self):
        from unittest import mock
        from gestor_modelos import app_api

        with mock.patch.object(
            self.a, "actualizaciones", lambda refrescar=False: {"r": refrescar}
        ):
            self.assertEqual(
                app_api.despachar(["actualizaciones", "--json"], stdin=io.StringIO("")),
                {"r": False},
            )
            self.assertEqual(
                app_api.despachar(
                    ["actualizaciones", "--json", "--refrescar"], stdin=io.StringIO("")
                ),
                {"r": True},
            )
        src = open(entorno.binario_repositorio("modelos-control"), encoding="utf-8").read()
        self.assertIn('"novedades-x", "actualizaciones",', src)


if __name__ == "__main__":
    unittest.main()
