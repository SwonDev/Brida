# portabilidad: fixture sintético — repositorios, modelos y carpetas inventados
"""Qué modelos ya tiene la persona: se comparan por el modelo de origen que declara su ficha, no por el nombre ni el repositorio."""
import json
import os
import struct
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import explorar, indice_instalados, origen_modelo, recomendaciones, rutas
from gestor_modelos.pruebas import casos_deteccion as banco

ORIGEN = "autor/NemoTal-95B-Preview"
# [repositorio, base que el Hub le pone como `quantized`, si es una versión suya, nombre común]. Los comprueba también `origen.rs`.
CASOS = json.loads((Path(origen_modelo.__file__).parent / "fixtures_prueba" / "origen-modelo.json").read_text(encoding="utf-8"))


def _gguf(base: str) -> bytes:
    """Una cabecera GGUF con el modelo base que apunta el conversor: el padre del convertido."""
    def texto(t: str) -> bytes:
        return struct.pack("<Q", len(t)) + t.encode()
    return b"GGUF" + struct.pack("<IQQ", 3, 0, 1) + texto("general.base_model.0.repo_url") + struct.pack("<I", 8) + texto(f"https://huggingface.co/{base}")


class TestOrigen(unittest.TestCase):
    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        tmp = tempfile.TemporaryDirectory(dir=rutas.NVME_PRUEBAS)
        self.addCleanup(tmp.cleanup)
        self.hub = os.path.join(tmp.name, "hub")
        base = os.path.join(tmp.name, "indice.json")
        self.catalogo = os.path.join(tmp.name, "catalogo.json")
        for objeto, nombre, valor in ((indice_instalados, "ARCHIVO", base), (indice_instalados, "CERROJO", base + ".lock"),
                                      (indice_instalados, "LANZADO", base + ".lanzado"), (rutas, "CATALOGO", self.catalogo)):
            parche = mock.patch.object(objeto, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)
        lanzar = mock.patch.object(indice_instalados, "_lanzar")
        lanzar.start()
        self.addCleanup(lanzar.stop)

    def _repo(self, repo: str, ficha: str | None = None, archivos=("model.safetensors",), config: dict | None = None) -> str:
        carpeta = os.path.join(self.hub, "models--" + repo.replace("/", "--"), "snapshots", "a1")
        os.makedirs(carpeta)
        for nombre in archivos:
            Path(carpeta, nombre).write_bytes(banco.gguf("clip", "mmproj") if nombre.startswith("mmproj") else banco.pesos(nombre))
        for nombre, texto in (("README.md", ficha), ("config.json", json.dumps(config) if config else None)):
            if texto is not None:
                with open(os.path.join(carpeta, nombre), "w", encoding="utf-8") as f:
                    f.write(texto)
        return carpeta

    def _instalar(self):
        """Lo del caso real: el modelo con otro nombre en MLX y, además, una versión GGUF de otro autor."""
        self._repo("conversor/Tal-5-Nano-95B-MLX", f"---\nlibrary_name: mlx\nbase_model: {ORIGEN}\n---\n"
                   f"This is an independent MLX conversion of [`{ORIGEN}`](https://huggingface.co/{ORIGEN}).\n", config=json.loads(banco.CHAT))
        self._repo("cuantos/NemoTal-95B-Preview-GSQ-GGUF", f"---\nbase_model: {ORIGEN}\nbase_model_relation: quantized\n---\n", ("m.gguf",))
        with open(self.catalogo, "w", encoding="utf-8") as f:
            json.dump({"modelos": {"tal-5-nano-95b": {"repo": "conversor/Tal-5-Nano-95B-MLX"}, "cual4-35b-a3b": {}}}, f)
        indice_instalados.recalcular(os.path.join(self.hub, "sin-imagenes"), self.hub)

    def test_una_version_es_la_que_dice_su_autor_o_se_llama_igual_y_un_ajuste_es_otro_modelo(self):
        def ficha(cuerpo="", base="a/Tal", **campos):
            return "---\n" + "".join(f"{k}: {v}\n" for k, v in {"base_model": base, **campos}.items()) + f"---\n{cuerpo}\n"
        de_tal = "[`a/Tal`](https://huggingface.co/a/Tal)"
        casos = {
            "cuantizado": (ficha(base_model_relation="quantized"), "a/Tal"),
            "Tal-4bit": ("---\nlibrary_name: mlx\nbase_model:\n- a/Tal\n---\n", "a/Tal"),
            "convertido": (ficha(f"The model [x/convertido](https://huggingface.co/x/convertido) was converted to MLX format from {de_tal} using mlx-lm."), "a/Tal"),
            "version-cuantizada": (ficha("Quantized version of https://huggingface.co/a/Tal"), "a/Tal"),
            # El Hub llama `quantized` a todos estos, porque ninguno dice la relación.
            "Mensajero-4bit": (ficha("Mensajero is a hybrid reasoning model.", library_name="mlx"), "x/Mensajero-4bit"),
            "Mensajero-FP8": (ficha("Quantized version of x/Mensajero, based on a/Tal."), "x/Mensajero-FP8"),
            "Mensajero-GGUF": (ficha(f"Fine-tuned and then converted from {de_tal}."), "x/Mensajero-GGUF"),
            "de-otro": (ficha("MLX conversion of a/Tal-Coder."), "x/de-otro"),
            "ajuste": (ficha(base_model_relation="finetune", library_name="mlx"), "x/ajuste"),
            "Tal-uncensored": (ficha(base_model_relation="quantized"), "x/Tal-uncensored"),
            "Tal-mezcla": ("---\nbase_model:\n- a/Tal\n- a/Cual\nlibrary_name: mlx\n---\n", "x/Tal-mezcla"),
            "sin-ficha": (None, "x/sin-ficha")}
        for nombre, (texto, origen) in casos.items():
            with self.subTest(nombre):
                self.assertEqual(origen_modelo.de_disco(f"x/{nombre}", [self._repo(f"x/{nombre}", texto)]), origen)

    def test_la_cabecera_de_un_gguf_sin_ficha_nombra_al_padre_que_solo_es_el_origen_si_se_llaman_igual(self):
        for repo, base, origen in (("x/Tal-7B-Q4_K_M-GGUF", "a/Tal-7B", "a/Tal-7B"), ("x/Mensajero-7B-GGUF", "a/Tal-7B", "x/Mensajero-7B-GGUF"),
                                   ("x/Tal-9B-GGUF", "a/Tal-9B-Base", "x/Tal-9B-GGUF")):
            with self.subTest(repo):
                carpeta = self._repo(repo, archivos=())
                Path(carpeta, "m.gguf").write_bytes(_gguf(base))
                self.assertEqual(origen_modelo.de_disco(repo, [carpeta]), origen)

    def test_tener_el_borrador_o_la_vision_no_es_tener_el_modelo(self):
        ficha = "---\nbase_model: a/Tal\nbase_model_relation: quantized\n---\n"
        self.assertIsNone(origen_modelo.de_disco("x/Tal-DFlash", [self._repo("x/Tal-DFlash", ficha, config={"dflash_config": {}})]))
        self.assertIsNone(origen_modelo.de_disco("x/Tal-GGUF", [self._repo("x/Tal-GGUF", ficha, ("mmproj-Tal.gguf",))]))

    def test_la_etiqueta_del_hub_no_basta_un_afinado_en_gguf_tambien_la_lleva(self):
        for repo, base, es_version, comun in CASOS:
            with self.subTest(repo):
                self.assertEqual(origen_modelo.de_etiquetas(repo, [f"base_model:{base}", f"base_model:quantized:{base}"]),
                                 base if es_version else repo)
                self.assertEqual(origen_modelo.nombre_comun(repo), comun)
        for etiquetas in (["base_model:a/Tal", "base_model:finetune:a/Tal"], [], None, ["base_model:quantized:a/Tal", "base_model:quantized:b/Tal"]):
            self.assertEqual(origen_modelo.de_etiquetas("x/Tal-4bit", etiquetas), "x/Tal-4bit")

    def test_uno_sin_censura_no_es_el_original_aunque_se_llame_casi_igual(self):
        for mio, otro in (("tal-7b", "y/Tal-7B-abliterated-4bit"), ("tal-7b-uncensored", "y/Tal-7B-4bit")):
            with self.subTest(mio):
                with open(self.catalogo, "w", encoding="utf-8") as f:
                    json.dump({"modelos": {mio: {}}}, f)
                tengo = origen_modelo.lo_que_tengo()
                self.assertIsNone(origen_modelo.ya_esta(otro, otro, tengo))
                self.assertEqual(origen_modelo.ya_esta(f"z/{mio}-8bit", f"z/{mio}-8bit", tengo), mio)

    def test_una_version_de_una_version_es_del_mismo_modelo(self):
        self.assertEqual(origen_modelo.seguir("b/Tal-4bit", {"b/tal-4bit": "c/Tal", "c/tal": "a/Tal"}), "a/Tal")
        self.assertEqual(origen_modelo.seguir("a/x", {"a/x": "b/x", "b/x": "a/x"}).split("/")[1], "x")   # un ciclo no se queda dando vueltas

    def test_no_se_recomienda_lo_que_ya_se_tiene_aunque_se_llame_de_otra_forma_y_se_propone_el_siguiente(self):
        self._instalar()
        def candidato(repo, origen, puntuacion):
            return {"repo": repo, "origen": origen, "nivel": "objetivo", "puntuacion": puntuacion}
        cands = [candidato("comunidad/NemoTal-95B-Preview-oQ4e", ORIGEN, 0.9), candidato("comunidad/Otro-2-Mini-8bit", "o/Otro-2-Mini", 0.8),
                 candidato("comunidad/Cual4-35B-A3B-8bit", "c/Cual4-35B-A3B", 0.7), candidato("z/NemoTal-95B-Coder", "z/NemoTal-95B-Coder", 0.6)]
        nuevos, versiones = recomendaciones._repartir(cands, origen_modelo.lo_que_tengo())
        self.assertEqual([c["repo"] for c in nuevos], ["comunidad/Otro-2-Mini-8bit", "z/NemoTal-95B-Coder"])
        self.assertEqual({c["repo"]: c["instalado"] for c in versiones},
                         {"comunidad/NemoTal-95B-Preview-oQ4e": "tal-5-nano-95b", "comunidad/Cual4-35B-A3B-8bit": "cual4-35b-a3b"})

    def test_lo_que_lee_el_asistente_se_reparte_con_lo_que_hay_ahora(self):
        guardada = {"fecha": "2026-12-25 00:51", "candidatos": [
            {"repo": "comunidad/NemoTal-95B-Preview-oQ4e", "origen": ORIGEN, "nivel": "objetivo", "puntuacion": 0.9},
            {"repo": "comunidad/Otro-2-Mini-8bit", "nivel": "objetivo", "puntuacion": 0.8}]}
        with mock.patch.object(recomendaciones, "leer", lambda: guardada), \
                mock.patch.object(recomendaciones.origen_modelo, "lo_que_tengo", lambda: {ORIGEN.lower(): "tal-5-nano-95b"}), \
                mock.patch("gestor_modelos.senales.adjuntar", side_effect=dict):
            leida = recomendaciones.leer_con_senales()
        self.assertEqual([c["repo"] for c in leida["candidatos"]], ["comunidad/Otro-2-Mini-8bit"])
        self.assertEqual([c["repo"] for c in leida["versiones_de_lo_instalado"]], ["comunidad/NemoTal-95B-Preview-oQ4e"])

    def test_el_explorador_dice_de_que_modelo_tuyo_es_otra_version(self):
        self._instalar()
        with mock.patch.dict(explorar._INDICE, {"tengo": None}):
            def otra(repo, *etiquetas):
                return explorar._otra_version_de(repo, list(etiquetas))
            self.assertEqual(otra("comunidad/NemoTal-95B-Preview-oQ4e", f"base_model:quantized:{ORIGEN}"), "Tal 5 Nano 95B")
            self.assertIsNone(otra("comunidad/Otro-2-Mini-8bit", "base_model:quantized:o/Otro-2-Mini"))
            self.assertIsNone(otra("z/Mensajero-95B-GGUF", f"base_model:quantized:{ORIGEN}"), "un afinado suyo en GGUF es otro modelo")
            self.assertIsNone(otra("conversor/Tal-5-Nano-95B-MLX", f"base_model:quantized:{ORIGEN}"), "ese mismo ya sale como instalado")

    def test_un_indice_de_antes_se_rehace_y_anotar_conserva_los_origenes(self):
        self._instalar()
        antes = indice_instalados.origenes()
        self.assertEqual(antes["cuantos/NemoTal-95B-Preview-GSQ-GGUF"], ORIGEN)
        indice_instalados.anotar("/r/x.civitai.json", {"modelo_id": 1, "version_id": 2})
        self.assertEqual(indice_instalados.origenes(), antes)
        with open(indice_instalados.ARCHIVO, encoding="utf-8") as f:
            viejo = {k: v for k, v in json.load(f).items() if k != "origenes"}
        with open(indice_instalados.ARCHIVO, "w", encoding="utf-8") as f:
            json.dump(viejo, f)
        self.assertEqual(indice_instalados.origenes(), {})
        indice_instalados.repos_hf()
        self.assertTrue(os.path.exists(indice_instalados.LANZADO), "se rehace en segundo plano")


if __name__ == "__main__":
    unittest.main()
