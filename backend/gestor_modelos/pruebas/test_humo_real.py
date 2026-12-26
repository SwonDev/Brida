"""Pruebas en seco del arnés de prueba de humo real por motor × modalidad.

Cada prueba cubre una decisión o criterio y usa dobles que leen estado real (ficheros de sandbox, registro
curado) y fallan sobre estado corrupto. Ninguna prueba lanza un motor real, descarga nada ni abre el llavero:
los lanzadores, generadores, `earshot` y `ffprobe` son inyectables.
"""
from __future__ import annotations

import json
import os
import struct
import subprocess
import sys
import tempfile
import threading
import types
import unittest
import wave
import zlib
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import humo_real, humo_salida, motores  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores


def _wav(ruta: str, segundos: float = 1.0, hz: int = 16000) -> None:
    """WAV válido de prueba (RIFF/WAVE), silencio."""
    with wave.open(ruta, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(hz)
        w.writeframes(b"\x00\x00" * int(hz * segundos))


def _png(ruta: str, lado: int = 4) -> None:
    """PNG válido (firma + IHDR con dimensiones + IDAT + IEND), ≥ 64 bytes."""
    def chunk(t: bytes, d: bytes) -> bytes:
        c = t + d
        return struct.pack(">I", len(d)) + c + struct.pack(">I", zlib.crc32(c))

    ihdr = struct.pack(">IIBBBBB", lado, lado, 8, 2, 0, 0, 0)
    crudos = bytes((i * 7) % 256 for i in range(lado * (1 + lado * 3)))  # no comprime: garantiza el tamaño
    idat = zlib.compress(crudos, 0)
    with open(ruta, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b""))


def _escribir(ruta: str, contenido, modo: str = "w") -> None:
    """Escribe un fichero de prueba cerrando siempre el manejador (sin ResourceWarning)."""
    with open(ruta, modo) as f:
        f.write(contenido)


def _ply(ruta: str, vertices: int = 3) -> None:
    cabecera = (f"ply\nformat ascii 1.0\nelement vertex {vertices}\n"
                f"property float x\nproperty float y\nproperty float z\nend_header\n")
    with open(ruta, "w", encoding="utf-8") as f:
        f.write(cabecera)
        for i in range(vertices):
            f.write(f"{i}.0 {i}.0 {i}.0\n")


class FakeProc:
    """Proceso de prueba: `poll()` devuelve None las primeras `ticks` vueltas y 0 después."""

    def __init__(self, ticks: int = 0, pid: int = 999999):
        self.ticks = ticks
        self.pid = pid
        self.vueltas = 0

    def poll(self):
        self.vueltas += 1
        return None if self.vueltas <= self.ticks else 0


def _montar_aislamiento_prueba(cleanup) -> str:
    """Monta un aislamiento de prueba PROPIO y temporal; devuelve la raíz creada.

    `_es_temporal` ya no admite `rutas.BRIDA_TMP` como raíz temporal (eso volvía la guarda tautológica: aceptaba
    cualquier carpeta local sólo por coincidir con esa variable). Por eso las pruebas que ejercitan
    `ejecutar`/`ejecutar_lote` montan su propio `GESTOR_PRUEBA` + `BRIDA_TMP` bajo el temporal del proceso
    (`tempfile.gettempdir()`), en vez de depender del `BRIDA_TMP` que inyecten el runner o el preflight. El guard
    así sigue rechazando cualquier carpeta no temporal aunque coincida con `rutas.BRIDA_TMP`."""
    tmp = tempfile.mkdtemp(prefix="prueba-humo-aisl-")
    cleanup(lambda: __import__("shutil").rmtree(tmp, ignore_errors=True))
    bt = os.path.join(tmp, "brida-tmp")
    gp = os.path.join(bt, "pruebas-gestor", "pruebas")
    os.makedirs(gp, exist_ok=True)
    parche = mock.patch.dict(os.environ, {"GESTOR_PRUEBA": gp, "BRIDA_TMP": bt})
    parche.start()
    cleanup(parche.stop)
    return tmp


class TestParejas(unittest.TestCase):
    def test_parejas_desde_registro_sintetico(self):
        """Decisión: cada pareja motor × modalidad del registro; `_nota` fuera; tipo chat → 3 modalidades."""
        reg = {
            "_nota": "texto privado",
            "chatx": {"nombre": "Chat X", "tipo": "chat"},
            "imgx": {"nombre": "Img X", "tipo": "imagen", "modalidades": ["imagen"]},
            "audx": {"nombre": "Aud X", "tipo": "audio"},
        }
        self.assertEqual(humo_real.parejas(reg), [
            ("chatx", "texto"), ("chatx", "codigo"), ("chatx", "multimodal"),
            ("imgx", "imagen"),
            ("audx", "audio_voz"), ("audx", "musica"),
        ])

    def test_parejas_registro_real_solo_lectura(self):
        """Doble de estado real: el registro curado produce parejas y ninguna clave `_` se cuela."""
        filas = humo_real.parejas()
        self.assertGreater(len(filas), 0)
        self.assertTrue(all("_" not in ident for ident, _ in filas))


class TestPuertasMemoria(unittest.TestCase):
    def test_puede_empezar_umbral_60(self):
        """Criterio: la carga real solo empieza con cableada < 60 GiB (puerta de contención)."""
        self.assertEqual(humo_real.puede_empezar({"wired_gib": 40.0}), (True, ""))
        self.assertEqual(humo_real.puede_empezar({"wired_gib": 60.0})[0], False)
        self.assertEqual(humo_real.puede_empezar({"wired_gib": 61.0})[0], False)
        self.assertEqual(humo_real.puede_empezar({"wired_gib": None})[0], False)

    def test_lee_swap_de_sysctl_real(self):
        """Criterio: lee el swap de la salida real de sysctl (unidades sin «B»); 4996.56M ≈ 4.88 GiB."""
        salida = "total = 6144.00M  used = 4996.56M  free = 1147.44M  (encrypted)"

        def runner(cmd, **kw):
            return types.SimpleNamespace(stdout=salida, returncode=0)

        valor = humo_real._swap_usada_gib(runner=runner)
        self.assertIsNotNone(valor)
        self.assertAlmostEqual(valor, 4996.56 / 1024, places=2)

    def test_corte_solo_84_o_swap_mas_2(self):
        """Criterio: corte solo si cableada > 84 GiB o swap sube > 2 GB; nada de cortes prematuros."""
        self.assertEqual(humo_real.corte({"wired_gib": 84.0, "swap_gib": 0.0}, 0.0)[0], False)  # = 84 no corta
        self.assertEqual(humo_real.corte({"wired_gib": 85.0, "swap_gib": 0.0}, 0.0)[0], True)
        self.assertEqual(humo_real.corte({"wired_gib": 40.0, "swap_gib": 2.1}, 0.0)[0], True)   # swap +2.1
        self.assertEqual(humo_real.corte({"wired_gib": 40.0, "swap_gib": 1.9}, 0.0)[0], False)  # swap +1.9
        self.assertEqual(humo_real.corte({"wired_gib": 40.0, "swap_gib": None}, None)[0], False)


class TestPesosPrevios(unittest.TestCase):
    def test_pesos_desde_fixture_y_modelo(self):
        """Criterio: el tamaño de los pesos se calcula ANTES de cargar."""
        reg = {"m": {"nombre": "M", "tipo": "chat", "humo_fixture": "rapid-chat"}}
        spec = humo_real._fixture_de("m", reg)
        esperado = round(sum(a["bytes"] for a in spec["archivos"]) / 1024 ** 3, 2)
        self.assertEqual(humo_real.pesos_gib("m", "texto", reg=reg), esperado)
        self.assertEqual(humo_real.pesos_gib("m", "texto", {"pesos_bytes": 2 * 1024 ** 3}, reg), 2.0)

    def test_sin_fuente_devuelve_none(self):
        """Decisión: sin fuente de pesos → None, y la carga real no empieza."""
        self.assertIsNone(humo_real.pesos_gib("desconocido", "texto", reg={}))


