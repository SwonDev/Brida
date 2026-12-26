"""Pruebas focales de Parakeet MLX y su comparación con Whisper (MLX), sin descargas.

El doble de `parakeet_mlx` se inyecta **desde la prueba** con `runpy` (no hay hueco de pruebas en el ejecutor de
producción). Nada descarga pesos ni llama a la red; el corpus sale del TTS del sistema (`say`/`afconvert`), que no es
un motor de Brida.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import wave
from pathlib import Path
from unittest import mock

from gestor_modelos import base_instalacion, comparativa_stt, generar, generar_ejecutores, motores, rutas
from gestor_modelos.pruebas import casos_deteccion as banco
from gestor_modelos.pruebas import _parches_motores as parches_motores

REV = "ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15"
REPO = "mlx-community/parakeet-tdt-0.6b-v3"
AUDIO_S = 3.0


def _wav(ruta: str, segundos: float = AUDIO_S, muestreo: int = 16000) -> None:
    with wave.open(ruta, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(muestreo)
        w.writeframes(b"\x00\x00" * int(muestreo * segundos))


def _doble_parakeet(
    base: str, *, carga_s: float = 0.0, gen_s: float = 0.0, error_carga: bool = False, error_transcribir: bool = False
) -> str:
    """Paquete `parakeet_mlx` de prueba. Guarda los kwargs de `transcribe` en `base/kwargs.txt`."""
    pkg = Path(base, "parakeet_mlx")
    pkg.mkdir(parents=True, exist_ok=True)
    marca = str(Path(base, "kwargs.txt"))
    entorno = str(Path(base, "entorno.txt"))
    Path(pkg, "__init__.py").write_text(
        "import os, time\n"
        "from types import SimpleNamespace\n"
        f"CARGA={carga_s!r}\n"
        f"GEN={gen_s!r}\n"
        f"ERROR_CARGA={error_carga!r}\n"
        f"ERROR_GEN={error_transcribir!r}\n"
        f"MARCA={marca!r}\n"
        f"ENTORNO={entorno!r}\n"
        "open(ENTORNO, 'w').write(os.environ.get('HF_HUB_OFFLINE', '') + '|' + "
        "os.environ.get('PARAKEET_CACHE_DIR', ''))\n"
        "class _Modelo:\n"
        "    def __init__(self, ruta): self.ruta = ruta\n"
        "    def transcribe(self, audio, chunk_duration=None, overlap_duration=None):\n"
        "        open(MARCA, 'w').write(f'{chunk_duration},{overlap_duration}')\n"
        "        time.sleep(GEN)\n"
        "        if ERROR_GEN: raise RuntimeError('fallo de inferencia')\n"
        "        return SimpleNamespace(text='La brida azul cruza el río.', sentences=[\n"
        "            SimpleNamespace(text='La brida azul', start=0.0, end=1.4),\n"
        "            SimpleNamespace(text='cruza el río.', start=1.4, end=2.9)])\n"
        "def from_pretrained(ruta, cache_dir=None):\n"
        "    time.sleep(CARGA)\n"
        "    if ERROR_CARGA: raise RuntimeError('safetensors corrupto')\n"
        "    return _Modelo(ruta)\n",
        encoding="utf-8",
    )
    return base


def _snapshot() -> str:
    snap = os.path.join(rutas.HF_HUB, "models--" + REPO.replace("/", "--"), "snapshots", REV)
    os.makedirs(snap, exist_ok=True)
    Path(snap, "config.json").write_text(
        json.dumps(
            {
                "target": "nemo.collections.asr.models.rnnt_bpe_models.EncDecRNNTBPEModel",
                "model_defaults": {"tdt_durations": [0.1, 0.2]},
            }
        ),
        encoding="utf-8",
    )
    Path(snap, "model.safetensors").write_bytes(banco.pesos("x.safetensors"))
    return snap


class _Trabajo:
    jid = "r418"
    meta = {"carpeta": ""}

    def __init__(self, cancelado_desde: int | None = None):
        self.llamadas = 0
        self.cancelado_desde = cancelado_desde
        self.metricas_motor = {}

    def publicar(self, **_kw):
        return None

    def marca(self, *_a, **_kw):
        return None

    def cancelado(self) -> bool:
        self.llamadas += 1
        return self.cancelado_desde is not None and self.llamadas >= self.cancelado_desde


class EjecutorParakeetTests(unittest.TestCase):
    def setUp(self):
        self.base = tempfile.mkdtemp(prefix="r418-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.base, True)
        self.snap = _snapshot()
        self.audio = os.path.join(self.base, "audio.wav")
        _wav(self.audio)
        self.salida = os.path.join(self.base, "salida")
        os.makedirs(self.salida)

    def _ejecutar(self, receta: dict, doble: str | None = None) -> subprocess.CompletedProcess:
        """Lanza el ejecutor con el doble en sys.path desde el código de la prueba, sin hook de producción."""
        doble = doble or _doble_parakeet(self.base)
        codigo = (
            "import runpy, sys; "
            f"sys.path.insert(0, {doble!r}); "
            f"runpy.run_path({comparativa_stt.EJECUTOR!r}, run_name='__main__')"
        )
        env = {**os.environ, "HF_HUB_OFFLINE": "1"}
        return subprocess.run(
            [sys.executable, "-I", "-c", codigo],
            input=json.dumps(receta),
            text=True,
            capture_output=True,
            env=env,
            cwd=self.salida,
            timeout=120,
        )

    def _hecho(self, stdout: str) -> dict:
        return json.loads([linea for linea in stdout.splitlines() if '"hecho"' in linea][-1])

    def test_transcribe_con_segmentos_troceado_y_metricas_honestas(self):
        _doble_parakeet(self.base, carga_s=0.15, gen_s=0.35)
        r = self._ejecutar(
            {
                "modelo": "otro/repo",
                "modelo_ruta": self.snap,
                "audio": self.audio,
                "salida": self.salida,
                "cache_dir": rutas.HF_HUB,
            },
            doble=self.base,
        )
        self.assertEqual(r.returncode, 0, r.stderr[-1000:])
        datos = json.loads(Path(self.salida, "transcripcion.json").read_text())
        self.assertEqual(datos["texto"], "La brida azul cruza el río.")
        self.assertIsNone(datos["idioma"], "no se inventa un idioma que el modelo no dio")
        self.assertEqual([s["inicio"] for s in datos["segmentos"]], sorted(s["inicio"] for s in datos["segmentos"]))
        for segmento in datos["segmentos"]:
            self.assertEqual(set(segmento), {"inicio", "fin", "texto"}, "sin claves duplicadas")
        self.assertEqual(datos["segmentos"][0]["inicio"], 0.0)
        self.assertEqual(datos["segmentos"][-1]["fin"], 2.9)
        self.assertTrue(Path(self.salida, "transcripcion.txt").is_file())
        hecho = self._hecho(r.stdout)
        self.assertEqual(hecho["metricas"]["segmentos"], 2)
        self.assertEqual(hecho["metricas"]["modelo"], "otro/repo")
        self.assertGreater(hecho["metricas"]["factor_tiempo_real"], 0)
        self.assertLess(hecho["metricas"]["carga_s"], 0.30, "carga_s no suma la generación")
        self.assertGreaterEqual(hecho["metricas"]["generacion_s"], 0.25)
        self.assertEqual(Path(self.base, "kwargs.txt").read_text(), "120,15", "trocea como el CLI")
        entorno = Path(self.base, "entorno.txt").read_text().split("|")
        self.assertEqual(entorno[0], "1", "el ejecutor arranca con HF_HUB_OFFLINE=1")
        self.assertEqual(entorno[1], rutas.HF_HUB, "la caché de Parakeet va a la raíz de datos de Brida")

    def test_receta_invalida_es_error_tipado_sin_lanzar(self):
        r = self._ejecutar({"modelo_ruta": "/no/existe", "audio": self.audio, "salida": self.salida})
        self.assertEqual(r.returncode, 2)
        self.assertIn('"codigo": "entrada"', r.stdout)

    def test_audio_sin_texto_es_un_error_de_salida(self):
        doble = _doble_parakeet(self.base)
        Path(doble, "parakeet_mlx", "__init__.py").write_text(
            "from types import SimpleNamespace\n"
            "def from_pretrained(ruta, cache_dir=None): return SimpleNamespace(transcribe=lambda *a, **k: "
            "SimpleNamespace(text='', sentences=[]))\n",
            encoding="utf-8",
        )
        r = self._ejecutar({"modelo_ruta": self.snap, "audio": self.audio, "salida": self.salida}, doble=doble)
        self.assertEqual(r.returncode, 1)
        self.assertIn('"codigo": "salida"', r.stdout)

    def test_runtime_error_al_cargar_es_error_de_modelo(self):
        doble = _doble_parakeet(self.base, error_carga=True)
        r = self._ejecutar({"modelo_ruta": self.snap, "audio": self.audio, "salida": self.salida}, doble=doble)
        self.assertEqual(r.returncode, 1)
        self.assertIn('"codigo": "modelo"', r.stdout)

    def test_runtime_error_al_transcribir_es_error_de_ejecucion(self):
        doble = _doble_parakeet(self.base, error_transcribir=True)
        r = self._ejecutar({"modelo_ruta": self.snap, "audio": self.audio, "salida": self.salida}, doble=doble)
        self.assertEqual(r.returncode, 1)
        self.assertIn('"codigo": "ejecucion"', r.stdout)

    def test_sin_hueco_de_pruebas_en_el_ejecutor_de_produccion(self):
        fuente = Path(comparativa_stt.EJECUTOR).read_text()
        self.assertNotIn("PARAKEET_PRUEBA_DIR", fuente)
        self.assertNotIn("sys.path.insert", fuente)


class RegistroYContratoTests(unittest.TestCase):
    def test_plantilla_publicada_con_motor_y_familia_propios(self):
        p = generar.plantillas()[("parakeet-stt", 1)]
        self.assertEqual((p["motor"], p["modo"], p["familias"]), ("parakeet-mlx", "stt", ["parakeet"]))
        self.assertEqual(p["nombre"], "Parakeet MLX")
        self.assertEqual(p["entradas_requeridas"], ["audio"])

    def test_recursos_audio_reconoce_la_instantanea_de_parakeet(self):
        _snapshot()
        recursos = generar.recursos_audio(rutas.HF_HUB)
        r = next((x for x in recursos if x["motor"] == "parakeet-mlx"), None)
        self.assertIsNotNone(r)
        self.assertEqual((r["familia"], r["revision"]), ("parakeet", REV))
        self.assertEqual(r["id"], f"hf:{REPO}@{REV}")
        self.assertTrue(generar._modelo_sirve_para(r, generar.plantillas()[("parakeet-stt", 1)]))

    def test_contrato_publica_la_comparativa_sin_inventar_cifras(self):
        contrato = generar.recursos_contrato()
        self.assertEqual(contrato["error"], None, contrato.get("error"))
        self.assertIn("comparativa_stt", contrato)
        self.assertEqual(contrato["comparativa_stt"]["estado"], "pendiente")
        self.assertEqual(contrato["comparativa_stt"]["limite"], comparativa_stt.LIMITE_ESTADISTICO)
        plantilla = next(p for p in contrato["plantillas"] if p["id"] == "parakeet-stt")
        self.assertEqual(plantilla["nombre"], "Parakeet MLX")

    def test_la_ayuda_del_registro_es_la_de_typer(self):
        """`espera_ayuda` debe ser «Usage:» y la validación del registro debe aceptarla."""
        binario = os.path.join(os.environ["GESTOR_PRUEBA"], "parakeet-mlx-ayuda")
        Path(binario).write_text("#!/bin/sh\necho 'Usage: parakeet-mlx [OPTIONS]'\nexit 2\n", encoding="utf-8")
        os.chmod(binario, 0o755)
        entrada = {"binario": "parakeet-mlx", "origen": {"tipo": "pypi", "espera_ayuda": "Usage:"}}
        motores._ayuda(entrada, os.path.dirname(binario), binario)  # no lanza
        with self.assertRaises(motores.SinMotor):
            motores._ayuda(
                {**entrada, "origen": {**entrada["origen"], "espera_ayuda": "usage:"}},
                os.path.dirname(binario),
                binario,
            )
        # Integrada, manda la entrada del registro; antes, el alta viaja en `motores.json.diff` junto al borrador.
        aqui = Path(__file__).resolve()
        registrada = json.loads((aqui.parents[1] / "motores.json").read_text(encoding="utf-8")).get("parakeet-mlx")
        if registrada:
            self.assertEqual(registrada["origen"]["espera_ayuda"], "Usage:")
        else:
            diff = (aqui.parents[3] / "motores.json.diff").read_text(encoding="utf-8")
            self.assertIn('"espera_ayuda": "Usage:"', diff)

    def test_el_adaptador_pasa_el_modelo_local_el_plazo_y_las_cachas(self):
        snap = _snapshot()
        bin_dir = tempfile.mkdtemp(prefix="r418-venv-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, bin_dir, True)
        Path(bin_dir, "python").write_text("", encoding="utf-8")
        receta = {
            "modelo": {"id": f"hf:{REPO}@{REV}", "revision": REV},
            "entradas": [{"rol": "audio"}],
            "modo": "stt",
            "parametros": {},
        }
        visto = {}

        def lanzar(trabajo, python, ejecutor, ej, env, carpeta, receta, paso, *, plazo_s=None):
            visto.update(python=python, ejecutor=ejecutor, ej=ej, env=env, paso=paso, plazo=plazo_s)
            return [{"ruta": os.path.join(carpeta, "transcripcion.json"), "mime": "application/json"}]

        with (
            parches_motores.parchear(motores, "binario", return_value=os.path.join(bin_dir, "parakeet-mlx")),
            mock.patch.object(generar_ejecutores, "_requiere_motor"),
            mock.patch.object(generar_ejecutores, "_copiar_entradas", return_value={"audio": "audio.wav"}),
            mock.patch.object(generar_ejecutores, "_lanzar_ejecutor", side_effect=lanzar),
        ):
            salida = generar._parakeet(_Trabajo(), receta, {}, os.path.dirname(snap))
        self.assertEqual(visto["ejecutor"], comparativa_stt.EJECUTOR)
        self.assertEqual(visto["ej"]["modelo_ruta"], snap)
        self.assertEqual(visto["ej"]["modelo"], REPO)
        self.assertEqual(visto["env"]["PARAKEET_CACHE_DIR"], rutas.HF_HUB)
        self.assertEqual(visto["env"]["HF_HUB_OFFLINE"], "1")
        self.assertIsNotNone(visto["plazo"])
        self.assertGreater(visto["plazo"], 0)
        self.assertEqual(salida[0]["mime"], "application/json")

    def test_el_adaptador_instala_ffmpeg_antes_de_lanzar_y_dice_si_no_puede(self):
        sin_red = base_instalacion.ErrorPieza("red", "ffmpeg")
        with (
            mock.patch.object(base_instalacion, "asegurar", side_effect=sin_red) as asegurar,
            parches_motores.parchear(motores, "binario", return_value="/tmp/venv/bin/parakeet-mlx"),
            parches_motores.parchear(motores, "registro", return_value={"parakeet-mlx": {"origen": {"requiere": ["ffmpeg"]}}}),
            mock.patch.object(os.path, "isfile", return_value=True),
            mock.patch.object(generar_ejecutores, "_copiar_entradas", return_value={"audio": "audio.wav"}),
            mock.patch.object(generar_ejecutores, "_lanzar_ejecutor", side_effect=AssertionError("sin ffmpeg no se lanza")),
        ):
            with self.assertRaises(RuntimeError) as c:
                generar._parakeet(_Trabajo(), {"modelo": {"id": f"hf:{REPO}@{REV}", "revision": REV}}, {}, "/tmp")
        asegurar.assert_called_once_with("ffmpeg")
        self.assertIs(c.exception, sin_red)

    def test_sin_instalacion_el_adaptador_falla_cerrado(self):
        with parches_motores.parchear(motores, "binario", return_value=None):
            with self.assertRaises(RuntimeError) as c:
                generar._parakeet(_Trabajo(), {"modelo": {"id": f"hf:{REPO}@{REV}", "revision": REV}}, {}, "/tmp")
        self.assertIn("no está instalado", str(c.exception))

    def test_plazo_y_cancelacion_del_lanzador(self):
        base = tempfile.mkdtemp(prefix="r418-lanzar-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, base, True)
        lento = os.path.join(base, "lento.py")
        Path(lento).write_text(
            "import json, sys, time\njson.loads(sys.stdin.read())\n"
            'print(\'{"evento": "listo"}\', flush=True)\ntime.sleep(3)\n',
            encoding="utf-8",
        )
        env = {"TMPDIR": base}
        with self.assertRaises(RuntimeError) as c:
            generar._lanzar_ejecutor(_Trabajo(), sys.executable, lento, {}, env, base, {}, "probando", plazo_s=0.3)
        self.assertIn("no terminó", str(c.exception))
        with self.assertRaises(generar.Cancelado):
            generar._lanzar_ejecutor(_Trabajo(cancelado_desde=1), sys.executable, lento, {}, env, base, {}, "probando")

    def test_plazo_derivado_de_la_duracion(self):
        base = tempfile.mkdtemp(prefix="r418-plazo-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, base, True)
        wav = os.path.join(base, "audio.wav")
        _wav(wav, segundos=3.0)
        self.assertAlmostEqual(generar._plazo_audio(wav), 132.0, places=1)
        with mock.patch.object(shutil, "which", return_value=None):
            self.assertEqual(generar._plazo_audio(os.path.join(base, "audio.mp3")), 900.0)


class ComparativaTests(unittest.TestCase):
    def setUp(self):
        self.base = tempfile.mkdtemp(prefix="r418-cmp-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.base, True)
        self.wav = os.path.join(self.base, "corpus.wav")
        _wav(self.wav)
        self.corpus = {
            "estado": "listo",
            "ruta": self.wav,
            "frase": comparativa_stt.FRASE,
            "frase_sha256": comparativa_stt._sha(comparativa_stt.FRASE),
            "wav_sha256": comparativa_stt.CORPUS_WAV_SHA256,
            "duracion_s": comparativa_stt.CORPUS_DURACION_S,
        }

    def test_wer_normaliza_acentos_y_puntuacion(self):
        self.assertEqual(comparativa_stt.wer("La brida azul cruza el río", "la brida azul cruza el rio."), 0.0)
        self.assertAlmostEqual(comparativa_stt.wer("La brida azul", "La brida roja"), 1 / 3, places=4)
        self.assertIsNone(comparativa_stt.wer("", "algo"))

    def test_rtf_usa_generacion_s_y_no_el_reloj_de_pared(self):
        salida = (
            '{"evento": "listo"}\n'
            '{"evento": "cargado", "segundos": 9}\n'
            '{"evento": "hecho", "metricas": {"generacion_s": 0.5}}\n'
        )
        proc = subprocess.CompletedProcess([], 0, stdout=salida, stderr="")
        self.assertEqual(comparativa_stt._generacion_s(proc, 10.0), 0.5)

    def test_el_motivo_del_error_no_es_la_primera_linea_listo(self):
        salida = '{"evento": "listo"}\n{"evento": "error", "codigo": "modelo", "mensaje": "no se pudo cargar"}\n'
        proc = subprocess.CompletedProcess([], 1, stdout=salida, stderr="")
        self.assertEqual(comparativa_stt._motivo_error(proc), "no se pudo cargar")

    def test_entorno_aislado_sin_home_real(self):
        env = comparativa_stt._entorno_medicion(self.base)
        self.assertNotEqual(env["HOME"], rutas.H)
        self.assertTrue(env["HOME"].startswith(self.base))
        self.assertEqual(env["HF_HUB_OFFLINE"], "1")
        self.assertTrue(os.path.isdir(env["TMPDIR"]))

    def test_medido_solo_si_los_dos_motores_dan_texto(self):
        with (
            mock.patch.object(comparativa_stt, "asegurar_corpus", return_value=self.corpus),
            mock.patch.object(comparativa_stt, "rutas") as rtas,
        ):
            rtas.estado.return_value = os.path.join(self.base, "comparativa.json")
            rtas.HF_HUB = rutas.HF_HUB
            medido = comparativa_stt.comparar(
                ejecutar_parakeet_fn=lambda _w: {
                    "texto": comparativa_stt.FRASE,
                    "segundos": 0.5,
                    "motor": "parakeet-mlx",
                    "version": "0.8.0",
                    "segmentos": 2,
                },
                ejecutar_whisper_fn=lambda _w: {
                    "texto": "La brida azul cruza el mar",
                    "segundos": 1.0,
                    "motor": "whisper-mlx",
                    "version": "0.4",
                    "segmentos": 1,
                },
            )
        self.assertEqual(medido["estado"], "medido")
        self.assertEqual(medido["motores"]["parakeet"]["wer"], 0.0)
        self.assertAlmostEqual(medido["motores"]["whisper"]["wer"], 1 / 6, places=4)
        self.assertEqual(medido["motores"]["parakeet"]["factor_tiempo_real"], round(3.158 / 0.5, 2))
        self.assertEqual(medido["limite"], comparativa_stt.LIMITE_ESTADISTICO)

    def test_pendiente_si_falta_un_motor(self):
        with (
            mock.patch.object(comparativa_stt, "asegurar_corpus", return_value=self.corpus),
            mock.patch.object(comparativa_stt, "rutas") as rtas,
        ):
            rtas.estado.return_value = os.path.join(self.base, "comparativa.json")
            rtas.HF_HUB = rutas.HF_HUB
            pendiente = comparativa_stt.comparar(
                ejecutar_parakeet_fn=lambda _w: {"texto": comparativa_stt.FRASE, "segundos": 0.5},
                ejecutar_whisper_fn=lambda _w: (_ for _ in ()).throw(RuntimeError("Whisper no está instalado")),
            )
        self.assertEqual(pendiente["estado"], "pendiente")
        self.assertEqual(pendiente["faltan"][0]["motor"], "whisper-mlx")

    def test_ejecutar_whisper_mlx_usa_generacion_s_y_aisla_home(self):
        snap = _snapshot()
        visto = {}

        def correr(orden, **kw):
            visto.update(orden=orden, kw=kw)
            Path(kw["cwd"], "transcripcion.json").write_text(
                json.dumps({"texto": "La brida azul cruza el río.", "segmentos": []}), encoding="utf-8"
            )
            return subprocess.CompletedProcess(
                orden, 0, stdout='{"evento": "hecho", "metricas": {"generacion_s": 0.4}}\n', stderr=""
            )

        with (
            mock.patch.object(comparativa_stt, "_whisper_instalado", return_value=(sys.executable, snap)),
            mock.patch.object(comparativa_stt, "rutas") as rtas,
            mock.patch.object(comparativa_stt.subprocess, "run", side_effect=correr),
        ):
            rtas.estado.return_value = os.path.join(self.base, "corpus-stt")
            rtas.HF_HUB = rutas.HF_HUB
            rtas.PATH_COMPLETO = rutas.PATH_COMPLETO
            medida = comparativa_stt.ejecutar_whisper(self.wav)
        self.assertEqual(medida["motor"], "whisper-mlx")
        self.assertEqual(medida["segundos"], 0.4)
        self.assertNotEqual(visto["kw"]["env"]["HOME"], rutas.H)
        self.assertEqual(visto["kw"]["env"]["HF_HUB_OFFLINE"], "1")

    @unittest.skipUnless(shutil.which("say") and shutil.which("afconvert"), "sin TTS del sistema")
    def test_corpus_fijado_por_hash(self):
        datos = comparativa_stt.asegurar_corpus()
        if datos["estado"] == "pendiente":
            self.skipTest(f"este Mac no tiene la voz con la que se fijó: {datos['motivo']}")
        self.assertEqual(datos["wav_sha256"], comparativa_stt.CORPUS_WAV_SHA256)
        self.assertEqual(datos["duracion_s"], comparativa_stt.CORPUS_DURACION_S)
        self.assertEqual(comparativa_stt._sha_archivo(datos["ruta"]), comparativa_stt.CORPUS_WAV_SHA256)



IDENT_PARAKEET = {
    "motor": "parakeet-mlx", "version": "0.8.0",
    "modelo": "mlx-community/parakeet-tdt-0.6b-v3@aaa111", "huella": "2508288736:1000|812:1001",
}
IDENT_WHISPER = {
    "motor": "whisper-mlx", "version": "0.4",
    "modelo": "mlx-community/whisper-large-v3-turbo@bbb222", "huella": "4096:2000|300:2001",
}


class VigenciaComparativaTests(unittest.TestCase):
    """Una medición guardada solo es «medido» si lo instalado hoy es lo medido."""

    def setUp(self):
        self.base = tempfile.mkdtemp(prefix="r418-vig-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.base, True)
        self.ficha = os.path.join(self.base, "comparativa.json")
        self.wav = os.path.join(self.base, "corpus.wav")
        _wav(self.wav)
        self.corpus = {
            "estado": "listo", "ruta": self.wav, "frase": comparativa_stt.FRASE,
            "frase_sha256": comparativa_stt._sha(comparativa_stt.FRASE),
            "wav_sha256": comparativa_stt.CORPUS_WAV_SHA256, "duracion_s": comparativa_stt.CORPUS_DURACION_S,
        }
        guardada = {
            "estado": "medido",
            "medido": "2026-12-07 10:00:00",
            "corpus": {"frase": comparativa_stt.FRASE},
            "limite": comparativa_stt.LIMITE_ESTADISTICO,
            "motores": {
                "parakeet": {"motor": "parakeet-mlx", "version": "0.8.0", "wer": 0.0, "factor_tiempo_real": 6.2,
                             "identidad": dict(IDENT_PARAKEET)},
                "whisper": {"motor": "whisper-mlx", "version": "0.4", "wer": 0.1667, "factor_tiempo_real": 1.4,
                            "identidad": dict(IDENT_WHISPER)},
            },
        }
        Path(self.ficha).write_text(json.dumps(guardada), encoding="utf-8")

    def _estado(self, actual):
        """Ejecuta `estado()` con lo instalado simulado (`None` = motor ausente) y la ficha guardada."""
        with (
            mock.patch.object(comparativa_stt, "rutas") as rtas,
            mock.patch.object(comparativa_stt, "_identidad_instalada", side_effect=lambda c: actual[c]),
            mock.patch.object(comparativa_stt, "_corpus_existente", return_value=None),
        ):
            rtas.estado.return_value = self.ficha
            return comparativa_stt.estado()

    def test_ambos_presentes_e_identicos_siguen_medidos(self):
        r = self._estado({"parakeet": dict(IDENT_PARAKEET), "whisper": dict(IDENT_WHISPER)})
        self.assertEqual(r["estado"], "medido")
        self.assertEqual(r["vigencia"], "vigente")
        self.assertNotIn("cambios", r)
        self.assertEqual(r["motores"]["parakeet"]["wer"], 0.0)

    def test_motor_desinstalado_pasa_a_historica_con_fecha_y_versiones(self):
        r = self._estado({"parakeet": None, "whisper": dict(IDENT_WHISPER)})
        self.assertEqual(r["estado"], "historica")
        self.assertEqual(r["fecha"], "2026-12-07 10:00:00")
        self.assertIn("Parakeet MLX ya no está instalado", r["cambios"])
        self.assertEqual(r["motores"]["parakeet"]["version"], "0.8.0", "conserva la versión medida")
        self.assertEqual(r["motores"]["parakeet"]["wer"], 0.0)
        self.assertIn("no vigente", r["motivo"])

    def test_version_cambiada_pasa_a_historica(self):
        cambiado = {**IDENT_PARAKEET, "version": "0.9.0"}
        r = self._estado({"parakeet": cambiado, "whisper": dict(IDENT_WHISPER)})
        self.assertEqual(r["estado"], "historica")
        self.assertIn("Parakeet MLX cambió de versión: 0.8.0 → 0.9.0", r["cambios"])
        self.assertEqual(len(r["cambios"]), 1, "Whisper, sin cambios, no aparece")

    def test_reinstalacion_con_misma_version_pasa_a_historica(self):
        reinstalado = {**IDENT_WHISPER, "huella": "4096:9999|300:9999"}
        r = self._estado({"parakeet": dict(IDENT_PARAKEET), "whisper": reinstalado})
        self.assertEqual(r["estado"], "historica")
        self.assertTrue(any("se reinstaló con la misma versión" in c for c in r["cambios"]))

    def test_todo_desinstalado_invalida_la_medicion_sin_cifras(self):
        r = self._estado({"parakeet": None, "whisper": None})
        self.assertEqual(r["estado"], "pendiente")
        self.assertEqual(r["vigencia"], "invalidada")
        self.assertIn("ningún motor instalado", r["motivo"])
        self.assertNotIn("motores", r)
        self.assertNotIn("wer", json.dumps(r))

    def test_medida_sin_identidad_guardada_no_es_vigente(self):
        guardada = json.loads(Path(self.ficha).read_text(encoding="utf-8"))
        del guardada["motores"]["whisper"]["identidad"]
        Path(self.ficha).write_text(json.dumps(guardada), encoding="utf-8")
        r = self._estado({"parakeet": dict(IDENT_PARAKEET), "whisper": dict(IDENT_WHISPER)})
        self.assertEqual(r["estado"], "historica")
        self.assertTrue(any("no guardó su identidad" in c for c in r["cambios"]))

    def test_comparar_guarda_la_identidad_de_lo_medido(self):
        with (
            mock.patch.object(comparativa_stt, "asegurar_corpus", return_value=self.corpus),
            mock.patch.object(comparativa_stt, "rutas") as rtas,
        ):
            rtas.estado.return_value = self.ficha
            comparativa_stt.comparar(
                ejecutar_parakeet_fn=lambda _w: {"texto": comparativa_stt.FRASE, "segundos": 0.5,
                                                 "motor": "parakeet-mlx", "version": "0.8.0",
                                                 "identidad": dict(IDENT_PARAKEET)},
                ejecutar_whisper_fn=lambda _w: {"texto": comparativa_stt.FRASE, "segundos": 1.0,
                                                "motor": "whisper-mlx", "version": "0.4",
                                                "identidad": dict(IDENT_WHISPER)},
            )
        guardada = json.loads(Path(self.ficha).read_text(encoding="utf-8"))
        self.assertEqual(guardada["motores"]["parakeet"]["identidad"], IDENT_PARAKEET)
        self.assertEqual(guardada["motores"]["whisper"]["identidad"], IDENT_WHISPER)

    def test_modelo_de_snapshot_sale_de_la_ruta_de_cache(self):
        ruta = "/c/hub/models--mlx-community--parakeet-tdt-0.6b-v3/snapshots/aaa111"
        self.assertEqual(comparativa_stt._modelo_de_snapshot(ruta), "mlx-community/parakeet-tdt-0.6b-v3@aaa111")



class RevisionFijadaTests(unittest.TestCase):
    """Solo la revisión que fija el registro es medible. Una instantánea sintética con otra revisión, en la
    caché, no puede medirse ni dar «medido»."""

    PINNED = "pinned-revision"
    SINTETICA = "unregistered-revision"

    def setUp(self):
        self.hub = tempfile.mkdtemp(prefix="r418-hub-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.hub, True)
        cache = mock.patch("gestor_modelos.rutas.HF_HUB", self.hub)
        cache.start()
        self.addCleanup(cache.stop)
        self.carpeta = os.path.join(
            self.hub, "models--" + comparativa_stt.MODELO_PARAKEET.replace("/", "--"), "snapshots"
        )
        self._instantanea(self.SINTETICA)
        self.bin = os.path.join(self.hub, "bin")
        os.makedirs(self.bin)
        Path(self.bin, "python").write_text("", encoding="utf-8")
        self.binario = os.path.join(self.bin, "parakeet-mlx")
        Path(self.binario).write_text("", encoding="utf-8")
        self.wav = os.path.join(self.hub, "corpus.wav")
        _wav(self.wav)

    def _instantanea(self, rev):
        os.makedirs(os.path.join(self.carpeta, rev), exist_ok=True)
        Path(self.carpeta, rev, "model.safetensors").write_bytes(banco.pesos("x.safetensors"))

    def _registro(self, commit):
        pesos = [] if commit is None else [{"repo": comparativa_stt.MODELO_PARAKEET, "commit": commit}]
        return {"parakeet-mlx": {"pesos": pesos}}

    def _con_registro(self, registro):
        """Simula el registro, la raíz de caché y el binario instalado (sin tocar el disco real)."""
        return (
            mock.patch.object(comparativa_stt, "motores", **{
                "registro.return_value": registro,
                "binario.return_value": self.binario,
            }),
            mock.patch.object(comparativa_stt, "rutas", **{
                "HF_HUB": self.hub,
                "dentro_nvme.return_value": True,
                "estado.return_value": os.path.join(self.hub, "comparativa.json"),
            }),
        )

    def test_sin_revision_registrada_no_hay_instantanea(self):
        a, b = self._con_registro(self._registro(None))
        with a, b:
            self.assertIsNone(comparativa_stt._snapshot_parakeet())

    def test_instantanea_con_otra_revision_no_se_usa(self):
        a, b = self._con_registro(self._registro(self.PINNED))
        with a, b:
            self.assertIsNone(comparativa_stt._snapshot_parakeet(), "la caché solo tiene una revisión no fijada")

    def test_la_revision_fijada_si_se_usa(self):
        self._instantanea(self.PINNED)
        a, b = self._con_registro(self._registro(self.PINNED))
        with a, b:
            snap = comparativa_stt._snapshot_parakeet()
        self.assertEqual(os.path.basename(snap), self.PINNED)

    def test_ejecutar_parakeet_rechaza_la_instantanea_sintetica_sin_lanzar_nada(self):
        a, b = self._con_registro(self._registro(self.PINNED))
        with a, b, mock.patch.object(comparativa_stt.subprocess, "run", side_effect=AssertionError("no debe lanzarse")):
            with self.assertRaises(RuntimeError):
                comparativa_stt.ejecutar_parakeet(self.wav)

    def test_comparar_con_instantanea_sintetica_queda_pendiente_y_nunca_medido(self):
        a, b = self._con_registro(self._registro(self.PINNED))
        with (
            a,
            b,
            mock.patch.object(comparativa_stt, "asegurar_corpus", return_value={
                "estado": "listo", "ruta": self.wav, "frase": comparativa_stt.FRASE,
                "wav_sha256": comparativa_stt.CORPUS_WAV_SHA256, "duracion_s": comparativa_stt.CORPUS_DURACION_S,
            }),
            mock.patch.object(comparativa_stt, "_carpeta_corpus", return_value=self.hub),
            mock.patch.object(comparativa_stt.subprocess, "run", side_effect=AssertionError("no debe lanzarse")),
        ):
            r = comparativa_stt.comparar(
                ejecutar_whisper_fn=lambda _w: {"texto": comparativa_stt.FRASE, "segundos": 1.0,
                                                "motor": "whisper-mlx", "version": "0.4"},
            )
        self.assertNotEqual(r["estado"], "medido")
        self.assertEqual(r["estado"], "pendiente")
        self.assertTrue(any(f["motor"] == "parakeet-mlx" for f in r["faltan"]))


if __name__ == "__main__":
    unittest.main()
