"""Instalar un motor como trabajo observable. Pruebas aisladas, sin red ni procesos reales.

`motores.instalar`, la fuente oficial, el turno de prueba real y los procesos son dobles inyectados:
nada descarga, compila ni carga un modelo. GESTOR_PRUEBA aísla el registro de trabajos y los destinos.
Contrato de `motor instalar`, con campos aditivos (red, confirmación, -j 2, turno y rollback).
"""

from __future__ import annotations

import io
import json
import os
import signal
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import firmas, firmas_ranuras, rutas  # noqa: E402
from gestor_modelos.pruebas import entorno   # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
CLAVES_B9 = {
    "version_contrato",
    "job_id",
    "motor",
    "estado",
    "version",
    "origen_oficial",
    "sha256_esperado",
    "sha256_verificado",
    "paso",
    "cancelable",
    "rollback",
    "red",
    "confirmacion",
    "destino",
    "compilacion",
    "prueba",
    "progreso",
    "error",
}
SHA = "a" * 64
CATALOGO = {
    "sd-cpp": {
        "nombre": "stable-diffusion.cpp",
        "gestion": "registro",
        "binario": "sd-server",
        "origen": {
            "tipo": "github-release",
            "repo": "leejet/stable-diffusion.cpp",
            "asset": "^sd-master-[0-9a-f]{7}-arm64\\.zip$",
        },
    },
    "omlx": {"nombre": "oMLX", "gestion": "actualizador"},
    "mlx-vlm": {"nombre": "mlx-vlm", "gestion": "conocido"},
    "ollama": {"nombre": "Ollama", "gestion": "registro"},
}
VERSION = {
    "version": "master-abc1234",
    "asset": "sd-master-abc1234-arm64.zip",
    "url": "https://github.com/leejet/stable-diffusion.cpp/releases/download/master/sd.zip",
    "sha256": SHA,
    "tam": 1024,
}


def exigir_aislado():
    """Fail-closed: sin GESTOR_PRUEBA el registro de trabajos sería el real."""
    if not rutas.aislado():
        raise AssertionError("prueba sin GESTOR_PRUEBA: no se escribe el estado real")
    # Las pruebas nunca consultan la raíz de ranuras del disco real, incluso si corre el sandbox fuera del checkout.
    firmas_ranuras.RAIZ_RANURAS = os.path.join(os.environ["GESTOR_PRUEBA"], "ranuras")
    os.makedirs(firmas_ranuras.RAIZ_RANURAS, exist_ok=True)


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        from gestor_modelos import rutas
        with tempfile.TemporaryDirectory(prefix="gestor-b9-", dir=rutas.NVME_PRUEBAS) as prueba:
            r = subprocess.run(
                [
                    sys.executable,
                    "-m",
                    "unittest",
                    "gestor_modelos.pruebas.test_app_instalar",
                    "-v",
                ],
                cwd=LIB,
                capture_output=True,
                text=True,
                env=entorno.entorno_aislado(sandbox=prueba, GESTOR_TEST_INTERNO="1",
                                            PYTHONDONTWRITEBYTECODE="1"),
            )
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class Aislado(unittest.TestCase):
    def setUp(self):
        exigir_aislado()
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-b9-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        self.rutas_doble = type(
            "R",
            (),
            {
                "RUNTIMES": os.path.join(os.environ["GESTOR_PRUEBA"], "runtimes"),
                "NVME": rutas.NVME,
            },
        )()
        p = mock.patch("urllib.request.urlopen",
                       side_effect=AssertionError("sin red: urllib.request.urlopen"))
        p.start()
        self.addCleanup(p.stop)
        run_real, popen_real = subprocess.run, subprocess.Popen

        def es_openssl(argv):
            return isinstance(argv, (list, tuple)) and bool(argv) and Path(str(argv[0])).name == "openssl"

        def run_aislado(argv, *args, **kwargs):
            if es_openssl(argv):
                return run_real(argv, *args, **kwargs)
            raise AssertionError("sin procesos ni red: subprocess.run")

        def popen_aislado(argv, *args, **kwargs):
            if es_openssl(argv):
                return popen_real(argv, *args, **kwargs)
            raise AssertionError("sin procesos ni red: subprocess.Popen")

        for objetivo, reemplazo in (("subprocess.run", run_aislado), ("subprocess.Popen", popen_aislado)):
            p = mock.patch(objetivo, new=reemplazo)
            p.start()
            self.addCleanup(p.stop)

    def firmar(self, huella):
        return _firma_clave.confirmacion(firmas, self.clave, "motor.instalar", huella)

    def propuesta(self, ident="sd-cpp", **cambios):
        from gestor_modelos import instalar_motor

        kw = {
            "catalogo": CATALOGO,
            "fuente": lambda _id: dict(VERSION),
            "rutas_mod": self.rutas_doble,
        }
        kw.update(cambios)
        return instalar_motor.propuesta(ident, **kw)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestPropuesta(Aislado):
    def test_contrato_y_declaraciones(self):
        sal = self.propuesta()
        self.assertTrue(CLAVES_B9 <= set(sal), CLAVES_B9 - set(sal))
        self.assertEqual(sal["version_contrato"], 1)
        self.assertEqual(sal["estado"], "preparado")
        self.assertEqual(sal["sha256_esperado"], SHA)
        self.assertIn("github.com", sal["origen_oficial"])
        self.assertTrue(sal["red"]["usa"])
        self.assertEqual(sal["red"]["proveedores"], ["github"])
        self.assertTrue(sal["confirmacion"]["requerida"])
        self.assertFalse(sal["confirmacion"]["confirmado"])
        self.assertEqual(len(sal["confirmacion"]["huella"]), 64)
        self.assertEqual(sal["compilacion"]["max_jobs"], 2)
        self.assertEqual(sal["compilacion"]["makeflags"], "-j2")
        self.assertTrue(sal["prueba"]["turno_separado"])
        self.assertFalse(sal["destino"]["staging_nvme"])
        self.assertEqual(
            sal["destino"]["ruta"], os.path.join(os.path.realpath(self.rutas_doble.RUNTIMES), "sd-cpp")
        )
        self.assertIsNone(sal["job_id"])
        self.assertTrue(sal["requiere_confirmacion"])
        self.assertIsNone(sal["error"])

    def test_ollama_cli_oficial_se_propone_con_confirmacion(self):
        """El tarball oficial del CLI se puede proponer; no se instala ni se consulta la red."""
        from gestor_modelos import motores

        registro = json.loads((Path(__file__).resolve().parents[1] / "motores.json").read_text())
        runtimes = Path(os.environ["GESTOR_PRUEBA"]) / "runtimes"
        dedicados = runtimes / "dedicados"
        dedicados.mkdir(parents=True, exist_ok=True)
        rutas_dedicadas = type(
            "R",
            (),
            {
                "RUNTIMES": str(runtimes),
                "RUNTIMES_DEDICADOS": str(dedicados),
                "NVME": rutas.NVME,
            },
        )()
        version = {
            "version": "0.13.5",
            "asset": "ollama-darwin.tgz",
            "url": "https://github.com/ollama/ollama/releases/download/v0.13.5/ollama-darwin.tgz",
            "sha256": SHA,
            "tam": 1024,
        }

        sal = self.propuesta(
            "ollama",
            catalogo={"ollama": registro["ollama"]},
            fuente=lambda _ident: dict(version),
            rutas_mod=rutas_dedicadas,
        )

        self.assertEqual(sal["estado"], "preparado", sal)
        self.assertEqual(sal["motor"], "ollama")
        self.assertEqual(sal["artefacto"], "ollama-darwin.tgz")
        self.assertEqual(sal["origen_oficial"], version["url"])
        self.assertTrue(sal["confirmacion"]["requerida"])
        self.assertFalse(sal["confirmacion"]["confirmado"])
        self.assertEqual(sal["destino"]["ruta"], str(dedicados / "ollama"))

    def test_notas_de_la_release_propuesta(self):
        """El `body` de la release de GitHub llega como texto acotado; sin él, `notas` es null."""
        from gestor_modelos import motores
        self.assertIsNone(self.propuesta()["notas"])
        notas = motores.notas_release({"body": "## Cambios\r\n- uno\x07\n\n\n\n- dos", "name": "v1.2",
                                       "html_url": "https://github.com/o/r/releases/tag/v1.2",
                                       "published_at": "2026-11-20T10:00:00Z"})
        self.assertEqual(notas, {"fuente": "github", "titulo": "v1.2", "texto": "## Cambios\n- uno\n\n- dos",
                                 "url": "https://github.com/o/r/releases/tag/v1.2", "fecha": "2026-11-20T10:00:00Z"})
        self.assertIsNone(motores.notas_release({"html_url": "javascript:x"}))
        sal = self.propuesta(fuente=lambda _id: {**VERSION, "notas": notas})
        self.assertEqual(sal["notas"], notas)
        self.assertEqual(sal["confirmacion"]["huella"], self.propuesta()["confirmacion"]["huella"])   # fuera de la huella

    def test_rechaza_catalogo_url_y_prohibidos(self):
        for ident in (
            "desconocido",
            "https://ejemplo.com/x",
            "../sd-cpp",
            "ollama",
            "omlx",
            "mlx-vlm",
        ):
            sal = self.propuesta(ident)
            self.assertEqual(sal["estado"], "error", ident)
            self.assertIsNone(sal["job_id"])
            self.assertNotIn("http", sal["error"]["mensaje"])

    def test_rechaza_sin_hash_o_sin_origen_oficial(self):
        for version in (
            {**VERSION, "sha256": ""},
            {**VERSION, "sha256": "xyz"},
            {**VERSION, "url": "http://ejemplo.com/x.zip"},
            {**VERSION, "url": "https://ejemplo.com/x.zip"},
        ):
            sal = self.propuesta(fuente=lambda _id, v=version: v)
            self.assertEqual(sal["estado"], "error")
            self.assertIn(sal["error"]["codigo"], ("hash", "origen"))

    def test_rechaza_staging_en_nvme(self):
        nvme_no_montado = os.path.join(os.environ["GESTOR_PRUEBA"], "nvme-no-montado")
        mal = type(
            "R",
            (),
            {
                "RUNTIMES": f"{nvme_no_montado}/runtimes",
                "NVME": nvme_no_montado,
            },
        )()
        sal = self.propuesta(rutas_mod=mal)
        self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("error", "destino"))


