"""Un motor fijado explica por qué lo está; los demás siguen la última versión estable de su canal."""

import copy
import json
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import estado_sistema, idioma, instalar_motor, motores
from gestor_modelos.pruebas import _parches_motores as parches_motores

REAL = json.loads((Path(motores.__file__).with_name("motores.json")).read_text(encoding="utf-8"))
REAL = {k: v for k, v in REAL.items() if isinstance(v, dict)}
MOTIVO = {"es": "El proyecto no publica versiones, solo una rama.",
          "en": "The project publishes no versions, only a branch.",
          "zh": "该项目不发布版本，只有一个持续更新的开发分支可用。"}
FIJACION = {"motivo": MOTIVO, "desde": "2026-12-22", "condicion": "Cuando publique una versión estable.",
            "responsable": "mantenimiento de motores"}


def rueda(paquete: str, version: str, sha: str) -> dict:
    nombre = f"{paquete.replace('-', '_')}-{version}-py3-none-any.whl"
    return {"packagetype": "bdist_wheel", "filename": nombre, "digests": {"sha256": sha}, "size": 10,
            "url": f"https://files.pythonhosted.org/packages/aa/{nombre}", "upload_time_iso_8601": "2026-12-21T00:00:00Z"}


class TestMotivoDeFijacion(unittest.TestCase):
    def entrada(self, **origen):
        return {"m": {"nombre": "Motor", "gestion": "registro",
                      "origen": {"tipo": "github-commit", "repo": "a/b", "commit": "a" * 40, "canal": "fijada", **origen}}}

    def test_un_commit_fijado_sin_motivo_no_pasa_el_esquema(self):
        with self.assertRaisesRegex(motores.SinMotor, "fijacion"):
            motores.esquema("m", self.entrada())
        for mal in ({"motivo": "porque sí"}, {**FIJACION, "desde": "2026-02-30"}, {**FIJACION, "condicion": "x"},
                    {**FIJACION, "motivo": {**MOTIVO, "en": ""}}, {**FIJACION, "motivo": {"es": MOTIVO["es"]}}):
            with self.subTest(mal=mal), self.assertRaises(motores.SinMotor):
                motores.esquema("m", self.entrada(fijacion=mal))
        self.assertEqual(motores.esquema("m", self.entrada(fijacion=FIJACION))["fijacion"]["condicion"],
                         FIJACION["condicion"])

    def test_un_motor_que_sigue_su_canal_no_declara_fijacion(self):
        cat = self.entrada(fijacion=FIJACION)
        cat["m"]["origen"] |= {"tipo": "pypi", "canal": "ultima-estable-verificada", "ultima_verificada": "1.0.0"}
        with self.assertRaises(motores.SinMotor):
            motores.esquema("m", cat)

    def test_todos_los_motores_del_registro_siguen_su_canal_o_explican_por_que_no(self):
        fijados = {}
        for ident, m in REAL.items():
            with self.subTest(ident=ident):
                motores.esquema(ident, REAL)
                if motores.esta_fijado(m):
                    fijados[ident] = motores.motivo_fijacion(m)
                    self.assertTrue(fijados[ident] or m.get("bloqueo") or m.get("retirado"))
                else:
                    self.assertIsNone(motores.motivo_fijacion(m))
        self.assertIn("trellis-silicon", fijados)
        for ident in ("rapid-mlx", "mlx-vlm", "parakeet-mlx", "sd-cpp", "haru-mlx"):
            self.assertNotIn(ident, fijados)

    def test_un_motor_retirado_no_se_ofrece_para_instalaciones_nuevas(self):
        cat = {"x": {"nombre": "X", "gestion": "registro", "retirado": True, "origen": {"tipo": "github-release"}}}
        self.assertFalse(motores.instalable("x", cat))
        self.assertIn("retirado", motores.motivo_no_instalable("x", cat))

    def test_la_ficha_ensena_el_motivo_en_el_idioma_de_la_persona(self):
        for codigo, clave in (("es", "es"), ("en", "en"), ("zh-Hans", "zh")):
            with mock.patch.object(idioma, "resolver", return_value=codigo):
                filas = {f["id"]: f for f in estado_sistema.motores()["motores"]}
                esperado = REAL["trellis-silicon"]["origen"]["fijacion"]["motivo"][clave]
                self.assertEqual(filas["trellis-silicon"]["motivo_fijacion"], esperado)
                self.assertIsNone(filas["rapid-mlx"]["motivo_fijacion"])


