"""Acompañamiento audio-audio con Magenta RealTime 3. Motor simulado (un doble del ejecutor que
verifica el contrato) y audio sintético propio; nunca el motor real, la red ni ~/Documents/Magenta. En un subproceso
con GESTOR_PRUEBA, como test_generar."""
from __future__ import annotations

import contextlib
import json
import math
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import wave
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import generar_ejecutores, rutas  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

NVME_PRUEBAS = os.environ.get("GESTOR_TMP_PRUEBAS", rutas.NVME_PRUEBAS)
COMMIT = "5" * 40


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        antes = set(os.listdir(rutas.NVME_PRUEBAS))
        caja = tempfile.mkdtemp(prefix="gestor-magenta-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(lambda: self.assertFalse(os.path.exists(caja), f"residuo del subproceso: {caja}"))
        self.addCleanup(shutil.rmtree, caja, True)
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_magenta_rt", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**{k: v for k, v in os.environ.items() if k != "GESTOR_PRUEBA_RAIZ"},
                                "GESTOR_PRUEBA": caja,
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        residuos = set(os.listdir(rutas.NVME_PRUEBAS)) - antes - {os.path.basename(caja)}
        self.assertEqual(residuos, set(), f"residuos del subproceso: {sorted(residuos)}")


class Base(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import generar, motores, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.g, self.motores, self.rutas = generar, motores, rutas
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="magenta-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        for nombre, valor in (("NVME", os.path.join(self.raiz, "nvme")), ("IMAGEN", os.path.join(self.raiz, "imagen")),
                              ("GENERACIONES", os.path.join(self.raiz, "gen")), ("COMFYUI", os.path.join(self.raiz, "comfyui")),
                              ("HF_HUB", os.path.join(self.raiz, "hub"))):
            os.makedirs(valor, exist_ok=True)
            p = mock.patch.object(rutas, nombre, valor)
            p.start()
            self.addCleanup(p.stop)

    @staticmethod
    def turno_ok(trabajo, motor, bytes_modelo):
        @contextlib.contextmanager
        def ctx():
            yield ""
        return ctx()

    def pista(self, nombre="pista.wav", segundos=1.0, frecuencia=440):
        """Audio sintético propio: un WAV de senoidal, 48 kHz mono (lo que espera el modelo A2A)."""
        ruta = os.path.join(self.rutas.GENERACIONES, nombre)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        rate = 48000
        with wave.open(ruta, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(rate)
            w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * frecuencia * i / rate)))
                                   for i in range(int(rate * segundos))))
        return ruta

    def acompanar(self, **cambios):
        d = {"version_contrato": 1, "tipo": "musica", "modo": "acompanamiento", "motor_id": "magenta-rt",
             "plantilla": {"id": "magenta-rt-acompanamiento", "version": 1}, "modelo": None,
             "prompt": "ritmo suave de flauta", "negativo": "",
             "entradas": [{"rol": "audio", "ruta": self.pista()}], "parametros": {"papel": "bass"}}
        d.update(cambios)
        return d

    def error(self, **cambios):
        with self.assertRaises(self.g.ErrorEntrada) as c:
            self.g.validar(self.acompanar(**cambios))
        return c.exception.codigo


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestAcompanamiento(Base):
    """El motor y la plantilla entran por el mecanismo existente; el modo y las entradas se validan."""

    def test_motor_instalable_por_el_mecanismo(self):
        self.assertTrue(self.motores.instalable("magenta-rt"))
        self.assertIsNone(self.motores.motivo_no_instalable("magenta-rt"))
        origen = self.motores.registro()["magenta-rt"]["origen"]
        self.assertEqual((origen["tipo"], origen["paquete"], origen["ultima_verificada"]), ("pypi", "magenta-rt", "3.0.0"))

    def test_humo_comprueba_que_magenta_rt_importa_mlx(self):
        from gestor_modelos import humo_motores

        entorno = os.path.join(self.raiz, "runtime-magenta")
        creado = subprocess.run([sys.executable, "-m", "venv", "--without-pip", entorno],
                                capture_output=True, text=True, timeout=60)
        self.assertEqual(creado.returncode, 0, creado.stderr)
        binario = os.path.join(entorno, "bin", "mrt")
        estado, detalle = humo_motores._magenta_rt(binario, "")
        self.assertEqual(estado, "fallo", detalle)

        paquetes = os.path.join(entorno, "lib", f"python{sys.version_info.major}.{sys.version_info.minor}",
                                "site-packages", "magenta_rt", "mlx")
        os.makedirs(paquetes)
        for ruta, contenido in ((os.path.join(os.path.dirname(paquetes), "__init__.py"), ""),
                                (os.path.join(paquetes, "__init__.py"), ""),
                                (os.path.join(paquetes, "system.py"), "class MagentaRTSystemA2AMlxfn: pass\n")):
            with open(ruta, "w", encoding="utf-8") as fichero:
                fichero.write(contenido)
        estado, detalle = humo_motores._magenta_rt(binario, "")
        self.assertEqual(estado, "ok", detalle)

    def test_rueda_magenta_fijada_y_propuesta_rechaza_sha_distinto(self):
        from gestor_modelos import instalar_motor

        origen = self.motores.registro()["magenta-rt"]["origen"]
        sha_fijado = "b3e880945ef710adb1d35f18de990527c7f455180baa41e6de14621ca0ab9803"
        self.assertEqual(self.motores.sha256_rueda_fijada(origen, "magenta-rt"), sha_fijado)
        propuesta = instalar_motor.propuesta(
            "magenta-rt",
            fuente=lambda _ident: {"version": "3.0.0", "sha256": "a" * 64},
        )
        self.assertEqual((propuesta["estado"], propuesta["error"]["codigo"]), ("error", "origen"))

    def test_plantilla_modo_y_entradas(self):
        plantilla = self.g.plantillas()[("magenta-rt-acompanamiento", 1)]
        self.assertEqual((plantilla["motor"], plantilla["tipo"], plantilla["modo"]), ("magenta-rt", "musica", "acompanamiento"))
        self.assertEqual(plantilla["entradas_requeridas"], ["audio"])
        self.assertFalse(plantilla["requiere_modelo"])
        self.assertTrue(plantilla["requiere_prompt"])

    def test_valores_recomendados_y_rechazos(self):
        receta, _, _ = self.g.validar(self.acompanar())
        p = receta["parametros"]
        limites = self.g.plantillas()[("magenta-rt-acompanamiento", 1)]["parametros"]
        for nombre, esperados in (("cfg_estilo", (-1.0, 4.0)), ("cfg_audio", (0.0, 2.0)),
                                  ("cfg_papel", (-1.0, 4.0))):
            self.assertEqual((limites[nombre]["min"], limites[nombre]["max"]), esperados)
        # Los valores recomendados de la ficha oficial A2A (audio_to_audio.md).
        self.assertEqual((p["papel"], p["temperatura"], p["top_k"], p["cfg_estilo"], p["cfg_audio"], p["cfg_papel"]),
                         ("bass", 1.0, 30, 1.4, 0.6, 3.6))
        self.assertEqual(self.error(entradas=[]), "entrada")                                  # falta la pista
        self.assertEqual(self.error(parametros={"papel": "piano"}), "entrada")                # papel no admitido
        self.assertEqual(self.error(parametros={"temperatura": 5.0}), "entrada")              # fuera de rango
        self.assertEqual(self.error(parametros={"cfg_audio": 2.5}), "entrada")               # cota superior
        self.assertEqual(self.error(parametros={"cfg_estilo": 4.5}), "entrada")              # cota superior
        self.assertEqual(self.error(parametros={"cfg_papel": -1.5}), "entrada")             # cota inferior
        self.assertEqual(self.error(parametros={"top_k": 0}), "entrada")
        self.assertEqual(self.error(prompt="   "), "entrada")                                 # el estilo es obligatorio
        self.assertEqual(self.error(modo="cover"), "plantilla")                               # la plantilla es de acompañamiento

    def test_audio_no_valido_se_rechaza_con_motivo(self):
        ruta_txt = os.path.join(self.rutas.GENERACIONES, "notas.txt")
        with open(ruta_txt, "w") as f:
            f.write("esto no es audio")
        # FLAC y MP3: magenta-rt solo lee WAV (load_audio usa wavfile.read); se rechazan con motivo, no tarde y opaco.
        ruta_flac = os.path.join(self.rutas.GENERACIONES, "pista.flac")
        with open(ruta_flac, "wb") as f:
            f.write(b"fLaC" + b"\x00" * 64)
        ruta_mp3 = os.path.join(self.rutas.GENERACIONES, "pista.mp3")
        with open(ruta_mp3, "wb") as f:
            f.write(b"ID3\x04" + b"\x00" * 64)
        for ruta in (ruta_txt, ruta_flac, ruta_mp3):
            with self.assertRaises(self.g.ErrorEntrada) as c:
                self.g.validar(self.acompanar(entradas=[{"rol": "audio", "ruta": ruta}]))
            self.assertEqual(c.exception.codigo, "entrada")
            self.assertIn("WAV", str(c.exception))

    def test_memoria_para_la_puerta_de_recursos(self):
        gib = 1024 ** 3
        pesos = sum(a["bytes"] for b in self.motores.registro()["magenta-rt"]["pesos"] for a in b["archivos"])
        self.assertEqual(self.g.necesidad_bytes({"tipo": "musica", "motor_id": "magenta-rt", "parametros": {}}),
                         int(pesos * 1.5 + 4 * gib))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEjecutor(Base):
    """De extremo a extremo con el motor simulado: el caso principal y el estado roto."""

    def doble(self):
        venv = os.path.join(self.raiz, "rt", "actual", ".venv", "bin")
        os.makedirs(venv)
        os.symlink(sys.executable, os.path.join(venv, "python"))
        snap = os.path.join(self.rutas.HF_HUB, "models--google--magenta-realtime-3", "snapshots", COMMIT)
        for sub in ("resources/musiccoca", "resources/spectrostream", "models/mrt3_base"):
            os.makedirs(os.path.join(snap, sub))
        script = os.path.join(self.raiz, "magenta_doble.py")
        lineas = [
            "import json, os, sys",
            "r = json.loads(sys.stdin.read())",
            "home = os.environ.get('MAGENTA_HOME', '')",
            "assert home and 'Documents' not in home, home",                 # redirigido, nunca ~/Documents/Magenta
            "assert os.environ.get('HF_HUB_OFFLINE') == '1'",                # sin red en la generación
            "assert os.path.isfile(r['audio']), r['audio']",
            "assert r['papel'] == 'bass' and r['estilo'], r",
            "out = os.path.join(r['salida'], 'acompanamiento.wav')",
            "open(out, 'wb').write(b'RIFF....WAVE')",
            "for i in (1, 2, 3):",                                            # progreso real por trozos
            "    print(json.dumps({'evento': 'progreso', 'hechos': i, 'total': 3}), flush=True)",
            "print(json.dumps({'evento': 'hecho', 'archivos': [{'ruta': out, 'mime': 'audio/wav'}], 'metricas': "
            "{'carga_s': 1.0, 'generacion_s': 2.0, 'duracion_audio_s': 3.0, 'muestreo_hz': 48000, 'memoria_pico_gib': 5.5, 'factor_tiempo_real': 1.5, "
            "'tiempo_real': True}}), flush=True)",
        ]
        with open(script, "w") as f:
            f.write("\n".join(lineas) + "\n")
        return venv, snap, script

    def test_caso_principal_completa_y_mide(self):
        venv, snap, script = self.doble()
        with parches_motores.parchear(self.motores, "binario", lambda m: os.path.join(venv, "python")), \
                mock.patch.object(generar_ejecutores, "EJECUTOR_MAGENTA_RT", script), \
                mock.patch.object(generar_ejecutores, "_pesos_motor", lambda ident, carpetas=(): {"magenta_rt_a2a": snap}):
            sal = self.g.iniciar(self.acompanar(), lanzar=lambda j: None)
            fin = self.g.ejecutar(sal["job_id"], turno=Base.turno_ok)
        est = self.g.estado(sal["job_id"])
        self.assertEqual(fin["estado"], "completado", est.get("error"))
        self.assertEqual([s["mime"] for s in est["salidas"]], ["audio/wav"])
        self.assertEqual([est["metricas"][k] for k in ("duracion_audio_s", "muestreo_hz", "memoria_pico_gib")], [3.0, 48000, 5.5])
        self.assertEqual(est["metricas"]["factor_tiempo_real"], 1.5)   # la métrica del trabajo la conserva metricas_voz
        self.assertEqual(est["progreso"]["hechos"], 3)                 # progreso real por trozos
        self.assertEqual(est["progreso"]["total"], 3)
        self.assertTrue(sal["carpeta"].startswith(os.path.join(self.rutas.GENERACIONES, "musica")))
        # la medida queda guardada para la ficha (medida, no deducida del chip).
        medido = self.g.tiempo_real_medido()
        self.assertEqual((medido["factor"], medido["tiempo_real"]), (1.5, True))
        # la raíz MAGENTA_HOME enlaza los pesos verificados, sin duplicarlos.
        raiz = os.path.join(self.rutas.NVME, "magenta-rt", "magenta-rt-v3")
        self.assertTrue(os.path.islink(os.path.join(raiz, "resources")))
        self.assertTrue(os.path.islink(os.path.join(raiz, "models")))
        # La carpeta de entradas se limpia al terminar.
        self.assertFalse(os.path.exists(os.path.join(self.rutas.GENERACIONES, "entradas", sal["job_id"])))

    def test_sin_pesos_falla_con_motivo_accionable(self):
        venv, _snap, script = self.doble()
        motivo = ("falta google/magenta-realtime-3/resources/musiccoca/text_encoder.tflite: "
                  "descárgalo con para_motor magenta-rt")
        with parches_motores.parchear(self.motores, "binario", lambda m: os.path.join(venv, "python")), \
                mock.patch.object(generar_ejecutores, "EJECUTOR_MAGENTA_RT", script), \
                mock.patch.object(generar_ejecutores, "_pesos_motor", side_effect=RuntimeError(motivo)):
            sal = self.g.iniciar(self.acompanar(), lanzar=lambda j: None)
            fin = self.g.ejecutar(sal["job_id"], turno=Base.turno_ok)
        est = self.g.estado(sal["job_id"])
        self.assertEqual(fin["estado"], "fallido")
        self.assertIn("descárgalo", est["error"]["mensaje"])

    def test_la_medida_de_tiempo_real_es_de_este_mac(self):
        ruta = os.path.join(self.rutas.NVME, "magenta-rt-tiempo-real.json")
        with open(ruta, "w") as f:   # medida de este Mac: se devuelve
            json.dump({"factor": 1.2, "tiempo_real": True, "medido_el": "2026-12-13T00:00:00",
                       "maquina": self.g._maquina()}, f)
        self.assertEqual(self.g.tiempo_real_medido()["factor"], 1.2)
        with open(ruta, "w") as f:   # medida de otro Mac (el disco muda de máquina): None
            json.dump({"factor": 1.2, "tiempo_real": True, "medido_el": "2026-12-13T00:00:00", "maquina": "otro-mac"}, f)
        self.assertIsNone(self.g.tiempo_real_medido())

    def test_la_puerta_de_recursos_rechaza_antes_de_lanzar(self):
        # Con memoria insuficiente, la puerta (_turno real) aplaza el trabajo sin lanzar el ejecutor.
        venv, snap, script = self.doble()
        with parches_motores.parchear(self.motores, "binario", lambda m: os.path.join(venv, "python")), \
                mock.patch.object(generar_ejecutores, "EJECUTOR_MAGENTA_RT", script), \
                mock.patch.object(generar_ejecutores, "_pesos_motor", lambda ident, carpetas=(): {"magenta_rt_a2a": snap}):
            sal = self.g.iniciar(self.acompanar(), lanzar=lambda j: None)
            fin = self.g.ejecutar(sal["job_id"],
                                  turno=lambda t, m, b: self.g._turno(t, m, b,
                                                                      memoria=lambda x: (False, "sin memoria"),
                                                                      espera=0.05, dormir=lambda s: None))
        est = self.g.estado(sal["job_id"])
        self.assertEqual(fin["estado"], "completado")
        self.assertIsNotNone(est.get("aplazado"))
        self.assertEqual(est["salidas"], [])

    def test_pesos_motor_pide_descarga_y_falla_sha(self):
        # Comprueba el almacén temporal: sin archivos pide la descarga; con sha distinto falla.
        registro = {"magenta-rt": {"pesos": [{"repo": "fake/mrt", "commit": "deadbeef",
                                              "archivos": [{"ruta": "model.bin", "sha256": "a" * 64}]}]}}
        with parches_motores.parchear(self.motores, "registro", lambda: registro):
            with self.assertRaises(RuntimeError) as c:   # sin archivos: motivo accionable de descarga
                self.g._pesos_motor("magenta-rt")
            self.assertIn("descárgalo", str(c.exception))
            snap = os.path.join(self.rutas.HF_HUB, "models--fake--mrt", "snapshots", "deadbeef")
            os.makedirs(snap)
            with open(os.path.join(snap, "model.bin"), "wb") as f:   # archivo con sha distinto
                f.write(b"contenido equivocado")
            with self.assertRaises(RuntimeError) as c:
                self.g._pesos_motor("magenta-rt")
            self.assertIn("sha256 no es el de la lista cerrada", str(c.exception))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEjecutorReal(Base):
    """El ejecutor real (magenta_rt_ejecutor.py) corre con un módulo magenta_rt simulado en sys.path: el protocolo de
    eventos, el progreso por trozos, el factor de tiempo real, la conservación de ceros y el rechazo de no-WAV.
    Nunca el motor real, la red ni ~/Documents/Magenta."""

    def paquete(self):
        pkg = os.path.join(self.raiz, "fake_mrt")
        init = (
            "import json, os\n"
            "class MagentaRTA2AMlxfn:\n"
            "    def __init__(self, size, temperature, top_k, cfg_scales):\n"
            "        with open(os.path.join(os.getcwd(), 'params_mrt.json'), 'w') as f:\n"
            "            json.dump({'temperature': temperature, 'top_k': top_k, 'cfg_scales': cfg_scales}, f)\n"
            "    def embed_style(self, text, use_mapper=True):\n"
            "        return ('estilo_simulado',)\n"
            "    def generate(self, input_audio, style=None, role=None, state=None):\n"
            "        from magenta_rt import audio\n"
            "        return audio.Waveform([0.0] * 96000, 48000), state\n"
        )
        audio_mod = (
            "import struct, wave\n"
            "class Waveform:\n"
            "    def __init__(self, samples, sample_rate):\n"
            "        self._samples = samples\n"
            "        self.sample_rate = sample_rate\n"
            "    @property\n"
            "    def num_samples(self):\n"
            "        return len(self._samples)\n"
            "    def __getitem__(self, key):\n"
            "        return Waveform(self._samples[key], self.sample_rate)\n"
            "    def write(self, ruta):\n"
            "        with wave.open(ruta, 'wb') as w:\n"
            "            w.setnchannels(1)\n"
            "            w.setsampwidth(2)\n"
            "            w.setframerate(self.sample_rate)\n"
            "            w.writeframes(b''.join(struct.pack('<h', max(-32768, min(32767, int(s * 32767)))) for s in self._samples))\n"
            "def concatenate(waveforms):\n"
            "    samples = []\n"
            "    for w in waveforms:\n"
            "        samples.extend(w._samples)\n"
            "    return Waveform(samples, waveforms[0].sample_rate)\n"
        )
        encode = (
            "import struct, wave\n"
            "SAMPLE_RATE = 48000\n"
            "def load_audio(ruta):\n"
            "    with open(ruta, 'rb') as f:\n"
            "        cabecera = f.read(4)\n"
            "    if cabecera != b'RIFF':\n"
            "        raise ValueError('File format %r not understood' % cabecera)\n"
            "    with wave.open(ruta, 'rb') as w:\n"
            "        frames = w.readframes(w.getnframes())\n"
            "    return [struct.unpack('<h', frames[i * 2:i * 2 + 2])[0] / 32768.0 for i in range(len(frames) // 2)]\n"
        )
        for rel, contenido in (("magenta_rt/__init__.py", init), ("magenta_rt/audio.py", audio_mod),
                               ("magenta_rt/mlx/__init__.py", ""), ("magenta_rt/mlx/spectrostream/__init__.py", ""),
                               ("magenta_rt/mlx/spectrostream/encode.py", encode), ("mlx/__init__.py", ""),
                               ("mlx/core.py", "def get_peak_memory():\n    return 3 * 1024 ** 3\n")):
            ruta = os.path.join(pkg, rel)
            os.makedirs(os.path.dirname(ruta), exist_ok=True)
            with open(ruta, "w") as f:
                f.write(contenido)
        return pkg

    def _correr(self, pkg, receta, cwd):
        ejecutor = os.path.join(LIB, "gestor_modelos", "magenta_rt_ejecutor.py")
        r = subprocess.run([sys.executable, ejecutor], input=json.dumps(receta), capture_output=True, text=True,
                           env={**os.environ, "PYTHONPATH": pkg, "PYTHONDONTWRITEBYTECODE": "1"}, cwd=cwd)
        return [json.loads(l) for l in r.stdout.splitlines() if l.strip()], r

    def test_protocolo_wav_mp3_y_ceros(self):
        pkg = self.paquete()
        cwd = os.path.join(self.raiz, "cwd"); os.makedirs(cwd, exist_ok=True)
        destino = os.path.join(self.raiz, "salida"); os.makedirs(destino, exist_ok=True)
        base = {"audio": self.pista(), "salida": destino, "estilo": "flauta", "papel": "bass",
                "temperatura": 1.0, "top_k": 30, "cfg_estilo": 1.4, "cfg_audio": 0.6, "cfg_papel": 3.6}
        # WAV 48 kHz → hecho con factor_tiempo_real y progreso por trozos.
        eventos, _ = self._correr(pkg, base, cwd)
        hecho = next(e for e in eventos if e.get("evento") == "hecho")
        self.assertIn("factor_tiempo_real", hecho["metricas"])
        self.assertEqual([hecho["metricas"][k] for k in ("duracion_audio_s", "muestreo_hz", "memoria_pico_gib")], [2.0, 48000, 3.0])
        self.assertTrue(any(e.get("evento") == "progreso" for e in eventos))
        # MP3 → load_audio no lo lee: error con codigo motor (no un ValueError crudo después de cargar).
        mp3 = os.path.join(self.rutas.GENERACIONES, "malo.mp3")
        with open(mp3, "wb") as f:
            f.write(b"ID3\x04" + b"\x00" * 64)
        eventos2, _ = self._correr(pkg, dict(base, audio=mp3), cwd)
        error = next(e for e in eventos2 if e.get("evento") == "error")
        self.assertEqual(error["codigo"], "motor")
        # Ceros: temperatura y CFG a 0.0 se conservan (no los sustituye el defecto).
        ceros = dict(base, temperatura=0.0, cfg_estilo=0.0, cfg_audio=0.0, cfg_papel=0.0)
        self._correr(pkg, ceros, cwd)
        with open(os.path.join(cwd, "params_mrt.json")) as f:
            params = json.load(f)
        self.assertEqual(params["temperature"], 0.0)
        self.assertEqual(params["cfg_scales"], {"musiccoca": 0.0, "audio": 0.0, "role": 0.0})
