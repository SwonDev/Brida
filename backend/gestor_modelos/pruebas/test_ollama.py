"""Ollama CLI/daemon, aislado y comparable en `benchmark-ejecutar`."""
from __future__ import annotations

import copy
import json
import os
import shutil
import subprocess
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import comparativa_motores as cm
from gestor_modelos import humo_motores, instalar_motor, motores, reversibles, rutas
from gestor_modelos import adaptador_ollama
from gestor_modelos.pruebas import entorno
from gestor_modelos.pruebas import _parches_motores as parches_motores


class TestR410Ollama(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("esta batería solo se prueba con GESTOR_PRUEBA")
        self.base = os.path.join(os.environ["GESTOR_PRUEBA"], "r4-10")
        os.makedirs(self.base, exist_ok=True)
        # El humo crea su temporal y sus cachés bajo la raíz de datos: en el sandbox, un volumen sintético.
        volumen = os.path.join(self.base, "volumen")
        os.makedirs(volumen, exist_ok=True)
        parche = mock.patch.object(rutas, "NVME", volumen)
        parche.start()
        self.addCleanup(parche.stop)
        montaje = parches_motores.parchear(motores, "nvme_montado", lambda: True)
        montaje.start()
        self.addCleanup(montaje.stop)

    def test_catalogo_entrega_solo_cli_por_r406a_con_humo_pequeno(self):
        entrada = motores.registro()["ollama"]
        self.assertEqual(entrada["gestion"], "registro")
        self.assertNotIn("actualizador", entrada)
        self.assertEqual(entrada["binario"], "ollama")
        self.assertEqual(entrada["clase"], "runtime_dedicado")
        self.assertEqual(entrada["origen"], {
            "tipo": "github-release", "repo": "ollama/ollama",
            "asset": r"^ollama-darwin\.tgz$", "verificacion": "digest"})
        self.assertEqual(entrada["humo"], "ollama")
        self.assertEqual(entrada["humo_modelo"], "qwen2.5:0.5b")
        self.assertLess(entrada["humo_maximo_bytes"], 1_000_000_000)

    def test_rutas_de_modelos_siguen_la_raiz_configurada_y_se_aislan(self):
        raiz = Path(rutas.OLLAMA_ROOT).resolve()
        modelos = Path(rutas.OLLAMA_MODELS).resolve()
        self.assertEqual(modelos, raiz / "models")
        self.assertEqual(Path(rutas.OLLAMA_HOME).resolve(), raiz / "home")
        self.assertEqual(Path(rutas.OLLAMA_TMP).resolve(), raiz / "tmp")
        self.assertEqual(raiz.name, "ollama")
        self.assertTrue(raiz.is_relative_to(Path(rutas.PRUEBA).resolve()))

    def test_adaptador_solo_publica_loopback_y_usa_la_ruta_de_ollama(self):
        entorno = adaptador_ollama.entorno_ollama(28870, 4096, 1)
        self.assertEqual(entorno["OLLAMA_HOST"], "127.0.0.1:28870")
        self.assertEqual(entorno["OLLAMA_MODELS"], rutas.OLLAMA_MODELS)
        self.assertEqual(entorno["OLLAMA_NO_CLOUD"], "1")
        self.assertEqual(entorno["OLLAMA_NUM_PARALLEL"], "1")

    def test_adaptador_rechaza_un_sandbox_fuera_de_nvm_equip(self):
        with self.assertRaises(ValueError):
            adaptador_ollama.entorno_ollama(28870, 4096, 1, sandbox="/tmp/ollama-smoke")

    def test_propuesta_b9_acepta_el_tarball_oficial_y_rechaza_la_app(self):
        entrada = copy.deepcopy(motores.registro()["ollama"])
        nvme = os.path.join(self.base, "nvme")
        runtimes = os.path.join(self.base, "runtimes")
        dedicados = os.path.join(nvme, "runtimes")
        os.makedirs(nvme, exist_ok=True)
        os.makedirs(runtimes, exist_ok=True)
        os.makedirs(dedicados, exist_ok=True)
        rmod = types.SimpleNamespace(NVME=nvme, RUNTIMES=runtimes, RUNTIMES_DEDICADOS=dedicados)
        release = {
            "version": "v0.40.18", "asset": "ollama-darwin.tgz",
            "tipo": "github-release", "tam": 180_000_000, "sha256": "a" * 64,
            "url": "https://github.com/ollama/ollama/releases/download/v0.40.18/ollama-darwin.tgz",
        }
        propuesta = instalar_motor.propuesta(
            "ollama", catalogo={"ollama": entrada}, fuente=lambda _ident: dict(release), rutas_mod=rmod)
        self.assertEqual(propuesta["estado"], "preparado", propuesta.get("error"))
        self.assertEqual(propuesta["artefacto"], "ollama-darwin.tgz")

        app = copy.deepcopy(entrada)
        app["binario"] = "Ollama.app/Contents/MacOS/Ollama"
        app["origen"]["asset"] = r"^Ollama-darwin\.zip$"
        rechazada = instalar_motor.propuesta(
            "ollama", catalogo={"ollama": app}, fuente=lambda _ident: dict(release), rutas_mod=rmod)
        self.assertEqual(rechazada["estado"], "error")

    def test_humo_de_ollama_usa_el_turno_seguro_y_la_prueba_de_b16(self):
        version = os.path.join(self.base, "0.40.18")
        os.makedirs(version, exist_ok=True)
        binario = os.path.join(version, "ollama")
        with mock.patch.object(humo_motores, "_hay_sitio", return_value=(True, "")), \
             mock.patch.object(humo_motores, "_ollama", return_value=("ok", "humo real")) as humo:
            self.assertEqual(humo_motores.probar("ollama", binario), ("ok", "humo real"))
        humo.assert_called_once_with(binario, version)

    def test_ollama_omlx_y_mlx_serve_comparten_la_matriz_b16(self):
        spec = {
            "motor_elegido": "ollama", "motor": "ollama", "tipo": "texto",
            "contexto": 16384, "contexto_max": 16384, "pesos_gib": 1,
            "kv_kib_por_token": 0,
            "motores": {
                "ollama": {"motor": "ollama", "binario": "/ollama", "modelo_ollama": "qwen2.5:0.5b"},
                "omlx": {"motor": "omlx", "binario": "/omlx", "ruta": "/pesos/modelo"},
                "mlx-serve": {"motor": "mlx-serve", "binario": "/mlx-serve", "ruta": "/pesos/modelo"},
            },
        }
        motores_comparables = cm.motores_candidatos(spec, existe=lambda _ruta: True)
        self.assertEqual(set(motores_comparables), {"ollama", "omlx", "mlx-serve"})
        matrices = [
            cm.celdas({**spec, **spec["motores"][motor]}, contextos=[4096, 16384],
                      concurrencia=[1], disponible_gib=64)
            for motor in motores_comparables
        ]
        self.assertEqual(matrices[1:], [matrices[0]] * (len(matrices) - 1))


def _fake_cli(texto_version: str = "Warning: client version is 0.40.19\n"):
    """Doble de codesign, spctl y `ollama --version` para probar la verificación sin tocar el CLI real."""
    def run(args, **_kwargs):
        if args[0] == "/usr/bin/codesign":
            return subprocess.CompletedProcess(args, 0, "", "Executable=ollama\nTeamIdentifier=3MU9H2V9Y9\n")
        if args[0] == "/usr/sbin/spctl":
            return subprocess.CompletedProcess(args, 0, "", "ollama: accepted\nsource=Notarized Developer ID\n")
        return subprocess.CompletedProcess(args, 0, "", texto_version)
    return run


def _ejecutable(ruta: str) -> str:
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "w", encoding="utf-8") as f:
        f.write("#!/bin/sh\nexit 0\n")
    os.chmod(ruta, 0o755)
    return ruta


