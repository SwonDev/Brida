"""Ninguna pre-release por la vía automática y vuelta atrás probada.

Cubre la etiqueta frente al booleano del feed, el canal Beta como elección explícita del usuario, los runtimes
binarios (`runtimes-locales`), la puerta de los actualizadores sin vuelta atrás probada y la vuelta atrás de
Atomic. Los guiones de `bin/` se cargan con `HOME` en el sandbox y sus dependencias de máquina dobladas: sin red,
sin procesos y sin instalaciones.
"""

from __future__ import annotations

import contextlib
import datetime
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import sys
import tempfile
import time
import unittest
from functools import partial
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

from gestor_modelos import actualizaciones_elemento as ae
from gestor_modelos import firmas, firmas_nucleo, instalar_motor, motores, rutas
from gestor_modelos.pruebas import entorno
from gestor_modelos.pruebas import _firma_clave
from gestor_modelos.pruebas.test_app_instalar import CATALOGO, Instalador, Procesos, Turno
from gestor_modelos.pruebas import _parches_motores as parches_motores

BIN = Path(entorno.binarios(str(Path(__file__).resolve().parents[2])))
NO_ESTABLES = ("v2.0.0rc1", "v2.0.0-dev", "v2.0.0-beta", "v2.0.0.post1")
SHA = "a" * 64


def release(tag: str, asset: str, *, prerelease: bool = False) -> dict:
    return {"tag_name": tag, "draft": False, "prerelease": prerelease, "published_at": "2026-12-01T00:00:00Z",
            "assets": [{"name": asset, "digest": f"sha256:{SHA}", "size": 1,
                        "browser_download_url": f"https://github.com/Org/Prueba/releases/download/{tag}/{asset}"}]}


