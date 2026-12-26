"""Motores por modalidad. ComfyUI y MFLUX se instalan por `motor instalar` desde su etiqueta (commit) o su rueda de
PyPI (sha256), con las dependencias en un lock con hashes; `planificar` elige el motor por la modalidad y
devuelve `no_disponible` sin motor instalable. En un subproceso con GESTOR_PRUEBA: ni red, ni procesos, ni
descargas."""
from __future__ import annotations

import ast
import contextlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import borrado_temporales, firmas, motores, rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
from gestor_modelos.pruebas.entorno import _UV_FALSO  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
COMMIT = "a277b5bf213e8a44fa34817b7770b54f86ef4cea"
SHA = "6" * 64
CATALOGO = {
    "comfyui": {"nombre": "ComfyUI", "tipo": "imagen", "gestion": "registro", "binario": ".venv/bin/python",
                "humo": "comfyui", "origen": {"tipo": "github-tag", "repo": "Comfy-Org/ComfyUI"}},
    "mflux": {"nombre": "MFLUX", "tipo": "imagen", "gestion": "registro", "binario": ".venv/bin/mflux-generate",
              "humo": "mflux", "origen": {"tipo": "pypi", "paquete": "mflux", "repo": "mflux-community/mflux"}},
    "acestep": {"nombre": "ACE-Step (pipeline PyTorch)", "tipo": "audio", "gestion": "registro",
                "binario": ".venv/bin/python", "humo": "acestep",
                "origen": {"tipo": "github-tag", "repo": "ace-step/ACE-Step-1.5", "carpeta": "ACE-Step-1.5",
                           "lock": "uv.lock", "ayuda": ["cli.py", "--help"], "espera_ayuda": "usage:"}},
}
ETIQUETA = {"version": "v0.46.0", "asset": "ComfyUI-v0.46.0", "tipo": "github-tag", "tam": 0, "sha256": None,
            "url": "https://github.com/Comfy-Org/ComfyUI/releases/tag/v0.46.0", "commit": COMMIT}
RUEDA = {"version": "0.24.0", "asset": "mflux-0.24.0-py3-none-any.whl", "tipo": "pypi", "tam": 1735010,
         "sha256": SHA, "commit": None,
         "url": "https://files.pythonhosted.org/packages/91/5e/abc/mflux-0.24.0-py3-none-any.whl"}
ETIQUETA_ACESTEP = {"version": "v0.1.8", "asset": "ACE-Step-1.5-v0.1.8", "tipo": "github-tag", "tam": 0, "sha256": None,
                    "url": "https://github.com/ace-step/ACE-Step-1.5/releases/tag/v0.1.8", "commit": COMMIT}


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        sandbox = borrado_temporales.sandbox_fresca(self, "gestor-b15-", rutas.NVME_PRUEBAS)
        nvme = os.path.join(sandbox, "nvme")
        os.makedirs(nvme, exist_ok=True)
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_motores_modalidades", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, "GESTOR_PRUEBA": sandbox, "GESTOR_PRUEBA_RAIZ": nvme,
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class TestRegistro(unittest.TestCase):
    """Invariantes del registro real (solo lectura)."""

    def setUp(self):
        from gestor_modelos import motores
        self.m = motores
        self.reg = motores.registro()

    def test_comfyui_y_mflux_instalables_y_probados_como_motor(self):
        for ident, tipo in (("comfyui", "github-tag"), ("mflux", "pypi")):
            e = self.reg[ident]
            self.assertEqual((e["gestion"], e["origen"]["tipo"], e["humo"]), ("registro", tipo, ident))
        self.assertEqual(self.m.modalidades("comfyui"), ["imagen", "musica", "audio", "sfx", "video", "3d"])

    def test_voz_de_t70d_por_subtipo_y_sin_avisos_de_licencia(self):
        """Subtipos no excluyentes; MLX-Audio compartido con música."""
        self.assertEqual(self.m.modalidades("mlx-audio"), ["musica", "audio_voz"])
        with parches_motores.parchear(self.m, "instalado", lambda i: False):
            elegido = {st: self.m.para_modalidad("audio_voz", subtipo=st)["id"]
                       for st in ("tts", "clonacion", "stt", "stt-lotes", "tiempo_real", "conversion")}
        self.assertEqual(elegido, {"tts": "mlx-audio", "clonacion": "mlx-audio", "stt": "mlx-audio",
                                   "stt-lotes": "mlx-audio", "tiempo_real": "haru-mlx", "conversion": "seed-vc"})
        rec = self.reg["mlx-audio"]["modelos_recomendados"]
        # Los pesos que sirven en MLX (mlx-community), con el original como dato.
        self.assertEqual((rec["tts"]["original"], rec["tts"]["rapido_original"], rec["clonacion"]["original"]),
                         ("Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice", "hexgrad/Kokoro-82M", "Qwen/Qwen3-TTS-12Hz-1.7B-Base"))
        self.assertEqual(rec["stt"]["original"], "CohereLabs/cohere-transcribe-2.0")
        self.assertTrue(all(rec[k]["defecto"].startswith("mlx-community/") for k in ("tts", "clonacion", "stt", "musica")))
        self.assertNotIn("licencia_aviso", json.dumps(self.reg))     # La licencia es un dato

    def test_motores_nuevos_sin_instalar_no_son_instalables_por_b9(self):
        for ident in ("fastvideo", "yue", "whisper-cpp", "rvc"):
            self.assertEqual(self.reg[ident]["gestion"], "conocido", ident)
        self.assertEqual(self.reg["seed-vc"]["origen"]["tipo"], "github-commit")    # Instalable por commit
        self.assertEqual(self.reg["idol-sdk"]["origen"]["tipo"], "github-commit")   # También
        self.assertTrue(self.reg["rvc"].get("descartado"))
        self.assertEqual(self.reg["mlx-audio"]["gestion"], "registro")            # Ya instalable por `motor instalar`
        self.assertEqual(self.reg["whisper-cpp"]["pendiente"]["de"], "Autopiloto")
        self.assertTrue(self.reg["yue"].get("experimental"))

    def test_acestep_se_instala_desde_su_etiqueta_con_el_lock_del_repo(self):
        """ACE-Step 1.5 soporta macOS arm64 y publica uv.lock; `motor instalar` lo instala con ese lock."""
        e = self.reg["acestep"]
        self.assertEqual((e["gestion"], e["clase"], e["humo"]), ("registro", "runtime_dedicado", "acestep"))
        self.assertEqual(e["origen"]["tipo"], "github-tag")
        self.assertEqual((e["origen"]["repo"], e["origen"]["lock"], e["origen"]["carpeta"]),
                         ("ace-step/ACE-Step-1.5", "uv.lock", "ACE-Step-1.5"))
        self.assertNotIn("manifiesto", e)          # ya no queda «sin versión fijada»
        self.assertEqual(e["entorno"]["python"], "3.12")
        self.assertEqual(self.m.resolver("ace-step"), "acestep")

    def test_release_ace_music_contrasta_version_commit_y_digest(self):
        """v0.1.2 queda fijada por commit y digest del asset; ambos se contrastan con los publicados."""
        motor = self.reg["acemusic"]
        info = {
            "version": "v0.1.2",
            "commit": "d51f48d9be1702b4ce6c01e91276eb4918281b09",
            "nativo_sha256": "821e170a869251355893ea8e16714a94ddb7a6b1cabb2538b4546a5d846d3888",
        }
        self.m.exigir_pin_release(motor, info)
        with self.assertRaisesRegex(self.m.SinMotor, "commit.*no coincide"):
            self.m.exigir_pin_release(motor, {**info, "commit": "0" * 40})
        with self.assertRaisesRegex(self.m.SinMotor, "SHA-256 del binario nativo"):
            self.m.exigir_pin_release(motor, {**info, "nativo_sha256": "0" * 64})

    def test_release_ace_music_v020_fija_el_ultimo_commit_y_asset(self):
        """El pin estable anterior sigue fijado junto a la release vigente."""
        motor = self.reg["acemusic"]
        self.m.exigir_pin_release(motor, {
            "version": "v0.2.0",
            "commit": "6a0c54cd3d9cb151e62017e076d1668f530188eb",
            "nativo_sha256": "2754dfe7742f8fc3430161af8da742075704c2ba46305d3914d1a8855b1557c2",
        })
        with self.assertRaisesRegex(self.m.SinMotor, "commit.*no coincide"):
            self.m.exigir_pin_release(motor, {
                "version": "v0.2.0", "commit": "0" * 40,
                "nativo_sha256": "2754dfe7742f8fc3430161af8da742075704c2ba46305d3914d1a8855b1557c2",
            })

    def test_release_ace_music_v021_fija_el_ultimo_commit_y_asset(self):
        """La última estable exige su commit y digest Darwin publicados, además del pin anterior."""
        motor = self.reg["acemusic"]
        info = {
            "version": "v0.2.1",
            "commit": "5ea44b700136fdbc12cf75cfc3f2048c5efa942f",
            "nativo_sha256": "672964445cb6cfb70681ab8f46cd965c3088bc921ede88d08121639ba7597251",
        }
        self.m.exigir_pin_release(motor, info)
        with self.assertRaisesRegex(self.m.SinMotor, "commit.*no coincide"):
            self.m.exigir_pin_release(motor, {**info, "commit": "0" * 40})
        with self.assertRaisesRegex(self.m.SinMotor, "SHA-256 del binario nativo"):
            self.m.exigir_pin_release(motor, {**info, "nativo_sha256": "0" * 64})

    def test_release_nativa_sin_pin_se_rechaza_antes_de_red_o_destino(self):
        """Un .sha256 publicado en la release no suple los pins del registro."""
        motor = json.loads(json.dumps(self.reg["acemusic"]))
        motor["origen"]["commit_fijado"].pop("0.2.1", None)
        motor["origen"]["binario_release"]["sha256_fijado"].pop("0.2.1", None)
        info = {
            "version": "v0.2.1", "commit": "3" * 40,
            "asset": "acemusic-darwin-arm64.tar.gz",
            "url": "https://example.invalid/acemusic-darwin-arm64.tar.gz",
            "sha256": "4" * 64, "nativo_sha256": "5" * 64, "tam": 1,
        }
        with parches_motores.parchear(self.m, "registro", return_value={"acemusic": motor}), \
                parches_motores.parchear(self.m, "_exigir_requisitos"), \
                parches_motores.parchear(self.m, "carpeta",
                                  side_effect=AssertionError("se consultó el destino antes del pin")) as carpeta, \
                parches_motores.parchear(self.m, "_exigir_destino",
                                  side_effect=AssertionError("se validó el destino antes del pin")) as destino, \
                parches_motores.parchear(self.m, "_descargar",
                                  side_effect=AssertionError("se inició una descarga antes del pin")) as descargar:
            with self.assertRaisesRegex(self.m.SinMotor, "no fija el commit"):
                self.m.instalar("acemusic", lambda *_: ("ok", ""), version=info)
        carpeta.assert_not_called()
        destino.assert_not_called()
        descargar.assert_not_called()

    def test_instalable_solo_con_receta_verificable(self):
        """`motores`/publica la misma regla que `motor instalar`: un conocido, un servicio o un
        actualizador nunca se proponen."""
        # Los motivos viajan traducidos; las aserciones en ES exigen el orden es explícito.
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}, clear=False):
            for ident in ("acestep", "comfyui", "mflux", "sd-cpp", "haru-mlx", "llamacpp-prism"):
                self.assertTrue(self.m.instalable(ident), ident)
                self.assertIsNone(self.m.motivo_no_instalable(ident), ident)
            for ident in ("fastvideo", "yue", "whisper-cpp", "rvc", "llamacpp", "egemma", "splash"):
                self.assertFalse(self.m.instalable(ident), ident)
                self.assertTrue(self.m.motivo_no_instalable(ident), ident)
            self.assertIn("receta de instalación", self.m.motivo_no_instalable("fastvideo"))
            self.assertIn("propio mantenedor", self.m.motivo_no_instalable("llamacpp"))
            self.assertIn("fuera del gestor", self.m.motivo_no_instalable("egemma"))

    def test_preferencia_por_modalidad(self):
        con = {"comfyui", "mflux"}
        with parches_motores.parchear(self.m, "instalado", lambda i: i in con):
            self.assertEqual(self.m.para_modalidad("imagen")["id"], "comfyui")
            self.assertEqual(self.m.para_modalidad("imagen", "flux")["id"], "mflux")
            self.assertEqual(self.m.para_modalidad("video")["id"], "comfyui")
        with parches_motores.parchear(self.m, "instalado", lambda i: False):
            e = self.m.para_modalidad("imagen")
            self.assertEqual((e["id"], e["instalado"], e["instalable"]), ("comfyui", False, True))
            e = self.m.para_modalidad("musica")
            self.assertEqual((e["id"], e["instalable"]), ("acemusic", True))      # ACE Music: ACE Music v1 Flash es el principal de música
            e = self.m.para_modalidad("3d")
            self.assertEqual((e["id"], e["instalable"]), ("trellis-silicon", True))
        with parches_motores.parchear(self.m, "instalado", lambda i: i == "idol-sdk"):
            self.assertEqual(self.m.para_modalidad("3d")["id"], "idol-sdk")
        with parches_motores.parchear(self.m, "instalado", lambda i: False):
            e = self.m.para_modalidad("video", "fasth3")
            self.assertEqual((e["id"], e["instalable"]), ("fastvideo", False))
            self.assertIn("todavía no se puede instalar", e["motivo"])
        # Los servicios existentes, como motores instalados (nunca instalables por `motor
        # instalar`)
        for mod, motor in (("embeddings", "egemma"), ("decision", "laya-mlx")):
            with parches_motores.parchear(self.m, "instalado", lambda i: i == motor):
                e = self.m.para_modalidad(mod)
            self.assertEqual((e["id"], e["instalado"], e["instalable"]), (motor, True, False))


