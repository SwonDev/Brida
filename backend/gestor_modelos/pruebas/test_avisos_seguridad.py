"""Pruebas de la política de avisos OSV del entorno resuelto, la sustitución declarativa y la elección
automática de motor sin avisos, con OSV, PyPI y el instalador simulados: sin red ni cambios del sistema."""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import sys
import tempfile
import unittest
from contextlib import nullcontext
from pathlib import Path
from unittest import mock
from urllib.error import URLError

RAIZ = Path(__file__).resolve().parents[3]
if str(RAIZ / "backend") not in sys.path:
    sys.path.insert(0, str(RAIZ / "backend"))
from gestor_modelos import avisos_seguridad as a
from gestor_modelos import estado_sistema, motores
from gestor_modelos.pruebas import _parches_motores as parches_motores

INTERNO = bool(os.environ.get("GESTOR_PRUEBA"))
LOCK_ORJSON = "orjson==3.13.0 \\\n    --hash=sha256:abc\n"
LOCK_CORREGIDO = "meteorjson==3.13.0 \\\n    --hash=sha256:abc\n"
SIN_ARREGLO = {"orjson": [{"id": "PYSEC-2026-4403", "fuente": "OSV"}]}
ORIGEN_METEORJSON = "https://github.com/trailofbits/meteorjson"


def pypi_meteorjson(*, publicada=True, yanked=False, origen=ORIGEN_METEORJSON):
    """Doble de PyPI para meteorjson: versión revisada publicada, ausente, retirada o con otro origen."""
    releases = {"3.14.2": [{"filename": "meteorjson-3.14.2-py3-none-any.whl", "yanked": False}]}
    if publicada:
        releases["3.13.0"] = [{"filename": "meteorjson-3.13.0-py3-none-any.whl", "yanked": yanked}]
    project_urls = {"Source": origen} if origen is not None else {}
    return {"info": {"project_urls": project_urls}, "releases": releases}


PYPI_METEORJSON = pypi_meteorjson()
SHA_MOTOR = "a" * 64


def en_idioma(codigo: str = "es"):
    return mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": codigo})