class TestResolucionEnSeco(unittest.TestCase):
    def _reg(self):
        return {
            "conocido": {"nombre": "C", "tipo": "chat", "gestion": "conocido"},
            "bloqueado": {"nombre": "B", "tipo": "chat", "gestion": "registro", "bloqueo": "vetado"},
            "chatfix": {"nombre": "CF", "tipo": "chat", "gestion": "registro",
                        "humo_fixture": "rapid-chat", "humo": "rapid_mlx",
                        "origen": {"tipo": "pypi", "paquete": "x"}},
            "sinmodel": {"nombre": "SM", "tipo": "imagen", "gestion": "registro",
                         "origen": {"tipo": "github-tag", "repo": "x/y"}},
            # Motor de chat SIN fixture, para probar snapshots de una modalidad generable (texto).
            "chatmono": {"nombre": "CM", "tipo": "chat", "gestion": "registro",
                         "origen": {"tipo": "github-tag", "repo": "x/y"}},
        }

    def test_conocido_y_bloqueado_no_instalables(self):
        """Decisión: conocido/bloqueado → NO_INSTALABLE con motivo; conocido lleva arreglo."""
        reg = self._reg()
        a = humo_real.resuelve("conocido", "texto", reg=reg, instalado_fn=lambda i: True)
        self.assertEqual(a["estado"], humo_real.NO_INSTALABLE)
        self.assertEqual(a["arreglo"], "UAP-10a-conocido")
        b = humo_real.resuelve("bloqueado", "texto", reg=reg, instalado_fn=lambda i: True)
        self.assertEqual(b["estado"], humo_real.NO_INSTALABLE)
        self.assertIn("vetado", b["motivo"])

    def test_listo_con_fixture_ejecutor(self):
        """Decisión: instalable + modelo (fixture) + ejecutor → LISTO, con pesos precalculados."""
        f = humo_real.resuelve("chatfix", "texto", reg=self._reg(), instalado_fn=lambda i: True)
        self.assertEqual(f["estado"], humo_real.LISTO)
        self.assertEqual(f["modelo"], "rapid-chat")
        self.assertGreater(f["pesos_gib"], 0)

    def test_falla_sin_modelo_y_snapshot_de_relleno_incompleto(self):
        """Decisión: sin modelo → FALLA con arreglo; snapshot de relleno (sin cabecera) → FALLA incompleto."""
        vacio = tempfile.mkdtemp(prefix="hub-vacio-")
        self.addCleanup(lambda: __import__("shutil").rmtree(vacio, ignore_errors=True))
        # El snapshot se prueba con una modalidad generable (texto) y su candidato Qwen; «imagen» no genera
        # aquí y sale FALLA «sin generador cableado» antes de mirar el hub.
        f = humo_real.resuelve("chatmono", "texto", reg=self._reg(), instalado_fn=lambda i: True, hub=vacio)
        self.assertEqual(f["estado"], humo_real.FALLA)
        self.assertIn("descarga", f["arreglo"])

        # un snapshot de 1 KiB de ceros no es un modelo → FALLA «snapshot incompleto»
        repo = "mlx-community/Qwen3.5-2B-MLX-4bit"
        snap = os.path.join(vacio, f"models--{repo.replace('/', '--')}", "snapshots", "abc123")
        os.makedirs(snap)
        with open(os.path.join(snap, "model.safetensors"), "wb") as fh:
            fh.write(b"\x00" * 1024)
        g = humo_real.resuelve("chatmono", "texto", reg=self._reg(), instalado_fn=lambda i: True, hub=vacio)
        self.assertEqual(g["estado"], humo_real.FALLA)
        self.assertIn("incompleto", g["motivo"])
        self.assertIn("descargar", g["arreglo"])

    def test_snapshot_indice_shard_faltante_falla_y_completo_listo(self):
        """Criterio: índice con dos shards y solo uno presente → FALLA; índice con el shard presente → LISTO.

        Se usa una modalidad generable (texto, candidato Qwen); «imagen» no genera aquí."""
        repo = "mlx-community/Qwen3.5-2B-MLX-4bit"
        carpeta = f"models--{repo.replace('/', '--')}"

        # incompleto: el índice lista dos shards y solo existe el primero
        hub_a = tempfile.mkdtemp(prefix="hub-inc-")
        self.addCleanup(lambda: __import__("shutil").rmtree(hub_a, ignore_errors=True))
        snap_a = os.path.join(hub_a, carpeta, "snapshots", "rev1")
        os.makedirs(snap_a)
        with open(os.path.join(snap_a, "model-00001-of-00002.safetensors"), "wb") as fh:
            fh.write(struct.pack("<Q", 2) + b"{}")
        with open(os.path.join(snap_a, "model.safetensors.index.json"), "w", encoding="utf-8") as fh:
            json.dump({"weight_map": {"t": "model-00001-of-00002.safetensors",
                                      "u": "model-00002-of-00002.safetensors"}}, fh)
        f = humo_real.resuelve("chatmono", "texto", reg=self._reg(), instalado_fn=lambda i: True, hub=hub_a)
        self.assertEqual(f["estado"], humo_real.FALLA)
        self.assertIn("incompleto", f["motivo"])

        # completo: el índice lista un shard y ese shard existe → LISTO
        hub_b = tempfile.mkdtemp(prefix="hub-com-")
        self.addCleanup(lambda: __import__("shutil").rmtree(hub_b, ignore_errors=True))
        snap_b = os.path.join(hub_b, carpeta, "snapshots", "rev1")
        os.makedirs(snap_b)
        with open(os.path.join(snap_b, "model-00001-of-00001.safetensors"), "wb") as fh:
            fh.write(struct.pack("<Q", 2) + b"{}")
        with open(os.path.join(snap_b, "model.safetensors.index.json"), "w", encoding="utf-8") as fh:
            json.dump({"weight_map": {"t": "model-00001-of-00001.safetensors"}}, fh)
        g = humo_real.resuelve("chatmono", "texto", reg=self._reg(), instalado_fn=lambda i: True, hub=hub_b)
        self.assertEqual(g["estado"], humo_real.LISTO)
        self.assertEqual(g["modelo"], repo)

    def test_candidato_embeddings_es_pequeno_moderno(self):
        """Decisión (F8): el candidato de embeddings es EmbeddingGemma 2 (pequeño y moderno), no un 7B."""
        self.assertEqual(humo_real._CANDIDATOS["embeddings"], ["google/embeddinggemma-2"])

    def test_falla_no_instalable_sin_origen(self):
        """Decisión: no instalado y sin origen instalable → FALLA con arreglo de instalación."""
        reg = {"x": {"nombre": "X", "tipo": "chat", "gestion": "registro"}}  # sin origen
        f = humo_real.resuelve("x", "texto", reg=reg, instalado_fn=lambda i: False)
        self.assertEqual(f["estado"], humo_real.FALLA)
        self.assertIn("instalación", f["arreglo"])

    def test_resuelve_3d_no_generable_falla_aunque_haya_snapshot(self):
        """Una modalidad sin generador cableado (3d) sale FALLA «sin generador», aunque el snapshot esté completo.

        Sin el arreglo esta pareja salía LISTO (modelo + ejecutor de 3D); la guarda la corta antes de mirar el modelo."""
        reg = {"idol-sdk": {"nombre": "Idol", "tipo": "imagen", "gestion": "registro",
                            "origen": {"tipo": "github-tag", "repo": "x/y"}}}
        repo = "speridlabs/idol"
        hub = tempfile.mkdtemp(prefix="hub-idol-")
        self.addCleanup(lambda: __import__("shutil").rmtree(hub, ignore_errors=True))
        snap = os.path.join(hub, f"models--{repo.replace('/', '--')}", "snapshots", "aaaa")
        os.makedirs(snap)
        with open(os.path.join(snap, "model.safetensors"), "wb") as fh:
            fh.write(struct.pack("<Q", 2) + b"{}")  # cabecera válida: snapshot completo
        with parches_motores.parchear(motores, "es_dedicado", lambda i: False):
            g = humo_real.resuelve("idol-sdk", "3d", reg=reg, hub=hub, instalado_fn=lambda i: True)
        self.assertEqual(g["estado"], humo_real.FALLA)
        self.assertIn("sin generador cableado", g["motivo"])


