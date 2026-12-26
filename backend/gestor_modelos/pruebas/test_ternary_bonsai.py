"""Ternary Bonsai: `motor instalar` instala binarios en .tar.gz de forma segura, la prueba de humo del llama.cpp de
PrismML no carga modelo, y el registro lo deja fijado y fuera de las altas automáticas."""
from __future__ import annotations

import io
import os
import stat
import sys
import tarfile
import tempfile
import unittest

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)


from gestor_modelos import rutas  # noqa: E402
def _tar(miembros) -> str:
    """Un .tar.gz con `miembros`: (nombre, tipo, contenido o destino del enlace)."""
    fd, ruta = tempfile.mkstemp(suffix=".tar.gz")
    os.close(fd)
    with tarfile.open(ruta, "w:gz") as t:
        for nombre, tipo, dato in miembros:
            info = tarfile.TarInfo(nombre)
            if tipo == "archivo":
                info.size, info.mode = len(dato), 0o755
                t.addfile(info, io.BytesIO(dato))
            elif tipo == "enlace":
                info.type, info.linkname = tarfile.SYMTYPE, dato
                t.addfile(info)
    return ruta


class TestExtraerTar(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import motores
        self.m = motores
        self.destino = tempfile.mkdtemp(prefix="tar-", dir=rutas.NVME_PRUEBAS)

    def test_binarios_con_dylib_enlazadas(self):
        ruta = _tar([("pkg/llama-server", "archivo", b"#!/bin/sh\n"), ("pkg/libllama.0.7.0.dylib", "archivo", b"x"),
                     ("pkg/libllama.0.dylib", "enlace", "libllama.0.7.0.dylib")])
        self.m._extraer_paquete(ruta, self.destino)
        self.assertTrue(os.path.islink(os.path.join(self.destino, "pkg", "libllama.0.dylib")))
        modo = os.stat(os.path.join(self.destino, "pkg", "llama-server")).st_mode
        self.assertTrue(modo & stat.S_IXUSR)

    def test_rutas_y_enlaces_que_salen(self):
        for miembros in ([("../fuera", "archivo", b"x")], [("/abs", "archivo", b"x")],
                         [("pkg/enlace", "enlace", "../../etc/passwd")], [("pkg/enlace", "enlace", "/etc/passwd")]):
            ruta = _tar(miembros)
            with self.assertRaises(self.m.SinMotor, msg=miembros):
                self.m._extraer_paquete(ruta, self.destino)
        self.assertEqual(os.listdir(self.destino), [])


class TestHumoYRegistro(unittest.TestCase):
    def test_humo_pide_fixture_bonsai_lora(self):
        """Sin fixture Bonsai+LoRA no se declara «ok»; el humo se aplaza y no se descarga nada."""
        from gestor_modelos import humo_motores
        raiz = tempfile.mkdtemp(prefix="prism-", dir=rutas.NVME_PRUEBAS)
        binario = os.path.join(raiz, "llama-server")
        opciones = " ".join(["--lora-scaled", "--lora-init-without-apply", "--cache-type-k", "--flash-attn",
                             "--api-key-file", "--no-webui", "--no-slots", "--parallel"])
        with open(binario, "w") as f:
            f.write("#!/bin/sh\nif [ \"$1\" = --version ]; then echo 'version: 0.7.0-dev (build 12178, commit 03ec60072)';"
                    f" else echo '{opciones}'; fi\n")
        os.chmod(binario, 0o755)
        estado, detalle = humo_motores._llamacpp_prism(binario, raiz)
        self.assertEqual(estado, "aplazada", detalle)
        self.assertIn("prism-bonsai", detalle)
        with open(binario, "w") as f:
            f.write("#!/bin/sh\necho 'version: 0.7.0-dev (build 12178, commit 03ec60072)'\n")
        self.assertEqual(humo_motores._llamacpp_prism(binario, raiz)[0], "fallo")   # le faltan opciones

    def test_registro_fijado_y_fuera_de_las_altas(self):
        from gestor_modelos import motores
        m = motores.registro()["llamacpp-prism"]
        self.assertEqual((m["clase"], m["gestion"], m["formatos"]), ("runtime_dedicado", "registro", ["gguf-prism"]))
        self.assertIn("prism-b12178-03ec600", m["origen"]["asset"])
        self.assertNotIn("llamacpp-prism", [i for i, _, _ in motores.candidatos("gguf", "chat")])
        pesos = m["pesos"][0]
        self.assertRegex(pesos["commit"], r"^[0-9a-f]{40}$")
        self.assertRegex(pesos["archivos"][0]["sha256"], r"^[0-9a-f]{64}$")


class TestEsfuerzoEnElBenchmark(unittest.TestCase):
    """Ternary Bonsai: la plantilla rechaza «high»; el benchmark traduce el esfuerzo como el gestor."""

    def test_con_y_sin_plantilla(self):
        from unittest import mock
        from gestor_modelos import medidas, util
        cat = {"modelos": {"bonsai": {"razonamiento_plantilla": {"clave": "reasoning_effort",
                                                                  "mapa": {"high": "xhigh", "off": {"enable_thinking": False}}}},
                           "otro": {}}}
        with mock.patch.object(util, "leer_json", lambda *a, **k: cat):
            c = {}
            medidas._esfuerzo(c, "bonsai", "high")
            self.assertEqual(c, {"chat_template_kwargs": {"reasoning_effort": "xhigh"}})
            c = {}
            medidas._esfuerzo(c, "bonsai", "off")
            self.assertEqual(c, {"chat_template_kwargs": {"enable_thinking": False}})
            c = {}
            medidas._esfuerzo(c, "otro", "high")
            self.assertEqual(c, {"reasoning_effort": "high"})


if __name__ == "__main__":
    unittest.main()