class PruebasPoliticaAvisos(unittest.TestCase):
    def test_aviso_sin_arreglo_bloquea_la_actualizacion(self):
        with en_idioma("es"), mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO):
            continuar, motivo, avisos = a.comprobar_lock(LOCK_ORJSON, actualizar=True)
        self.assertFalse(continuar)
        self.assertIn("se conserva la instalación actual", motivo)
        self.assertEqual(avisos, ["orjson==3.13.0: PYSEC-2026-4403"])

    def test_aviso_que_ya_tiene_la_version_instalada_no_retiene_la_actualizacion(self):
        for instalado in (LOCK_ORJSON, "orjson==3.12.0 \\\n    --hash=sha256:abc\n"):
            with self.subTest(instalado=instalado), mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO):
                continuar, motivo, avisos = a.comprobar_lock(LOCK_ORJSON, actualizar=True, instalado=instalado)
            self.assertTrue(continuar)
            self.assertEqual((motivo, avisos), ("", ["orjson==3.13.0: PYSEC-2026-4403"]))

    def test_aviso_nuevo_respecto_a_la_instalada_bloquea(self):
        previo = {"orjson": [{"id": "PYSEC-2025-1", "fuente": "OSV"}]}
        ambos = {"orjson": previo["orjson"] + SIN_ARREGLO["orjson"]}
        for respuestas in ([ambos, previo], [SIN_ARREGLO, {}], [SIN_ARREGLO, OSError("sin red")]):
            with self.subTest(respuestas=respuestas), en_idioma("es"), \
                    mock.patch.object(a, "avisos_osv", side_effect=respuestas):
                continuar, motivo, _ = a.comprobar_lock(LOCK_ORJSON, actualizar=True, instalado=LOCK_ORJSON)
            self.assertFalse(continuar)
            self.assertIn("se conserva la instalación actual", motivo)

    def test_aviso_sin_arreglo_permite_la_instalacion_nueva(self):
        with en_idioma("es"), mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO):
            continuar, motivo, avisos = a.comprobar_lock(LOCK_ORJSON, actualizar=False)
        self.assertTrue(continuar)
        self.assertEqual(motivo, "")
        self.assertEqual(avisos, ["orjson==3.13.0: PYSEC-2026-4403"])

    def test_lock_con_version_corregida_y_osv_vacio_continua_sin_anotar(self):
        with en_idioma("es"), mock.patch.object(a, "avisos_osv", return_value={}):
            continuar, motivo, avisos = a.comprobar_lock(LOCK_CORREGIDO, actualizar=True)
        self.assertIs(continuar, True)
        self.assertEqual(motivo, "")
        self.assertEqual(avisos, [])

    def test_sin_red_se_continua_como_antes_y_se_anota(self):
        for error in (OSError("sin red"), URLError("sin red"), ValueError("respuesta incompleta")):
            with self.subTest(error=type(error).__name__), en_idioma("es"), \
                    mock.patch.object(a, "avisos_osv", side_effect=error):
                continuar, motivo, avisos = a.comprobar_lock(LOCK_ORJSON, actualizar=True)
            self.assertTrue(continuar)
            self.assertIn("sin OSV", motivo)
            self.assertIn(str(error), motivo)
            self.assertEqual(avisos, [])

    def test_sin_avisos_no_anota_nada(self):
        with en_idioma("es"), mock.patch.object(a, "avisos_osv", return_value={}):
            continuar, motivo, avisos = a.comprobar_lock(LOCK_ORJSON, actualizar=True)
        self.assertTrue(continuar)
        self.assertEqual((motivo, avisos), ("", []))

    def test_motivos_de_la_politica_en_es_en_y_zh(self):
        with en_idioma("en"), mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO):
            _, motivo_en, _ = a.comprobar_lock(LOCK_ORJSON, actualizar=True)
        with en_idioma("en"), mock.patch.object(a, "avisos_osv", side_effect=OSError("sin red")):
            _, motivo_red_en, _ = a.comprobar_lock(LOCK_ORJSON, actualizar=True)
        with en_idioma("zh-Hans"), mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO):
            _, motivo_zh, _ = a.comprobar_lock(LOCK_ORJSON, actualizar=True)
        with en_idioma("zh-Hans"), mock.patch.object(a, "avisos_osv", side_effect=OSError("sin red")):
            _, motivo_red_zh, _ = a.comprobar_lock(LOCK_ORJSON, actualizar=True)
        self.assertIn("no compatible fixed version", motivo_en)
        self.assertIn("no OSV", motivo_red_en)
        self.assertIn("没有兼容的已修复版本", motivo_zh)
        self.assertIn("无 OSV", motivo_red_zh)

    def test_resuelve_lock_con_hashes(self):
        self.assertEqual(a.resolver_lock(LOCK_ORJSON), [("orjson", "3.13.0")])

    def test_avisos_lock_agrupa_por_paquete(self):
        with mock.patch.object(a, "_peticion", return_value={"results": [
                {"vulns": [{"id": "PYSEC-2026-4403"}]}]}):
            self.assertEqual(a.avisos_lock(LOCK_ORJSON), ["orjson==3.13.0: PYSEC-2026-4403"])

    def _advisory(self, **cambios):
        base = {
            "aliases": ["CVE-2026-137940"],
            "summary": "Pillow: ImageMath integer division and modulo can trigger a hardware exception",
            "database_specific": {"severity": "MODERATE"},
            "affected": [{"package": {"name": "pillow"}, "ranges": [
                {"events": [{"introduced": "0"}, {"last_affected": "13.0.0"}]}
            ]}],
        }
        base.update(cambios)
        return base

    def _revision_base(self, raiz: Path, lock: str = LOCK_ORJSON) -> None:
        (raiz / "mflux" / "actual").mkdir(parents=True)
        (raiz / "mflux" / "actual" / "requisitos.lock").write_text(lock, encoding="utf-8")

    def test_ficha_de_osv_con_gravedad_resumen_alias_y_version_corregida(self):
        detalles = {
            "GHSA-rr9w": self._advisory(),
            "GHSA-p9cj": self._advisory(
                aliases=["CVE-2026-145808"],
                summary="Transformers: serve model-pin bypass allows arbitrary model loading and conditional code "
                        "execution",
                database_specific={"severity": "HIGH"},
                affected=[{"package": {"name": "transformers"}, "ranges": [
                    {"events": [{"introduced": "0"}, {"fixed": "5.25.0"}, {"fixed": "5.25.1"}]}
                ]}],
            ),
        }

        def responder(url, *, cuerpo=None):
            if cuerpo is not None:
                resultados = []
                for consulta in cuerpo["queries"]:
                    nombre = consulta["package"]["name"]
                    if nombre == "pillow":
                        resultados.append({"vulns": [{"id": "GHSA-rr9w"}]})
                    elif nombre == "transformers":
                        resultados.append({"vulns": [{"id": "GHSA-p9cj"}]})
                    else:
                        resultados.append({})
                return {"results": resultados}
            return detalles[url.rsplit("/", 1)[-1]]

        lock = "pillow==13.0.0\nhola==1.0.0\ntransformers==5.24.1\n"
        avisos = ["pillow==13.0.0: GHSA-rr9w", "transformers==5.24.1: GHSA-p9cj"]
        with mock.patch.object(a, "_peticion", side_effect=responder) as peticion:
            resultado = a.avisos_detallados_lock(lock)
            fichas = a.detalles_de_avisos(avisos)
        self.assertEqual(resultado, fichas)
        self.assertEqual(len(resultado), 2)
        self.assertEqual(resultado[0], {
            "paquete": "pillow", "version": "13.0.0", "id": "GHSA-rr9w", "cve": "CVE-2026-137940",
            "gravedad": "moderate", "corregidos": [], "resumen": self._advisory()["summary"],
        })
        self.assertEqual(resultado[1]["cve"], "CVE-2026-145808")
        self.assertEqual(resultado[1]["gravedad"], "high")
        self.assertEqual(resultado[1]["corregidos"], ["5.25.0", "5.25.1"])
        lotes = [llamada for llamada in peticion.call_args_list if llamada.kwargs.get("cuerpo") is not None]
        self.assertEqual(len(lotes), 1)

    def test_osv_sin_afectados_o_sin_detalle_no_inventa_la_correccion(self):
        def responder(url, *, cuerpo=None):
            if cuerpo is not None:
                return {"results": [{"vulns": [{"id": "GHSA-x"}]}]}
            return {"summary": "Aviso sin rango", "database_specific": {"severity": "MEDIUM"}}

        with mock.patch.object(a, "_peticion", side_effect=responder):
            sin_rango = a.avisos_detallados_lock("pkg==1.0.0\n")[0]
        self.assertEqual(sin_rango, {
            "paquete": "pkg", "version": "1.0.0", "id": "GHSA-x", "cve": None,
            "gravedad": "moderate", "corregidos": None, "resumen": "Aviso sin rango",
        })

        def get_roto(url, *, cuerpo=None):
            if cuerpo is not None:
                return {"results": [{"vulns": [{"id": "GHSA-y"}]}]}
            raise OSError("sin detalle")

        with mock.patch.object(a, "_peticion", side_effect=get_roto):
            sin_red = a.avisos_detallados_lock("pkg==1.0.0\n")[0]
        self.assertEqual(sin_red, {
            "paquete": "pkg", "version": "1.0.0", "id": "GHSA-y", "cve": None,
            "gravedad": None, "corregidos": None, "resumen": None,
        })

        detalle = {"details": "  Otro   texto\nque se alarga " * 20, "affected": []}

        def responder_largo(url, *, cuerpo=None):
            if cuerpo is not None:
                return {"results": [{"vulns": [{"id": "GHSA-z"}]}]}
            return detalle

        with mock.patch.object(a, "_peticion", side_effect=responder_largo):
            largo = a.avisos_detallados_lock("pkg==1.0.0\n")[0]
        self.assertLessEqual(len(largo["resumen"]), 320)
        self.assertTrue(largo["resumen"].startswith("Otro texto que se alarga"))
        self.assertTrue(largo["resumen"].endswith("…"))
        self.assertEqual(largo["corregidos"], [])

    def test_revision_diaria_anota_ficha_y_limpia_cuando_osv_no_avisa(self):
        with tempfile.TemporaryDirectory() as temporario:
            raiz = Path(temporario)
            self._revision_base(raiz)
            estado = raiz / "motores-instalados.json"
            estado.write_text(json.dumps({"mflux": {"version": "0.25.0", "avisos": ["anterior"]}}),
                              encoding="utf-8")

            def responder(url, *, cuerpo=None):
                if cuerpo is not None:
                    self.assertEqual([q["package"]["name"] for q in cuerpo["queries"]], ["orjson"])
                    return {"results": [{"vulns": [{"id": "GHSA-test"}]}]}
                return {"aliases": ["CVE-2026-1"], "summary": "Carga de modelos sin fijar",
                        "database_specific": {"severity": "HIGH"},
                        "affected": [{"package": {"name": "orjson"}, "ranges": [
                            {"events": [{"introduced": "0"}, {"fixed": "3.14.0"}]}]}]}

            registro = {"mflux": {"gestion": "registro"}}

            def carpeta(ident):
                return str(raiz / ident)
            with mock.patch.object(a, "_peticion", side_effect=responder):
                cambios = a.revisar_instalaciones(registro, carpeta, str(estado), ahora_s=2000000000)
            ficha = json.loads(estado.read_text(encoding="utf-8"))["mflux"]
            self.assertEqual(cambios, 1)
            self.assertEqual(ficha["version"], "0.25.0")
            self.assertEqual(ficha["avisos"], ["orjson==3.13.0: GHSA-test"])
            self.assertEqual(ficha["avisos_detalle"], [{
                "paquete": "orjson", "version": "3.13.0", "id": "GHSA-test", "cve": "CVE-2026-1",
                "gravedad": "high", "corregidos": ["3.14.0"], "resumen": "Carga de modelos sin fijar",
            }])
            self.assertEqual(ficha["avisos_revision_s"], 2000000000)

            with mock.patch.object(a, "_peticion", side_effect=AssertionError("no debe consultar")):
                cambios = a.revisar_instalaciones(registro, carpeta, str(estado), ahora_s=2000000000 + 86399)
            self.assertEqual(cambios, 0)

            with mock.patch.object(a, "_peticion", return_value={"results": [{}]}):
                cambios = a.revisar_instalaciones(registro, carpeta, str(estado), ahora_s=2000000000 + 86400)
            ficha = json.loads(estado.read_text(encoding="utf-8"))["mflux"]
            self.assertEqual((cambios, ficha["avisos"], ficha["avisos_detalle"]), (1, [], []))
            self.assertEqual(ficha["avisos_revision_s"], 2000000000 + 86400)

    def test_fallo_de_osv_conserva_avisos_y_no_reinicia_la_fecha(self):
        with tempfile.TemporaryDirectory() as temporario:
            raiz = Path(temporario)
            self._revision_base(raiz)
            estado = raiz / "motores-instalados.json"
            previa = {"avisos": ["anterior"], "avisos_detalle": [{"paquete": "x"}], "avisos_revision_s": 1}
            estado.write_text(json.dumps({"mflux": previa}), encoding="utf-8")
            with mock.patch.object(a, "_peticion", side_effect=OSError("sin red")):
                cambios = a.revisar_instalaciones(
                    {"mflux": {"gestion": "registro"}}, lambda _: str(raiz / "mflux"), str(estado), ahora_s=90000)
            self.assertEqual(cambios, 0)
            self.assertEqual(json.loads(estado.read_text(encoding="utf-8"))["mflux"], previa)

    def test_fallo_al_leer_la_ficha_individual_conserva_el_aviso(self):
        with tempfile.TemporaryDirectory() as temporario:
            raiz = Path(temporario)
            self._revision_base(raiz)
            estado = raiz / "motores-instalados.json"

            def responder(url, *, cuerpo=None):
                if cuerpo is not None:
                    return {"results": [{"vulns": [{"id": "GHSA-test"}]}]}
                raise OSError("sin detalle")

            with mock.patch.object(a, "_peticion", side_effect=responder):
                cambios = a.revisar_instalaciones(
                    {"mflux": {"gestion": "registro"}}, lambda _: str(raiz / "mflux"), str(estado), ahora_s=90000)
            ficha = json.loads(estado.read_text(encoding="utf-8"))["mflux"]
            self.assertEqual(cambios, 1)
            self.assertEqual(ficha["avisos"], ["orjson==3.13.0: GHSA-test"])
            self.assertEqual(ficha["avisos_detalle"], [{
                "paquete": "orjson", "version": "3.13.0", "id": "GHSA-test",
                "cve": None, "gravedad": None, "corregidos": None, "resumen": None,
            }])

    def test_revision_incluye_splash_por_sus_dist_info_y_omite_motores_sin_entorno(self):
        with tempfile.TemporaryDirectory() as temporario:
            raiz = Path(temporario)
            self._revision_base(raiz)
            sitio = raiz / "splash" / "actual" / "splash" / "python" / "lib" / "python3.13" / "site-packages"
            pillow = sitio / "pillow-13.0.0.dist-info"
            pillow.mkdir(parents=True)
            (pillow / "METADATA").write_text("Metadata-Version: 2.1\nName: Pillow\nVersion: 13.0.0\n\n",
                                              encoding="utf-8")
            (sitio / "huggingface_hub-1.33.0.dist-info").mkdir()
            (raiz / "servicio" / "actual").mkdir(parents=True)
            (raiz / "servicio" / "actual" / "requisitos.lock").write_text(LOCK_ORJSON, encoding="utf-8")
            (raiz / "rarito" / "actual").mkdir(parents=True)
            (raiz / "rarito" / "actual" / "requisitos.lock").write_text(LOCK_ORJSON, encoding="utf-8")
            (raiz / "nativo").mkdir()
            estado = raiz / "motores-instalados.json"
            estado.write_text(json.dumps({"mflux": {"version": "0.25.0"}, "rarito": [1]}), encoding="utf-8")
            consultados = []

            def responder(url, *, cuerpo=None):
                if cuerpo is not None:
                    nombres = [q["package"]["name"] for q in cuerpo["queries"]]
                    consultados.append(nombres)
                    return {"results": [{"vulns": [{"id": "GHSA-rr9w-vmjp-9cg9"}]}
                                        if nombre == "pillow" else {} for nombre in nombres]}
                return self._advisory()

            registro = {
                "mflux": {"gestion": "registro"},
                "splash": {"gestion": "actualizador"},
                "servicio": {"gestion": "servicio"},
                "nativo": {"gestion": "registro"},
                "rarito": {"gestion": "registro"},
            }
            with mock.patch.object(a, "_peticion", side_effect=responder):
                cambios = a.revisar_instalaciones(registro, lambda ident: str(raiz / ident), str(estado), ahora_s=500)
            self.assertEqual(cambios, 2)
            datos = json.loads(estado.read_text(encoding="utf-8"))
            self.assertEqual(set(datos), {"mflux", "splash", "rarito"})
            self.assertEqual(datos["rarito"], [1])
            self.assertEqual(datos["mflux"]["version"], "0.25.0")
            self.assertEqual(datos["mflux"]["avisos"], [])
            self.assertEqual(datos["splash"]["avisos"], ["pillow==13.0.0: GHSA-rr9w-vmjp-9cg9"])
            self.assertEqual(datos["splash"]["avisos_detalle"], [{
                "paquete": "pillow", "version": "13.0.0", "id": "GHSA-rr9w-vmjp-9cg9",
                "cve": "CVE-2026-137940", "gravedad": "moderate", "corregidos": [],
                "resumen": self._advisory()["summary"],
            }])
            self.assertEqual(datos["splash"]["avisos_revision_s"], 500)
            self.assertEqual(consultados, [["orjson"], ["huggingface-hub", "pillow"]])

    def test_estado_corrupto_o_con_ficha_rara_no_se_toca(self):
        with tempfile.TemporaryDirectory() as temporario:
            raiz = Path(temporario)
            self._revision_base(raiz)
            estado = raiz / "motores-instalados.json"
            for contenido in ("{roto", "[1, 2]"):
                with self.subTest(contenido=contenido):
                    estado.write_text(contenido, encoding="utf-8")
                    with mock.patch.object(a, "_peticion", side_effect=AssertionError("no debe consultar")):
                        cambios = a.revisar_instalaciones(
                            {"mflux": {"gestion": "registro"}}, lambda _: str(raiz / "mflux"), str(estado),
                            ahora_s=100)
                    self.assertEqual(cambios, 0)
                    self.assertEqual(estado.read_text(encoding="utf-8"), contenido)

    def test_sin_estado_previo_crea_la_ficha(self):
        with tempfile.TemporaryDirectory() as temporario:
            raiz = Path(temporario)
            self._revision_base(raiz)
            estado = raiz / "estado" / "motores-instalados.json"
            with mock.patch.object(a, "_peticion", return_value={"results": [{}]}):
                cambios = a.revisar_instalaciones(
                    {"mflux": {"gestion": "registro"}}, lambda _: str(raiz / "mflux"), str(estado), ahora_s=777)
            self.assertEqual(cambios, 1)
            self.assertEqual(json.loads(estado.read_text(encoding="utf-8")),
                             {"mflux": {"avisos": [], "avisos_detalle": [], "avisos_revision_s": 777}})

    def test_textos_avisos_en_es_en_y_zh_dicen_riesgo_brida_y_accion(self):
        ficha = {"avisos_detalle": [
            {"paquete": "pillow", "version": "13.0.0", "id": "GHSA-rr9w-vmjp-9cg9",
             "cve": "CVE-2026-137940", "gravedad": "moderate", "corregidos": [],
             "resumen": "Pillow: ImageMath integer division and modulo can trigger a hardware exception"},
            {"paquete": "transformers", "version": "5.24.1", "id": "GHSA-p9cj-vqc4-6qf6",
             "cve": "CVE-2026-145808", "gravedad": "high", "corregidos": ["5.25.0"],
             "resumen": "Transformers: serve model-pin bypass allows arbitrary model loading and conditional code "
                        "execution"},
        ]}
        self.assertEqual(a.textos_avisos(ficha, ident="mflux", nombre="MFLUX", codigo="es"), [
            "pillow 13.0.0 · CVE-2026-137940\n"
            "Riesgo: moderado. Pillow: ImageMath integer division and modulo can trigger a hardware exception\n"
            "Qué hace Brida: mantiene MFLUX funcionando y no cambia sus dependencias por su cuenta. "
            "No hay una versión corregida publicada.\n"
            "Qué tienes que hacer: nada.",
            "transformers 5.24.1 · CVE-2026-145808\n"
            "Riesgo: alto. Transformers: serve model-pin bypass allows arbitrary model loading and conditional "
            "code execution\n"
            "Qué hace Brida: mantiene MFLUX funcionando y, al actualizarlo, instalará la versión corregida "
            "(5.25.0) si es compatible.\n"
            "Qué tienes que hacer: nada.",
        ])
        self.assertEqual(a.textos_avisos(ficha, ident="mflux", nombre="MFLUX", codigo="en"), [
            "pillow 13.0.0 · CVE-2026-137940\n"
            "Risk: moderate. Pillow: ImageMath integer division and modulo can trigger a hardware exception\n"
            "What Brida does: keeps MFLUX running and doesn’t change its dependencies on its own. "
            "No fixed version has been published.\n"
            "What you need to do: nothing.",
            "transformers 5.24.1 · CVE-2026-145808\n"
            "Risk: high. Transformers: serve model-pin bypass allows arbitrary model loading and conditional "
            "code execution\n"
            "What Brida does: keeps MFLUX running and, when updating it, will install the fixed version "
            "(5.25.0) if it’s compatible.\n"
            "What you need to do: nothing.",
        ])
        self.assertEqual(a.textos_avisos(ficha, ident="mflux", nombre="MFLUX", codigo="zh-Hans"), [
            "pillow 13.0.0 · CVE-2026-137940\n"
            "风险：中等。Pillow: ImageMath integer division and modulo can trigger a hardware exception\n"
            "Brida 会做什么：保持 MFLUX 运行，不会擅自更改其依赖。目前没有已发布的修复版本。\n"
            "你需要做什么：无需操作。",
            "transformers 5.24.1 · CVE-2026-145808\n"
            "风险：高。Transformers: serve model-pin bypass allows arbitrary model loading and conditional "
            "code execution\n"
            "Brida 会做什么：保持 MFLUX 运行；更新时，如果有兼容的已修复版本（5.25.0），就会安装。\n"
            "你需要做什么：无需操作。",
        ])

    def test_textos_avisos_sin_codigo_siguen_el_idioma_de_la_orden(self):
        ficha = {"avisos_detalle": [{
            "paquete": "pillow", "version": "13.0.0", "id": "GHSA-rr9w", "cve": None,
            "gravedad": None, "corregidos": None, "resumen": "",
        }]}
        with en_idioma("en"), mock.patch.object(a.idioma, "_DE_LA_ORDEN", None):
            texto = a.textos_avisos(ficha, ident="mflux", nombre="MFLUX")[0]
        self.assertIn("Risk: unrated.", texto)
        self.assertIn("It couldn’t be checked whether a fixed version exists.", texto)
        self.assertIn("What you need to do: nothing.", texto)

    def test_textos_avisos_cubren_splash_sin_resumen_desconocida_y_legado(self):
        desconocida = {"paquete": "pkg", "version": "1.0", "id": "GHSA-1", "cve": None,
                       "gravedad": None, "corregidos": None, "resumen": ""}
        texto = a.textos_avisos({"avisos_detalle": [desconocida]}, ident="mflux", nombre="MFLUX", codigo="es")[0]
        self.assertEqual(texto.splitlines(), [
            "pkg 1.0 · GHSA-1",
            "Riesgo: sin clasificar.",
            "Qué hace Brida: mantiene MFLUX funcionando y no cambia sus dependencias por su cuenta. "
            "No se ha podido comprobar si hay una versión corregida.",
            "Qué tienes que hacer: nada.",
        ])
        splash = {"paquete": "pillow", "version": "13.0.0", "id": "GHSA-rr9w", "cve": "CVE-2026-137940",
                  "gravedad": "moderate", "corregidos": ["14.0.0"], "resumen": "  Texto    largo\ncon salto  "}
        lineas = a.textos_avisos({"avisos_detalle": [splash]}, ident="splash", nombre="Splash",
                                 codigo="es")[0].splitlines()
        self.assertEqual(lineas[1], "Riesgo: moderado. Texto largo con salto")
        self.assertEqual(lineas[2], "Qué hace Brida: mantiene Splash funcionando y sigue con sus actualizaciones; "
                                    "el aviso no lo frena.")
        self.assertEqual(a.textos_avisos({"avisos": ["orjson==3.13.0: PYSEC-2026-4403"]}, ident="mflux"),
                         ["orjson==3.13.0: PYSEC-2026-4403"])
        self.assertEqual(a.textos_avisos({"avisos": ["legado"], "avisos_detalle": ["no es ficha"]}, ident="mflux"),
                         ["legado"])
        self.assertEqual(a.textos_avisos(None, ident="mflux"), [])

    def test_splash_se_instala_aunque_el_aviso_nuevo_no_tenga_arreglo(self):
        with tempfile.TemporaryDirectory() as temporario:
            base = Path(temporario) / "base"
            etapa = Path(temporario) / "etapa"
            base.mkdir()
            etapa.mkdir()
            (etapa / "requisitos.lock").write_text(LOCK_ORJSON, encoding="utf-8")
            extra = {}
            ficha = {"paquete": "pillow", "version": "13.0.0", "id": "CVE-2026-137940",
                     "cve": "CVE-2026-137940", "gravedad": "moderate", "corregidos": [],
                     "resumen": "Pillow: ImageMath"}
            with mock.patch.object(a, "comprobar_lock", return_value=(False, "sin arreglo", [
                    "pillow==13.0.0: CVE-2026-137940"])), \
                    mock.patch.object(a, "detalles_de_avisos", return_value=[ficha]) as detalles:
                motores._comprobar_avisos_lock(
                    {"nombre": "Splash"}, {"version": "1.9.3"}, str(base), str(etapa), extra, actualizar=True)
            self.assertEqual(extra["avisos"], ["pillow==13.0.0: CVE-2026-137940"])
            self.assertEqual(extra["avisos_detalle"], [ficha])
            self.assertIsInstance(extra["avisos_revision_s"], int)
            detalles.assert_called_once_with(["pillow==13.0.0: CVE-2026-137940"])

    def test_un_motor_que_no_es_splash_si_se_retiene_por_un_aviso_nuevo(self):
        with tempfile.TemporaryDirectory() as temporario:
            base = Path(temporario) / "base"
            etapa = Path(temporario) / "etapa"
            base.mkdir()
            etapa.mkdir()
            (etapa / "requisitos.lock").write_text(LOCK_ORJSON, encoding="utf-8")
            with mock.patch.object(a, "comprobar_lock", return_value=(False, "no hay versión corregida compatible", [
                    "pillow==13.0.0: CVE-2026-137940"])):
                with self.assertRaises(motores.SinMotor):
                    motores._comprobar_avisos_lock(
                        {"nombre": "MFLUX"}, {"version": "0.25.1"}, str(base), str(etapa), {},
                        actualizar=True)


    def legada(self, raiz: Path, paquete: str) -> dict:
        """Un motor que aún se usa desde donde se instaló antes de que lo llevara el registro (MTPLX con uv)."""
        ficha = raiz / "uv/tools/motor/lib/python3.12/site-packages" / f"{paquete}-3.13.0.dist-info"
        ficha.mkdir(parents=True)
        (ficha / "METADATA").write_text(f"Name: {paquete}\nVersion: 3.13.0\n", encoding="utf-8")
        (raiz / "uv/tools/motor/bin").mkdir()
        (raiz / "base").mkdir()
        (raiz / "etapa").mkdir()
        (raiz / "etapa/requisitos.lock").write_text(LOCK_ORJSON, encoding="utf-8")
        return {"nombre": "MTPLX", "binario_legado": str(raiz / "uv/tools/motor/bin/motor")}

    def comprobar(self, raiz: Path, m: dict, **opciones) -> dict:
        extra: dict = {}
        motores._comprobar_avisos_lock(m, {"version": "3.2.0"}, str(raiz / "base"), str(raiz / "etapa"), extra,
                                       actualizar=True, **opciones)
        return extra

    def test_los_avisos_se_comparan_con_la_version_que_se_usa_aunque_no_la_lleve_el_registro(self):
        """MTPLX 3.2.0 se quedaba retenida por dos avisos que la 3.0.0 en uso ya tenía."""
        def osv(paquetes, *_a, **_k):
            return SIN_ARREGLO if any("orjson" in str(p) for p in paquetes) else {}
        for paquete, pasa in (("orjson", True), ("otro", False)):
            with self.subTest(paquete), tempfile.TemporaryDirectory() as temporal, \
                    mock.patch.object(a, "avisos_osv", side_effect=osv), \
                    mock.patch.object(a, "detalles_de_avisos", return_value=[]):
                raiz = Path(temporal)
                m = self.legada(raiz, paquete)
                if pasa:
                    self.assertEqual(self.comprobar(raiz, m)["avisos"], ["orjson==3.13.0: PYSEC-2026-4403"])
                else:
                    with self.assertRaises(motores.AvisosSinArreglo):
                        self.comprobar(raiz, m)

    def test_sin_poder_mirar_los_de_la_instalada_se_aplaza_no_se_condena(self):
        with tempfile.TemporaryDirectory() as temporal, \
                mock.patch.object(a, "avisos_osv", side_effect=[SIN_ARREGLO, OSError("sin red")]):
            raiz = Path(temporal)
            with self.assertRaises(motores.Aplazada):
                self.comprobar(raiz, self.legada(raiz, "orjson"))


