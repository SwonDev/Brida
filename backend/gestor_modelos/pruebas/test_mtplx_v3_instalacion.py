"""Instalación MTPLX por `motor instalar` con índice, rueda, uv y humo simulados."""

import hashlib
import io
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import conversion_modelos, humo_motores, motores, rutas
from gestor_modelos.pruebas import _parches_motores as parches_motores


INDICE = "https://pypi.org/pypi/mtplx/json"
AVISOS_OSV = "https://api.osv.dev/v1/querybatch"
ALMACEN_RUEDAS = "https://files.pythonhosted.org/packages/"


class TestMtplxV3Instalacion(unittest.TestCase):
    def setUp(self):
        if not rutas.PRUEBA:
            self.skipTest("requiere GESTOR_PRUEBA aislado")
        self.raiz = Path(self.enterContext(tempfile.TemporaryDirectory(dir=rutas.PRUEBA)))
        self.runtimes = self.raiz / "runtimes configurados"
        self.enterContext(mock.patch.object(rutas, "RUNTIMES", str(self.runtimes)))
        self.enterContext(mock.patch.dict(os.environ, {"HOME": str(self.raiz / "home")}))
        for campo in ("INSTALADOS", "MALOS", "CANDADO_VETOS", "MARCADOR_VETOS"):
            self.enterContext(parches_motores.parchear(motores, campo, str(self.raiz / campo)))

        self.entrada = motores.registro()["mtplx"]
        self.uv = self.raiz / "app/uv"
        self.ejecutable(self.uv)
        self.legado = Path(os.path.expanduser(self.entrada["binario_legado"]))
        for nombre in ("mtplx", "mlx_lm.convert", "mlx_lm.generate"):
            self.ejecutable(self.legado.with_name(nombre))
        self.actual = self.runtimes / "mtplx/actual"
        self.ruedas = {}
        self.indice = {}
        self.sha_incorrecto_en_lock = False
        self.red = self.enterContext(mock.patch.object(motores.urllib.request, "urlopen", side_effect=self.responder))
        self.subproceso = self.enterContext(mock.patch.object(motores.subprocess, "run", side_effect=self.ejecutar))
        self.enterContext(parches_motores.parchear(motores, "_listar_procesos", return_value=""))
        self.enterContext(parches_motores.parchear(motores, "_uv", return_value=str(self.uv)))
        self.enterContext(mock.patch.object(conversion_modelos.shutil, "which",
                                            side_effect=AssertionError("herramienta buscada en PATH")))
        self.humo = mock.Mock(return_value=("ok", "humo CLI simulado"))
        self.publicar("3.1.0")

    @staticmethod
    def ejecutable(ruta):
        ruta.parent.mkdir(parents=True, exist_ok=True)
        ruta.write_text("ejecutable simulado", encoding="utf-8")
        ruta.chmod(0o700)

    def publicar(self, version):
        nombre = f"mtplx-{version}-py3-none-any.whl"
        url = ALMACEN_RUEDAS + nombre
        rueda = f"rueda simulada de MTPLX {version}".encode()
        self.ruedas[url] = rueda
        self.indice[version] = [{
            "filename": nombre, "url": url, "packagetype": "bdist_wheel", "size": len(rueda),
            "digests": {"sha256": hashlib.sha256(rueda).hexdigest()},
        }]
        return url

    def responder(self, peticion, **_):
        url = peticion.full_url
        if url == INDICE:
            respuesta = io.BytesIO(json.dumps({"releases": self.indice}).encode())
            respuesta.headers = {}   # el cliente común lee la cabecera ETag
            return respuesta
        if url == AVISOS_OSV:   # sin avisos para ningún paquete del lock
            return io.BytesIO(json.dumps({"results": [{} for _ in json.loads(peticion.data)["queries"]]}).encode())
        self.assertIn(url, self.ruedas)
        return io.BytesIO(self.ruedas[url])

    def ejecutar(self, orden, **opciones):
        if orden[0] == str(self.uv):
            carpeta_motor = Path(opciones["env"]["HOME"]).parent.parent
            self.assertEqual(carpeta_motor, self.runtimes / "mtplx")
            if orden[1] == "venv":
                self.assertIn("--relocatable", orden)
                self.assertEqual(opciones["env"]["UV_PYTHON_PREFERENCE"], "only-managed")
                self.assertEqual(opciones["env"]["UV_PYTHON_INSTALL_DIR"], str(self.runtimes / "uv-python"))
                self.assertEqual(orden[orden.index("--python") + 1], "3.13")
                self.ejecutable(Path(orden[-1]) / "bin/python")
            elif orden[1:3] == ["pip", "compile"]:
                self.assertIn("--generate-hashes", orden)
                self.assertEqual(orden[orden.index("--only-binary") + 1], ":all:")
                principal, conversion = Path(orden[-1]).read_text(encoding="utf-8").splitlines()
                self.assertEqual(conversion, "mlx-lm>=0.31,<0.32")
                version = principal.split("==")[1]
                digest = self.indice[version][0]["digests"]["sha256"]
                if self.sha_incorrecto_en_lock:
                    digest = "0" * 64
                lock = Path(orden[orden.index("-o") + 1])
                lock.write_text(f"{principal} --hash=sha256:{digest}\n"
                                f"{conversion} --hash=sha256:{'b' * 64}\n", encoding="utf-8")
            elif orden[1:3] == ["pip", "install"]:
                self.assertIn("--require-hashes", orden)
                self.assertEqual(orden[orden.index("--only-binary") + 1], ":all:")
                binarios = Path(orden[orden.index("--python") + 1]).parent
                for nombre in ("mtplx", "mlx_lm.convert", "mlx_lm.generate"):
                    self.ejecutable(binarios / nombre)
            else:
                self.fail(f"orden de uv inesperada: {orden}")
        else:
            self.assertEqual(Path(orden[0]).name, "mtplx")
            self.assertIn("--help", orden)
        return subprocess.CompletedProcess(orden, 0, stdout="ayuda simulada", stderr="")

    def test_instala_actualiza_y_conserva_la_version_anterior_si_falla_el_humo(self):
        self.assertEqual(self.entrada["origen"]["ultima_verificada"], "3.1.0")
        pack, sesion = self.raiz / "packs/model.qwp", self.raiz / "sesiones/sesion.cache"
        for ruta in (pack, sesion):
            ruta.parent.mkdir()
            ruta.write_bytes(b"datos del usuario")
        self.publicar("4.0.0rc1")

        # La instalación 3.0.0 ya existía antes de subir el suelo verificado a 3.1.0.
        # El test prepara ese estado y comprueba la actualización completa a la versión segura.
        anterior_binario = self.actual.parent / "3.0.0" / ".venv/bin/mtplx"
        self.ejecutable(anterior_binario)
        self.actual.parent.mkdir(parents=True, exist_ok=True)
        self.actual.symlink_to("3.0.0")
        Path(motores.INSTALADOS).write_text(json.dumps({"mtplx": {"versiones": ["3.0.0"]}}), encoding="utf-8")   # la puso Brida
        self.assertEqual(motores.binario("mtplx"), str(self.actual / ".venv/bin/mtplx"))

        primera = motores.instalar("mtplx", self.humo)
        self.assertEqual(primera["version"], "3.1.0")
        self.assertEqual(self.actual.readlink(), Path("3.1.0"))
        self.assertEqual(motores.binario("mtplx"), primera["ruta"])
        self.humo.assert_called_once_with(str(self.actual.parent / "3.1.0.incoming/.venv/bin/mtplx"))

        self.subproceso.reset_mock()
        self.assertEqual(motores.instalar("mtplx", self.humo)["detalle"], "ya estaba")
        self.subproceso.assert_not_called()
        self.publicar("3.1.1")
        self.assertEqual(motores.instalar("mtplx", self.humo)["version"], "3.1.1")
        self.assertEqual(self.actual.readlink(), Path("3.1.1"))
        anterior = self.actual.with_name("anterior")
        self.assertEqual(anterior.readlink(), Path("3.1.0"))

        self.publicar("3.1.2")
        self.humo.return_value = ("fallo", "CLI incompleta")
        with self.assertRaisesRegex(motores.SinMotor, "CLI incompleta"):
            motores.instalar("mtplx", self.humo, marcar_mala=True)
        self.assertEqual(self.actual.readlink(), Path("3.1.1"))
        self.assertEqual(anterior.readlink(), Path("3.1.0"))
        self.assertIn("3.1.2", motores.versiones_malas("mtplx"))
        self.assertFalse(any(self.actual.parent.glob("3.1.2*")))
        self.assertTrue(self.legado.is_file())
        for ruta in (pack, sesion):
            self.assertEqual(ruta.read_bytes(), b"datos del usuario")

    def test_sin_uv_no_descarga_la_rueda(self):
        info = motores.ultima_version("mtplx")
        self.red.reset_mock()
        with parches_motores.parchear(motores, "_uv", side_effect=motores.SinMotor("no encuentro uv")), \
             self.assertRaisesRegex(motores.SinMotor, "no encuentro uv"):
            motores.instalar("mtplx", self.humo, version=info)
        self.red.assert_not_called()
        self.subproceso.assert_not_called()
        self.humo.assert_not_called()
        self.assertEqual(motores.binario("mtplx"), str(self.legado))

    def test_rechaza_rueda_alterada_y_lock_con_otro_hash(self):
        info = motores.ultima_version("mtplx")
        original = self.ruedas[info["url"]]
        self.ruedas[info["url"]] = b"rueda alterada"
        with self.assertRaisesRegex(motores.SinMotor, "la huella no es la publicada"):
            motores.instalar("mtplx", self.humo, version=info)
        self.subproceso.assert_not_called()
        self.ruedas[info["url"]] = original
        self.sha_incorrecto_en_lock = True
        with self.assertRaisesRegex(motores.SinMotor, "el lock no fija la rueda verificada"):
            motores.instalar("mtplx", self.humo, version=info)
        self.assertFalse(any("install" in c.args[0] for c in self.subproceso.call_args_list))
        self.humo.assert_not_called()
        self.assertFalse(self.actual.is_symlink())

    def test_conversion_sigue_el_registro_y_no_mezcla_entornos(self):
        datos = {"formato": "mlx", "origen": "/pesos", "cuantizacion": "bf16"}
        self.assertEqual(conversion_modelos.ordenes(datos, "/temporal")[0][0],
                         str(self.legado.with_name("mlx_lm.convert")))
        motores.instalar("mtplx", self.humo)
        binarios = self.actual.resolve() / ".venv/bin"
        self.assertEqual(conversion_modelos.ordenes(datos, "/temporal")[0][0], str(binarios / "mlx_lm.convert"))
        self.assertEqual(conversion_modelos.herramientas_de("mlx")["generador"], str(binarios / "mlx_lm.generate"))

        (binarios / "mlx_lm.convert").unlink()
        (binarios / "mlx_lm.generate").chmod(0o600)
        with mock.patch.object(conversion_modelos.shutil, "which", return_value=None):
            self.assertEqual(conversion_modelos.herramientas_de("mlx"), {
                "mlx_lm": "mlx_lm.convert", "generador": "",
            })

    def test_conversion_mlx_recurre_al_path_sin_mtplx(self):
        rutas_path = {
            "mlx_lm.convert": str(self.raiz / "path" / "mlx_lm.convert"),
            "mlx_lm.generate": str(self.raiz / "path" / "mlx_lm.generate"),
        }
        with parches_motores.parchear(motores, "binario", return_value=None), \
                mock.patch.object(conversion_modelos.shutil, "which", side_effect=rutas_path.get) as buscar:
            self.assertEqual(conversion_modelos.herramientas_de("mlx"), {
                "mlx_lm": rutas_path["mlx_lm.convert"],
                "generador": rutas_path["mlx_lm.generate"],
            })
        self.assertEqual(buscar.call_args_list, [mock.call("mlx_lm.convert"), mock.call("mlx_lm.generate")])

    def test_humo_consulta_flags_publicos_y_avanzados_en_sus_ayudas_reales(self):
        version = subprocess.CompletedProcess([], 0, stdout="mtplx 3.0.0", stderr="")
        publicos = "--model --host --port --no-auth --context-window --kv-quant --speculation --s-mode " \
            "--fan-mode --ssd-session-cache --yes"
        avanzados = "--model-id --ssd-session-cache-dir --ssd-session-cache-max-size --no-stats-footer"

        def responder(orden, **_):
            if orden[1:] == ["--version"]:
                return version
            if orden[1:] == ["serve", "--help"]:
                return subprocess.CompletedProcess(orden, 0, stdout=publicos, stderr="")
            if orden[1:] == ["help", "flags"]:
                return subprocess.CompletedProcess(orden, 0, stdout=avanzados, stderr="")
            self.fail(f"MTPLX recibió una orden inesperada: {orden}")

        with mock.patch.object(humo_motores, "_temporal", side_effect=lambda: tempfile.mkdtemp(dir=self.raiz)), \
             mock.patch.object(humo_motores.subprocess, "run", side_effect=responder) as ejecutar:
            estado, detalle = humo_motores._mtplx("/tmp/mtplx", "/tmp/3.0.0")

        self.assertEqual((estado, detalle), ("ok", "MTPLX 3.0.0 responde a --version y documenta serve; sin modelo ni red"))
        self.assertEqual([llamada.args[0][1:] for llamada in ejecutar.call_args_list], [
            ["--version"], ["serve", "--help"], ["help", "flags"],
        ])

    def test_humo_falla_si_la_ayuda_avanzada_omite_un_flag_requerido(self):
        salidas = {
            ("--version",): "mtplx 3.0.0",
            ("serve", "--help"): "--model --host --port --no-auth --context-window --kv-quant --speculation "
                "--s-mode --fan-mode --ssd-session-cache --yes",
            ("help", "flags"): "--model-id --ssd-session-cache-dir --no-stats-footer",
        }

        def responder(orden, **_):
            return subprocess.CompletedProcess(orden, 0, stdout=salidas[tuple(orden[1:])], stderr="")

        with mock.patch.object(humo_motores, "_temporal", side_effect=lambda: tempfile.mkdtemp(dir=self.raiz)), \
             mock.patch.object(humo_motores.subprocess, "run", side_effect=responder):
            estado, detalle = humo_motores._mtplx("/tmp/mtplx", "/tmp/3.0.0")

        self.assertEqual(estado, "fallo")
        self.assertEqual(detalle, "mtplx help flags no publica flags requeridos: --ssd-session-cache-max-size")
