"""MOTOR-RAPID: Rapid-MLX 1.1.5 como motor gestionado del registro.

Qué se prueba: la versión fijada desde PyPI (sin ofrecer otra), el guardia de admisión de la propuesta, el arranque en loopback
con `python -m rapid_mlx` y sin cachés ni descargas (por la vía real de `comando_backend` de mcode-servidor), el entorno que
lleva HOME y las cachés a convención heredada, la semántica oficial de `--loop` y `--ssd-offload` (loop 1–3, 4+ rechazado,
looped solo texto, SSD explícito y nunca automático), la predescarga del adapter loop a convención heredada, la prueba de humo
con un binario que miente sobre su versión, y la comparativa. Todo el estado va al sandbox de pruebas; no se arranca ningún
motor real.
"""
from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import shutil
import stat
import sys
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import comparativa_motores, humo_motores, instalar_motor, lanzador_rapid_mlx, motores, rutas
from gestor_modelos.pruebas import entorno
from gestor_modelos.pruebas import _parches_motores as parches_motores

WHEEL = "rapid_mlx-1.1.5-py3-none-any.whl"
SHA_WHEEL = "f231647b1e54a849da39ea0ef4ccfa9613c077bbbbf7009d305189945a5a8715"
LIB = Path(__file__).resolve().parents[2]
MCODE = Path(entorno.binarios(str(LIB))) / "mcode-servidor"


def _entrada() -> dict:
    return json.loads(json.dumps(motores.registro()["rapid-mlx"]))


def _info_pypi(version: str = "1.1.5") -> dict:
    """Respuesta de PyPI para la release exacta: su información y sus ficheros."""
    return {"info": {"version": version},
            "urls": [{"filename": WHEEL, "packagetype": "bdist_wheel", "yanked": False, "digests": {"sha256": SHA_WHEEL},
                      "url": f"https://files.pythonhosted.org/packages/f3/e9/{WHEEL}", "size": 6291027,
                      "upload_time_iso_8601": "2026-12-05T18:50:57Z"}]}


def _cargar_mcode():
    nombre = "mcode_servidor_motor_rapid"
    cargador = importlib.machinery.SourceFileLoader(nombre, str(MCODE))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(nombre, cargador))
    cargador.exec_module(modulo)
    return modulo


def _comprueba_arranque_m_serve(test, orden):
    """El arranque es `-m rapid_mlx serve` aislado del cwd: -P en 3.11+; -I con runpy antes."""
    if sys.version_info >= (3, 11):
        test.assertEqual(orden[1:5], ["-P", "-m", "rapid_mlx", "serve"])
    else:
        test.assertEqual(orden[1:3], ["-I", "-c"])
        test.assertIn("rapid_mlx", orden[3])
        test.assertEqual(orden[4], "serve")


class TestRegistroRapidMlx(unittest.TestCase):
    def test_entrada_oficial_sigue_la_ultima_de_pypi_con_su_licencia(self):
        m = motores.registro()["rapid-mlx"]
        self.assertEqual(m["gestion"], "registro")
        self.assertEqual(m["licencia"], "Apache-2.0")
        self.assertEqual(m["origen"]["tipo"], "pypi")
        self.assertEqual(m["origen"]["paquete"], "rapid-mlx")
        self.assertEqual(m["origen"]["repo"], "raullenchai/Rapid-MLX")
        self.assertEqual(motores.canal(m["origen"]), motores.CANAL_VERIFICADA)
        self.assertEqual(m["binario"], ".venv/bin/python")
        self.assertEqual(m["humo"], "rapid-mlx")
        self.assertTrue(instalar_motor._rapid_mlx_registro(m))
        self.assertTrue(motores.instalable("rapid-mlx"))

    def test_el_guardia_rechaza_otro_paquete_otro_repo_o_sin_version(self):
        for campo, valor in (("paquete", "rapid-mlx-fork"), ("repo", "otro/Rapid-MLX"), ("ultima_verificada", None)):
            rota = _entrada()
            if valor is None:
                rota["origen"].pop(campo)
            else:
                rota["origen"][campo] = valor
            self.assertFalse(instalar_motor._rapid_mlx_registro(rota), campo)
        rota = _entrada()
        rota["binario"] = ".venv/bin/rapid-mlx"   # el script con envoltorio de reparación: no se admite
        self.assertFalse(instalar_motor._rapid_mlx_registro(rota))

    def test_propuesta_no_admite_una_entrada_que_no_es_la_oficial(self):
        rota = _entrada()
        rota["binario"] = ".venv/bin/rapid-mlx"
        sal = instalar_motor.propuesta("rapid-mlx", catalogo={"rapid-mlx": rota})
        self.assertEqual(sal["estado"], "error")


