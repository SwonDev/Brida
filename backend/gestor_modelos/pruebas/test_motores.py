"""Pruebas del registro y de la instalación por etapas. Se ejecutan en un subproceso con GESTOR_PRUEBA
(los motores se instalan en una carpeta temporal) y con un servidor HTTP local: sin red ni binarios
reales."""
from __future__ import annotations

import hashlib
import http.server
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
import zipfile
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)


from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
class TestMotoresAislado(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_motores", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-mot-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])


def _zip(entradas: dict[str, bytes], enlace: str | None = None) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for nombre, datos in entradas.items():
            info = zipfile.ZipInfo(nombre)
            info.external_attr = 0o755 << 16
            z.writestr(info, datos)
        if enlace:
            info = zipfile.ZipInfo(enlace)
            info.external_attr = (0o120777) << 16   # enlace simbólico
            z.writestr(info, "/etc/passwd")
    return buf.getvalue()


BUENO = _zip({"sd-server": b"#!/bin/sh\necho 'Usage: ./sd-server [options]'\n", "LEEME.txt": b"ok"})
TRAMPA = _zip({"sd-server": b"#!/bin/sh\necho Usage:\n", "../fuera.txt": b"x"})
ENLACE = _zip({"sd-server": b"#!/bin/sh\necho Usage:\n"}, enlace="enlace")
ARCHIVOS = {"/bueno.zip": BUENO, "/trampa.zip": TRAMPA, "/enlace.zip": ENLACE}


class _M(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        datos = ARCHIVOS.get(self.path)
        self.send_response(200 if datos else 404)
        self.send_header("Content-Length", str(len(datos or b"")))
        self.end_headers()
        self.wfile.write(datos or b"")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMotores(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from gestor_modelos import motores, rutas
        cls.m, cls.rutas = motores, rutas
        # La suite genérica comprueba instalación y limpieza, no el canal upstream de sd-cpp. En una copia del
        # catálogo dentro del sandbox se quitan el pin y la semilla master-* no semver para admitir versiones
        # sintéticas como w1/w2/w3; nunca se altera el registro empaquetado.
        if not rutas.PRUEBA:
            raise RuntimeError("test_motores necesita un GESTOR_PRUEBA aislado para su catálogo temporal")
        original_registro = motores.REGISTRO
        catalogo_temporal = tempfile.TemporaryDirectory(prefix="catalogo-motores-", dir=rutas.PRUEBA)
        cls.addClassCleanup(catalogo_temporal.cleanup)
        cls.addClassCleanup(parches_motores.asignar, "REGISTRO", original_registro)
        with open(original_registro, encoding="utf-8") as f:
            catalogo = json.load(f)
        origen_sd_cpp = catalogo["sd-cpp"]["origen"]
        origen_sd_cpp.pop("congelada", None)
        origen_sd_cpp.pop("version_fijada", None)
        origen_sd_cpp.pop("ultima_verificada", None)
        ruta_catalogo = Path(catalogo_temporal.name) / "motores.json"
        ruta_catalogo.write_text(json.dumps(catalogo, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        parches_motores.asignar("REGISTRO", str(ruta_catalogo))
        cls.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _M)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()
        cls.base = f"http://127.0.0.1:{cls.srv.server_address[1]}"

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()

    def _version(self, nombre, version, sha=None):
        datos = ARCHIVOS[f"/{nombre}"]
        return {"version": version, "asset": nombre, "url": f"{self.base}/{nombre}", "tam": len(datos),
                "sha256": sha or hashlib.sha256(datos).hexdigest()}

    def test_registro_y_candidatos(self):
        reg = self.m.registro()
        self.assertEqual(reg["sd-cpp"]["gestion"], "registro")
        imagen = [c[0] for c in self.m.candidatos("imagen-archivo", "imagen")]
        self.assertEqual(imagen, ["sd-cpp"])
        # Mlx-vlm es solo el motor del servicio VLM; nunca un candidato para los modelos de chat del catálogo.
        self.assertNotIn("mlx-vlm", [c[0] for c in self.m.candidatos("mlx", "chat")])

    def test_hash_alterado_no_instala_nada(self):
        antes = self.m.version_instalada("sd-cpp")
        with self.assertRaises(self.m.SinMotor):
            self.m.instalar("sd-cpp", lambda b: ("ok", ""), self._version("bueno.zip", "v-hash", "0" * 64))
        self.assertEqual(self.m.version_instalada("sd-cpp"), antes)
        self.assertFalse(os.path.exists(os.path.join(self.m.carpeta("sd-cpp"), "v-hash")))
        self.assertFalse(os.path.exists(os.path.join(self.m.carpeta("sd-cpp"), "v-hash.incoming")))

    def test_zip_con_rutas_trampa(self):
        antes = self.m.version_instalada("sd-cpp")
        for nombre in ("trampa.zip", "enlace.zip"):
            with self.assertRaises(self.m.SinMotor):
                self.m.instalar("sd-cpp", lambda b: ("ok", ""), self._version(nombre, f"v-{nombre}"))
        self.assertEqual(self.m.version_instalada("sd-cpp"), antes)
        self.assertFalse(os.path.exists(os.path.join(self.rutas.RUNTIMES, "fuera.txt")))

    def test_prueba_fallida_anota_version_mala_solo_si_se_pide(self):
        antes = self.m.version_instalada("sd-cpp")
        # Primera instalación: el fallo puede ser del modelo, no se marca la versión.
        with self.assertRaises(self.m.SinMotor):
            self.m.instalar("sd-cpp", lambda b: ("fallo", "no generó"), self._version("bueno.zip", "v-dudosa"))
        self.assertNotIn("v-dudosa", self.m.versiones_malas("sd-cpp"))
        # Actualizador (el modelo ya funcionaba): sí se marca.
        with self.assertRaises(self.m.SinMotor):
            self.m.instalar("sd-cpp", lambda b: ("fallo", "no generó"), self._version("bueno.zip", "v-mala"),
                            marcar_mala=True)
        self.assertEqual(self.m.version_instalada("sd-cpp"), antes)
        self.assertFalse(os.path.exists(os.path.join(self.m.carpeta("sd-cpp"), "v-mala")))
        self.assertIn("v-mala", self.m.versiones_malas("sd-cpp"))

    def test_aplazada_no_es_un_fallo_del_motor(self):
        with self.assertRaises(self.m.Aplazada):
            self.m.instalar("sd-cpp", lambda b: ("aplazada", "memoria ocupada"), self._version("bueno.zip", "v-luego"),
                            marcar_mala=True)
        self.assertNotIn("v-luego", self.m.versiones_malas("sd-cpp"))

    def test_version_o_asset_con_ruta_se_rechazan(self):
        """Regresión: un tag con «/» acababa borrando la versión instalada."""
        for version, asset in (("v1.2/3", "bueno.zip"), ("../fuera", "bueno.zip"), ("v9", "../bueno.zip")):
            info = {**self._version("bueno.zip", "x"), "version": version, "asset": asset}
            with self.assertRaises(self.m.SinMotor):
                self.m.instalar("sd-cpp", lambda b: ("ok", ""), info)

    def test_limpiar_no_toca_carpetas_ajenas(self):
        ajena = os.path.join(self.m.carpeta("sd-cpp"), "mis-cosas")
        os.makedirs(ajena, exist_ok=True)
        for v in ("w1", "w2", "w3"):
            self.m.instalar("sd-cpp", lambda b: ("ok", "imagen"), self._version("bueno.zip", v))
        self.assertTrue(os.path.isdir(ajena), "borró una carpeta que no instaló el registro")
        self.assertFalse(os.path.isdir(os.path.join(self.m.carpeta("sd-cpp"), "w1")))   # vieja y propia: fuera
        self.assertTrue(os.path.isdir(os.path.join(self.m.carpeta("sd-cpp"), "w2")))    # anterior
        self.assertTrue(os.path.isdir(os.path.join(self.m.carpeta("sd-cpp"), "w3")))    # actual

    def test_carpeta_ajena_con_el_nombre_de_la_version_no_se_da_por_buena(self):
        falsa = os.path.join(self.m.carpeta("sd-cpp"), "v-falsa")
        os.makedirs(falsa, exist_ok=True)
        with open(os.path.join(falsa, "sd-server"), "w") as f:
            f.write("#!/bin/sh\necho Usage:\n")
        os.chmod(os.path.join(falsa, "sd-server"), 0o755)
        with self.assertRaises(self.m.SinMotor):
            self.m.instalar("sd-cpp", lambda b: ("ok", ""), self._version("bueno.zip", "v-falsa"))
        self.assertTrue(os.path.isfile(os.path.join(falsa, "sd-server")), "tocó una carpeta ajena")
        self.assertNotEqual(self.m.version_instalada("sd-cpp"), "v-falsa")

    def test_instalacion_buena_y_actualizacion_con_anterior(self):
        vistos = []
        r1 = self.m.instalar("sd-cpp", lambda b: (vistos.append(b) or ("ok", "imagen")), self._version("bueno.zip", "v1"))
        self.assertEqual(self.m.version_instalada("sd-cpp"), "v1")
        self.assertTrue(vistos[0].endswith("v1.incoming/sd-server"))   # se prueba ANTES de activarla
        self.assertEqual(self.m.binario("sd-cpp"), r1["ruta"])
        self.m.instalar("sd-cpp", lambda b: ("ok", "imagen"), self._version("bueno.zip", "v2"))
        self.assertEqual(self.m.version_instalada("sd-cpp"), "v2")
        self.assertEqual(os.readlink(os.path.join(self.m.carpeta("sd-cpp"), "anterior")), "v1")

    def test_huella_de_destino_en_red_usa_sondas_acotadas(self):
        """La huella del destino en un montaje de red no usa stat ni realpath sin plazo."""
        from gestor_modelos import almacenamiento_config as ac
        base = tempfile.mkdtemp(prefix="motores-huella-red-", dir=self.rutas.PRUEBA)
        self.addCleanup(shutil.rmtree, base, True)
        montaje = os.path.join(base, "Compartida")
        version_dir = os.path.join(montaje, "v-red")
        os.makedirs(version_dir)
        contenido = b"#!/bin/sh\necho ok\n"
        binario = os.path.join(version_dir, "sd-server")
        with open(binario, "wb") as f:
            f.write(contenido)
        tabla = [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
                 {"punto": montaje, "tipo": "smbfs", "origen": "//u@192.0.2.10/Compartida"}]
        for cache in (self.rutas._SONDAS, self.rutas._BARRIDAS, self.rutas._EN_VUELO,
                      self.rutas._VUELO_POR_MONTAJE):
            cache.clear()
        self.addCleanup(self.rutas._SONDAS.clear)
        self.addCleanup(self.rutas._BARRIDAS.clear)
        self.addCleanup(ac._vaciar_cache)
        with mock.patch.object(ac, "montajes", return_value=tabla), \
                mock.patch.object(ac, "_GETFSSTAT", object()), \
                mock.patch.object(ac, "_responde", return_value=True), \
                parches_motores.parchear(self.m, "carpeta", return_value=montaje):
            estados, reales = [], []
            stat_real = self.rutas.stat_acotado
            realpath_real = self.rutas.realpath_acotado

            def stat_espia(ruta, *args, **kwargs):
                estados.append(os.path.abspath(os.fspath(ruta)))
                return stat_real(ruta, *args, **kwargs)

            def realpath_espia(ruta, *args, **kwargs):
                reales.append(os.path.abspath(os.fspath(ruta)))
                return realpath_real(ruta, *args, **kwargs)

            with mock.patch.object(self.rutas, "stat_acotado", side_effect=stat_espia), \
                    mock.patch.object(self.rutas, "realpath_acotado", side_effect=realpath_espia):
                huella = self.m._huella_destino("sd-cpp", "v-red")
        self.assertEqual(huella["ruta"], os.path.realpath(version_dir))
        self.assertEqual(huella["contenido"]["sd-server"], hashlib.sha256(contenido).hexdigest())
        self.assertIn(version_dir, reales)
        self.assertIn(binario, estados)


if __name__ == "__main__":
    unittest.main()
