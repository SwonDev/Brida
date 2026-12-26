"""Contrato de Phonon en mlx-audio: inventario, selección, catálogo y carga local sin red ni pesos reales."""
from __future__ import annotations

import json
import io
import math
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import descargas, generar, hf, motores, rutas  # noqa: E402
from gestor_modelos.pruebas import casos_deteccion as banco   # noqa: E402

REPO_45 = "gradium/phonon-4.5m-en-9voices"
REPO_13 = "gradium/phonon-13.3m-en"
REPO_ES = "gradium/phonon-40m-es"
REPO_MULTI = "gradium/phonon-40m-multilingual"
REV = "a" * 40
VOCES_45 = ["Tilly", "Reuben", "Sterling", "Russell", "Toby", "Harper", "Marlowe", "Brooklyn", "Freya"]
VOCES_CONFIG = ["Nadia", "Vera"]
IDIOMAS = {
    REPO_45: ["en"],
    REPO_13: ["en"],
    REPO_ES: ["es"],
    REPO_MULTI: ["en", "fr", "de", "es", "pt"],
}
NOMBRES_IDIOMAS = {
    REPO_45: {"es": ["inglés"], "en": ["english"], "zh": ["英语"]},
    REPO_13: {"es": ["inglés"], "en": ["english"], "zh": ["英语"]},
    REPO_ES: {"es": ["español"], "en": ["spanish"], "zh": ["西班牙语"]},
    REPO_MULTI: {
        "es": ["inglés", "francés", "alemán", "español", "portugués"],
        "en": ["english", "french", "german", "spanish", "portuguese"],
        "zh": ["英语", "法语", "德语", "西班牙语", "葡萄牙语"],
    },
}
CANARIO = "Phonon genera voz local sin una conexión de red."