class TestVersionFijadaPyPI(unittest.TestCase):
    def test_pide_solo_la_release_fijada_y_no_la_ultima(self):
        vistos = []

        def falso(url):
            vistos.append(url)
            return _info_pypi("1.1.5")

        with parches_motores.parchear(motores, "_get_json", falso):
            m = motores.registro()["rapid-mlx"]
            origen = {**m["origen"], "canal": motores.CANAL_FIJADA, "version_fijada": "1.1.5"}
            info = motores._ultima_pypi(m, origen, set())
            beta = motores._ultima_pypi(m, origen, set(), incluir_beta=True)
        self.assertEqual(vistos, ["https://pypi.org/pypi/rapid-mlx/1.1.5/json"] * 2)
        self.assertEqual(info["version"], "1.1.5")
        self.assertEqual(info["sha256"], SHA_WHEEL)
        self.assertEqual(info["asset"], WHEEL)
        self.assertEqual(beta["version"], "1.1.5")   # el canal Beta tampoco ofrece otra versión

    def test_version_no_estable_o_mala_no_llega_a_la_red(self):
        origen = {"paquete": "rapid-mlx", "version_fijada": "1.1.4rc1"}
        with parches_motores.parchear(motores, "_get_json", lambda url: self.fail("no debe consultar la red")):
            with self.assertRaises(motores.SinMotor):
                motores._ultima_pypi({"nombre": "Rapid-MLX"}, origen, set())
            with self.assertRaises(motores.SinMotor):
                motores._ultima_pypi({"nombre": "Rapid-MLX"}, {"paquete": "rapid-mlx", "version_fijada": "1.1.5"},
                                     {"1.1.5"})

    def test_si_pypi_devuelve_otra_version_no_se_instala(self):
        with parches_motores.parchear(motores, "_get_json", lambda url: _info_pypi("1.1.4")):
            with self.assertRaises(motores.SinMotor):
                motores._ultima_pypi({"nombre": "Rapid-MLX"}, {"paquete": "rapid-mlx", "version_fijada": "1.1.5"},
                                     set())

    def test_sin_pin_sigue_eligiendo_la_ultima_como_antes(self):
        fichero = {"filename": "demo-9.9.9-py3-none-any.whl", "packagetype": "bdist_wheel", "yanked": False,
                   "digests": {"sha256": SHA_WHEEL}, "size": 10,
                   "url": "https://files.pythonhosted.org/packages/aa/bb/demo-9.9.9-py3-none-any.whl"}
        datos = {"info": {"version": "9.9.9"}, "releases": {"9.9.9": [fichero]}}
        with parches_motores.parchear(motores, "_get_json", lambda url: datos):
            info = motores._ultima_pypi({"nombre": "Demo"}, {"paquete": "demo"}, set())
        self.assertEqual(info["version"], "9.9.9")
        self.assertEqual(info["asset"], "demo-9.9.9-py3-none-any.whl")


