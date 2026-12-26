"""Conversión de voz con Seed-VC. «Pickle permitido con hash» (lista cerrada del registro; cualquier otro pickle,
rechazado), carga con TORCH_FORCE_WEIGHTS_ONLY_LOAD=1 (un pickle con objeto arbitrario falla cerrado), `motor
instalar` desde un commit fijado y la conversión, que antes comprueba la fuente con el STT instalado."""
from __future__ import annotations

import json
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
from gestor_modelos import generar_ejecutores, generar_motores_audio, generar_recursos, motores_entorno, rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
NVME = rutas.NVME
NVME_PRUEBAS = rutas.NVME_PRUEBAS
PY_TORCH = os.path.expanduser("~/AI/runtimes/comfyui/actual/.venv/bin/python")   # un torch real ya instalado
COMMIT = "51383efd921027683c89e5348211d93ff12ac2a8"


def temporal(caso: unittest.TestCase, prefijo: str) -> str:
    """Carpeta temporal de la prueba dentro del almacenamiento de pruebas (nunca datos reales), borrada al terminar."""
    os.makedirs(NVME_PRUEBAS, exist_ok=True)
    ruta = tempfile.mkdtemp(prefix=prefijo, dir=NVME_PRUEBAS)
    caso.addCleanup(shutil.rmtree, ruta, True)
    return ruta


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        sandbox = tempfile.mkdtemp(prefix="gestor-svc-", dir=rutas.NVME_PRUEBAS)
        biblioteca = os.path.join(sandbox, "nvme")   # la biblioteca existe con o sin el volumen del usuario
        os.makedirs(biblioteca)
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_seedvc", "-v"], cwd=LIB,
                           capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado(sandbox=sandbox),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(os.path.isfile(PY_TORCH), "sin un torch instalado con el que probar")