class TestUltimaVersion(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import motores
        self.m = motores
        motores.limpiar_cache_canal()

    def _con(self, respuestas):
        stack = contextlib.ExitStack()
        stack.enter_context(parches_motores.parchear(self.m, "_get_json", lambda url: respuestas[url]))

        def etiquetas(repo):
            for url, datos in respuestas.items():
                if url.endswith("/tags?per_page=100"):
                    return datos
            return []

        stack.enter_context(parches_motores.parchear(self.m, "_etiquetas_repo", etiquetas))
        return stack

    def _tags(self, *nombres, releases=None):
        repo = "Comfy-Org/ComfyUI"
        return {
            f"https://api.github.com/repos/{repo}/tags?per_page=100": [
                {"name": n, "commit": {"sha": COMMIT}} for n in nombres],
            f"https://api.github.com/repos/{repo}/releases?per_page=100": releases or [],
            **{f"https://api.github.com/repos/{repo}/commits/{n}": {"sha": COMMIT} for n in nombres},
        }

    def test_github_por_gh_y_si_no_anonima(self):
        """La API de GitHub va por la sesión de gh (sin leer su token) y, si gh no sirve, por la anónima."""
        import subprocess as sp
        import urllib.error

        from gestor_modelos import cliente_github
        url = "https://api.github.com/repos/higurashi-ai/Haru/commits/" + "a" * 40
        llamadas = []

        def gh_con(codigo, salida="", error=""):
            def correr(orden, **kw):
                llamadas.append(orden)
                self.assertEqual(orden[1:], ["api", "repos/higurashi-ai/Haru/commits/" + "a" * 40])
                self.assertIs(kw.get("stdin"), sp.DEVNULL)                       # nunca pregunta
                return sp.CompletedProcess(orden, codigo, salida, error)
            return correr

        def anonima(req, timeout=0):
            raise AssertionError("no debía ir a la API anónima")
        with mock.patch.object(cliente_github, "_gh", lambda: "/opt/homebrew/bin/gh"), \
                mock.patch("urllib.request.urlopen", anonima):
            with mock.patch("subprocess.run", gh_con(0, '{"sha": "%s"}' % ("a" * 40))):
                self.assertEqual(self.m._get_json(url), {"sha": "a" * 40})
            with mock.patch("subprocess.run", gh_con(1, "{}", "gh: No commit found (HTTP 422)")), \
                    self.assertRaises(urllib.error.HTTPError):
                self.m._get_json(url)
        respuesta = mock.MagicMock()

        def _cuerpo():
            cuerpo = io.BytesIO(b'{"sha": "b"}')
            cuerpo.headers = {}
            return cuerpo

        respuesta.__enter__.return_value = _cuerpo()
        for gh, correr in (("/opt/homebrew/bin/gh", gh_con(1, "", "gh: Bad credentials (HTTP 401)")),
                           (None, None)):
            with mock.patch.object(cliente_github, "_gh", lambda: gh), mock.patch("subprocess.run", correr), \
                    mock.patch("urllib.request.urlopen", lambda req, timeout=0: respuesta):
                respuesta.__enter__.return_value = _cuerpo()
                self.assertEqual(self.m._get_json(url), {"sha": "b"})
        with mock.patch.object(cliente_github, "_gh", lambda: "/opt/homebrew/bin/gh"), \
                mock.patch("subprocess.run", lambda *a, **k: self.fail("una ruta que no es de la API no debe llegar a gh")):
            self.assertIsNone(cliente_github.obtener_gh("https://api.github.com/-X POST"))   # nunca una opción de gh

    def test_etiqueta_estable_con_commit(self):
        r = self._tags("v0.46.0", releases=[{"tag_name": "v0.46.0", "published_at": "2026-12-02T00:00:00Z"}])
        with self._con(r):
            v = self.m._ultima_etiqueta(CATALOGO["comfyui"], CATALOGO["comfyui"]["origen"], set())
        self.assertEqual((v["version"], v["commit"], v["sha256"], v["publicada"]),
                         ("v0.46.0", COMMIT, None, "2026-12-02T00:00:00Z"))
        self.m.limpiar_cache_canal()
        with self._con(self._tags("v0.47.0-rc1")), self.assertRaises(self.m.SinMotor):
            self.m._ultima_etiqueta(CATALOGO["comfyui"], CATALOGO["comfyui"]["origen"], set())
        self.m.limpiar_cache_canal()
        with self._con(self._tags("v0.46.0", releases=[{"tag_name": "v0.46.0", "prerelease": True}])), \
                self.assertRaises(self.m.SinMotor):
            self.m._ultima_etiqueta(CATALOGO["comfyui"], CATALOGO["comfyui"]["origen"], set())
        self.m.limpiar_cache_canal()
        with self._con(r), self.assertRaises(self.m.SinMotor):       # anotada como mala
            self.m._ultima_etiqueta(CATALOGO["comfyui"], CATALOGO["comfyui"]["origen"], {"v0.46.0"})

    def test_el_canal_ve_etiquetas_sin_release_y_salta_las_vetadas(self):
        """`releases/latest` solo ve la última publicada; v0.47.1–v0.47.3 existen como etiquetas sin release."""
        r = self._tags("v0.47.0", "v0.47.1", "v0.47.2", "v0.47.3",
                       releases=[{"tag_name": "v0.47.0", "published_at": "2026-12-02T00:00:00Z"}])
        with self._con(r):
            v = self.m._ultima_etiqueta(CATALOGO["comfyui"], CATALOGO["comfyui"]["origen"], set())
        self.assertEqual((v["version"], v["commit"], v["publicada"], v["notas"]), ("v0.47.3", COMMIT, None, None))
        for veto, esperada in (({"v0.47.3"}, "v0.47.2"), ({"v0.47.2", "v0.47.3"}, "v0.47.1")):
            self.m.limpiar_cache_canal()
            with self._con(r):
                v = self.m._ultima_etiqueta(CATALOGO["comfyui"], CATALOGO["comfyui"]["origen"], veto)
            self.assertEqual(v["version"], esperada)
        self.m.limpiar_cache_canal()
        with self._con(r), self.assertRaises(self.m.SinMotor):
            self.m._ultima_etiqueta(CATALOGO["comfyui"], CATALOGO["comfyui"]["origen"],
                                    {"v0.47.0", "v0.47.1", "v0.47.2", "v0.47.3"})

    def test_una_etiqueta_movida_falla_cerrado(self):
        """El commit que lista la etiqueta debe coincidir con el de `/commits/<etiqueta>`; si no, se movió."""
        r = self._tags("v0.47.3")
        r["https://api.github.com/repos/Comfy-Org/ComfyUI/tags?per_page=100"][0]["commit"]["sha"] = "b" * 40
        with self._con(r), self.assertRaises(self.m.SinMotor):
            self.m._ultima_etiqueta(CATALOGO["comfyui"], CATALOGO["comfyui"]["origen"], set())

    def test_rueda_de_pypi_con_sha256_y_solo_de_su_almacen(self):
        def pypi(archivos, version="0.24.0"):
            return {"https://pypi.org/pypi/mflux/json": {"info": {"version": version}, "releases": {version: archivos}}}
        buena = {"filename": "mflux-0.24.0-py3-none-any.whl", "packagetype": "bdist_wheel", "size": 9,
                 "digests": {"sha256": SHA}, "url": "https://files.pythonhosted.org/packages/x/mflux-0.24.0-py3-none-any.whl"}
        with self._con(pypi([buena])):
            v = self.m._ultima_pypi(CATALOGO["mflux"], CATALOGO["mflux"]["origen"], set())
        self.assertEqual((v["version"], v["sha256"], v["asset"]), ("0.24.0", SHA, buena["filename"]))
        for archivos, version in (([{**buena, "yanked": True}], "0.24.0"), ([{**buena, "url": "https://evil.example/x.whl"}], "0.24.0"),
                                  ([{**buena, "filename": "otro-0.24.0-py3-none-any.whl"}], "0.24.0"),
                                  ([{**buena, "packagetype": "sdist"}], "0.24.0"), ([buena], "0.25.0rc1")):
            with self._con(pypi(archivos, version)), self.assertRaises(self.m.SinMotor):
                self.m._ultima_pypi(CATALOGO["mflux"], CATALOGO["mflux"]["origen"], set())


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestVetos(unittest.TestCase):
    """Un veto dice por qué y con qué backend se puso; el entorno no condena una versión y la reprueba la
    desveta. Todo en el sandbox de la prueba, sin red ni instalaciones reales."""

    def setUp(self):
        from gestor_modelos import motores, rutas, util
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.m, self.util = motores, util
        util.guardar_json(motores.MALOS, {})
        util.guardar_json(motores.INSTALADOS, {})
        shutil.rmtree(motores.carpeta("comfyui"), ignore_errors=True)

    def _info(self):
        return {"version": "v0.47.0", "asset": "ComfyUI-v0.47.0",
                "url": "https://github.com/Comfy-Org/ComfyUI/tree/v0.47.0",
                "commit": COMMIT, "sha256": None, "tam": 0}

    def _doblar_instalacion(self):
        def entorno(m, info, etapa, al_progreso=None):
            destino = os.path.join(etapa, m["binario"])
            os.makedirs(os.path.dirname(destino), exist_ok=True)
            with open(destino, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\nexit 0\n")
            os.chmod(destino, 0o755)
            return {}
        for nombre, valor in (("_instalar_entorno", entorno), ("_ayuda", lambda *a, **k: None),
                              ("_versiones_en_uso", lambda base: set())):
            p = parches_motores.parchear(self.m, nombre, valor)
            p.start()
            self.addCleanup(p.stop)

    def _sembrar_version(self, version: str = "v0.47.3") -> str:
        base = self.m.carpeta("comfyui")
        ejecutable = os.path.join(base, version, ".venv", "bin", "python")
        os.makedirs(os.path.dirname(ejecutable), exist_ok=True)
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)
        if os.path.lexists(os.path.join(base, "actual")):
            os.unlink(os.path.join(base, "actual"))
        os.symlink(version, os.path.join(base, "actual"))
        self.util.guardar_json(self.m.INSTALADOS, {"comfyui": {"version": version, "versiones": [version]}})
        return ejecutable

    def test_la_instalada_vetada_no_se_ofrece_como_canal(self):
        """ALTA: si no queda etiqueta buena y la instalada también está vetada, el canal falla cerrado."""
        self._sembrar_version("v0.47.3")
        self.util.guardar_json(self.m.MALOS, {"comfyui": ["v0.47.3"]})
        with parches_motores.parchear(self.m, "_get_json", lambda url: {"sha": COMMIT}):
            with self.assertRaises(self.m.SinMotor):
                self.m._ultima_etiqueta(self.m.registro()["comfyui"], self.m.registro()["comfyui"]["origen"],
                                        {"v0.47.3"}, ident="comfyui")

    def test_una_version_activa_vetada_no_entrega_binario(self):
        """ALTA: `binario`/`binario_activo` fallan cerrados con la versión activa vetada."""
        self._sembrar_version("v0.47.3")
        self.util.guardar_json(self.m.MALOS, {"comfyui": ["v0.47.3"]})
        self.assertIsNone(self.m.binario("comfyui"))
        self.assertIsNone(self.m.binario_activo("comfyui"))
        self.util.guardar_json(self.m.MALOS, {})
        self.assertIsNotNone(self.m.binario("comfyui"))
        self.assertIsNotNone(self.m.binario_activo("comfyui"))

    def test_instalar_una_version_propia_vetada_exige_humo_y_rehabilita(self):
        """ALTA: no se vuelve a enlazar sin humo; si pasa, se desveta con auditoría; si falla, sigue vetada."""
        self._sembrar_version("v0.47.3")
        self.util.guardar_json(self.m.MALOS, {"comfyui": ["v0.47.3"]})
        llamadas = []
        r = self.m.instalar("comfyui", lambda b: llamadas.append(b) or ("ok", "arranca"),
                            {"version": "v0.47.3", "asset": "ComfyUI-v0.47.3", "sha256": None, "tam": 0,
                             "commit": COMMIT}, marcar_mala=True)
        self.assertEqual((r["rehabilitada"], len(llamadas)), (True, 1))
        self.assertNotIn("v0.47.3", self.m.vetos("comfyui"))
        self.util.guardar_json(self.m.MALOS, {"comfyui": ["v0.47.3"]})
        with self.assertRaises(self.m.SinMotor):
            self.m.instalar("comfyui", lambda b: ("fallo", "no arranca"),
                            {"version": "v0.47.3", "asset": "ComfyUI-v0.47.3", "sha256": None, "tam": 0,
                             "commit": COMMIT}, marcar_mala=True)
        self.assertIn("v0.47.3", self.m.vetos("comfyui"))
        self.assertEqual(self.m.version_instalada("comfyui"), "v0.47.3")

    def test_instalar_una_version_vetada_no_instalada_pasa_por_el_humo(self):
        """ALTA: una versión vetada que no está en disco se instala en staging y solo se activa si pasa el humo."""
        self.util.guardar_json(self.m.MALOS, {"comfyui": ["v0.48.0"]})
        self._doblar_instalacion()
        llamadas = []
        with parches_motores.parchear(self.m, "_get_json", lambda url: {"sha": COMMIT}):
            r = self.m.instalar("comfyui", lambda b: llamadas.append(b) or ("ok", "arranca"),
                                {"version": "v0.48.0", "asset": "ComfyUI-v0.48.0", "sha256": None, "tam": 0,
                                 "url": "https://github.com/Comfy-Org/ComfyUI/tree/v0.48.0",
                                 "commit": COMMIT}, marcar_mala=True)
        self.assertEqual((r["version"], len(llamadas)), ("v0.48.0", 1))
        self.assertNotIn("v0.48.0", self.m.vetos("comfyui"))
        self.assertTrue(os.path.isdir(os.path.join(self.m.carpeta("comfyui"), "v0.48.0")))

    def test_la_adopcion_de_una_version_vetada_se_rechaza(self):
        """ALTA: la adopción de una instalación legada tampoco puede reactivar una versión vetada."""
        entrada = {"nombre": "Ollama", "gestion": "registro", "binario": "bin/ollama",
                   "origen": {"tipo": "github-release", "repo": "ollama/ollama", "asset": ".*"}}
        base = os.path.join(os.environ["GESTOR_PRUEBA"], "adopcion")
        os.makedirs(os.path.join(base, "v1.0"), exist_ok=True)
        os.symlink("v1.0", os.path.join(base, "actual"))
        self.util.guardar_json(self.m.MALOS, {"ollama": ["v1.0"]})
        with parches_motores.parchear(self.m, "registro", lambda: {"ollama": entrada}), \
                parches_motores.parchear(self.m, "carpeta", lambda _i: base), \
                parches_motores.parchear(self.m, "_verificador_cli", lambda _i: (lambda *a: ("ok", "cli"))), \
                parches_motores.parchear(self.m, "_comprobar_legada", lambda *a: ("a" * 64, "u", "ok")), \
                parches_motores.parchear(self.m, "en_nvme", lambda _i: False):
            with self.assertRaises(self.m.SinMotor) as error:
                self.m.adoptar_legado("ollama")
        self.assertIn("vetada", str(error.exception))

    def test_un_veto_cve_no_se_rehabilita_ni_se_reprueba(self):
        """Un veto de seguridad no lo levanta el humo; solo una versión nueva."""
        self._sembrar_version("v0.47.3")
        self.util.guardar_json(self.m.MALOS, {"comfyui": [{
            "version": "v0.47.3", "motivo": "CVE de prueba", "fecha": "2026-12-08T00:00:00Z",
            "backend": self.m.huella_backend(), "causa": "cve"}]})
        for accion in (
            lambda: self.m.rehabilitar_version("comfyui", "v0.47.3", motivo="prueba"),
            lambda: self.m.reprobar_version("comfyui", "v0.47.3", lambda b: ("ok", "arranca"),
                                            info={**self._info(), "version": "v0.47.3"}),
            lambda: self.m.instalar("comfyui", lambda b: ("ok", "arranca"),
                                    {**self._info(), "version": "v0.47.3"}),
        ):
            with self.assertRaises(self.m.SinMotor) as error:
                accion()
            self.assertIn("seguridad", str(error.exception))
        self.assertEqual(self.m.vetos_vencidos("comfyui"), [])
        # Una vuelta atrás no degrada el veto CVE a uno de versión.
        self.m.retirar_version("comfyui", "v0.47.3")
        self.assertEqual(self.m.vetos("comfyui")["v0.47.3"]["causa"], "cve")

    def test_la_huella_cubre_instalador_humo_y_actualizador(self):
        """MEDIA: cambiar `instalar_motor.py`, `humo_motores.py` o el actualizador cambia la huella de reprueba."""
        base = os.path.join(os.environ["GESTOR_PRUEBA"], "huella")
        os.makedirs(base, exist_ok=True)
        uno, dos = os.path.join(base, "uno"), os.path.join(base, "dos")
        with open(uno, "w", encoding="utf-8") as f:
            f.write("a")
        with open(dos, "w", encoding="utf-8") as f:
            f.write("b")
        antes = self.m.huella_backend([uno, dos])
        with open(dos, "w", encoding="utf-8") as f:
            f.write("b2")
        despues = self.m.huella_backend([uno, dos])
        self.assertNotEqual(antes, despues)
        nombres = {os.path.basename(r) for r in self.m._componentes_backend()}
        self.assertTrue({"motores.py", "instalar_motor.py", "humo_motores.py", "modelos-control",
                         "motores-registro-actualizar"} <= nombres)
        # El instalador está repartido: cada módulo del que `motores` toma algo también cuenta.
        fachada = ast.parse(Path(self.m.__file__).read_text(encoding="utf-8"))
        modulos = {f"{n.module}.py" for n in fachada.body
                   if isinstance(n, ast.ImportFrom) and (n.module or "").startswith("motores_")}
        self.assertGreater(len(modulos), 1)
        self.assertLessEqual(modulos, nombres)
        for ruta in self.m._componentes_backend():
            self.assertTrue(os.path.isfile(ruta), ruta)

    def test_la_rama_sin_humo_del_actualizador_persiste_la_propuesta(self):
        """El camino horario usa la misma puerta del instalador y conserva la propuesta sin
        humo."""
        import importlib.machinery
        import importlib.util
        from gestor_modelos import motores_reconciliar as rec

        backend = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        cargador = importlib.machinery.SourceFileLoader(
            "u7_registro_actualizar_prueba", os.path.join(backend, "bin", "motores-registro-actualizar"))
        spec = importlib.util.spec_from_loader(cargador.name, cargador)
        mod = importlib.util.module_from_spec(spec)
        cargador.exec_module(mod)
        fila = {"id": "sushi", "deseado": True, "estado": "ausente", "reparable": True,
                "instalada": None, "raiz": os.path.join(os.environ["GESTOR_PRUEBA"], "sushi")}
        estado_previo = self.util.leer_json(self.m.rutas.estado("estado.json"), {})
        estado_previo.pop("sushi", None)
        self.util.guardar_json(self.m.rutas.estado("estado.json"), estado_previo)
        res_base = {"version_contrato": 1, "motores": [fila], "resumen": {"deseados": 1}}
        ctx = {"base": {"version_contrato": 1}, "res": res_base, "ident": "sushi",
               "fila": fila, "sondear": lambda _r: "FALTA", "ahora": None}

        def objetivo(datos, **_):
            return {**ctx, "datos": datos}, None

        with mock.patch.object(rec, "_objetivo", side_effect=objetivo), \
                mock.patch.object(rec, "_guardas_ocupado", return_value=(True, "")), \
                mock.patch.object(rec, "guardas_instalacion", return_value=(True, "")), \
                mock.patch.object(rec, "autorizado_para_instalar", return_value=(True, None)), \
                mock.patch.object(rec, "puede_anadirse", return_value=(True, None)), \
                mock.patch.object(rec, "_humo_de", return_value=None), \
                parches_motores.parchear(mod.motores, "ultima_version", return_value={"version": "v1", "url": "u"}):
            resultado = rec.aplicar({}, candado_fn=lambda: rec.YA_EN_LA_PASADA, ocupado=lambda _i: False,
                                    espacio=lambda _r: 10**12, fuente=lambda _i: {"version": "v1", "url": "u"},
                                    _automatico=True)
        self.assertEqual(resultado["estado"], "aplazado")
        estado = self.util.leer_json(self.m.rutas.estado("estado.json"), {})
        self.assertEqual((estado["sushi"]["ausente_propuesta"], estado["sushi"]["ausente_motivo"]),
                         ("v1", rec.MOTIVO_SIN_HUMO))

    def test_la_propuesta_ausente_sin_humo_queda_registrada(self):
        self.m.anotar_propuesta_ausente("sd-cpp", "v9.9.9", "falta un modelo de prueba")
        estado = self.util.leer_json(self.m.rutas.estado("estado.json"), {})
        self.assertEqual((estado["sd-cpp"]["ausente_propuesta"], estado["sd-cpp"]["ausente_motivo"]),
                         ("v9.9.9", "falta un modelo de prueba"))

    def test_el_veto_guarda_causa_y_migra_el_formato_antiguo(self):
        self.util.guardar_json(self.m.MALOS, {"comfyui": ["v0.46.0"]})     # formato anterior: lista de cadenas
        self.assertEqual(self.m.vetos("comfyui")["v0.46.0"]["causa"], "desconocida")
        self.m._anotar_malo("comfyui", "v0.47.0", "la prueba de humo no pasó")
        meta = self.m.vetos("comfyui")["v0.47.0"]
        self.assertEqual((meta["causa"], meta["backend"]), ("version", self.m.huella_backend()))
        self.assertRegex(meta["fecha"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")

    def test_un_fallo_del_entorno_no_veta_la_version(self):
        self.m._anotar_malo("comfyui", "v0.47.0", "no hay red", causa="entorno")
        self.assertEqual(self.m.vetos("comfyui"), {})
        self.m._anotar_malo("comfyui", "v0.47.0", "la prueba de humo no pasó")
        self.m._anotar_malo("comfyui", "v0.47.0", "el volumen no responde", causa="entorno")
        self.assertEqual(self.m.vetos("comfyui"), {})                      # un veto del entorno se rehabilita
        with parches_motores.parchear(self.m, "en_nvme", lambda i: True), \
                parches_motores.parchear(self.m, "nvme_montado", lambda: False):
            with self.assertRaises(self.m.SinMotor):
                self.m.instalar("comfyui", lambda b: ("ok", ""), self._info())
        self.assertEqual(self.m.vetos("comfyui"), {})                      # guarda antes de escribir: no anota

    def test_la_reprueba_que_pasa_desveta_y_audita(self):
        self.m._anotar_malo("comfyui", "v0.47.0", "la prueba de humo no pasó")
        self._doblar_instalacion()
        r = self.m.reprobar_version("comfyui", "v0.47.0", lambda b: ("ok", "arranca"), info=self._info())
        self.assertEqual((r["version"], r["rehabilitada"]), ("v0.47.0", True))
        self.assertEqual(self.m.version_instalada("comfyui"), "v0.47.0")
        self.assertNotIn("v0.47.0", self.m.vetos("comfyui"))
        auditoria = self.util.leer_json(self.m.rutas.estado("estado.json"), {})
        self.assertTrue(any(h["version"] == "v0.47.0" for h in auditoria["comfyui"]["rehabilitaciones"]))

    def test_la_reprueba_retira_el_veto_aunque_solo_cambie_la_v(self):
        """Si el veto quedaba puesto, la pasada siguiente volvía a la versión anterior."""
        self.m._anotar_malo("comfyui", "v0.47.0", "la prueba de humo no pasó")
        self._doblar_instalacion()
        info = {**self._info(), "version": "0.47.0"}
        r = self.m.reprobar_version("comfyui", "v0.47.0", lambda b: ("ok", "arranca"), info=info)
        self.assertEqual((r["version"], r["rehabilitada"]), ("0.47.0", True))
        self.assertEqual(self.m.vetos("comfyui"), {})

    def test_un_veto_vence_por_fecha_o_por_backend(self):
        self.m._anotar_malo("comfyui", "v0.47.0", "la prueba de humo no pasó")
        self.assertEqual(self.m.vetos_vencidos("comfyui"), [])             # recién puesto: no toca
        d = self.util.leer_json(self.m.MALOS, {})
        d["comfyui"][0]["fecha"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 8 * 86400))
        self.util.guardar_json(self.m.MALOS, d)
        self.assertEqual(len(self.m.vetos_vencidos("comfyui")), 1)
        d["comfyui"][0]["fecha"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        d["comfyui"][0]["backend"] = "otro-backend"
        self.util.guardar_json(self.m.MALOS, d)
        self.assertEqual(self.m.vetos_vencidos("comfyui")[0]["motivo_reprueba"], "cambió la versión del servicio local")

    def test_la_reprueba_de_un_commit_fijado_resuelve_su_commit(self):
        """La reprueba de un veto de un commit resuelve el commit corto y lo confirma contra GitHub."""
        commit = "7fe6b7665f8bf035998f401f8cb779fbe53f2751"
        with parches_motores.parchear(self.m, "_get_json", lambda url: {"sha": commit}):
            info = self.m.version_exacta("trellis-silicon", "c-7fe6b76")
        self.assertEqual((info["version"], info["commit"], info["tipo"]), ("c-7fe6b76", commit, "github-commit"))

    def test_el_pin_vetado_ofrece_la_release_anterior(self):
        """Una versión fijada vetada (oMLX) deja el canal en la última release buena, no en SinMotor."""
        self.util.guardar_json(self.m.MALOS, {"omlx": ["0.8.5"]})
        self.util.guardar_json(self.m.INSTALADOS, {"omlx": {
            "version": "0.8.5", "sha256": "a" * 64, "verificada": "0.8.5",
            "verificada_anterior": "0.8.4", "versiones": ["0.8.4", "0.8.5"]}})

        def release(v):
            rueda = f"omlx-{v}-cp312-cp312-macosx_15_0_universal2.whl"
            return {"tag_name": f"v{v}", "assets": [{
                "name": rueda, "size": 9, "digest": "sha256:" + "a" * 64,
                "browser_download_url": f"https://github.com/jundot/omlx/releases/download/v{v}/{rueda}"}]}

        with parches_motores.parchear(self.m, "_get_json", lambda url: [release("0.8.5"), release("0.8.4")]):
            info = self.m.ultima_version("omlx")
        self.assertEqual((info["version"], info["canal"]), ("0.8.4", self.m.CANAL_VERIFICADA))
        self.assertIn("vetada", info["motivo"])

    def test_el_pin_vetado_de_una_rueda_solo_vuelve_a_la_anterior_verificada(self):
        """En PyPI con pin, la vuelta a una rueda anterior exige la integridad ya verificada."""
        origen = {"tipo": "pypi", "paquete": "rapid-mlx", "version_fijada": "1.1.5", "sha256_rueda": "f" * 64}
        m = {"nombre": "Rapid-MLX"}
        archivo = {"filename": "rapid_mlx-1.1.4-py3-none-any.whl", "packagetype": "bdist_wheel", "size": 9,
                   "digests": {"sha256": SHA},
                   "url": "https://files.pythonhosted.org/packages/x/rapid_mlx-1.1.4-py3-none-any.whl"}
        datos = {"info": {"version": "1.1.4"}, "urls": [archivo]}
        self.util.guardar_json(self.m.INSTALADOS, {"rapid-mlx": {
            "version": "1.1.4", "sha256": SHA, "versiones": ["1.1.4"]}})
        with parches_motores.parchear(self.m, "_get_json", lambda url: datos):
            info = self.m._ultima_pypi(m, origen, {"1.1.5"}, ident="rapid-mlx")
        self.assertEqual((info["version"], info["canal"], info["sha256"]), ("1.1.4", "anterior", SHA))
        self.util.guardar_json(self.m.INSTALADOS, {"rapid-mlx": {"version": "1.1.4", "versiones": ["1.1.4"]}})
        with parches_motores.parchear(self.m, "_get_json", lambda url: datos):
            with self.assertRaises(self.m.SinMotor):
                self.m._ultima_pypi(m, origen, {"1.1.5"}, ident="rapid-mlx")

    def test_un_suelo_verificado_o_un_pin_de_release_vetados_no_se_ofrecen(self):
        """Ni el suelo `ultima_verificada` de PyPI ni un pin `fijada` de release se ofrecen vetados; sin una
        anterior buena instalada, no hay candidato."""
        m = {"nombre": "Motor de prueba"}
        rueda = {"tipo": "pypi", "paquete": "rapid-mlx", "canal": self.m.CANAL_VERIFICADA,
                 "ultima_verificada": "1.1.5"}
        with parches_motores.parchear(self.m, "_get_json", lambda url: {"releases": {"1.1.5": []}}):
            with self.assertRaises(self.m.SinMotor) as c:
                self.m._ultima_pypi(m, rueda, {"1.1.5"}, ident="rapid-mlx")
        self.assertIn("anotada como mala", str(c.exception))
        release = {"tipo": "github-release", "repo": "jundot/omlx", "canal": self.m.CANAL_FIJADA,
                   "version_fijada": "0.8.5"}
        with parches_motores.parchear(self.m, "_get_json", side_effect=AssertionError("no se consulta la vetada")):
            with self.assertRaises(self.m.SinMotor):
                self.m._ultima_fijada("omlx", m, release, re.compile(".*"), {"0.8.5"}, False)

    def test_un_motor_ausente_que_el_usuario_tenia_se_propone(self):
        self.util.guardar_json(self.m.INSTALADOS, {"comfyui": {"version": "v0.46.0", "versiones": ["v0.46.0"]}})
        res = {a["id"]: a for a in self.m.ausentes_necesarios(
            fuente=lambda _i: {"version": "v0.47.3", "commit": COMMIT})}
        self.assertIn("comfyui", res)
        self.assertEqual((res["comfyui"]["accion"], res["comfyui"]["propuesta"]["version"]),
                         ("instalar", "v0.47.3"))
        self.assertNotIn("mflux", res)                                     # ni recordado ni requerido: no se propone
        reg = self.m.registro()
        self.assertIn("mflux", {a["id"] for a in self.m.ausentes_necesarios(
            catalogo={**reg, "mflux": {**reg["mflux"], "requerido": True}}, instalados={})})


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestB9(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import instalar_motor, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.im = instalar_motor
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        nvme = os.path.join(os.environ["GESTOR_PRUEBA"], "nvme")
        os.makedirs(os.path.join(nvme, "runtimes"), exist_ok=True)
        self.rutas = type("R", (), {"RUNTIMES": os.path.join(os.environ["GESTOR_PRUEBA"], "runtimes"),
                                    "NVME": nvme,
                                    "RUNTIMES_DEDICADOS": os.path.join(nvme, "runtimes")})()
        run_real, popen_real = subprocess.run, subprocess.Popen

        def es_openssl(argv):
            return isinstance(argv, (list, tuple)) and bool(argv) and Path(str(argv[0])).name == "openssl"

        def run_aislado(argv, *args, **kwargs):
            if es_openssl(argv):
                return run_real(argv, *args, **kwargs)
            raise AssertionError("sin red/procesos reales: subprocess.run")

        def popen_aislado(argv, *args, **kwargs):
            if es_openssl(argv):
                return popen_real(argv, *args, **kwargs)
            raise AssertionError("sin red/procesos reales: subprocess.Popen")

        p = mock.patch("urllib.request.urlopen", side_effect=AssertionError("sin red: urllib.request.urlopen"))
        p.start()
        self.addCleanup(p.stop)
        for objetivo, reemplazo in (("subprocess.run", run_aislado), ("subprocess.Popen", popen_aislado)):
            p = mock.patch(objetivo, new=reemplazo)
            p.start()
            self.addCleanup(p.stop)

    def prop(self, ident, version):
        return self.im.propuesta(ident, catalogo=CATALOGO, fuente=lambda _i: dict(version), rutas_mod=self.rutas)

    def test_limite_de_consultas_es_pasajero(self):
        """Un 403/429 del origen (límite de la API de GitHub sin autenticar) no es «sin release»: se dice para
        reintentar (haru-mlx)."""
        import io
        import urllib.error

        def limitado(_i):
            raise urllib.error.HTTPError("https://api.github.com/x", 403, "rate limit exceeded", {}, io.BytesIO(b""))

        def sin_red(_i):
            raise urllib.error.URLError("sin conexión")

        def sin_release(_i):
            raise RuntimeError("no hay release")
        for fuente, codigo in ((limitado, "red_temporal"), (sin_red, "red_temporal"), (sin_release, "origen")):
            p = self.im.propuesta("comfyui", catalogo=CATALOGO, fuente=fuente, rutas_mod=self.rutas)
            self.assertEqual((p["estado"], p["error"]["codigo"]), ("error", codigo))

    def test_propuesta_de_etiqueta_y_de_rueda(self):
        p = self.prop("comfyui", ETIQUETA)
        self.assertEqual((p["estado"], p["commit_esperado"], p["sha256_esperado"]), ("preparado", COMMIT, None))
        self.assertEqual(p["red"]["proveedores"], ["github", "pypi"])
        self.assertIn("--require-hashes", p["dependencias"]["politica"])
        p = self.prop("mflux", RUEDA)
        self.assertEqual((p["estado"], p["sha256_esperado"], p["red"]["proveedores"]), ("preparado", SHA, ["pypi"]))

    def test_propuesta_con_version_elegida(self):
        """La propuesta acepta una etiqueta concreta (la que se quiere reprobar o fijar), no solo la del canal."""
        p = self.im.propuesta("comfyui", version="v0.47.1", catalogo=CATALOGO, rutas_mod=self.rutas,
                              fuente=lambda _i, v: {**ETIQUETA, "version": v})
        self.assertEqual((p["estado"], p["version"], p["commit_esperado"]), ("preparado", "v0.47.1", COMMIT))
        self.assertEqual(p["error"], None)
        for mala in ("../x", "v1/2", "v1 2"):
            r = self.im.propuesta("comfyui", version=mala, catalogo=CATALOGO, rutas_mod=self.rutas,
                                  fuente=lambda _i, v: ETIQUETA)
            self.assertEqual(r["error"]["codigo"], "version", mala)
        p = self.im.propuesta("mflux", version="0.24.0", catalogo=CATALOGO, rutas_mod=self.rutas,
                              fuente=lambda _i, v: {**RUEDA, "version": v})
        self.assertEqual((p["estado"], p["version"]), ("preparado", "0.24.0"))   # también las ruedas de PyPI

    def test_la_version_elegida_se_conserva_al_revalidar(self):
        """MEDIA: confirmar la propuesta de una etiqueta concreta revalida ESA etiqueta, no la última del canal."""
        def fuente(_i, v):
            return {**ETIQUETA, "version": v}
        p = self.im.propuesta("comfyui", version="v0.47.1", catalogo=CATALOGO, rutas_mod=self.rutas, fuente=fuente)
        self.assertEqual((p["estado"], p["version"], p["vetada"]), ("preparado", "v0.47.1", False))
        datos = {**p, "motor": "comfyui"}
        oficial, error = self.im._revalidar(datos, fuente=fuente, catalogo=CATALOGO, rutas_mod=self.rutas)
        self.assertIsNone(error)
        self.assertEqual(oficial["version"], "v0.47.1")
        from gestor_modelos import motores, util
        util.guardar_json(motores.MALOS, {"comfyui": ["v0.47.1"]})
        _, error = self.im._revalidar(datos, fuente=fuente, catalogo=CATALOGO, rutas_mod=self.rutas)
        self.assertEqual(error[0], "vetada")                       # el veto apareció después: hay que explicarlo
        veto = {"veto": {"causa": "desconocida"}, "usar_igualmente": True}
        _, error = self.im._revalidar({**datos, **veto}, fuente=fuente, catalogo=CATALOGO, rutas_mod=self.rutas)
        self.assertIsNone(error)

    def test_el_cli_acepta_la_version_opcional(self):
        from gestor_modelos import app_api
        vistos = []
        with mock.patch.object(self.im, "propuesta",
                               lambda ident, version=None, **kw: vistos.append((ident, version)) or {"estado": "preparado"}):
            salida = app_api.despachar(["motor-instalar", "comfyui", "v0.47.1", "--json"])
        self.assertEqual(vistos, [("comfyui", "v0.47.1")])
        self.assertEqual(salida["estado"], "preparado")

    def test_rechazos(self):
        self.assertEqual(self.prop("comfyui", {**ETIQUETA, "commit": "corto"})["error"]["codigo"], "hash")
        self.assertEqual(self.prop("mflux", {**RUEDA, "sha256": None})["error"]["codigo"], "hash")
        for url in ("https://evil.example/packages/mflux-0.24.0-py3-none-any.whl",
                    "https://files.pythonhosted.org/packages/x/otro-0.24.0-py3-none-any.whl",
                    "https://files.pythonhosted.org/packages/x/mflux-0.24.0-py3-none-any.whl?x=1"):
            self.assertEqual(self.prop("mflux", {**RUEDA, "url": url})["error"]["codigo"], "origen", url)
        self.assertEqual(self.prop("comfyui", {**ETIQUETA, "url": "https://github.com/otro/ComfyUI/releases/tag/v1"})
                         ["error"]["codigo"], "origen")

    def test_acestep_con_el_lock_del_repo_en_la_huella(self):
        """La propuesta ata el lock del repo y su política; la revalidación lo exige igual."""
        p = self.prop("acestep", ETIQUETA_ACESTEP)
        self.assertEqual((p["estado"], p["commit_esperado"], p["sha256_esperado"]), ("preparado", COMMIT, None))
        self.assertEqual((p["dependencias"]["politica"], p["dependencias"]["lock"]), (self.im.POLITICA_LOCK, "uv.lock"))
        self.assertNotEqual(self.im.huella(p),
                            self.im.huella({**p, "dependencias": {**p["dependencias"], "lock": "otro.lock"}}))
        oficial, error = self.im._revalidar(p, fuente=lambda _i: dict(ETIQUETA_ACESTEP), catalogo=CATALOGO,
                                            rutas_mod=self.rutas)
        self.assertIsNone(error)
        self.assertEqual((oficial["commit"], oficial["corte"]), (COMMIT, p["dependencias"]["corte"]))
        _, error = self.im._revalidar({**p, "dependencias": {**p["dependencias"], "politica": self.im.POLITICA_DEPENDENCIAS}},
                                      fuente=lambda _i: dict(ETIQUETA_ACESTEP), catalogo=CATALOGO, rutas_mod=self.rutas)
        self.assertEqual(error, ("origen", "la propuesta no fija las dependencias"))

    def test_lock_no_valido_se_rechaza(self):
        catalogo = {**CATALOGO, "acestep": {**CATALOGO["acestep"],
                     "origen": {**CATALOGO["acestep"]["origen"], "lock": "../uv.lock"}}}
        p = self.im.propuesta("acestep", catalogo=catalogo, fuente=lambda _i: dict(ETIQUETA_ACESTEP),
                              rutas_mod=self.rutas)
        self.assertEqual((p["estado"], p["error"]["codigo"]), ("error", "origen"))
        catalogo["acestep"]["origen"]["lock"] = "uv.lock"
        catalogo["acestep"]["origen"]["requisitos_lista"] = ["torch==2.10.0"]
        p = self.im.propuesta("acestep", catalogo=catalogo, fuente=lambda _i: dict(ETIQUETA_ACESTEP),
                              rutas_mod=self.rutas)
        self.assertEqual((p["estado"], p["error"]["codigo"]), ("error", "origen"))

    def test_la_huella_ata_commit_y_corte(self):
        p = self.prop("comfyui", ETIQUETA)
        h = self.im.huella(p)
        self.assertNotEqual(h, self.im.huella({**p, "commit_esperado": "b" * 40}))
        self.assertNotEqual(h, self.im.huella({**p, "dependencias": {**p["dependencias"], "corte": "2030-01-01T00:00:00Z"}}))
        # La de un motor de siempre (sin commit ni dependencias) no cambia de forma.
        base = {"motor": "sd-cpp", "version": "v", "sha256_esperado": SHA, "origen_oficial": "u", "artefacto": "a",
                "url_artefacto": "u", "bytes_artefacto": 1, "destino": {"ruta": "/r"}}
        self.assertEqual(self.im.huella(base), self.im.huella({**base, "commit_esperado": None, "dependencias": None}))

    def test_revalidar_detecta_commit_movido_y_pasa_el_corte(self):
        p = self.prop("comfyui", ETIQUETA)
        oficial, error = self.im._revalidar(p, fuente=lambda _i: dict(ETIQUETA), catalogo=CATALOGO, rutas_mod=self.rutas)
        self.assertIsNone(error)
        self.assertEqual((oficial["commit"], oficial["corte"], oficial["sha256"]), (COMMIT, p["dependencias"]["corte"], None))
        _, error = self.im._revalidar(p, fuente=lambda _i: {**ETIQUETA, "commit": "c" * 40}, catalogo=CATALOGO,
                                      rutas_mod=self.rutas)
        self.assertEqual(error[0], "origen")

    def test_un_aplazamiento_no_se_presenta_como_prueba_fallida(self):
        """`motores.instalar` lanza Aplazada con «… prueba aplazada (…)»: por subcadenas salía «prueba» y el script de
        espera abandonaba la instalación en cuanto OMP usaba Inkling (revisión)."""
        from gestor_modelos import motores

        class Procesos:
            def inicio(self, pid):
                return 777

        def instalador(ident, probar, version=None, al_progreso=None):
            al_progreso("descargando mflux 0.24.0")
            raise motores.Aplazada("MFLUX 0.24.0: prueba aplazada (hay modelos respondiendo: Inkling 2 Mini)")
        p = self.prop("mflux", RUEDA)
        datos = {**p, "confirmacion": {**p["confirmacion"], "confirmado": True}}
        datos["confirmacion"] = _firma_clave.confirmacion(
            firmas, self.clave, "motor.instalar", self.im.huella(datos)
        )
        sal = self.im.iniciar(datos, instalador=instalador, turno=lambda *a: ("ok", ""), procesos=Procesos(), pid=4242,
                              version_actual=lambda: None, fuente=lambda _i: dict(RUEDA), catalogo=CATALOGO,
                              rutas_mod=self.rutas, motores_mod=motores)
        self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("fallido", "aplazada"))
        self.assertIn("se aplazó", sal["error"]["mensaje"])

    def test_turno_de_un_motor_de_generacion_es_su_prueba_de_humo(self):
        from gestor_modelos import humo_motores, motores
        with parches_motores.parchear(motores, "registro", lambda: CATALOGO), \
                mock.patch.object(humo_motores, "probar", lambda i, b: ("ok", f"humo {i}")):
            self.assertEqual(self.im._turno_real("comfyui", "/x/.venv/bin/python"), ("ok", "humo comfyui"))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEntorno(unittest.TestCase):
    """`_instalar_entorno` sin red: las órdenes son dobles que escriben lo que escribirían git y uv."""

    def setUp(self):
        from gestor_modelos import motores
        self.m = motores
        self.etapa = tempfile.mkdtemp(prefix="etapa-", dir=os.environ["GESTOR_PRUEBA"])

    def correr(self, commit=COMMIT, lock="mflux==0.24.0 \\\n    --hash=sha256:" + SHA + "\n"):
        ordenes = []

        def doble(orden, cwd=None, timeout=0):
            ordenes.append(orden)
            if orden[:2] == ["git", "-c"] and "clone" in orden:
                os.makedirs(orden[-1])
                open(os.path.join(orden[-1], "requirements.txt"), "w").write("torch\n")
            if orden[-2:] == ["rev-parse", "HEAD"]:
                return commit + "\n"
            if "compile" in orden:
                open(orden[orden.index("-o") + 1], "w").write(lock)
            return ""
        return ordenes, doble

    def test_etiqueta_con_commit_distinto_no_se_instala(self):
        ordenes, doble = self.correr(commit="d" * 40)
        # `_uv` dobles: sin ellos, la prueba depende de que la máquina no tenga uv (el error de entorno
        # tapa la comprobación de commit que se quiere probar).
        with parches_motores.parchear(self.m, "_correr", doble), \
                parches_motores.parchear(self.m, "_uv", lambda: _UV_FALSO), \
                self.assertRaises(self.m.SinMotor) as capturado:
            self.m._instalar_entorno({**CATALOGO["comfyui"], "origen": {**CATALOGO["comfyui"]["origen"],
                                      "carpeta": "ComfyUI"}}, {**ETIQUETA, "corte": "2026-11-24T21:00:00Z"}, self.etapa)
        self.assertIn("no es el de la etiqueta", str(capturado.exception))
        self.assertFalse([o for o in ordenes if "install" in o])

    def test_etiqueta_buena_instala_con_hashes_y_corte(self):
        ordenes, doble = self.correr(lock="torch==2.13.0 \\\n    --hash=sha256:" + "7" * 64 + "\n")
        with parches_motores.parchear(self.m, "_correr", doble), \
                parches_motores.parchear(self.m, "_uv", lambda: _UV_FALSO):
            r = self.m._instalar_entorno({**CATALOGO["comfyui"], "origen": {**CATALOGO["comfyui"]["origen"],
                                          "carpeta": "ComfyUI"}}, {**ETIQUETA, "corte": "2026-11-24T21:00:00Z"}, self.etapa)
        compilar = next(o for o in ordenes if "compile" in o)
        instalar = next(o for o in ordenes if "install" in o)
        self.assertIn("2026-11-24T21:00:00Z", compilar)
        self.assertTrue({"--generate-hashes", "--only-binary"} <= set(compilar))
        self.assertTrue({"--require-hashes", "--only-binary"} <= set(instalar))
        venv = next(o for o in ordenes if "venv" in o)
        self.assertIn("--relocatable", venv)
        # Sin contar con el Python del Mac: lo pide `UV_PYTHON_PREFERENCE`, y uv rechaza las dos formas a la vez.
        self.assertEqual(venv[-3:-1], ["--python", "3.12"])
        self.assertNotIn("--managed-python", venv)
        self.assertEqual(self.m.entorno_instalacion()["UV_PYTHON_PREFERENCE"], "only-managed")
        self.assertEqual((r["commit"], r["paquetes"]), (COMMIT, 1))

    def test_lock_del_repo_se_exporta_con_frozen_y_se_instala_con_hashes(self):
        ordenes = []

        def doble(orden, cwd=None, timeout=0):
            ordenes.append(orden)
            if orden[:2] == ["git", "-c"] and "clone" in orden:
                os.makedirs(orden[-1])
                open(os.path.join(orden[-1], "uv.lock"), "w").write("version = 1\n")
            if orden[-2:] == ["rev-parse", "HEAD"]:
                return COMMIT + "\n"
            if "export" in orden:
                open(orden[orden.index("-o") + 1], "w").write(
                    "torch==2.10.0 \\\n    --hash=sha256:" + "7" * 64 + "\n")
            return ""
        with parches_motores.parchear(self.m, "_correr", doble), \
                parches_motores.parchear(self.m, "_uv", lambda: _UV_FALSO):
            r = self.m._instalar_entorno(CATALOGO["acestep"],
                                         {**ETIQUETA_ACESTEP, "corte": "2026-11-24T21:00:00Z"}, self.etapa)
        export = next(o for o in ordenes if "export" in o)
        instalar = next(o for o in ordenes if "install" in o)
        self.assertTrue({"--frozen", "--no-emit-project", "--no-emit-local"} <= set(export))
        self.assertNotIn("--extra", export)  # Motores sin extras conservan el export normal.
        self.assertTrue({"--require-hashes", "--only-binary"} <= set(instalar))
        self.assertFalse([o for o in ordenes if "compile" in o])
        self.assertEqual((r["commit"], r["paquetes"]), (COMMIT, 1))

    def test_lo_que_tiene_aviso_en_el_lock_del_repo_se_mueve_solo_si_se_puede(self):
        from gestor_modelos import avisos_seguridad
        for falla in (False, True):
            etapa = tempfile.mkdtemp(prefix="etapa-", dir=os.environ["GESTOR_PRUEBA"])
            ordenes, doble = self.correr()

            def correr(orden, cwd=None, timeout=0, falla=falla, doble=doble):
                salida = doble(orden, cwd, timeout)
                if "clone" in orden:
                    open(os.path.join(orden[-1], "uv.lock"), "w").write("version = 1\n")
                if "export" in orden:
                    if falla and "--upgrade-package" in orden:
                        raise self.m.SinMotor("no hay solución")
                    version = "3.14.5" if "--upgrade-package" in orden else "3.13.3"
                    open(orden[orden.index("-o") + 1], "w").write(f"aiohttp=={version} \\\n    --hash=sha256:{'7' * 64}\n")
                return salida
            with self.subTest(falla=falla), parches_motores.parchear(self.m, "_correr", correr), \
                    parches_motores.parchear(self.m, "_uv", lambda: _UV_FALSO), \
                    mock.patch.object(avisos_seguridad, "avisos_lock", lambda _t: ["aiohttp==3.13.3: GHSA-1", "brotli==1: GHSA-2"]):
                self.m._instalar_entorno(CATALOGO["acestep"], {**ETIQUETA_ACESTEP, "corte": "2026-11-24T21:00:00Z"}, etapa)
            exportadas = [o[2:o.index("--no-dev")] for o in ordenes if "export" in o]
            self.assertEqual(exportadas, [["--frozen"], ["--exclude-newer", "2026-11-24T21:00:00Z", "--upgrade-package", "aiohttp", "--upgrade-package", "brotli"]]
                             + [["--frozen"]] * falla)
            lock = Path(etapa, "requisitos.lock").read_text(encoding="utf-8")
            self.assertIn("3.13.3" if falla else "3.14.5", lock)

    def test_rapid_mlx_lleva_el_pillow_corregido_que_aun_no_declara(self):
        self.assertEqual(self.m.registro()["rapid-mlx"]["origen"]["corregidos"], ["pillow>=13"])
        ordenes, doble = self.correr(lock="torch==2.13.0 \\\n    --hash=sha256:" + "7" * 64 + "\n")
        origen = {**CATALOGO["comfyui"]["origen"], "carpeta": "ComfyUI", "corregidos": ["pillow>=13"]}
        with parches_motores.parchear(self.m, "_correr", doble), parches_motores.parchear(self.m, "_uv", lambda: _UV_FALSO):
            self.m._instalar_entorno({**CATALOGO["comfyui"], "origen": origen},
                                     {**ETIQUETA, "corte": "2026-11-24T21:00:00Z"}, self.etapa)
        compilar = next(o for o in ordenes if "compile" in o)
        self.assertEqual(Path(compilar[compilar.index("--overrides") + 1]).read_text(encoding="utf-8"), "pillow>=13\n")
        self.assertIn("--no-deps", next(o for o in ordenes if "install" in o))

    def test_lock_del_repo_exporta_los_extras_de_ace_music(self):
        motor = self.m.registro()["acemusic"]
        self.assertEqual(motor["origen"].get("extras"), ["mlx"])
        ordenes = []

        def doble(orden, cwd=None, timeout=0):
            ordenes.append(orden)
            if orden[:2] == ["git", "-c"] and "clone" in orden:
                os.makedirs(orden[-1])
                open(os.path.join(orden[-1], "uv.lock"), "w").write("version = 1\n")
            if orden[-2:] == ["rev-parse", "HEAD"]:
                return COMMIT + "\n"
            if "export" in orden:
                open(orden[orden.index("-o") + 1], "w").write(
                    "mlx-lm==0.32.2 \\\n    --hash=sha256:" + "7" * 64 + "\n")
            return ""

        motor = {**motor, "origen": {**motor["origen"], "repo": "ace-step/ACE-Step-1.5",
                                     "carpeta": "ACE-Step-1.5"}}
        with parches_motores.parchear(self.m, "_correr", doble), parches_motores.parchear(self.m, "_uv", lambda: _UV_FALSO):
            self.m._instalar_entorno(motor, {**ETIQUETA_ACESTEP, "corte": "2026-11-24T21:00:00Z"}, self.etapa)
        export = next(o for o in ordenes if "export" in o)
        self.assertIn("--frozen", export)
        self.assertEqual([export[i:i + 2] for i, x in enumerate(export) if x == "--extra"], [["--extra", "mlx"]])

    def test_lock_que_la_etiqueta_no_trae_no_se_instala(self):
        ordenes, doble = self.correr()
        m = {**CATALOGO["acestep"], "origen": {**CATALOGO["acestep"]["origen"]}}
        with parches_motores.parchear(self.m, "_correr", doble), \
                parches_motores.parchear(self.m, "_uv", lambda: _UV_FALSO), \
                self.assertRaises(self.m.SinMotor) as capturado:
            self.m._instalar_entorno(m, {**ETIQUETA_ACESTEP, "corte": "2026-11-24T21:00:00Z"}, self.etapa)
        self.assertIn("la etiqueta no trae uv.lock", str(capturado.exception))
        self.assertFalse([o for o in ordenes if "install" in o])

    def test_rueda_que_el_lock_no_fija_no_se_instala(self):
        ordenes, doble = self.correr(lock="mflux==0.24.0 \\\n    --hash=sha256:" + "9" * 64 + "\n")
        with parches_motores.parchear(self.m, "_correr", doble), parches_motores.parchear(self.m, "_descargar", lambda *a: None), \
                parches_motores.parchear(self.m, "_uv", lambda: _UV_FALSO), \
                self.assertRaises(self.m.SinMotor) as capturado:
            self.m._instalar_entorno(CATALOGO["mflux"], {**RUEDA, "corte": "2026-11-24T21:00:00Z"}, self.etapa)
        self.assertIn("el lock no fija la rueda", str(capturado.exception))
        self.assertFalse([o for o in ordenes if "install" in o])

    def test_entorno_sin_credenciales_y_cachés_en_nvme(self):
        env = self.m.entorno_instalacion()
        self.assertFalse([k for k in env if "TOKEN" in k or "KEY" in k])
        # En aislada, la caché de pesos vive en el sandbox de pruebas (dentro del espacio reservado).
        espacio = rutas.NVME_PRUEBAS if rutas.aislado() else rutas.NVME
        self.assertTrue(env["HF_HUB_CACHE"].startswith(espacio), env["HF_HUB_CACHE"])
        self.assertTrue(env["TORCH_HOME"].startswith(rutas.NVME))

    def test_sin_uv_no_se_instala_y_no_se_lanza_nada(self):
        """Sin uv en el PATH ni en la casa, `motor instalar` da su error y no lanza
        ningún proceso."""
        ordenes = []
        casa = tempfile.mkdtemp(prefix="casa-sin-uv-", dir=os.environ["GESTOR_PRUEBA"])
        with mock.patch.dict(os.environ, {"PATH": casa}), \
                mock.patch.object(rutas, "H", casa), \
                parches_motores.parchear(self.m, "_correr", lambda orden, **kw: ordenes.append(orden)):
            with self.assertRaises(self.m.SinMotor) as capturado:
                self.m._instalar_entorno({**CATALOGO["comfyui"], "origen": {**CATALOGO["comfyui"]["origen"],
                                              "carpeta": "ComfyUI"}},
                                         {**ETIQUETA, "corte": "2026-11-24T21:00:00Z"}, self.etapa)
        self.assertIn("no encuentro uv", str(capturado.exception))
        self.assertEqual(ordenes, [])   # sin uv no se lanza nada: ni git ni uv


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestB2(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import app_api, descargas, motores, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.a, self.d, self.m = app_api, descargas, motores

    def plan(self, preparar):
        api = type("Api", (), {"preparar": staticmethod(preparar),
                               "evaluar": staticmethod(lambda *a, **k: {"cabe": None, "motivo": "imagen"})})()
        return self.a.planificar({"origen": "civitai", "modelo": "1"}, api=api)

    def test_lora_de_imagen_va_a_comfyui_con_su_instalacion(self):
        prep = {"origen": "civitai", "version": 2, "file_id": 3, "modalidad": "imagen", "bytes": 10,
                "tipo": "LORA", "archivo": {"name": "x.safetensors", "sizeKB": 1, "type": "Model"},
                "destino": f"{rutas.NVME}/imagen/loras/x.safetensors"}
        with parches_motores.parchear(self.m, "instalado", lambda i: False):
            s = self.plan(lambda e: dict(prep))
        self.assertEqual((s["estado"], s["motor"]["id"], s["motor"]["instalable"]), ("listo", "comfyui", True))
        self.assertIn("instalar_motor", [p["id"] for p in s["pasos"]])

    def test_sin_motor_instalable_no_disponible_y_sin_plan(self):
        prep = {"origen": "civitai", "version": 2, "file_id": 3, "modalidad": "video", "base_motor": "fasth3", "bytes": 10,
                "tipo": "LORA", "archivo": {"name": "x.safetensors", "sizeKB": 1, "type": "Model"},
                "destino": f"{rutas.NVME}/imagen/loras/x.safetensors"}
        with parches_motores.parchear(self.m, "instalado", lambda i: False):
            s = self.plan(lambda e: dict(prep))
        self.assertEqual((s["estado"], s["plan_id"], s["error"]["codigo"]), ("no_disponible", None, "sin_motor"))
        self.assertEqual((s["motor"]["modalidad"], s["motor"]["id"]), ("video", "fastvideo"))   # sin motor instalable

    def test_modalidad_sin_motor_desde_preparar(self):
        def preparar(e):
            raise self.d.SinMotorModalidad("audio_voz", "org/voz no es un modelo de chat ni de imagen (es de voz)")
        s = self.plan(preparar)
        self.assertEqual((s["estado"], s["plan_id"], s["motor"]["modalidad"], s["motor"]["id"], s["motor"]["instalable"]),
                         ("no_disponible", None, "audio_voz", "mlx-audio", True))   # Instalable por `motor instalar`
        self.assertTrue(s["red"]["usa"])
        def diffusers(e):
            raise self.d.SinMotorModalidad("imagen", "formato diffusers", sin_eleccion=True)
        self.assertIsNone(self.plan(diffusers)["motor"]["id"])


class TestCuentaCivitai(unittest.TestCase):
    """Sin cuenta vinculada, `planificar` avisa de que el archivo exige cuenta en vez de encolar una descarga que
    fallaría con 401 (Remacri y una LoRA en la prueba real)."""

    def test_exige_cuenta_sin_seguir_la_redireccion(self):
        import io
        import urllib.error
        from gestor_modelos import civitai

        def respuesta(codigo):
            def abrir(req, timeout=0):
                raise urllib.error.HTTPError(req.full_url, codigo, "x", {}, io.BytesIO(b""))
            return abrir
        url = "https://civitai.com/api/download/models/1?fileId=2"
        self.assertTrue(civitai.exige_cuenta(url, abrir=respuesta(401)))
        self.assertTrue(civitai.exige_cuenta(url, abrir=respuesta(403)))
        self.assertFalse(civitai.exige_cuenta(url, abrir=respuesta(307)))
        self.assertIsNone(civitai.exige_cuenta(url, abrir=respuesta(500)))
        self.assertIsNone(civitai.exige_cuenta("https://otro.example/x", abrir=respuesta(401)))   # solo Civitai

    def test_da_requiere_cuenta(self):
        from gestor_modelos import app_api

        def preparar(e):
            raise PermissionError("Civitai exige cuenta para descargar este archivo (401): vincula la cuenta")
        api = type("Api", (), {"preparar": staticmethod(preparar)})()
        s = app_api.planificar({"origen": "civitai", "modelo": "1"}, api=api)
        self.assertEqual((s["estado"], s["error"]["codigo"], s["plan_id"]), ("requiere_cuenta", "cuenta", None))
        self.assertIn("vincúlala", s["error"]["mensaje"])


class TestHumo(unittest.TestCase):
    def test_nunca_el_8188_y_se_aplaza_si_alguien_usa_un_modelo(self):
        from gestor_modelos import humo_motores
        import motores_prueba
        self.assertNotIn(8188, humo_motores.PUERTOS_PRUEBA)
        with mock.patch.object(motores_prueba, "nadie_trabajando", lambda: (False, "hay modelos respondiendo: X")):
            self.assertEqual(humo_motores._hay_sitio(), (False, "hay modelos respondiendo: X"))

    def test_acestep_tiene_prueba_de_humo_sin_modelo(self):
        """Sin pesos y sin turno de modelos: importa torch/MLX y el código del motor, como llamacpp-prism."""
        from gestor_modelos import humo_motores
        self.assertIs(humo_motores.SIN_MODELO.get("acestep"), humo_motores._acestep)

    def test_motores_json_trae_modalidades(self):
        """El contrato, no el texto del fuente: cada fila de `motores` declara sus modalidades como
        lista."""
        from gestor_modelos import estado_sistema
        salida = estado_sistema.motores()
        self.assertTrue(salida["motores"])
        self.assertTrue(all(isinstance(m.get("modalidades"), list) for m in salida["motores"]))


class TestDependenciasExtra(unittest.TestCase):
    """Extras y adicionales de PyPI, y el mecanismo genérico «sdist permitido con hash»."""
    SDIST_SHA = "5" * 64

    def setUp(self):
        from gestor_modelos import instalar_motor, motores
        self.m, self.im = motores, instalar_motor
        # Hermética: fuera del estado aislado, mlx-audio ya vive en la biblioteca (migración runtimes-al-almacenamiento); aquí, en el Mac.
        parche = parches_motores.parchear(motores, "ubicaciones", lambda: {})
        parche.start()
        self.addCleanup(parche.stop)
        self.etapa = borrado_temporales.sandbox_fresca(self, "etapa-", rutas.NVME_PRUEBAS)
        self.cat = {**CATALOGO, "mlx-audio": {
            "nombre": "mlx-audio", "gestion": "registro", "tipo": "audio",
            "origen": {"tipo": "pypi", "paquete": "mlx-audio", "repo": "Neywa-Labs/mlx-audio",
                       "extras": ["tts", "stt", "server"], "adicionales": ["misaki==0.9.4", "espeakng-loader==0.2.4"],
                       "sdist_permitidos": [{"paquete": "argbind", "version": "0.3.9", "sha256": self.SDIST_SHA}]},
            "destino": "mlx-audio", "binario": ".venv/bin/mlx_audio.tts.generate"}}
        self.rueda = {**RUEDA, "url": RUEDA["url"].replace("mflux-0.24.0", "mlx_audio-0.6.8"),
                      "asset": "mlx_audio-0.6.8-py3-none-any.whl", "version": "0.6.8"}

    def test_requisitos_con_extras_y_adicionales_fijados(self):
        self.assertEqual(self.m.requisitos_pypi(self.cat["mlx-audio"], "0.6.8"),
                         ["mlx-audio[server,stt,tts]==0.6.8", "misaki==0.9.4", "espeakng-loader==0.2.4"])
        self.assertEqual(self.m.requisitos_pypi(CATALOGO["mflux"], "0.24.0"), ["mflux==0.24.0"])
        for malo in (["misaki"], ["x==1; rm -rf /"]):
            m = {**self.cat["mlx-audio"], "origen": {**self.cat["mlx-audio"]["origen"], "adicionales": malo}}
            with self.assertRaises(self.m.SinMotor):
                self.m.requisitos_pypi(m, "0.6.8")
        with self.assertRaises(self.m.SinMotor):
            self.m.sdist_permitidos({"origen": {"sdist_permitidos": [{"paquete": "argbind", "version": "0.3.9"}]}})

    def test_la_huella_ata_extras_adicionales_y_sdist(self):
        rutas_fake = type("R", (), {"RUNTIMES": os.path.join(self.etapa, "runtimes"), "NVME": rutas.NVME})()
        p = self.im.propuesta("mlx-audio", catalogo=self.cat, fuente=lambda _i: dict(self.rueda), rutas_mod=rutas_fake)
        self.assertEqual(p["estado"], "preparado", p.get("error"))
        dep = p["dependencias"]
        self.assertEqual((dep["requisitos"][0], dep["sdist_permitidos"][0]["sha256"]),
                         ("mlx-audio[server,stt,tts]==0.6.8", self.SDIST_SHA))
        self.assertNotEqual(self.im.huella(p), self.im.huella({**p, "dependencias": {**dep, "sdist_permitidos": []}}))
        _, error = self.im._revalidar(p, fuente=lambda _i: dict(self.rueda), catalogo=self.cat, rutas_mod=rutas_fake)
        self.assertIsNone(error)
        otro = {**self.cat, "mlx-audio": {**self.cat["mlx-audio"], "origen": {**self.cat["mlx-audio"]["origen"],
                                                                             "adicionales": ["misaki==0.9.5"]}}}
        self.assertEqual(self.im._revalidar(p, fuente=lambda _i: dict(self.rueda), catalogo=otro, rutas_mod=rutas_fake)[1][0],
                         "origen")
        # Un motor sin nada de esto conserva su forma de siempre (sin «requisitos» ni «sdist_permitidos»).
        q = self.im.propuesta("mflux", catalogo=CATALOGO, fuente=lambda _i: dict(RUEDA), rutas_mod=rutas_fake)
        self.assertFalse({"requisitos", "sdist_permitidos"} & set(q["dependencias"]))

    def sdist(self, nombre, archivos):
        import tarfile
        ruta = os.path.join(self.etapa, nombre)
        with tarfile.open(ruta, "w:gz") as t:
            for n, contenido in archivos.items():
                datos = contenido.encode()
                info = tarfile.TarInfo(n)
                info.size = len(datos)
                t.addfile(info, io.BytesIO(datos))
        return ruta

    def test_sdist_python_puro(self):
        self.m.sdist_python_puro(self.sdist("a.tar.gz", {"argbind-0.3.9/setup.py": "", "argbind-0.3.9/argbind/__init__.py": ""}))
        for archivos in ({"x/ext.c": ""}, {"x/m.pyx": ""}, {"x/Cargo.toml": ""}, {"../fuera.py": ""}, {"/abs.py": ""}):
            with self.assertRaises(self.m.SinMotor, msg=str(archivos)):
                self.m.sdist_python_puro(self.sdist("b.tar.gz", archivos))

    def test_compilar_sdist_verifica_hash_y_rueda_pura(self):
        fuente = self.sdist("fuente.tar.gz", {"argbind-0.3.9/setup.py": ""})
        pypi = {"urls": [{"packagetype": "sdist", "filename": "argbind-0.3.9.tar.gz", "size": 10,
                          "url": "https://files.pythonhosted.org/packages/aa/argbind-0.3.9.tar.gz",
                          "digests": {"sha256": self.SDIST_SHA}}]}
        ordenes = []

        def correr(orden, cwd=None, timeout=0, rueda="argbind-0.3.9-py3-none-any.whl"):
            ordenes.append(orden)
            open(os.path.join(orden[orden.index("--out-dir") + 1], rueda), "wb").write(b"rueda")
            return ""
        with parches_motores.parchear(self.m, "_get_json", lambda u: pypi), \
                parches_motores.parchear(self.m, "_descargar", lambda url, destino, sha, tam: shutil.copy(fuente, destino)), \
                parches_motores.parchear(self.m, "_correr", correr):
            enlaces, hechos = self.m._compilar_sdist(self.cat["mlx-audio"], self.etapa, "/py", "2026-11-25T00:00:00Z", "uv")
        self.assertEqual(enlaces[0], "--find-links")
        self.assertEqual((hechos[0]["rueda"], hechos[0]["sha256"]), ("argbind-0.3.9-py3-none-any.whl", self.SDIST_SHA))
        self.assertIn("--exclude-newer", ordenes[0])
        with parches_motores.parchear(self.m, "_get_json", lambda u: {"urls": [{**pypi["urls"][0], "digests": {"sha256": "6" * 64}}]}), \
                self.assertRaises(self.m.SinMotor):
            self.m._compilar_sdist(self.cat["mlx-audio"], tempfile.mkdtemp(dir=self.etapa), "/py", "2026-11-25T00:00:00Z", "uv")
        with parches_motores.parchear(self.m, "_get_json", lambda u: pypi), \
                parches_motores.parchear(self.m, "_descargar", lambda url, destino, sha, tam: shutil.copy(fuente, destino)), \
                parches_motores.parchear(self.m, "_correr", lambda o, cwd=None, timeout=0: correr(
                    o, rueda="argbind-0.3.9-cp312-cp312-macosx_14_0_arm64.whl")), self.assertRaises(self.m.SinMotor):
            self.m._compilar_sdist(self.cat["mlx-audio"], tempfile.mkdtemp(dir=self.etapa), "/py", "2026-11-25T00:00:00Z", "uv")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestVetosR3(unittest.TestCase):
    """El archivo de vetos se lee cerrado, la activación comprueba el veto bajo el mismo candado y la
    identidad compuesta separa la versión reparada de IDOL-SDK del veto CVE de su torch 2.8.0."""

    # El registro de hoy (sin el diff): commit fijado y torch 2.8.0, sin sufijo de versión.
    IDOL = {"nombre": "IDOL SDK", "gestion": "registro", "binario": ".venv/bin/python",
            "origen": {"tipo": "github-commit", "repo": "speridlabs/idol-sdk",
                       "commit": "8db700349a5570aac390e4780fa32e3eed6b587a",
                       "requisitos_lista": ["torch==2.8.0", "torchvision==0.23.0"]}}
    # El registro con el diff: el mismo commit, torch 2.15.0 y su sufijo de identidad.
    IDOL_NUEVO = {**IDOL, "origen": {**IDOL["origen"], "sufijo_version": "t2.15",
                                     "requisitos_lista": ["torch==2.15.0", "torchvision==0.29.2"]}}
    VETO_A37 = {"version": "c-8db7003", "motivo": "torch 2.8.0 con CVE-2026-24747 y CVE-2025-55551",
                "fecha": "2026-12-08T00:00:00Z", "backend": "cadena-suministro", "causa": "cve",
                "cve": ["CVE-2026-24747", "CVE-2025-55551"], "paquetes": {"torch": "2.8.0"}}

    def setUp(self):
        from gestor_modelos import motores, rutas, util
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.m, self.util, self.rutas = motores, util, rutas
        util.guardar_json(motores.MALOS, {})
        util.guardar_json(motores.INSTALADOS, {})
        # Cada prueba parte de un árbol de runtimes vacío: si no, la carpeta que deja una se confunde con la de otra.
        for base in (rutas.RUNTIMES, rutas.RUNTIMES_DEDICADOS):
            shutil.rmtree(os.path.join(base, "idol-sdk"), ignore_errors=True)
        os.path.exists(motores.MARCADOR_VETOS) and os.unlink(motores.MARCADOR_VETOS)

    def _con(self, registro):
        p = parches_motores.parchear(self.m, "registro", lambda: registro)
        p.start()
        self.addCleanup(p.stop)

    def _registrador(self):
        """El CLI del actualizador del registro, cargado como módulo y sin tocar la instalación viva: su `sys.path`
        se restaura y su `motores_prueba` es un sustituto, así que la prueba no depende de `~/.local/lib`."""
        import importlib.machinery
        import importlib.util
        import types
        sys.modules.setdefault("motores_prueba", types.ModuleType("motores_prueba"))
        ruta = Path(self.m.__file__).resolve().parents[1] / "bin" / "motores-registro-actualizar"
        previo = list(sys.path)
        try:
            cargador = importlib.machinery.SourceFileLoader("registrador_u7r3", str(ruta))
            modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader("registrador_u7r3", cargador))
            cargador.exec_module(modulo)
        finally:
            sys.path[:] = previo
        return modulo

    # ── 1. Vetos ausentes, ilegibles o fuera de esquema: falla cerrado ────────────────────────────────────────
    def test_un_archivo_de_vetos_que_se_pierde_falla_cerrado(self):
        """ALTA: sin vetos fiables no se activa ni se propone solo nada de los motores afectados."""
        self.util.guardar_json(self.m.INSTALADOS, {"idol-sdk": {"version": "c-8db7003", "versiones": ["c-8db7003"]}})
        self.m._marcar_vetos()                       # este estado ya tenía archivo de vetos
        os.unlink(self.m.MALOS)                      # y se pierde
        with self.assertRaises(self.m.VetosIlegibles) as error:
            self.m.vetos("idol-sdk")
        self.assertEqual(error.exception.codigo, "vetos")
        self.assertIn("no son fiables", str(error.exception))
        self.assertIn("se ha perdido", str(error.exception))
        self.assertFalse(os.path.exists(self.m.MALOS))   # leer no lo recrea en silencio
        with parches_motores.parchear(self.m, "_get_json", lambda url: {"sha": "8db700349a5570aac390e4780fa32e3eed6b587a"}), \
                self.assertRaises(self.m.VetosIlegibles):
            self.m.ultima_version("idol-sdk")
        with self.assertRaises(self.m.VetosIlegibles):
            self.m._activar("idol-sdk", "c-8db7003")
        # Lo que ya estaba instalado sigue funcionando: solo se detiene lo que elige o activa versiones.
        self._con({"idol-sdk": {**self.IDOL, "binario": ".venv/bin/python"}})
        base = self.m.carpeta("idol-sdk")
        ejecutable = os.path.join(base, "c-8db7003", ".venv", "bin", "python")
        os.makedirs(os.path.dirname(ejecutable), exist_ok=True)
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)
        os.symlink("c-8db7003", os.path.join(base, "actual"))
        self.assertTrue(self.m.binario("idol-sdk"))
        self.assertTrue(self.m.binario_activo("idol-sdk"))

    def test_un_estado_antiguo_sin_vetos_no_se_bloquea(self):
        """Un estado que nunca tuvo archivo de vetos (o que se creó antes) no tiene nada que proteger: la
        ausencia es legítima y no puede dejar sin servicio unos motores ya instalados."""
        self.util.guardar_json(self.m.INSTALADOS, {"idol-sdk": {"version": "c-8db7003", "versiones": ["c-8db7003"]}})
        os.unlink(self.m.MALOS)
        self.assertEqual(self.m.vetos("idol-sdk"), {})
        self.m._anotar_malo("idol-sdk", "c-8db7002", "la prueba de humo no pasó")
        self.assertIn("c-8db7002", self.m.vetos("idol-sdk"))
        self.assertTrue(os.path.exists(self.m.MARCADOR_VETOS))   # desde ahora, perderlo sí es ilegible
        os.unlink(self.m.MALOS)
        with self.assertRaises(self.m.VetosIlegibles):
            self.m.vetos("idol-sdk")

    def test_un_archivo_de_vetos_corrupto_falla_cerrado(self):
        with open(self.m.MALOS, "w", encoding="utf-8") as f:
            f.write('{"comfyui": ["v0.47.0"')            # truncado: JSON inválido
        with self.assertRaises(self.m.VetosIlegibles):
            self.m.vetos("comfyui")
        with open(self.m.MALOS, "w", encoding="utf-8") as f:
            f.write('{"comfyui": "v0.47.0"}')            # la lista no es una lista
        with self.assertRaises(self.m.VetosIlegibles):
            self.m.vetos("comfyui")
        # Un veto que no se entiende no se degrada a «versión»: bloquea entero y no se deja reescribir.
        with open(self.m.MALOS, "w", encoding="utf-8") as f:
            f.write(json.dumps({"idol-sdk": [{"version": "c-8db7003", "causa": "cve?", "paquetes": {"torch": "2.8.0"}}]}))
        with self.assertRaises(self.m.VetosIlegibles) as error:
            self.m.rehabilitar_version("idol-sdk", "c-8db7003", motivo="prueba")
        self.assertIn("causa desconocida", str(error.exception))
        with open(self.m.MALOS, encoding="utf-8") as f:
            self.assertIn("cve?", f.read())              # nada se reescribió por encima

    def test_un_estado_recien_creado_no_necesita_archivo_de_vetos(self):
        """La ausencia solo es ilegible cuando ya hay instalaciones: un estado nuevo no tiene nada que perder."""
        os.unlink(self.m.MALOS)
        self.assertEqual(self.m.vetos("comfyui"), {})
        self.m._anotar_malo("comfyui", "v0.47.9", "la prueba de humo no pasó")
        self.assertIn("v0.47.9", self.m.vetos("comfyui"))

    def test_el_actualizador_no_se_rompe_con_vetos_ilegibles(self):
        """La pasada del CLI no puede morir con un volcado: sin vetos fiables no reprueba, no rehabilita y no activa,
        y lo dice con el error tipado en español."""
        self.util.guardar_json(self.m.INSTALADOS, {"idol-sdk": {"version": "c-8db7003", "versiones": ["c-8db7003"]}})
        self.m._marcar_vetos()
        with open(self.m.MALOS, "w", encoding="utf-8") as f:
            f.write('{"idol-sdk": [')                       # truncado: ilegible
        registrar = self._registrador()
        salida = io.StringIO()
        with contextlib.redirect_stdout(salida):
            hecho = registrar._reprobar_vetos("idol-sdk", self.IDOL, "c-8db7003", False)
        self.assertFalse(hecho)
        self.assertIn("no son fiables", salida.getvalue())
        self.assertFalse(os.path.lexists(os.path.join(self.m.carpeta("idol-sdk"), "actual")))
        with open(self.m.MALOS, encoding="utf-8") as f:
            self.assertEqual(f.read(), '{"idol-sdk": [')   # no se reescribió ni se rehabilitó nada

    # ── 2. TOCTOU: la comprobación y la activación, bajo el mismo candado ────────────────────────────────────
    def test_un_veto_que_aparece_durante_el_humo_no_activa_la_version(self):
        """ALTA: si otro proceso veta la versión mientras se instala, no cambia «actual» ni queda la carpeta a medias."""
        self._con({"idol-sdk": {**self.IDOL, "nombre": "IDOL SDK", "humo": None}})
        base = self.m.carpeta("idol-sdk")
        os.makedirs(base, exist_ok=True)
        os.symlink("c-8db7002", os.path.join(base, "actual"))   # una anterior ya activa
        os.makedirs(os.path.join(base, "c-8db7002", ".venv", "bin"), exist_ok=True)
        open(os.path.join(base, "c-8db7002", ".venv", "bin", "python"), "w").close()
        self.util.guardar_json(self.m.INSTALADOS, {"idol-sdk": {"version": "c-8db7002", "versiones": ["c-8db7002"]}})

        def entorno(m, info, etapa, al_progreso=None):
            destino = os.path.join(etapa, m["binario"])
            os.makedirs(os.path.dirname(destino), exist_ok=True)
            with open(destino, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\nexit 0\n")
            return {}
        info = {"version": "c-8db7003", "asset": "idol-sdk-c-8db7003", "tipo": "github-commit", "tam": 0,
                "sha256": None, "commit": "8db700349a5570aac390e4780fa32e3eed6b587a",
                "url": "https://github.com/speridlabs/idol-sdk/commit/8db7003"}

        def probar(_binario):
            # Otro proceso registra el veto CVE justo mientras dura el humo.
            self.util.guardar_json(self.m.MALOS, {"idol-sdk": [self.VETO_A37]})
            return ("ok", "arranca")
        with parches_motores.parchear(self.m, "_instalar_entorno", entorno), \
                parches_motores.parchear(self.m, "_ayuda", lambda *a, **k: None), \
                parches_motores.parchear(self.m, "_versiones_en_uso", lambda b: set()):
            with self.assertRaises(self.m.SinMotor) as error:
                self.m.instalar("idol-sdk", probar, info, marcar_mala=True)
        self.assertIn("vetada", str(error.exception))
        self.assertEqual(os.readlink(os.path.join(base, "actual")), "c-8db7002")
        self.assertFalse(os.path.isdir(os.path.join(base, "c-8db7003")))   # tampoco queda la carpeta activada

    def test_un_destino_que_cambia_entre_la_comprobacion_y_la_activacion_no_se_activa(self):
        """La huella del destino (realpath e inodo) se compara bajo el candado: si cambia, no se enlaza."""
        self._con({"idol-sdk": self.IDOL})
        final = os.path.join(self.m.carpeta("idol-sdk"), "c-8db7003")
        os.makedirs(os.path.join(final, ".venv", "bin"))
        open(os.path.join(final, ".venv", "bin", "python"), "w").close()
        huella = self.m._huella_destino("idol-sdk", "c-8db7003")
        # Entre la comprobación y la activación, el binario del destino se sustituye por otro (mismo nombre, otro inodo).
        otro = os.path.join(final, ".venv", "bin", "otro")
        with open(otro, "w", encoding="utf-8") as f:
            f.write("otro binario\n")
        os.replace(otro, os.path.join(final, ".venv", "bin", "python"))
        with self.assertRaises(self.m.SinMotor) as error:
            self.m._activar("idol-sdk", "c-8db7003", huella=huella)
        self.assertIn("destino cambió", str(error.exception))
        self.assertFalse(os.path.lexists(os.path.join(self.m.carpeta("idol-sdk"), "actual")))
        # Y si el destino desaparece entero, tampoco se enlaza nada.
        os.unlink(os.path.join(final, ".venv", "bin", "python"))
        with self.assertRaises(self.m.SinMotor) as error:
            self.m._activar("idol-sdk", "c-8db7003", huella=huella)
        self.assertIn("no se activa", str(error.exception))
        self.assertFalse(os.path.lexists(os.path.join(self.m.carpeta("idol-sdk"), "actual")))

    # ── 3. Identidad compuesta: el veto no bloquea la versión reparada ────────────────────────────────
    def test_el_veto_cve_de_a37_bloquea_la_vieja_y_no_la_nueva(self):
        """Cruzada con los datos: con el registro viejo, todo ese commit sigue vetado; con el nuevo (torch
        2.15.0), la identidad reparada `c-8db7003+t2.15` queda libre y la vieja no."""
        self.util.guardar_json(self.m.MALOS, {"idol-sdk": [self.VETO_A37]})
        self.assertEqual(self.m.base_identidad("c-8db7003+t2.15"), "c-8db7003")
        # Con el registro VIEJO (el que instala torch 2.8.0) todo lo que sea ese commit sigue vetado, diga lo que
        # diga el sufijo: un sufijo que promete torch 2.15 mientras el registro instala 2.8.0 no acredita nada.
        self._con({"idol-sdk": self.IDOL})
        for version in ("c-8db7003", "c-8db7003+t2.8", "c-8db7003+t2.15"):
            self.assertTrue(self.m._vetada(version, self.m.versiones_malas("idol-sdk"), "idol-sdk"), version)
            self.assertIsNotNone(self.m._veto_cve("idol-sdk", version), version)
        # Con el registro nuevo (torch 2.15.0 y su sufijo), la identidad reparada queda libre y la vieja no.
        self._con({"idol-sdk": self.IDOL_NUEVO})
        self.assertTrue(self.m._vetada("c-8db7003", self.m.versiones_malas("idol-sdk"), "idol-sdk"))
        self.assertTrue(self.m._vetada("c-8db7003+t2.8", self.m.versiones_malas("idol-sdk"), "idol-sdk"))
        self.assertFalse(self.m._vetada("c-8db7003+t2.15", self.m.versiones_malas("idol-sdk"), "idol-sdk"))
        self.assertIsNone(self.m._veto_cve("idol-sdk", "c-8db7003+t2.15"))
        # La identidad que publica el registro lleva el sufijo de las dependencias que instala.
        self.assertEqual(self.m.identidad_version(self.IDOL, "c-8db7003"), "c-8db7003")
        self.assertEqual(self.m.identidad_version(self.IDOL_NUEVO, "c-8db7003"), "c-8db7003+t2.15")

    def test_un_veto_de_paquetes_sin_acreditar_sigue_protegiendo(self):
        """El veto se ata a los paquetes, no solo al commit: si nadie fija una versión exacta distinta de la vetada
        (p. ej. el registro deja `transformers>=5.0`), la identidad compuesta no se da por reparada."""
        self.util.guardar_json(self.m.MALOS, {"seed-vc": [
            {"version": "c-51383ef", "motivo": "torch con CVE", "fecha": "2026-12-08T00:00:00Z", "backend": "cadena-suministro",
             "causa": "cve", "cve": ["CVE-2026-24747"], "paquetes": {"torch": "2.8.0", "transformers": "4.46.3"}}]})
        base = {"nombre": "Seed-VC", "gestion": "registro", "binario": ".venv/bin/python",
                "origen": {"tipo": "github-commit", "repo": "Plachtaa/seed-vc",
                           "commit": "51383efd0000000000000000000000000000abcd", "sufijo_version": "t2.15",
                           "requisitos_lista": ["torch==2.15.0", "transformers>=5.0"]}}
        self._con({"seed-vc": base})
        self.assertTrue(self.m._vetada("c-51383ef+t2.15", self.m.versiones_malas("seed-vc"), "seed-vc"))
        base["origen"]["requisitos_lista"] = ["torch==2.15.0", "transformers==5.27.0"]
        self.assertFalse(self.m._vetada("c-51383ef+t2.15", self.m.versiones_malas("seed-vc"), "seed-vc"))

    def test_la_identidad_nueva_del_registro_no_queda_vetada_por_la_vieja(self):
        """Con el registro nuevo, el canal ofrece la versión nueva; con el viejo, la bloquea."""
        self.util.guardar_json(self.m.MALOS, {"idol-sdk": [self.VETO_A37]})
        commit = "8db700349a5570aac390e4780fa32e3eed6b587a"
        with parches_motores.parchear(self.m, "_get_json", lambda url: {"sha": commit}):
            self._con({"idol-sdk": self.IDOL_NUEVO})
            nueva = self.m.ultima_version("idol-sdk")
            self.assertEqual((nueva["version"], nueva["commit"]), ("c-8db7003+t2.15", commit))
            self._con({"idol-sdk": self.IDOL})
            with self.assertRaises(self.m.SinMotor) as error:
                self.m.ultima_version("idol-sdk")
        self.assertIn("vetada", str(error.exception))

    def test_un_sufijo_de_version_que_no_encaja_falla_cerrado(self):
        self._con({"idol-sdk": {**self.IDOL, "origen": {**self.IDOL["origen"], "sufijo_version": "../x"}}})
        with self.assertRaises(self.m.SinMotor) as error:
            self.m.identidad_version(self.m.registro()["idol-sdk"], "c-8db7003")
        self.assertIn("sufijo_version", str(error.exception))

    # ── 4. La rehabilitación alcanza a la identidad y nunca toca un veto de seguridad ─────────────────────────
    def test_la_rehabilitacion_retira_el_veto_que_alcanza_la_identidad(self):
        """Con identidad compuesta, rehabilitar la identidad vigente retira el veto de su base que la seguía
        protegiendo; los vetos de otras versiones no se tocan."""
        self.util.guardar_json(self.m.MALOS, {"idol-sdk": [
            {"version": "c-8db7003", "motivo": "el humo falló", "fecha": "2026-12-08T00:00:00Z", "backend": "x",
             "causa": "version", "paquetes": {"torch": "2.8.0"}},
            {"version": "c-8db7002", "motivo": "otra", "fecha": "2026-12-08T00:00:00Z", "backend": "x",
             "causa": "version"}]})
        self._con({"idol-sdk": {**self.IDOL, "origen": {**self.IDOL["origen"], "sufijo_version": "t2.8"}}})
        self.assertTrue(self.m._vetada("c-8db7003+t2.8", self.m.versiones_malas("idol-sdk"), "idol-sdk"))
        resultado = self.m.rehabilitar_version("idol-sdk", "c-8db7003+t2.8", motivo="el humo pasó")
        self.assertTrue(resultado["rehabilitada"])
        self.assertEqual(set(self.m.vetos("idol-sdk")), {"c-8db7002"})

    def test_un_veto_de_seguridad_no_se_retira_por_ninguna_via(self):
        """Un veto `cve` no se rehabilita ni por la vía pública ni por la interna: es la garantía que hace
        inofensiva cualquier ventana entre la comprobación y la retirada."""
        self.util.guardar_json(self.m.MALOS, {"idol-sdk": [self.VETO_A37]})
        self._con({"idol-sdk": self.IDOL})
        with self.assertRaises(self.m.SinMotor):
            self.m.rehabilitar_version("idol-sdk", "c-8db7003", motivo="prueba")
        with self.m.candado_vetos():
            resultado = self.m._rehabilitar("idol-sdk", "c-8db7003", "prueba", True, candado=False)
        self.assertFalse(resultado["rehabilitada"])
        self.assertEqual(self.m.vetos("idol-sdk")["c-8db7003"]["causa"], "cve")

    def test_un_veto_cve_que_aparece_durante_la_reprueba_no_se_retira(self):
        """La reprueba de una versión propia vuelve a mirar el veto de seguridad bajo el mismo cerrojo: si otro
        proceso lo pone durante el humo, no se rehabilita ni se enlaza."""
        self._con({"idol-sdk": self.IDOL})
        self.util.guardar_json(self.m.MALOS, {"idol-sdk": [
            {"version": "c-8db7003", "motivo": "el humo falló", "fecha": "2026-12-08T00:00:00Z", "backend": "x",
             "causa": "version"}]})
        self.util.guardar_json(self.m.INSTALADOS,
                               {"idol-sdk": {"version": "c-8db7003", "versiones": ["c-8db7003"]}})
        final = os.path.join(self.m.carpeta("idol-sdk"), "c-8db7003")
        os.makedirs(os.path.join(final, ".venv", "bin"))
        ejecutable = os.path.join(final, ".venv", "bin", "python")
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)

        def probar(_binario):
            self.util.guardar_json(self.m.MALOS, {"idol-sdk": [self.VETO_A37]})   # otro proceso lo veta
            return ("ok", "arranca")
        info = {"version": "c-8db7003", "asset": "idol-sdk-c-8db7003", "tipo": "github-commit", "tam": 0,
                "sha256": None, "commit": "8db700349a5570aac390e4780fa32e3eed6b587a",
                "url": "https://github.com/speridlabs/idol-sdk/commit/8db7003"}
        with self.assertRaises(self.m.SinMotor) as error:
            self.m.reprobar_version("idol-sdk", "c-8db7003", probar, info=info)
        self.assertIn("seguridad", str(error.exception))
        self.assertEqual(self.m.vetos("idol-sdk")["c-8db7003"]["causa"], "cve")
        self.assertFalse(os.path.lexists(os.path.join(self.m.carpeta("idol-sdk"), "actual")))

    def test_si_el_enlace_falla_el_anterior_se_conserva(self):
        """El enlace nuevo se prepara antes de tocar nada: si algo falla, «actual» y «anterior» se quedan como
        estaban y no queda temporal propio."""
        self._con({"idol-sdk": self.IDOL})
        base = self.m.carpeta("idol-sdk")
        os.makedirs(base, exist_ok=True)
        os.symlink("c-8db7001", os.path.join(base, "actual"))
        os.symlink("c-8db7000", os.path.join(base, "anterior"))
        real = os.symlink
        llamadas = {"n": 0}

        def symlink(origen, destino, *a, **k):
            llamadas["n"] += 1
            if llamadas["n"] == 1:
                raise OSError(28, "sin espacio")
            return real(origen, destino, *a, **k)
        with mock.patch.object(os, "symlink", symlink), self.assertRaises(OSError):
            self.m._enlazar("idol-sdk", "c-8db7003")
        self.assertEqual(os.readlink(os.path.join(base, "actual")), "c-8db7001")
        self.assertEqual(os.readlink(os.path.join(base, "anterior")), "c-8db7000")
        self.assertFalse(os.path.lexists(os.path.join(base, ".actual.tmp")))

    def test_la_reprueba_del_actualizador_usa_la_identidad_vigente(self):
        """El veto de la base es el del pin compuesto: el actualizador reprueba la identidad que el registro
        instala hoy, no una base que ya no se instala."""
        self._con({"idol-sdk": self.IDOL_NUEVO})
        registrar = self._registrador()
        veto = {"version": "c-8db7003", "motivo": "el humo falló", "fecha": "2026-12-08T00:00:00Z",
                "backend": "x", "causa": "version"}
        self.assertTrue(registrar._veto_reprobable(self.IDOL_NUEVO, "c-8db7003+t2.15", veto))
        self.assertEqual(registrar._identidad_del_registro(self.IDOL_NUEVO, "c-8db7003"), "c-8db7003+t2.15")
        self.assertEqual(registrar._identidad_del_registro(self.IDOL, "c-8db7003"), "c-8db7003")
        self.assertFalse(registrar._veto_reprobable(self.IDOL_NUEVO, "c-8db7003+t2.15",
                                                    {**veto, "version": "c-8db7002"}))

    def test_la_reprueba_automatica_no_reactiva_una_previa_vetada(self):
        """La pasada automática no instala versiones no estables. Un veto vencido de una Beta más nueva que la
        instalada no se reprueba ni se activa solo; el de una estable, sí."""
        registrar = self._registrador()
        motor = {"nombre": "Motor", "origen": {"tipo": "pypi", "paquete": "motor"}}
        veto = {"version": "0.9.0", "motivo": "el humo falló", "causa": "version",
                "motivo_reprueba": "venció el plazo"}
        self.assertTrue(registrar._veto_reprobable(motor, "0.8.6", veto))
        previas = [{**veto, "version": v} for v in ("0.9.0rc1", "0.9.1.dev3", "v0.9.0-beta.1")]
        with parches_motores.parchear(registrar.motores, "vetos_vencidos", return_value=previas), \
                parches_motores.parchear(registrar.motores, "reprobar_version") as reprobar, \
                parches_motores.parchear(registrar, "motores_prueba"):
            self.assertFalse(registrar._reprobar_vetos("motor", motor, "0.8.6", False))
        reprobar.assert_not_called()


class TestVetosR4(unittest.TestCase):
    """El veto de una versión propia solo se retira después de activar el destino que pasó el humo, la huella del
    destino resume el contenido de la identidad probada y la confirmación conserva el código tipado de unos vetos
    ilegibles."""

    IDOL = {"nombre": "IDOL SDK", "gestion": "registro", "binario": ".venv/bin/python",
            "origen": {"tipo": "github-commit", "repo": "speridlabs/idol-sdk",
                       "commit": "8db700349a5570aac390e4780fa32e3eed6b587a",
                       "requisitos_lista": ["torch==2.8.0", "torchvision==0.23.0"]}}
    VETO_VERSION = {"version": "c-8db7003", "motivo": "el humo falló", "fecha": "2026-12-08T00:00:00Z",
                    "backend": "x", "causa": "version"}
    INFO = {"version": "c-8db7003", "asset": "idol-sdk-c-8db7003", "tipo": "github-commit", "tam": 0,
            "sha256": None, "commit": "8db700349a5570aac390e4780fa32e3eed6b587a",
            "url": "https://github.com/speridlabs/idol-sdk/commit/8db7003"}

    def setUp(self):
        from gestor_modelos import motores, rutas, util
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.m, self.util, self.rutas = motores, util, rutas
        util.guardar_json(motores.MALOS, {})
        util.guardar_json(motores.INSTALADOS, {})
        for base in (rutas.RUNTIMES, rutas.RUNTIMES_DEDICADOS):
            shutil.rmtree(os.path.join(base, "idol-sdk"), ignore_errors=True)
            shutil.rmtree(os.path.join(base, "comfyui"), ignore_errors=True)
        os.path.exists(motores.MARCADOR_VETOS) and os.unlink(motores.MARCADOR_VETOS)

    def _con(self, registro):
        p = parches_motores.parchear(self.m, "registro", lambda: registro)
        p.start()
        self.addCleanup(p.stop)

    def _sembrar_propia(self, version="c-8db7003"):
        """Versión propia ya instalada y con su binario, y una anterior ya activa en «actual»."""
        self._con({"idol-sdk": self.IDOL})
        self.util.guardar_json(self.m.INSTALADOS, {"idol-sdk": {"version": version, "versiones": ["c-8db7002", version]}})
        base = self.m.carpeta("idol-sdk")
        final = os.path.join(base, version)
        os.makedirs(os.path.join(final, ".venv", "bin"), exist_ok=True)
        ejecutable = os.path.join(final, ".venv", "bin", "python")
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)
        os.makedirs(os.path.join(base, "c-8db7002", ".venv", "bin"), exist_ok=True)
        with open(os.path.join(base, "c-8db7002", ".venv", "bin", "python"), "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.symlink("c-8db7002", os.path.join(base, "actual"))
        self.util.guardar_json(self.m.MALOS, {"idol-sdk": [self.VETO_VERSION]})
        return base, final, ejecutable

    # ── ALTA: el veto solo se retira después de activar el destino que pasó el humo ───────────────────────────
    def test_si_el_destino_cambia_durante_el_humo_el_veto_se_conserva(self):
        """ALTA: en la rama de versión propia vetada, primero se valida el destino y se activa; el veto solo se
        retira si la activación termina bien. Si el destino cambia durante el humo, el veto sigue puesto, «actual»
        no se mueve y la versión no queda activable después."""
        base, final, ejecutable = self._sembrar_propia()

        def probar(_binario):
            # Otro proceso sustituye el binario del destino mientras dura el humo.
            otro = os.path.join(final, ".venv", "bin", "otro")
            with open(otro, "w", encoding="utf-8") as f:
                f.write("otro binario\n")
            os.replace(otro, ejecutable)
            return ("ok", "arranca")
        with self.assertRaises(self.m.SinMotor) as error:
            self.m.instalar("idol-sdk", probar, self.INFO, marcar_mala=True)
        self.assertIn("destino cambió", str(error.exception))
        self.assertEqual(self.m.vetos("idol-sdk")["c-8db7003"]["causa"], "version")   # el veto sigue puesto
        self.assertEqual(os.readlink(os.path.join(base, "actual")), "c-8db7002")       # y nada se enlazó
        # La versión no queda activable después: sin rehabilitar, activar sigue fallando cerrado.
        with self.assertRaises(self.m.SinMotor) as error2:
            self.m._activar("idol-sdk", "c-8db7003")
        self.assertIn("vetada", str(error2.exception))
        self.assertEqual(os.readlink(os.path.join(base, "actual")), "c-8db7002")
        self.assertFalse(os.path.lexists(os.path.join(base, ".actual.restaurar")))

    def test_si_la_retirada_del_veto_falla_el_enlace_se_devuelve(self):
        """ALTA: activar antes de retirar el veto exige poder deshacer. Si la retirada falla, el enlace vuelve al
        estado anterior y el veto se conserva: el binario de una versión vetada no queda expuesto."""
        base, _final, _ejecutable = self._sembrar_propia()

        def rehabilitar(*_a, **_k):
            raise self.m.SinMotor("los vetos ya no son fiables")
        with parches_motores.parchear(self.m, "_rehabilitar", rehabilitar):
            with self.assertRaises(self.m.SinMotor) as error:
                self.m.instalar("idol-sdk", lambda _b: ("ok", "arranca"), self.INFO, marcar_mala=True)
        self.assertIn("no son fiables", str(error.exception))
        self.assertEqual(os.readlink(os.path.join(base, "actual")), "c-8db7002")
        self.assertFalse(os.path.lexists(os.path.join(base, "anterior")))
        self.assertIn("c-8db7003", self.m.vetos("idol-sdk"))
        self.assertFalse(os.path.lexists(os.path.join(base, ".actual.restaurar")))

    def test_la_reprueba_tampoco_retira_el_veto_si_el_destino_cambio(self):
        """La reprueba de una versión propia sigue la misma regla: si el destino cambia durante el humo, el veto
        no se retira."""
        base, final, ejecutable = self._sembrar_propia()

        def probar(_binario):
            with open(ejecutable, "r+b") as f:
                f.write(b"#!/bin/sh\nexit 1\n")
            return ("ok", "arranca")
        with self.assertRaises(self.m.SinMotor) as error:
            self.m.reprobar_version("idol-sdk", "c-8db7003", probar, info=self.INFO)
        self.assertIn("el destino cambió mientras se repruebaba", str(error.exception))
        self.assertEqual(self.m.vetos("idol-sdk")["c-8db7003"]["causa"], "version")
        self.assertEqual(os.readlink(os.path.join(base, "actual")), "c-8db7002")

    # ── MEDIA: la huella resume el contenido de la identidad probada ─────────────────────────────────────────
    def test_una_mutacion_con_metadatos_restaurados_cambia_la_huella(self):
        """MEDIA: cambiar el ejecutable en su sitio y restaurar tamaño y `mtime_ns` da otra huella y la activación
        se rechaza."""
        self._con({"idol-sdk": self.IDOL})
        final = os.path.join(self.m.carpeta("idol-sdk"), "c-8db7003")
        os.makedirs(os.path.join(final, ".venv", "bin"))
        ejecutable = os.path.join(final, ".venv", "bin", "python")
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)
        huella = self.m._huella_destino("idol-sdk", "c-8db7003")
        self.assertIn(".venv/bin/python", huella["contenido"])
        antes = os.stat(ejecutable)
        with open(ejecutable, "r+b") as f:
            f.write(b"#!/bin/sh\nexit 1\n")           # mismo tamaño, mismo inodo
        os.utime(ejecutable, ns=(antes.st_atime_ns, antes.st_mtime_ns))
        despues = os.stat(ejecutable)
        self.assertEqual((despues.st_ino, despues.st_size, despues.st_mtime_ns),
                         (antes.st_ino, antes.st_size, antes.st_mtime_ns))
        self.assertNotEqual(self.m._huella_destino("idol-sdk", "c-8db7003"), huella)
        with self.assertRaises(self.m.SinMotor) as error:
            self.m._activar("idol-sdk", "c-8db7003", huella=huella)
        self.assertIn("destino cambió", str(error.exception))
        self.assertFalse(os.path.lexists(os.path.join(self.m.carpeta("idol-sdk"), "actual")))

    def test_la_huella_cubre_interprete_y_punto_de_entrada(self):
        """MEDIA: la identidad probada es el ejecutable que se lanza, el intérprete y el punto de entrada; no el
        árbol entero de la versión."""
        entrada = self.m.registro()["comfyui"]
        self.assertEqual(self.m._archivos_identidad(entrada), [".venv/bin/python", "ComfyUI/main.py"])
        self._con({"comfyui": entrada})
        final = os.path.join(self.m.carpeta("comfyui"), "v0.47.3")
        os.makedirs(os.path.join(final, ".venv", "bin"))
        os.makedirs(os.path.join(final, "ComfyUI"))
        with open(os.path.join(final, ".venv", "bin", "python"), "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        with open(os.path.join(final, "ComfyUI", "main.py"), "w", encoding="utf-8") as f:
            f.write("print('ok')\n")
        with open(os.path.join(final, "ComfyUI", "nodo.py"), "w", encoding="utf-8") as f:
            f.write("print('nodo')\n")
        huella = self.m._huella_destino("comfyui", "v0.47.3")
        self.assertEqual(set(huella["contenido"]), {".venv/bin/python", "ComfyUI/main.py"})
        # Un archivo del árbol que no forma la identidad no entra en la huella.
        with open(os.path.join(final, "ComfyUI", "nodo.py"), "w", encoding="utf-8") as f:
            f.write("print('otro nodo')\n")
        self.assertEqual(self.m._huella_destino("comfyui", "v0.47.3"), huella)
        # El punto de entrada sí: mutarlo cambia la huella.
        with open(os.path.join(final, "ComfyUI", "main.py"), "w", encoding="utf-8") as f:
            f.write("print('otro')\n")
        self.assertNotEqual(self.m._huella_destino("comfyui", "v0.47.3"), huella)

    # ── BAJA: la confirmación conserva el código tipado de unos vetos ilegibles ──────────────────────────────
    def test_la_confirmacion_con_vetos_ilegibles_conserva_el_codigo_vetos(self):
        """BAJA: al confirmar una propuesta previa con el archivo de vetos ilegible, el error es «vetos» (lo que hay
        que restaurar), no «destino»."""
        from gestor_modelos import firmas, instalar_motor as im

        nvme = os.path.join(os.environ["GESTOR_PRUEBA"], "nvme")
        os.makedirs(os.path.join(nvme, "runtimes"), exist_ok=True)
        rutas_mod = type("R", (), {"RUNTIMES": os.path.join(os.environ["GESTOR_PRUEBA"], "runtimes"),
                                   "NVME": nvme, "RUNTIMES_DEDICADOS": os.path.join(nvme, "runtimes")})()
        def fuente(_i, v):
            return {**ETIQUETA, "version": v}
        p = im.propuesta("comfyui", version="v0.47.1", catalogo=CATALOGO, rutas_mod=rutas_mod, fuente=fuente)
        self.assertEqual((p["estado"], p["error"]), ("preparado", None))
        # Después de proponer, el archivo de vetos se pierde: confirmar falla cerrado y con su código.
        self.m._marcar_vetos()
        with open(self.m.MALOS, "w", encoding="utf-8") as f:
            f.write('{"comfyui": [')
        firma_dir = tempfile.mkdtemp(prefix="firma-vetos-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, firma_dir, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        clave = _firma_clave.Clave(firma_dir)
        _firma_clave.registrar(firmas, clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        datos = {**p, "confirmacion": _firma_clave.confirmacion(
            firmas, clave, "motor.instalar", im.huella(p))}
        sal = im.iniciar(datos, instalador=lambda *a, **k: None, turno=lambda *a: ("ok", ""),
                         fuente=fuente, catalogo=CATALOGO, rutas_mod=rutas_mod, motores_mod=self.m)
        self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("error", "vetos"))
        self.assertIn("no se puede leer qué versiones están vetadas", sal["error"]["mensaje"])
        # Y por la vía interna de la revalidación, el mismo código.
        _, error = im._revalidar(datos, fuente=fuente, catalogo=CATALOGO, rutas_mod=rutas_mod)
        self.assertEqual(error[0], "vetos")


class TestVetosR5(unittest.TestCase):
    """El binario legado también pasa por el documento de vetos. Sin enlace «actual», un archivo de vetos
    corrupto o perdido ya no deja arrancar el árbol antiguo."""

    def setUp(self):
        from gestor_modelos import motores, rutas, util
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.m, self.util, self.rutas = motores, util, rutas
        self.util.guardar_json(motores.INSTALADOS, {})
        self.util.guardar_json(motores.MALOS, {})
        for base in (rutas.RUNTIMES, rutas.RUNTIMES_DEDICADOS):
            shutil.rmtree(os.path.join(base, "omlx"), ignore_errors=True)
        os.path.exists(motores.MARCADOR_VETOS) and os.unlink(motores.MARCADOR_VETOS)
        self._limpiar_legado()
        self.addCleanup(self._limpiar_legado)

    def _raiz_legada(self):
        return os.path.join(os.environ["GESTOR_PRUEBA"], "legado-omlx")

    def _limpiar_legado(self):
        shutil.rmtree(self._raiz_legada(), ignore_errors=True)

    def _legado(self, version=None):
        """La disposición del registro (`…/omlx/actual/bin/omlx`) o, sin versión, un árbol que no la declara."""
        raiz = self._raiz_legada()
        shutil.rmtree(raiz, ignore_errors=True)
        binario = os.path.join(raiz, version or "suelto", "bin", "omlx")
        os.makedirs(os.path.dirname(binario))
        with open(binario, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(binario, 0o755)
        if not version:
            return binario
        os.symlink(version, os.path.join(raiz, "actual"))
        return os.path.join(raiz, "actual", "bin", "omlx")

    def _con_legado(self, version=None, vetos=None):
        binario_legado = self._legado(version)
        motor = {"nombre": "oMLX", "gestion": "registro", "binario": ".venv/bin/omlx",
                 "binario_legado": binario_legado,
                 "origen": {"tipo": "github-release", "repo": "jundot/omlx", "asset": "omlx"}}
        p = parches_motores.parchear(self.m, "registro", lambda: {"omlx": motor})
        p.start()
        self.addCleanup(p.stop)
        self.util.guardar_json(self.m.MALOS, vetos or {})
        return binario_legado

    def _vetos_corruptos(self):
        self.m._marcar_vetos()
        with open(self.m.MALOS, "w", encoding="utf-8") as f:
            f.write('{"omlx": [')                        # truncado: JSON inválido

    def _vetos_perdidos(self):
        self.m._marcar_vetos()
        os.unlink(self.m.MALOS)

    def test_sin_vetos_fiables_lo_instalado_sigue_y_lo_automatico_se_detiene(self):
        """Un archivo de vetos corrupto o perdido no apaga el motor que ya funciona; solo impide elegir una versión."""
        legado = self._con_legado("0.8.6")
        for romper in (self._vetos_corruptos, self._vetos_perdidos):
            with self.subTest(romper.__name__):
                self.util.guardar_json(self.m.MALOS, {})
                romper()
                self.assertEqual(self.m.binario("omlx"), legado)
                self.assertEqual(self.m.binario_activo("omlx"), legado)
                self.assertTrue(self.m.instalado("omlx"))
                self.assertEqual(self.m.veto_vigente("omlx", "0.8.6")["causa"], "ilegible")
                with self.assertRaises(self.m.VetosIlegibles) as error:
                    self.m.ultima_version("omlx")
                self.assertEqual(error.exception.codigo, "vetos")
                self.assertIn("Restaura el archivo de vetos", str(error.exception))

    def test_un_archivo_de_vetos_perdido_no_reaparece_vacio(self):
        self._con_legado("0.8.6")
        self._vetos_perdidos()
        self.m._asegurar_vetos()
        self.assertFalse(os.path.exists(self.m.MALOS))

    def test_el_veto_de_la_version_legada_no_entrega_el_binario(self):
        """El árbol legado declara su versión en `actual`: si esa versión está vetada, no se entrega."""
        self._con_legado("0.8.6rc1", {"omlx": [{"version": "0.8.6rc1", "motivo": "el humo falló",
                                            "fecha": "2026-12-08T00:00:00Z", "backend": "x",
                                            "causa": "version"}]})
        self.assertIsNone(self.m.binario("omlx"))
        self.assertIsNone(self.m.binario_activo("omlx"))

    def test_el_legado_sin_version_conocida_y_con_veto_no_se_entrega(self):
        """Sin `actual` en el árbol legado no se puede demostrar que su versión sea buena: cualquier veto del motor
        impide entregarlo."""
        self._con_legado(None, {"omlx": [{"version": "0.9.0", "motivo": "otra versión",
                                         "fecha": "2026-12-08T00:00:00Z", "backend": "x",
                                         "causa": "version"}]})
        self.assertIsNone(self.m.binario("omlx"))
        self.assertIsNone(self.m.binario_activo("omlx"))

    def test_el_legado_sin_version_conocida_y_sin_vetos_sigue_valiendo(self):
        """Un estado que nunca vetó nada no puede dejar sin servicio el árbol legado."""
        legado = self._con_legado()
        self.assertEqual(self.m.binario("omlx"), legado)
        self.assertEqual(self.m.binario_activo("omlx"), legado)

    def test_el_legado_con_version_conocida_no_vetada_sigue_valiendo(self):
        """La versión real del árbol legado es una RC (`0.8.6rc1`): se tiene que reconocer, no bloquear de más."""
        self.assertTrue(self.m.actual_legado(self.m.registro()["omlx"]))  # el registro real la deja conocer
        legado = self._con_legado("0.8.6rc1", {"omlx": [{"version": "0.8.5", "motivo": "otra",
                                                      "fecha": "2026-12-08T00:00:00Z", "backend": "x",
                                                      "causa": "version"}]})
        self.assertEqual(self.m.binario("omlx"), legado)
        self.assertEqual(self.m.binario_activo("omlx"), legado)


class TestIdentidadCompuesta(unittest.TestCase):
    """La identidad de versión de un commit fijado es `<commit>+<dependencias>`. Cambiar las dependencias cambia la
    identidad, así que el veto CVE de la versión vieja no alcanza a la nueva y una instalación vieja migra.

    La prueba cruzada carga juntos los datos reales del registro (sufijo `t2.15` y el veto de Seed-VC) y los de los
    vetos (`vetos-cve.json`: el veto CVE de `c-8db7003` y de `c-51383ef` con sus paquetes)."""

    VETOS_U7 = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "vetos-cve.json")

    def setUp(self):
        from gestor_modelos import motores
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.m = motores
        self.reg = motores.registro()
        with open(self.VETOS_U7, encoding="utf-8") as f:
            self.vetos = json.load(f)

    def test_la_identidad_lleva_el_sufijo_del_registro(self):
        self.assertEqual(self.m.identidad_version(self.reg["idol-sdk"], "c-8db7003"), "c-8db7003+t2.15")
        self.assertEqual(self.m.base_identidad("c-8db7003+t2.15"), "c-8db7003")
        self.assertEqual(self.m.base_identidad("/Volumes/x/runtimes/idol-sdk/actual"),
                         "/Volumes/x/runtimes/idol-sdk/actual")
        # Un sufijo declarado mal formado es un error del registro, no una versión sin sufijo.
        for malo in ("../x", "t 2.15"):
            m = {**self.reg["idol-sdk"], "origen": {**self.reg["idol-sdk"]["origen"], "sufijo_version": malo}}
            with self.assertRaises(self.m.SinMotor, msg=malo):
                self.m.identidad_version(m, "c-8db7003")
        for vacio in ("", None):
            m = {**self.reg["idol-sdk"], "origen": {**self.reg["idol-sdk"]["origen"], "sufijo_version": vacio}}
            self.assertEqual(self.m.identidad_version(m, "c-8db7003"), "c-8db7003")

    def test_el_veto_de_u7_sigue_bloqueando_la_vieja_y_no_la_nueva(self):
        """Los dos datos juntos: el veto (`c-8db7003`, torch 2.8.0) y la entrada del registro (sufijo `t2.15`)."""
        idol = self.vetos["idol-sdk"]
        self.assertEqual([v["version"] for v in idol], ["c-8db7003"])
        self.assertEqual(idol[0]["causa"], "cve")
        self.assertEqual(idol[0]["paquetes"], {"torch": "2.8.0"})
        # La entrada del registro, tal cual la deja: sufijo t2.15 → torch 2.15.
        self.assertEqual(self.m.pines_identidad("c-8db7003+t2.15", "idol-sdk"), {"torch": "2.15"})
        self.assertEqual(self.m.identidad_version(self.reg["idol-sdk"], "c-8db7003"), "c-8db7003+t2.15")
        malos = {v["version"] for v in idol}
        # La regla que aplica: una identidad desnuda o con los mismos pines queda protegida por el veto; la nueva
        # (torch 2.15) no. Es el criterio de `_aplica_identidad`, aquí sin depender de los vetos reales.
        for vieja in ("c-8db7003", "c-8db7003+t2.8"):
            self.assertTrue(vieja in malos or any(self.m._aplica_identidad(v, vieja, "idol-sdk") for v in idol), vieja)
        self.assertFalse(any(self.m._aplica_identidad(v, "c-8db7003+t2.15", "idol-sdk") for v in idol))
        self.assertNotIn("c-8db7003+t2.15", malos)   # la identidad nueva no está vetada: el IDOL reparado se instala
        # Y el otro veto (Seed-VC) es otra base: no alcanza a IDOL, y aquí SÍ está vetada.
        self.assertTrue(all(self.m.base_identidad(v["version"]) == "c-51383ef" for v in self.vetos["seed-vc"]))
        self.assertTrue(self.reg["seed-vc"].get("bloqueo"))
        self.assertEqual(self.m.base_identidad(self.m.identidad_version(self.reg["seed-vc"], "c-51383ef")), "c-51383ef")

    def test_un_sufijo_que_el_registro_no_acredita_sigue_vetado(self):
        """Un sufijo `+t2.15` no basta si el registro sigue instalando torch 2.8.0: nada acredita la reparación. Es la
        regla estricta, y lo que impide que un sufijo mentiroso levante el veto."""
        veto = {"version": "c-8db7003", "causa": "cve", "paquetes": {"torch": "2.8.0"}}
        reg_viejo = {**self.reg["idol-sdk"],
                     "origen": {**self.reg["idol-sdk"]["origen"], "requisitos_lista": ["torch==2.8.0", "torchvision==0.23.0"]}}
        with parches_motores.parchear(self.m, "registro", lambda: {**self.reg, "idol-sdk": reg_viejo}):
            self.assertTrue(self.m._aplica_identidad(veto, "c-8db7003+t2.15", "idol-sdk"))
        # Con el registro real (torch 2.15.0), la identidad reparada queda libre.
        self.assertFalse(self.m._aplica_identidad(veto, "c-8db7003+t2.15", "idol-sdk"))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestLockDelRegistro(unittest.TestCase):
    """`motor instalar` instala el lock que fija el registro, y ese lock cumple lo que declara
    `requisitos_lista`."""

    def setUp(self):
        from gestor_modelos import motores
        self.m = motores
        self.reg = motores.registro()

    def test_descripcion_ace_music_esta_localizada(self):
        descripcion = self.reg["acemusic"]["modelos_conocidos"][0]["descripcion"]
        self.assertEqual(set(descripcion), {"es", "en", "zh"})
        self.assertTrue(all(descripcion[idioma].strip() for idioma in ("es", "en", "zh")))

    def test_el_lock_del_registro_existe_y_se_lee(self):
        ruta = self.m.lock_del_registro(self.reg["idol-sdk"])
        self.assertTrue(ruta and os.path.isfile(ruta), ruta)
        self.assertTrue(ruta.endswith(os.path.join("locks", "idol-sdk-macos-arm64.lock")))
        with open(ruta, encoding="utf-8") as f:
            lock = self.m.leer_lock(f.read())
        self.assertEqual(len(lock), 56)
        self.assertEqual(lock["torch"][0], "2.15.0")
        self.assertTrue(all(hashes for _, hashes in lock.values()))   # --require-hashes no admite otra cosa
        self.m.lock_cumple_requisitos(lock, self.m.requisitos_lista(self.reg["idol-sdk"]))

    def test_el_lock_que_no_cumple_los_requisitos_no_se_instala(self):
        with open(self.m.lock_del_registro(self.reg["idol-sdk"]), encoding="utf-8") as f:
            lock = self.m.leer_lock(f.read())
        resto = self.reg["idol-sdk"]["origen"]["requisitos_lista"][1:]
        for requisito in ("torch==2.8.0", "torch>=2.16", "diffusers<=0.40"):
            reg = {**self.reg["idol-sdk"],
                   "origen": {**self.reg["idol-sdk"]["origen"], "requisitos_lista": [requisito] + resto}}
            with self.assertRaises(self.m.SinMotor, msg=requisito):
                self.m.lock_cumple_requisitos(lock, self.m.requisitos_lista(reg))

    def test_una_ruta_de_lock_fuera_del_arbol_falla_cerrada(self):
        for malo in ("../otro.lock", "/etc/passwd.lock", "gestor_modelos/locks/no-existe.lock", "locks\\x.lock",
                     "gestor_modelos/locks/idol-sdk-macos-arm64.in"):
            reg = {**self.reg["idol-sdk"],
                   "origen": {**self.reg["idol-sdk"]["origen"], "lock_referencia": malo}}
            with self.assertRaises(self.m.SinMotor, msg=malo):
                self.m.lock_del_registro(reg)

    def test_el_lock_de_una_etiqueta_se_comprueba_contra_sus_requisitos(self):
        """El lock del repo (ACE-Step) también se contrasta con lo declarado antes de instalar nada."""
        lock = {"torch": ("2.13.0", ["7" * 64]), "mlx": ("9.9.9", ["8" * 64])}
        self.m.lock_cumple_requisitos(lock, ["torch>=2.13", "mlx==9.9.9"])
        for requisito in ("torch>=2.14", "mlx<9.9", "numpy>=1.0"):
            with self.assertRaises(self.m.SinMotor, msg=requisito):
                self.m.lock_cumple_requisitos(lock, [requisito])

    def test_la_instalacion_usa_el_lock_del_registro_y_no_resuelve_nada(self):
        """Con `origen.lock_referencia`, `motor instalar` instala ESE lock con --require-hashes; no vuelve
        a resolver `requisitos_lista`. Se comprueba con órdenes dobles: ninguna debe ser `uv pip
        compile`."""
        from gestor_modelos import motores
        etapa = tempfile.mkdtemp(prefix="etapa-lock-", dir=os.environ["GESTOR_PRUEBA"])
        reg = motores.registro()["idol-sdk"]
        info = {"version": "c-8db7003+t2.15", "asset": "idol-sdk-c-8db7003+t2.15", "tipo": "github-commit",
                "url": "https://github.com/speridlabs/idol-sdk/commit/8db700349a5570aac390e4780fa32e3eed6b587a",
                "tam": 0, "sha256": None, "commit": "8db700349a5570aac390e4780fa32e3eed6b587a",
                "corte": "2026-12-08T00:00:00Z"}
        ordenes = []

        def doble(orden, cwd=None, timeout=0):
            ordenes.append(orden)
            if orden[:2] == ["git", "-c"] and "init" in orden:
                os.makedirs(orden[orden.index("--quiet") + 1] if "--quiet" in orden else orden[-1], exist_ok=True)
            if orden[-2:] == ["rev-parse", "HEAD"]:
                return info["commit"] + "\n"
            return ""
        with parches_motores.parchear(motores, "_correr", doble), \
                parches_motores.parchear(motores, "_uv", lambda: _UV_FALSO):
            r = motores._instalar_entorno(reg, info, etapa)
        instalar = [o for o in ordenes if "install" in o]
        self.assertEqual(len(instalar), 1, instalar)
        self.assertTrue({"--require-hashes", "--only-binary"} <= set(instalar[0]))
        self.assertFalse([o for o in ordenes if "compile" in o or "export" in o])   # nada que resolver
        self.assertEqual((r["paquetes"], r["lock_registro"], os.path.basename(r["lock_registro"])),
                         (56, "idol-sdk-macos-arm64.lock", "idol-sdk-macos-arm64.lock"))
        with open(os.path.join(etapa, "requisitos.lock"), encoding="utf-8") as f:
            self.assertIn("torch==2.15.0", f.read())
        with self.assertRaises(motores.SinMotor):   # un registro que se contradice: no se instala
            reg2 = {**reg, "origen": {**reg["origen"],
                                      "requisitos_lista": ["torch==2.8.0"] + reg["origen"]["requisitos_lista"][1:]}}
            with parches_motores.parchear(motores, "_correr", doble), \
                    parches_motores.parchear(motores, "_uv", lambda: _UV_FALSO):
                motores._instalar_entorno(reg2, info, tempfile.mkdtemp(prefix="etapa-lock2-",
                                                                         dir=os.environ["GESTOR_PRUEBA"]))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMotorBloqueado(unittest.TestCase):
    """Un motor vetado no entrega su binario ni activo, aunque la carpeta esté en disco y sea ejecutable. La ficha
    dice «no instalado» y la CVE no se puede alcanzar por la vía de generación."""

    def setUp(self):
        from gestor_modelos import motores
        self.m = motores
        self.base = tempfile.mkdtemp(prefix="rt-bloqueado-", dir=os.environ["GESTOR_PRUEBA"])

    def simular(self, ident, version):
        """Deja la carpeta `<version>`, el enlace `actual` y un ejecutable, como una instalación real."""
        m = self.m.registro()[ident]
        carpeta = os.path.join(self.base, m.get("carpeta") or ident)
        version_dir = os.path.join(carpeta, version)
        os.makedirs(version_dir, exist_ok=True)
        ejecutable = os.path.join(version_dir, m["binario"])
        os.makedirs(os.path.dirname(ejecutable), exist_ok=True)
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)
        enlace = os.path.join(carpeta, "actual")
        if not os.path.lexists(enlace):
            os.symlink(version, enlace)
        return carpeta, ejecutable

    def test_seed_vc_instalada_no_entrega_binario_por_el_veto(self):
        self.assertTrue(self.m.registro()["seed-vc"].get("bloqueo"))
        carpeta, _ = self.simular("seed-vc", "c-51383ef")
        with parches_motores.parchear(self.m, "carpeta", lambda i: os.path.join(self.base, "seed-vc")):
            self.assertIsNone(self.m.binario("seed-vc"))
            self.assertIsNone(self.m.binario_activo("seed-vc"))
            self.assertFalse(self.m.instalado("seed-vc"))
        self.assertTrue(os.path.isdir(carpeta))   # el runtime sigue en disco: no se borra, solo no se ejecuta

    def test_sin_el_veto_el_mismo_runtime_si_entrega_binario(self):
        """El contraste: sin `bloqueo`, el mismo árbol de disco responde. Es el veto, no la ruta, lo que lo impide."""
        _, ejecutable = self.simular("seed-vc", "c-51383ef")
        sin_veto = {k: ({**v, "bloqueo": None} if isinstance(v, dict) else v) for k, v in self.m.registro().items()}
        with parches_motores.parchear(self.m, "registro", lambda: sin_veto), \
                parches_motores.parchear(self.m, "carpeta", lambda i: os.path.join(self.base, "seed-vc")), \
                parches_motores.parchear(self.m, "en_nvme", lambda i: False):
            ruta = self.m.binario("seed-vc")
            self.assertTrue(ruta and os.path.isfile(ruta), ruta)
            # El registro entrega el binario por el enlace «actual»; es el mismo archivo que el de la versión.
            self.assertEqual(os.path.realpath(ruta), os.path.realpath(ejecutable))
            self.assertTrue(self.m.instalado("seed-vc"))


class TestUnicidadDefiniciones(unittest.TestCase):
    def test_solo_hay_una_definicion_de_cada_regla_de_veto(self):
        rutas_modulos = sorted((Path(LIB) / "gestor_modelos").glob("motores*.py"))
        for nombre in ("_vetada", "_aplica_identidad"):
            definiciones = []
            for ruta in rutas_modulos:
                arbol = ast.parse(ruta.read_text(encoding="utf-8"))
                definiciones += [n for n in arbol.body if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef))
                                 and n.name == nombre]
            self.assertEqual(len(definiciones), 1, f"{nombre} tiene {len(definiciones)} definiciones de nivel módulo")


