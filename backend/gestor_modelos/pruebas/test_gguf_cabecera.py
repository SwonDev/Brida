"""Lectura Range acotada de metadatos GGUF, sin descargar los pesos."""
from __future__ import annotations

import hashlib
import io
import os
import struct
import tempfile
import unittest
from unittest import mock

from gestor_modelos import espacio, gguf_cabecera, rutas

COMMIT = "a" * 40
G = 1024**3
NVME_PRUEBAS = rutas.NVME_PRUEBAS


def _cadena(s):
    b = s.encode("utf-8")
    return struct.pack("<Q", len(b)) + b


def _meta(clave, tipo, valor):
    return _cadena(clave) + struct.pack("<I", tipo) + valor


def _gguf(*, tipo_archivo=14, tensores=42):
    metas = [
        _meta("general.architecture", 8, _cadena("qwen3")),
        _meta("tokenizer.ggml.tokens", 9, struct.pack("<IQ", 8, 3) + _cadena("uno") + _cadena("dos") + _cadena("tres")),
        _meta("qwen3.context_length", 4, struct.pack("<I", 131072)),
        _meta("general.file_type", 4, struct.pack("<I", tipo_archivo)),
    ]
    return b"GGUF" + struct.pack("<IQQ", 3, tensores, len(metas)) + b"".join(metas)


class _Respuesta(io.BytesIO):
    def __init__(self, datos, status=206, total=None, inicio=0):
        super().__init__(datos)
        fin = inicio + len(datos) - 1
        self.status = status
        self.headers = {"Content-Range": f"bytes {inicio}-{fin}/{total}"} if status == 206 else {}
        self.leidos = 0

    def read(self, n=-1):
        b = super().read(n)
        self.leidos += len(b)
        return b


