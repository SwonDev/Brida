"""Índice de lo instalado con caché persistente: explorar nunca recorre la biblioteca en la consulta (ni la carpeta de
imagen para Civitai ni la caché de HF); el índice se recalcula en segundo plano y se actualiza al descargar.
Árbol y caché sintéticos en una carpeta temporal de DiscoTrabajo."""
import json
import os
import re
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import explorar, indice_instalados as ic, rutas
from gestor_modelos.pruebas import casos_deteccion as banco

NVME_PRUEBAS = rutas.NVME_PRUEBAS
FICHA = {"modelo_id": 7, "version_id": 70, "sha256": "a" * 64, "archivo": "x.safetensors"}


class TestIndiceCivitai(unittest.TestCase):
    def setUp(self):
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.tmp = tempfile.TemporaryDirectory(dir=NVME_PRUEBAS)
        base = os.path.join(self.tmp.name, "indice.json")
        self.parches = [mock.patch.object(ic, "ARCHIVO", base), mock.patch.object(ic, "CERROJO", base + ".lock"),
                        mock.patch.object(ic, "LANZADO", base + ".lanzado")]
        for p in self.parches:
            p.start()
        self.lanzadas = []

    def tearDown(self):
        for p in self.parches:
            p.stop()
        self.tmp.cleanup()

    def _lanzar(self):
        self.lanzadas.append(time.time())

    def test_en_frio_responde_vacio_al_momento_y_lanza_una_vez(self):
        self.assertEqual(ic.leer(lanzar=self._lanzar), [])
        self.assertEqual(ic.leer(lanzar=self._lanzar), [])
        self.assertEqual(len(self.lanzadas), 1)   # no se relanza en RELANZAR_S

    def test_fresca_sin_lanzar_y_vieja_con_recalculo(self):
        ic._guardar([{**FICHA, "_ruta": "/r/x.safetensors.civitai.json"}])
        self.assertEqual(ic.leer(lanzar=self._lanzar)[0]["version_id"], 70)
        self.assertEqual(self.lanzadas, [])
        self.assertEqual(len(ic.leer(max_edad_s=-1, lanzar=self._lanzar)), 1)   # vieja: lo que hay y recálculo
        self.assertEqual(len(self.lanzadas), 1)

    def _de_otra_brida(self, **cambios):
        ic._guardar([{**FICHA, "_ruta": "/r/x.civitai.json"}], repos=["org/borrador"])
        d = {k: v for k, v in json.load(open(ic.ARCHIVO)).items() if k != "regla"}
        Path(ic.ARCHIVO).write_text(json.dumps({**d, **cambios}))

    def test_el_de_otra_regla_se_rehace_antes_de_contestar(self):
        for cambios in ({}, {"regla": ic.pesos_estado.REGLA - 1}):
            self._de_otra_brida(**cambios)
            Path(ic.LANZADO).unlink(missing_ok=True)
            self.assertTrue(ic.de_otra_regla())
            hilo = threading.Timer(0.2, ic._guardar, ([],), {"repos": ["org/entero"]})
            self.assertEqual(ic.repos_hf(lanzar=hilo.start), {"org/entero"})
            self.assertFalse(ic.de_otra_regla())

    def test_si_no_se_puede_rehacer_no_ensena_el_de_otra_regla_ni_espera_en_cada_consulta(self):
        self._de_otra_brida()
        with mock.patch.object(ic, "ESPERA_REGLA_S", 0.3):
            self.assertEqual((ic.repos_hf(lanzar=self._lanzar), ic.leer(lanzar=self._lanzar)), (set(), []))
            antes = time.monotonic()
            for _ in range(50):
                self.assertEqual(ic.repos_hf(lanzar=self._lanzar), set())
            self.assertLess(time.monotonic() - antes, 0.3)
        self.assertEqual(len(self.lanzadas), 1)

    def test_un_disco_que_no_responde_conserva_lo_que_se_supo_con_otra_regla(self):
        self._de_otra_brida()
        with mock.patch.object(ic, "repos_con_pesos", return_value={"org/borrador": ic.pesos_estado.NO_SE_SABE, "org/b": ic.pesos_estado.NO_SE_SABE}):
            self.assertEqual(ic._enteros(), ["org/borrador"])

    def test_anotar_al_descargar(self):
        ic.anotar("/r/x.safetensors.civitai.json", FICHA)
        ic.anotar("/r/x.safetensors.civitai.json", {**FICHA, "version_id": 71})   # misma ruta: se sustituye
        ic.anotar("/r/y.civitai.json", {"sin": "ids"})                            # sin ids: se ignora
        d = json.load(open(ic.ARCHIVO))
        self.assertEqual([s["version_id"] for s in d["sidecars"]], [71])
        self.assertTrue(d["parcial"])   # sin recorrido completo previo: la próxima lectura recalcula
        ic.leer(lanzar=self._lanzar)
        self.assertEqual(len(self.lanzadas), 1)

    def test_recalcular_sin_carpetas_ocultas_ni_runtimes(self):
        raiz = os.path.join(self.tmp.name, "imagen")
        for carpeta, ver in (("loras/SDXL 1.0", 1), (".oculta", 2), ("runtimes/ComfyUI", 3), ("custom_nodes/x", 4)):
            os.makedirs(os.path.join(raiz, carpeta))
            with open(os.path.join(raiz, carpeta, f"m{ver}.safetensors.civitai.json"), "w") as f:
                json.dump({**FICHA, "version_id": ver}, f)
        self.assertEqual([s["version_id"] for s in ic.recalcular(raiz)], [1])
        self.assertFalse(json.load(open(ic.ARCHIVO))["parcial"])

    def test_repos_hf_con_pesos_tambien_en_subcarpetas(self):
        hub = os.path.join(self.tmp.name, "hub")
        for repo, archivo in (("org--a", "m.safetensors"), ("org--b", "Q2_0/m-00001-of-00002.gguf"),
                              ("org--b", "Q2_0/m-00002-of-00002.gguf"), ("org--c", "README.md"),
                              # Solo su pieza de visión, o un modelo al que le faltan trozos: no está instalado.
                              ("org--vision", "mmproj-F16.gguf"), ("org--a-medias", "model-00001-of-00013.safetensors"),
                              ("org--a-medias", "mmproj-model-f16.gguf")):
            ruta = os.path.join(hub, f"models--{repo}", "snapshots", "abc", archivo)
            os.makedirs(os.path.dirname(ruta), exist_ok=True)
            # Cada archivo es de verdad lo que dice su nombre: lo decide su contenido.
            trozo = re.search(r"-(\d{5})-of-(\d{5})", archivo)
            Path(ruta).write_bytes(
                banco.gguf("clip", "mmproj") if "mmproj" in archivo else banco.safetensors() if archivo.endswith(".safetensors")
                else banco.gguf(trozo=(int(trozo[1]) - 1, int(trozo[2]))) if trozo else b"texto")
            Path(ruta).with_name("config.json").write_text('{"model_type": "llama"}')
        ic.recalcular(os.path.join(self.tmp.name, "imagen-vacia"), hub)
        self.assertEqual(ic.repos_hf(lanzar=self._lanzar), {"org/a", "org/b"})
        with mock.patch.object(ic, "_instantaneas", return_value={"org/a": [os.path.join(hub, "models--org--a", "snapshots", "abc")],
                                                                  "org/vision": [os.path.join(hub, "models--org--vision", "snapshots", "abc")]}):
            ic._guardar([], repos=[])
            for repo in ("org/a", "org/vision", "org/no-se-bajo"):
                ic.anotar_hf(repo)
        self.assertEqual(ic.repos_hf(lanzar=self._lanzar), {"org/a"})   # bajar solo la visión no lo deja instalado

    def test_explorar_hf_no_lista_la_cache(self):
        ic._guardar([], repos=["org/a"])
        with mock.patch("os.listdir", side_effect=AssertionError("listado")):
            self.assertTrue(explorar._instalado_hf("Org/A"))
            self.assertFalse(explorar._instalado_hf("org/z"))

    def test_explorar_no_recorre_la_biblioteca(self):
        ic._guardar([{**FICHA, "_ruta": "/r/x.civitai.json"}])
        with mock.patch("gestor_modelos.actualizaciones._sidecars_civitai", side_effect=AssertionError("recorrido")):
            i = explorar._indice_civitai()
        self.assertEqual(i["versiones"], {70})
        self.assertEqual(i["sha256"], {"a" * 64})


if __name__ == "__main__":
    unittest.main()