class TestR410LegadoYRutaNvme(unittest.TestCase):
    """Destino en DiscoTrabajo sin seguir enlaces, staging .incoming, adopción y un solo actualizador."""

    def setUp(self):
        if not rutas.aislado():
            self.fail("esta batería solo se prueba con GESTOR_PRUEBA")
        base = os.path.join(os.environ["GESTOR_PRUEBA"], "r4-10")
        os.makedirs(base, exist_ok=True)
        self.base = tempfile.mkdtemp(prefix="legado-", dir=base)
        self.addCleanup(shutil.rmtree, self.base, True)
        # El humo exige volumen y fases de `motor instalar` «montadas»: en el sandbox, un
        # volumen sintético.
        self.nvme = os.path.join(self.base, "nvme")
        os.makedirs(self.nvme, exist_ok=True)
        parche = mock.patch.object(rutas, "NVME", self.nvme)
        parche.start()
        self.addCleanup(parche.stop)
        montaje = parches_motores.parchear(motores, "nvme_montado", lambda: True)
        montaje.start()
        self.addCleanup(montaje.stop)
        self.dedicados = os.path.join(self.nvme, "runtimes")
        self.runtimes = os.path.join(self.base, "runtimes")
        for ruta in (self.dedicados, self.runtimes):
            os.makedirs(ruta, exist_ok=True)

    def _rmod(self):
        return types.SimpleNamespace(NVME=self.nvme, RUNTIMES=self.runtimes, RUNTIMES_DEDICADOS=self.dedicados)

    def _release(self, version="v0.40.20"):
        return {"version": version, "asset": "ollama-darwin.tgz", "tipo": "github-release", "tam": 80_000_000,
                "sha256": "a" * 64,
                "url": f"https://github.com/ollama/ollama/releases/download/{version}/ollama-darwin.tgz"}

    def test_ollama_es_runtime_dedicado_y_su_carpeta_vive_en_nvme(self):
        self.assertEqual(motores.registro()["ollama"]["clase"], "runtime_dedicado")
        self.assertTrue(motores.en_nvme("ollama"))
        self.assertEqual(motores.carpeta("ollama"), os.path.join(rutas.RUNTIMES_DEDICADOS, "ollama"))

    def test_destino_ignora_el_enlace_legado_de_runtimes(self):
        # Como ~/AI/runtimes/ollama: un enlace hacia la carpeta real de la biblioteca. La propuesta usa la carpeta real.
        real = os.path.join(self.dedicados, "ollama")
        os.makedirs(real)
        os.symlink(real, os.path.join(self.runtimes, "ollama"))
        entrada = copy.deepcopy(motores.registro()["ollama"])
        propuesta = instalar_motor.propuesta("ollama", catalogo={"ollama": entrada},
                                             fuente=lambda _i: self._release(), rutas_mod=self._rmod())
        self.assertEqual(propuesta["estado"], "preparado", propuesta.get("error"))
        self.assertEqual(os.path.realpath(propuesta["destino"]["ruta"]), os.path.realpath(real))
        self.assertFalse(propuesta["destino"]["staging_nvme"])

    def test_destino_rechaza_un_enlace_que_sale_de_nvme(self):
        fuera = os.path.join(self.base, "fuera")
        os.makedirs(fuera)
        os.symlink(fuera, os.path.join(self.dedicados, "ollama"))
        entrada = copy.deepcopy(motores.registro()["ollama"])
        propuesta = instalar_motor.propuesta("ollama", catalogo={"ollama": entrada},
                                             fuente=lambda _i: self._release(), rutas_mod=self._rmod())
        self.assertEqual(propuesta["estado"], "error")
        self.assertIn("destino", str(propuesta.get("error")))

    def test_destino_rechaza_un_enlace_colgante(self):
        os.symlink(os.path.join(self.base, "no-existe"), os.path.join(self.dedicados, "ollama"))
        entrada = copy.deepcopy(motores.registro()["ollama"])
        propuesta = instalar_motor.propuesta("ollama", catalogo={"ollama": entrada},
                                             fuente=lambda _i: self._release(), rutas_mod=self._rmod())
        self.assertEqual(propuesta["estado"], "error")

    def test_verificar_cli_acepta_la_etapa_incoming(self):
        etapa = os.path.join(self.base, "v0.40.19.incoming")
        binario = _ejecutable(os.path.join(etapa, "ollama"))
        with mock.patch.object(humo_motores.subprocess, "run", side_effect=_fake_cli()):
            self.assertEqual(humo_motores.verificar_cli_ollama(binario, etapa)[0], "ok")

    def test_humo_no_falla_por_el_nombre_incoming_y_aplaza_sin_puerto(self):
        etapa = os.path.join(self.base, "v0.40.19.incoming")
        binario = _ejecutable(os.path.join(etapa, "ollama"))
        with mock.patch.object(humo_motores.subprocess, "run", side_effect=_fake_cli()), \
             mock.patch.object(humo_motores, "_puerto", return_value=None):
            estado, detalle = humo_motores._ollama(binario, etapa)
        self.assertEqual(estado, "aplazada", detalle)
        self.assertIn("puerto", detalle)

    def test_verificar_cli_exige_la_version_exacta(self):
        etapa = os.path.join(self.base, "v0.40.19.incoming")
        binario = _ejecutable(os.path.join(etapa, "ollama"))
        with mock.patch.object(humo_motores.subprocess, "run",
                               side_effect=_fake_cli("Warning: client version is 0.40.190\n")):
            self.assertEqual(humo_motores.verificar_cli_ollama(binario, etapa)[0], "fallo")

    def test_verificar_cli_rechaza_una_firma_que_no_verifica(self):
        etapa = os.path.join(self.base, "v0.40.19.incoming")
        binario = _ejecutable(os.path.join(etapa, "ollama"))
        dobles = _fake_cli()

        def run(args, **kwargs):
            if list(args[:3]) == ["/usr/bin/codesign", "--verify", "--strict"]:
                return subprocess.CompletedProcess(args, 1, "", "a sealed resource is missing or invalid")
            return dobles(args, **kwargs)

        with mock.patch.object(humo_motores.subprocess, "run", side_effect=run):
            estado, detalle = humo_motores.verificar_cli_ollama(binario, etapa)
        self.assertEqual(estado, "fallo")
        self.assertIn("no verifica", detalle)

    def _legado(self, con_anterior=True):
        """Instalación del actualizador legado: v0.40.18 (anterior) y v0.40.19 (activa), con ORIGEN.txt."""
        for version, sha in (("v0.40.18", "b" * 64), ("v0.40.19", "c" * 64)):
            carpeta_v = _ejecutable(os.path.join(self.dedicados, "ollama", version, "ollama"))
            with open(os.path.join(os.path.dirname(carpeta_v), "ORIGEN.txt"), "w", encoding="utf-8") as f:
                f.write(f"Ollama {version} (ollama/ollama), asset oficial ollama-darwin.tgz sha256 {sha} "
                        f"(digest de la API de GitHub). Notarizado, Developer ID 3MU9H2V9Y9.\n")
        raiz = os.path.join(self.dedicados, "ollama")
        os.symlink("v0.40.19", os.path.join(raiz, "actual"))
        if con_anterior:
            os.symlink("v0.40.18", os.path.join(raiz, "anterior"))
        return raiz

    def _parches(self, verificacion=("ok", "CLI firmado")):
        self.instalados = os.path.join(self.base, "motores-instalados.json")
        return [mock.patch.object(rutas, "RUNTIMES_DEDICADOS", self.dedicados),
                parches_motores.parchear(motores, "INSTALADOS", self.instalados),
                parches_motores.parchear(motores, "nvme_montado", return_value=True),
                mock.patch.object(humo_motores, "verificar_cli_ollama", return_value=verificacion)]

    def test_adopcion_legada_registra_activa_y_anterior_sin_descargar(self):
        self._legado()
        parches = self._parches()
        for p in parches:
            p.start()
            self.addCleanup(p.stop)
        adoptada = motores.adoptar_legado("ollama")
        self.assertEqual(adoptada["version"], "v0.40.19")
        with open(self.instalados, encoding="utf-8") as f:
            estado = json.load(f)["ollama"]
        self.assertEqual(estado["sha256"], "c" * 64)
        self.assertEqual(estado["versiones"], ["v0.40.18", "v0.40.19"])
        self.assertIn("adoptada del actualizador legado", estado["prueba"])
        self.assertIsNone(motores.adoptar_legado("ollama"))
        preparada = reversibles.motor_preparar("ollama")
        self.assertEqual((preparada["estado"], preparada["de"], preparada["a"]), ("preparado", "v0.40.19", "v0.40.18"))

    def test_adopcion_rechazada_si_el_cli_no_verifica_y_no_escribe_estado(self):
        self._legado()
        parches = self._parches(verificacion=("fallo", "firma"))
        for p in parches:
            p.start()
            self.addCleanup(p.stop)
        with self.assertRaises(motores.SinMotor):
            motores.adoptar_legado("ollama")
        self.assertFalse(os.path.exists(self.instalados))

    def test_instalar_reconoce_la_version_legada_sin_reinstalarla(self):
        self._legado(con_anterior=False)
        parches = self._parches()
        for p in parches:
            p.start()
            self.addCleanup(p.stop)
        sin_descarga = mock.Mock(return_value=("fallo", "no debe probarse"))
        info = self._release("v0.40.19")
        info["sha256"] = "c" * 64
        resultado = motores.instalar("ollama", sin_descarga, version=info)
        self.assertEqual(resultado["version"], "v0.40.19")
        sin_descarga.assert_not_called()

    def test_un_solo_actualizador_y_el_legado_delega(self):
        # El registro ya no declara un actualizador propio para Ollama: lo mantiene el registro.
        self.assertNotIn("actualizador", motores.registro()["ollama"])
        # La vía real es el registro del repo: su pasada adopta los legados antes de actualizar. Se lee el fichero
        # del propio árbol bajo prueba (nunca ~/.local/bin, que ataría la prueba a la instalación del usuario).
        paquete = Path(motores.__file__).resolve().parents[1]
        registro_actualizar = Path(entorno.binarios(str(paquete))) / "motores-registro-actualizar"
        self.assertTrue(registro_actualizar.is_file(), f"falta {registro_actualizar}")
        texto_registro = registro_actualizar.read_text(encoding="utf-8")
        self.assertIn("adoptar_legados", texto_registro)
        # El actualizador legado de Ollama ya no está en el árbol del producto: la prueba usa un doble sintético del
        # contrato retirado (delega en el registro y nunca descarga) en el sandbox, sin leer la instalación del usuario.
        raiz_bin = Path(os.environ["GESTOR_PRUEBA"]) / "bin-legado"
        raiz_bin.mkdir(parents=True, exist_ok=True)
        (raiz_bin / "ollama-actualizar").write_text(
            '"""Actualizador legado retirado: solo delega en motores-registro-actualizar."""\n'
            "REGISTRADOR = 'motores-registro-actualizar'\n"
            "for aviso in motores.adoptar_legados():\n"
            "    print(aviso)\n",
            encoding="utf-8",
        )
        legado = (raiz_bin / "ollama-actualizar").read_text(encoding="utf-8")
        self.assertIn("motores-registro-actualizar", legado)
        self.assertIn("adoptar_legados", legado)
        self.assertNotIn("_descargar", legado)


if __name__ == "__main__":
    unittest.main()
