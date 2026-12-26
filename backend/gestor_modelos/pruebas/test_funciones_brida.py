# portabilidad: fixture sintético — cachés de mentira con los repositorios que nombra el registro de motores
"""Los modelos que usan las funciones de Brida: ninguno pasa por sobrante, cada uno dice para qué es, y está entero cuando está lo que
Brida abre de él."""
from __future__ import annotations

import json
import os
import re
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2]))
from gestor_modelos import (almacenamiento, bibliotecas, funciones_brida as fb, indice_instalados, lotes, modalidad_local,  # noqa: E402
                            modelo_ejecutable, motores, rutas, sherry_conversacion as sc)
from gestor_modelos.pruebas import casos_deteccion as banco  # noqa: E402

VOZ = "valendra/sherryomni-1.0"
CONFIG = json.dumps({"architectures": ["SherryOmniForConditionalGeneration"], "model_type": "sherry_omni"})


class _ConDisco(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.raiz = os.path.realpath(t.name)
        self.hub = os.path.join(self.raiz, "hub")
        os.mkdir(self.hub)
        for objeto, nombre, valor in ((bibliotecas, "hubs", lambda: [self.hub]), (rutas, "HF_HUB", self.hub), (almacenamiento, "HUB", self.hub),
                                      (almacenamiento, "CONSUMIDORES", []), (almacenamiento, "CATALOGOS", []), (almacenamiento, "montado", lambda: True),
                                      (motores, "instalado", lambda ident: False),
                                      (almacenamiento, "_leer_usos", lambda *_: mock.Mock(quien=lambda *_: None, pasa_por=lambda *_: None))):
            parche = mock.patch.object(objeto, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def montar(self, repo: str, archivos: dict, **kw) -> str:
        banco.montar(self.raiz, {r: banco._guardable(d) for r, d in banco.repo(repo, archivos, **kw).items()})
        return os.path.join(self.hub, "models--" + repo.replace("/", "--"), "snapshots", kw.get("revision", banco.REV))


class NadieQuedaHuerfanoTests(_ConDisco):
    def test_ningun_modelo_que_use_una_funcion_pasa_por_sobrante(self):
        """Todos los que nombra el registro, sin ningún motor instalado: hablar, dictar, leer en alto, buscar, describir, Laya, el lector…"""
        repos = sorted({r for m in motores.registro().values() for r in (
            *(p.get("repo") for p in m.get("pesos") or []), *(m.get("piezas") or {}).get("repos", ()),
            *((m["modelo"].get("pesos") or m["modelo"].get("repo"),) if isinstance(m.get("modelo"), dict) else ())) if r})
        self.assertGreater(len(repos), 20)
        for esperado in (VOZ, "Qwen/Qwen3.5-0.8B", "nandakishorm/vega-U", "mlx-community/embeddinggemma-2-bf16", "convaiinnovations/laya-multilingual",
                         "mlx-community/cohere-transcribe-2.0-8bit"):
            self.assertIn(esperado, repos)
        for repo in (*repos, "mlx-community/Qwen3-ASR-1.7B-8bit"):   # el dictado que ya tuviera la persona
            self.montar(repo, {"config.json": "{}", "model.safetensors": banco.safetensors(repo)})
        self.montar("alguien/suelto", {"config.json": "{}", "model.safetensors": banco.safetensors("suelto")})
        lectura = almacenamiento.calcular()
        self.assertEqual([h["repo"] for h in lectura["huggingface"] if h["huerfano"]], ["alguien/suelto"], "y el que no usa nadie, sí")
        self.assertEqual([e["ruta"].rsplit("--", 1)[-1] for e in lectura["propuesta_limpieza"]["elementos"]], ["suelto"])
        usos = {h["repo"]: [u["consumidor"] for u in h["usado_por"]] for h in lectura["huggingface"]}
        self.assertEqual(usos[VOZ], ["el Asistente, para hablar contigo de viva voz"])
        self.assertEqual(usos["mlx-community/cohere-transcribe-2.0-8bit"], ["el dictado"])
        self.assertEqual(usos["mlx-community/embeddinggemma-2-bf16"], ["la búsqueda por significado"])
        self.assertEqual(usos["nandakishorm/vega-U"], ["Laya"])
        sin_tipo = {h["repo"]: h["que_es"] for h in lectura["huggingface"] if not h["modalidad"]}
        self.assertTrue(all(sin_tipo.values()), sin_tipo)
        for repo in (VOZ, "nandakishorm/vega-U", "mlx-community/embeddinggemma-2-bf16", "convaiinnovations/laya-multilingual"):
            self.assertNotIn(repo, sin_tipo)

    def test_un_motor_desinstalado_ya_no_usa_nada(self):
        registro = motores.registro()
        sin_voz = {k: {**m, "desinstalado": {"estado": "desinstalado"}} if k in ("mlx-audio", "llamacpp-sherry") else m for k, m in registro.items()}
        with mock.patch.object(motores, "registro", lambda *a: sin_voz):
            self.assertEqual(fb.frases(VOZ), [])
        self.assertEqual(len(fb.frases(VOZ)), 1, "la voz y el oído son la misma función: se dice una vez")

    def test_cada_funcion_se_dice_en_los_tres_idiomas(self):
        for codigo in ("es", "en", "zh-Hans"):
            with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": codigo}):
                for repo in fb.todos():
                    for frase in fb.frases(repo):
                        self.assertNotRegex(frase, r"[{}_]|None", (codigo, repo))


class CompletoTests(_ConDisco):
    """SherryOmni publica entero el modelo con el que piensa. Brida abre su voz y su oído; lo demás lo pone el Qwen4."""

    def setUp(self):
        super().setUp()
        self.voz, self.oido = banco.safetensors("v"), banco.safetensors("o", "p")

        def bloque(papel, nombre, bytes_, **mas):
            return {"repo": VOZ, "commit": banco.REV, "papel": papel, "licencia": "MIT", "licencia_url": "", "uso_comercial": "libre",
                    "archivos": [{"ruta": nombre, "bytes": bytes_}, {"ruta": "config.json", "bytes": len(CONFIG)}], **mas}
        real = motores.registro()
        registro = {**real, "mlx-audio": {**real["mlx-audio"], "pesos": [
                        *(p for p in real["mlx-audio"]["pesos"] if p["repo"] != VOZ), bloque("sherry-voz", "speech.safetensors", len(self.voz))]},
                    "llamacpp-sherry": {**real["llamacpp-sherry"], "pesos": [
                        *(p for p in real["llamacpp-sherry"]["pesos"] if p["repo"] != VOZ),
                        bloque("sherry-oido", "acoustic.safetensors", len(self.oido), acompana_a="sherry-voz")]}}
        parche = mock.patch.object(motores, "registro", lambda *a: registro)
        parche.start()
        self.addCleanup(parche.stop)

    def bajar(self, **archivos: bytes) -> None:
        publica = {"speech.safetensors": len(self.voz), "acoustic.safetensors": len(self.oido), "model-00001-of-00033.safetensors": 9}
        disco = banco.repo(VOZ, {"config.json": CONFIG, **{f"{n}.safetensors": d for n, d in archivos.items()}})
        disco[f"hub/models--valendra--sherryomni-1.0/trees/{banco.REV}.json"] = banco._publica(**publica)
        banco.montar(self.raiz, {r: banco._guardable(d) for r, d in disco.items()})

    def fila(self) -> dict:
        return next(m for m in modelo_ejecutable.listar()["modelos"] if m["repo"] == VOZ)

    def test_con_la_voz_y_el_oido_esta_entero(self):
        self.bajar(speech=self.voz, acoustic=self.oido)
        self.assertEqual(indice_instalados.repos_con_pesos(), {VOZ: "instalado"})
        fila = self.fila()
        self.assertEqual((fila["entero"], fila["modalidad"], fila["funcion"]), (True, "audio_voz", "asistente"))

    def test_solo_con_la_voz_tambien_sirve(self):
        self.bajar(speech=self.voz)
        self.assertEqual(indice_instalados.repos_con_pesos(), {VOZ: "instalado"})

    def test_lo_que_de_verdad_falta_sigue_faltando(self):
        for nombre, archivos in (("solo el oído", {"acoustic": self.oido}), ("la voz cortada", {"speech": self.voz[:-1], "acoustic": self.oido}),
                                 ("el oído cortado", {"speech": self.voz, "acoustic": self.oido[:-1]})):
            with self.subTest(nombre):
                shutil.rmtree(self.hub)
                self.bajar(**archivos)
                self.assertNotEqual(indice_instalados.repos_con_pesos()[VOZ], "instalado")
                fila = self.fila()
                self.assertEqual((fila["estado"], fila["entero"], fila["lote"]), ("faltan_pesos", False, lotes.SHERRY), "se ofrece solo lo que usa")

    def test_sin_el_qwen4_se_dice_cual_hace_falta_y_se_ofrece(self):
        self.bajar(speech=self.voz, acoustic=self.oido)
        with (mock.patch.object(motores, "instalado", lambda ident: True), mock.patch.object(sc, "cabe_entera", lambda: True),
              mock.patch.object(sc, "piezas", lambda: (sc.VOZ,))):
            with mock.patch.object(sc, "qwen4", lambda: None):
                fila = self.fila()
            self.assertEqual((fila["estado"], fila["ejecutable"], fila["lote"]), ("motor_habitual", True, lotes.SHERRY_ENTERA))
            self.assertRegex(fila["motivo"], r"necesita además Qwen4 35B.A3B \(61,9 GB\)")
            self.assertEqual([p["repo"] for p in lotes.describir(fila["lote"])["faltan"]], ["ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF"], "solo lo que falta")
            with mock.patch.object(sc, "qwen4", lambda: [{"ruta": "x", "sha256": "y"}]):
                fila = self.fila()
            self.assertEqual((fila["estado"], fila["lote"], fila["motivo"]),
                             ("motor_habitual", None, "Lo usa el Asistente, para hablar contigo de viva voz."))

    def test_un_bloque_sin_tamano_declarado_basta_con_que_este(self):
        self.montar("a/b", {"m.safetensors": self.voz})
        from gestor_modelos import pesos_presentes
        bloque = {"repo": "a/b", "commit": banco.REV, "archivos": [{"ruta": "m.safetensors", "git_oid": "x"}]}
        self.assertTrue(pesos_presentes.del_bloque(bloque))
        self.assertFalse(pesos_presentes.del_bloque({**bloque, "archivos": [{"ruta": "otro.safetensors"}]}))


class DeQueTipoTests(_ConDisco):
    def tipo(self, archivos: dict, **kw) -> str | None:
        self.numero = getattr(self, "numero", 0) + 1
        return modalidad_local.de_repositorio(f"x/{self.numero}", [self.montar(f"x/{self.numero}", archivos)], **kw)

    def test_lo_dicen_su_ficha_su_configuracion_o_sus_pesos(self):
        def config(**c): return {"config.json": json.dumps(c)}
        casos = {"su ficha": ({"README.md": "---\npipeline_tag: text-to-image\n---\n"}, "imagen"),
                 "su arquitectura": (config(architectures=["LlamaForCausalLM"]), "texto"),
                 "que ve": (config(architectures=["XForConditionalGeneration"], vision_config={"a": 1}), "multimodal"),
                 "que habla": (config(architectures=["Qwen3TTSForConditionalGeneration"]), "audio_voz"),
                 "que oye": (config(architectures=["CohereAsrV2ForConditionalGeneration"]), "audio_voz"),
                 "que oye, con su ficha": ({"README.md": "---\npipeline_tag: automatic-speech-recognition\n---\n",
                                            **config(architectures=["CohereAsrV2ForConditionalGeneration"])}, "audio_voz"),
                 "la cabecera de un GGUF": ({"m.gguf": banco.gguf()}, "texto"), "un GGUF que solo busca": ({"m.gguf": banco.gguf("nomic-bert")}, "embeddings"),
                 "una canalización de difusión": ({"model_index.json": "{}"}, "imagen"),
                 "nada": ({"config.json": json.dumps({"model_type": "rarisimo"}), "m.safetensors": banco.safetensors()}, None)}
        for nombre, (archivos, tipo) in casos.items():
            with self.subTest(nombre):
                self.assertEqual(self.tipo(archivos), tipo)

    def test_uno_de_comfyui_va_suelto_y_su_tipo_lo_dice_quien_lo_ofrece(self):
        suelto = {"diffusion_models/m.safetensors": banco.safetensors()}
        for repo, tipo in (("Comfy-Org/Krea-2", "imagen"), ("Comfy-Org/Wan-2.2", "video"), ("alguien/suelto", None)):
            self.assertEqual(modalidad_local.de_repositorio(repo, [self.montar(repo, suelto)]), tipo)

    def test_lo_que_acompana_a_un_modelo_cuenta_con_el(self):
        ojos = {"mmproj-F16.gguf": banco.gguf("clip", "mmproj")}
        self.assertEqual(self.tipo(ojos, suyos=["texto"], rol="mmproj"), "texto")
        self.assertEqual(self.tipo(ojos, rol="mmproj"), "multimodal", "sin dueño conocido, da la vista a otro")
        self.assertEqual(self.tipo({"config.json": banco.BORRADOR}, rol="draft"), "texto")

    def test_de_lo_que_no_se_sabe_se_dice_que_es(self):
        carpeta = self.montar("x/raro", {"config.json": json.dumps({"model_type": "rarisimo"})})
        for codigo, dice in (("es", "Modelo con la arquitectura rarisimo"), ("en", "Model with the rarisimo architecture"), ("zh-Hans", "架构为 rarisimo")):
            with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": codigo}):
                self.assertTrue(modalidad_local.que_es([carpeta]).startswith(dice))
                self.assertTrue(re.search(r"\w", modalidad_local.que_es(["/no/esta"])))

    def test_las_carpetas_de_brida_no_son_modelos_sin_clasificar(self):
        raiz = os.path.join(self.raiz, "AI")
        for nombre in ("cache", "llamacpp", "imagen", "cosas mias"):
            os.makedirs(os.path.join(raiz, nombre))
            Path(raiz, nombre, "a").write_bytes(b"x" * 9000)
        with mock.patch.object(almacenamiento, "RAIZ", raiz):
            vistas = {c["nombre"]: (c["clase"], c["modalidad"], c["que_es"]) for c in almacenamiento.calcular()["carpetas"]}
        self.assertEqual(vistas["cache"], ("datos", None, None))
        self.assertEqual(vistas["llamacpp"], ("datos", None, None))
        self.assertEqual(vistas["imagen"], (None, "imagen", None))
        self.assertEqual(vistas["cosas mias"], (None, None, "Carpeta que no ha creado Brida"))


if __name__ == "__main__":
    unittest.main()