class TestUltimaEstable(unittest.TestCase):
    def test_pypi_ofrece_la_ultima_aunque_el_registro_guarde_la_huella_de_la_verificada(self):
        for ident in ("rapid-mlx", "mlx-vlm", "parakeet-mlx", "magenta-rt"):
            m = REAL[ident]
            o = m["origen"]
            verificada, nueva = o["ultima_verificada"], "99.0.0"
            releases = {verificada: [rueda(o["paquete"], verificada, o["sha256_rueda"])],
                        nueva: [rueda(o["paquete"], nueva, "b" * 64)]}
            with (self.subTest(ident=ident),
                  parches_motores.parchear(motores, "_get_json", return_value={"info": {}, "releases": releases})):
                info = motores.ultima_version(ident, malos=set())
                self.assertEqual((info["version"], info["sha256"]), (nueva, "b" * 64))
                self.assertEqual(motores._digest_esperado_pypi(m, o, info), "b" * 64)
                # La versión cuya huella sí consta no admite otra.
                with self.assertRaises(motores.SinMotor):
                    motores._digest_esperado_pypi(m, o, {"version": verificada, "sha256": "c" * 64})

    def test_la_propuesta_de_rapid_mlx_acepta_la_ultima_y_conserva_su_atestacion(self):
        self.assertTrue(instalar_motor._rapid_mlx_registro(REAL["rapid-mlx"]))
        sin = copy.deepcopy(REAL["rapid-mlx"])
        del sin["origen"]["attestacion_pep740"]
        self.assertFalse(instalar_motor._rapid_mlx_registro(sin))

    def test_las_compilaciones_numeradas_siguen_la_mas_alta(self):
        def release(etiqueta, sha):
            corto = etiqueta.rsplit("-", 1)[1]
            return {"tag_name": etiqueta, "draft": False, "prerelease": False, "assets": [
                {"name": f"sd-master-{corto}-bin-Darwin-macOS-26.7.3-arm64.zip", "size": 1, "digest": f"sha256:{sha}",
                 "browser_download_url": f"https://github.com/leejet/stable-diffusion.cpp/releases/download/{etiqueta}/x.zip"}]}
        lista = [release("master-999-aaaaaaa", "a" * 64), release("master-1288-addada6", "b" * 64),
                 release("master-1221-9e2415c", "c" * 64)]
        with parches_motores.parchear(motores, "_get_json", return_value=lista):
            self.assertEqual(motores.ultima_version("sd-cpp", malos=set())["version"], "master-1288-addada6")
            self.assertEqual(motores.ultima_version("sd-cpp", malos={"master-1288-addada6"})["version"],
                             "master-1221-9e2415c")

    def test_comparar_compilaciones_no_confunde_un_commit_con_un_numero(self):
        for nueva, vieja, esperado in (("master-1288-addada6", "master-999-9e2415c", True),
                                       ("prism-b12389-d9963a7", "prism-b12178-03ec600", True),
                                       ("b12681", "b12680", True), ("master-1-aaaaaaa", "1.0.0", None),
                                       ("c-1234567", "c-0234567", None), ("rama-1103812", "rama-0103812", None)):
            with self.subTest(nueva=nueva):
                self.assertIs(motores.es_posterior(nueva, vieja), esperado)

    def test_un_repositorio_con_varios_paquetes_solo_mira_las_etiquetas_del_suyo(self):
        sha = {"haru-speech-mlx-v0.2.1": "1" * 40, "haru-speech-vllm-v9.0.0": "2" * 40, "haru-speech-mlx-v0.2.0": "3" * 40}

        def red(url):
            if "/commits/" in url:
                return {"sha": sha[url.rsplit("/", 1)[1]]}
            if "/tags" in url:
                return [{"name": n, "commit": {"sha": s}} for n, s in sha.items()]
            return []
        motores.limpiar_cache_canal()
        self.addCleanup(motores.limpiar_cache_canal)
        with (parches_motores.parchear(motores, "_get_json", red),
              parches_motores.parchear(motores, "_etiquetas_repo", lambda _r: red("/tags"))):
            info = motores.ultima_version("haru-mlx", malos=set())
            self.assertEqual((info["version"], info["commit"]), ("v0.2.1", "1" * 40))
            self.assertEqual(motores.etiqueta_exacta("haru-mlx", "0.2.0")["commit"], "3" * 40)
            motores.limpiar_cache_canal()
            self.assertEqual(motores.ultima_version("haru-mlx", malos={"v0.2.1"})["version"], "v0.2.0")


if __name__ == "__main__":
    unittest.main()