class TestPhonon(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.raiz = tempfile.mkdtemp(prefix="b20-phonon-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(__import__("shutil").rmtree, self.raiz, True)
        self.hub = os.path.join(self.raiz, "hub")
        for nombre, subdir in (("IMAGEN", "imagen"), ("GENERACIONES", "generaciones"),
                               ("COMFYUI", "comfyui"), ("HF_HUB", "hub")):
            patch = mock.patch.object(rutas, nombre, os.path.join(self.raiz, subdir))
            patch.start()
            self.addCleanup(patch.stop)
        os.makedirs(self.hub, exist_ok=True)
        for repo in IDIOMAS:
            self._snapshot(repo)

    def _snapshot(self, repo: str) -> dict:
        carpeta = "models--" + repo.replace("/", "--")
        snap = os.path.join(self.hub, carpeta, "snapshots", REV)
        os.makedirs(snap, exist_ok=True)
        config = {"model_type": "gradium_phonon_tts"}
        if repo == REPO_45:
            config["voice_name"] = {"Vera": 1, "Nadia": 0}
        Path(snap, "config.json").write_text(json.dumps(config), encoding="utf-8")
        Path(snap, "model.safetensors").write_bytes(banco.pesos("x.safetensors", b"model-dummy"))
        if repo != REPO_45:
            Path(snap, "default-voice.safetensors").write_bytes(banco.pesos("x.safetensors", b"voice-dummy"))
        return {"id": f"hf:{repo}@{REV}", "revision": REV}

    def _validar(self, modelo: dict) -> tuple[dict, dict, dict]:
        datos = {
            "version_contrato": 1,
            "tipo": "audio_voz",
            "modo": "tts",
            "motor_id": "mlx-audio",
            "plantilla": {"id": "phonon-tts", "version": 1},
            "modelo": modelo,
            "prompt": CANARIO,
            "negativo": "",
            "parametros": {},
        }
        return generar.validar(datos)

    def test_catalogo_cubre_los_cuatro_modelos_y_localiza_el_aviso_de_licencia(self):
        catalogo = motores.registro()["mlx-audio"]["modelos_conocidos"]
        filas = {fila["repo"]: fila for fila in catalogo}
        self.assertTrue({REPO_45, REPO_13, REPO_ES, REPO_MULTI} <= set(filas))
        for repo, idiomas in IDIOMAS.items():
            fila = filas[repo]
            self.assertEqual(fila["modalidad"], "audio_voz")
            self.assertEqual(fila["licencia"], "CC BY-NC 4.0")
            descripciones = fila["descripcion"]
            self.assertEqual(set(descripciones), {"es", "en", "zh"})
            self.assertTrue(all(descripciones[lengua].strip() for lengua in ("es", "en", "zh")))
            for descripcion in descripciones.values():
                self.assertIn("CC BY-NC 4.0", descripcion)
            self.assertIn("no comercial", descripciones["es"].lower())
            self.assertIn("non-commercial", descripciones["en"].lower())
            self.assertIn("非商业", descripciones["zh"])
            for lengua, nombres in NOMBRES_IDIOMAS[repo].items():
                texto = fila["descripcion"][lengua].lower()
                for nombre in nombres:
                    self.assertIn(nombre, texto)

    def _fixture_api(self, repo: str) -> dict:
        nombre = repo.split("/", 1)[1]
        datos = json.loads((Path(__file__).parent / "fixtures" / "phonon-api" / f"{nombre}.json")
                           .read_text(encoding="utf-8"))
        with (mock.patch.object(hf, "_json", return_value=datos),
              mock.patch.object(hf, "_plantilla_chat", return_value=None)):
            return hf.info_modelo(repo, datos["sha"], None)

    def test_clasifica_los_cuatro_metadatos_reales_de_hf_aunque_incluyan_gguf(self):
        for repo in IDIOMAS:
            with self.subTest(repo=repo):
                info = self._fixture_api(repo)
                self.assertEqual(info["gated"], "auto")
                self.assertEqual(info["pipeline_tag"], "text-to-speech")
                self.assertTrue(any(a["ruta"].endswith(".gguf") for a in info["archivos"]))
                resultado = hf.clasificar(info)
                self.assertEqual((resultado["formato"], resultado["tipo"]), ("audio-mlx", "audio"))

    def test_chat_gguf_sigue_clasificandose_como_gguf(self):
        resultado = hf.clasificar({
            "repo": "org/chat-gguf",
            "archivos": [{"ruta": "chat-q4.gguf", "tam": 10}],
            "tags": ["gguf"], "library_name": "transformers", "pipeline_tag": "text-generation",
            "config": {"model_type": "llama"},
        })
        self.assertEqual((resultado["formato"], resultado["tipo"]), ("gguf", "chat"))

    def test_kokoro_gguf_conserva_la_clasificacion_de_main(self):
        resultado = hf.clasificar({
            "repo": "hexgrad/Kokoro-82M",
            "archivos": [{"ruta": "kokoro-q4_k_m.gguf", "tam": 1}],
            "tags": ["mlx"], "library_name": "mlx", "pipeline_tag": "text-to-speech",
            "config": {"model_type": "kokoro"},
        })
        self.assertEqual(resultado, {
            "formato": "gguf", "motivo": "contiene archivos .gguf", "tipo": "otro", "vision": False,
            "catalogada": True,
        })

    def test_etiqueta_phonon_prioriza_audio_mlx_sin_model_type(self):
        resultado = hf.clasificar({
            "repo": "gradium/phonon-etiqueta",
            "archivos": [{"ruta": "model.gguf", "tam": 1}],
            "tags": ["phonon"], "library_name": "transformers", "pipeline_tag": "text-to-speech",
            "config": {},
        })
        self.assertEqual((resultado["formato"], resultado["tipo"]), ("audio-mlx", "audio"))

    def test_pesos_fijados_coinciden_con_metadata_publica_y_excluyen_gguf(self):
        motor = motores.registro()["mlx-audio"]
        filas = {fila["repo"]: fila for fila in motor["modelos_conocidos"]}
        bloques = {bloque["repo"]: bloque for bloque in motor["pesos"]
                   if bloque.get("catalogo_modelo") and bloque["repo"].startswith("gradium/")}
        self.assertEqual(set(IDIOMAS), set(bloques))
        usados_por_mlx_audio = {
            REPO_45: {"config.json", "model.safetensors", "tokenizer.json", "tokenizer.model"},
            REPO_13: {"config.json", "model.safetensors", "default-voice.safetensors", "tokenizer.5.0.0.json",
                      "tokenizer.json", "tokenizer.model"},
            REPO_ES: {"config.json", "model.safetensors", "default-voice.safetensors", "tokenizer.5.0.0.json",
                      "tokenizer.json", "tokenizer.model"},
            REPO_MULTI: {"config.json", "model.safetensors", "default-voice.safetensors", "tokenizer.5.0.0.json",
                         "tokenizer.json", "tokenizer.model"},
        }
        for repo in IDIOMAS:
            api = json.loads((Path(__file__).parent / "fixtures" / "phonon-api" / f"{repo.split('/', 1)[1]}.json")
                             .read_text(encoding="utf-8"))
            bloque = bloques[repo]
            self.assertEqual((bloque["commit"], filas[repo]["revision"]), (api["sha"], api["sha"]))
            self.assertEqual(api["modelId"], repo)
            self.assertEqual(api["gated"], "auto")
            self.assertNotIn(".gguf", " ".join(a["ruta"] for a in bloque["archivos"]).lower())
            self.assertEqual({a["ruta"] for a in bloque["archivos"]}, usados_por_mlx_audio[repo])
            archivos_api = {a["rfilename"]: a for a in api["siblings"]}
            for archivo in bloque["archivos"]:
                remoto = archivos_api[archivo["ruta"]]
                self.assertEqual(archivo["bytes"], remoto["size"])
                if remoto.get("lfs"):
                    self.assertRegex(archivo["sha256"], r"^[0-9a-f]{64}$")
                    self.assertEqual(archivo["sha256"], remoto["lfs"]["sha256"])
                else:
                    self.assertEqual(archivo["git_oid"], remoto["blobId"])

    def test_denegacion_gated_403_explica_condiciones_y_revierte_descarga(self):
        datos = json.loads((Path(__file__).parent / "fixtures" / "phonon-api" / "phonon-4.5m-en-9voices.json")
                           .read_text(encoding="utf-8"))
        info = self._fixture_api(REPO_45)
        primero = next(a for a in info["archivos"] if a["ruta"] == "config.json")
        llamadas = []

        class RespuestaRango(io.BytesIO):
            def __init__(self, contenido):
                super().__init__(contenido)
                self.status = 206
                self.headers = {"Content-Range": f"bytes 0-{len(contenido) - 1}/{len(contenido)}"}

        def abrir_falso(*args, **kwargs):
            if not llamadas:
                llamadas.append("config.json")
                return RespuestaRango(b"x" * int(primero["tam"]))
            self.assertEqual(llamadas, ["config.json"])
            blob = Path(self.hub, "models--gradium--phonon-4.5m-en-9voices", "blobs", primero["git_oid"])
            self.assertTrue(blob.is_file(), "el primer archivo debe estar publicado antes del 403 del segundo")
            llamadas.append("403")
            raise hf.AccesoDenegado("Hugging Face deniega el acceso (403)", 403)

        # La preparación común crea snapshots señuelo para inventario; este caso parte de un modelo ausente.
        repo_cache = Path(self.hub, "models--gradium--phonon-4.5m-en-9voices")
        shutil.rmtree(repo_cache)
        ruta_estado = Path(self.raiz, "estado")
        os.makedirs(ruta_estado, exist_ok=True)
        for nombre, destino in (("COLA", ruta_estado / "descargas.json"),
                                ("ESCRITURA", ruta_estado / "descargas.lock"),
                                ("REGISTRO", ruta_estado / "descargas.log"),
                                ("LICENCIAS_MODELOS", ruta_estado / "licencias.json")):
            patch = mock.patch.object(descargas, nombre, str(destino))
            patch.start()
            self.addCleanup(patch.stop)
        with (
            mock.patch.object(descargas.hardware, "perfil", return_value={}),
            mock.patch.object(descargas.credenciales, "leer", return_value=None),
            mock.patch.object(descargas, "_espacio"),
            mock.patch.object(descargas, "_sincronizar_registro"),
            mock.patch.object(descargas, "_log"),
            mock.patch.object(rutas, "exigir_nvme"),
            mock.patch.object(rutas, "dentro_nvme", return_value=True),
            mock.patch.object(hf, "info_modelo", return_value=info),
            mock.patch.object(hf, "_python_hf", return_value=sys.executable),
            mock.patch.object(hf, "git_oid_archivo", return_value=primero["git_oid"]),
            mock.patch.object(hf, "abrir", side_effect=abrir_falso),
            mock.patch("gestor_modelos.rangos.CONEXIONES", 1),
            mock.patch("gestor_modelos.rangos.REINTENTOS", 1),
            mock.patch("gestor_modelos.espacio.comprobar"),
            mock.patch("gestor_modelos.indice_instalados.anotar_hf") as anotar,
        ):
            plan = descargas.preparar({"origen": "hf", "repo": REPO_45})
            self.assertEqual(plan["sha"], datos["sha"])
            self.assertEqual(plan["clasificacion"]["formato"], "pesos-motor")
            self.assertFalse(any(r.lower().endswith(".gguf") for r in plan["plan"]["archivos"]))
            descargas.encolar({"origen": "hf", "repo": REPO_45})
            self.assertEqual(descargas.trabajar(), 0)
            self.assertEqual(llamadas, ["config.json", "403"])
            fila = descargas.cola()[0]
            self.assertEqual(fila["estado"], "fallo")
            self.assertIn("condiciones del modelo", fila["mensaje"])
            self.assertIn(f"https://huggingface.co/{REPO_45}", fila["mensaje"])
            self.assertIn("no quedó instalado", fila["mensaje"])
            anotar.assert_not_called()
        self.assertFalse(repo_cache.exists())
        self.assertEqual(list(Path(self.hub).rglob("*.parcial")), [])
        self.assertEqual(list(Path(self.hub).rglob("*.parcial.json")), [])

    def test_inventario_y_receta_tts_de_snapshot_local(self):
        recursos = {r["nombre"]: r for r in generar.recursos_audio(self.hub)}
        self.assertEqual(set(IDIOMAS), set(recursos))
        for repo, idiomas in IDIOMAS.items():
            recurso = recursos[repo]
            self.assertEqual((recurso["motor"], recurso["familia"], recurso["idiomas"]),
                             ("mlx-audio", "gradium_phonon_tts", idiomas))
            self.assertEqual(recurso["voces"], VOCES_CONFIG if repo == REPO_45 else ["default"])

        receta, plantilla, recurso = self._validar({"id": f"hf:{REPO_45}@{REV}", "revision": REV})
        self.assertEqual((plantilla["id"], recurso["familia"]), ("phonon-tts", "gradium_phonon_tts"))
        self.assertEqual(receta["parametros"]["voz"], "Nadia")
        self.assertNotIn("idioma", receta["parametros"])
        multi, _, _ = self._validar({"id": f"hf:{REPO_MULTI}@{REV}", "revision": REV})
        self.assertEqual(multi["parametros"]["voz"], "default")

    def test_voces_45m_usan_respaldo_fijo_solo_si_falta_voice_name_en_config(self):
        snap = Path(self.hub, "models--gradium--phonon-4.5m-en-9voices", "snapshots", REV)
        Path(snap, "config.json").write_text(json.dumps({"model_type": "gradium_phonon_tts"}), encoding="utf-8")
        recurso = next(r for r in generar.recursos_audio(self.hub) if r["nombre"] == REPO_45)
        self.assertEqual(recurso["voces"], VOCES_45)

    def test_se_rechaza_una_voz_que_el_modelo_no_declara(self):
        datos = {
            "version_contrato": 1, "tipo": "audio_voz", "modo": "tts", "motor_id": "mlx-audio",
            "plantilla": {"id": "phonon-tts", "version": 1},
            "modelo": {"id": f"hf:{REPO_45}@{REV}", "revision": REV},
            "prompt": CANARIO, "negativo": "", "parametros": {"voz": "voz-inventada"},
        }
        with self.assertRaises(generar.ErrorEntrada) as error:
            generar.validar(datos)
        self.assertEqual(error.exception.codigo, "entrada")

    def test_el_modelo_predeterminado_del_asistente_no_cambia(self):
        tts = motores.registro()["mlx-audio"]["modelos_recomendados"]["tts"]
        self.assertEqual(tts["defecto"], "mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-bf16")

    def test_ejecutor_carga_phonon_offline_y_pasa_solo_la_voz_admitida_por_la_api(self):
        base = os.path.join(self.raiz, "ejecutor")
        falso = os.path.join(base, "falso")
        modelo = os.path.join(base, "modelo")
        salida = os.path.join(base, "salida")
        os.makedirs(os.path.join(falso, "mlx"), exist_ok=True)
        os.makedirs(os.path.join(falso, "mlx_audio", "tts"), exist_ok=True)
        os.makedirs(modelo, exist_ok=True)
        os.makedirs(salida, exist_ok=True)
        traza = os.path.join(base, "traza.json")
        Path(falso, "numpy.py").write_text(
            "class Array(list):\n"
            " @property\n def size(self): return len(self)\n"
            "float32 = 'float32'\n"
            "def array(valores, dtype=None): return Array(valores)\n"
            "def concatenate(grupos): return Array(x for grupo in grupos for x in grupo)\n"
            "def ones(n, dtype=None): return Array([1] * n)\n", encoding="utf-8")
        Path(falso, "mlx", "__init__.py").write_text("from . import core\n", encoding="utf-8")
        Path(falso, "mlx", "core.py").write_text(
            "class _Random:\n def seed(self, _): pass\n"
            "random = _Random()\n"
            "def reset_peak_memory(): pass\n"
            "def get_peak_memory(): return 100\n", encoding="utf-8")
        Path(falso, "mlx_audio", "__init__.py").write_text("", encoding="utf-8")
        Path(falso, "mlx_audio", "audio_io.py").write_text(
            "def write(ruta, audio, sr, format='wav'):\n open(ruta, 'wb').write(b'RIFF')\n", encoding="utf-8")
        Path(falso, "mlx_audio", "tts", "__init__.py").write_text("", encoding="utf-8")
        Path(falso, "mlx_audio", "tts", "utils.py").write_text(
            "import json, os, time, numpy as np\nfrom pathlib import Path\n"
            "from types import SimpleNamespace\n"
            "def load_model(ruta, model_type=None):\n"
            " cache = Path.home() / '.cache' / 'mlx_audio' / 'pocket_tts'\n"
            " cache.mkdir(parents=True, exist_ok=True)\n"
            " (cache / 'cache-probe').write_text('almacenamiento de Brida')\n"
            " time.sleep(0.06)\n"
            f" open(os.environ['PHONON_TRACE'], 'w').write(json.dumps({{'model_type': model_type, 'ruta': ruta}}))\n"
            " class Modelo:\n"
            "  def generate(self, **opciones):\n"
            f"   traza = json.load(open(os.environ['PHONON_TRACE']))\n"
            "   traza['opciones'] = opciones\n"
            f"   open(os.environ['PHONON_TRACE'], 'w').write(json.dumps(traza))\n"
            "   yield SimpleNamespace(audio=np.ones(240, dtype=np.float32), sample_rate=24000)\n"
            " return Modelo()\n", encoding="utf-8")
        receta = {
            "modo": "tts", "familia": "gradium_phonon_tts", "modelo_ruta": modelo, "salida": salida,
            "texto": "Hello from Phonon.", "voz": "Harper", "idioma": "en", "velocidad": 1.7,
            "temperatura": None, "seed": None,
        }
        codigo = "import runpy,sys; sys.path.insert(0,sys.argv[1]); runpy.run_path(sys.argv[2],run_name='__main__')"
        entorno_voz = generar.entorno_mlx_audio(os.path.join(rutas.GENERACIONES, ".mlx-audio"),
                                                binario=sys.executable)
        env = {k: entorno_voz[k] for k in ("PATH", "HOME", "XDG_CACHE_HOME", "HF_HOME", "HF_HUB_CACHE",
                                           "HF_XET_CACHE", "HF_ASSETS_CACHE") if k in entorno_voz}
        env.update({"HF_HUB_OFFLINE": "1", "PHONON_TRACE": traza})
        proc = subprocess.run(
            [sys.executable, "-c", codigo, falso, str(Path(LIB, "gestor_modelos", "voz_ejecutor.py"))],
            input=json.dumps(receta), text=True, capture_output=True, cwd=base, timeout=30,
            env=env,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        eventos = [json.loads(linea) for linea in proc.stdout.splitlines() if linea.startswith("{")]
        hecho = next((evento for evento in eventos if evento.get("evento") == "hecho"), None)
        self.assertIsNotNone(hecho, proc.stdout)
        self.assertIn("tiempo_primer_audio_s", hecho["metricas"])
        ttfa = hecho["metricas"]["tiempo_primer_audio_s"]
        self.assertIsInstance(ttfa, (int, float))
        self.assertTrue(math.isfinite(ttfa))
        self.assertGreaterEqual(ttfa, 0.05)
        traza_final = json.loads(Path(traza).read_text(encoding="utf-8"))
        self.assertEqual(traza_final["model_type"], "gradium_phonon_tts")
        self.assertEqual(traza_final["opciones"], {"text": "Hello from Phonon.", "verbose": False, "voice": "Harper"})
        self.assertTrue(os.path.isfile(os.path.join(salida, "salida.wav")))
        cache_sentinel = Path(entorno_voz["HOME"], ".cache", "mlx_audio", "pocket_tts", "cache-probe")
        self.assertTrue(cache_sentinel.is_file())
        self.assertEqual(os.path.commonpath((str(cache_sentinel.resolve()), str(Path(rutas.GENERACIONES).resolve()))),
                         str(Path(rutas.GENERACIONES).resolve()))
        self.assertEqual(entorno_voz["HF_HUB_CACHE"], rutas.HF_HUB)
        self.assertFalse((Path(os.environ["HOME"]) / ".cache" / "mlx_audio").exists())