class TestValidadores(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="prueba-humo-")
        self.addCleanup(lambda: __import__("shutil").rmtree(self.tmp, ignore_errors=True))

    def test_malla_ply_valida_y_corrupta(self):
        """Criterio: 3D con malla válida (PLY, ≥ 1 vértice); corrupta se rechaza."""
        ok = os.path.join(self.tmp, "malla.ply")
        _ply(ok, 5)
        self.assertEqual(humo_real.validar_malla(ok), 5)
        mal = os.path.join(self.tmp, "mala.ply")
        with open(mal, "wb") as f:
            f.write(b"no es ply")
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_real.validar_malla(mal)
        cero = os.path.join(self.tmp, "cero.ply")
        _ply(cero, 0)
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_real.validar_malla(cero)

    def test_medir_audio_con_doble_lee_wav_real(self):
        """Criterio: audio con `earshot measure`; duración finita > 0. El doble comprueba el WAV real."""
        wav = os.path.join(self.tmp, "a.wav")
        _wav(wav, 1.0)

        # doble que verifica el fichero real y devuelve una duración; mide el contrato de medir_audio.
        cmd = [sys.executable, "-c",
               "import json,sys,os; assert os.path.isfile(sys.argv[1]); print(json.dumps({'duration': 1.0}))",
               wav]
        self.assertEqual(humo_real.medir_audio(wav, comando=cmd), 1.0)

        cmd_cero = [sys.executable, "-c", "import json; print(json.dumps({'duration': 0.0}))"]
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_real.medir_audio(wav, comando=cmd_cero)

        cmd_mala = [sys.executable, "-c", "print('no json')"]
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_real.medir_audio(wav, comando=cmd_mala)

    def test_fotogramas_con_doble(self):
        """Criterio: vídeo con fotogramas > 0; 0 o basura se rechazan."""
        vid = os.path.join(self.tmp, "v.mp4")
        _escribir(vid, b"x", "wb")
        self.assertEqual(humo_real.fotogramas(vid, ffprobe=[sys.executable, "-c", "print(3)"]), 3)
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_real.fotogramas(vid, ffprobe=[sys.executable, "-c", "print(0)"])
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_real.fotogramas(vid, ffprobe=[sys.executable, "-c", "print('abc')"])

    def test_duracion_ffprobe_cubre_audio_sin_earshot(self):
        """Criterio: sin earshot, el chequeo mínimo de audio lo cubre ffprobe (duración finita > 0)."""
        wav = os.path.join(self.tmp, "a.wav")
        _wav(wav, 1.0)
        self.assertEqual(humo_real._duracion_ffprobe(wav, ffprobe=[sys.executable, "-c", "print(1.5)"]), 1.5)
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_real._duracion_ffprobe(wav, ffprobe=[sys.executable, "-c", "print(0)"])
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_real._duracion_ffprobe(wav, ffprobe=[sys.executable, "-c", "print('N/A')"])

    def test_medir_audio_cae_a_ffprobe_cuando_earshot_ausente(self):
        """Criterio: sin earshot, `medir_audio` cae a ffprobe en vez de fallar (earshot es opcional)."""
        wav = os.path.join(self.tmp, "a.wav")
        _wav(wav, 1.0)
        with mock.patch.object(humo_real.shutil, "which", return_value=None), \
             mock.patch.object(humo_real, "_EARSHOT", "/no/existe/earshot"), \
             mock.patch.object(humo_real, "_duracion_ffprobe", return_value=1.5) as ff:
            dur = humo_real.medir_audio(wav)
        self.assertEqual(dur, 1.5)
        ff.assert_called_once()

    def test_validar_salida_por_modalidad(self):
        """Criterio: texto no vacío, imagen con dimensiones, embeddings vector; corruptos se rechazan."""
        txt = os.path.join(self.tmp, "t.txt")
        _escribir(txt, "hola")
        humo_real.validar_salida("texto", txt)  # no lanza
        vacio = os.path.join(self.tmp, "v.txt")
        _escribir(vacio, "   ")
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_real.validar_salida("texto", vacio)

        png = os.path.join(self.tmp, "i.png")
        _png(png)
        humo_real.validar_salida("imagen", png)  # dimensiones y no vacía
        basuras = os.path.join(self.tmp, "i.bin")
        _escribir(basuras, b"\x00" * 100, "wb")
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_real.validar_salida("imagen", basuras)

        emb = os.path.join(self.tmp, "e.json")
        import json
        _escribir(emb, json.dumps([0.1, 0.2, 0.3]))
        humo_real.validar_salida("embeddings", emb)
        _escribir(emb, json.dumps([]))
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_real.validar_salida("embeddings", emb)

    def test_dependencia_ausente_avisa_con_accion(self):
        """Criterio: earshot es opcional; ffprobe se pide para audio/música/voz/vídeo como aviso honesto.

        La ausencia de earshot ya no es FALLA (el chequeo mínimo de audio lo cubre ffprobe). El mensaje de ffprobe
        no afirma que se autoinstala; lo declara como aviso y pide prepararlo. Texto no depende de ninguno."""
        # earshot ausente ya no dispara FALLA: lo que se pide es ffprobe (cubre el chequeo mínimo de audio).
        self.assertIn("ffprobe", humo_real._dependencia_ausente("audio", disponible=lambda n: False))
        self.assertIn("ffprobe", humo_real._dependencia_ausente("video", disponible=lambda n: False))
        self.assertNotIn("earshot", humo_real._dependencia_ausente("audio", disponible=lambda n: False))
        self.assertNotIn("Homebrew", humo_real._dependencia_ausente("video", disponible=lambda n: False))
        # El aviso no afirma que ffprobe se autoinstala; lo declara y pide prepararlo antes.
        self.assertIn("no lo autoinstala", humo_real._dependencia_ausente("video", disponible=lambda n: False))
        self.assertIsNone(humo_real._dependencia_ausente("audio", disponible=lambda n: True))
        self.assertIsNone(humo_real._dependencia_ausente("texto", disponible=lambda n: False))

    def test_validar_salida_audio_wav_real(self):
        """Criterio: audio WAV real pasa validación de formato; el doble de medición no toca earshot real."""
        wav = os.path.join(self.tmp, "a.wav")
        _wav(wav, 1.0)
        humo_real.validar_salida("audio", wav, medir=lambda r: 1.0)  # validar_audio real + medición inyectada
        mal = os.path.join(self.tmp, "mal.wav")
        _escribir(mal, b"RIFFxxxxWAVEbasura", "wb")
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_real.validar_salida("audio", mal, medir=lambda r: 1.0)