class TestCabecera(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir=NVME_PRUEBAS)
        self.addCleanup(self.tmp.cleanup)
        self.estado = os.path.join(self.tmp.name, "estado")
        self.p_estado = mock.patch.object(rutas, "ESTADO", self.estado)
        self.p_estado.start()
        self.addCleanup(self.p_estado.stop)
        self.datos = _gguf()

    def test_analiza_metadata_y_salta_arrays_de_texto(self):
        m = gguf_cabecera.analizar(self.datos)
        self.assertEqual((m["arquitectura"], m["contexto_maximo"], m["tipo_archivo"], m["tensores"]),
                         ("qwen3", 131072, 14, 42))
        self.assertEqual(m["formato_aproximado"], "Q4_K_S")

    def test_cuantizacion_sale_del_enum_ggml_y_no_del_nombre(self):
        # Los valores son los de `llama_ftype` en llama.h: 14 es Q4_K_S y 15 Q4_K_M, como en los GGUF reales.
        for codigo, esperado in ((2, "Q4_0"), (4, "Q4_1_SOME_F16"), (7, "Q8_0"), (8, "Q5_0"),
                                 (9, "Q5_1"), (12, "Q3_K_M"), (14, "Q4_K_S"), (15, "Q4_K_M"),
                                 (18, "Q6_K"), (19, "IQ2_XXS"), (23, "IQ3_XXS"), (24, "IQ1_S"),
                                 (26, "IQ3_S"), (32, "BF16"), (36, "TQ1_0"), (38, "MXFP4_MOE"),
                                 (39, "NVFP4"), (40, "Q1_0"), (41, "Q2_0"), (42, "F8_E4M3"),
                                 (143, "PTQ1_0")):
            with self.subTest(codigo=codigo):
                self.assertEqual(gguf_cabecera.analizar(_gguf(tipo_archivo=codigo))["formato_aproximado"], esperado)

    def test_gguf_valido_sin_tensores_no_se_declara_danado(self):
        cabecera = gguf_cabecera.analizar(_gguf(tipo_archivo=0, tensores=0))
        self.assertEqual((cabecera["tensores"], cabecera["formato_aproximado"]), (0, "F32"))

    def test_salta_una_lista_de_textos_mas_larga_que_el_limite_y_lee_la_cuantizacion(self):
        grandes = 260_000
        metas = [
            _meta("general.architecture", 8, _cadena("qwen3")),
            _meta("tokenizer.ggml.merges", 9, struct.pack("<IQ", 8, grandes) + b"\0" * (8 * grandes)),
            _meta("qwen3.context_length", 4, struct.pack("<I", 4096)),
            _meta("general.file_type", 4, struct.pack("<I", 14)),
        ]
        m = gguf_cabecera.analizar(b"GGUF" + struct.pack("<IQQ", 3, 4, len(metas)) + b"".join(metas))
        self.assertEqual((m["contexto_maximo"], m["formato_aproximado"]), (4096, "Q4_K_S"))

    def test_range_parcial_es_cacheado_por_sha(self):
        sha = hashlib.sha256(self.datos).hexdigest()
        llamadas = []

        def abrir(url, *, cabeceras, **_):
            intervalo = cabeceras["Range"]
            a, b = map(int, intervalo.removeprefix("bytes=").split("-"))
            llamadas.append((a, b))
            return _Respuesta(self.datos[a:b + 1], total=len(self.datos), inicio=a)

        with mock.patch.object(gguf_cabecera.hf, "abrir", abrir), mock.patch.object(
                espacio.shutil, "disk_usage", return_value=type("U", (), {"free": 100 * G})()):
            uno = gguf_cabecera.leer("org/modelo", COMMIT, "pesos.gguf", sha, len(self.datos))
            with mock.patch.object(gguf_cabecera.hf, "abrir", side_effect=AssertionError("la caché debe responder")):
                dos = gguf_cabecera.leer("org/modelo", COMMIT, "pesos.gguf", sha, len(self.datos))
        self.assertEqual(uno["fuente"], "range")
        self.assertEqual(dos["fuente"], "cache")
        self.assertEqual(uno["contexto_maximo"], 131072)
        self.assertGreaterEqual(len(llamadas), 1)

    def test_los_rangos_van_al_espejo_configurado(self):
        ajustes = os.path.join(self.tmp.name, "gestor.json")
        parche = mock.patch.object(rutas, "AJUSTES", ajustes)
        parche.start()
        self.addCleanup(parche.stop)
        from gestor_modelos.pruebas import entorno

        entorno.nombres_publicos(self, "hf-mirror.example")
        rutas.guardar_ajuste("hf_endpoint", "https://hf-mirror.example")
        urls = []

        def abrir(url, *, cabeceras=None, **_):
            urls.append(url)
            return _Respuesta(b"", status=200)

        with mock.patch.object(gguf_cabecera.hf, "abrir", abrir):
            resultado = gguf_cabecera.leer("org/modelo", COMMIT, "pesos.gguf", "3" * 64, len(self.datos))
        self.assertEqual(resultado["estado"], "sin_rangos")
        self.assertEqual(urls, [f"https://hf-mirror.example/org/modelo/resolve/{COMMIT}/pesos.gguf"])

    def test_si_servidor_ignora_range_no_se_lee_el_cuerpo(self):
        cuerpo = _Respuesta(self.datos, status=200)
        with mock.patch.object(gguf_cabecera.hf, "abrir", return_value=cuerpo):
            r = gguf_cabecera.leer("org/modelo", COMMIT, "pesos.gguf", hashlib.sha256(self.datos).hexdigest(),
                                   len(self.datos))
        self.assertEqual(r["estado"], "sin_rangos")
        self.assertEqual(cuerpo.leidos, 0)

    def test_hash_ausente_no_intenta_red(self):
        with mock.patch.object(gguf_cabecera.hf, "abrir", side_effect=AssertionError("no debe conectar")):
            r = gguf_cabecera.leer("org/modelo", COMMIT, "pesos.gguf", None, len(self.datos))
        self.assertEqual(r["estado"], "sin_cache")

    def test_magic_incorrecto_se_rechaza(self):
        with self.assertRaisesRegex(ValueError, "GGUF"):
            gguf_cabecera.analizar(b"NOPE" + self.datos[4:])


if __name__ == "__main__":
    unittest.main()
