"""Idioma por orden, precedencia del locale y motivos traducibles de motores."""

import locale
import os
import unittest
from unittest import mock

from gestor_modelos import app_api, descargas, idioma, motores
from gestor_modelos.pruebas import _parches_motores as parches_motores


class TestResolutorIdioma(unittest.TestCase):
    def motivo_motor(self, modalidad="imagen", instalable=True):
        registro = {"motor-prueba": {"nombre": "motor-prueba"}}
        with parches_motores.parchear(motores, "PREFERENCIA", {modalidad: ["motor-prueba"]}), \
                parches_motores.parchear(motores, "registro", return_value=registro), \
                parches_motores.parchear(motores, "instalado", return_value=False), \
                parches_motores.parchear(motores, "_instalable_spec", return_value=instalable):
            return motores.para_modalidad(modalidad)["motivo"]

    def test_orden_es_prevalece_sobre_entorno_en(self):
        entorno = {"BRIDA_IDIOMA_ORDEN": "es", "LC_ALL": "en_US.UTF-8",
                   "LC_MESSAGES": "en_US.UTF-8", "LANG": "en_US.UTF-8"}
        with mock.patch.dict(os.environ, entorno, clear=True):
            self.assertEqual(self.motivo_motor(),
                             "ningún motor de imagen instalado; el preferido es motor-prueba")

    def test_sin_orden_usa_locale_y_orden_desconocida_cae_al_entorno(self):
        with mock.patch.dict(os.environ, {"LC_ALL": "en_US.UTF-8", "LANG": "es_ES.UTF-8"}, clear=True):
            self.assertEqual(self.motivo_motor(),
                             "no image engine is installed; the preferred choice is motor-prueba")
        with mock.patch.dict(os.environ, {"LC_MESSAGES": "en_US.UTF-8", "LANG": "es_ES.UTF-8"}, clear=True):
            self.assertEqual(self.motivo_motor(),
                             "no image engine is installed; the preferred choice is motor-prueba")
        with mock.patch.dict(os.environ, {"LANG": "en_US.UTF-8"}, clear=True):
            self.assertEqual(self.motivo_motor(),
                             "no image engine is installed; the preferred choice is motor-prueba")
        with mock.patch.dict(os.environ, {"LC_ALL": "fr_FR.UTF-8", "LC_MESSAGES": "en_US.UTF-8"}, clear=True):
            self.assertEqual(self.motivo_motor(),
                             "no image engine is installed; the preferred choice is motor-prueba")
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "fr", "LANG": "en_US.UTF-8"}, clear=True):
            self.assertEqual(self.motivo_motor(),
                             "no image engine is installed; the preferred choice is motor-prueba")
        with mock.patch.dict(os.environ, {
            "BRIDA_IDIOMA_ORDEN": "fr", "LC_ALL": "fr_FR.UTF-8", "LANG": "es_ES.UTF-8",
        }, clear=True):
            self.assertEqual(self.motivo_motor(),
                             "ningún motor de imagen instalado; el preferido es motor-prueba")
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "fr"}, clear=True), \
                mock.patch.object(locale, "getlocale", return_value=("en_US", "UTF-8")):
            self.assertEqual(idioma.resolver(), "en")
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "fr"}, clear=True), \
                mock.patch.object(locale, "getlocale", return_value=("C", "UTF-8")):
            self.assertEqual(idioma.resolver(), "es")

    def test_chino_simplificado_y_locale_del_sistema(self):
        self.assertEqual(idioma.resolver({"BRIDA_IDIOMA_ORDEN": "zh-Hans", "LANG": "es_ES.UTF-8"}), "zh-Hans")
        self.assertEqual(idioma.resolver({"LC_ALL": "zh_CN.UTF-8", "LC_MESSAGES": "en_US.UTF-8"}), "zh-Hans")
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "zh-Hans"}, clear=True):
            self.assertEqual(self.motivo_motor(), "尚未安装图像引擎；首选引擎是motor-prueba")
        with mock.patch.dict(os.environ, {}, clear=True), \
                mock.patch.object(locale, "getlocale", return_value=("en_US", "UTF-8")):
            self.assertEqual(idioma.resolver(), "en")
            self.assertEqual(self.motivo_motor(),
                             "no image engine is installed; the preferred choice is motor-prueba")
        with mock.patch.dict(os.environ, {}, clear=True), \
                mock.patch.object(locale, "getlocale", return_value=("C", "UTF-8")):
            self.assertEqual(idioma.resolver(), "es")
            self.assertEqual(self.motivo_motor(),
                             "ningún motor de imagen instalado; el preferido es motor-prueba")

    def test_sufijo_de_instalacion_tambien_se_localiza(self):
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}, clear=True):
            self.assertTrue(self.motivo_motor(instalable=False).endswith(
                " y todavía no se puede instalar desde el gestor"))
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "en"}, clear=True):
            self.assertTrue(self.motivo_motor(instalable=False).endswith(
                " and it can’t yet be installed through the manager"))
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "zh-Hans"}, clear=True):
            self.assertTrue(self.motivo_motor(instalable=False).endswith("，暂时无法通过管理器安装"))

    def test_sin_candidatos_localiza_el_motivo(self):
        with parches_motores.parchear(motores, "PREFERENCIA", {"imagen": []}):
            with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "en"}, clear=True):
                self.assertEqual(motores.para_modalidad("imagen")["motivo"],
                                 "there is no engine for image yet")
            with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "zh-Hans"}, clear=True):
                self.assertEqual(motores.para_modalidad("imagen")["motivo"], "暂时没有可用于图像的引擎")

    def test_los_motivos_de_un_cuerpo_rechazado_estan_en_los_tres_idiomas(self):
        esperados = {
            "cuerpo_grande": {
                "es": "el cuerpo de la petición supera el tamaño máximo admitido",
                "en": "the request body exceeds the maximum allowed size",
                "zh-Hans": "请求体超过允许的最大大小",
            },
            "cuerpo_transferencia": {
                "es": "Brida solo admite Transfer-Encoding: chunked",
                "en": "Brida only supports Transfer-Encoding: chunked",
                "zh-Hans": "Brida 仅支持 Transfer-Encoding: chunked",
            },
        }
        for clave, textos in esperados.items():
            for codigo, texto in textos.items():
                with self.subTest(clave=clave, codigo=codigo):
                    self.assertEqual(idioma.texto(clave, codigo=codigo), texto)

    def test_api_de_planificacion_devuelve_motivo_localizado(self):
        class PreparadorSinMotor:
            @staticmethod
            def preparar(_entrada):
                raise descargas.SinMotorModalidad("imagen", "el formato no tiene motor instalable")

        registro = {"motor-prueba": {"nombre": "motor-prueba"}}
        with parches_motores.parchear(motores, "PREFERENCIA", {"imagen": ["motor-prueba"]}), \
                parches_motores.parchear(motores, "registro", return_value=registro), \
                parches_motores.parchear(motores, "instalado", return_value=False), \
                parches_motores.parchear(motores, "_instalable_spec", return_value=True), \
                mock.patch.dict(os.environ, {
                    "BRIDA_IDIOMA_ORDEN": "es",
                    "LC_ALL": "en_US.UTF-8",
                    "LC_MESSAGES": "en_US.UTF-8",
                    "LANG": "en_US.UTF-8",
                }, clear=True):
            resultado = app_api.planificar(
                {"origen": "hf", "repo": "ejemplo/modelo"}, api=PreparadorSinMotor
            )

        self.assertEqual(resultado["estado"], "no_disponible")
        self.assertEqual(resultado["error"]["mensaje"], "el formato no tiene motor instalable")
        self.assertEqual(resultado["motor"]["motivo"],
                         "ningún motor de imagen instalado; el preferido es motor-prueba")