class TestEjecucion(unittest.TestCase):
    def setUp(self):
        # Aislamiento temporal propio (ver `_montar_aislamiento_prueba`); la suite no depende del
        # `BRIDA_TMP` que inyecten el runner o el preflight, y el guard sigue siendo no-tautológico.
        self.tmp = _montar_aislamiento_prueba(self.addCleanup)

    def _reg(self):
        return {"chatfix": {"nombre": "CF", "tipo": "chat", "gestion": "registro",
                            "humo_fixture": "rapid-chat", "humo": "rapid_mlx",
                            "origen": {"tipo": "pypi", "paquete": "x"}}}

    def test_compuerta_de_memoria_no_lanza(self):
        """Decisión: con cableada ≥ 60 GiB NO se lanza nada (el lanzador no se llama)."""
        lanzado = []
        estado, _ = humo_real.ejecutar(
            "chatfix", "texto", reg=self._reg(),
            medir=lambda: {"wired_gib": 61.0, "swap_gib": 0.0},
            lanzar=lambda *a: lanzado.append(a) or (FakeProc(), 1),
            generar=lambda *a: None, instalado_fn=lambda i: True)
        self.assertEqual(estado, humo_real.APLAZADA)
        self.assertEqual(lanzado, [])

    def test_cableada_mas_pesos_supera_corte_no_empieza(self):
        """Criterio: cableada + pesos > 84 GiB → no se empieza la carga (APLAZADA), sin lanzar."""
        # El corte de memoria se prueba con una modalidad generable (texto); «imagen» ya no genera.
        repo = "mlx-community/Qwen3.5-2B-MLX-4bit"  # candidato de texto en _CANDIDATOS
        hub = os.path.join(self.tmp, "hub")
        carpeta = os.path.join(hub, f"models--{repo.replace('/', '--')}")
        snap = os.path.join(carpeta, "snapshots", "aaaa")
        os.makedirs(snap)
        grande = os.path.join(snap, "grande.safetensors")
        with open(grande, "wb") as f:
            f.write(struct.pack("<Q", 2) + b"{}")  # cabecera safetensors válida (snapshot completo)
            f.truncate(36 * 1024 ** 3)  # esparso: getsize da 36 GiB sin usar disco
        reg = {"grande": {"nombre": "G", "tipo": "chat", "gestion": "registro",
                          "origen": {"tipo": "pypi", "paquete": "x"}}}  # sin fixture
        lanzado = []
        estado, detalle = humo_real.ejecutar(
            "grande", "texto", reg=reg, hub=hub,
            medir=lambda: {"wired_gib": 49.0, "swap_gib": 0.0},  # 49 < 60 → puede empezar
            lanzar=lambda *a: lanzado.append(a) or (FakeProc(), 1),
            generar=lambda *a: None,
            instalado_fn=lambda i: True)
        self.assertEqual(estado, humo_real.APLAZADA)
        self.assertIn("84", detalle)
        self.assertEqual(lanzado, [])

    def test_corte_durante_generacion_devuelve_aplazada(self):
        """Criterio: con cableada < 60 al empezar pero subiendo de 84 durante la generación, se corta."""
        cortado = threading.Event()

        def matar(proc):
            cortado.set()  # la vigilancia mata el grupo; la generación espera ese aviso

        lecturas = [{"wired_gib": 30.0, "swap_gib": 0.0},   # puede_empezar: 30 < 60 → empieza
                    {"wired_gib": 85.0, "swap_gib": 0.0}]   # vigilancia: 85 > 84 → corte
        estado_vista = {"n": 0}

        def medir():
            r = lecturas[min(estado_vista["n"], len(lecturas) - 1)]
            estado_vista["n"] += 1
            return r

        def generar(*a):
            cortado.wait(timeout=2)

        estado, detalle = humo_real.ejecutar(
            "chatfix", "texto", reg=self._reg(), medir=medir,
            lanzar=lambda *a: (FakeProc(ticks=10 ** 9), 1),
            generar=generar, matar=matar, terminar=lambda p, s: None, instalado_fn=lambda i: True,
            dormir=lambda s: None, intervalo=0)
        self.assertEqual(estado, humo_real.APLAZADA)
        self.assertIn("84", detalle)
        # El corte debe haber MATADO de verdad el proceso; `cortado` solo se activa si la vigilancia
        # llamó a `matar`. Si la mutación borra la llamada (`matar(proc)` → `pass`), esto falla.
        self.assertTrue(cortado.is_set(), "el corte no llamó a matar: la generación no fue interrumpida")

    def test_camino_feliz_ok_con_dobles(self):
        """Decisión: la pareja se ejecuta y valida (OK) con lanzador/generador/medición inyectados."""
        def generar(ident, mod, modelo, sandbox, puerto, destino):
            with open(destino, "w", encoding="utf-8") as f:
                f.write("respuesta de prueba")
        estado, detalle = humo_real.ejecutar(
            "chatfix", "texto", reg=self._reg(),
            medir=lambda: {"wired_gib": 30.0, "swap_gib": 0.0},
            lanzar=lambda *a: (FakeProc(ticks=0), 12345),
            generar=generar, instalado_fn=lambda i: True,
            dormir=lambda s: None, intervalo=0, terminar=lambda p, s: None)
        self.assertEqual(estado, humo_real.OK)
        self.assertIn("chatfix", detalle)

    def test_falla_si_generador_produce_texto_vacio(self):
        """Decisión: una salida inválida es FALLA de la pareja (validación la detecta)."""
        def generar(*a):  # escribe vacío
            _escribir(a[5], "")
        estado, detalle = humo_real.ejecutar(
            "chatfix", "texto", reg=self._reg(),
            medir=lambda: {"wired_gib": 30.0, "swap_gib": 0.0},
            lanzar=lambda *a: (FakeProc(ticks=0), 1),
            generar=generar, instalado_fn=lambda i: True,
            dormir=lambda s: None, intervalo=0, terminar=lambda p, s: None)
        self.assertEqual(estado, humo_real.FALLA)
        self.assertIn("no es válida", detalle)

    def test_ejecutar_pasa_dict_de_modelo_al_lanzador(self):
        """Decisión: el lanzador recibe el DICT del modelo, no su id."""
        visto = {}

        def lanzar(*a):
            visto["modelo"] = a[2]
            return FakeProc(ticks=0), 1

        def generar(*a):
            _escribir(a[5], "respuesta")

        estado, _ = humo_real.ejecutar(
            "chatfix", "texto", reg=self._reg(),
            medir=lambda: {"wired_gib": 30.0, "swap_gib": 0.0},
            lanzar=lanzar, generar=generar, instalado_fn=lambda i: True,
            dormir=lambda s: None, intervalo=0, terminar=lambda p, s: None)
        self.assertEqual(estado, humo_real.OK)
        self.assertIsInstance(visto["modelo"], dict)

    def test_vigilancia_no_bloquea_generacion(self):
        """Decisión: con un proceso que no termina solo, la generación aún ocurre y devuelve OK."""
        llamadas = {"generar": 0}

        def generar(*a):
            llamadas["generar"] += 1
            _escribir(a[5], "respuesta de prueba")

        estado, _ = humo_real.ejecutar(
            "chatfix", "texto", reg=self._reg(),
            medir=lambda: {"wired_gib": 30.0, "swap_gib": 0.0},
            lanzar=lambda *a: (FakeProc(ticks=10 ** 9), 1),
            generar=generar, instalado_fn=lambda i: True,
            dormir=lambda s: None, intervalo=0, terminar=lambda p, s: None)
        self.assertEqual(estado, humo_real.OK)
        self.assertEqual(llamadas["generar"], 1)

    def test_lanzador_rapid_mlx_usa_su_lanzador_de_produccion(self):
        """`rapid-mlx` se lanza con su lanzador de producción (`comando_backend` → `lanzador_rapid_mlx`, `python
        -m rapid_mlx serve`) con el binario del registro; nunca `mlx_lm.server` ni `llama-server` del PATH.
        Cambiar el `ident` cambia el argv (`--served-model-name`)."""
        raiz = tempfile.mkdtemp(prefix="runtimes-rapid-")
        pesos = tempfile.mkdtemp(prefix="pesos-rapid-")
        sandbox = tempfile.mkdtemp(prefix="sandbox-rapid-")
        for d in (raiz, pesos, sandbox):
            self.addCleanup(lambda d=d: __import__("shutil").rmtree(d, ignore_errors=True))
        binario = os.path.join(raiz, "rapid-mlx", "actual", "python3")
        os.makedirs(os.path.dirname(binario), exist_ok=True)
        _escribir(binario, "#!/bin/sh\nexit 0\n")
        os.chmod(binario, 0o755)
        modelo = {"ruta": pesos}
        vistos = []

        def _popen_spy(cmd, env, cwd):
            vistos.append(cmd)
            return FakeProc(ticks=0)

        with mock.patch.object(humo_real.rutas, "RUNTIMES_DEDICADOS", raiz), \
             mock.patch.object(humo_real, "_popen", _popen_spy), \
             mock.patch.object(humo_real, "_puerto_libre", lambda: 12345), \
             mock.patch.object(humo_real.humo_motores, "entorno_motor", lambda _s: {}), \
             parches_motores.parchear(humo_real.motores, "entorno_aislado", lambda _r: {}):
            proc, puerto = humo_real._lanzar_por_defecto("rapid-mlx", "texto", modelo, sandbox, 0.6, binario)
        self.assertEqual(puerto, 12345)
        argv = vistos[0]
        self.assertEqual(argv[0], binario, "argv[0] debe ser el binario de rapid-mlx, no el del PATH")
        self.assertIn("rapid_mlx", argv, "debe usar el lanzador de producción (módulo rapid_mlx)")
        self.assertIn("--served-model-name", argv, "el ident debe entrar en el argv como nombre servido")
        self.assertNotIn("mlx_lm.server", argv)
        self.assertNotIn("llama-server", " ".join(map(str, argv)))

    def test_cambiar_ident_cambia_el_argv(self):
        """El `ident` entra en el argv del lanzador de producción y cambiarlo lo cambia (la cableadura
        genérica lo ignoraba). Dos motores de la rama llama-server dan argv distintos según su ident."""
        pesos = tempfile.mkdtemp(prefix="pesos-ident-")
        sandbox = tempfile.mkdtemp(prefix="sandbox-ident-")
        self.addCleanup(lambda: __import__("shutil").rmtree(pesos, ignore_errors=True))
        self.addCleanup(lambda: __import__("shutil").rmtree(sandbox, ignore_errors=True))
        vistos = []

        def _popen_spy(cmd, env, cwd):
            vistos.append(cmd)
            return FakeProc(ticks=0)

        with mock.patch.object(humo_real, "_popen", _popen_spy), \
             mock.patch.object(humo_real, "_puerto_libre", lambda: 12345), \
             mock.patch.object(humo_real.humo_motores, "entorno_motor", lambda _s: {}), \
             parches_motores.parchear(humo_real.motores, "entorno_aislado", lambda _r: {}):
            humo_real._lanzar_por_defecto("llamacpp", "texto", {"ruta": pesos}, sandbox, 0.5, "/raiz/a")
            humo_real._lanzar_por_defecto("atomic", "texto", {"ruta": pesos}, sandbox, 0.5, "/raiz/a")
        self.assertNotEqual(vistos[0], vistos[1], "cambiar el ident debe cambiar el argv")
        self.assertIn("llamacpp", vistos[0])
        self.assertIn("atomic", vistos[1])

    def test_instalacion_aplazada_se_caza_antes_que_sinmotor(self):
        """`Aplazada` hereda de `SinMotor`; debe cazarse antes para devolver APLAZADA, no NO_INSTALABLE."""
        def instalar_aplazada(*a, **k):
            raise motores.Aplazada("el motor está ocupado por otra carga")

        with parches_motores.parchear(motores, "instalar", instalar_aplazada):
            estado, detalle = humo_real.ejecutar(
                "chatfix", "texto", reg=self._reg(),
                medir=lambda: {"wired_gib": 30.0, "swap_gib": 0.0},
                lanzar=lambda *a: (FakeProc(ticks=0), 1), generar=lambda *a: None,
                instalado_fn=lambda i: False, dormir=lambda s: None, intervalo=0,
                terminar=lambda p, s: None)
        self.assertEqual(estado, humo_real.APLAZADA)
        self.assertIn("ocupado", detalle)

    def test_instalacion_ok_permite_lanzar(self):
        """Una instalación correcta deja continuar hasta la generación y la validación."""
        lanzado = []

        def instalar_ok(*a, **k):
            return {"binario": "x"}

        def generar_escribe(*a):
            with open(a[5], "w", encoding="utf-8") as f:
                f.write("ok")

        with parches_motores.parchear(motores, "instalar", instalar_ok):
            estado, _ = humo_real.ejecutar(
                "chatfix", "texto", reg=self._reg(),
                medir=lambda: {"wired_gib": 30.0, "swap_gib": 0.0},
                lanzar=lambda *a: lanzado.append(a) or (FakeProc(ticks=0), 1),
                generar=generar_escribe, instalado_fn=lambda i: False,
                dormir=lambda s: None, intervalo=0, terminar=lambda p, s: None)
        self.assertEqual(estado, humo_real.OK)
        self.assertEqual(len(lanzado), 1, "la instalación correcta debe permitir lanzar")

    def test_instalacion_sinmotor_da_no_instalable(self):
        """Un motor que no se puede instalar devuelve NO_INSTALABLE."""
        def instalar_sinmotor(*a, **k):
            raise motores.SinMotor("el motor no existe en el registro")

        with parches_motores.parchear(motores, "instalar", instalar_sinmotor):
            estado, detalle = humo_real.ejecutar(
                "chatfix", "texto", reg=self._reg(),
                medir=lambda: {"wired_gib": 30.0, "swap_gib": 0.0},
                lanzar=lambda *a: (FakeProc(ticks=0), 1), generar=lambda *a: None,
                instalado_fn=lambda i: False, dormir=lambda s: None, intervalo=0,
                terminar=lambda p, s: None)
        self.assertEqual(estado, humo_real.NO_INSTALABLE)
        self.assertIn("no existe", detalle)

    def test_instalacion_oserror_da_falla(self):
        """Un fallo de instalación (OSError) devuelve FALLA, no una explosión."""
        def instalar_roto(*a, **k):
            raise OSError("sin espacio en disco")

        with parches_motores.parchear(motores, "instalar", instalar_roto):
            estado, detalle = humo_real.ejecutar(
                "chatfix", "texto", reg=self._reg(),
                medir=lambda: {"wired_gib": 30.0, "swap_gib": 0.0},
                lanzar=lambda *a: (FakeProc(ticks=0), 1), generar=lambda *a: None,
                instalado_fn=lambda i: False, dormir=lambda s: None, intervalo=0,
                terminar=lambda p, s: None)
        self.assertEqual(estado, humo_real.FALLA)
        self.assertIn("la instalación falló", detalle)

    def test_matar_grupo_mata_proceso_real(self):
        """`_matar_grupo` termina de verdad un proceso real propio (poll() deja de ser None)."""
        proc = subprocess.Popen(["sleep", "30"], start_new_session=True)
        self.addCleanup(lambda: proc.poll() is None and proc.kill())
        humo_real._matar_grupo(proc)
        self.assertIsNotNone(proc.poll(), "el proceso debe haber terminado tras matar su grupo")

    def test_carga_real_sin_aislamiento_se_niega(self):
        """Decisión: sin GESTOR_PRUEBA, --carga-real se niega (salida ≠ 0) y no crea nada bajo el HOME."""
        home = tempfile.mkdtemp(prefix="home-sin-aislamiento-")
        self.addCleanup(lambda: __import__("shutil").rmtree(home, ignore_errors=True))
        # Sin GESTOR_PRUEBA el subproceso resuelve raíces de producción: una configuración temporal con su
        # biblioteca dentro del temporal evita que la detección enumere /Volumes (el HOME queda intacto).
        cfg = tempfile.mkdtemp(prefix="config-sin-aislamiento-")
        self.addCleanup(lambda: __import__("shutil").rmtree(cfg, ignore_errors=True))
        biblioteca = os.path.join(cfg, "volumen", "AI")
        raices = {"nvme": biblioteca, "hf_hub": os.path.join(biblioteca, "huggingface", "hub"),
                  "runtimes": os.path.join(biblioteca, "runtimes"),
                  "generaciones": os.path.join(biblioteca, "generaciones"),
                  "estado": os.path.join(biblioteca, "estado")}
        for ruta in raices.values():
            os.makedirs(ruta, exist_ok=True)
        with open(os.path.join(cfg, "raices.json"), "w", encoding="utf-8") as f:
            json.dump(raices, f)
        env = {k: v for k, v in os.environ.items()
               if k not in ("GESTOR_PRUEBA", "BRIDA_TMP", "GESTOR_PRUEBA_RAIZ", "GESTOR_TMP_PRUEBAS")}
        env["HOME"] = home
        env["BRIDA_CONFIG_DIR"] = cfg
        r = subprocess.run([sys.executable, "-B", "-m", "gestor_modelos.humo_real",
                            "--carga-real", "chatfix", "texto"],
                           env=env, cwd=LIB, capture_output=True, text=True, timeout=60)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("GESTOR_PRUEBA", r.stderr)
        self.assertEqual(os.listdir(home), [])

    def test_aislamiento_rechaza_brida_tmp_fuera_de_un_temporal(self):
        """BRIDA_TMP debe vivir bajo una carpeta temporal; una carpeta que no lo es se niega."""
        gp = tempfile.mkdtemp(prefix="gp-aislamiento-")
        self.addCleanup(lambda: __import__("shutil").rmtree(gp, ignore_errors=True))
        with mock.patch.dict(os.environ, {"GESTOR_PRUEBA": gp, "BRIDA_TMP": "/etc"}, clear=False):
            ok, motivo = humo_real._aislamiento()
        self.assertFalse(ok)
        self.assertIn("temporal", motivo)

    def test_es_temporal_acepta_raices_del_sistema(self):
        """`_es_temporal` reconoce el temporal del proceso y rechaza rutas ajenas a él."""
        self.assertTrue(humo_real._es_temporal(tempfile.gettempdir()))
        self.assertFalse(humo_real._es_temporal("/etc"))

    def test_aislamiento_rechaza_brida_tmp_no_temporal_aunque_coincida_con_rutas(self):
        """Un BRIDA_TMP no temporal se rechaza AUNQUE coincida con rutas.BRIDA_TMP (la guarda no es tautológica).

        Con la raíz tautológica `rutas.BRIDA_TMP` en `_es_temporal` esta prueba FALLABA: la guarda aceptaba la
        carpeta sólo por coincidir con esa variable. Sin ella debe rechazarla."""
        gp = tempfile.mkdtemp(prefix="gp-coincidencia-")
        self.addCleanup(lambda: __import__("shutil").rmtree(gp, ignore_errors=True))
        with mock.patch.object(humo_real.rutas, "BRIDA_TMP", "/etc"), \
             mock.patch.dict(os.environ, {"GESTOR_PRUEBA": gp, "BRIDA_TMP": "/etc"}, clear=False):
            ok, motivo = humo_real._aislamiento()
        self.assertFalse(ok)
        self.assertIn("temporal", motivo)

    def test_lanzador_sin_doble_informa_causa_real(self):
        """El lanzador propaga la causa REAL de la fixture ausente; no la informa como «lanzamiento pendiente».

        NO se sustituye `humo_fixtures.asegurar`. Con `GESTOR_PRUEBA` activo (lo monta el setUp) y sin carpeta de
        fixture, `asegurar` lanza `FixtureAusente` y `_ruta_modelo` la propaga."""
        reg = {"chatfix": {"nombre": "CF", "tipo": "chat", "gestion": "registro",
                            "humo_fixture": "rapid-chat", "origen": {"tipo": "pypi", "paquete": "x"}}}
        modelo = humo_real.modelo_para("chatfix", "texto", reg=reg, hub="/hub-que-no-existe")
        self.assertIsNotNone(modelo, "la fixture rapid-chat debe resolverse en seco")
        self.assertTrue(modelo.get("fixture"))
        with self.assertRaises(Exception) as ctx:
            with parches_motores.parchear(humo_real.motores, "registro", lambda: reg), \
                 mock.patch.object(humo_real.humo_motores, "entorno_motor", lambda _s: {}), \
                 parches_motores.parchear(humo_real.motores, "entorno_aislado", lambda _r: {}), \
                 mock.patch.object(humo_real, "_puerto_libre", lambda: 12345):
                humo_real._lanzar_por_defecto("chatfix", "texto", modelo, "/sandbox", 0.5, "/binario/falso")
        e = ctx.exception
        self.assertIsInstance(e, humo_real.humo_fixtures.FixtureAusente,
                              f"causa real esperada FixtureAusente, llegó {type(e).__name__}: {e}")
        self.assertIn("en pruebas no se descarga", str(e))
        self.assertNotIn("pendiente", str(e))

    def test_lanzador_3d_no_generable_corta_antes_de_popen(self):
        """El lanzador por defecto corta una modalidad no generable (3d) ANTES de _popen.

        Sin el arreglo SÍ se llegaba a _popen (mlx_lm.server con pesos de 3D); la guarda aborta
        antes."""
        reg = {"idol-sdk": {"nombre": "Idol", "tipo": "imagen", "gestion": "registro",
                            "origen": {"tipo": "github-tag", "repo": "x/y"}}}
        repo = "speridlabs/idol"
        hub = tempfile.mkdtemp(prefix="hub-idol-launch-")
        self.addCleanup(lambda: __import__("shutil").rmtree(hub, ignore_errors=True))
        snap = os.path.join(hub, f"models--{repo.replace('/', '--')}", "snapshots", "aaaa")
        os.makedirs(snap)
        with open(os.path.join(snap, "model.safetensors"), "wb") as fh:
            fh.write(struct.pack("<Q", 2) + b"{}")  # cabecera válida: snapshot completo (mlx sin el arreglo)
        modelo = humo_real.modelo_para("idol-sdk", "3d", reg=reg, hub=hub)
        self.assertIsNotNone(modelo)
        argv = []

        def _popen_spy(cmd, env, cwd):
            argv.append(cmd)
            return FakeProc(ticks=0)

        with mock.patch.object(humo_real, "_popen", _popen_spy), \
             mock.patch.object(humo_real, "_puerto_libre", lambda: 12345), \
             parches_motores.parchear(humo_real.motores, "registro", lambda: reg), \
             mock.patch.object(humo_real.humo_motores, "entorno_motor", lambda _s: {}), \
             parches_motores.parchear(humo_real.motores, "entorno_aislado", lambda _r: {}):
            with self.assertRaises(RuntimeError) as ctx:
                humo_real._lanzar_por_defecto("idol-sdk", "3d", modelo, "/sandbox", 2.87, "/binario/falso")
        self.assertEqual(argv, [], "F2 debe cortar antes de _popen")
        self.assertIn("sin generador cableado", str(ctx.exception))

    def test_lanzador_llamacpp_prism_usa_su_binario_no_el_path(self):
        """`llamacpp-prism` se lanza con el binario del fork de PrismML (del registro), no con el
        `llama-server` del PATH; `requiere_fork` exige que ese binario exista y sea ejecutable. El `ident`
        entra en el argv (`--alias`), así que cambiarlo cambia el argv."""
        raiz = tempfile.mkdtemp(prefix="runtimes-prism-")
        pesos = tempfile.mkdtemp(prefix="pesos-prism-")
        sandbox = tempfile.mkdtemp(prefix="sandbox-prism-")
        for d in (raiz, pesos, sandbox):
            self.addCleanup(lambda d=d: __import__("shutil").rmtree(d, ignore_errors=True))
        binario = os.path.join(raiz, "llamacpp-prism", "actual", "llama-server")
        os.makedirs(os.path.dirname(binario), exist_ok=True)
        _escribir(binario, "#!/bin/sh\nexit 0\n")
        os.chmod(binario, 0o755)
        vistos = []

        def _popen_spy(cmd, env, cwd):
            vistos.append(cmd)
            return FakeProc(ticks=0)

        with mock.patch.object(humo_real, "_popen", _popen_spy), \
             mock.patch.object(humo_real, "_puerto_libre", lambda: 12345), \
             mock.patch.object(humo_real.humo_motores, "entorno_motor", lambda _s: {}), \
             parches_motores.parchear(humo_real.motores, "entorno_aislado", lambda _r: {}):
            proc, puerto = humo_real._lanzar_por_defecto("llamacpp-prism", "texto", {"ruta": pesos},
                                                         sandbox, 0.5, binario)
        self.assertEqual(puerto, 12345)
        argv = vistos[0]
        self.assertEqual(argv[0], binario, "argv[0] debe ser el binario de PrismML, no el llama-server del PATH")
        self.assertNotIn("/opt/homebrew/bin/llama-server", argv)
        self.assertIn("--alias", argv)
        self.assertIn("llamacpp-prism", argv, "el ident debe entrar en el argv")

    def test_lanzador_prism_con_llama_server_de_homebrew_no_arranca(self):
        """`llamacpp-prism` con el `llama-server` de Homebrew NO arranca: `requiere_fork` exige el fork propio de
        PrismML. Quitar `spec["requiere_fork"]` haría caer esta prueba."""
        pesos = tempfile.mkdtemp(prefix="pesos-prismhb-")
        sandbox = tempfile.mkdtemp(prefix="sandbox-prismhb-")
        self.addCleanup(lambda: __import__("shutil").rmtree(pesos, ignore_errors=True))
        self.addCleanup(lambda: __import__("shutil").rmtree(sandbox, ignore_errors=True))
        vistos = []

        def _popen_spy(cmd, env, cwd):
            vistos.append(cmd)
            return FakeProc(ticks=0)

        with mock.patch.object(humo_real, "_popen", _popen_spy), \
             mock.patch.object(humo_real, "_puerto_libre", lambda: 12345), \
             mock.patch.object(humo_real.humo_motores, "entorno_motor", lambda _s: {}), \
             parches_motores.parchear(humo_real.motores, "entorno_aislado", lambda _r: {}):
            with self.assertRaises(RuntimeError) as ctx:
                humo_real._lanzar_por_defecto("llamacpp-prism", "texto", {"ruta": pesos}, sandbox, 0.5,
                                              "/opt/homebrew/bin/llama-server")
        self.assertEqual(vistos, [], "el fork de PrismML no debe llegar a _popen con el binario de Homebrew")
        self.assertIn("llama.cpp con soporte propio", str(ctx.exception))

    def test_lanzador_motor_sin_lanzador_no_popen(self):
        """Un motor sin camino de producción (fuera de `_MOTOR_MCODE`) lanza `SinLanzador` y no llama a
        `_popen` (no arranca nada); `ejecutar` lo traduce a SIN_LANZADOR."""
        sandbox = tempfile.mkdtemp(prefix="sandbox-sinlanz-")
        pesos = tempfile.mkdtemp(prefix="pesos-sinlanz-")
        self.addCleanup(lambda: __import__("shutil").rmtree(sandbox, ignore_errors=True))
        self.addCleanup(lambda: __import__("shutil").rmtree(pesos, ignore_errors=True))
        vistos = []

        def _popen_spy(cmd, env, cwd):
            vistos.append(cmd)
            return FakeProc(ticks=0)

        with mock.patch.object(humo_real, "_popen", _popen_spy), \
             mock.patch.object(humo_real, "_puerto_libre", lambda: 12345), \
             mock.patch.object(humo_real.humo_motores, "entorno_motor", lambda _s: {}), \
             parches_motores.parchear(humo_real.motores, "entorno_aislado", lambda _r: {}):
            with self.assertRaises(humo_real.SinLanzador) as ctx:
                humo_real._lanzar_por_defecto("sin-rama", "texto", {"ruta": pesos}, sandbox, 0.5, "/binario/falso")
        self.assertEqual(vistos, [], "un motor sin lanzador no debe llegar a _popen")
        self.assertIn("sin-rama", str(ctx.exception))

    def test_lanzar_sin_binario_no_arranca(self):
        """`_lanzar_por_defecto` sin binario del registro lanza RuntimeError y NO llama a `_popen`. La rama
        llama-server de `comando_backend` caería en el `llama-server` de Homebrew (prohibido); la guarda
        corta antes. Cubre `llamacpp` (llama-server) y `llamacpp-prism` (fork)."""
        pesos = tempfile.mkdtemp(prefix="pesos-sinbin-")
        sandbox = tempfile.mkdtemp(prefix="sandbox-sinbin-")
        self.addCleanup(lambda: __import__("shutil").rmtree(pesos, ignore_errors=True))
        self.addCleanup(lambda: __import__("shutil").rmtree(sandbox, ignore_errors=True))
        vistos = []

        def _popen_spy(cmd, env, cwd):
            vistos.append(cmd)
            return FakeProc(ticks=0)

        with mock.patch.object(humo_real, "_popen", _popen_spy), \
             mock.patch.object(humo_real, "_puerto_libre", lambda: 12345), \
             mock.patch.object(humo_real.humo_motores, "entorno_motor", lambda _s: {}), \
             parches_motores.parchear(humo_real.motores, "entorno_aislado", lambda _r: {}):
            for ident in ("llamacpp", "llamacpp-prism"):
                with self.assertRaises(RuntimeError) as ctx:
                    humo_real._lanzar_por_defecto(ident, "texto", {"ruta": pesos}, sandbox, 0.5, None)
                self.assertIn("sin binario del registro", str(ctx.exception))
        self.assertEqual(vistos, [], "sin binario del registro no debe llegar a _popen")

    def test_ya_instalado_en_runtimes_no_se_reinstala(self):
        """Un motor ya instalado en la raíz de `--runtimes` no se reinstala; su binario sale de esa raíz
        recibida y se pasa al lanzador (no del PATH ni de la raíz predeterminada)."""
        raiz = tempfile.mkdtemp(prefix="runtimes-yainst-")
        self.addCleanup(lambda: __import__("shutil").rmtree(raiz, ignore_errors=True))
        binario_raiz = os.path.join(raiz, "chatfix", "actual", "bin")
        lanzados = []

        def instalar_no_debe_llamar(*a, **k):
            raise AssertionError("un motor ya instalado no debe reinstalarse")

        def generar_escribe(*a):
            with open(a[5], "w", encoding="utf-8") as f:
                f.write("ok")

        with parches_motores.parchear(motores, "instalar", instalar_no_debe_llamar), \
             mock.patch.object(humo_real, "_binario_instalado", lambda i, r: binario_raiz):
            estado, detalle = humo_real.ejecutar(
                "chatfix", "texto", reg=self._reg(), runtimes=raiz,
                medir=lambda: {"wired_gib": 30.0, "swap_gib": 0.0},
                lanzar=lambda *a: lanzados.append(a) or (FakeProc(ticks=0), 1),
                generar=generar_escribe, instalado_fn=lambda i: True,
                dormir=lambda s: None, intervalo=0, terminar=lambda p, s: None)
        self.assertEqual(estado, humo_real.OK, detalle)
        self.assertEqual(len(lanzados), 1, "debe lanzar una vez")
        self.assertEqual(lanzados[0][5], binario_raiz, "el binario del lanzador debe salir de la raíz recibida")

    def test_sin_lanzador_de_produccion_no_instala_d_m5(self):
        """Un motor sin lanzador de producción (fuera de `_MOTOR_MCODE`) no se instala: `ejecutar` devuelve
        SIN_LANZADOR ANTES de gastar la instalación. Sólo aplica al lanzador real; los dobles de las demás
        pruebas inyectan `lanzar` y simulan un motor lanzable, por eso sus ident sintéticos no cambian."""
        instalado = []

        def instalar_spy(*a, **k):
            instalado.append(a)
            return {"ruta": "/binario/falso", "binario": "/binario/falso"}

        with parches_motores.parchear(motores, "instalar", instalar_spy):
            estado, detalle = humo_real.ejecutar(
                "chatfix", "texto", reg=self._reg(),
                medir=lambda: {"wired_gib": 30.0, "swap_gib": 0.0},
                generar=lambda *a: None, instalado_fn=lambda i: False,
                dormir=lambda s: None, intervalo=0, terminar=lambda p, s: None)
        self.assertEqual(estado, humo_real.SIN_LANZADOR, detalle)
        self.assertEqual(instalado, [], "un motor sin lanzador de producción no debe instalarse")

    def test_binario_instalado_apunta_a_la_raiz_recibida(self):
        """`_binario_instalado` resuelve el binario en la raíz recibida (--runtimes): apunta
        `rutas.RUNTIMES_DEDICADOS` a esa raíz sólo durante la resolución y la restaura al salir."""
        raiz = tempfile.mkdtemp(prefix="raiz-f3-")
        self.addCleanup(lambda: __import__("shutil").rmtree(raiz, ignore_errors=True))
        anterior = humo_real.rutas.RUNTIMES_DEDICADOS
        visto = {}

        def fake_binario(ident):
            visto["raiz"] = humo_real.rutas.RUNTIMES_DEDICADOS
            return os.path.join(raiz, "m", "actual", "b")

        with parches_motores.parchear(humo_real.motores, "binario", fake_binario):
            r = humo_real._binario_instalado("m", raiz)
        self.assertEqual(visto["raiz"], raiz, "debe apuntar RUNTIMES_DEDICADOS a la raíz recibida")
        self.assertEqual(r, os.path.join(raiz, "m", "actual", "b"))
        self.assertEqual(humo_real.rutas.RUNTIMES_DEDICADOS, anterior, "debe restaurar la raíz anterior")

    def test_caches_hf_del_motor_van_al_sandbox(self):
        """El entorno del proceso lanzado no cuelga de `rutas.NVME` (volumen real bajo GESTOR_PRUEBA):
        `HF_XET_CACHE` y `HF_ASSETS_CACHE` van al sandbox. Se llama SIN parchear `entorno_motor`."""
        sandbox = tempfile.mkdtemp(prefix="sandbox-n1-")
        pesos = tempfile.mkdtemp(prefix="pesos-n1-")
        self.addCleanup(lambda: __import__("shutil").rmtree(sandbox, ignore_errors=True))
        self.addCleanup(lambda: __import__("shutil").rmtree(pesos, ignore_errors=True))
        env_visto = {}

        def _popen_spy(cmd, env, cwd):
            env_visto.update(env)
            return FakeProc(ticks=0)

        # NO se parchea `humo_motores.entorno_motor` (fija las cachés bajo `rutas.NVME`) ni `entorno_aislado`
        # (que en producción re-enraça TORCH_HOME al sandbox): se comprueba el entorno real lanzado.
        with mock.patch.object(humo_real, "_popen", _popen_spy), \
             mock.patch.object(humo_real, "_puerto_libre", lambda: 12345):
            humo_real._lanzar_por_defecto("llamacpp", "texto", {"ruta": pesos}, sandbox, 0.5, "/raiz/b")
        self.assertTrue(env_visto, "_popen debe haberse llamado")
        cuelgan = [v for v in env_visto.values() if isinstance(v, str) and v.startswith(humo_real.rutas.NVME)]
        self.assertEqual(cuelgan, [], f"ningún valor del entorno debe colgar de rutas.NVME: {cuelgan}")
        self.assertEqual(env_visto["HF_XET_CACHE"], os.path.join(sandbox, "hf-xet"))
        self.assertEqual(env_visto["HF_ASSETS_CACHE"], os.path.join(sandbox, "hf-assets"))

    def test_motor_lanzado_hf_hub_offline(self):
        """El entorno del motor lanzado lleva `HF_HUB_OFFLINE=1`, para que no descargue ni actualice nada en el
        almacenamiento real (solo lectura)."""
        pesos = tempfile.mkdtemp(prefix="pesos-offline-")
        sandbox = tempfile.mkdtemp(prefix="sandbox-offline-")
        self.addCleanup(lambda: __import__("shutil").rmtree(pesos, ignore_errors=True))
        self.addCleanup(lambda: __import__("shutil").rmtree(sandbox, ignore_errors=True))
        env_visto = {}

        def _popen_spy(cmd, env, cwd):
            env_visto.update(env)
            return FakeProc(ticks=0)

        with mock.patch.object(humo_real, "_popen", _popen_spy), \
             mock.patch.object(humo_real, "_puerto_libre", lambda: 12345), \
             mock.patch.object(humo_real.humo_motores, "entorno_motor", lambda _s: {}), \
             parches_motores.parchear(humo_real.motores, "entorno_aislado", lambda _r: {}):
            humo_real._lanzar_por_defecto("llamacpp", "texto", {"ruta": pesos}, sandbox, 0.5, "/raiz/b")
        self.assertEqual(env_visto.get("HF_HUB_OFFLINE"), "1", "el motor lanzado debe ir en modo offline (D-m4)")

    def test_ruta_modelo_sólo_permite_descarga_con_bandera_d2(self):
        """`_ruta_modelo` pasa `permitir_en_pruebas=True` a `asegurar` sólo cuando la ejecución real fija la
        bandera en el dict del modelo; sin bandera se niega (la suite no descarga nada). Se stubbea `asegurar`
        para verificar el hilado sin descargar de verdad."""
        fixture = mock.Mock()
        fixture.ruta_modelo.return_value = "/aislamiento/humo/rapid-chat/modelo"
        modelo = {"id": "rapid-chat", "fixture": True, "ruta": None}
        with mock.patch.object(humo_real.humo_fixtures, "asegurar", return_value=fixture) as asegurar:
            ruta = humo_real._ruta_modelo("m", {**modelo, "permitir_descarga_fixture": True})
        self.assertEqual(ruta, "/aislamiento/humo/rapid-chat/modelo")
        asegurar.assert_called_once_with("rapid-chat", permitir_en_pruebas=True)
        # Sin bandera: `asegurar` recibe permitir_en_pruebas=False y se niega en pruebas y propaga la causa.
        with mock.patch.object(humo_real.humo_fixtures, "asegurar",
                               side_effect=humo_real.humo_fixtures.FixtureAusente("x")) as asegurar2:
            with self.assertRaises(humo_real.humo_fixtures.FixtureAusente):
                humo_real._ruta_modelo("m", modelo)
        asegurar2.assert_called_once_with("rapid-chat", permitir_en_pruebas=False)

    def test_resuelve_dedicado_gatea_sólo_sin_raíz_de_runtimes_recibida(self):
        """El gate de runtimes del motor dedicado usa la raíz recibida; con carpeta existente no gatea por ahí."""
        import shutil as _shutil
        reg = {"dedicado": {"nombre": "D", "tipo": "chat", "gestion": "registro",
                            "origen": {"tipo": "pypi", "paquete": "x"}}}
        ausente = tempfile.mkdtemp(prefix="runtimes-falta-")
        _shutil.rmtree(ausente)  # raíz de runtimes inexistente a propósito
        with parches_motores.parchear(motores, "es_dedicado", lambda i: True):
            g = humo_real.resuelve("dedicado", "texto", reg=reg, instalado_fn=lambda i: True,
                                   runtimes=ausente, hub="/hub-que-no-existe")
        self.assertEqual(g["estado"], humo_real.NO_INSTALABLE)
        self.assertIn("runtimes", g["motivo"])
        # Con una raíz de runtimes existente, el gate no dispara (la pareja puede fallar por otro motivo).
        presente = tempfile.mkdtemp(prefix="runtimes-ok-")
        self.addCleanup(lambda: _shutil.rmtree(presente, ignore_errors=True))
        with parches_motores.parchear(motores, "es_dedicado", lambda i: True):
            g2 = humo_real.resuelve("dedicado", "texto", reg=reg, instalado_fn=lambda i: True,
                                    runtimes=presente, hub="/hub-que-no-existe")
        self.assertNotIn("raíz de runtimes", g2.get("motivo") or "")


