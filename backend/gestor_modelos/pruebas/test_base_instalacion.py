"""Las herramientas que faltan en un Mac limpio se instalan solas o con un botón, verificadas y sin Homebrew."""
from __future__ import annotations

import copy
import hashlib
import os
import subprocess
import tempfile
import unittest
import urllib.error
import zipfile
from unittest import mock

from gestor_modelos import app_api, base, base_instalacion as bi, cua_driver, generar, motores, rutas
from gestor_modelos.pruebas import _parches_motores as parches_motores


class PiezasDeBase(unittest.TestCase):
    def setUp(self):
        self.raiz = self.enterContext(tempfile.TemporaryDirectory(prefix="piezas-", dir=os.environ["GESTOR_PRUEBA_RAIZ"]))
        self.runtimes = os.path.join(self.raiz, "runtimes")
        self.manifiesto = copy.deepcopy(base.cargar_manifiesto())
        for ident in ("ffmpeg", "ffprobe", "bun"):
            self.publicar(ident)
        for objeto, nombre, valor in (
            (rutas, "RUNTIMES", self.runtimes), (base, "cargar_manifiesto", lambda *_: self.manifiesto),
            (cua_driver, "firma_valida", lambda ruta: True), (motores, "destino_instalable", lambda ruta: True),
            (base, "_rutas_candidatas", lambda comando, *_: [os.path.join(self.runtimes, comando, "actual", comando)]),
            (base, "consultar_version_y_avisos", lambda *_: {"ultima": None, "avisos": None}),
        ):
            self.enterContext(parches_motores.parchear(objeto, nombre, valor))

    def fila(self, ident: str) -> dict:
        return next(f for f in self.manifiesto["componentes"] if f["id"] == ident)

    def publicar(self, ident: str, version: str | None = None) -> None:
        """El zip que sirve el origen oficial, con la herramienta dentro de una carpeta."""
        fila = self.fila(ident)
        archivo = os.path.join(self.raiz, f"{ident}.zip")
        with zipfile.ZipFile(archivo, "w") as z:
            z.writestr(f"{ident}-arm64/{ident}", f"#!/bin/sh\necho {ident} version {version or fila['version_fijada']}-https://ejemplo.invalid\n")
        with open(archivo, "rb") as f:
            datos = f.read()
        fila.update(origen=f"file://{archivo}", sha256=hashlib.sha256(datos).hexdigest(), bytes=len(datos))

    def instalada(self, ident: str) -> str | None:
        with parches_motores.parchear(motores, "_descargar", side_effect=AssertionError("no debía descargar")):
            return base.ejecutable(ident)

    def error(self, pieza: str) -> str:
        r = bi.despachar(["base", "instalar", pieza, "--json"])
        self.assertEqual(r["estado"], "error")
        self.assertTrue(r["error"]["mensaje"])
        return r["error"]["codigo"]

    def test_ffmpeg_se_instala_con_ffprobe_y_la_segunda_vez_no_descarga(self):
        self.assertIsNone(self.instalada("ffmpeg"))
        r = app_api._despachar_sin_operacion(["base", "instalar", "ffmpeg", "--json"], None)
        self.assertEqual((r["estado"], r["resultado"]), ("ok", "instalada"))
        for ident in ("ffmpeg", "ffprobe"):
            ruta = self.instalada(ident)
            self.assertTrue(os.access(ruta, os.X_OK))
            self.assertEqual(os.listdir(os.path.join(self.runtimes, ident, self.fila(ident)["version_fijada"])), [ident])
        with parches_motores.parchear(motores, "_descargar", side_effect=AssertionError("ya estaba")):
            self.assertEqual(bi.instalar("ffmpeg")["resultado"], "ya_estaba")

    def test_un_motor_que_necesita_ffmpeg_lo_instala_y_sigue(self):
        with parches_motores.parchear(motores, "registro", return_value={"m": {"origen": {"requiere": ["ffmpeg"]}}}):
            generar._requiere_motor("m")
        self.assertTrue(self.instalada("ffmpeg"))

    def test_una_copia_que_no_es_la_fijada_no_se_instala_y_la_anterior_sigue(self):
        bi.instalar("bun")
        anterior = os.path.realpath(self.instalada("bun"))
        self.fila("bun")["version_fijada"] = "99.0.0"
        self.assertEqual(self.error("bun"), "no_valida")          # el paquete trae otra versión
        self.publicar("bun")
        self.fila("bun")["sha256"] = "0" * 64
        self.assertEqual(self.error("bun"), "no_valida")          # la suma no coincide
        self.publicar("bun")
        with mock.patch.object(cua_driver, "firma_valida", return_value=False):
            self.assertEqual(self.error("bun"), "no_valida")
        with parches_motores.parchear(motores, "_descargar", side_effect=urllib.error.URLError("sin red")):
            self.assertEqual(self.error("bun"), "red")
        self.assertEqual(os.path.realpath(self.instalada("bun")), anterior)
        self.assertEqual(sorted(os.listdir(os.path.join(self.runtimes, "bun"))), ["1.4.5", "actual"])
        self.assertEqual(bi.instalar("bun")["resultado"], "instalada")
        self.assertEqual(os.readlink(os.path.join(self.runtimes, "bun", "actual")), "99.0.0")

    def test_sin_disco_lo_dice(self):
        with parches_motores.parchear(motores, "destino_instalable", return_value=False):
            self.assertEqual(self.error("ffmpeg"), "destino")

    def test_las_herramientas_de_apple_las_instala_macos(self):
        hecho = subprocess.CompletedProcess([], 0)
        with mock.patch.object(rutas, "herramientas_desarrollo", return_value=False), \
             mock.patch.object(subprocess, "run", return_value=hecho) as run:
            self.assertEqual(bi.instalar(bi.HERRAMIENTAS_APPLE)["resultado"], "instalador_abierto")
            self.assertEqual(run.call_args.args[0], ["/usr/bin/xcode-select", "--install"])
            hecho.returncode = 1
            self.assertEqual(self.error(bi.HERRAMIENTAS_APPLE), "apple")
        with mock.patch.object(rutas, "herramientas_desarrollo", return_value=True), \
             mock.patch.object(subprocess, "run", side_effect=AssertionError("ya están")):
            self.assertEqual(bi.instalar(bi.HERRAMIENTAS_APPLE)["resultado"], "ya_estaba")

    def test_piezas_dice_que_falta_sin_usar_la_red(self):
        with mock.patch.object(base, "consultar_version_y_avisos", side_effect=AssertionError("red")), \
             mock.patch.object(rutas, "herramientas_desarrollo", return_value=False):
            bi.instalar("bun")
            r = app_api.despachar(["base", "piezas", "--json"])
        piezas = {p["id"]: p for p in r["piezas"]}
        self.assertEqual({k: p["instalada"] for k, p in piezas.items()},
                         {"ffmpeg": False, "bun": True, "herramientas-apple": False, "tern": False, "omp": False})
        self.assertEqual(piezas["bun"]["version"], "1.4.5")
        self.assertEqual(piezas["ffmpeg"]["bytes"], self.fila("ffmpeg")["bytes"] + self.fila("ffprobe")["bytes"])

    def test_una_pieza_desconocida_no_se_instala(self):
        for argv in (["base", "instalar", "../bin", "--json"], ["base", "instalar", "ffmpeg"]):
            with self.assertRaises(ValueError):
                bi.despachar(argv)


if __name__ == "__main__":
    unittest.main()
