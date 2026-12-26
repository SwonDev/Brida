"""Excepción de canal estable de llama.cpp: build, integridad, humo y rollback."""

from __future__ import annotations

import copy
import hashlib
import importlib.machinery
import importlib.util
import os
import shutil
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

from gestor_modelos import motores, rutas
from gestor_modelos.pruebas import _origen
from gestor_modelos.pruebas import _parches_motores as parches_motores

BIN = Path(__file__).resolve().parents[2] / "bin"
DECLARACION = {
    "tipo": "compilacion_b_verificada",
    "patron": "^b[0-9]{5,}$",
    "verificacion": "digest_asset_publicado",
    "prueba_humo": "metal",
}


def release(tag: str, asset: str, digest: str | None, *, prerelease: bool = False) -> dict:
    activo = {
        "name": asset,
        "size": 1,
        "browser_download_url": f"https://github.com/ggml-org/llama.cpp/releases/download/{tag}/{asset}",
    }
    if digest is not None:
        activo["digest"] = f"sha256:{digest}"
    return {
        "tag_name": tag,
        "draft": False,
        "prerelease": prerelease,
        "published_at": "2026-12-01T00:00:00Z",
        "assets": [activo],
    }


class Aislada(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("esta batería solo se prueba con GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="llamacpp-canal-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)

    def runtimes(self):
        dobles = {
            "harness_mantenimiento": SimpleNamespace(
                edad_actualizaciones_h=lambda: 24,
                intervalo_actualizaciones_s=lambda: 3600,
                politica_actualizaciones=dict,
            ),
            "motores_prueba": SimpleNamespace(),
        }
        cargador = importlib.machinery.SourceFileLoader("runtimes_locales_llamacpp_test", str(BIN / "runtimes-locales"))
        spec = importlib.util.spec_from_loader(cargador.name, cargador)
        modulo = importlib.util.module_from_spec(spec)
        with mock.patch.dict(os.environ, {"HOME": self.dir}), mock.patch.dict(sys.modules, dobles), \
                mock.patch.object(sys, "path", list(sys.path)), mock.patch.object(sys, "dont_write_bytecode", True):
            cargador.exec_module(modulo)
        modulo.RAIZ = os.path.join(self.dir, "AI", "runtimes")
        modulo.log = lambda _mensaje: None
        modulo.publicada_hace_h = lambda _fecha: 25
        return modulo

    def catalogo_sin_rollback_probado(self):
        catalogo = {"llamacpp": copy.deepcopy(motores.registro()["llamacpp"])}
        mantenimiento = catalogo["llamacpp"]["mantenimiento"]
        mantenimiento["rollback"]["probado"] = False
        mantenimiento["motivo"] = "vuelta atrás aún no probada en esta configuración"
        return catalogo

    def tar_llama(self, tag: str = "b13075", metal: bool = True) -> tuple[str, str]:
        fuente = Path(self.dir) / f"fuente-{tag}"
        fuente.mkdir()
        binario = fuente / "llama-server"
        dispositivos = "echo MTL0" if metal else "echo CPU"
        binario.write_text(
            "#!/bin/sh\n"
            f'if [ "$1" = "--version" ]; then echo "build {tag.lstrip("b")}"; exit 0; fi\n'
            f'if [ "$1" = "--list-devices" ]; then {dispositivos}; exit 0; fi\n'
            "exit 2\n",
            encoding="utf-8",
        )
        binario.chmod(0o755)
        archivo = Path(self.dir) / f"llama-{tag}.tar.gz"
        with tarfile.open(archivo, "w:gz") as tar:
            tar.add(binario, arcname="llama-server")
        return str(archivo), hashlib.sha256(archivo.read_bytes()).hexdigest()

    def preparar_actualizador(self, *, metal: bool = True):
        modulo = self.runtimes()
        base = Path(modulo.RAIZ) / "llamacpp"
        anterior = base / "b12977"
        anterior.mkdir(parents=True)
        _origen.escribir(anterior)
        modulo.apuntar("llamacpp", "actual", "b12977")
        archivo, digest = self.tar_llama("b13075", metal)
        feed = [
            release("b13075", "llama-b13075-bin-macos-arm64.tar.gz", digest, prerelease=True),
            release("v1.1.1", "nightly-tag.txt", digest),
            release("b12977", "llama-b12977-bin-macos-arm64.tar.gz", digest, prerelease=True),
        ]
        modulo.api = lambda _ruta: feed
        modulo.descargar = lambda _url, destino: shutil.copyfile(archivo, destino)
        return modulo


class TestDeclaracion(Aislada):
    def test_solo_llamacpp_declara_la_excepcion_tipada(self):
        registro = motores.registro()
        declarada = motores.canal_estable_excepcional("llamacpp")
        self.assertEqual(declarada, DECLARACION)
        self.assertEqual(registro["llamacpp"]["mantenimiento"]["canal_estable_excepcional"], DECLARACION)
        self.assertFalse(any(
            "canal_estable_excepcional" in (entrada.get("mantenimiento") or {})
            for ident, entrada in registro.items() if ident != "llamacpp"
        ))

    def test_el_esquema_rechaza_la_excepcion_en_otro_motor(self):
        mantenimiento = copy.deepcopy(motores.registro()["llamacpp"]["mantenimiento"])
        entrada = {
            "nombre": "Otro motor",
            "gestion": "actualizador",
            "actualizador": "runtimes-locales",
            "origen": {"tipo": "github-release", "repo": "otra/organizacion"},
            "mantenimiento": mantenimiento,
        }
        with self.assertRaises(motores.SinMotor):
            motores.mantenimiento("mlx-serve", {"mlx-serve": entrada})

    def test_la_excepcion_debe_ser_la_declaracion_tipada(self):
        """Una declaración distinta de la tipada (otro patrón, tipo o humo) se rechaza: la excepción es fija."""
        base = copy.deepcopy(motores.registro()["llamacpp"])
        variantes = (
            {**DECLARACION, "patron": ".*"},
            {**DECLARACION, "tipo": "cualquier_release"},
            {**DECLARACION, "prueba_humo": None},
        )
        for declaracion in variantes:
            entrada = copy.deepcopy(base)
            entrada["mantenimiento"]["canal_estable_excepcional"] = declaracion
            with self.subTest(declaracion=declaracion), self.assertRaises(motores.SinMotor):
                motores.mantenimiento("llamacpp", {"llamacpp": entrada})


class TestActualizacion(Aislada):
    def test_llamacpp_activa_la_ultima_build_con_digest_y_humo_metal(self):
        modulo = self.preparar_actualizador()
        modulo.actualizar("llamacpp", modulo.RUNTIMES["llamacpp"])
        self.assertEqual(modulo.enlace("llamacpp", "actual"), "b13075")
        self.assertEqual(modulo.enlace("llamacpp", "anterior"), "b12977")
        self.assertTrue(os.path.isfile(os.path.join(modulo.RAIZ, "llamacpp", "actual", "ORIGEN.txt")))

    def test_una_descarga_sin_repositorio_se_instala_y_retira_los_restos_cortados(self):
        modulo = self.preparar_actualizador()
        base = Path(modulo.RAIZ) / "llamacpp"
        viejo, reciente = base / "tmpabcd1234", base / "tmpwxyz9876"
        for carpeta in (viejo, reciente):
            carpeta.mkdir()
        os.utime(viejo, (0, 0))
        archivo = next(Path(self.dir).glob("llama-b13075.tar.gz"))
        cfg = {"carpeta": str, "binario": "llama-server", "firma": None,
               "version_esperada": lambda tag: tag.lstrip("b")}
        digest = hashlib.sha256(archivo.read_bytes()).hexdigest()
        rel = release("b13075", archivo.name, digest)
        self.assertEqual(modulo.instalar("llamacpp", cfg, rel, rel["assets"][0]), "b13075")
        self.assertIn("nodejs.org", (base / "b13075" / "ORIGEN.txt").read_text(encoding="utf-8"))
        self.assertFalse(viejo.exists())
        self.assertTrue(reciente.exists())

    def test_build_no_se_activa_si_falla_el_humo_metal(self):
        modulo = self.preparar_actualizador(metal=False)
        with self.assertRaises(modulo.NoApta):
            modulo.actualizar("llamacpp", modulo.RUNTIMES["llamacpp"])
        self.assertIn("b13075", modulo.vetadas_de("llamacpp"), "la siguiente pasada no la descarga otra vez")
        self.assertEqual(modulo.enlace("llamacpp", "actual"), "b12977")
        self.assertFalse(os.path.exists(os.path.join(modulo.RAIZ, "llamacpp", "b13075")))

    def test_rollback_no_probado_bloquea_el_avance_automatico(self):
        modulo = self.preparar_actualizador()
        catalogo = self.catalogo_sin_rollback_probado()
        instalar = mock.Mock()
        with parches_motores.parchear(motores, "registro", return_value=catalogo), \
                parches_motores.parchear(modulo, "instalar", instalar):
            modulo.actualizar("llamacpp", modulo.RUNTIMES["llamacpp"])
        self.assertEqual(modulo.enlace("llamacpp", "actual"), "b12977")
        instalar.assert_not_called()

    def test_la_excepcion_solo_admite_etiquetas_b(self):
        """El patrón declarado (^b[0-9]{5,}$) deja fuera cualquier otra pre-release del canal."""
        modulo = self.runtimes()
        digest = "a" * 64
        feed = [
            release("v2.0.0rc1", "llama-v2.0.0rc1-bin-macos-arm64.tar.gz", digest, prerelease=True),
            release("b13075", "llama-b13075-bin-macos-arm64.tar.gz", digest, prerelease=True),
        ]
        modulo.api = lambda _ruta: feed
        elegida = modulo.elegir_release(modulo.RUNTIMES["llamacpp"])
        self.assertEqual(elegida[0]["tag_name"], "b13075")

    def test_la_build_sin_digest_publicado_no_avanza(self):
        """Una bNNNN sin digest publicado no entra al canal; avanza la última b verificada."""
        modulo = self.runtimes()
        base = Path(modulo.RAIZ) / "llamacpp"
        (base / "b12900").mkdir(parents=True)
        _origen.escribir(base / "b12900")
        modulo.apuntar("llamacpp", "actual", "b12900")
        archivo, digest = self.tar_llama("b12977")
        feed = [
            release("b13075", "llama-b13075-bin-macos-arm64.tar.gz", None, prerelease=True),
            release("b12977", "llama-b12977-bin-macos-arm64.tar.gz", digest, prerelease=True),
        ]
        modulo.api = lambda _ruta: feed
        modulo.descargar = lambda _url, destino: shutil.copyfile(archivo, destino)
        modulo.actualizar("llamacpp", modulo.RUNTIMES["llamacpp"])
        self.assertEqual(modulo.enlace("llamacpp", "actual"), "b12977")
        self.assertEqual(modulo.enlace("llamacpp", "anterior"), "b12900")

    def test_un_otro_motor_no_avanza_a_una_previa(self):
        """La excepción es solo de llama.cpp: mlx-serve se queda en su estable aunque el feed traiga previas."""
        modulo = self.runtimes()
        base = Path(modulo.RAIZ) / "mlx-serve"
        (base / "26.12.2").mkdir(parents=True)
        modulo.apuntar("mlx-serve", "actual", "26.12.2")
        asset = "mlx-serve-bin-macos-arm64.tar.gz"
        feed = [release("v26.12.3", asset, "b" * 64, prerelease=True),
                release("v26.12.2", asset, "a" * 64)]
        modulo.api = lambda _ruta: feed
        descargar = mock.Mock(side_effect=AssertionError("no debe descargar ninguna previa"))
        modulo.descargar = descargar
        modulo.actualizar("mlx-serve", modulo.RUNTIMES["mlx-serve"])
        self.assertEqual(modulo.enlace("mlx-serve", "actual"), "26.12.2")
        self.assertFalse((base / "26.12.3").exists())
        descargar.assert_not_called()