class TestTablaYLotes(unittest.TestCase):
    def setUp(self):
        # `test_lote_ejecuta_motores_uno_a_la_vez` ejercita `ejecutar_lote`→`ejecutar`→`_aislamiento()`, que
        # exige un `BRIDA_TMP` temporal; se monta uno propio (ver `_montar_aislamiento_prueba`).
        _montar_aislamiento_prueba(self.addCleanup)

    def _filas(self):
        return [
            {"motor": "a", "modalidad": "texto", "estado": humo_real.LISTO, "instalado": True, "pesos_gib": 0.5, "motivo": "x"},
            {"motor": "b", "modalidad": "imagen", "estado": humo_real.FALLA, "arreglo": "unidad X", "motivo": "roto"},
            {"motor": "c", "modalidad": "texto", "estado": humo_real.NO_INSTALABLE, "motivo": "conocido"},
            {"motor": "d", "modalidad": "texto", "estado": humo_real.LISTO, "instalado": False, "pesos_gib": 1.0, "motivo": "x"},
        ]

    def test_tabla_markdown_con_arreglo_por_falla(self):
        """Criterio: tabla motor × modalidad; cada FALLA lleva arreglo de una línea."""
        t = humo_real.tabla(self._filas())
        self.assertIn("| Motor | Modalidad | Estado |", t)
        self.assertIn("FALLA", t)
        self.assertIn("unidad X", t)
        self.assertIn("NO_INSTALABLE", t)

    def test_lotes_hasta_ocho_motores_solo_listo(self):
        """Criterio: lotes de ≤ 8 motores, solo LISTO, determinista; instalados primero."""
        filas = [{"motor": f"m{i}", "modalidad": "texto", "estado": humo_real.LISTO,
                  "instalado": i < 3, "pesos_gib": 1.0, "motivo": "x"} for i in range(20)]
        filas.append({"motor": "nf", "modalidad": "texto", "estado": humo_real.FALLA, "motivo": "y"})
        lotes = humo_real.plan_lotes(filas, tam=8)
        self.assertLessEqual(len(lotes), 3)
        self.assertTrue(all(len(l["motores"]) <= 8 for l in lotes))
        self.assertTrue(all("nf" not in l["motores"] for l in lotes))
        # determinista: dos llamadas idénticas
        self.assertEqual(lotes, humo_real.plan_lotes(filas, tam=8))
        # instalados primero: el primer lote contiene m0, m1, m2
        self.assertTrue(set(lotes[0]["motores"]) & {"m0", "m1", "m2"})

    def test_resumen_cuenta_estados(self):
        r = humo_real.resumen(self._filas())
        self.assertEqual(r["total"], 4)
        self.assertEqual(r["por_estado"][humo_real.LISTO], 2)
        self.assertEqual(r["por_estado"][humo_real.FALLA], 1)

    def test_lote_ejecuta_motores_uno_a_la_vez(self):
        """Decisión: el bucle ejecuta las parejas LISTO del lote una cada vez y libera al terminar."""
        filas = [
            {"motor": "a", "modalidad": "texto", "estado": humo_real.LISTO, "instalado": True, "pesos_gib": 0.5, "motivo": "x"},
            {"motor": "b", "modalidad": "texto", "estado": humo_real.LISTO, "instalado": True, "pesos_gib": 0.5, "motivo": "x"},
            {"motor": "c", "modalidad": "texto", "estado": humo_real.FALLA, "motivo": "y"},
        ]
        reg = {m: {"nombre": m.upper(), "tipo": "chat", "gestion": "registro", "humo_fixture": "rapid-chat",
                   "origen": {"tipo": "pypi", "paquete": "x"}} for m in ("a", "b", "c")}
        ejecutados = []

        def lanzar(*a):
            ejecutados.append(a[0])
            return FakeProc(ticks=0), 1

        def generar(*a):
            _escribir(a[5], "ok")

        resultados = humo_real.ejecutar_lote(
            filas, 1, reg=reg, medir=lambda: {"wired_gib": 30.0, "swap_gib": 0.0},
            lanzar=lanzar, generar=generar, instalado_fn=lambda i: True,
            dormir=lambda s: None, intervalo=0, terminar=lambda p, s: None)
        self.assertIsNotNone(resultados)
        self.assertEqual([r["motor"] for r in resultados], ["a", "b"])  # solo LISTO, uno cada vez
        self.assertEqual(ejecutados, ["a", "b"])
        self.assertTrue(all(r["estado"] == humo_real.OK for r in resultados))
        self.assertIsNone(humo_real.ejecutar_lote(filas, 5))  # lote inexistente


if __name__ == "__main__":
    unittest.main()