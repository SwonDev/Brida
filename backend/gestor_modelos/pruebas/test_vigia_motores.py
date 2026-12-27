"""Núcleo del vigía de versiones de motores, sin red.

La consulta (releases de ejemplo, ETag, límite, orígenes sin versiones), la pasada integrada en `automatico()`, el
banco de paridad dentro del instalador real y el programador del vigilante. Todo en un subproceso con GESTOR_PRUEBA y
un HOME propio: ni red, ni `gh`, ni Llavero, ni el estado real.
"""

from __future__ import annotations

import getpass
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import _origen  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

HORA = 3600


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        self.assertTrue(rutas.PRUEBA)
        base = tempfile.mkdtemp(prefix="gestor-vigia-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, base, ignore_errors=True)
        casa, nvme = os.path.join(base, "home"), os.path.join(base, "nvme")
        os.makedirs(casa)
        os.makedirs(nvme)
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_vigia_motores"],
            cwd=LIB, capture_output=True, text=True, timeout=300,
            env={**os.environ, "HOME": casa, "GESTOR_PRUEBA": base, "GESTOR_PRUEBA_RAIZ": nvme,
                 "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"},
        )
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-6000:])
        corridas = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        self.assertTrue(corridas and int(corridas.group(1)) > 20, r.stderr[-2000:])
        print(f"INTERNO: {corridas.group(0)}")


def release(etiqueta, **extra):
    return {"tag_name": etiqueta, "draft": False, "prerelease": False, "published_at": "2026-12-08T06:04:00Z",
            "body": "## Novedades\n\n* Decodifica **ma\u0301s ra\u0301pido** \U0001F680\uFE0F", **extra}


def respuesta(*releases, etag='W/"uno"'):
    cuerpo = io.BytesIO(json.dumps(list(releases)).encode())
    cuerpo.headers = {"ETag": etag}
    return cuerpo


def error_http(codigo):
    return urllib.error.HTTPError("https://api.github.com/", codigo, "prueba", {}, io.BytesIO())


class Red:
    """Doble de `urlopen`: respuestas en cola y registro de lo pedido. Sin respuesta preparada, la prueba rompe."""

    def __init__(self):
        self.respuestas, self.pedidas = [], []

    def __call__(self, peticion, timeout=None):
        self.pedidas.append(peticion)
        if not self.respuestas:
            raise AssertionError(f"consulta no prevista: {peticion.full_url}")
        r = self.respuestas.pop(0)
        if isinstance(r, Exception):
            raise r
        return r