class TestCoherenciaDescripciones(unittest.TestCase):
    def test_comentario_de_migracion_explica_el_reintento(self):
        ruta = Path(LIB) / "gestor_modelos" / "rutas.py"
        texto = ruta.read_text(encoding="utf-8")
        inicio = texto.index("def migrar_agente(")
        fin = texto.find("\ndef ", inicio + 1)
        bloque = texto[inicio:fin]
        comentario = next(linea.strip() for linea in bloque.splitlines() if "Sin launchctl" in linea)
        self.assertIn("no se puede retirar la etiqueta vieja", comentario)
        self.assertIn("se reintentará en la siguiente reconciliación", comentario)
        self.assertLess(bloque.index("return  # Sin launchctl"), bloque.index("plist ="))

    def test_documentacion_y_catalogo_usan_la_resolucion_compartida(self):
        ruta = Path(LIB) / "bin" / "modelos-servicios"
        arbol = ast.parse(ruta.read_text(encoding="utf-8"))
        docstring = ast.get_docstring(arbol) or ""
        self.assertIn("rutas.CATALOGO", docstring)
        catalogo_compartido = any(
            isinstance(n, ast.Assign)
            and any(isinstance(t, ast.Name) and t.id == "CATALOGO" for t in n.targets)
            and isinstance(n.value, ast.Attribute)
            and n.value.attr == "CATALOGO"
            and isinstance(n.value.value, ast.Name)
            and n.value.value.id == "rutas"
            for n in arbol.body
        )
        self.assertTrue(catalogo_compartido, "modelos-servicios debe usar rutas.CATALOGO")