class TestPickleFallaCerrado(unittest.TestCase):
    """Demuestra que un pickle con un objeto arbitrario no se ejecuta."""

    def correr(self, forzado: bool) -> list[str]:
        from gestor_modelos import humo_motores
        base = temporal(self, "pickle-")
        os.makedirs(os.path.join(base, "codigo", "modules"))
        for n in ("__init__.py", "commons.py"):
            open(os.path.join(base, "codigo", "modules", n), "w").close()
        env = {"PATH": "/usr/bin:/bin", "HOME": base, "TMPDIR": base, **({"TORCH_FORCE_WEIGHTS_ONLY_LOAD": "1"} if forzado else {})}
        r = subprocess.run([PY_TORCH, "-I", "-c", humo_motores.PRUEBA_PICKLE, base, os.path.join(base, "codigo")],
                           capture_output=True, text=True, timeout=300, env=env)
        self.assertEqual(r.returncode, 0, r.stderr[-500:])
        return r.stdout.split()

    def test_con_la_variable_el_objeto_arbitrario_no_se_ejecuta(self):
        salida = self.correr(True)
        self.assertIn("RECHAZADO", salida)
        self.assertIn("SIN_MARCA", salida)          # el __reduce__ (abrir un archivo) no llegó a ejecutarse
        self.assertIn("BUENO", salida)              # un state_dict normal sí carga

    def test_sin_la_variable_si_se_ejecutaria(self):
        # Contraste: con weights_only=False y sin la variable, el pickle ejecuta su objeto. Por eso el gestor la pone.
        salida = self.correr(False)
        self.assertIn("MARCA", salida)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestB9Commit(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import instalar_motor, motores
        self.im, self.m = instalar_motor, motores
        self.reg = motores.registro()
        # Seed-VC está vetada en el registro (`bloqueo`). Aquí se prueba la mecánica de `motor instalar` (commit,
        # requisitos y sdist), no el veto, que tiene su propia prueba; se usa la entrada sin él y `registro` se
        # parchea a juego.
        self.cat = {"seed-vc": {k: v for k, v in self.reg["seed-vc"].items() if k != "bloqueo"}}
        self.info = {"version": "c-51383ef", "asset": "seed-vc-c-51383ef", "tipo": "github-commit",
                     "url": f"https://github.com/Plachtaa/seed-vc/commit/{COMMIT}", "tam": 0, "sha256": None,
                     "commit": COMMIT}

    def test_propuesta_ata_commit_requisitos_y_sdist(self):
        # Los runtimes simulados se aíslan en las carpetas de prueba, nunca en el runtime instalado.
        os.makedirs(os.path.join(NVME_PRUEBAS, "runtimes"), exist_ok=True)
        rutas = type("R", (), {"RUNTIMES": os.path.join(os.environ["GESTOR_PRUEBA"], "runtimes-locales"),
                               "NVME": os.path.join(NVME_PRUEBAS, "runtimes"),
                               "RUNTIMES_DEDICADOS": os.path.join(NVME_PRUEBAS, "runtimes")})()
        p = self.im.propuesta("seed-vc", catalogo=self.cat, fuente=lambda _i: dict(self.info), rutas_mod=rutas)
        self.assertEqual((p["estado"], p.get("commit_esperado")), ("preparado", COMMIT), p)
        self.assertIn("torch==2.8.0", p["dependencias"]["requisitos"])
        self.assertEqual([s["paquete"] for s in p["dependencias"]["sdist_permitidos"]], ["argbind", "randomname"])
        self.assertEqual(self.im._url_oficial(self.info["url"], "Plachtaa/seed-vc", "github-commit"), True)
        self.assertEqual(self.im._url_oficial(f"https://github.com/otro/seed-vc/commit/{COMMIT}", "Plachtaa/seed-vc",
                                              "github-commit"), False)
        with parches_motores.parchear(self.m, "registro", lambda: self.cat):
            _, error = self.im._revalidar(p, fuente=lambda _i: {**self.info, "commit": "b" * 40}, catalogo=self.cat,
                                          rutas_mod=rutas)
        self.assertEqual(error[0], "origen")

    def test_el_veto_por_cve_no_deja_ni_proponer_la_instalacion(self):
        # La ficha, la propuesta de `motor instalar` y la instalación directa fallan cerrado con el mismo veto. Se
        # usa la entrada REAL del registro (no `self.cat`, que va sin `bloqueo`) y su `bloqueo` real.
        veto = self.reg["seed-vc"]["bloqueo"]
        self.assertEqual(veto["issue"], "CVE-2026-24747")
        self.assertFalse(self.m.instalable("seed-vc", self.reg))
        self.assertIn("CVE-2026-24747", self.m.motivo_no_instalable("seed-vc", self.reg))
        p = self.im.propuesta("seed-vc", catalogo=self.reg, fuente=lambda _i: dict(self.info))
        self.assertEqual((p["estado"], (p.get("error") or {}).get("codigo")), ("error", "bloqueo"), p)
        self.assertIn(veto["motivo"], (p.get("error") or {}).get("mensaje") or "")
        with parches_motores.parchear(self.m, "registro", lambda: self.reg):
            with self.assertRaises(self.m.SinMotor):
                self.m.instalar("seed-vc", probar=lambda _b: ("ok", ""))

    def test_runtime_dedicado_en_volumen_y_falla_cerrado_sin_el(self):
        """El dedicado va a la raíz dedicada; sin el volumen solo falla cerrado si su destino está DENTRO del volumen.

        La guarda pregunta por el destino real (`motores.destino_runtime_disponible`), no por la clase del motor.
        Con el destino en el Mac se instala sin el volumen; con el destino en el volumen, sin volumen no se
        instala. Los dos casos se comprueban aquí.
        """
        from gestor_modelos import rutas
        self.assertTrue(self.m.carpeta("seed-vc").startswith(rutas.RUNTIMES_DEDICADOS))
        self.assertTrue(self.m.carpeta("comfyui").startswith(rutas.RUNTIMES))            # los de siempre, donde están
        self.assertFalse(self.m.carpeta("comfyui").startswith(NVME))
        os.makedirs(rutas.RUNTIMES_DEDICADOS, exist_ok=True)
        dentro = type("R", (), {"RUNTIMES": rutas.RUNTIMES, "NVME": rutas.RUNTIMES_DEDICADOS,
                                "RUNTIMES_DEDICADOS": rutas.RUNTIMES_DEDICADOS})()
        self.assertEqual(self.im._destino_canonico("seed-vc", dentro), os.path.join(rutas.RUNTIMES_DEDICADOS, "seed-vc"))
        sin_volumen = type("R", (), {"RUNTIMES": rutas.RUNTIMES, "NVME": "/Volumes/NO-MONTADO/AI",
                                     "RUNTIMES_DEDICADOS": "/Volumes/NO-MONTADO/AI/runtimes"})()
        self.assertIsNone(self.im._destino_canonico("seed-vc", sin_volumen))
        p = self.im.propuesta("seed-vc", catalogo=self.cat, fuente=lambda _i: dict(self.info), rutas_mod=sin_volumen)
        self.assertEqual(p["error"]["codigo"], "destino")
        # Destino dentro del volumen y volumen caído: falla cerrado (el caso negativo de siempre).
        volumen = os.path.join(os.environ["GESTOR_PRUEBA"], "volumen-datos")
        os.makedirs(volumen, exist_ok=True)
        with parches_motores.parchear(self.m, "registro", lambda: self.cat), \
                parches_motores.parchear(self.m, "nvme_montado", lambda: False), \
                mock.patch.object(rutas, "RUNTIMES_DEDICADOS", os.path.join(volumen, "runtimes")), \
                mock.patch.object(rutas, "NVME", os.path.join(volumen, "AI")), \
                self.assertRaises(self.m.SinMotor) as e:
            # Sin el veto (self.cat), lo que corta aquí es el volumen; el veto tiene su propia prueba.
            self.m.instalar("seed-vc", probar=lambda b: ("ok", ""), version=dict(self.info))
        self.assertIn("No encuentro la carpeta de modelos en este Mac", str(e.exception))
        self.assertNotIn("DiscoTrabajo", str(e.exception))
        self.assertIsNone(motores_entorno._RAIZ_CACHE)
        env = self.m.entorno_instalacion(temporal(self, "cache-"))
        for clave in ("HOME", "XDG_CACHE_HOME", "PIP_CACHE_DIR", "UV_CACHE_DIR", "TORCH_HOME", "HF_HOME", "TMPDIR"):
            self.assertTrue(env[clave].startswith(NVME_PRUEBAS), clave)

    def test_clona_el_commit_y_usa_la_lista_del_registro(self):
        etapa = temporal(self, "etapa-")
        ordenes = []

        def doble(orden, cwd=None, timeout=0):
            ordenes.append(orden)
            if orden[-2:] == ["rev-parse", "HEAD"]:
                return COMMIT + "\n"
            if "compile" in orden:
                # El lock resuelto se contrasta con `requisitos_lista`; el doble resuelve cada línea.
                filas = []
                for r in self.reg["seed-vc"]["origen"]["requisitos_lista"]:
                    if "==" in r:
                        nombre, resto = r.split("==", 1)
                    else:
                        nombre, resto = re.split(r">=|~=", r, maxsplit=1)
                    filas.append(f"{nombre}=={resto.split('<')[0].strip()} \\\n    --hash=sha256:{'7' * 64}\n")
                with open(orden[orden.index("-o") + 1], "w") as f:
                    f.write("".join(filas))
                self.assertIn("--find-links", orden)
            return ""
        from gestor_modelos.pruebas.entorno import _UV_FALSO
        with parches_motores.parchear(self.m, "_uv", lambda: _UV_FALSO), \
                parches_motores.parchear(self.m, "_correr", doble), \
                parches_motores.parchear(self.m, "_compilar_sdist", lambda *a, **k: (["--find-links", "/r"], [{"paquete": "argbind"}])):
            r = self.m._instalar_entorno(self.reg["seed-vc"], {**self.info, "corte": "2026-11-25T00:00:00Z"}, etapa)
        self.assertTrue(any("fetch" in o and COMMIT in o for o in ordenes))
        self.assertFalse(any("clone" in o for o in ordenes))
        with open(os.path.join(etapa, "requisitos.in")) as f:
            self.assertEqual(f.read().splitlines()[0], "torch==2.8.0")
        self.assertEqual(r["sdist_compilados"], [{"paquete": "argbind"}])
        with self.assertRaises(self.m.SinMotor):
            self.m.requisitos_lista({"origen": {"requisitos_lista": ["torch --index-url https://x"]}})


class TestPesosDelMotor(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import descargas, hf
        self.d, self.hf = descargas, hf

    def info(self, sha_pt="8ec8841b20bb46df9f7e8e570a6946a4b87b940133c7f0e778487ff33841f720"):
        return {"repo": "Plachta/Seed-VC", "sha": "257283f9f41585055e8f858fba4fd044e5caed6e", "licencia": None,
                "gated": False, "archivos": [
                    {"ruta": "DiT_seed_v2_uvit_whisper_small_wavenet_bigvgan_pruned.pth", "tam": 440312082, "sha256": sha_pt},
                    {"ruta": "otro.pth", "tam": 10, "sha256": "1" * 64}]}

    def test_solo_la_lista_cerrada_con_su_hash(self):
        with mock.patch.object(self.hf, "info_modelo", lambda r, rev, t: self.info()):
            p = self.d._preparar_pesos_motor({"origen": "hf", "repo": "Plachta/Seed-VC", "para_motor": "seed-vc"}, None)
        self.assertEqual((p["clasificacion"]["formato"], p["para_motor"], p["plan"]["patrones"]),
                         ("pesos-motor", "seed-vc", []))
        self.assertEqual([x["ruta"] for x in p["plan"]["pickles"]],
                         ["DiT_seed_v2_uvit_whisper_small_wavenet_bigvgan_pruned.pth"])          # «otro.pth» no
        with mock.patch.object(self.hf, "info_modelo", lambda r, rev, t: self.info(sha_pt="0" * 64)), \
                self.assertRaises(ValueError):
            self.d._preparar_pesos_motor({"origen": "hf", "repo": "Plachta/Seed-VC", "para_motor": "seed-vc"}, None)
        with self.assertRaises(ValueError):
            self.d._preparar_pesos_motor({"origen": "hf", "repo": "lj1995/VoiceConversionWebUI", "para_motor": "seed-vc"},
                                         None)

    def test_un_pickle_fuera_de_la_lista_sigue_rechazado(self):
        with self.assertRaises(ValueError):
            self.d._preparar_componente(self.info(), {"tipo": "otro"}, "otro.pth", None)
        self.assertTrue(self.hf._coincide("x.pt", self.hf.PROHIBIDOS))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestConversion(unittest.TestCase):
    WAV = b"RIFF\x24\x00\x00\x00WAVEfmt " + b"\x00" * 40

    def setUp(self):
        from gestor_modelos import generar, motores, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.g = generar
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="svc-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        for nombre, valor in (("IMAGEN", os.path.join(self.raiz, "imagen")), ("GENERACIONES", os.path.join(self.raiz, "gen")),
                              ("HF_HUB", os.path.join(self.raiz, "hub"))):
            p = mock.patch.object(rutas, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        bin_ = os.path.join(self.raiz, "rt", "actual", ".venv", "bin")
        os.makedirs(bin_)
        os.makedirs(os.path.join(self.raiz, "rt", "actual", "seed-vc"))
        os.symlink(sys.executable, os.path.join(bin_, "python"))
        p = parches_motores.parchear(motores, "binario", lambda m: os.path.join(bin_, "python" if m == "seed-vc"
                                                                         else "mlx_audio.tts.generate"))
        p.start()
        self.addCleanup(p.stop)
        open(os.path.join(bin_, "mlx_audio.tts.generate"), "w").close()
        self.entradas = []
        for n in ("fuente.wav", "voz.wav"):
            ruta = os.path.join(rutas.GENERACIONES, "entradas", n)
            os.makedirs(os.path.dirname(ruta), exist_ok=True)
            open(ruta, "wb").write(self.WAV)
            self.entradas.append(ruta)

    def datos(self):
        return {"version_contrato": 1, "tipo": "audio_voz", "modo": "conversion", "motor_id": "seed-vc",
                "plantilla": {"id": "seedvc-conversion", "version": 1}, "modelo": None, "prompt": "",
                "parametros": {"pasos": 10}, "consentimiento": "autorizada",
                "entradas": [{"rol": "audio", "ruta": self.entradas[0]},
                                                         {"rol": "referencia", "ruta": self.entradas[1]}]}

    def doble(self, contenido):
        ruta = os.path.join(self.raiz, f"doble-{len(os.listdir(self.raiz))}.py")
        open(ruta, "w").write(contenido)
        return ruta

    def ejecutar(self, transcripcion="hola, ¿qué tal?", stt=True, registro=None):
        """`registro`: si se pasa, estas conversiones corren sobre él. Por defecto, el real con la entrada de Seed-VC
        sin `bloqueo`: aquí se prueban las exclusiones de contenido, no el veto (que tiene su propia prueba)."""
        if registro is None:
            real = self.g.motores.registro()
            registro = {**real, "seed-vc": {k: v for k, v in real["seed-vc"].items() if k != "bloqueo"}}
        voz = self.doble(
            "import json, os, sys\nr = json.loads(sys.stdin.read())\n"
            f"open(os.path.join(r['salida'], 'transcripcion.txt'), 'w').write({transcripcion!r})\n"
            "print(json.dumps({'evento': 'hecho', 'archivos': [{'ruta': os.path.join(r['salida'], 'transcripcion.txt'),"
            " 'mime': 'text/plain'}]}), flush=True)\n")
        conv = self.doble(
            "import json, os, sys\nr = json.loads(sys.stdin.read())\n"
            "assert os.environ.get('TORCH_FORCE_WEIGHTS_ONLY_LOAD') == '1' and os.environ.get('HF_HUB_OFFLINE') == '1'\n"
            "ruta = os.path.join(r['salida'], 'salida.wav')\nopen(ruta, 'wb').write(b'RIFF....WAVE')\n"
            "print(json.dumps({'evento': 'hecho', 'archivos': [{'ruta': ruta, 'mime': 'audio/wav'}],"
            " 'metricas': {'duracion_audio_s': 3.0}}), flush=True)\n")
        stt_rec = {"id": "hf:mlx-community/Voxtral@" + "a" * 40, "revision": "a" * 40, "familia": "voxtral_realtime"}
        snap = os.path.join(self.g.rutas.HF_HUB, "models--mlx-community--Voxtral", "snapshots", "a" * 40)
        os.makedirs(snap, exist_ok=True)
        disponible = stt_rec if stt else None
        with mock.patch.object(generar_motores_audio, "EJECUTOR_VOZ", voz), \
                mock.patch.object(generar_ejecutores, "EJECUTOR_CONVERSION", conv), \
                parches_motores.parchear(self.g.motores, "registro", lambda: registro), \
                mock.patch.object(generar_ejecutores, "_stt_disponible", lambda: disponible), \
                mock.patch.object(generar_recursos, "_stt_disponible", lambda: disponible), \
                mock.patch.object(generar_ejecutores, "_pesos_seed_vc", lambda: {"dit": "/x", "campplus": "/x",
                                                                                  "bigvgan": "/x", "whisper": "/x"}):
            sal = self.g.iniciar(self.datos(), lanzar=lambda j: None)
            from gestor_modelos.pruebas.test_generar import TestTrabajo
            fin = self.g.ejecutar(sal["job_id"], turno=TestTrabajo.turno_ok)
        return fin, self.g.estado(sal["job_id"])

    def test_convierte_si_la_fuente_pasa_las_exclusiones(self):
        fin, est = self.ejecutar()
        self.assertEqual(fin["estado"], "completado", est.get("error"))
        self.assertEqual(est["salidas"][0]["mime"], "audio/wav")
        self.assertFalse(os.path.exists(os.path.join(est["carpeta"], ".comprobacion")))   # la transcripción, borrada
        self.assertFalse(os.path.exists(os.path.join(self.g.rutas.GENERACIONES, "entradas", est["job_id"])))

    def test_la_fuente_se_transcribe_con_el_reconocedor_de_menor_error(self):
        voz = lambda familia: {"motor": "mlx-audio", "familia": familia}
        lista = [voz("whisper"), voz("voxtral_realtime"), voz("qwen3_asr"), {"motor": "otro", "familia": "qwen3_asr"}]
        for cuantos, familia in ((3, "qwen3_asr"), (2, "voxtral_realtime"), (1, "whisper")):
            with mock.patch.object(generar_recursos, "recursos", return_value=lista[:cuantos]):
                self.assertEqual(self.g._stt_disponible(), lista[cuantos - 1], familia)
        with mock.patch.object(generar_recursos, "recursos", return_value=lista[3:]):
            self.assertIsNone(self.g._stt_disponible())
        # Cohere solo entiende 14 idiomas: comprueba solo si no hay otro.
        cohere = voz("cohere_asr_v2")
        for resto, elegido in (([lista[0]], lista[0]), ([], cohere)):
            with mock.patch.object(generar_recursos, "recursos", return_value=[cohere, *resto]):
                self.assertEqual(self.g._stt_disponible(), elegido)

    def test_falla_cerrado_sin_stt_o_con_contenido_sexual(self):
        for kw in ({"stt": False}, {"transcripcion": "una escena de sexo explícito"}, {"transcripcion": " \n"}, {"transcripcion": "… ♪ 12"}, {"transcripcion": "[Music] (applause) <|nospeech|>"}):
            fin, est = self.ejecutar(**kw)
            self.assertEqual((fin["estado"], est["error"]["codigo"]), ("fallido", "contenido"), kw)
            self.assertEqual(est["salidas"], [])

    def test_un_seed_vc_instalado_no_se_ejecuta_por_el_veto(self):
        """Con el runtime en disco (carpeta + binario), la conversión no arranca. El registro real lleva `bloqueo`, así
        que el trabajo termina con código `bloqueo` y el mensaje nombra la CVE, no «ejecución»."""
        carpeta = os.path.join(self.raiz, "rt-veto", "c-51383ef")
        ejecutable = os.path.join(carpeta, ".venv", "bin", "python")
        os.makedirs(os.path.dirname(ejecutable), exist_ok=True)
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(ejecutable, 0o755)
        lanzado = []

        def no_lanzar(*a, **k):
            lanzado.append(a)
            raise AssertionError("con el veto no se ejecuta el motor")
        with parches_motores.parchear(self.g.motores, "binario", lambda m: ejecutable), \
                mock.patch.object(generar_ejecutores, "_lanzar_ejecutor", no_lanzar), \
                mock.patch.object(generar_motores_audio, "_lanzar_ejecutor", no_lanzar), \
                mock.patch.object(generar_ejecutores, "_pesos_seed_vc", lambda: {"dit": "/x"}):
            # El registro REAL (con `bloqueo`): la vía de generación no ejecuta el runtime instalado.
            fin, est = self.ejecutar(registro=self.g.motores.registro())
        self.assertEqual((fin["estado"], est["error"]["codigo"]), ("fallido", "bloqueo"), est.get("error"))
        self.assertIn("CVE-2026-24747", est["error"]["mensaje"])
        self.assertEqual(lanzado, [])


if __name__ == "__main__":
    unittest.main()
