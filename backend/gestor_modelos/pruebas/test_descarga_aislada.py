"""Los tres fallos del backend que bloqueaban la descarga con HOME aislado, y el humo con estado vacío.

1. `hf._bajo_nvme` acepta las mismas raíces que `rutas.dentro_nvme` (incluida la de pruebas en modo prueba).
2. `descargas.lanzar_trabajador` lanza el trabajador que viaja con el paquete (`rutas.orden_propia`).
3. `modelos-descargas` respeta `GESTOR_LIB` como el resto de CLI.
4. El Python de huggingface_hub se resuelve también en la instalación canónica (HOME aislado).
5. `alta` carga el `mcode-catalogo` que viaja con el paquete.
6. `scripts/humo-backend.sh` marca como AVISO (no FALLO) un estado local vacío y legítimo (`medidas`, `cuentas`).
"""

from __future__ import annotations

import json
import os
import pwd
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

from gestor_modelos import almacenamiento_config, alta, descargas, hf, rutas

PYTHON = sys.executable
LIB = os.path.dirname(os.path.dirname(os.path.abspath(rutas.__file__)))


def setUpModule():
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA (ver suite_pruebas.py)")


def _entorno_limpio(home: str, **extra: str) -> dict:
    """Entorno mínimo: nada heredado del proceso (ni GESTOR_PRUEBA, ni GESTOR_LIB, ni HOME real)."""
    # PYTHONDONTWRITEBYTECODE: estos procesos importan el paquete del árbol bajo prueba con un
    # entorno mínimo; sin la variable dejan .pyc en él (higiene de la suite).
    e = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home, "LANG": "es_ES.UTF-8", "TMPDIR": home,
         "PYTHONDONTWRITEBYTECODE": "1"}
    e.update(extra)
    return e