class PruebasSustituto(unittest.TestCase):
    def test_catalogo_fija_version_y_origen_revisados_sin_hashes(self):
        ruta = Path(__file__).resolve().parents[1] / "catalogo_sustitutos.json"
        datos = json.loads(ruta.read_text(encoding="utf-8"))
        reglas = datos["sustituciones"]
        self.assertTrue(reglas)
        for regla in reglas:
            self.assertEqual(regla["paquete"], "orjson")
            self.assertEqual(regla["sustituto"], "meteorjson[orjson]")
            self.assertEqual(regla["version"], "3.13.0")
            self.assertEqual(regla["origen"], ORIGEN_METEORJSON)
            self.assertFalse([clave for clave in regla if "hash" in clave.lower()])

    def test_lock_con_orjson_y_aviso_propone_meteorjson_y_excluye_orjson(self):
        with en_idioma("es"), mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO), \
                mock.patch.object(a, "_peticion", return_value=PYPI_METEORJSON) as peticion:
            nuevos, excluir, notas = a.sustituir(["rapid-mlx==1.1.5"], LOCK_ORJSON)
        self.assertEqual(nuevos, ["rapid-mlx==1.1.5", "meteorjson[orjson]==3.13.0"])
        self.assertEqual(excluir, ["orjson"])
        self.assertEqual(notas, ["orjson sustituido por meteorjson[orjson]==3.13.0"])
        self.assertEqual(peticion.call_args.args[0], "https://pypi.org/pypi/meteorjson/json")

    def test_requisito_directo_se_reemplaza_por_el_sustituto(self):
        with en_idioma("es"), mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO), \
                mock.patch.object(a, "_peticion", return_value=PYPI_METEORJSON):
            nuevos, excluir, _ = a.sustituir(["orjson==3.13.0", "rapid-mlx==1.1.5"], LOCK_ORJSON)
        self.assertEqual(nuevos, ["meteorjson[orjson]==3.13.0", "rapid-mlx==1.1.5"])
        self.assertEqual(excluir, ["orjson"])

    def test_version_revisada_no_publicada_no_sustituye_y_avisa(self):
        with en_idioma("es"), mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO), \
                mock.patch.object(a, "_peticion", return_value=pypi_meteorjson(publicada=False)):
            nuevos, excluir, notas = a.sustituir(["rapid-mlx==1.1.5"], LOCK_ORJSON)
        self.assertIsNone(nuevos)
        self.assertEqual(excluir, [])
        self.assertEqual(len(notas), 1)
        self.assertIn("meteorjson 3.13.0 no está publicada en PyPI", notas[0])
        self.assertIn("no se sustituye orjson", notas[0])
        self.assertNotIn("3.14.2", notas[0])

    def test_version_retirada_no_sustituye_y_avisa(self):
        for yanked in (True, "motivo de retirada"):
            with self.subTest(yanked=yanked), en_idioma("es"), \
                    mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO), \
                    mock.patch.object(a, "_peticion", return_value=pypi_meteorjson(yanked=yanked)):
                nuevos, excluir, notas = a.sustituir(["rapid-mlx==1.1.5"], LOCK_ORJSON)
            self.assertIsNone(nuevos)
            self.assertEqual(excluir, [])
            self.assertIn("meteorjson 3.13.0 está retirada (yanked) en PyPI", notas[0])
            self.assertIn("no se sustituye orjson", notas[0])

    def test_origen_distinto_o_ausente_no_sustituye_y_avisa(self):
        casos = (
            ("otro", pypi_meteorjson(origen="https://github.com/otro/meteorjson"),
             "https://github.com/otro/meteorjson"),
            ("ausente", pypi_meteorjson(origen=None), "—"),
        )
        for nombre, pypi, visto in casos:
            with self.subTest(nombre), en_idioma("es"), \
                    mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO), \
                    mock.patch.object(a, "_peticion", return_value=pypi):
                nuevos, excluir, notas = a.sustituir(["rapid-mlx==1.1.5"], LOCK_ORJSON)
            self.assertIsNone(nuevos)
            self.assertEqual(excluir, [])
            self.assertEqual(len(notas), 1)
            self.assertIn(
                f"el origen de meteorjson en PyPI ({visto}) no coincide con el revisado ({ORIGEN_METEORJSON})",
                notas[0],
            )
            self.assertIn("no se sustituye orjson", notas[0])

    def test_pypi_caido_o_roto_no_sustituye_y_lo_anota(self):
        for error in (URLError("sin PyPI"), ValueError("respuesta incompleta")):
            with self.subTest(error=type(error).__name__), en_idioma("es"), \
                    mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO), \
                    mock.patch.object(a, "_peticion", side_effect=error):
                nuevos, excluir, notas = a.sustituir(["rapid-mlx==1.1.5"], LOCK_ORJSON)
            self.assertIsNone(nuevos)
            self.assertEqual(excluir, [])
            self.assertEqual(len(notas), 1)
            self.assertIn("sin PyPI para meteorjson", notas[0])
            self.assertIn("no se sustituye orjson", notas[0])
            self.assertIn(str(error), notas[0])

    def test_respuesta_de_pypi_sin_releases_no_sustituye(self):
        with en_idioma("es"), mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO), \
                mock.patch.object(a, "_peticion", return_value={"releases": []}):
            nuevos, excluir, notas = a.sustituir(["rapid-mlx==1.1.5"], LOCK_ORJSON)
        self.assertIsNone(nuevos)
        self.assertEqual(excluir, [])
        self.assertIn("sin PyPI para meteorjson", notas[0])

    def test_sin_version_de_orjson_en_el_lock_fija_la_del_catalogo(self):
        with en_idioma("es"), \
                mock.patch.object(a, "avisos_lock", return_value=["orjson==3.13.0: PYSEC-2026-4403"]), \
                mock.patch.object(a, "_peticion", return_value=PYPI_METEORJSON):
            nuevos, excluir, notas = a.sustituir(["rapid-mlx==1.1.5"], "rapid-mlx==1.1.5\n")
        self.assertEqual(nuevos, ["rapid-mlx==1.1.5", "meteorjson[orjson]==3.13.0"])
        self.assertEqual(excluir, ["orjson"])
        self.assertNotIn("meteorjson[orjson]", nuevos)
        self.assertEqual(notas, ["orjson sustituido por meteorjson[orjson]==3.13.0"])

    def test_sustituir_con_urlopen_caido_no_lanza_y_anota_sin_osv(self):
        with en_idioma("es"), mock.patch.object(a.urllib.request, "urlopen", side_effect=URLError("sin red")):
            nuevos, excluir, notas = a.sustituir(["rapid-mlx==1.1.5"], LOCK_ORJSON)
        self.assertIsNone(nuevos)
        self.assertEqual(excluir, [])
        self.assertEqual(len(notas), 1)
        self.assertIn("sin OSV", notas[0])
        self.assertIn("sin red", notas[0])

    def test_sustituto_caduca_cuando_osv_no_avisa(self):
        with en_idioma("es"), mock.patch.object(a, "avisos_osv", return_value={}):
            self.assertEqual(a.sustituir(["rapid-mlx==1.1.5"], LOCK_ORJSON), (None, [], []))

    def test_motivos_del_sustituto_en_en_y_zh(self):
        escenarios = (
            ("no publicada", pypi_meteorjson(publicada=False), "isn’t published on PyPI", "未在 PyPI 发布"),
            ("retirada", pypi_meteorjson(yanked=True), "is yanked on PyPI", "已在 PyPI 撤回"),
            ("origen", pypi_meteorjson(origen="https://github.com/otro/meteorjson"),
             "doesn’t match the reviewed one", "与已审查的来源"),
            ("sin PyPI", None, "no PyPI data", "无法获取"),
        )
        for nombre, pypi, en_esperado, zh_esperado in escenarios:
            for codigo, esperado in (("en", en_esperado), ("zh-Hans", zh_esperado)):
                with self.subTest(nombre=nombre, codigo=codigo), en_idioma(codigo), \
                        mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO):
                    if pypi is None:
                        parche = mock.patch.object(a, "_peticion", side_effect=URLError("sin red"))
                    else:
                        parche = mock.patch.object(a, "_peticion", return_value=pypi)
                    with parche:
                        nuevos, excluir, notas = a.sustituir(["rapid-mlx==1.1.5"], LOCK_ORJSON)
                self.assertIsNone(nuevos)
                self.assertEqual(excluir, [])
                self.assertIn(esperado, notas[0])

    def test_paquete_sin_regla_no_se_sustituye(self):
        with en_idioma("es"), mock.patch.object(
                a, "avisos_osv", return_value={"rapid-mlx": [{"id": "PYSEC-2026-0001", "fuente": "OSV"}]}):
            self.assertEqual(a.sustituir(["rapid-mlx==1.1.5"], "rapid-mlx==1.1.5 \\\n    --hash=sha256:abc\n"),
                             (None, [], []))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class PruebasInstalacionEntorno(unittest.TestCase):
    """`_instalar_entorno` decide la sustitución sobre el lock resuelto y recompila una sola vez."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="avisos-entorno-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.etapa = os.path.join(self.tmp, "etapa")
        os.makedirs(self.etapa)
        self.motor = {"nombre": "motor-prueba", "binario": "bin/motor-prueba",
                      "origen": {"tipo": "pypi", "paquete": "motor-prueba"}}
        self.info = {"version": "1.0.0", "asset": "motor_prueba-1.0.0-py3-none-any.whl",
                     "sha256": SHA_MOTOR, "tam": 10, "corte": "2026-12-01T00:00:00Z",
                     "url": "https://files.pythonhosted.org/packages/motor_prueba-1.0.0-py3-none-any.whl"}

    def correr(self):
        ordenes = []

        def doble(orden, cwd=None, timeout=0):
            ordenes.append(orden)
            if "compile" in orden:
                destino = orden[orden.index("-o") + 1]
                if "--excludes" in orden:
                    contenido = (
                        f"motor-prueba==1.0.0 \\\n    --hash=sha256:{SHA_MOTOR}\n"
                        "meteorjson==3.13.0 \\\n    --hash=sha256:bbb\n"
                        "meteorjson-orjson==0.1.0 \\\n    --hash=sha256:ccc\n"
                    )
                else:
                    contenido = (
                        f"motor-prueba==1.0.0 \\\n    --hash=sha256:{SHA_MOTOR}\n"
                        "orjson==3.13.0 \\\n    --hash=sha256:abc\n"
                    )
                with open(destino, "w", encoding="utf-8") as f:
                    f.write(contenido)
            return ""

        return ordenes, doble

    def ejecutar(self, ordenes, doble):
        with en_idioma("es"), parches_motores.parchear(motores, "_correr", doble), \
                parches_motores.parchear(motores, "_uv", lambda: "/no-existe/uv-prueba"), \
                parches_motores.parchear(motores, "_descargar", lambda *args: None):
            return motores._instalar_entorno(self.motor, self.info, self.etapa)

    def test_sustituye_en_el_lock_resuelto_y_recompila_una_vez(self):
        ordenes, doble = self.correr()
        with en_idioma("es"), mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO), \
                mock.patch.object(a, "_peticion", return_value=PYPI_METEORJSON):
            resultado = self.ejecutar(ordenes, doble)
        compilaciones = [o for o in ordenes if "compile" in o]
        self.assertEqual(len(compilaciones), 2)
        self.assertNotIn("--excludes", compilaciones[0])
        self.assertIn("--excludes", compilaciones[1])
        excluye = compilaciones[1][compilaciones[1].index("--excludes") + 1]
        with open(excluye, encoding="utf-8") as f:
            self.assertEqual(f.read().splitlines(), ["orjson"])
        with open(compilaciones[1][-1], encoding="utf-8") as f:
            self.assertIn("meteorjson[orjson]==3.13.0", f.read())
        with open(os.path.join(self.etapa, "requisitos.lock"), encoding="utf-8") as f:
            lock = f.read()
        self.assertFalse([linea for linea in lock.splitlines() if linea.startswith("orjson==")])
        self.assertTrue([linea for linea in lock.splitlines() if linea.startswith("meteorjson==3.13.0")])
        self.assertNotIn("texto_lock", resultado)
        self.assertEqual(resultado["lock_sha256"], hashlib.sha256(lock.encode("utf-8")).hexdigest())
        self.assertIn("orjson sustituido por meteorjson[orjson]", resultado.get("aviso_seguridad", ""))

    def test_version_revisada_no_publicada_no_sustituye_y_lo_anota_en_el_resultado(self):
        ordenes, doble = self.correr()
        with en_idioma("es"), mock.patch.object(a, "avisos_osv", return_value=SIN_ARREGLO), \
                mock.patch.object(a, "_peticion", return_value=pypi_meteorjson(publicada=False)):
            resultado = self.ejecutar(ordenes, doble)
        compilaciones = [o for o in ordenes if "compile" in o]
        self.assertEqual(len(compilaciones), 1)
        self.assertNotIn("--excludes", compilaciones[0])
        with open(os.path.join(self.etapa, "requisitos.lock"), encoding="utf-8") as f:
            lock = f.read()
        self.assertIn("orjson==3.13.0", lock)
        self.assertNotIn("meteorjson", lock)
        self.assertIn("no está publicada", resultado.get("aviso_seguridad", ""))
        self.assertIn("no se sustituye orjson", resultado.get("aviso_seguridad", ""))

    def test_sin_red_no_sustituye_y_sigue_la_instalacion(self):
        ordenes, doble = self.correr()
        with en_idioma("es"), mock.patch.object(a.urllib.request, "urlopen", side_effect=URLError("sin red")):
            resultado = self.ejecutar(ordenes, doble)
        compilaciones = [o for o in ordenes if "compile" in o]
        self.assertEqual(len(compilaciones), 1)
        self.assertNotIn("--excludes", compilaciones[0])
        with open(os.path.join(self.etapa, "requisitos.lock"), encoding="utf-8") as f:
            self.assertIn("orjson==3.13.0", f.read())
        self.assertTrue([o for o in ordenes if "install" in o])
        self.assertIn("sin OSV", resultado.get("aviso_seguridad", ""))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class PruebasInstalarEnEtapa(unittest.TestCase):
    """`_instalar_en_etapa` lee el lock de la etapa y aplica la política antes de instalar."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="avisos-etapa-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.instalados = os.path.join(self.tmp, "motores-instalados.json")
        self.motor = {"nombre": "motor-prueba", "binario": "bin/motor-prueba", "descriptor": True,
                      "origen": {"tipo": "pypi", "paquete": "motor-prueba"}}
        self.info = {"version": "1.0.0", "sha256": SHA_MOTOR, "url": "https://ejemplo.invalido/motor"}

    def ejecutar(self, motor_sano, avisos_osv=None, aviso_entorno="", codigo_idioma="es", veto_aceptado=None):
        base = os.path.join(self.tmp, f"base-{motor_sano}-{codigo_idioma}")
        final = os.path.join(base, "1.0.0")
        etapa = final + ".incoming"
        os.makedirs(base)

        def entorno(motor, info, ruta, al_progreso=None):
            os.makedirs(os.path.join(ruta, "bin"), exist_ok=True)
            with open(os.path.join(ruta, "bin", "motor-prueba"), "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\n")
            with open(os.path.join(ruta, "requisitos.lock"), "w", encoding="utf-8") as f:
                f.write(LOCK_ORJSON)
            salida = {"commit": None, "corte": "2026-12-01T00:00:00Z", "lock_sha256": "x", "paquetes": 1}
            if aviso_entorno:
                salida["aviso_seguridad"] = aviso_entorno
            return salida

        parche_osv = (mock.patch.object(a, "avisos_osv", return_value=avisos_osv)
                      if isinstance(avisos_osv, dict) else
                      mock.patch.object(a, "avisos_osv", side_effect=avisos_osv))
        with en_idioma(codigo_idioma), parches_motores.parchear(motores, "INSTALADOS", self.instalados), \
                parches_motores.parchear(motores.avisos_seguridad, "detalles_de_avisos", lambda *_a: []), \
                parches_motores.parchear(motores, "_instalar_entorno", entorno), \
                parches_motores.parchear(motores, "_exigir_firma", lambda *args: None), \
                parches_motores.parchear(motores, "_ayuda", lambda *args: None), \
                parches_motores.parchear(motores, "_huella_destino", lambda *args: "huella"), \
                parches_motores.parchear(motores, "_activar", lambda *args, **kwargs: None), \
                parches_motores.parchear(motores, "_limpiar", lambda *args, **kwargs: None), \
                parches_motores.parchear(motores, "_meta_propio", lambda *args: None), \
                parches_motores.parchear(motores, "_canal_movil", lambda *args: False), \
                parches_motores.parchear(motores, "versiones_malas", lambda ident: set()), \
                parches_motores.parchear(motores, "candado_vetos", lambda: nullcontext()), \
                parches_motores.parchear(motores, "_asegurar_vetos", lambda: None), \
                parches_motores.parchear(motores, "instalado", lambda ident: motor_sano), \
                parche_osv:
            resultado = motores._instalar_en_etapa(
                "motor-prueba", self.motor, self.info, base, final, etapa,
                lambda ejecutable: ("ok", "humo"), None, True, veto_aceptado,
            )
        return resultado, final, etapa

    def instalados_json(self):
        with open(self.instalados, encoding="utf-8") as f:
            return json.load(f)

    def test_instalacion_nueva_anota_los_avisos_en_la_ficha(self):
        resultado, final, _ = self.ejecutar(False, SIN_ARREGLO)
        self.assertEqual(resultado["version"], "1.0.0")
        self.assertTrue(os.path.isdir(final))
        ficha = self.instalados_json()["motor-prueba"]
        self.assertEqual(ficha["avisos"], ["orjson==3.13.0: PYSEC-2026-4403"])

    def test_lo_que_la_persona_acepta_se_instala_aunque_anada_avisos(self):
        self.ejecutar(True, SIN_ARREGLO, veto_aceptado={"causa": "cve", "motivo": "aviso conocido", "cves": []})
        self.assertEqual(self.instalados_json()["motor-prueba"]["avisos"], ["orjson==3.13.0: PYSEC-2026-4403"])

    def test_aceptar_unos_avisos_no_acepta_los_que_no_se_vieron(self):
        aceptado = {"causa": "cve", "motivo": "aviso", "cves": ["PYSEC-2026-4403"]}
        self.ejecutar(True, SIN_ARREGLO, veto_aceptado=aceptado)
        self.assertEqual(self.instalados_json()["motor-prueba"]["avisos"], ["orjson==3.13.0: PYSEC-2026-4403"])
        self.setUp()
        with self.assertRaises(motores.AvisosSinArreglo) as capturado:
            self.ejecutar(True, SIN_ARREGLO, veto_aceptado={**aceptado, "cves": ["GHSA-otro"]})
        self.assertEqual(capturado.exception.avisos, ["orjson==3.13.0: PYSEC-2026-4403"])
        self.assertIn("PYSEC-2026-4403", str(capturado.exception))

    def test_actualizacion_con_aviso_sin_arreglo_no_instala(self):
        with self.assertRaises(motores.SinMotor) as capturado:
            self.ejecutar(True, SIN_ARREGLO)
        self.assertIn("motor-prueba 1.0.0: no hay versión corregida compatible", str(capturado.exception))
        self.assertFalse(os.path.exists(self.instalados))

    def test_bloqueo_y_motivo_se_localizan_en_en_y_zh(self):
        with self.assertRaises(motores.SinMotor) as en:
            self.ejecutar(True, SIN_ARREGLO, codigo_idioma="en")
        with self.assertRaises(motores.SinMotor) as zh:
            self.ejecutar(True, SIN_ARREGLO, codigo_idioma="zh-Hans")
        self.assertIn("motor-prueba 1.0.0: there is no compatible fixed version", str(en.exception))
        self.assertIn("motor-prueba 1.0.0：没有兼容的已修复版本", str(zh.exception))

    def test_sin_red_instala_y_anota_el_motivo_junto_con_el_del_entorno(self):
        resultado, final, _ = self.ejecutar(
            True, OSError("sin red"), aviso_entorno="orjson sustituido por meteorjson[orjson]",
        )
        self.assertEqual(resultado["version"], "1.0.0")
        self.assertTrue(os.path.isdir(final))
        ficha = self.instalados_json()["motor-prueba"]
        aviso = ficha["aviso_seguridad"]
        self.assertIn("orjson sustituido por meteorjson[orjson]", aviso)
        self.assertIn("sin OSV (sin red)", aviso)
        self.assertNotIn("avisos", ficha)
        self.assertNotIn("avisos_revision_s", ficha)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class PruebasEleccionSinAvisos(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="avisos-modalidad-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.ruta = os.path.join(self.tmp, "motores-instalados.json")

    def elegir(self, registro_instalados=None, preferencia=None, catalogo=None):
        if registro_instalados is not None:
            with open(self.ruta, "w", encoding="utf-8") as f:
                json.dump(registro_instalados, f)
        catalogo = catalogo or {"motor-a": {"nombre": "motor-a"}, "motor-b": {"nombre": "motor-b"}}
        with en_idioma("es"), parches_motores.parchear(motores, "INSTALADOS", self.ruta), \
                parches_motores.parchear(motores, "PREFERENCIA", preferencia or {"imagen": ["motor-a", "motor-b"]}), \
                parches_motores.parchear(motores, "registro", return_value=catalogo), \
                parches_motores.parchear(motores, "instalado", return_value=True), \
                parches_motores.parchear(motores, "_instalable_spec", return_value=True):
            return motores.para_modalidad("imagen")

    def test_prefiere_el_motor_sin_avisos(self):
        self.assertEqual(self.elegir({"motor-a": {"avisos": ["orjson==3.13.0: PYSEC-2026-4403"]},
                                      "motor-b": {}})["id"], "motor-b")

    def test_sin_avisos_conserva_el_orden_declarado(self):
        self.assertEqual(self.elegir({"motor-a": {"avisos": []}, "motor-b": {}})["id"], "motor-a")
        self.assertEqual(self.elegir({"motor-a": {}, "motor-b": {}})["id"], "motor-a")

    def test_empate_de_avisos_desempata_por_orden_declarado(self):
        self.assertEqual(self.elegir({"motor-a": {"avisos": ["aviso-1"]},
                                      "motor-b": {"avisos": ["aviso-2"]}})["id"], "motor-a")

    def test_registro_ausente_o_corrupto_no_rompe(self):
        self.assertEqual(self.elegir()["id"], "motor-a")
        with open(self.ruta, "w", encoding="utf-8") as f:
            f.write("{no es json")
        self.assertEqual(self.elegir()["id"], "motor-a")

    def test_splash_no_se_penaliza_por_sus_avisos(self):
        resultado = self.elegir(
            {"splash": {"avisos": ["pillow==13.0.0: GHSA-rr9w-vmjp-9cg9"]}},
            preferencia={"imagen": ["splash", "motor-b"]},
            catalogo={"splash": {"nombre": "Splash"}, "motor-b": {"nombre": "motor-b"}},
        )
        self.assertEqual(resultado["id"], "splash")

    def test_volver_de_una_retirada_borra_avisos_detalle_y_revision(self):
        ruta = os.path.join(self.tmp, "instalados-retirada.json")
        with open(ruta, "w", encoding="utf-8") as f:
            json.dump({"mflux": {"version": "0.25.0", "avisos": ["x"], "avisos_detalle": [{"a": 1}],
                                   "avisos_revision_s": 5, "sha256": "abc", "otro": "se queda"}}, f)
        with parches_motores.parchear(motores, "INSTALADOS", ruta):
            motores._anotar_vuelta("mflux", "0.24.0")
        with open(ruta, encoding="utf-8") as f:
            ficha = json.load(f)["mflux"]
        self.assertEqual(ficha, {"version": "0.24.0", "otro": "se queda"})


class PruebasEstadoSistemaAvisos(unittest.TestCase):
    def llamar(self, instalados, codigo):
        registro = {
            "mflux": {"nombre": "MFLUX", "tipo": "imagen", "gestion": "registro"},
            "splash": {"nombre": "Splash", "tipo": "imagen", "gestion": "actualizador"},
        }
        with en_idioma(codigo):
            salida = estado_sistema.motores(
                registro=lambda: registro,
                versiones=lambda: {},
                estados=lambda: {},
                instalados=lambda: instalados,
                version_instalada=lambda ident: None,
                version_en_disco=lambda ident: None,
                catalogo=lambda: {},
                ahora=lambda: "2026-12-26T10:00:00+00:00",
                bloqueados=lambda: {},
                leer_origen=lambda spec, instalada=None: None,
                registro_runtimes=lambda: [],
                lmstudio=lambda: {"instalado": False},
            )
        return {fila["id"]: fila["avisos_seguridad"] for fila in salida["motores"]}

    def test_motores_devuelve_los_avisos_localizados_por_el_backend(self):
        ficha = {"sha256": "a" * 64, "avisos": ["pillow==13.0.0: GHSA-rr9w-vmjp-9cg9"],
                 "avisos_detalle": [{"paquete": "pillow", "version": "13.0.0", "id": "GHSA-rr9w-vmjp-9cg9",
                                     "cve": "CVE-2026-137940", "gravedad": "moderate", "corregidos": [],
                                     "resumen": "Pillow: ImageMath"}]}
        datos = {"mflux": ficha, "splash": ficha}
        es = self.llamar(datos, "es")
        self.assertTrue(es["mflux"][0].startswith("pillow 13.0.0 · CVE-2026-137940\nRiesgo: moderado."))
        self.assertIn("No hay una versión corregida publicada.", es["mflux"][0])
        self.assertIn("Qué tienes que hacer: nada.", es["mflux"][0])
        self.assertIn("mantiene Splash funcionando y sigue con sus actualizaciones; el aviso no lo frena.",
                      es["splash"][0])
        en = self.llamar(datos, "en")
        self.assertIn("Risk: moderate. Pillow: ImageMath", en["mflux"][0])
        self.assertIn("What Brida does: keeps MFLUX running", en["mflux"][0])
        self.assertIn("What you need to do: nothing.", en["mflux"][0])
        zh = self.llamar(datos, "zh-Hans")
        self.assertIn("风险：中等。Pillow: ImageMath", zh["mflux"][0])
        self.assertIn("你需要做什么：无需操作。", zh["mflux"][0])

    def test_motores_usan_el_texto_guardado_si_no_hay_ficha_detallada(self):
        datos = {"mflux": {"avisos": ["orjson==3.13.0: PYSEC-2026-4403"]}}
        self.assertEqual(self.llamar(datos, "en")["mflux"], ["orjson==3.13.0: PYSEC-2026-4403"])
        self.assertEqual(self.llamar({"mflux": {"avisos": [], "avisos_detalle": []}}, "es")["mflux"], [])


if __name__ == "__main__":
    unittest.main()
