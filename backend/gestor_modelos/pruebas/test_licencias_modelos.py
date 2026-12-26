# portabilidad: fixture sintético — región, preferencias y licencias inventadas en una carpeta temporal
"""Licencias con restricciones, su texto en tres idiomas y la región del sistema que decide si se recomienda."""
from __future__ import annotations

import copy
import os
import plistlib
import re
import tempfile
import unittest
from unittest import mock

from gestor_modelos import autoaprovision_catalogo as cat
from gestor_modelos import catalogo_magnitude, generar, hf, idioma, licencias_modelos, lotes, motores

H3 = "minimax-h3-community-license-agreement"


class TestRestricciones(unittest.TestCase):
    def test_cada_condicion_y_su_region_se_explican_en_los_tres_idiomas(self):
        claves = {r["texto"] for r in licencias_modelos.RESTRICCIONES.values()} | {
            "licencia_region_explicacion", "licencia_region_excluida", "licencia_region_permitida",
            "licencia_region_desconocida", "licencia_no_permitida_region",
        }
        for clave in claves:
            textos = idioma._TEXTOS[clave]
            self.assertEqual(set(textos), {"es", "en", "zh-Hans"}, clave)
            self.assertTrue(all(v.strip() for v in textos.values()), clave)
            huecos = {codigo: set(re.findall(r"\{[^{}]+\}", texto)) for codigo, texto in textos.items()}
            self.assertEqual(huecos["es"], huecos["en"], clave)
            self.assertEqual(huecos["es"], huecos["zh-Hans"], clave)
        self.assertNotIn("licencia_no_permitida_region_desconocida", idioma._TEXTOS)
        for texto in idioma._TEXTOS["licencia_region_desconocida"].values():
            self.assertIn("{licencia}", texto)

    def test_los_textos_dicen_lo_que_dice_cada_licencia_en_los_tres_idiomas(self):
        casos = {
            "licencia_minimax_h3": {
                "es": ["Unión Europea", "más de 20 millones", "por escrito", "destacada", "resultados", "mejorar",
                       "productos o servicios comerciales", "salvo MiniMax H3 o sus Model Derivatives"],
                "en": ["European Union", "USD 20 million", "prior written", "prominently", "outputs", "improve",
                       "commercial products or services", "except MiniMax H3 or its Model Derivatives"],
                "zh-Hans": ["欧盟", "2000 万", "书面", "显著", "输出", "改进", "商业产品或服务", "MiniMax H3 或其 Model Derivatives 除外"],
            },
            "licencia_qwen_research": {
                "es": ["no comercial", "model-business@notice.qwencloud.com", "otros países o regiones",
                       "Built with Qwen", "Improved using Qwen"],
                "en": ["non-commercial", "model-business@notice.qwencloud.com", "other countries or regions",
                       "Built with Qwen", "Improved using Qwen"],
                "zh-Hans": ["非商业", "model-business@notice.qwencloud.com", "其他国家和地区",
                            "Built with Qwen", "Improved using Qwen"],
            },
            "licencia_qwen_community_1_0": {
                "es": ["no es Apache-2.0", "más de 100 millones", "más de 20 millones", "destacada",
                       "nombre del modelo correspondiente", "AI Work Assistant", "MaaS", "afiliadas", "uso interno",
                       "asistentes de otros dominios", "no haga accesibles a terceros"],
                "en": ["not Apache-2.0", "Above 100 million", "above USD 20 million", "prominently",
                       "respective model name", "AI Work Assistant", "MaaS", "affiliates", "Internal use",
                       "assistants for other domains", "available to any third party"],
                "zh-Hans": ["并非 Apache-2.0", "超过 1 亿", "超过 2000 万", "显著",
                            "相应模型名称", "AI Work Assistant", "MaaS", "附属机构", "内部使用",
                            "其他领域的助手", "不得使第三方"],
            },
            "licencia_tencent_hy": {
                "es": ["Apache 2.0", "50 millones", "12 meses consecutivos", "100 millones", "MaaS",
                       "exclusivamente interno", "negocio MaaS", "sus salidas"],
                "en": ["Apache 2.0", "USD 50 million", "12 consecutive months", "100 million", "MaaS",
                       "exclusively internal", "MaaS business", "outputs are made available"],
                "zh-Hans": ["Apache 2.0", "5000 万", "连续 12 个月", "1 亿", "MaaS", "仅限内部使用",
                            "经营 MaaS 业务", "其输出"],
            },
            "licencia_minimax_music3": {
                "es": ["destacada", "interfaz de usuario", "20 millones", "por escrito", "afiliadas", "resultados",
                       "operador", "salvaguardas"],
                "en": ["prominently", "user interface", "USD 20 million", "prior written", "affiliates", "outputs",
                       "operator", "safeguards"],
                "zh-Hans": ["显著", "用户界面", "2000 万", "书面", "附属机构", "输出", "运营者", "保障措施"],
            },
        }
        for clave, por_idioma in casos.items():
            for codigo, piezas in por_idioma.items():
                texto = idioma._TEXTOS[clave][codigo]
                for pieza in piezas:
                    self.assertIn(pieza, texto, f"{clave}/{codigo}: {pieza}")
        for codigo in idioma.IDIOMAS:
            self.assertNotIn("Qwen3.8 Flash Next", idioma._TEXTOS["licencia_qwen_community_1_0"][codigo])
        self.assertNotIn("controles de contenido", idioma._TEXTOS["licencia_minimax_music3"]["es"])
        self.assertNotIn("content controls", idioma._TEXTOS["licencia_minimax_music3"]["en"])
        self.assertNotIn("内容控制", idioma._TEXTOS["licencia_minimax_music3"]["zh-Hans"])

    def test_la_region_sale_del_ajuste_del_sistema_sin_red(self):
        with tempfile.TemporaryDirectory() as casa:
            carpeta = os.path.join(casa, "Library", "Preferences")
            os.makedirs(carpeta)
            with open(os.path.join(carpeta, ".GlobalPreferences.plist"), "wb") as archivo:
                plistlib.dump({"AppleLocale": "es_ES"}, archivo)
            with mock.patch.object(licencias_modelos.os.path, "expanduser",
                                   side_effect=lambda ruta: ruta.replace("~", casa)):
                self.assertEqual(licencias_modelos.region_del_sistema(entorno={}), "ES")
                self.assertEqual(licencias_modelos.region_del_sistema(entorno={"BRIDA_REGION": "en_GB"}), "GB")
                with mock.patch.dict(os.environ, {"BRIDA_REGION": "MX"}):
                    self.assertEqual(licencias_modelos.region_del_sistema(), "ES")
                self.assertEqual(licencias_modelos.region_del_sistema(entorno={"BRIDA_REGION": "   "}), "ES")
                self.assertIsNone(licencias_modelos.region_del_sistema(entorno={"BRIDA_REGION": "invalid"}))
        with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value=None):
            self.assertIsNone(licencias_modelos.region_del_sistema(entorno={}))

    def test_el_locale_interpreta_la_region_personalizada(self):
        self.assertEqual(licencias_modelos._region_de_locale("en_US@rg=eszzzz"), "ES")
        self.assertEqual(licencias_modelos._region_de_locale("en_US@rg=mxzzzz"), "MX")
        self.assertEqual(licencias_modelos._region_de_locale("en@rg=eszzzz"), "ES")
        self.assertEqual(licencias_modelos._region_de_locale("en_US@currency=USD"), "US")
        self.assertEqual(licencias_modelos._region_de_locale("es_ES"), "ES")
        self.assertIsNone(licencias_modelos._region_de_locale("es-419"))
        self.assertIsNone(licencias_modelos._region_de_locale(""))
        self.assertEqual(licencias_modelos._region_de_locale("en_US@rg=es"), "ES")
        self.assertEqual(licencias_modelos._region_de_locale("en_US@currency=USD;rg=mxzzzz"), "MX")
        self.assertIsNone(licencias_modelos._region_de_locale("en_US@rg=zzzz"))
        self.assertIsNone(licencias_modelos._region_de_locale("en_US@rg=419zzzz"))
        self.assertIsNone(licencias_modelos._region_de_locale("en_US@rg=419"))
        with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value=None):
            self.assertIsNone(licencias_modelos.permitido_en_region(
                "minimax-h3-community-license-agreement", entorno={"BRIDA_REGION": "en_US@rg=zzzz"}))

    def test_minimax_h3_queda_excluido_en_su_territorio_y_no_en_el_resto(self):
        for region in ("ES", "FR", "DE", "GB", "KR", "US"):
            self.assertFalse(licencias_modelos.permitido_en_region(H3, region=region), region)
        for region in ("MX", "AR", "CN", "JP", "CH", "BR"):
            self.assertTrue(licencias_modelos.permitido_en_region(H3, region=region), region)
        with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value=None):
            self.assertIsNone(licencias_modelos.permitido_en_region(H3, entorno={}))
            self.assertIsNone(licencias_modelos.motivo_no_recomendado(H3, entorno={}))
            aviso = licencias_modelos.aviso_region_incierta(H3, codigo="es", entorno={})
            self.assertIn("no la da por permitida", aviso)
            self.assertIn("MiniMax H3 Community License Agreement", aviso)
            self.assertIsNone(licencias_modelos.aviso_region_incierta("apache-2.0", codigo="es", entorno={}))
        self.assertIsNone(licencias_modelos.motivo_no_recomendado(H3, region="MX"))
        motivo = licencias_modelos.motivo_no_recomendado(H3, region="ES", codigo="es")
        self.assertIn("MiniMax H3", motivo)
        self.assertIn("ES", motivo)

    def test_la_ficha_dice_la_restriccion_y_si_esta_region_vale(self):
        for codigo in ("es", "en", "zh-Hans"):
            ficha = licencias_modelos.ficha(H3, region="ES", codigo=codigo)
            self.assertFalse(ficha["permitido_en_region"])
            self.assertIn("ES", ficha["aviso"])
            self.assertTrue(ficha["explicacion_region"])
            self.assertEqual({"ES", "GB", "KR", "US"} <= set(ficha["territorios_excluidos"]), True)
            self.assertIn(ficha["explicacion_region"], ficha["aviso"])
            self.assertTrue(ficha["aviso"].startswith(idioma._TEXTOS["licencia_minimax_h3"][codigo]))
        with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value=None):
            desconocida = licencias_modelos.ficha(H3, codigo="es")
        self.assertIsNone(desconocida["permitido_en_region"])
        self.assertIn("no la da por permitida", desconocida["aviso"])
        self.assertIn("MiniMax H3 Community License Agreement", desconocida["aviso"])
        qwen = licencias_modelos.ficha("qwen-research", region="ES", codigo="es")
        self.assertEqual(qwen["uso_comercial"], "no")
        self.assertIn("no comercial", qwen["aviso"])
        comunidad = licencias_modelos.ficha("qwen-community-1.0", region="MX", codigo="en")
        self.assertIn("Qwen Community License 1.0", comunidad["aviso"])
        hy = licencias_modelos.ficha("tencent-hy-license", region="MX", codigo="zh-Hans")
        self.assertIn("Tencent Hy", hy["aviso"])
        self.assertIsNone(licencias_modelos.ficha("apache-2.0", region="ES")["aviso"])

    def test_la_licencia_real_llega_donde_hugging_face_solo_dice_other_y_se_sabe_de_donde_salio(self):
        self.assertEqual(hf._licencia({"cardData": {"license": "other", "license_name": "qwen-research"}}), "qwen-research")
        self.assertEqual(hf._licencia({"cardData": {"license": "other", "license_name": H3}}), H3)
        self.assertEqual(hf._licencia({"cardData": {"license": "apache-2.0", "license_name": "otra"}}), "apache-2.0")
        self.assertEqual(hf._licencia({"cardData": {}}), None)
        self.assertEqual(hf._licencia_con_fuente({"cardData": {"license": "other", "license_name": "qwen-research"}}),
                         ("qwen-research", "cardData.license_name"))
        self.assertEqual(hf._licencia_con_fuente({"cardData": {"license": "apache-2.0", "license_name": "otra"}}),
                         ("apache-2.0", "cardData.license"))
        self.assertEqual(hf._licencia_con_fuente({"cardData": {}, "tags": ["license:mit"]}), ("mit", "tags.license"))
        self.assertEqual(hf._licencia_con_fuente({"cardData": {}}), (None, None))
        datos = {"id": "org/prueba", "sha": "a" * 40, "siblings": [],
                 "cardData": {"license": "other", "license_name": "qwen-community-1.0"}, "tags": ["license:other"]}
        with mock.patch.object(hf, "_json", return_value=datos):
            info = hf.info_modelo("org/prueba")
        self.assertEqual((info["licencia"], info["licencia_fuente"]),
                         ("qwen-community-1.0", "cardData.license_name"))

    def test_los_datos_y_plantillas_llevan_la_licencia_corregida(self):
        self.assertEqual(catalogo_magnitude.modelo("qwen3.8-flash-next")["licencia"], "qwen-community-1.0")
        self.assertEqual(catalogo_magnitude.modelo("hy4-flash")["licencia"], "tencent-hy-license")
        peso = motores.registro()["magnitude"]["pesos"][0]
        self.assertEqual(peso["licencia"], "qwen-community-1.0")
        self.assertEqual(peso["licencia_origen"], "Qwen/Qwen3.8-Flash-Next")
        plantillas = {p["id"]: p for p in generar.plantillas().values()}
        for ident in ("h3-t2v", "h3-i2v", "h3-fl2va", "h3-txt2img"):
            lic = plantillas[ident]["modelo_oficial"]["licencia"]
            self.assertEqual(lic["nombre"], "MiniMax H3 Community License Agreement", ident)
            self.assertEqual(lic["uso_comercial"], "con_limite", ident)
            self.assertTrue(lic["url"].startswith("https://huggingface.co/MiniMaxAI/MiniMax-H3/"), ident)
        qwen = plantillas["qwen-image21-txt2img"]["modelo_oficial"]["licencia"]
        self.assertEqual((qwen["nombre"], qwen["uso_comercial"]), ("Qwen Research License", "no"))
        self.assertTrue(qwen["url"].startswith("https://huggingface.co/Qwen/Qwen-Image-2.1/"))

    def test_los_repos_que_heredan_licencia_se_reconocen_aunque_la_ficha_diga_apache_o_nada(self):
        self.assertEqual(licencias_modelos.clave("apache-2.0", "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF"),
                         "qwen-community-1.0")
        self.assertEqual(licencias_modelos.clave(None, "MiniMaxAI/MiniMax-Music3"),
                         "minimax-music3-community-license")
        ist = licencias_modelos.ficha("apache-2.0", repo="ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF",
                                      region="ES", codigo="es")
        self.assertEqual(ist["clave"], "qwen-community-1.0")
        self.assertIn("Licencia comunitaria 1.0 de Qwen", ist["aviso"])
        self.assertTrue(ist["permitido_en_region"])
        music3 = licencias_modelos.ficha(None, repo="MiniMaxAI/MiniMax-Music3", region="ES", codigo="es")
        self.assertEqual(music3["clave"], "minimax-music3-community-license")
        self.assertIn("MiniMax-Music3", music3["aviso"])

    def test_un_lote_con_restriccion_la_ensena_antes_de_descargar(self):
        condicion_h3 = {"repo": "MiniMaxAI/MiniMax-H3", "licencia": "MiniMax H3 Community License Agreement",
                        "url": "https://huggingface.co/MiniMaxAI/MiniMax-H3/blob/main/LICENSE",
                        "uso_comercial": "con_limite", "acceso": False}
        with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value="ES"):
            condicion = lotes._con_restriccion(condicion_h3)
        self.assertFalse(condicion["permitido_en_region"])
        self.assertIn("ES", condicion["aviso"])
        self.assertIn("ES", condicion["territorios_excluidos"])
        with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value=None):
            incierta = lotes._con_restriccion(condicion_h3)
        self.assertIsNone(incierta["permitido_en_region"])
        self.assertIsNone(incierta["region"])
        self.assertTrue(any(fragmento in incierta["aviso"].lower()
                            for fragmento in ("no se pudo leer", "could not be read", "无法读取")))
        normal = {"repo": "x/y", "licencia": "MIT", "url": "https://huggingface.co/x/y", "uso_comercial": "libre",
                  "acceso": False}
        self.assertEqual(lotes._con_restriccion(normal), normal)

    def test_la_puesta_en_marcha_no_recomienda_en_region_excluida_y_avisa_si_no_se_sabe(self):
        datos = copy.deepcopy(cat.cargar())
        video = next(c for c in datos["candidatos"] if c["id"] == "video-wan22-5b")
        video["licencia"] = {"identificador": H3, "nombre": "MiniMax H3 Community License Agreement",
                             "url": "https://huggingface.co/MiniMaxAI/MiniMax-H3/blob/main/LICENSE",
                             "consentimiento": "ninguno"}
        with mock.patch.object(cat, "_leer", return_value=datos):
            with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value="ES"):
                excluido = cat.elegir(64, ("video",))["video"]
            with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value="MX"):
                permitido = cat.elegir(64, ("video",))["video"]
            with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value=None):
                incierto = cat.elegir(64, ("video",))["video"]
        self.assertEqual((excluido["candidato"], excluido["motivo"]), (None, "no_permitida_en_region"))
        self.assertEqual(permitido["candidato"]["id"], "video-wan22-5b")
        self.assertEqual((incierto["candidato"]["id"], incierto["motivo"]), ("video-wan22-5b", None))


if __name__ == "__main__":
    unittest.main()