class TestBajoNvmeAceptaLasRaicesDeDentroNvme(unittest.TestCase):
    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(dir=rutas.NVME_PRUEBAS)
        self.addCleanup(self.tmp.cleanup)

    def test_la_cache_del_scratch_de_pruebas_se_acepta_igual_que_dentro_nvme(self):
        hub = os.path.join(self.tmp.name, "hub")
        self.assertTrue(rutas.dentro_nvme(hub))
        self.assertTrue(hf._bajo_nvme(hub))

    def test_se_descarga_en_la_cache_elegida_aunque_este_en_otra_carpeta(self):
        aparte = os.path.join(rutas.NVME_PRUEBAS + "-cache-aparte", "hub")
        self.assertFalse(hf._bajo_nvme(aparte))
        with mock.patch.object(rutas, "HF_HUB", aparte):
            self.assertTrue(hf._bajo_nvme(os.path.join(aparte, "models--org--x")))

    def test_coincide_con_dentro_nvme_en_rutas_de_todo_tipo(self):
        raiz_real = os.path.join(rutas.NVME, "x", "hub")
        fuera = os.path.join(tempfile.gettempdir(), "no-es-nvme", "hub")
        casa = os.path.join(rutas.H, "hub")
        sandbox = os.path.join(rutas.PRUEBA, "hub")
        for ruta in (raiz_real, fuera, casa, sandbox, rutas.NVME_PRUEBAS, os.path.join(self.tmp.name, "a", "b")):
            with self.subTest(ruta=ruta):
                self.assertEqual(hf._bajo_nvme(ruta), rutas.dentro_nvme(ruta))

    def test_un_enlace_del_scratch_que_apunta_fuera_no_cuenta(self):
        destino = tempfile.mkdtemp(prefix="fuera-", dir=rutas.PRUEBA)
        enlace = os.path.join(self.tmp.name, "enlace")
        os.symlink(destino, enlace)
        self.assertFalse(hf._bajo_nvme(enlace))
        self.assertFalse(hf._bajo_nvme(os.path.join(enlace, "hub")))

    def test_descargar_con_cache_del_scratch_pasa_la_guardia_de_la_biblioteca(self):
        """Vía real: antes del arreglo `descargar` rechazaba con «debe estar en DiscoTrabajo» y nunca empezaba."""
        hub = os.path.join(self.tmp.name, "hub")
        with mock.patch.object(hf, "_python_hf", return_value=os.path.join(self.tmp.name, "no-existe-python")):
            with self.assertRaises(hf.ErrorHf) as cm:
                hf.descargar("ggml-org/test-model-stories260K", "a" * 40, ["*.gguf"], cache_dir=hub)
        self.assertIn("huggingface_hub", str(cm.exception))

    def test_descargar_con_cache_fuera_de_la_biblioteca_sigue_rechazando(self):
        casa = os.path.join(rutas.H, "hub-no-permitido")
        with self.assertRaises(ValueError) as cm:
            hf.descargar("ggml-org/test-model-stories260K", "a" * 40, ["*.gguf"], cache_dir=casa)
        # La biblioteca puede estar en este mismo disco: lo que no vale es la carpeta, no el disco.
        self.assertEqual(str(cm.exception), "la caché de descarga debe estar dentro de la biblioteca de modelos, "
                                            f"{almacenamiento_config.nombre_visible('en')}")
        self.assertFalse(os.path.exists(casa))

    def test_en_produccion_solo_se_acepta_el_volumen_real(self):
        """Sin GESTOR_PRUEBA (proceso aparte): el scratch de pruebas deja de ser una raíz válida.

        El volumen de datos se simula con `raices.json` dentro del sandbox: el proceso de producción resuelve sus
        raíces igual que una instalación real y la prueba no toca `/Volumes` ni el volumen del usuario."""
        with tempfile.TemporaryDirectory(dir=rutas.NVME_PRUEBAS) as home:
            volumen = os.path.join(self.tmp.name, "volumen-simulado")
            biblioteca = os.path.join(volumen, "AI")
            config = os.path.join(home, ".config", "brida")
            os.makedirs(os.path.join(biblioteca, "hub"), exist_ok=True)
            os.makedirs(config, exist_ok=True)
            raices = {"nvme": biblioteca, "estado": os.path.join(volumen, "estado"),
                      "runtimes": os.path.join(volumen, "runtimes"),
                      "hf_hub": os.path.join(volumen, "huggingface", "hub"),
                      "generaciones": os.path.join(volumen, "generaciones")}
            for ruta in raices.values():
                os.makedirs(ruta, exist_ok=True)
            with open(os.path.join(config, "raices.json"), "w", encoding="utf-8") as f:
                json.dump(raices, f)
            codigo = (
                "import sys; sys.path.insert(0, sys.argv[1]); "
                "from gestor_modelos import hf, rutas; "
                "assert not rutas.aislado(); "
                "rutas._asegurar_raices(); "   # la raíz de producción es la que resuelve el propio proceso
                "real = rutas.NVME + '/hub'; "
                "print(int(hf._bajo_nvme(real)), int(hf._bajo_nvme(sys.argv[2])), int(hf._bajo_nvme(sys.argv[3])))"
            )
            scratch = os.path.join(rutas.NVME_PRUEBAS_BASE, "x", "hub")
            casa = os.path.join(home, "hub")
            r = subprocess.run([PYTHON, "-c", codigo, os.path.dirname(LIB), scratch, casa], capture_output=True,
                               text=True, timeout=60, env=_entorno_limpio(home, GESTOR_LIB=LIB))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.split(), ["1", "0", "0"])


class TestLanzarTrabajadorUsaElDelPaquete(unittest.TestCase):
    def _lanzar(self):
        with mock.patch.object(descargas.subprocess, "Popen") as popen:
            descargas.lanzar_trabajador()
        self.assertEqual(popen.call_count, 1)
        return popen.call_args.args[0]

    def test_el_trabajador_viaja_con_el_paquete_y_no_depende_del_home(self):
        with tempfile.TemporaryDirectory(dir=rutas.NVME_PRUEBAS) as casa:
            ajeno = os.path.join(casa, ".local", "bin", "modelos-descargas")
            os.makedirs(os.path.dirname(ajeno))
            open(ajeno, "w").close()
            with mock.patch.object(rutas, "H", casa), mock.patch.dict(os.environ):
                os.environ.pop("GESTOR_BIN", None)
                orden = self._lanzar()
        self.assertEqual(orden[-1], os.path.join(LIB, "bin", "modelos-descargas"))
        self.assertTrue(os.access(orden[-1], os.X_OK))

    def test_el_trabajador_hereda_gestor_lib_y_el_resto_del_entorno(self):
        with mock.patch.dict(os.environ, {"GESTOR_LIB": "/ruta/de/prueba"}):
            with mock.patch.object(descargas.subprocess, "Popen") as popen:
                descargas.lanzar_trabajador()
        self.assertEqual(popen.call_args.kwargs["env"]["GESTOR_LIB"], "/ruta/de/prueba")