class TestRuedaDelPython(unittest.TestCase):
    """Una rueda compilada solo se ofrece si es la del Python del entorno del motor."""

    @staticmethod
    def elegida(python, *etiquetas):
        ruedas = [{"filename": f"mtplx-3.1.0-{e}.whl", "packagetype": "bdist_wheel", "digests": {"sha256": "a" * 64},
                   "url": "https://files.pythonhosted.org/packages/x.whl"} for e in etiquetas]
        m = {"nombre": "MTPLX", "origen": {"python_binario": python}}
        return motores._rueda_pypi(m, "mtplx", "3.1.0", ruedas)["asset"]

    def test_elige_la_del_python_del_motor(self):
        todas = [f"cp3{v}-cp3{v}-macosx_14_0_arm64" for v in (11, 12, 13)]
        for python, cp in (("3.13", "cp313"), ("3.12", "cp312"), (None, "cp312")):
            self.assertIn(f"-{cp}-", self.elegida(python, *todas))
        with self.assertRaises(motores.SinMotor):
            self.elegida(None, todas[0])

    def test_admite_abi3_y_ruedas_puras(self):
        self.assertIn("abi3", self.elegida(None, "cp39-abi3-macosx_14_0_arm64"))
        self.assertIn("py3-none-any", self.elegida("3.13", "py3-none-any"))