class Aislada(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("esta batería solo se prueba con GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="a37r3-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        with contextlib.suppress(OSError):
            os.unlink(ae._ruta_registro())

    def guion(self, nombre: str):
        """Carga un programa de `bin/` como módulo, con su HOME dentro del caso."""
        os.makedirs(os.path.join(self.dir, ".minimax"), exist_ok=True)
        probador = SimpleNamespace(
            ACCESO="", EX_TEMPFAIL=75, ESPERA_TRAS_COMPILAR_S=0, anotar_estado=mock.Mock(), anotar_fallo=mock.Mock(),
            fallo_reciente=mock.Mock(return_value=False), probar=mock.Mock(return_value=("ok", "")),
            probar_spec=mock.Mock(), memoria_libre=mock.Mock(return_value=(True, "")),
            modelos_con_motor=mock.Mock(return_value=[("m", {"ruta": "perfil"})]),
        )
        dobles = {
            "harness_mantenimiento": SimpleNamespace(
                candado=None, edad_actualizaciones_h=lambda: 24, intervalo_actualizaciones_s=lambda: 3600,
                politica_actualizaciones=dict),
            # Los cinco actualizadores importan el probador desde el paquete; `motores-registro-actualizar`
            # aún lo usa por su nombre de nivel superior: el mismo doble.
            "motores_prueba": probador,
            "gestor_modelos.motores_prueba": probador,
        }
        cargador = importlib.machinery.SourceFileLoader(nombre.replace("-", "_"), str(BIN / nombre))
        modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        with mock.patch.dict(os.environ, {"HOME": self.dir}), mock.patch.dict(sys.modules, dobles), \
                mock.patch.object(sys, "path", list(sys.path)), mock.patch.object(sys, "dont_write_bytecode", True):
            cargador.exec_module(modulo)
        return modulo

    def callado(self, funcion, *args):
        with contextlib.redirect_stdout(io.StringIO()):
            return funcion(*args)


class TestInicioMotorSinAtajo(Aislada):
    def test_iniciar_motor_desde_colaboradores_exige_firma(self):
        propuesta = {
            "version_contrato": instalar_motor.VERSION_CONTRATO,
            "estado": "preparado",
            "motor": "sd-cpp",
            "sha256_esperado": SHA,
        }
        propuesta["confirmacion"] = {
            "confirmado": True,
            "huella": instalar_motor.huella(propuesta),
            "motor": propuesta["motor"],
        }

        with mock.patch.object(
            firmas_nucleo, "_ahora",
            lambda: datetime.datetime(2026, 12, 27, tzinfo=datetime.timezone.utc),
        ), mock.patch.object(
            instalar_motor, "_revalidar",
            side_effect=AssertionError("la ruta directa saltó la verificación de firma"),
        ) as revalidar:
            resultado = ae._colaboradores()["iniciar_motor"](propuesta)

        self.assertEqual(resultado["error"]["codigo"], "firma", resultado)
        revalidar.assert_not_called()


class TestEtiquetas(Aislada):
    def test_el_booleano_del_feed_no_basta_en_el_canal_estable(self):
        entrada = {"nombre": "Prueba", "gestion": "registro",
                   "origen": {"tipo": "github-release", "repo": "Org/Prueba", "asset": r"^prueba\.zip$"}}
        for etiqueta in NO_ESTABLES:
            feed = [release(etiqueta, "prueba.zip"), release("v1.0.0", "prueba.zip")]
            with self.subTest(etiqueta), parches_motores.parchear(motores, "registro", lambda: {"prueba": entrada}), \
                    parches_motores.parchear(motores, "_get_json", lambda url, f=feed: f):
                self.assertEqual(motores.ultima_version("prueba")["version"], "v1.0.0")

    def test_las_etiquetas_de_compilacion_siguen_valiendo_y_las_marcadas_no(self):
        for buena in ("master-1204-682da3a", "master-1201-b853093", "prism-b10709-9a9394a",
                      "atomic-v0.1.66-r3", "b12977", "v26.12.2", "0.13.13"):
            self.assertTrue(motores.etiqueta_estable(buena), buena)
        for mala in (*NO_ESTABLES, "atomic-v0.1.66-pre.20261204140549", "atomic-v0.1.66rc1",
                     "bun-v2.0.0-canary", "v26.11.4-pre-release.1"):
            self.assertFalse(motores.etiqueta_estable(mala), mala)


class TestBetaSoloPorEleccion(Aislada):
    RC, ESTABLE = "2.0.0rc1", "1.1.0"

    def info(self, version: str) -> dict:
        return {"version": version, "asset": "sd-master-abc1234-arm64.zip", "sha256": SHA, "tam": 1024,
                "url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/x/sd.zip"}

    def fuente(self, ident: str, canal_: str) -> dict:
        return self.info(self.RC if canal_ == "beta" else self.ESTABLE)

    def automatico(self, *, canal_: str, instalada: str, comprobada: str):
        if canal_ != "estable":
            self.assertEqual(ae.canal({"elemento": "motor:sd-cpp", "canal": canal_})["estado"], "completado")
        instaladas = []

        def instalar(ident, info, probar):
            instaladas.append(info["version"])
            return {"version": info["version"], "detalle": "ok"}

        col = ae._colaboradores({"fuente_motor": self.fuente, "instalar_motor": instalar,
                                 "probar_motor": lambda ident: None})
        reg = ae._leer()
        reg.setdefault("comprobado", {})["motor:sd-cpp"] = {"info": self.info(comprobada), "instalada": instalada}
        elemento = {"id": "motor:sd-cpp", "categoria": "motor", "instalada": instalada}
        return ae._aplicar_auto(elemento, reg, col, time.time()), instaladas

    def test_con_beta_elegida_el_automatico_instala_la_estable(self):
        res, instaladas = self.automatico(canal_="beta", instalada="1.0.0", comprobada=self.RC)
        self.assertEqual((res["estado"], instaladas), ("completado", [self.ESTABLE]), res)

    def test_con_beta_y_la_estable_ya_puesta_no_instala_nada(self):
        res, instaladas = self.automatico(canal_="beta", instalada=self.ESTABLE, comprobada=self.RC)
        self.assertEqual((res["estado"], instaladas), ("al_dia", []))

    def test_el_automatico_no_deshace_la_previa_que_eligio_el_usuario(self):
        res, instaladas = self.automatico(canal_="beta", instalada=self.RC, comprobada=self.RC)
        self.assertEqual((res["estado"], instaladas), ("al_dia", []))

    def test_una_comprobacion_vieja_de_beta_no_se_aplica_al_volver_a_estable(self):
        res, instaladas = self.automatico(canal_="estable", instalada="1.0.0", comprobada=self.RC)
        self.assertEqual((res["estado"], instaladas), ("fallido", []), res)

    def test_sin_eleccion_el_canal_es_estable(self):
        pol = ae._politica_de(ae._leer(), "motor:sd-cpp", "motor")
        self.assertEqual(pol["canal"], "estable")

    def test_con_beta_elegida_el_usuario_si_puede_aplicar_la_previa(self):
        """La revalidación de la instalación usa el canal de la ficha; con la estable rechazaría la propuesta."""
        firma_dir = tempfile.mkdtemp(prefix="firma-a37-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, firma_dir, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        clave = _firma_clave.Clave(firma_dir)
        _firma_clave.registrar(firmas, clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        ae.canal({"elemento": "motor:sd-cpp", "canal": "beta"})
        rutas_doble = SimpleNamespace(RUNTIMES=os.path.join(self.dir, "runtimes"), NVME=rutas.NVME)
        instalador = Instalador()
        col = {"fuente_motor": self.fuente,
               "propuesta_motor": partial(instalar_motor.propuesta, catalogo=CATALOGO, rutas_mod=rutas_doble),
               "iniciar_motor": partial(ae._colaboradores()["iniciar_motor"], instalador=instalador,
                                        turno=Turno(), procesos=Procesos(), pid=4242,
                                        version_actual=lambda: "1.0.0", catalogo=CATALOGO,
                                        rutas_mod=rutas_doble)}
        # La resolución por defecto de la instalación es la estable: doblada para que ningún fallo salga a la red.
        with parches_motores.parchear(motores, "ultima_version", lambda ident, **_: self.info(self.ESTABLE)):
            preparado = ae.preparar({"elemento": "motor:sd-cpp"}, colaboradores=col)
            self.assertEqual(preparado["estado"], "preparado", preparado)
            conf = _firma_clave.confirmacion(
                firmas, clave, "motor.instalar", preparado["confirmacion"]["huella"]
            )
            res = ae.aplicar({"elemento": "motor:sd-cpp", "plan": preparado["plan"],
                              "confirmacion": conf},
                             colaboradores=col)
        self.assertEqual(res["estado"], "completado", res)
        self.assertEqual([v["version"] for _, v in instalador.llamadas], [self.RC])

    def test_el_actualizador_horario_tampoco_deshace_la_previa(self):
        guion = self.guion("motores-registro-actualizar")
        instalar = mock.Mock()
        entrada = {"nombre": "Prueba", "gestion": "registro", "tipo": "audio", "humo": True}
        with parches_motores.multiple(motores, adoptar_legados=lambda: [], registro=lambda: {"prueba": entrada},
                                 version_instalada=lambda i: self.RC, instalar=instalar,
                                 ultima_version=lambda i: self.info(self.ESTABLE)):
            self.callado(guion._pasada)
        instalar.assert_not_called()


class TestRuntimesBinarios(Aislada):
    def elegir(self, nombre: str, feed: list[dict]):
        guion = self.guion("runtimes-locales")
        guion.api = lambda ruta: feed
        guion.publicada_hace_h = lambda fecha: 999
        guion.log = lambda mensaje: None
        elegida = guion.elegir_release(guion.RUNTIMES[nombre])
        return elegida and elegida[0]["tag_name"]

    def test_mlx_serve_toma_su_estable_y_ninguna_previa(self):
        asset = "mlx-serve-bin-macos-arm64.tar.gz"
        feed = [release("v26.12.3-pre-release.1", asset, prerelease=True),
                *[release(e, asset) for e in NO_ESTABLES], release("v26.12.2", asset)]
        self.assertEqual(self.elegir("mlx-serve", feed), "v26.12.2")

    def test_ningun_runtime_admite_previas(self):
        guion = self.guion("runtimes-locales")
        self.assertEqual([n for n, c in guion.RUNTIMES.items() if "admite_prerelease" in c], [])

    def test_llamacpp_toma_la_build_verificada_declarada_como_estable(self):
        """La excepción de llama.cpp se limita a bNNNN verificadas y declaradas en motores.json."""
        feed = [release("b13075", "llama-b13075-bin-macos-arm64.tar.gz", prerelease=True),
                release("v1.1.1", "nightly-tag.txt"),
                release("b12977", "llama-b12977-bin-macos-arm64.tar.gz", prerelease=True)]
        self.assertEqual(self.elegir("llamacpp", feed), "b13075")

    def test_el_prefijo_del_producto_no_esconde_una_previa(self):
        asset = "bun-darwin-aarch64.zip"
        self.assertEqual(self.elegir("bun", [release("bun-v2.0.0b1", asset), release("bun-v1.4.5", asset)]),
                         "bun-v1.4.5")


class TestTodosConGarantias(Aislada):
    def test_ningun_motor_con_mantenedor_propio_se_queda_sin_actualizar(self):
        actualizadores = {i for i, m in motores.registro().items() if m.get("gestion") == "actualizador"}
        self.assertEqual({i: motivo for i in actualizadores if (motivo := motores.motivo_sin_automatico(i))}, {})

    def test_un_commit_exacto_dice_de_donde_sale(self):
        catalogo = json.loads(json.dumps({"qwegn": motores.registro()["qwegn"]}))
        del catalogo["qwegn"]["mantenimiento"]["verificacion"]["referencia"]
        with self.assertRaisesRegex(motores.SinMotor, "commit_exacto"):
            motores.mantenimiento("qwegn", catalogo)


class TestSinVueltaAtrasProbada(Aislada):
    """Un motor cuya vuelta atrás no está probada no se actualiza solo, sea cual sea."""

    def setUp(self):
        super().setUp()
        real = motores.registro
        def retenidos():
            catalogo = json.loads(json.dumps(real()))
            for ident in ("qwegn", "strata", "megakernel"):
                catalogo[ident]["mantenimiento"]["rollback"]["probado"] = False
                catalogo[ident]["mantenimiento"]["motivo"] = "su vuelta atrás no está probada"
            return catalogo
        parche = parches_motores.parchear(motores, "registro", retenidos)
        parche.start()
        self.addCleanup(parche.stop)

    def test_rollback_sin_probar_es_insuficiente_aunque_haya_verificacion(self):
        catalogo = json.loads(json.dumps({"strata": motores.registro()["strata"]}))
        del catalogo["strata"]["mantenimiento"]["motivo"]
        with self.assertRaises(motores.SinMotor):
            motores.mantenimiento("strata", catalogo)

    def test_la_ficha_dice_por_que_no_es_automatico(self):
        reg = ae._leer()
        reg.setdefault("elementos", {})
        ficha = ae._elemento_motor("strata", motores.registro()["strata"], reg, time.time())
        motivo = motores.motivo_sin_automatico("strata")
        self.assertFalse(ficha["automatico"])
        self.assertEqual(ficha["autorizacion"], {"estado": "desactivada", "motivo": motivo})
        self.assertIn(motivo, ficha["detalle"])

    def strata(self, *argumentos: str, instalada: str = "1.0.0") -> list[tuple]:
        guion = self.guion("strata-actualizar")
        ordenes = []

        def orden(*args, **_):
            ordenes.append(args[:2])
            return {"ok": True, "engine": {"installed": instalada, "offered": "1.1.0",
                                           "status": "available" if instalada else "install"}}

        guion.strata = orden
        with mock.patch.object(sys, "argv", ["strata-actualizar", *argumentos]):
            self.callado(guion.main)
        return ordenes

    def test_strata_solo_actualiza_a_peticion(self):
        self.assertNotIn(("update", "--yes"), self.strata())
        self.assertIn(("update", "--yes"), self.strata("--manual"))

    def test_la_primera_instalacion_no_se_bloquea(self):
        self.assertIn(("update", "--yes"), self.strata(instalada=""))

    def test_qwegn_solo_actualiza_a_peticion_y_salta_la_previa_disfrazada(self):
        guion = self.guion("qwegn-actualizar")
        compiladas = []
        guion.api = lambda ruta: [release("v2.0.0-beta", "x"), release("v1.2.0", "x")]
        guion.enlace = lambda cual: "1.0.0"
        guion.compilar = lambda tag, version: compiladas.append(tag)
        with mock.patch.object(sys, "argv", ["qwegn-actualizar"]):
            self.callado(guion.main)
        self.assertEqual(compiladas, [])
        with mock.patch.object(sys, "argv", ["qwegn-actualizar", "--manual"]):
            self.callado(guion.main)
        self.assertEqual(compiladas, ["v1.2.0"])

    def test_megakernel_solo_cambia_de_commit_a_peticion(self):
        guion = self.guion("megakernel-actualizar")
        instalaciones = []
        guion.RAIZ = guion.SINTOMAS = os.path.join(self.dir, "mk")
        guion.SINTOMAS += "/.sintomas.json"
        guion.enlace = lambda cual: "c-anterior"
        guion.instalar_fijado = lambda: instalaciones.append(True)
        guion.log = lambda mensaje: None
        with mock.patch("gestor_modelos.cliente_github.obtener", side_effect=OSError("sin red")):
            self.callado(guion.main, [])
            self.assertEqual(instalaciones, [])
            self.callado(guion.main, ["--manual"])
        self.assertEqual(instalaciones, [True])


if __name__ == "__main__":
    unittest.main()