class TestModelosDescargasRespetaGestorLib(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir=rutas.NVME_PRUEBAS if os.path.isdir(rutas.NVME_PRUEBAS) else None)
        self.addCleanup(self.tmp.cleanup)
        self.home = os.path.join(self.tmp.name, "home")
        os.makedirs(self.home)
        self.cli = rutas.orden_propia("modelos-descargas")
        self.assertTrue(os.path.isfile(self.cli), self.cli)

    def _ayuda(self, **extra):
        return subprocess.run([PYTHON, self.cli, "--help"], capture_output=True, text=True, timeout=60,
                              env=_entorno_limpio(self.home, **extra))

    def test_con_home_aislado_y_gestor_lib_importa_el_paquete_indicado(self):
        r = self._ayuda(GESTOR_LIB=LIB)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("Trabajador de la cola de descargas", r.stdout)
        self.assertNotIn("ModuleNotFoundError", r.stderr)

    def test_sin_gestor_lib_usa_el_paquete_que_viaja_con_la_orden(self):
        r = self._ayuda()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("Trabajador de la cola de descargas", r.stdout)

    def test_gestor_lib_manda_sobre_la_lib_del_home(self):
        """Si las dos existen gana GESTOR_LIB (como `modelos-control`): la del home no tiene el paquete."""
        os.makedirs(os.path.join(self.home, ".local", "lib"))
        r = self._ayuda(GESTOR_LIB=LIB)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("Trabajador de la cola de descargas", r.stdout)