@unittest.skipUnless(INTERNO, "solo dentro del subproceso aislado")
class Base(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import actualizaciones_elemento, firmas, motores

        self.motores, self.ae = motores, actualizaciones_elemento
        self.assertNotEqual(os.path.realpath(os.path.expanduser("~")), os.path.realpath(rutas.H_CANONICO))
        self.assertTrue(os.path.realpath(rutas.NVME).startswith(os.path.realpath(rutas.PRUEBA) + os.sep), rutas.NVME)
        self.raiz = tempfile.mkdtemp(prefix="motor-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, self.raiz, ignore_errors=True)
        base = os.path.realpath(rutas.NVME_PRUEBAS)
        for ruta in (self.ae._ruta_registro(), self.ae._ruta_progreso(), motores.MALOS, motores.INSTALADOS,
                     motores.MARCADOR_VETOS, rutas.estado("versiones.json"), rutas.estado("estado.json")):
            self.assertTrue(os.path.realpath(ruta).startswith(base + os.sep),
                            f"{ruta} debe estar dentro de {rutas.NVME_PRUEBAS}")
            if os.path.exists(ruta):
                os.unlink(ruta)
        self.assertTrue(os.path.realpath(rutas.RUNTIMES).startswith(base + os.sep),
                        f"{rutas.RUNTIMES} debe estar dentro de {rutas.NVME_PRUEBAS}")
        shutil.rmtree(rutas.RUNTIMES, ignore_errors=True)
        self.registro = {}
        self.red = Red()
        self.parchear(motores, "registro", lambda: self.registro)
        self.parchear(self.ae, "_autorizada", lambda *_a: (True, None))
        self.parchear(urllib.request, "urlopen", self.red)
        self.get_json = motores._get_json
        # Ninguna vía con credenciales: si el vigía las tocara, la prueba rompe.
        self.parchear(motores, "_get_json", mock.Mock(side_effect=AssertionError("_get_json no se puede usar")))
        from gestor_modelos import cliente_github
        self.cliente_github = cliente_github
        # La sesión de gh no participa en la prueba: va la anónima del cliente.
        self.parchear(cliente_github, "_gh", lambda: None)
        # El audit de mantenimiento exige que el actualizador declarado exista; en el aislamiento se dobla su ruta.
        self.actualizador = os.path.join(self.raiz, "actualizador-doble")
        Path(self.actualizador).write_text("#!/bin/sh\nexit 0\n")
        os.chmod(self.actualizador, 0o755)
        self.parchear(motores, "_bin_actualizador", lambda nombre: self.actualizador)

    def parchear(self, objeto, nombre, valor):
        parche = parches_motores.parchear(objeto, nombre, valor)
        parche.start()
        self.addCleanup(parche.stop)

    def externo(self, ident="nano", instalada="v0.3.4-b5f30899", mantenimiento=None, versionado=None, **origen):
        raiz = os.path.join(self.raiz, ident)
        if mantenimiento is None:
            # Declaración válida de main: estado, fuente, versión, verificación, vuelta atrás probada y responsable.
            mantenimiento = {
                "estado": "verificado",
                "fuente": {"tipo": "github_release", "ref": f"ejemplo/{ident}"},
                "version": "ultima_estable",
                "verificacion": {"tipo": "digest_asset_publicado"},
                "rollback": {"mecanismo": "enlace anterior conservado", "probado": True},
                "responsable": "el propio actualizador del motor",
            }
        entrada = {
            "nombre": ident, "tipo": "chat", "gestion": "actualizador", "raiz": raiz, "version_raiz": True,
            "binario": f"{raiz}/actual/nano", "actualizador": "nano-actualizador",
            "mantenimiento": mantenimiento,
            "origen": {"tipo": "github-release", "repo": f"ejemplo/{ident}", **origen},
        }
        if versionado is not None:
            entrada["versionado"] = versionado
        self.registro[ident] = entrada
        self.activar(ident, instalada)

    def activar(self, ident, nombre):
        raiz = self.registro[ident]["raiz"]
        os.makedirs(f"{raiz}/versiones/{nombre}", exist_ok=True)
        binario = Path(f"{raiz}/versiones/{nombre}/nano")
        binario.write_text(nombre)
        binario.chmod(0o755)
        _origen.escribir(f"{raiz}/versiones/{nombre}")
        if os.path.islink(f"{raiz}/actual"):
            os.unlink(f"{raiz}/actual")
        os.symlink(f"versiones/{nombre}", f"{raiz}/actual")

    def comprobar(self, ahora):
        r = self.ae.comprobar({"categoria": "motor"}, ahora=ahora)
        self.problemas = r["problemas"]
        return {e["id"].split(":")[1]: e for e in r["elementos"]}


class Versiones(Base):
    def test_compara_por_numeros_con_ruta_commit_y_compilacion(self):
        posterior = self.motores.es_posterior
        self.assertTrue(posterior("v0.3.75", "versiones/v0.3.4-b5f30899"))
        self.assertTrue(posterior("v0.3.10", "0.3.9"))
        self.assertTrue(posterior("b7100", "b999"))
        self.assertFalse(posterior("v0.3.4", "versiones/v0.3.4-b5f30899"))
        self.assertIsNone(posterior("prism-b12178-03ec600", "0.3.4"))
        self.assertIsNone(posterior("b7100", "1.0.0"))

    def test_la_contencion_de_runtimes_salta_antes_de_borrar(self):
        # La guarda de contención de Base.setUp debe fallar antes de cualquier rmtree si
        # RUNTIMES apunta a un directorio fuera del aislamiento de pruebas.
        fuera = tempfile.mkdtemp(dir=rutas.BRIDA_TMP)
        self.addCleanup(shutil.rmtree, fuera, ignore_errors=True)
        with mock.patch.object(rutas, "RUNTIMES", fuera):
            with self.assertRaises(AssertionError):
                Base.setUp(self)


class Consulta(Base):
    def test_el_caso_de_origen_se_ve_como_actualizacion(self):
        self.externo()
        self.red.respuestas = [respuesta(
            release("v0.4.0", prerelease=True), release("v0.9.0", draft=True), release("nightly"),
            release("v1.0.0-rc1"), release("v0.3.9"), release("v0.3.75"))]
        e = self.comprobar(1e9)["nano"]
        self.assertEqual((e["estado"], e["disponible"], e["publicado"]), ("actualizacion", "v0.3.75", "2026-12-08"))
        self.assertEqual(e["detalle"], "Decodifica más rápido")
        pedida = self.red.pedidas[0]
        self.assertEqual(pedida.full_url, "https://api.github.com/repos/ejemplo/nano/releases?per_page=10")
        self.assertEqual(pedida.get_header("User-agent"), self.cliente_github.UA_API)
        self.assertIsNone(pedida.get_header("Authorization"))

    def test_las_compilaciones_marcadas_como_prerelease_cuentan(self):
        self.externo(instalada="b11157", tipo="github-release", versionado="compilaciones")
        self.red.respuestas = [respuesta(
            release("b11300", draft=True), release("b11200", prerelease=True), release("b11157", prerelease=True),
            release("v0.3.0"))]
        e = self.comprobar(1e9)["nano"]
        self.assertEqual((e["estado"], e["disponible"]), ("actualizacion", "b11200"))

    def test_un_motor_sin_la_declaracion_no_admite_una_prerelease_b(self):
        self.externo(instalada="v0.3.4", tipo="github-release")  # sin versionado
        self.red.respuestas = [respuesta(release("b11200", prerelease=True), release("v0.3.5"))]
        e = self.comprobar(1e9)["nano"]
        # la compilación pre-release no se ofrece: el motor no declara en el registro que versiona por compilaciones
        self.assertEqual(e["disponible"], "v0.3.5")

    def test_el_esquema_rechaza_un_versionado_desconocido(self):
        self.externo(versionado="desconocido")
        with self.assertRaises(self.motores.SinMotor):
            self.motores.esquema("nano", self.registro)

    def test_una_version_mala_no_se_ofrece(self):
        self.externo()
        self.motores._anotar_malo("nano", "v0.3.75", "no arrancó")
        self.red.respuestas = [respuesta(release("v0.3.75"), release("v0.3.9"))]
        self.assertEqual(self.comprobar(1e9)["nano"]["disponible"], "v0.3.9")

    def test_la_version_mala_se_anota_una_sola_vez_en_cualquier_forma(self):
        self.externo()
        # v1.2.3, 1.2.3 y V1.2.3 son la misma versión: una sola entrada canónica, sin duplicar.
        self.motores._anotar_malo("nano", "v1.2.3", "causa a")
        self.motores._anotar_malo("nano", "1.2.3", "causa b")
        self.motores._anotar_malo("nano", "V1.2.3", "causa c")
        self.assertEqual(self.motores.malas("nano"), {"1.2.3": "causa a"})
        # Al comprobar, la versión mala se reconoce con o sin «v» y no se ofrece.
        self.red.respuestas = [respuesta(release("v1.2.3"), release("1.2.3"), release("v1.2.4"))]
        self.assertEqual(self.comprobar(1e9)["nano"]["disponible"], "v1.2.4")

    def test_una_reprueba_fallida_renueva_el_veto_y_no_se_repite_cada_hora(self):
        self.externo()
        for ident, causa in (("nano", "version"), ("charla", "persona")):
            with self.subTest(causa=causa), parches_motores.parchear(self.motores, "huella_backend", return_value="viejo"):
                self.motores._anotar_malo(ident, "v1.2.3", "causa a", causa=causa)
                self.assertEqual(self.motores.vetos_vencidos(ident), [])
                self.motores.huella_backend.return_value = "nuevo"
                self.assertEqual(len(self.motores.vetos_vencidos(ident)), 1)
                self.motores._anotar_malo(ident, "1.2.3", "volvió a fallar")
                self.assertEqual(self.motores.vetos_vencidos(ident), [])
                self.assertEqual(self.motores.malas(ident), {"1.2.3": "causa a"})

    def test_la_version_vetada_con_sufijo_de_commit_no_tapa_la_valida(self):
        self.externo()
        self.motores._anotar_malo("nano", "v0.3.76", "no arrancó")
        self.red.respuestas = [respuesta(release("v0.3.76-b5f30899"), release("v0.3.75"))]
        self.assertEqual(self.comprobar(1e9)["nano"]["disponible"], "v0.3.75")

    def test_el_veto_de_la_persona_manda_sobre_la_causa_anterior(self):
        self.externo()
        self.motores._anotar_malo("nano", "1.2.3", "causa inicial")  # humo (causa version)
        self.motores._anotar_malo("nano", "v1.2.3", "retirada por la persona", causa="persona")
        # el veto de la persona manda; se guarda su causa más reciente, sin duplicar la entrada.
        self.assertEqual(self.motores.malas("nano"), {"1.2.3": "retirada por la persona"})
        self.assertEqual(len(json.loads(Path(self.motores.MALOS).read_text())["nano"]), 1)

    def test_el_veto_de_la_persona_no_se_sobrescribe_con_un_motivo_posterior(self):
        self.externo()
        self.motores._anotar_malo("nano", "1.2.3", "retirada por la persona", causa="persona")
        self.motores._anotar_malo("nano", "1.2.3", "causa posterior")  # version, no persona
        # La persona manda: se conserva su causa.
        self.assertEqual(self.motores.malas("nano"), {"1.2.3": "retirada por la persona"})

    def test_el_veto_de_la_persona_sobre_un_veto_antiguo_no_falla(self):
        self.externo()
        Path(self.motores.MALOS).parent.mkdir(parents=True, exist_ok=True)
        Path(self.motores.MALOS).write_text(json.dumps({"nano": ["1.2.3"]}))
        self.motores._anotar_malo("nano", "v1.2.3", "retirada por la persona", causa="persona")
        self.assertEqual(self.motores.malas("nano"), {"1.2.3": "retirada por la persona"})

    def test_vigencia_de_seis_horas_y_etag(self):
        self.externo()
        self.red.respuestas = [respuesta(release("v0.3.75")), error_http(304)]
        self.comprobar(1e9)
        self.comprobar(1e9 + 5 * HORA)
        self.assertEqual(len(self.red.pedidas), 1)
        e = self.comprobar(1e9 + 6 * HORA)["nano"]
        self.assertEqual(self.red.pedidas[1].get_header("If-none-match"), 'W/"uno"')
        self.assertEqual((e["estado"], e["disponible"]), ("actualizacion", "v0.3.75"))

    def test_el_limite_anonimo_detiene_todas_las_consultas_una_hora(self):
        self.externo("aaa")
        self.externo("bbb")
        self.red.respuestas = [error_http(403)]
        ahora = time.time()
        self.assertEqual(self.comprobar(ahora)["aaa"]["estado"], "sin_datos")
        self.comprobar(ahora + 60)
        self.assertEqual(len(self.red.pedidas), 1)
        self.red.respuestas = [respuesta(release("v0.3.75")), respuesta(release("v0.3.75"))]
        self.assertEqual(self.comprobar(ahora + 2 * HORA)["bbb"]["estado"], "actualizacion")

    def test_sin_red_conserva_lo_sabido_y_reintenta_pronto(self):
        self.externo()
        self.red.respuestas = [respuesta(release("v0.3.75")), urllib.error.URLError("sin red")]
        self.comprobar(1e9)
        e = self.comprobar(1e9 + 6 * HORA)["nano"]
        self.assertEqual((e["estado"], e["disponible"]), ("actualizacion", "v0.3.75"))
        self.assertEqual(self.problemas[0]["elemento"], "motor:nano")
        self.red.respuestas = [error_http(304)]
        self.comprobar(1e9 + 6 * HORA + 901)
        self.assertEqual(len(self.red.pedidas), 3)

    def test_si_lo_actualiza_su_actualizador_queda_al_dia_sin_consultar(self):
        self.externo()
        self.red.respuestas = [respuesta(release("v0.3.75"))]
        self.comprobar(1e9)
        self.activar("nano", "v0.3.75-0123abcd")
        self.assertEqual(self.comprobar(1e9 + HORA)["nano"]["estado"], "al_dia")

    def test_origenes_sin_versiones_publicadas_no_gastan_consultas(self):
        self.externo("commit", tipo="github-commit")
        self.externo("feed", tipo="feed-firmado")
        self.comprobar(1e9)
        self.assertEqual(self.red.pedidas, [])

    def test_un_origen_por_etiqueta_no_se_consulta_externamente(self):
        # github-tag queda fuera de ORIGENES_VIGILADOS: un motor con origen por
        # etiqueta no tiene releases que filtrar y no se consulta externamente.
        self.externo("etiqueta", tipo="github-tag")
        self.comprobar(1e9)
        self.assertEqual(self.red.pedidas, [])

    def test_sin_releases_y_etiqueta_no_comparable(self):
        self.externo("vacio")
        self.externo("raro", instalada="prism-b1-03ec600")
        self.red.respuestas = [respuesta(release("v2.0.0")), respuesta()]
        e = self.comprobar(1e9)
        self.assertEqual((e["raro"]["estado"], e["vacio"]["estado"]), ("desconocido", "sin_origen"))

    def test_pypi_usa_la_resolucion_de_motores_sin_identificar_el_proyecto(self):
        self.externo(instalada="1.0.0", tipo="pypi", paquete="nano")
        rueda = {"packagetype": "bdist_wheel", "filename": "nano-2.0.0-py3-none-any.whl", "size": 1,
                 "digests": {"sha256": "a" * 64}, "url": "https://files.pythonhosted.org/packages/x/nano.whl"}
        cuerpo = io.BytesIO(json.dumps({"info": {"version": "2.0.0"}, "releases": {"2.0.0": [rueda]}}).encode())
        cuerpo.headers = {}
        self.red.respuestas = [cuerpo]
        self.parchear(self.motores, "_get_json", self.get_json)
        e = self.comprobar(1e9)["nano"]
        self.assertEqual(e["disponible"], "2.0.0", (e, self.problemas, [p.full_url for p in self.red.pedidas]))
        self.assertEqual(self.red.pedidas[0].full_url, "https://pypi.org/pypi/nano/json")
        pedida = self.red.pedidas[0]
        ua = pedida.get_header("User-agent")
        self.assertTrue(ua, "la consulta a PyPI manda un User-Agent")
        for identificador in ("Brida", "SwonDev", "@", getpass.getuser()):
            self.assertNotIn(identificador, ua, f"el User-Agent no identifica el proyecto ni al usuario: {ua!r}")
        self.assertIsNone(pedida.get_header("Authorization"))

    def test_fijado_solo_avisa(self):
        self.externo()
        self.ae.canal({"elemento": "motor:nano", "canal": "fijado", "fijada": "v0.3.4"})
        self.red.respuestas = [respuesta(release("v0.3.75"))]
        e = self.comprobar(1e9)["nano"]
        self.assertEqual((e["estado"], e["disponible"]), ("fijado", None))
        self.assertIn("v0.3.75 publicada y solo se avisa", e["detalle"])

    def test_no_pisa_un_canal_cambiado_mientras_consultaba(self):
        self.externo()

        def consultar(*_):
            self.ae.canal({"elemento": "motor:nano", "canal": "fijado", "fijada": "v0.3.4"})
            return {"publicada": "v0.3.75"}

        self.ae.comprobar({"categoria": "motor"}, colaboradores={"fuente_externa": consultar})
        self.assertEqual(self.ae._leer()["canales"]["motor:nano"]["canal"], "fijado")

    def test_un_externo_nunca_se_aplica_solo(self):
        self.externo()
        self.red.respuestas = [respuesta(release("v0.3.75"))]
        instalar = mock.Mock()
        r = self.ae.automatico(ocioso=True, categoria="motor", colaboradores={"instalar_motor": instalar})
        self.assertEqual([p["elemento"] for p in r["pendientes"]], ["motor:nano"])
        self.assertIn("solo aviso", r["pendientes"][0]["motivo"])
        instalar.assert_not_called()

    def test_un_externo_con_declaracion_no_valida_queda_pendiente_con_su_motivo(self):
        self.externo(mantenimiento={"estado": "verificado"})  # declaración incompleta: faltan campos
        self.red.respuestas = [respuesta(release("v0.3.75"))]
        instalar = mock.Mock()
        r = self.ae.automatico(ocioso=True, categoria="motor", colaboradores={"instalar_motor": instalar})
        self.assertEqual([p["elemento"] for p in r["pendientes"]], ["motor:nano"])
        self.assertIn("debe declarar", r["pendientes"][0]["motivo"])
        self.assertNotIn("solo aviso", r["pendientes"][0]["motivo"])
        instalar.assert_not_called()


class Registro(Base):
    """Un motor de chat del registro: instalador real de `motores`, con la descarga y el banco simulados."""

    def setUp(self):
        super().setUp()
        import motores_prueba
        from gestor_modelos import comparativa_motores, generar, humo_motores, paridad_motores

        self.paridad, self.generar = paridad_motores, generar
        self.registro["charla"] = {
            "nombre": "Charla", "tipo": "chat", "gestion": "registro", "binario": "bin/charla",
            "origen": {"tipo": "github-release", "repo": "ejemplo/charla", "asset": r"charla-.*\.zip"},
        }
        self.carpeta = self.motores.carpeta("charla")
        os.makedirs(f"{self.carpeta}/v1.0.0/bin")
        activo = Path(f"{self.carpeta}/v1.0.0/bin/charla")
        activo.write_text("v1.0.0")
        activo.chmod(0o755)
        os.symlink("v1.0.0", f"{self.carpeta}/actual")
        Path(self.motores.INSTALADOS).write_text(json.dumps({"charla": {"version": "v1.0.0", "versiones": ["v1.0.0"]}}))
        rels = [release(v, assets=[{"name": f"charla-{v}.zip", "browser_download_url": "https://ejemplo/x",
                                    "size": 1, "digest": "sha256:" + "a" * 64}]) for v in ("v1.1.0", "v1.0.0")]
        self.parchear(self.motores, "_get_json", lambda url: rels)
        self.vistos = []
        self.parchear(self.motores, "_descargar", self.descargar)
        self.parchear(self.motores, "_extraer_paquete", self.extraer)
        self.parchear(self.motores, "_ayuda", lambda *a: None)
        self.parchear(humo_motores, "probar", lambda ident, binario: ("ok", "humo"))
        self.parchear(humo_motores, "_hay_sitio", lambda: (True, ""))
        self.parchear(motores_prueba, "modelos_con_motor", lambda motor: [("modelo", {"motores": {}})])
        self.parchear(motores_prueba, "TURNO", os.path.join(self.raiz, "turno.lock"))
        self.parchear(motores_prueba, "CERROJO_CARGA", os.path.join(self.raiz, "carga.lock"))
        self.cifras = {"nueva": 90.0, "activa": 88.0}
        self.parchear(comparativa_motores, "medir_motor", self.medir_motor)

    def estado(self):
        return next(e for e in self.ae.elementos(categoria="motor")["elementos"] if e["id"] == "motor:charla")

    def descargar(self, url, destino, sha256, tam):
        self.vistos.append(self.estado()["estado"])
        Path(destino).write_text("paquete")

    def extraer(self, paquete, destino):
        os.makedirs(f"{destino}/bin")
        Path(f"{destino}/bin/charla").write_text("v1.1.0")
        os.chmod(f"{destino}/bin/charla", 0o755)

    def medir_motor(self, modelo, spec, motor, **_):
        self.vistos.append(self.estado()["estado"])
        cifra = self.cifras["nueva" if ".incoming" in spec["motores"][motor]["binario"] else "activa"]
        celda = {"ok": True, "decode_tok_s": cifra, "ttft_s": 0.3, "texto": "hola"}
        return {"estado": "medido", "celdas": {"decode@4096": celda}}

    def pasada(self):
        return self.ae.automatico(ocioso=True, categoria="motor")

    def test_peor_que_la_activa_se_queda_la_anterior_con_su_causa(self):
        self.cifras["nueva"] = 71.0
        r = self.pasada()
        causa = "decodifica a 71,0 tok/s frente a 88,0 de la activa"
        self.assertEqual([f["elemento"] for f in r["fallidos"]], ["motor:charla"], r)
        self.assertEqual(os.readlink(f"{self.carpeta}/actual"), "v1.0.0")
        self.assertEqual(self.motores.malas("charla"), {"1.1.0": causa})
        self.assertEqual(len(json.loads(Path(self.motores.MALOS).read_text())["charla"]), 1)
        e = self.estado()
        self.assertEqual((e["estado"], e["disponible"]), ("revertido", "1.1.0"))
        self.assertEqual(e["detalle"], f"1.1.0 no se activó: {causa}. Sigue la 1.0.0.")
        self.assertFalse(next(a for a in e["acciones"] if a["id"] == "actualizar")["habilitada"])
        r = self.pasada()
        self.assertEqual((r["aplicados"], r["fallidos"]), ([], []), "la mala no se reintenta")
        self.assertEqual(self.estado()["estado"], "revertido")

    def test_la_ficha_muestra_la_version_mala_mas_alta(self):
        # con varias versiones malas la ficha muestra la más alta, no la última anotada.
        self.motores._anotar_malo("charla", "v1.2.0", "causa alta")  # se anota primero
        self.motores._anotar_malo("charla", "v1.1.0", "causa baja")  # se anota después: orden de inserción
        e = self.estado()
        self.assertEqual((e["estado"], e["disponible"]), ("revertido", "1.2.0"))
        self.assertIn("1.2.0 no se activó", e["detalle"])

    def test_si_falla_el_humo_la_causa_recuerda_que_falló_el_humo(self):
        from gestor_modelos import humo_motores
        self.parchear(humo_motores, "probar", lambda ident, binario: ("fallo", "no arranca"))
        r = self.pasada()
        self.assertEqual([f["elemento"] for f in r["fallidos"]], ["motor:charla"], r)
        self.assertEqual(os.readlink(f"{self.carpeta}/actual"), "v1.0.0")
        self.assertEqual(self.motores.malas("charla"), {"1.1.0": "la prueba de humo falló: no arranca"})

    def test_con_paridad_se_activa_y_enseña_las_fases(self):
        r = self.pasada()
        self.assertEqual([a["elemento"] for a in r["aplicados"]], ["motor:charla"], r)
        self.assertEqual(os.readlink(f"{self.carpeta}/actual"), "v1.1.0")
        self.assertEqual(self.vistos, ["actualizando", "en_validacion", "en_validacion"])
        self.assertEqual(self.motores.malas("charla"), {})
        self.assertEqual(self.ae.progreso()["fase"], "terminado")

    def test_fijado_avisa_y_no_aplica(self):
        self.ae.canal({"elemento": "motor:charla", "canal": "fijado", "fijada": "v1.0.0"})
        r = self.pasada()
        self.assertEqual(r["aplicados"], [])
        self.assertEqual(self.estado()["estado"], "fijado")
        self.assertIn("v1.1.0 publicada y solo se avisa", self.estado()["detalle"])

    def test_un_fijado_consulta_la_fuente_como_mucho_cada_seis_horas(self):
        self.ae.canal({"elemento": "motor:charla", "canal": "fijado", "fijada": "v1.0.0"})
        consultas = []

        def fuente_contable(ident, canal):
            consultas.append(ident)
            return {"version": "v1.1.0"}

        ahora = time.time()
        for t in (ahora, ahora + HORA):
            self.ae.comprobar({"categoria": "motor"}, ahora=t, colaboradores={"fuente_motor": fuente_contable})
        self.assertEqual(len(consultas), 1, "el fijado consulta la fuente como mucho cada 6 h")
        self.ae.comprobar({"categoria": "motor"}, ahora=ahora + 6 * HORA + 1, colaboradores={"fuente_motor": fuente_contable})
        self.assertEqual(len(consultas), 2, "al cumplirse la vigencia vuelve a consultar")

    def test_con_una_generacion_se_aplaza(self):
        turno = self.generar.cerrojo_de_servicio("charla", 0)
        self.addCleanup(self.generar.soltar_cerrojo_servicio, turno)
        r = self.pasada()
        self.assertEqual([a["elemento"] for a in r["aplazados"]], ["motor:charla"])
        self.assertEqual(os.readlink(f"{self.carpeta}/actual"), "v1.0.0")

    def test_el_banco_arranca_la_version_nueva_en_los_lanzadores_que_miran_la_activa(self):
        from gestor_modelos import comparativa_motores, lanzador_rapid_mlx, lanzador_sushi

        # Las dos versiones viven en la raíz de runtimes dedicados, donde rapid-mlx guarda su intérprete (aislada).
        raiz = os.path.realpath(rutas.RUNTIMES_DEDICADOS)
        os.makedirs(raiz, exist_ok=True)
        base = os.path.realpath(tempfile.mkdtemp(dir=raiz))
        self.addCleanup(shutil.rmtree, base, ignore_errors=True)
        pesos = f"{base}/pesos"
        os.makedirs(pesos)
        for version in ("activa", "nueva"):
            os.makedirs(f"{base}/{version}")
            Path(f"{base}/{version}/motor").write_text(version)
            os.chmod(f"{base}/{version}/motor", 0o755)
        specs = []

        def capturar(modelo, spec, motor, **_):
            specs.append(comparativa_motores._spec_motor(spec, modelo, motor, "mtp"))
            return {"estado": "fallo"}

        self.parchear(comparativa_motores, "medir_motor", capturar)
        self.parchear(self.motores, "binario_activo", lambda ident: f"{base}/activa/motor")
        for motor in ("sushi", "rapid-mlx"):
            self.paridad.medir("modelo", {"ruta": pesos, "motor": motor}, motor, f"{base}/nueva/motor")
        self.assertEqual(lanzador_sushi._binario(specs[0]), f"{base}/nueva/motor")
        self.assertEqual(lanzador_rapid_mlx.comando(specs[1], "modelo", 8890)[0], f"{base}/nueva/motor")

    def test_dos_versiones_con_el_mismo_interprete_se_comparan(self):
        for version in ("v1.0.0", "v2.0.0"):
            os.makedirs(f"{self.raiz}/{version}")
            os.symlink("/usr/bin/true", f"{self.raiz}/{version}/python")
        self.parchear(self.motores, "binario", lambda ident: f"{self.raiz}/v1.0.0/python")
        with mock.patch.object(self.paridad, "_comparar", return_value=("fallo", "peor")) as banco:
            prueba = self.paridad.con_paridad("charla", lambda b: ("ok", "humo"))
            self.assertEqual(prueba(f"{self.raiz}/v2.0.0/python"), ("rechazada", "peor"))
        banco.assert_called_once()

    def test_sin_sitio_o_con_el_banco_roto_se_aplaza_sin_marcar_mala(self):
        from gestor_modelos import humo_motores

        for parche in (mock.patch.object(humo_motores, "_hay_sitio", return_value=(False, "hay un modelo")),
                       mock.patch.object(self.paridad, "_comparar", side_effect=OSError("roto"))):
            with parche:
                self.assertEqual([a["elemento"] for a in self.pasada()["aplazados"]], ["motor:charla"])
        self.assertEqual(self.motores.malas("charla"), {})

    def test_solo_el_chat_con_humo_correcto_pasa_por_el_banco(self):
        banco = mock.Mock(return_value=("fallo", "peor"))
        nuevo = os.path.join(self.raiz, "nuevo")
        with mock.patch.object(self.paridad, "_comparar", banco):
            sin_humo = self.paridad.con_paridad("charla", lambda b: ("fallo", "no arranca"))
            self.assertEqual(sin_humo(nuevo), ("fallo", "no arranca"))
            self.registro["charla"]["tipo"] = "imagen"
            imagen = self.paridad.con_paridad("charla", lambda b: ("ok", "humo"))
            self.assertEqual(imagen(nuevo), ("ok", "humo"))
        banco.assert_not_called()


class Veredicto(Base):
    def medida(self, decode=88.0, ttft=0.3, ok=True, aplazada=False, motivo=""):
        return {"decode": decode, "ttft": ttft, "ok": ok, "aplazada": aplazada, "motivo": motivo}

    def test_tabla(self):
        from gestor_modelos.paridad_motores import veredicto

        m = self.medida
        for nueva, activa, esperado in (
            (m(84.0), m(), "ok"),
            (m(83.0), m(), "fallo"),
            (m(ttft=0.9), m(), "fallo"),
            (m(ttft=0.45), m(), "ok"),
            (m(ok=False, motivo="vacía"), m(), "fallo"),
            (m(ok=False), m(ok=False), "aplazada"),
            (m(), m(ok=False), "ok"),
            (m(aplazada=True, ok=False, motivo="no cabe"), m(), "aplazada"),
            (m(), m(aplazada=True, ok=False, motivo="no cabe"), "aplazada"),
        ):
            self.assertEqual(veredicto(nueva, activa)[0], esperado, (nueva, activa))


class Programador(Base):
    def test_la_secuencia_de_arranque_cinco_h_seis_h(self):
        lanzados = []

        def lanzar(*args, **kwargs):
            lanzados.append((args, kwargs))

        ahora = time.time()
        # Sin reposo no se lanza.
        self.assertFalse(self.ae.quizas_actualizar(False, ahora=ahora, lanzar=lanzar))
        self.assertEqual(lanzados, [])
        with mock.patch.dict(os.environ, {"TOKEN_DE_PRUEBA": "x"}):
            # Primer arranque: la pasada completa de elementos fija pasada_motores.
            self.assertTrue(self.ae.quizas_actualizar(True, ahora=ahora, lanzar=lanzar))
            self.assertEqual(len(lanzados), 1)
            self.assertNotIn("--categoria", lanzados[0][0][0])
            self.assertEqual(self.ae._leer()["pasada_motores"], ahora)
            # El hijo sella la pasada de elementos, como el automatico real.
            registro = self.ae._leer()
            registro["ultimo_automatico"] = {"fecha": self.ae._iso(ahora)}
            self.ae._guardar(registro)
            # A las 5 h no lanza nada.
            self.assertFalse(self.ae.quizas_actualizar(True, ahora=ahora + 5 * HORA, lanzar=lanzar))
            self.assertEqual(len(lanzados), 1)
            # A las 6 h lanza solo la de motores, con el mismo cerrojo.
            self.assertTrue(self.ae.quizas_actualizar(True, ahora=ahora + 6 * HORA, lanzar=lanzar))
            self.assertEqual(len(lanzados), 2)
            orden, opciones = lanzados[1][0][0], lanzados[1][1]
            self.assertEqual(orden[-4:], ["automatico", "--aplicar", "--categoria", "motor"])
            self.assertNotIn("TOKEN_DE_PRUEBA", opciones["env"])
            self.assertIn("-P", orden)
            self.assertEqual(len(opciones["pass_fds"]), 1)  # el cerrojo viaja al hijo

    def test_tras_reiniciar_no_espera_las_seis_horas(self):
        arranque = time.time() - 60  # valor inyectado: el equipo arrancó hace un minuto
        with mock.patch.object(self.ae, "_momento_arranque", return_value=arranque):
            registro = self.ae._leer()
            registro["pasada_motores"] = arranque - 60    # anterior al arranque: tras reiniciar se lanza ya
            registro["pasada_completa"] = arranque - 60   # la de elementos tampoco se ha hecho aún
            registro["ultimo_automatico"] = {"fecha": self.ae._iso(arranque)}
            self.ae._guardar(registro)
            lanzados = []
            self.assertTrue(self.ae.quizas_actualizar(True, ahora=arranque + 30,
                                                     lanzar=lambda *a, **k: lanzados.append(a)))
        self.assertEqual(len(lanzados), 1)
        self.assertIn("--categoria", lanzados[0][0])  # lanza la de motores, no la completa

    def test_una_ejecucion_aislada_no_suelta_procesos(self):
        with mock.patch.object(subprocess, "Popen") as proceso:
            self.assertFalse(self.ae.quizas_actualizar(True))
        proceso.assert_not_called()

    def test_el_registro_se_guarda_antes_de_lanzar(self):
        # con el cerrojo ya tomado, el registro se guarda antes de lanzar el hijo; así el sello del hijo
        # (ultimo_automatico, que sella al terminar) no se pisa por el guardado del padre.
        ahora = time.time()
        marcas = []

        def lanzar(*a, **k):
            marcas.append(self.ae._leer().get("pasada_motores"))

        self.ae.quizas_actualizar(True, ahora=ahora, lanzar=lanzar)
        self.assertEqual(marcas[0], ahora)

    def test_un_lanzamiento_que_falla_no_marca_la_pasada(self):
        # si el lanzamiento lanza, el registro previo se restaura y la ventana no se consume.
        ahora = time.time()
        lanzados = []

        def falla(*a, **k):
            raise OSError("el hijo no arranca")

        def lanzar_ok(*a, **k):
            lanzados.append(a)

        # Rama completa: la ventana de 24 h vence; lanza, falla y no marca pasada_completa ni pasada_motores.
        self.ae._guardar({})
        with self.assertRaises(OSError):
            self.ae.quizas_actualizar(True, ahora=ahora, lanzar=falla)
        reg = self.ae._leer()
        self.assertIsNone(reg.get("pasada_completa"))
        self.assertIsNone(reg.get("pasada_motores"))
        # Reintento a la hora siguiente: la ventana sigue disponible y la completa vuelve a lanzar.
        self.assertTrue(self.ae.quizas_actualizar(True, ahora=ahora + 60, lanzar=lanzar_ok))
        self.assertNotIn("--categoria", lanzados[0][0])

        # Rama de motores: pasada_motores vencido (7 h) y pasada_completa reciente; lanza, falla y restaura.
        self.ae._guardar({"pasada_completa": ahora, "pasada_motores": ahora - 7 * HORA})
        with self.assertRaises(OSError):
            self.ae.quizas_actualizar(True, ahora=ahora + 60, lanzar=falla)
        self.assertEqual(self.ae._leer()["pasada_motores"], ahora - 7 * HORA)

    def test_migracion_semilla_pasada_completa_desde_ultimo_automatico(self):
        # Registro antiguo (solo ultimo_automatico, hace 1 h): al leer, la migración siembra pasada_completa
        # y la ventana de 24 h no vence; no se lanza y queda pasada_completa fijada.
        ahora = time.time()
        self.ae._guardar({"ultimo_automatico": {"fecha": self.ae._iso(ahora - 3600)}})
        lanzados = []
        self.assertFalse(self.ae.quizas_actualizar(True, ahora=ahora,
                                                 lanzar=lambda *a, **k: lanzados.append(a)))
        self.assertEqual(lanzados, [])
        self.assertAlmostEqual(self.ae._leer()["pasada_completa"], ahora - 3600, delta=2)

    def test_la_orden_lanzada_aplica_solo_motores(self):
        with mock.patch.object(self.ae, "automatico", return_value={"estado": "ok"}) as pasada, \
                mock.patch("sys.stdout", new_callable=io.StringIO):
            self.ae._main(["automatico", "--aplicar", "--categoria", "motor"])
            self.ae._main(["automatico"])
        self.assertEqual([c.kwargs for c in pasada.call_args_list],
                         [{"ocioso": True, "categoria": "motor", "reintento": False, "aplicar_cambios": True},
                          {"ocioso": True, "categoria": None, "reintento": False, "aplicar_cambios": False}])

    def test_cadencia_sigue_la_pasada_completa_a_las_24h(self):
        # Hijo real simulado: automatico() sella siempre, también tras la pasada de motores.
        t0 = time.time()
        resultado, lanzados = [], []

        def lanzar(*a, **k):
            lanzados.append(a[0])

        self.assertTrue(self.ae.quizas_actualizar(True, ahora=t0, lanzar=lanzar))
        self.ae.automatico(ocioso=True, aplicar_cambios=False, ahora=t0)
        for h in range(6, 49, 6):
            lanzados.clear()
            t = t0 + h * HORA
            if self.ae.quizas_actualizar(True, ahora=t, lanzar=lanzar):
                completa = "--categoria" not in lanzados[0]
                resultado.append((h, completa))
                self.ae.automatico(ocioso=True, aplicar_cambios=False, ahora=t,
                                   categoria=None if completa else "motor")
        self.assertIn((24, True), resultado, "la pasada completa de 24 h no vuelve tras las de motores")

    def test_cerrojo_retenido_impide_lanzar(self):
        import fcntl
        fd = os.open(self.ae.CERROJO_ELEMENTOS, os.O_WRONLY | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        lanzados = []
        try:
            self.assertFalse(self.ae.quizas_actualizar(True, lanzar=lambda *a, **k: lanzados.append(a)))
        finally:
            os.close(fd)
        self.assertEqual(lanzados, [])

    def test_el_arranque_se_toma_del_boottime(self):
        # el arranque se lee de sysctl kern.boottime (argv fijo, sin shell); la prueba inyecta la salida.
        salida = type("Resultado", (), {"stdout": "{ sec = 1700000000, usec = 123456 }"})()
        with mock.patch.object(subprocess, "run", return_value=salida):
            self.assertEqual(self.ae._momento_arranque(), 1700000000.0)


if __name__ == "__main__":
    unittest.main()