class TestPythonGestionado(unittest.TestCase):
    """Los entornos no dependen del Python del Mac: uv lo instala en el almacén de Brida."""

    def test_ningun_motor_del_registro_nombra_un_python_del_sistema(self):
        pedidos = {i: (m.get("origen") or {}).get("python_binario") for i, m in motores.registro().items()}
        self.assertEqual({i: p for i, p in pedidos.items() if p and not re.fullmatch(r"3\.\d+", p)}, {})
        self.assertRegex(motores.PYTHON_ENTORNOS, r"\A3\.\d+\Z")

    def test_el_entorno_de_instalacion_solo_admite_el_gestionado(self):
        for raiz in (None, tempfile.mkdtemp(dir=os.environ["GESTOR_PRUEBA"])):
            env = motores.entorno_instalacion(raiz)
            self.assertEqual(env["UV_PYTHON_PREFERENCE"], "only-managed")
            self.assertEqual(env["UV_NO_CONFIG"], "1")
            self.assertEqual(env["UV_PYTHON_INSTALL_DIR"], os.path.join(rutas.RUNTIMES, "uv-python"))

    def test_instala_el_python_solo_si_falta(self):
        for hay in (True, False):
            ordenes = []

            def correr(orden, timeout=0):
                ordenes.append(orden[1:3])
                if orden[2] == "find" and not hay and len(ordenes) == 1:
                    raise motores.SinMotor("no hay ninguno")
                return "/almacen/uv-python/cpython/bin/python3.12\n"
            with parches_motores.parchear(motores, "_uv", return_value="/app/uv"), \
                 parches_motores.parchear(motores, "_correr", side_effect=correr):
                self.assertEqual(motores.python_gestionado(), "/almacen/uv-python/cpython/bin/python3.12")
            busca = ["python", "find"]
            self.assertEqual(ordenes, [busca] if hay else [busca, ["python", "install"], busca])


if __name__ == "__main__":
    unittest.main()