class TestPythonHfSeResuelveEnLaInstalacionCanonica(unittest.TestCase):
    """Con HOME aislado el Python de huggingface_hub (uv tool) no cuelga del HOME en uso: se busca también en la casa canónica."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir=rutas.NVME_PRUEBAS)
        self.addCleanup(self.tmp.cleanup)
        self.casa_aislada = os.path.join(self.tmp.name, "casa-aislada")
        self.canonica = os.path.join(self.tmp.name, "canonica")
        self.rel = ".local/share/uv/tools/huggingface-hub/bin/python"
        os.makedirs(self.casa_aislada)

    def _crear(self, base: str) -> str:
        ruta = os.path.join(base, self.rel)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        open(ruta, "w").close()
        return ruta

    def _parchear(self):
        return (mock.patch.object(rutas, "PYTHON_HF", os.path.join(self.casa_aislada, self.rel)),
                mock.patch.object(rutas, "H_CANONICO", self.canonica),
                mock.patch.object(hf.importlib.util, "find_spec", return_value=None))

    def test_el_python_de_la_app_trae_la_biblioteca_y_se_prefiere(self):
        self._crear(self.canonica)
        a, b, _ = self._parchear()
        with a, b, mock.patch.object(hf.importlib.util, "find_spec", return_value=object()):
            self.assertEqual(hf._python_hf(), sys.executable)

    def test_con_home_aislado_sin_la_herramienta_usa_la_de_la_instalacion_canonica(self):
        esperado = self._crear(self.canonica)
        a, b, c = self._parchear()
        with a, b, c:
            self.assertEqual(hf._python_hf(), esperado)

    def test_si_el_home_en_uso_la_tiene_se_prefiere_esa(self):
        propia = self._crear(self.casa_aislada)
        self._crear(self.canonica)
        a, b, c = self._parchear()
        with a, b, c:
            self.assertEqual(hf._python_hf(), propia)

    def test_si_no_existe_en_ninguna_devuelve_la_del_home_para_el_mensaje_de_error(self):
        a, b, c = self._parchear()
        with a, b, c:
            self.assertEqual(hf._python_hf(), os.path.join(self.casa_aislada, self.rel))

    def test_descargar_lanza_el_python_de_la_instalacion_canonica(self):
        esperado = self._crear(self.canonica)
        hub = os.path.join(self.tmp.name, "hub")
        a, b, c = self._parchear()
        with a, b, c, mock.patch.object(hf.subprocess, "Popen", side_effect=RuntimeError("lanzado")) as popen:
            with self.assertRaises(RuntimeError):
                hf.descargar("ggml-org/test-model-stories260K", "a" * 40, ["*.gguf"], cache_dir=hub)
        self.assertEqual(popen.call_args.args[0][0], esperado)


class TestAltaCargaElCatalogoDelPaquete(unittest.TestCase):
    """`alta` carga como módulo el `mcode-catalogo` de Brida, sea cual sea la carpeta personal."""

    def test_carga_la_orden_propia(self):
        with tempfile.TemporaryDirectory(dir=rutas.NVME_PRUEBAS) as carpeta:
            with open(os.path.join(carpeta, "mcode-catalogo"), "w", encoding="utf-8") as f:
                f.write("MARCA = 'propio'\n")
            with mock.patch.dict(os.environ, {"GESTOR_BIN": carpeta}):
                self.assertEqual(alta._catalogo_script().MARCA, "propio")


def _script_humo() -> str:
    """Ruta de scripts/humo-backend.sh del repo: la variable explícita, la raíz de la app o el repo real.

    Con HOME aislado, expanduser("~") apunta a la casa de pruebas; la raíz real sale de la cuenta (pwd),
    no del HOME en uso (misma convención que test_almacenamiento_config._raiz_app). Se devuelve la primera
    candidata que existe; si ninguna, la del repo real, para que el setUp reporte la ruta intentada.
    """
    explicito = os.environ.get("HUMO_BACKEND_SCRIPT")
    if explicito:
        return explicito
    raices = [os.environ.get("GESTOR_APP_ROOT"),
              os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", "..")),
              os.path.join(pwd.getpwuid(os.getuid()).pw_dir, "AI", "gestor-modelos-app")]
    for raiz in raices:
        if raiz:
            script = os.path.join(raiz, "scripts", "humo-backend.sh")
            if os.path.isfile(script):
                return script
    return os.path.join(raices[-1], "scripts", "humo-backend.sh")


class TestHumoMarcaAvisoElEstadoLocalVacio(unittest.TestCase):
    """El humo no debe dar FALLO por `{}` en medidas o cuentas: es estado local legítimo (nada medido, nada vinculado)."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir=rutas.NVME_PRUEBAS if os.path.isdir(rutas.NVME_PRUEBAS) else None)
        self.addCleanup(self.tmp.cleanup)
        self.script = _script_humo()
        self.assertTrue(os.path.isfile(self.script), self.script)

    def _stub(self, medidas: str, cuentas: str) -> str:
        ruta = os.path.join(self.tmp.name, "modelos-control-stub")
        with open(ruta, "w") as f:
            f.write("#!/bin/sh\n"
                    'case "$1" in\n'
                    f"  medidas) printf '%s' '{medidas}' ;;\n"
                    f"  cuentas) printf '%s' '{cuentas}' ;;\n"
                    "  *) printf '%s' '{\"version_contrato\": 1, \"error\": null}' ;;\n"
                    "esac\n")
        os.chmod(ruta, os.stat(ruta).st_mode | stat.S_IXUSR)
        return ruta

    def _humo(self, medidas: str, cuentas: str):
        r = subprocess.run(["/bin/bash", self.script], capture_output=True, text=True, timeout=300,
                           env=_entorno_limpio(self.tmp.name, PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                                         MODELOS_CONTROL=self._stub(medidas, cuentas)))
        filas = {}
        for linea in r.stdout.splitlines():
            for nombre in ("medidas --json", "cuentas"):
                if linea.startswith(nombre + " "):
                    filas[nombre] = linea
        return r, filas

    def test_medidas_y_cuentas_vacias_son_aviso_con_motivo_y_no_cuentan_como_fallo(self):
        r, filas = self._humo("{}", "{}")
        self.assertIn("AVISO", filas["medidas --json"])
        self.assertIn("sin medidas", filas["medidas --json"])
        self.assertIn("AVISO", filas["cuentas"])
        self.assertIn("ninguna cuenta", filas["cuentas"])
        self.assertNotIn("FALLO", filas["medidas --json"])
        self.assertNotIn("FALLO", filas["cuentas"])
        self.assertRegex(r.stdout, r"\d+ AVISO")

    def test_un_objeto_no_vacio_mal_formado_sigue_siendo_fallo(self):
        _, filas = self._humo('{"modelo": 3}', '{"otra": {}}')
        self.assertIn("FALLO", filas["medidas --json"])
        self.assertIn("FALLO", filas["cuentas"])
        self.assertNotIn("AVISO", filas["medidas --json"])
        self.assertNotIn("AVISO", filas["cuentas"])

    def test_json_invalido_en_cuentas_sigue_siendo_fallo(self):
        _, filas = self._humo("{}", "no es json")
        self.assertIn("FALLO", filas["cuentas"])

    def test_el_veredicto_no_depende_de_los_avisos(self):
        """Con el resto de órdenes dando FALLO (el stub no las implementa) el veredicto es FALLO por ellas, no por los avisos."""
        r, filas = self._humo("{}", "{}")
        self.assertEqual(r.returncode, 1)
        self.assertNotIn("FALLO", filas["medidas --json"] + filas["cuentas"])


if __name__ == "__main__":
    unittest.main()