class Procesos:
    """Doble del reloj de procesos: marca fija, nunca arranca nada."""

    def __init__(self, inicio=777):
        self.inicio_valor, self.visto = inicio, []

    def inicio(self, pid):
        self.visto.append(pid)
        return self.inicio_valor


class Instalador:
    """Doble de `motores.instalar`: recorre las fases sin descargar, compilar ni escribir."""

    def __init__(self, error=None, *, fallo_prueba=False, resultado=None):
        self.error, self.fallo_prueba, self.resultado = error, fallo_prueba, resultado
        self.llamadas, self.entorno, self.probas = [], [], []

    def __call__(self, ident, probar, version=None, al_progreso=None):
        self.llamadas.append((ident, dict(version or {})))
        self.entorno.append(
            (os.environ.get("MAKEFLAGS"), os.environ.get("CMAKE_BUILD_PARALLEL_LEVEL"))
        )
        for mensaje in (
            "descargando sd-cpp",
            "verificando SHA-256",
            "compilando sd-cpp",
        ):
            al_progreso(mensaje)
        if self.error:
            raise self.error
        estado, detalle = (
            ("fallo", "la prueba no pasó")
            if self.fallo_prueba
            else probar("/runtimes/sd-cpp/sd-server")
        )
        self.probas.append(estado)
        if estado != "ok":
            from gestor_modelos import motores

            raise motores.PruebaNoSuperada(detalle)   # lo que lanza el de verdad
        al_progreso("promoviendo sd-cpp")
        return self.resultado or {
            "version": version["version"],
            "ruta": "/runtimes/actual",
            "detalle": detalle,
        }


