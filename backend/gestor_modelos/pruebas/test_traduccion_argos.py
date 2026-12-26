"""Adaptador real de Argos en subproceso, sin cargar Argos.

Comprueba que los paquetes y TODOS los datos de Argos viven dentro de la raíz de Brida,
que no se lee ni escribe bajo el HOME real y que el adaptador falla cerrado cuando no hay
intérprete con Argos.

El subproceso se sustituye por un `subprocess.run` falso que verifica el entorno y escribe
el archivo de salida como lo haría el guion real. Ninguna prueba abre red.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import rutas, traduccion, traduccion_argos  # noqa: E402

# La prueba con Argos REAL necesita un runtime (`argos-entorno instalar`) y los archivos de un paquete pequeño
# descargados antes, nombrados por su SHA-256. Sin ellos se omite diciendo por qué; `argos-entorno comprobar`
# ejecuta la misma comprobación sin red antes de activar un paquete.
PYTHON_REAL = os.environ.get("BRIDA_ARGOS_PYTHON")
ESPEJO = os.environ.get("BRIDA_ARGOS_ESPEJO")
SANDBOX = "/usr/bin/sandbox-exec"
MOTIVO_OMISION = ("Argos real no disponible: hace falta BRIDA_ARGOS_PYTHON (runtime de «argos-entorno instalar»), "
                  "BRIDA_ARGOS_ESPEJO (carpeta con pt_en-1_9 y sus recursos de Stanza, nombrados por SHA-256), "
                  "sandbox-exec y una prueba aislada (GESTOR_PRUEBA)")


class AdaptadorTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="argos-")
        self.raiz = os.path.join(self.tmp, "traduccion")
        self.paquetes = os.path.join(self.raiz, "paquetes")
        os.makedirs(os.path.join(self.paquetes, "es_en-1_9"))
        self.python = os.path.join(self.tmp, "python3")
        with open(self.python, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(self.python, 0o755)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_el_entorno_de_argos_vive_dentro_de_brida(self):
        """ARGOS_PACKAGES_DIR y los XDG/HOME apuntan a la raíz; nada al HOME real."""
        visto = {}

        def correr(orden, **kwargs):
            visto["env"] = kwargs["env"]
            visto["orden"] = orden
            salida = orden[4]
            with open(salida, "w", encoding="utf-8") as f:
                json.dump({"ok": True, "texto": "hello"}, f)
            return mock.Mock(returncode=0, stdout="", stderr="")

        adaptador = traduccion_argos.Adaptador(python=self.python)
        with mock.patch.object(traduccion_argos.subprocess, "run", side_effect=correr):
            salida = adaptador.traducir("hola", "es", "en", self.paquetes)
        self.assertEqual(salida, "hello")
        env = visto["env"]
        self.assertEqual(env["ARGOS_PACKAGES_DIR"], os.path.abspath(self.paquetes))
        real = os.path.realpath(os.path.expanduser("~"))
        for clave in ("HOME", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "TMPDIR"):
            self.assertTrue(env[clave].startswith(os.path.abspath(self.raiz)), (clave, env[clave]))
            self.assertFalse(os.path.realpath(env[clave]).startswith(real), (clave, env[clave]))
        self.assertEqual(env["ARGOS_DEVICE_TYPE"], "cpu")
        # El intérprete se usa aislado del entorno del gestor (-I) y el guion es propio.
        self.assertEqual(visto["orden"][1:3], ["-I", "-c"])

    def test_los_datos_de_argos_se_crean_bajo_la_raiz(self):
        with mock.patch.object(
            traduccion_argos.subprocess, "run", side_effect=_correr_vacio
        ):
            traduccion_argos.Adaptador(python=self.python).traducir("hola", "es", "en", self.paquetes)
        argos = os.path.join(self.raiz, ".argos")
        for base in ("datos", "config", "cache", "home"):
            self.assertTrue(os.path.isdir(os.path.join(argos, base)), base)

    def test_sin_interprete_falla_cerrado(self):
        with mock.patch.dict(os.environ, {}, clear=True), mock.patch.object(
            traduccion_argos.rutas, "RUNTIMES_DEDICADOS", os.path.join(self.tmp, "no-existe")
        ):
            with self.assertRaises(traduccion_argos.RuntimeNoInstalado) as ctx:
                traduccion_argos.Adaptador().traducir("hola", "es", "en", self.paquetes)
        self.assertIn("Argos Translate no está instalado", str(ctx.exception))

    def test_usa_el_dedicado_si_no_hay_otro(self):
        """Sin argumento ni variable, el intérprete es el del entorno dedicado de Brida."""
        dedicado = os.path.join(self.tmp, "runtimes", "argos", "bin", "python3")
        os.makedirs(os.path.dirname(dedicado))
        shutil.copy2(self.python, dedicado)
        visto = {}

        def correr(orden, **kwargs):
            visto["python"] = orden[0]
            with open(orden[4], "w", encoding="utf-8") as f:
                json.dump({"ok": True, "texto": "x"}, f)
            return mock.Mock(returncode=0, stdout="", stderr="")

        with mock.patch.dict(os.environ, {}, clear=True), mock.patch.object(
            traduccion_argos.rutas, "RUNTIMES_DEDICADOS", os.path.join(self.tmp, "runtimes")
        ), mock.patch.object(traduccion_argos.subprocess, "run", side_effect=correr):
            traduccion_argos.Adaptador().traducir("hola", "es", "en", self.paquetes)
        self.assertEqual(visto["python"], dedicado)

    def test_un_fallo_de_argos_es_tipado(self):
        def correr_fallo(orden, **kwargs):
            with open(orden[4], "w", encoding="utf-8") as f:
                json.dump({"ok": False, "error": "no installed translation"}, f)
            return mock.Mock(returncode=0, stdout="", stderr="")

        with mock.patch.object(traduccion_argos.subprocess, "run", side_effect=correr_fallo):
            with self.assertRaises(traduccion_argos.FalloRuntime) as ctx:
                traduccion_argos.Adaptador(python=self.python).traducir("hola", "es", "en", self.paquetes)
        self.assertIn("no installed translation", str(ctx.exception))

    def test_sin_archivo_de_salida_no_inventa_texto(self):
        with mock.patch.object(
            traduccion_argos.subprocess,
            "run",
            return_value=mock.Mock(returncode=1, stdout="", stderr="ModuleNotFoundError: argostranslate"),
        ):
            with self.assertRaises(traduccion_argos.FalloRuntime) as ctx:
                traduccion_argos.Adaptador(python=self.python).traducir("hola", "es", "en", self.paquetes)
        self.assertIn("ModuleNotFoundError", str(ctx.exception))

    def test_sin_paquetes_no_arranca(self):
        with self.assertRaises(traduccion_argos.RuntimeNoInstalado):
            traduccion_argos.Adaptador(python=self.python).traducir("hola", "es", "en", None)


class EntornoTests(unittest.TestCase):
    def test_el_lock_corrige_los_avisos_y_abre_los_modelos_publicados(self):
        lineas = (Path(LIB) / "gestor_modelos" / "argos_requisitos.lock").read_text(encoding="utf-8").splitlines()
        fijadas = {n: tuple(int(x) for x in v.split(".")) for n, v in
                   (li.removesuffix(" \\").split("==") for li in lineas if li[:1].isalpha())
                   if n in ("setuptools", "stanza", "torch")}
        self.assertGreaterEqual(fijadas["setuptools"], (84, 1, 0))
        self.assertGreaterEqual(fijadas["stanza"], (1, 15, 0))
        declarada = json.loads(Path(LIB, "gestor_modelos/catalogo_traduccion.json").read_text(encoding="utf-8"))["stanza"]["version"]
        self.assertEqual(tuple(int(n) for n in declarada.split(".")), fijadas["stanza"], "la ficha dice otra versión")
        self.assertGreaterEqual(fijadas["torch"], (2, 13, 0))
        self.assertLess(fijadas["torch"], (2, 16), "no abre los modelos que publica Stanza")


class GuionTests(unittest.TestCase):
    def test_el_guion_obliga_a_stanza_a_no_descargar(self):
        """Argos construye `stanza.Pipeline` con la descarga por defecto: el guion la fuerza a `None` antes de importarlo."""
        visto = {}

        class Pipeline:
            def __init__(self, *args, **kwargs):
                visto.update(kwargs)

        stanza = types.ModuleType("stanza")
        stanza.Pipeline = Pipeline
        paquete, traductor = types.ModuleType("argostranslate"), types.ModuleType("argostranslate.translate")

        def traducir(texto, origen, destino):
            stanza.Pipeline(lang="pt", dir="/paquete/stanza", processors="tokenize")  # como `sbd.py` de Argos
            return "hello"

        traductor.translate = traducir
        paquete.translate = traductor
        carpeta = tempfile.mkdtemp(prefix="guion-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, carpeta, ignore_errors=True)
        salida = os.path.join(carpeta, "salida.json")
        modulos = {"stanza": stanza, "argostranslate": paquete, "argostranslate.translate": traductor}
        with mock.patch.dict(sys.modules, modulos), mock.patch.object(sys, "argv", ["guion", salida, "hola", "pt", "en"]):
            exec(traduccion_argos.GUION, {"__name__": "__main__"})  # noqa: S102 - el guion es del propio módulo
        self.assertIn("download_method", visto)
        self.assertIsNone(visto["download_method"])
        with open(salida, encoding="utf-8") as f:
            self.assertEqual(json.load(f), {"ok": True, "texto": "hello"})


@unittest.skipUnless(PYTHON_REAL and ESPEJO and os.path.isdir(ESPEJO) and os.access(SANDBOX, os.X_OK) and rutas.PRUEBA,
                     MOTIVO_OMISION)
class ArgosRealSinRedTests(unittest.TestCase):
    """El ataque: orden CLI real con la salida de red denegada por el sistema y un paquete real."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="argos-real-", dir=rutas.PRUEBA)
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        self.raiz = os.path.join(self.tmp, "traduccion")

    def _sin_red(self, *orden, entrada=None, **kwargs):
        return subprocess.run([SANDBOX, "-p", traduccion_argos.PERFIL_SIN_RED, *orden], input=entrada,
                              capture_output=True, text=True, timeout=300, **kwargs)

    def test_el_sandbox_de_la_prueba_deniega_la_red_de_verdad(self):
        conectar = "import socket; socket.create_connection(('1.1.1.1', 443), timeout=5)"
        self.assertNotEqual(self._sin_red(sys.executable, "-c", conectar).returncode, 0)

    def test_instalar_y_traducir_por_el_cli_real_sin_red(self):
        def espejo(url, destino, bytes_esperados, sha256):
            shutil.copyfile(os.path.join(ESPEJO, sha256), destino)  # el gestor sigue verificando bytes y SHA-256

        motor = traduccion_argos.Adaptador(python=traduccion_argos.interprete_sin_red(PYTHON_REAL, self.tmp))
        r = traduccion.instalar("pt_en-1_9", {"consentimiento": True}, raiz=self.raiz,
                                estado_path=os.path.join(self.tmp, "estado.json"), descargar=espejo, runtime=motor,
                                libre=10**13)  # el humo de activación ya corre con la red denegada
        self.assertEqual(r["estado"], "ok", r)
        entorno = {**os.environ, "GESTOR_LIB": LIB, "GESTOR_PRUEBA_RAIZ": self.tmp, "BRIDA_ARGOS_PYTHON": PYTHON_REAL}
        entrada = json.dumps({"texto": "Bom dia, o comboio parte às nove.", "origen": "pt", "destino": "en"})
        p = self._sin_red(sys.executable, os.path.join(LIB, "bin", "modelos-control"), "traduccion", "traducir",
                          "--json-stdin", entrada=entrada, env=entorno)
        salida = json.loads(p.stdout.strip().splitlines()[-1]) if p.stdout.strip() else {}
        self.assertEqual((p.returncode, salida.get("estado"), salida.get("texto")),
                         (0, "ok", "Good morning, the train leaves at nine."), (p.stdout[-600:], p.stderr[-600:]))
        # Argos no reescribió los recursos de Stanza del paquete: siguen siendo los del manifiesto.
        fila = next(x for x in traduccion.listar()["paquetes"] if x["id"] == "pt_en-1_9")
        for recurso in fila["recursos"]:
            archivo = os.path.join(self.raiz, "paquetes", "pt_en-1_9", "stanza", recurso["ruta"])
            self.assertEqual(traduccion.hf.sha256_archivo(archivo), recurso["sha256"], recurso["ruta"])


def _correr_vacio(orden, **kwargs):
    with open(orden[4], "w", encoding="utf-8") as f:
        json.dump({"ok": True, "texto": "x"}, f)
    return mock.Mock(returncode=0, stdout="", stderr="")


if __name__ == "__main__":
    unittest.main()