class TestArranqueLoopback(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        self.base = os.path.join(os.environ["GESTOR_PRUEBA"], "motor-rapid")
        os.makedirs(self.base, exist_ok=True)
        self.pesos = os.path.join(self.base, "pesos-diminutos")
        os.makedirs(self.pesos, exist_ok=True)
        self.python = os.path.join(self.base, "runtimes", "rapid-mlx", "actual", ".venv", "bin", "python")
        os.makedirs(os.path.dirname(self.python), exist_ok=True)
        Path(self.python).write_text("#!/bin/sh\n", encoding="utf-8")
        os.chmod(self.python, os.stat(self.python).st_mode | stat.S_IXUSR)
        # El intérprete vive en la raíz de los runtimes dedicados (la de `binario_activo`).
        parche = mock.patch.object(rutas, "RUNTIMES_DEDICADOS", os.path.join(self.base, "runtimes"))
        parche.start()
        self.addCleanup(parche.stop)

    def test_temporal_humo_queda_dentro_del_sandbox_de_pruebas(self):
        ai = os.path.join(self.base, "ai")
        scratch = os.path.join(self.base, "scratch", "pruebas-gestor")
        aislado = os.path.join(self.base, "aislado")
        os.makedirs(ai, exist_ok=True)
        with mock.patch.object(rutas, "NVME", ai), mock.patch.object(rutas, "NVME_PRUEBAS", scratch), \
                mock.patch.object(rutas, "PRUEBA", aislado):
            temporal = humo_motores._temporal()
        try:
            self.assertEqual(os.path.dirname(temporal), aislado)
            self.assertTrue(os.path.commonpath((os.path.realpath(temporal), os.path.realpath(aislado))) ==
                            os.path.realpath(aislado))
        finally:
            shutil.rmtree(temporal, ignore_errors=True)
            shutil.rmtree(os.path.join(ai, "pruebas-gestor"), ignore_errors=True)

    def test_temporal_sin_aislamiento_usa_el_espacio_reservado(self):
        ai = os.path.join(self.base, "ai")
        scratch = os.path.join(self.base, "scratch", "pruebas-gestor")
        os.makedirs(ai, exist_ok=True)
        with mock.patch.object(rutas, "NVME", ai), mock.patch.object(rutas, "PRUEBA", ""), \
                mock.patch.object(rutas, "NVME_PRUEBAS", scratch):
            temporal = humo_motores._temporal()
        try:
            self.assertEqual(os.path.dirname(temporal), scratch)
        finally:
            shutil.rmtree(temporal, ignore_errors=True)
            shutil.rmtree(os.path.join(ai, "pruebas-gestor"), ignore_errors=True)

    def _spec(self, **extra):
        return {"ruta": self.pesos, **extra}

    def test_orden_de_arranque_solo_en_loopback_con_python_y_sin_cachés(self):
        with parches_motores.parchear(motores, "binario_activo", lambda ident: self.python), \
                mock.patch.object(rutas, "NVME", self.base):
            orden = lanzador_rapid_mlx.comando(self._spec(), "inkling-2-mini", 8876)
        self.assertEqual(orden[0], self.python)
        _comprueba_arranque_m_serve(self, orden)
        self.assertEqual(orden[orden.index("--host") + 1], "127.0.0.1")
        self.assertEqual(orden[orden.index("--port") + 1], "8876")
        self.assertEqual(orden[orden.index("--served-model-name") + 1], "inkling-2-mini")
        self.assertIn("--disable-disk-caches", orden)
        self.assertIn("--disable-model-downloads", orden)
        self.assertEqual(orden[orden.index("--log-level") + 1], "WARNING")
        self.assertFalse(orden[0].endswith("rapid-mlx"), "no debe usarse el script con envoltorio de reparación")

    def test_con_troncal_de_red_el_interprete_va_en_el_mac_y_no_en_la_red(self):
        """La raíz admitida es RUNTIMES_DEDICADOS (disco del Mac), no NVME; un montaje de red se rechaza."""
        from gestor_modelos import almacenamiento_config
        with parches_motores.parchear(motores, "binario_activo", lambda ident: self.python), \
                mock.patch.object(rutas, "NVME", os.path.join(self.base, "red-no-montada")), \
                mock.patch.object(rutas, "RUNTIMES_DEDICADOS", self.base):
            orden = lanzador_rapid_mlx.comando(self._spec(), "modelo-x", 8876)
            self.assertEqual(orden[0], self.python)
            with mock.patch.object(almacenamiento_config, "en_volumen_de_red", lambda ruta: True):
                with self.assertRaises(RuntimeError):
                    lanzador_rapid_mlx.comando(self._spec(), "modelo-x", 8876)

    def test_los_extra_no_pueden_abrir_el_host_ni_cambiar_el_puerto(self):
        for extra in (["--host", "0.0.0.0"], ["--host=0.0.0.0"], ["--port", "9000"], ["--hos", "0.0.0.0"],
                      ["--ho=0.0.0.0"], ["--served", "otro"]):
            with parches_motores.parchear(motores, "binario_activo", lambda ident: self.python), \
                    mock.patch.object(rutas, "NVME", self.base):
                with self.assertRaises(ValueError):
                    lanzador_rapid_mlx.comando(self._spec(extra_args=extra), "modelo-x", 8876)

    def test_puerto_e_identificador_fuera_de_rango_se_rechazan(self):
        with parches_motores.parchear(motores, "binario_activo", lambda ident: self.python), \
                mock.patch.object(rutas, "NVME", self.base):
            with self.assertRaises(ValueError):
                lanzador_rapid_mlx.comando(self._spec(), "modelo-x", 80)
            with self.assertRaises(ValueError):
                lanzador_rapid_mlx.comando(self._spec(), "../fuera", 8876)

    def test_sin_motor_instalado_o_sin_pesos_no_arranca(self):
        with parches_motores.parchear(motores, "binario_activo", lambda ident: None):
            with self.assertRaises(RuntimeError):
                lanzador_rapid_mlx.comando(self._spec(), "modelo-x", 8876)
        with parches_motores.parchear(motores, "binario_activo", lambda ident: self.python), \
                mock.patch.object(rutas, "NVME", self.base):
            with self.assertRaises(RuntimeError):
                lanzador_rapid_mlx.comando({"ruta": os.path.join(self.base, "no-existe")}, "modelo-x", 8876)

    def test_el_entorno_lleva_home_cachés_y_telemetria_dentro_de_la_sesion(self):
        sesion = os.path.join(self.base, "sesion")
        env = lanzador_rapid_mlx.entorno_servidor(sesion)
        for clave in lanzador_rapid_mlx.SUBDIRS_SESION:
            self.assertTrue(env[clave].startswith(sesion + os.sep), clave)
            self.assertTrue(os.path.isdir(env[clave]), clave)
        self.assertEqual(env["RAPID_MLX_TELEMETRY"], "0")
        self.assertEqual(env["DO_NOT_TRACK"], "1")
        self.assertEqual(env["HF_HUB_OFFLINE"], "1")
        self.assertEqual(env["RAPID_MLX_DISABLE_MODEL_DOWNLOADS"], "1")
        self.assertEqual(env["RAPID_MLX_DISABLE_DISK_CACHES"], "1")

    def test_sin_destino_no_hay_sesion_ni_arranque(self):
        # La sesión va con el runtime; se exige SU destino, no el volumen por la clase del motor. El caso
        # negativo es un destino de verdad no disponible (dentro del volumen, sin volumen).
        with parches_motores.parchear(motores, "destino_instalable", lambda destino: False):
            with self.assertRaises(rutas.SinNvme):
                lanzador_rapid_mlx.entorno_servidor()


class TestLoopYSsdOffloadRapid(unittest.TestCase):
    """Semántica oficial de Rapid-MLX 1.1.5: `--loop` (1–3, 4+ falla, looped solo texto) y `--ssd-offload`
    (explícito, nunca automático). La predescarga del adapter loop reutiliza el bundle de convención heredada o lo trae a él."""

    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        self.base = os.path.join(os.environ["GESTOR_PRUEBA"], "motor-rapid-loop")
        shutil.rmtree(self.base, ignore_errors=True)   # cada prueba parte de cero (nada de contaminación entre ellas)
        os.makedirs(self.base, exist_ok=True)
        self.pesos = os.path.join(self.base, "pesos")
        os.makedirs(self.pesos, exist_ok=True)
        self.python = os.path.join(self.base, "runtimes", "rapid-mlx", "actual", ".venv", "bin", "python")
        os.makedirs(os.path.dirname(self.python), exist_ok=True)
        Path(self.python).write_text("#!/bin/sh\n", encoding="utf-8")
        os.chmod(self.python, os.stat(self.python).st_mode | stat.S_IXUSR)
        self.bundle = os.path.join(self.base, "models", "Looped-Qwen4-35B-A3B", "mlx", "default_t3")

    def _spec(self, **extra):
        return {"ruta": self.pesos, **extra}

    def _comando(self, ident, puerto=8876, extra_args=None, **ajustes):
        spec = self._spec(**({"extra_args": extra_args} if extra_args else {}))
        with parches_motores.parchear(motores, "binario_activo", lambda i: self.python), \
                mock.patch.object(rutas, "NVME", self.base), \
                mock.patch.object(rutas, "RUNTIMES_DEDICADOS", os.path.join(self.base, "runtimes")):
            return lanzador_rapid_mlx.comando(spec, ident, puerto, ajustes=ajustes or None)

    def _pon_bundle(self, pases=3):
        os.makedirs(self.bundle, exist_ok=True)
        Path(self.bundle, "loop_adapter_mlx.json").write_text(
            json.dumps({"format": "mlx_serve_looped_qwen4_exp_v1", "num_passes": pases}), encoding="utf-8")
        Path(self.bundle, "loop_adapter_mlx.safetensors").write_text("dummy", encoding="utf-8")

    def test_por_defecto_no_lleva_loop_ni_ssd_offload(self):
        orden = self._comando("qwen4-35b-a3b")
        self.assertNotIn("--loop", orden)
        self.assertNotIn("--ssd-offload", orden)
        self.assertNotIn("--loop-adapter", orden)

    def test_razonamiento_profundo_sirve_qwen4_con_loop_tres(self):
        self._pon_bundle()
        orden = self._comando("qwen4-35b-a3b", razonamiento_profundo=True)
        self.assertEqual(orden[orden.index("--loop") + 1], "3")
        self.assertEqual(orden[orden.index("--loop-adapter") + 1], self.bundle)

    def test_razonamiento_profundo_solo_qwen4(self):
        self._pon_bundle()
        with self.assertRaises(ValueError):
            self._comando("inkling-2-mini", razonamiento_profundo=True)

    def test_loop_cuatro_o_mas_se_rechaza(self):
        for malo in (4, 5, 0, -1):
            with self.assertRaises(ValueError):
                with parches_motores.parchear(motores, "binario_activo", lambda i: self.python), \
                        mock.patch.object(rutas, "NVME", self.base):
                    lanzador_rapid_mlx.orden(self.python, self.pesos, "qwen4-35b-a3b", 8876, loop=malo)

    def test_looped_rechaza_mllm_y_decodificacion_especulativa(self):
        self._pon_bundle()
        for extra in (["--mllm"], ["--force-spec-decode"], ["--mllm=1"]):
            with self.assertRaises(ValueError):
                self._comando("qwen4-35b-a3b", razonamiento_profundo=True, extra_args=extra)

    def test_ssd_offload_explicito_anade_la_flag(self):
        orden = self._comando("qwen4-35b-a3b", ssd_offload=True)
        self.assertIn("--ssd-offload", orden)

    def test_loop_y_ssd_offload_no_se_pueden_fijar_desde_extra_args(self):
        self._pon_bundle()
        for extra in (["--loop", "3"], ["--ssd-offload"], ["--loop-adapter", "/x"]):
            with self.assertRaises(ValueError):
                self._comando("qwen4-35b-a3b", extra_args=extra)

    def test_predescarga_reutiliza_el_bundle_de_nvme(self):
        self._pon_bundle()
        with mock.patch.object(rutas, "NVME", self.base), \
                mock.patch.object(lanzador_rapid_mlx.subprocess, "run",
                                  lambda *a, **k: self.fail("no debe descargar si el bundle ya está")):
            devuelto = lanzador_rapid_mlx.predescargar_adapter_loop(3)
        self.assertEqual(devuelto, self.bundle)

    def test_predescarga_descarga_a_nvme_cuando_falta_el_bundle(self):
        vistos = {}

        def falso_run(cmd, **kwargs):
            vistos["cmd"] = cmd
            vistos["env"] = kwargs.get("env")
            # Simula que huggingface_hub dejó los ficheros en el bundle de convención heredada.
            self._pon_bundle()
            return mock.Mock(returncode=0, stdout="", stderr="")

        with mock.patch.object(rutas, "NVME", self.base), \
                mock.patch.object(rutas, "RUNTIMES_DEDICADOS", os.path.join(self.base, "runtimes-dedicados")), \
                parches_motores.parchear(motores, "binario_activo", lambda i: self.python), \
                mock.patch.object(lanzador_rapid_mlx.subprocess, "run", falso_run):
            devuelto = lanzador_rapid_mlx.predescargar_adapter_loop(3)
        self.assertEqual(devuelto, self.bundle)
        script = vistos["cmd"][-1]
        self.assertIn("Looped-Qwen4-35B-A3B", script)
        self.assertIn("mlx/default_t3", script)
        env = vistos["env"]
        self.assertNotIn("HF_HUB_OFFLINE", env)          # la predescarga sí usa la red
        self.assertTrue(env["HF_HOME"].startswith(self.base), env["HF_HOME"])   # caché en convención heredada, nunca bajo ~


class TestMcodeServidorRapidMlx(unittest.TestCase):
    """Vía real: `comando_backend` y `entorno_backend` de mcode-servidor, con el registro y la sesión de prueba."""

    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        self.base = os.path.join(os.environ["GESTOR_PRUEBA"], "motor-rapid-mcode")
        os.makedirs(os.path.join(self.base, "pesos"), exist_ok=True)
        volumen = os.path.join(self.base, "volumen")
        os.makedirs(volumen, exist_ok=True)
        parche = mock.patch.object(rutas, "NVME", volumen)
        parche.start()
        self.addCleanup(parche.stop)
        self.python = os.path.join(self.base, "python")
        Path(self.python).write_text("#!/bin/sh\n", encoding="utf-8")
        os.chmod(self.python, 0o755)
        parche = mock.patch.object(rutas, "RUNTIMES_DEDICADOS", self.base)   # Raíz del intérprete
        parche.start()
        self.addCleanup(parche.stop)
        self.smc = _cargar_mcode()

    def test_comando_backend_sirve_en_loopback_y_no_acepta_otro_host(self):
        spec = {"motor": "rapid-mlx", "ruta": os.path.join(self.base, "pesos")}
        # Sin el constructor de Gestor (lee el catálogo real): solo hace falta lo que usa comando_backend.
        gestor = self.smc.Gestor.__new__(self.smc.Gestor)
        gestor.catalogo = {}
        with parches_motores.parchear(motores, "binario_activo", lambda ident: self.python), \
                mock.patch.object(rutas, "NVME", self.base):
            orden = gestor.comando_backend("inkling-2-mini", spec, 8877)
            spec_mala = {**spec, "extra_args": ["--host", "0.0.0.0"]}
            with self.assertRaises(RuntimeError):
                gestor.comando_backend("inkling-2-mini", spec_mala, 8877)
        _comprueba_arranque_m_serve(self, orden)
        self.assertEqual(orden[orden.index("--host") + 1], "127.0.0.1")
        self.assertEqual(orden[orden.index("--served-model-name") + 1], "inkling-2-mini")

    def test_comando_backend_aplica_razonamiento_y_ssd_desde_los_ajustes(self):
        # Los ajustes de la instancia llegan a comando_backend y el lanzador los traduce.
        spec = {"motor": "rapid-mlx", "ruta": os.path.join(self.base, "pesos")}
        bundle = os.path.join(self.base, "models", "Looped-Qwen4-35B-A3B", "mlx", "default_t3")
        os.makedirs(bundle, exist_ok=True)
        Path(bundle, "loop_adapter_mlx.json").write_text(
            json.dumps({"format": "mlx_serve_looped_qwen4_exp_v1", "num_passes": 3}), encoding="utf-8")
        Path(bundle, "loop_adapter_mlx.safetensors").write_text("dummy", encoding="utf-8")
        gestor = self.smc.Gestor.__new__(self.smc.Gestor)
        gestor.catalogo = {}
        with entorno.sustituir_en_modulos(self.smc, "_AJUSTES_INSTANCIA",
                                          {"razonamiento_profundo": True, "ssd_offload": True}), \
                parches_motores.parchear(motores, "binario_activo", lambda ident: self.python), \
                mock.patch.object(rutas, "NVME", self.base):
            orden = gestor.comando_backend("qwen4-35b-a3b", spec, 8878)
        self.assertEqual(orden[orden.index("--loop") + 1], "3")
        self.assertIn("--ssd-offload", orden)
        self.assertEqual(orden[orden.index("--loop-adapter") + 1], bundle)

    def test_entorno_backend_lleva_home_dentro_de_la_sesion(self):
        env = self.smc.entorno_backend({"motor": "rapid-mlx"})
        self.assertTrue(env["HOME"].startswith(rutas.RUNTIMES_DEDICADOS), env["HOME"])
        self.assertEqual(env["DO_NOT_TRACK"], "1")
        self.assertEqual(env["RAPID_MLX_TELEMETRY"], "0")

    def test_entorno_backend_no_hereda_el_entorno_del_usuario_ni_del_catalogo(self):
        # Variables sentinela: ni el entorno de origen ni el `entorno` del catálogo deben llegar al servidor.
        sentinelas = {"GESTOR_SENTINELA_ORIGEN": "no-debe-llegar", "GESTOR_SENTINELA_TOKEN": "no-debe-llegar"}
        with mock.patch.dict(os.environ, sentinelas):
            env = self.smc.entorno_backend({"motor": "rapid-mlx", "entorno": {"GESTOR_SENTINELA_CATALOGO": "x"}})
        for clave in list(sentinelas) + ["GESTOR_SENTINELA_CATALOGO"]:
            self.assertNotIn(clave, env)
        self.assertEqual(set(env), {*lanzador_rapid_mlx.SUBDIRS_SESION, *lanzador_rapid_mlx.VARIABLES_FIJAS,
                                    *lanzador_rapid_mlx.VARIABLES_RAPID})


class TestHumoRapidMlx(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        self.base = os.path.join(os.environ["GESTOR_PRUEBA"], "motor-rapid-humo")
        os.makedirs(self.base, exist_ok=True)

    def test_sin_fixture_de_prueba_aplaza_y_no_descarga_nada(self):
        # El modelo lo fija la fixture local; si no está, el humo se aplaza (no se descarga nada).
        with mock.patch.object(humo_motores, "_cargar_fixture",
                               return_value=(None, ("aplazada", "falta la fixture de humo «rapid-chat»"))):
            estado, detalle = humo_motores._rapid_mlx("/bin/echo", os.path.join(self.base, "1.1.3"))
        self.assertEqual(estado, "aplazada")
        self.assertIn("rapid-chat", detalle)

    def test_binario_que_no_informa_la_version_fijada_falla(self):
        raiz = os.path.join(self.base, "1.1.3")
        os.makedirs(raiz, exist_ok=True)
        falso = os.path.join(raiz, "python")
        Path(falso).write_text("#!/bin/sh\necho 1.0.0\n", encoding="utf-8")
        os.chmod(falso, 0o755)
        modelo = os.path.join(self.base, "modelo")
        os.makedirs(modelo, exist_ok=True)
        fixture = mock.Mock(modelo="humo-rapid", revision="a" * 40, prompt="ok", ruta_modelo=lambda: modelo)
        with mock.patch.object(humo_motores, "_cargar_fixture", return_value=(fixture, None)), \
                mock.patch.object(humo_motores, "_temporal", lambda: os.path.join(self.base, "tmp-humo")):
            os.makedirs(os.path.join(self.base, "tmp-humo"), exist_ok=True)
            estado, detalle = humo_motores._rapid_mlx(falso, raiz)
        self.assertEqual(estado, "fallo")
        self.assertIn("1.1.3", detalle)


class TestActualizacionPorElemento(unittest.TestCase):
    """Con el motor instalado, la vista por elemento lo lista como motor del registro con su comprobación y sin ofrecer
    «actualizar» mientras la versión fijada es la que hay. Vía real de `elementos()` con el registro real; solo se
    inyecta el inventario de instalados."""

    def test_motor_instalado_aparece_como_elemento_del_registro_sin_novedades(self):
        from gestor_modelos import actualizaciones_elemento as ae

        class _Motores:
            def registro(self):
                return motores.registro()

            def instalado(self, ident):
                return ident == "rapid-mlx"

        datos = ae.elementos(categoria="motor", colaboradores={"motores": _Motores()})
        self.assertEqual(datos["estado"], "ok")
        filas = [e for e in datos["elementos"] if e.get("nombre") == "Rapid-MLX"]
        self.assertEqual(len(filas), 1)
        fila = filas[0]
        self.assertEqual((fila["categoria"], fila["gestion"]), ("motor", "registro"))
        acciones = {a["id"]: a for a in fila["acciones"]}
        self.assertTrue(acciones["comprobar"]["habilitada"])
        self.assertFalse(acciones["actualizar"]["habilitada"])


class TestComparativaBench01(unittest.TestCase):
    def test_rapid_mlx_compite_como_motor_de_texto(self):
        self.assertTrue(comparativa_motores.motor_corresponde({"modalidades": ["texto"]}, "rapid-mlx"))
        self.assertFalse(comparativa_motores.motor_corresponde({"modalidades": ["musica"]}, "rapid-mlx"))

class TestPinDigestYAttestacionPEP740(unittest.TestCase):
    """El sha256 fijado en el registro y la atestación PEP 740 se comprueban de verdad en la vía de instalación, no
    solo en el manifiesto. Falla cerrado si PyPI publica un digest distinto al fijado, la rueda descargada se
    verifica contra el fijado y la attestation se valida con `pypi-attestations` exigiendo la identidad esperada
    del repo oficial."""

    def test_el_registro_fija_el_digest_y_la_attestation_como_datos_validados(self):
        origen = motores.registro()["rapid-mlx"]["origen"]
        self.assertEqual(origen.get("sha256_rueda"), SHA_WHEEL)
        att = origen.get("attestacion_pep740")
        self.assertIsInstance(att, dict)
        self.assertEqual(att.get("repositorio"), "https://github.com/raullenchai/Rapid-MLX")
        self.assertTrue(instalar_motor._rapid_mlx_registro(_entrada()))

    def test_el_guardia_rechaza_un_registro_sin_digest_o_sin_attestation_validos(self):
        for campo in ("sha256_rueda", "attestacion_pep740"):
            rota = _entrada()
            rota["origen"].pop(campo)
            self.assertFalse(instalar_motor._rapid_mlx_registro(rota), f"sin {campo}")
        rota = _entrada()
        rota["origen"]["sha256_rueda"] = "no-es-un-sha256"
        self.assertFalse(instalar_motor._rapid_mlx_registro(rota))
        rota = _entrada()
        rota["origen"]["sha256_rueda"] = SHA_WHEEL[:63]
        self.assertFalse(instalar_motor._rapid_mlx_registro(rota))
        rota = _entrada()
        rota["origen"]["attestacion_pep740"] = {"repositorio": "http://github.com/otro/Rapid-MLX"}
        self.assertFalse(instalar_motor._rapid_mlx_registro(rota))

    def test_sha256_rueda_fijada_valida_el_pin_o_falla(self):
        nombre = "Rapid-MLX"
        self.assertEqual(motores.sha256_rueda_fijada({"sha256_rueda": SHA_WHEEL.upper()}, nombre), SHA_WHEEL)
        self.assertIsNone(motores.sha256_rueda_fijada({}, nombre))
        for malo in ("xyz", SHA_WHEEL[:63], SHA_WHEEL + "0", 123):
            with self.assertRaises(motores.SinMotor, msg=repr(malo)):
                motores.sha256_rueda_fijada({"sha256_rueda": malo}, nombre)

    def test_la_instalacion_falla_si_pypi_publica_un_digest_distinto_al_fijado(self):
        m = {"nombre": "Rapid-MLX"}
        origen = motores.registro()["rapid-mlx"]["origen"]
        esperado = motores._digest_esperado_pypi(m, origen, {"version": "1.1.5", "sha256": SHA_WHEEL})
        self.assertEqual(esperado, SHA_WHEEL)
        with self.assertRaises(motores.SinMotor) as ctx:
            motores._digest_esperado_pypi(m, origen, {"version": "1.1.5", "sha256": "a" * 64})
        self.assertIn("no coincide", str(ctx.exception))
        # Sin pin en el registro (otros motores de PyPI), se usa el digest publicado: no hay regresión.
        self.assertEqual(motores._digest_esperado_pypi(m, {"tipo": "pypi"}, {"sha256": "a" * 64}), "a" * 64)

    def test_la_propuesta_falla_cerrada_si_el_digest_publicado_no_es_el_fijado(self):
        info = {"version": "1.1.5", "asset": WHEEL, "tipo": "pypi",
                "url": f"https://files.pythonhosted.org/packages/f3/e9/{WHEEL}",
                "tam": 6291027, "sha256": "b" * 64, "commit": None,
                "publicada": "2026-12-05T18:50:57Z"}
        sal = instalar_motor.propuesta("rapid-mlx", fuente=lambda ident: dict(info),
                                       catalogo={"rapid-mlx": _entrada()})
        self.assertEqual(sal["estado"], "error")
        self.assertEqual(sal["error"]["codigo"], "origen")
        self.assertIn("no coincide", sal["error"]["mensaje"])

    def test_la_attestation_pep740_se_verifica_en_la_via_de_instalacion(self):
        m = {"nombre": "Rapid-MLX"}
        origen = motores.registro()["rapid-mlx"]["origen"]
        ruta = "/x/etapa/rueda/" + WHEEL
        # La prueba mira la orden, no la máquina: uvx puede no estar en un HOME aislado.
        with mock.patch.object(motores.subprocess, "run") as correr, \
                parches_motores.parchear(motores, "_uvx", return_value="/x/bin/uvx"):
            correr.return_value = mock.Mock(returncode=0, stdout="OK", stderr="")
            motores._verificar_attestacion_pypi(m, origen, ruta)
        orden = list(correr.call_args[0][0])
        self.assertIn("pypi-attestations", orden)
        self.assertEqual(orden[orden.index("--from") + 1], "pypi-attestations==0.0.32")
        self.assertIn("verify", orden)
        self.assertIn(ruta, orden)
        self.assertIn("--repository", orden)
        self.assertEqual(orden[orden.index("--repository") + 1], "https://github.com/raullenchai/Rapid-MLX")
        # Una attestation que no verifica (rueda ajena o sin publicar) falla cerrado: no se instala.
        with mock.patch.object(motores.subprocess, "run") as correr, \
                parches_motores.parchear(motores, "_uvx", return_value="/x/bin/uvx"):
            correr.return_value = mock.Mock(returncode=1, stdout="", stderr="attestation not found")
            with self.assertRaises(motores.SinMotor) as ctx:
                motores._verificar_attestacion_pypi(m, origen, ruta)
        self.assertIn("no se verificó", str(ctx.exception))
        # Sin attestation declarada en el registro no se ejecuta nada (los demás motores PyPI no se ven afectados).
        with mock.patch.object(motores.subprocess, "run") as correr:
            motores._verificar_attestacion_pypi(m, {"tipo": "pypi"}, ruta)
        correr.assert_not_called()


if __name__ == "__main__":
    unittest.main()