class Turno:
    """Doble del turno de prueba real: registra la petición; nunca carga un modelo."""

    def __init__(self, estado="ok", detalle="prueba real en turno separado"):
        self.estado, self.detalle, self.llamadas = estado, detalle, []

    def __call__(self, ident, binario):
        self.llamadas.append((ident, binario))
        return self.estado, self.detalle


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestIniciar(Aislado):
    def datos(self, prop=None, **cambios):
        from gestor_modelos import instalar_motor

        prop = prop or self.propuesta()
        conf = {
            "requerida": True,
            "huella": instalar_motor.huella(prop),
            "confirmado": True,
        }
        if "confirmacion" in cambios:
            modificacion = cambios.pop("confirmacion")
            conf.update(modificacion)
            if conf.get("confirmado") is True and conf.get("huella") == instalar_motor.huella(prop):
                conf = self.firmar(conf["huella"])
        else:
            conf = self.firmar(conf["huella"])
        return {**prop, **cambios, "confirmacion": conf}

    def ejecutar(
        self, datos, *, instalador=None, turno=None, actual=None, revertir=None
    ):
        from gestor_modelos import instalar_motor

        return instalar_motor.iniciar(
            datos,
            instalador=instalador or Instalador(),
            turno=turno or Turno(),
            procesos=Procesos(),
            pid=4242,
            version_actual=actual or (lambda: "v-anterior"),
            revertir=revertir, fuente=lambda ident: dict(VERSION), catalogo=CATALOGO,
            rutas_mod=self.rutas_doble,
        )

    def test_job_pid_hash_fases_j2_y_turno_separado(self):
        from gestor_modelos import rutas, trabajos

        inst, turno = Instalador(), Turno()
        sal = self.ejecutar(self.datos(), instalador=inst, turno=turno)
        self.assertTrue(CLAVES_B9 <= set(sal), CLAVES_B9 - set(sal))
        self.assertEqual(sal["estado"], "completado")
        self.assertIsNotNone(sal["job_id"])
        self.assertTrue(sal["sha256_verificado"])
        self.assertEqual(sal["paso"], "promoviendo sd-cpp")
        self.assertEqual(sal["prueba"]["estado"], "ok")
        self.assertEqual(inst.llamadas[0][1]["sha256"], SHA)
        self.assertEqual(inst.entorno, [("-j2", "2")])
        self.assertEqual(turno.llamadas, [("sd-cpp", "/runtimes/sd-cpp/sd-server")])
        for fase in (
            "descargando",
            "verificando",
            "compilando",
            "probando",
            "promoviendo",
            "completado",
        ):
            self.assertIn(fase, sal["progreso"]["fases"])
        t = trabajos.leer(sal["job_id"])
        self.assertEqual(t["tipo"], "instalar_motor")
        self.assertEqual((t["pid"], t["inicio"]), (4242, 777))
        self.assertEqual(t["estado"], "completado")
        base_pruebas = os.path.abspath(rutas.NVME_PRUEBAS)
        destino = os.path.abspath(t["meta"]["destino"])
        self.assertEqual(os.path.commonpath((base_pruebas, destino)), base_pruebas)
        self.assertNotIn(f"{rutas.NVME}/", destino)
        self.assertEqual(sal["rollback"], {"disponible": True, "estado": "sin_cambios"})
        self.assertFalse(sal["cancelable"])
        self.assertIsNone(sal["error"])

    def test_sin_confirmacion_no_crea_job_ni_instala(self):
        from gestor_modelos import trabajos

        antes = len(trabajos.listar())
        prop, inst = self.propuesta(), Instalador()
        for datos in (
            prop,
            self.datos(prop, confirmacion={"confirmado": False}),
            self.datos(prop, confirmacion={"huella": "0" * 64}),
            self.datos(prop, sha256_esperado="b" * 64),
        ):
            sal = self.ejecutar(datos, instalador=inst)
            self.assertEqual(sal["estado"], "error", sal)
            self.assertIsNone(sal["job_id"])
            self.assertEqual(inst.llamadas, [])
            self.assertEqual(len(trabajos.listar()), antes)

    def test_fallo_de_prueba_no_promueve_y_deja_rollback(self):
        from gestor_modelos import trabajos

        sal = self.ejecutar(self.datos(), instalador=Instalador(fallo_prueba=True))
        self.assertEqual(sal["estado"], "fallido")
        self.assertEqual(sal["error"]["codigo"], "prueba")
        self.assertFalse(sal["sha256_verificado"])
        self.assertNotIn("promoviendo", sal["progreso"]["fases"])
        self.assertEqual(sal["rollback"], {"disponible": False, "estado": "manual"})
        self.assertEqual(trabajos.leer(sal["job_id"])["estado"], "fallido")

    def test_el_error_dice_su_motivo_y_su_clase_la_da_el_tipo(self):
        """«No se pudo leer la versión instalada» salía de cualquier motivo que dijera «versión», también de una retención."""
        from gestor_modelos import motores
        aviso = "MTPLX 3.2.0: no hay versión corregida compatible (pillow==13.0.0: GHSA-rr9w-vmjp-9cg9)"
        for error, codigo in ((motores.AvisosSinArreglo(aviso, ["pillow==13.0.0: GHSA-rr9w-vmjp-9cg9"]), "seguridad"),
                              (motores.HuellaDistinta("la huella no es la publicada para esta versión"), "hash"),
                              (motores.PruebaNoSuperada("la prueba no pasó con esta versión"), "prueba"),
                              (motores.Aplazada("versión lista: hay modelos cargados"), "aplazada"),
                              (motores.SinMotor("esa versión no trae prueba ni hash"), "instalacion"),
                              (OSError("disco lleno"), "instalacion")):
            with self.subTest(type(error).__name__):
                sal = self.ejecutar(self.datos(), instalador=Instalador(error))
                self.assertEqual(sal["error"]["codigo"], codigo)
                self.assertIn(str(error), sal["error"]["mensaje"])
                self.assertNotIn("leer la versión", sal["error"]["mensaje"])

    def test_lo_retenido_por_avisos_se_ensena_al_volver_a_pedirlo_y_se_puede_aceptar(self):
        from gestor_modelos import instalar_motor, motores
        import motores_prueba
        self.addCleanup(motores_prueba.anotar_estado, "sd-cpp", fallo=None)
        retenida = motores.AvisosSinArreglo("retenida", ["pillow==13.0.0: GHSA-rr9w-vmjp-9cg9"])
        self.ejecutar(self.datos(), instalador=Instalador(retenida))
        veto = instalar_motor._avisos_retenidos("sd-cpp", VERSION["version"])
        self.assertEqual((veto["causa"], veto["cves"]), ("cve", ["GHSA-rr9w-vmjp-9cg9"]))
        self.assertIsNone(instalar_motor._avisos_retenidos("sd-cpp", "otra"), "solo esa versión")
        with parches_motores.parchear(motores, "veto_vigente", lambda *_: None):
            p = self.propuesta(explicita=True)
        self.assertEqual(p["veto"]["cves"], ["GHSA-rr9w-vmjp-9cg9"])
        self.assertTrue(p["vetada"])

    def test_vuelta_atras_cuando_el_fallo_cambio_la_version(self):
        revertidos = []

        def revertir(ident, version):
            revertidos.append((ident, version))
            return True

        estados = iter(["v-anterior", "v-nueva"])
        sal = self.ejecutar(
            self.datos(),
            instalador=Instalador(fallo_prueba=True),
            actual=lambda: next(estados),
            revertir=revertir,
        )
        self.assertEqual(sal["rollback"]["estado"], "restaurado")
        self.assertEqual(revertidos, [("sd-cpp", "v-anterior")])

    def test_sin_restaurador_no_se_inventa_la_vuelta_atras(self):
        estados = iter(["v-anterior", "v-nueva"])
        sal = self.ejecutar(
            self.datos(),
            instalador=Instalador(fallo_prueba=True),
            actual=lambda: next(estados),
        )
        self.assertEqual(sal["rollback"], {"disponible": False, "estado": "manual"})
        self.assertEqual(sal["error"]["codigo"], "rollback_requerido")

    def test_confirmacion_no_acepta_artefacto_ni_url_alterados(self):
        from gestor_modelos import instalar_motor

        for cambios in (
            {"artefacto": "../mal.zip"},
            {"url_artefacto": "https://ejemplo.com/mal.zip"},
            {"version": "../mal"},
        ):
            datos = self.datos(**cambios)
            datos["confirmacion"]["huella"] = instalar_motor.huella(datos)
            sal = self.ejecutar(datos)
            self.assertEqual(sal["estado"], "error", cambios)
            self.assertIsNone(sal["job_id"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestControl(Aislado):
    def _job(self, fase="descargando", *, vivo=True, tipo="instalar_motor"):
        from gestor_modelos import trabajos

        reloj = Procesos(777 if vivo else None)
        with mock.patch.object(trabajos, "procesos", reloj):
            t = trabajos.registrar(
                tipo,
                {"motor": "sd-cpp", "fase": fase, "pasos": [], "fases": []},
                pid=4242,
                inicio=777,
            )
            if tipo == "instalar_motor":
                trabajos.iniciar(t["id"], pid=4242, inicio=777)
        return t["id"], reloj

    def test_estado_contrato_y_job_ajeno(self):
        from gestor_modelos import instalar_motor

        jid, _ = self._job()
        sal = instalar_motor.estado(jid)
        self.assertTrue(CLAVES_B9 <= set(sal), CLAVES_B9 - set(sal))
        self.assertEqual((sal["job_id"], sal["estado"]), (jid, "descargando"))
        self.assertEqual(sal["motor"], "sd-cpp")
        self.assertTrue(sal["cancelable"])
        self.assertIsNone(instalar_motor.estado("no-existe"))
        ajeno, _ = self._job(tipo="verificar_modelo")
        self.assertIsNone(instalar_motor.estado(ajeno))

    def test_cancelacion_segura_y_confirmacion(self):
        from gestor_modelos import instalar_motor, trabajos

        jid, reloj = self._job()
        with (
            mock.patch.object(trabajos, "procesos", reloj),
            mock.patch.object(trabajos.os, "getpgid", return_value=4242),
            mock.patch("os.killpg") as senal,
        ):
            sal = instalar_motor.cancelar(jid)
            self.assertEqual(sal["estado"], "cancelando")
            self.assertEqual(senal.call_count, 1)
        with mock.patch.object(trabajos, "procesos", Procesos(None)):
            self.assertEqual(instalar_motor.estado(jid)["estado"], "cancelado")

    def test_cancelacion_rechazada_en_prueba_o_promocion(self):
        from gestor_modelos import instalar_motor, trabajos

        for fase in ("probando", "promoviendo"):
            jid, reloj = self._job(fase)
            with (
                mock.patch.object(trabajos, "procesos", reloj),
                mock.patch("os.killpg") as senal,
            ):
                sal = instalar_motor.cancelar(jid)
                self.assertEqual(sal["error"]["codigo"], "cancelacion_no_segura")
                senal.assert_not_called()
                self.assertEqual(trabajos.leer(jid)["estado"], "en_curso")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestDespacho(Aislado):
    def test_ordenes_b9_y_genericas(self):
        import io

        from gestor_modelos import app_api, instalar_motor

        marcador = {"version_contrato": 1, "estado": "preparado", "error": None}
        datos = {"version_contrato": 1, "motor": "sd-cpp", "confirmado": True}
        with (
            mock.patch.object(
                instalar_motor, "propuesta", return_value=marcador
            ) as prop,
            mock.patch.object(instalar_motor, "iniciar", return_value=marcador) as ini,
            mock.patch.object(instalar_motor, "estado", return_value=marcador) as est,
            mock.patch.object(instalar_motor, "cancelar", return_value=marcador) as can,
        ):
            self.assertEqual(
                app_api.despachar(["motor-instalar", "sd-cpp", "--json"]), marcador
            )
            prop.assert_called_once_with("sd-cpp", explicita=True)
            self.assertEqual(
                app_api.despachar(
                    ["motor-instalar", "confirmar", "--json-stdin"],
                    stdin=io.StringIO(json.dumps(datos)),
                ),
                marcador,
            )
            ini.assert_called_once_with(datos, pedido=True)
            for argv in (
                ["motor-instalar", "estado", "abc", "--json"],
                ["trabajo", "estado", "abc", "--json"],
            ):
                self.assertEqual(app_api.despachar(argv), marcador)
            for argv in (
                ["motor-instalar", "cancelar", "abc", "--json"],
                ["trabajo", "cancelar", "abc", "--json"],
            ):
                self.assertEqual(app_api.despachar(argv), marcador)
            self.assertEqual(est.call_count, 2)
            self.assertEqual(can.call_count, 2)
        self.assertEqual(
            app_api.despachar(["motor", "sd-cpp", "omlx"])["error"]["codigo"], "orden"
        )

    def test_ordenes_reservadas_no_se_despachan(self):
        from gestor_modelos import app_api

        for argv in (
            ["sincronizar"],
            ["contexto", "x", "1"],
            ["razonamiento", "x", "high"],
            ["imponer", "x", "on"],
            ["activar", "x"],
            ["modelos-sincronizar"],
        ):
            self.assertEqual(app_api.despachar(argv)["error"]["codigo"], "orden")



@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestRevalidacion(Aislado):
    def test_huella_ata_todos_los_datos_de_descarga(self):
        from gestor_modelos import instalar_motor

        prop = self.propuesta()
        atributos = ("version", "artefacto", "url_artefacto", "sha256_esperado",
                     "bytes_artefacto")
        for nombre in atributos:
            original = prop[nombre]
            prop[nombre] = "otro-valor-seguro" if nombre != "bytes_artefacto" else 99999
            self.assertNotEqual(instalar_motor.huella(prop), prop["confirmacion"]["huella"])
            prop[nombre] = original
        prop["destino"]["ruta"] = os.path.join(self.rutas_doble.RUNTIMES, "otro")
        self.assertNotEqual(instalar_motor.huella(prop), prop["confirmacion"]["huella"])

    def test_confirmacion_revalida_release_oficial(self):
        """Ni rehusando la huella: el backend vuelve a resolver la release antes de ejecutar."""
        from gestor_modelos import instalar_motor

        prop = self.propuesta()
        # La propuesta queda con datos coherentes; luego la release oficial cambia (sha/tam).
        prop.update({"sha256_esperado": "b" * 64, "bytes_artefacto": 2048})
        prop["confirmacion"]["huella"] = __import__(
            "gestor_modelos.instalar_motor", fromlist=["huella"]
        ).huella(prop)
        prop.update({"sha256_esperado": "b" * 64, "bytes_artefacto": 2048})
        prop["confirmacion"]["huella"] = instalar_motor.huella(prop)
        # El backend resuelve una release DISTINTA a la mostrada: debe fallar cerrado.
        cambiada = {**VERSION, "sha256": "c" * 64, "tam": 4096}
        datos = {**prop, "confirmacion": self.firmar(instalar_motor.huella(prop))}
        from gestor_modelos import instalar_motor as im

        sal = im.iniciar(datos, fuente=lambda ident: dict(cambiada),
                         catalogo=CATALOGO, rutas_mod=self.rutas_doble,
                         instalador=Instalador(), turno=Turno(),
                         procesos=Procesos(), pid=4242)
        self.assertEqual(sal["estado"], "error")
        self.assertEqual(sal["error"]["codigo"], "origen")
        self.assertIsNone(sal["job_id"])

    def test_confirmacion_rechaza_host_parecido_y_repo_distinto(self):
        from gestor_modelos import instalar_motor

        for url in (
            "https://github.com.ejemplo.invalid/leejet/stable-diffusion.cpp/releases/download/x/a.zip",
            "https://github.com/otro/repo/releases/download/x/a.zip",
        ):
            prop = self.propuesta()
            datos = {**prop, "origen_oficial": url, "url_artefacto": url,
                     "confirmacion": self.firmar(instalar_motor.huella(prop))}
            datos["confirmacion"] = self.firmar(instalar_motor.huella(datos))
            sal = instalar_motor.iniciar(datos, fuente=lambda i: dict(VERSION),
                                         catalogo=CATALOGO, rutas_mod=self.rutas_doble,
                                         instalador=Instalador(), turno=Turno(),
                                         procesos=Procesos(), pid=4242)
            self.assertEqual(sal["error"]["codigo"], "origen", url)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestVerboCli(unittest.TestCase):
    def setUp(self):
        exigir_aislado()

    def test_motor_instalar_llega_a_app_api_y_nunca_a_fijar_motor(self):
        import importlib.machinery
        import importlib.util
        from gestor_modelos import app_api

        cargador = importlib.machinery.SourceFileLoader(
            "control_prueba_b9", entorno.binario_repositorio("modelos-control")
        )
        spec = importlib.util.spec_from_loader(cargador.name, cargador)
        cli = importlib.util.module_from_spec(spec)
        cargador.exec_module(cli)
        marcador = {"version_contrato": 1, "estado": "preparado", "error": None}
        argv = ["modelos-control", "motor-instalar", "sd-cpp", "--json"]
        with (
            mock.patch.object(sys, "argv", argv),
            mock.patch.object(sys, "stdin", io.StringIO("{}")),
            mock.patch.object(app_api, "despachar", return_value=marcador) as desp,
            parches_motores.parchear(cli, "fijar_motor", side_effect=AssertionError("selector heredado")),
            mock.patch.object(sys, "stdout", io.StringIO()),
        ):
            self.assertEqual(cli.main(), 0)
        self.assertEqual(desp.call_args.args[0], argv[1:])

    def test_app_api_rechaza_la_forma_con_espacio(self):
        from gestor_modelos import app_api

        for argv in (
            ["motor", "instalar", "sd-cpp", "--json"],
            ["motor", "instalar", "confirmar", "--json-stdin"],
            ["motor", "instalar", "estado", "abc", "--json"],
            ["motor", "instalar", "cancelar", "abc", "--json"],
        ):
            self.assertEqual(app_api.despachar(argv)["error"]["codigo"], "orden", argv)



class MotoresDoble:
    """Doble de `motores`: restaura el enlace sin descargar ni tocar el registro real."""

    def __init__(self, actual="v-anterior", estado=None, falla=False):
        self.actual, self.estado, self.falla, self.llamadas = actual, estado, falla, []

    def version_instalada(self, ident):
        return self.actual

    def instalar(self, ident, probar, version=None, al_progreso=None, marcar_mala=False):
        self.llamadas.append((ident, dict(version or {})))
        if self.falla:
            raise RuntimeError("no se pudo restaurar")
        self.actual = version["version"] if version else None
        return {"version": self.actual, "ruta": "runtimes/actual", "detalle": "restaurado"}

    def carpeta(self, ident):
        return os.path.join(self.rutas.RUNTIMES, ident) if hasattr(self, "rutas") else "runtimes"


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestRollbackProductivo(Aislado):
    def datos(self, prop=None, **cambios):
        from gestor_modelos import instalar_motor

        prop = prop or self.propuesta()
        conf = self.firmar(instalar_motor.huella(prop))
        if "confirmacion" in cambios:
            conf.update(cambios.pop("confirmacion"))
        return {**prop, **cambios, "confirmacion": conf}

    def test_restaurador_por_defecto_devuelve_la_version_anterior(self):
        from gestor_modelos import instalar_motor, trabajos

        mot = MotoresDoble("v-anterior")
        estados = iter(["v-anterior", "v-nueva", "v-anterior"])
        sal = instalar_motor.iniciar(
            self.datos(), instalador=Instalador(fallo_prueba=True), turno=Turno(),
            procesos=Procesos(), pid=4242, version_actual=lambda: next(estados),
            motores_mod=mot, rutas_mod=self.rutas_doble,
            fuente=lambda ident: dict(VERSION), catalogo=CATALOGO,
        )
        self.assertEqual(sal["estado"], "fallido")
        self.assertEqual(sal["rollback"], {"disponible": True, "estado": "restaurado"})
        self.assertEqual(mot.actual, "v-anterior")
        self.assertEqual(trabajos.leer(sal["job_id"])["estado"], "fallido")

    def test_primera_instalacion_restaura_ausencia(self):
        from gestor_modelos import instalar_motor

        mot = MotoresDoble(None)
        estados = iter([None, "v-nueva", None])
        sal = instalar_motor.iniciar(
            self.datos(), instalador=Instalador(fallo_prueba=True), turno=Turno(),
            procesos=Procesos(), pid=4242, version_actual=lambda: next(estados),
            motores_mod=mot, rutas_mod=self.rutas_doble,
            fuente=lambda ident: dict(VERSION), catalogo=CATALOGO,
        )
        self.assertEqual(sal["rollback"]["estado"], "restaurado")
        self.assertIsNone(mot.actual)

    def test_sin_restauracion_efectiva_no_dice_disponible(self):
        from gestor_modelos import instalar_motor

        mot = MotoresDoble("v-anterior", falla=True)
        estados = iter(["v-anterior", "v-nueva", "v-nueva"])
        sal = instalar_motor.iniciar(
            self.datos(), instalador=Instalador(fallo_prueba=True), turno=Turno(),
            procesos=Procesos(), pid=4242, version_actual=lambda: next(estados),
            motores_mod=mot, rutas_mod=self.rutas_doble, revertir=lambda i, v: False,
            fuente=lambda ident: dict(VERSION), catalogo=CATALOGO,
        )
        self.assertEqual(sal["rollback"], {"disponible": False, "estado": "manual"})
        self.assertEqual(sal["error"]["codigo"], "rollback_requerido")

    def test_turno_de_prueba_real_por_defecto_usa_motores_prueba(self):
        from gestor_modelos import instalar_motor

        class Prueba:
            def probar(self, ident, binario, modelo=None):
                return "ok", "prueba real dentro del turno"

        clasificador = mock.patch(
            "motores_prueba.probar", side_effect=Prueba().probar, create=True
        )
        with clasificador as probar:
            sal = instalar_motor.iniciar(
                self.datos(), instalador=Instalador(), turno=None,
                procesos=Procesos(), pid=4242, version_actual=lambda: None,
                motores_mod=MotoresDoble(None), rutas_mod=self.rutas_doble,
                fuente=lambda ident: dict(VERSION), catalogo=CATALOGO,
            )
        self.assertEqual(sal["estado"], "completado")
        self.assertEqual(sal["prueba"]["detalle"], "prueba real dentro del turno")
        self.assertTrue(probar.called)



@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestRutas(Aislado):
    def test_rechaza_raiz_enlazada_a_nvme_y_destino_con_puntos(self):
        with tempfile.TemporaryDirectory(prefix="nvme-prueba-b9-", dir=rutas.NVME_PRUEBAS) as nvme_temporal:
            raiz = os.path.join(os.environ["GESTOR_PRUEBA"], "enlace-runtimes")
            os.symlink(nvme_temporal, raiz)
            enlazada = type("R", (), {"RUNTIMES": raiz, "NVME": nvme_temporal})()
            try:
                with parches_motores.parchear_motores('destino_instalable', return_value=True):
                    sal = self.propuesta(rutas_mod=enlazada)
                self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("error", "destino"))
            finally:
                os.unlink(raiz)

    def test_iniciar_exige_el_destino_canonico_del_registro(self):
        from gestor_modelos import instalar_motor

        datos = self.datos() if hasattr(self, "datos") else None
        if datos is None:
            prop = self.propuesta()
            conf = self.firmar(instalar_motor.huella(prop))
            datos = {**prop, "confirmacion": conf}
        datos = {**datos, "destino": {"ruta": os.path.join(
            os.path.realpath(self.rutas_doble.RUNTIMES), "..", "otro"), "staging_nvme": False}}
        datos["confirmacion"] = self.firmar(instalar_motor.huella(datos))
        sal = instalar_motor.iniciar(
            datos, fuente=lambda i: dict(VERSION), catalogo=CATALOGO,
            rutas_mod=self.rutas_doble, instalador=Instalador(), turno=Turno(),
            procesos=Procesos(), pid=4242,
        )
        self.assertEqual(sal["error"]["codigo"], "destino")
        self.assertIsNone(sal["job_id"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestVersionInicial(Aislado):
    def test_fallo_al_leer_version_deja_job_terminal(self):
        from gestor_modelos import instalar_motor, trabajos

        def romper():
            raise RuntimeError("no se pudo leer la versión previa")

        prop = self.propuesta()
        conf = self.firmar(instalar_motor.huella(prop))
        sal = instalar_motor.iniciar(
            {**prop, "confirmacion": conf}, fuente=lambda i: dict(VERSION),
            catalogo=CATALOGO, rutas_mod=self.rutas_doble,
            instalador=Instalador(), turno=Turno(), procesos=Procesos(), pid=4242,
            version_actual=romper,
        )
        self.assertEqual(sal["estado"], "fallido")
        self.assertEqual(sal["error"]["codigo"], "version")
        self.assertEqual(trabajos.leer(sal["job_id"])["estado"], "fallido")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCancelacionConMarca(Aislado):
    def _job(self, inicio=777):
        from gestor_modelos import trabajos

        reloj = Procesos(inicio)
        with mock.patch.object(trabajos, "procesos", reloj):
            t = trabajos.registrar("instalar_motor", {"motor": "sd-cpp", "fase": "descargando"},
                                   pid=4242, inicio=777)
            trabajos.iniciar(t["id"], pid=4242, inicio=777)
        return t["id"], reloj

    def test_solo_senala_el_pid_con_inicio_valido(self):
        import signal
        from gestor_modelos import instalar_motor, trabajos

        jid, reloj = self._job()
        with (
            mock.patch.object(trabajos, "procesos", reloj),
            mock.patch("os.getpgid", return_value=4242),
            mock.patch("os.killpg") as kill,
            mock.patch("os.kill") as proc,
        ):
            sal = instalar_motor.cancelar(jid)
            self.assertEqual(sal["estado"], "cancelando")
            self.assertEqual(kill.call_args.args, (4242, signal.SIGTERM))
            proc.assert_not_called()
        jid2, otro = self._job()
        with (
            mock.patch.object(trabajos, "procesos", Procesos(999)),
            mock.patch("os.killpg") as kill,
        ):
            sal = instalar_motor.cancelar(jid2)
            self.assertEqual(sal["error"]["codigo"], "cancelacion_no_segura")
            kill.assert_not_called()



@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCancelacionGrupo(Aislado):
    def _job(self):
        from gestor_modelos import trabajos

        reloj = Procesos(777)
        with mock.patch.object(trabajos, "procesos", reloj):
            t = trabajos.registrar(
                "instalar_motor",
                {"motor": "sd-cpp", "fase": "descargando", "etapa": "/tmp/etapa.incoming",
                 "artefactos": ["/tmp/parcial.bin"]},
                pid=4242, inicio=777,
            )
            trabajos.iniciar(t["id"], pid=4242, inicio=777)
        return t["id"], reloj

    def test_killpg_solo_si_el_pid_es_lider_de_grupo(self):
        import signal
        from gestor_modelos import instalar_motor, trabajos

        jid, reloj = self._job()
        with (
            mock.patch.object(trabajos, "procesos", reloj),
            mock.patch("os.getpgid", return_value=4242),
            mock.patch("os.killpg") as grupo,
            mock.patch("os.kill") as proceso,
        ):
            sal = instalar_motor.cancelar(jid)
            self.assertEqual(sal["estado"], "cancelando")
            grupo.assert_called_once_with(4242, signal.SIGTERM)
            proceso.assert_not_called()

    def test_sin_lideranza_senala_solo_el_pid_y_no_el_grupo(self):
        import signal
        from gestor_modelos import instalar_motor, trabajos

        jid, reloj = self._job()
        with (
            mock.patch.object(trabajos, "procesos", reloj),
            mock.patch("os.getpgid", return_value=9999),
            mock.patch("os.killpg") as grupo,
            mock.patch("os.kill") as proceso,
        ):
            sal = instalar_motor.cancelar(jid)
            self.assertEqual(sal["estado"], "cancelando")
            proceso.assert_called_once_with(4242, signal.SIGTERM)
            grupo.assert_not_called()

    def test_getpgid_invalido_no_senaliza_ni_grupo_ni_pid(self):
        from gestor_modelos import instalar_motor, trabajos

        jid, reloj = self._job()
        with (
            mock.patch.object(trabajos, "procesos", reloj),
            mock.patch("os.getpgid", side_effect=OSError("sin grupo")),
            mock.patch("os.killpg") as grupo,
            mock.patch("os.kill") as proceso,
        ):
            sal = instalar_motor.cancelar(jid)
            self.assertEqual(sal["estado"], "cancelando")
            proceso.assert_called_once()
            grupo.assert_not_called()


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestLimpiezaCooperativa(Aislado):
    def test_sigterm_limpia_etapa_artefactos_y_job(self):
        from gestor_modelos import instalar_motor, trabajos

        prop = self.propuesta()
        conf = self.firmar(instalar_motor.huella(prop))
        limpieza = []
        manejadores = {}

        class Senales:
            SIGTERM = signal.SIGTERM

            def getsignal(self, senal):
                return manejadores.get("actual") or manejadores.get("anterior")

            def signal(self, senal, manejador):
                manejadores["anterior"] = manejadores.get("actual")
                manejadores["actual"] = manejador

        senales = Senales()

        class InstaladorSenal:
            def __call__(self, ident, probar, version=None, al_progreso=None):
                # Imita el `finally` de motores.instalar: retira la etapa antes de propagar.
                try:
                    al_progreso("descargando sd-cpp")
                    manejador = senales.getsignal(senales.SIGTERM)
                    manejador(senales.SIGTERM, None)
                    # El hilo principal consume la bandera en el siguiente punto seguro.
                    al_progreso("verificando SHA-256")
                finally:
                    limpieza.append("etapa")
        sal = instalar_motor.iniciar(
            {**prop, "confirmacion": conf}, fuente=lambda i: dict(VERSION),
            catalogo=CATALOGO, rutas_mod=self.rutas_doble,
            instalador=InstaladorSenal(), turno=Turno(), procesos=Procesos(), pid=4242,
            version_actual=lambda: None, motores_mod=MotoresDoble(None), senales=senales,
        )
        self.assertEqual(sal["estado"], "cancelado")
        self.assertEqual(limpieza, ["etapa"])
        self.assertIsNone(manejadores["actual"])
        t = trabajos.leer(sal["job_id"])
        self.assertEqual(t["estado"], "cancelado")
        self.assertEqual(t["meta"]["fase"], "cancelado")



@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCarreraCancelacion(Aislado):
    def test_transicion_no_puede_intercalarse_entre_lectura_y_senal(self):
        from gestor_modelos import instalar_motor, trabajos

        class Reloj:
            def inicio(self, pid):
                return 777

        reloj = Reloj()
        with mock.patch.object(trabajos, "procesos", reloj):
            jid = trabajos.registrar(
                "instalar_motor", {"motor": "sd-cpp", "fase": "descargando"},
                pid=4242, inicio=777,
            )["id"]
            trabajos.iniciar(jid, pid=4242, inicio=777)

        def intercalar(pid):
            t = trabajos.leer(jid)
            meta = dict(t.get("meta") or {})
            meta["fase"] = "probando"
            trabajos.actualizar(jid, meta=meta)
            return pid

        with (
            mock.patch.object(trabajos, "procesos", reloj),
            mock.patch("os.getpgid", side_effect=intercalar),
            mock.patch("os.killpg") as grupo,
            mock.patch("os.kill") as proc,
        ):
            sal = instalar_motor.cancelar(jid)
        self.assertEqual(sal["error"]["codigo"], "cancelacion_no_segura")
        grupo.assert_not_called()
        proc.assert_not_called()
        self.assertEqual(trabajos.leer(jid)["estado"], "en_curso")

    def test_senal_en_fase_protegida_queda_pendiente_y_se_aplica_al_salir(self):
        from gestor_modelos import instalar_motor, trabajos

        prop = self.propuesta()
        conf = self.firmar(instalar_motor.huella(prop))
        manejadores, estado = {}, {}
        self.addCleanup(signal.signal, signal.SIGTERM, signal.getsignal(signal.SIGTERM))

        class Senales:
            SIGTERM = signal.SIGTERM

            def getsignal(self, _):
                return manejadores.get("actual")

            def signal(self, _, manejador):
                manejadores["actual"] = manejador

        class InstaladorProtegido:
            def __call__(self, ident, probar, version=None, al_progreso=None):
                jid = estado["jid"]
                al_progreso("probando en turno separado")
                with instalar_motor._cerrojo_job(jid, trabajos):
                    t = trabajos.leer(jid)
                    meta = dict(t.get("meta") or {})
                    meta["fase"] = "probando"
                    trabajos.actualizar(jid, meta=meta)
                handler = manejadores.get("actual")
                if handler is None:
                    raise AssertionError("sin manejador SIGTERM instalado")
                resultado = handler(signal.SIGTERM, None)
                if resultado is not None:
                    raise AssertionError("en fase protegida no debe lanzar Cancelada")
                estado_local = instalar_motor._estado_de(jid)
                if estado_local is None or not estado_local.pendiente:
                    raise AssertionError("la petición no quedó pendiente en memoria")
                probar("/runtimes/sd-cpp/sd-server")
                return {"version": version["version"], "detalle": "ok"}

        class RegistroConId(trabajos.__class__):
            pass

        original_registrar = trabajos.registrar

        def registrar_con_id(tipo, meta=None, **kw):
            t = original_registrar(tipo, meta, **kw)
            estado["jid"] = t["id"]
            return t

        with mock.patch.object(trabajos, "registrar", side_effect=registrar_con_id):
            sal = instalar_motor.iniciar(
                {**prop, "confirmacion": conf}, fuente=lambda i: dict(VERSION),
                catalogo=CATALOGO, rutas_mod=self.rutas_doble,
                instalador=InstaladorProtegido(), turno=Turno(), procesos=Procesos(),
                pid=4242, version_actual=lambda: None, motores_mod=MotoresDoble(None),
                senales=Senales(),
            )
        self.assertEqual(sal["estado"], "cancelado", sal["error"])
        self.assertEqual(trabajos.leer(sal["job_id"])["estado"], "cancelado")
        self.assertIsNone(instalar_motor._estado_de(sal["job_id"]))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestManejadorSinBloqueo(Aislado):
    def test_manejador_no_toma_cerrojo_ni_hace_es(self):
        from gestor_modelos import instalar_motor, trabajos

        prop = self.propuesta()
        conf = self.firmar(instalar_motor.huella(prop))
        manejadores = {}

        class Senales:
            SIGTERM = signal.SIGTERM

            def getsignal(self, _):
                return manejadores.get("actual")

            def signal(self, _, manejador):
                manejadores["actual"] = manejador

        class InstaladorSenal:
            def __call__(self, ident, probar, version=None, al_progreso=None):
                jid = estados["jid"]
                with instalar_motor._cerrojo_job(jid, trabajos):
                    t = trabajos.leer(jid)
                    meta = dict(t.get("meta") or {})
                    meta["fase"] = "probando"
                    trabajos.actualizar(jid, meta=meta)
                    instalar_motor._estado_de(jid).fase = "probando"
                    # El manejador NO debe intentar este cerrojo ni abrir ficheros.
                    with (
                        mock.patch.object(instalar_motor, "_cerrojo_job",
                                          side_effect=AssertionError("cerrojo en manejador")),
                        mock.patch("builtins.open",
                                   side_effect=AssertionError("E/S en manejador")),
                    ):
                        manejadores["actual"](signal.SIGTERM, None)
                probar("/runtimes/sd-cpp/sd-server")
                return {"version": version["version"], "detalle": "ok"}

        estados = {}
        original = trabajos.registrar

        def registrar(tipo, meta=None, **kw):
            t = original(tipo, meta, **kw)
            estados["jid"] = t["id"]
            return t

        with mock.patch.object(trabajos, "registrar", side_effect=registrar):
            sal = instalar_motor.iniciar(
                {**prop, "confirmacion": conf}, fuente=lambda i: dict(VERSION),
                catalogo=CATALOGO, rutas_mod=self.rutas_doble,
                instalador=InstaladorSenal(), turno=Turno(), procesos=Procesos(),
                pid=4242, version_actual=lambda: None, motores_mod=MotoresDoble(None),
                senales=Senales(),
            )
        self.assertEqual(sal["estado"], "cancelado")
        self.assertIsNone(instalar_motor._estado_de(sal["job_id"]))



@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestSenalRealBajoCerrojo(unittest.TestCase):
    """SIGTERM real al subproceso con `.b9-<job>.lock` y etapa `.incoming` real (sin descarga)."""

    def setUp(self):
        exigir_aislado()

    def test_sigterm_real_limpia_etapa_real(self):
        import textwrap

        script = textwrap.dedent(
            """
            import datetime, os, shutil, signal, sys, tempfile
            from unittest import mock
            sys.path.insert(0, '__LIB_PRUEBA__')
            from gestor_modelos import firmas, firmas_nucleo, firmas_ranuras, instalar_motor as im, trabajos, rutas
            from gestor_modelos.pruebas import _firma_clave
            # La raíz de ranuras queda dentro del sandbox de la prueba (nunca el disco real) y se crea.
            firmas_ranuras.RAIZ_RANURAS = os.environ.get(
                'FIRMAS_RAIZ_RANURAS',
                os.path.join(os.environ['GESTOR_PRUEBA'], 'ranuras'))
            os.makedirs(firmas_ranuras.RAIZ_RANURAS, exist_ok=True)
            fecha_prueba = os.environ.get('FIRMAS_PRUEBA_FECHA')
            if fecha_prueba:
                fecha = datetime.datetime.fromisoformat(fecha_prueba.replace('Z', '+00:00'))
                firmas_nucleo._ahora = lambda: fecha

            RAIZ = os.path.join(os.environ['GESTOR_PRUEBA'], 'runtimes')
            CAT = {'sd-cpp': {'gestion': 'registro', 'origen': {
                'tipo': 'github-release', 'repo': 'leejet/stable-diffusion.cpp'}}}
            VER = {'version': 'v1', 'asset': 'a.zip', 'tam': 1, 'sha256': 'a' * 64,
                   'url': 'https://github.com/leejet/stable-diffusion.cpp/releases/download/v1/a.zip'}
            RR = type('R', (), {'RUNTIMES': RAIZ, 'NVME': rutas.NVME})()

            class Reloj:
                def inicio(self, pid): return 777
            class Turno:
                def __call__(self, ident, binario): return 'ok', 'real'
            class Mot:
                actual = None
                def version_instalada(self, ident): return self.actual
                def instalar(self, i, p, version=None, al_progreso=None, marcar_mala=False):
                    self.actual = version['version']; return {'version': self.actual}
                def carpeta(self, ident): return os.path.join(RAIZ, ident)
            estados = {}
            original = trabajos.registrar
            def registrar(tipo, meta=None, **kw):
                t = original(tipo, meta, **kw); estados['jid'] = t['id']; return t

            class InstaladorReal:
                def __call__(self, ident, probar, version=None, al_progreso=None):
                    jid = estados['jid']
                    etapa = os.path.join(RAIZ, ident, version['version'] + '.incoming')
                    os.makedirs(etapa)
                    with open(os.path.join(etapa, version['asset']), 'wb') as f:
                        f.write(b'artefacto-falso-local')
                    try:
                        with im._cerrojo_job(jid, trabajos):
                            estados['etapa'] = etapa
                            signal.alarm(5)
                            os.kill(os.getpid(), signal.SIGTERM)
                            al_progreso('descargando sd-cpp')
                        return {'version': version['version'], 'detalle': 'ok'}
                    except BaseException:
                        # Igual que el `finally` de motores.instalar: retira SOLO su etapa.
                        shutil.rmtree(etapa, ignore_errors=True)
                        raise

            prop = im.propuesta('sd-cpp', catalogo=CAT, fuente=lambda i: dict(VER), rutas_mod=RR)
            firma_dir = tempfile.mkdtemp(prefix='firma-senal-', dir=os.environ['GESTOR_PRUEBA'])
            clave = _firma_clave.Clave(firma_dir)
            _firma_clave.registrar(firmas, clave)
            conf = _firma_clave.confirmacion(firmas, clave, 'motor.instalar', im.huella(prop))
            with mock.patch.object(trabajos, 'registrar', side_effect=registrar):
                with mock.patch.object(trabajos, 'procesos', Reloj()):
                    r = im.iniciar({**prop, 'confirmacion': conf}, fuente=lambda i: dict(VER),
                        catalogo=CAT, rutas_mod=RR, instalador=InstaladorReal(),
                        turno=Turno(), procesos=Reloj(), pid=4242,
                        version_actual=lambda: None, motores_mod=Mot())
            signal.alarm(0)
            assert not os.path.exists(estados['etapa']), 'queda la etapa .incoming'
            assert r['estado'] == 'cancelado', r['error']
            assert im._estado_de(r['job_id']) is None
            _firma_clave.limpiar_estado(firmas, rutas)
            shutil.rmtree(firma_dir, ignore_errors=True)
            print('OK-ETAPA-LIMPIA')
            """
        )
        script = script.replace("__LIB_PRUEBA__", LIB)
        entorno = {**os.environ, "GESTOR_PRUEBA": os.environ["GESTOR_PRUEBA"],
                   "PYTHONDONTWRITEBYTECODE": "1"}
        r = subprocess.run([sys.executable, "-c", script], capture_output=True,
                           text=True, env=entorno, timeout=12)
        self.assertEqual(r.returncode, 0, r.stderr[-2000:])
        self.assertIn("OK-ETAPA-LIMPIA", r.stdout)

if __name__ == "__main__":
    unittest.main()
