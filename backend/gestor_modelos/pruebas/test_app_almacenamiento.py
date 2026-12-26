"""Pruebas de `almacenamiento --json` (pantalla DiscoTrabajo) sobre un volumen falso en una carpeta temporal: tamaños
por enlaces al almacén común, uso por el catálogo y por otros servicios, huérfanos, propuesta de limpieza SOLO
informativa y que nunca se escribe nada."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

from unittest import mock

from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import _sin_procesos, entorno   # noqa: E402


def _escribir(ruta: str, n: int = 1000) -> None:
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "wb") as f:
        f.write(b"x" * n)
    if "/ollama/" in ruta:
        os.utime(ruta, (1, 1))   # una capa recién escrita puede ser de una descarga en marcha


PROPIO, SOLO, DIRECTO = "dd" * 32, "ee" * 32, "ff" * 32   # blobs del almacén común de otra caché


class TestAlmacenamiento(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import almacenamiento as alm
        _sin_procesos.poner(self)
        self.alm = alm
        self.antes = {k: getattr(alm, k) for k in ("VOLUMEN", "RAIZ", "HUB", "OLLAMA", "CATALOGOS", "CONSUMIDORES",
                                                   "montado")}
        v = os.path.realpath(tempfile.mkdtemp(prefix="nvme-falso-", dir=rutas.NVME_PRUEBAS))   # /var → /private/var, como hace realpath
        self.v, raiz = v, f"{v}/AI"
        hub = f"{raiz}/huggingface/hub"
        alm.VOLUMEN, alm.RAIZ, alm.HUB, alm.OLLAMA = v, raiz, hub, f"{raiz}/ollama/models"
        alm.montado = lambda: True
        # Repo usado por el catálogo: su blob vive en el almacén común y tiene una revisión antigua propia.
        self.comun, self.sin_repo = f"{hub}/blobs/aa/{'aa' * 32}", f"{hub}/blobs/bb/{'bb' * 32}"
        _escribir(self.comun, 50_000)
        os.makedirs(f"{hub}/models--org--usado/blobs")
        os.symlink(self.comun, f"{hub}/models--org--usado/blobs/b1")
        for rev, blob in (("nueva", "b1"), ("vieja", "b2")):
            os.makedirs(f"{hub}/models--org--usado/snapshots/{rev}")
            os.symlink(f"../../blobs/{blob}", f"{hub}/models--org--usado/snapshots/{rev}/m.gguf")
        _escribir(f"{hub}/models--org--usado/blobs/b2", 30_000)
        # Repo huérfano, otro que usa un servicio externo y un blob cuyo repo ya no existe.
        _escribir(f"{hub}/models--org--olvidado/snapshots/r/w.bin", 2000)
        _escribir(f"{hub}/models--org--externo/snapshots/r/w.bin", 2000)
        _escribir(self.sin_repo, 70_000)
        with open(f"{self.sin_repo}.refs", "w") as f:
            f.write("models--org--borrado/blobs/bb22\n")
        _escribir(f"{hub}/blobs/cc/cc33.incomplete", 500)
        # Lo que deja a medias el descargador de Brida, con el apunte de los tramos que tiene.
        self.a_medias = f"{hub}/models--org--cortado/blobs/dd44.parcial"
        _escribir(self.a_medias, 9000)
        _escribir(f"{self.a_medias}.json", 20)
        _escribir(f"{raiz}/models/importando.gguf.parcial", 5000)   # una importación que se está copiando
        # models/: una carpeta del catálogo y una huérfana; Ollama con una capa sin manifiesto.
        _escribir(f"{raiz}/models/Usada/w.safetensors", 4000)
        _escribir(f"{raiz}/models/Huerfana/w.safetensors", 4000)
        man = f"{raiz}/ollama/models/manifests/registry.ollama.ai/library/mod/latest"
        os.makedirs(os.path.dirname(man))
        with open(man, "w") as f:
            json.dump({"config": {"digest": "sha256:c1"}, "layers": [{"digest": "sha256:l1"}]}, f)
        for d in ("c1", "l1", "suelta"):
            _escribir(f"{raiz}/ollama/models/blobs/sha256-{d}", 3000)
        os.makedirs(f"{raiz}/vacia")
        cat = f"{v}/catalogo.json"
        with open(cat, "w") as f:
            json.dump({"m": {"motor": "llamacpp", "pesos": f"{hub}/models--org--usado/snapshots/nueva/m.gguf",
                             "motores": {"omlx": {"ruta": f"{raiz}/models/Usada"},
                                         "ollama": {"modelo_ollama": "mod"}}}}, f)
        conf = f"{v}/conf"
        _escribir(f"{conf}/servicio.py", 10)
        with open(f"{conf}/servicio.py", "w") as f:
            f.write('MODELO = "org/externo"\n')
        alm.CATALOGOS, alm.CONSUMIDORES = [cat], [(conf, 1)]

    def tearDown(self):
        for k, x in self.antes.items():
            setattr(self.alm, k, x)

    def _todo(self):
        res = {}
        for raiz, dirs, nombres in os.walk(self.v):
            for n in dirs + nombres:
                r = os.path.join(raiz, n)
                res[r] = os.lstat(r).st_mtime_ns
        return res

    def test_las_capas_de_una_descarga_de_ollama_en_marcha_no_sobran(self):
        suelta = f"{self.alm.OLLAMA}/blobs/sha256-suelta"
        self.assertIn(suelta, self._propuestas("capas_sin_manifiesto"))
        os.utime(suelta)
        self.assertEqual(self._propuestas("capas_sin_manifiesto"), {})

    def test_inventario_y_propuesta_solo_informativa(self):
        antes = self._todo()
        r = self.alm.calcular()
        self.assertEqual((r["estado"], r["error"]), ("ok", None))
        self.assertEqual(self._todo(), antes)   # no escribe, mueve ni borra nada
        repos = {x["repo"]: x for x in r["huggingface"]}
        self.assertGreaterEqual(repos["org/usado"]["bytes"], 50_000)   # cuenta el blob del almacén común
        self.assertEqual(repos["org/usado"]["usado_por"][0]["modelo"], "m")
        self.assertEqual({x["revision"]: x["en_uso"] for x in repos["org/usado"]["revisiones"]},
                         {"nueva": True, "vieja": False})
        self.assertTrue(repos["org/olvidado"]["huerfano"])
        self.assertFalse(repos["org/externo"]["huerfano"])   # lo nombra la configuración de otro servicio
        self.assertIn("servicio.py", repos["org/externo"]["usado_por"][0]["consumidor"])
        carpetas = {c["nombre"]: c for c in r["modelos"]}
        self.assertFalse(carpetas["Usada"]["huerfano"])
        self.assertTrue(carpetas["Huerfana"]["huerfano"])
        self.assertEqual(r["ollama"][0]["usado_por"], [{"modelo": "m", "motor": "ollama", "campo": "modelo_ollama"}])
        prop = r["propuesta_limpieza"]
        self.assertTrue(prop["solo_informativa"])
        tipos = {e["tipo"] for e in prop["elementos"]}
        self.assertTrue({"revision_antigua", "blob_sin_repo", "descarga_a_medias", "capas_sin_manifiesto",
                         "huerfano_repo_hf", "huerfano_carpeta", "carpeta_vacia"} <= tipos, tipos)
        self.assertFalse([e for e in prop["elementos"] if e["tipo"] == "descarga_a_medias" and "importando" in e["ruta"]])
        cortada = next(e for e in prop["elementos"] if e["ruta"].endswith("dd44.parcial"))
        self.assertEqual((cortada["tipo"], [os.path.basename(p) for p in cortada["partes"]]),
                         ("descarga_a_medias", ["dd44.parcial.json"]))
        blob = next(e for e in prop["elementos"] if e["tipo"] == "blob_sin_repo")
        self.assertIn("models--org--borrado", blob["motivo"])
        self.assertFalse(any("externo" in e["ruta"] or "Usada" in e["ruta"] for e in prop["elementos"]))
        self.assertEqual(prop["bytes_recuperables"], sum(e["bytes"] for e in prop["elementos"]))

    def _hub_aparte(self, enlazado: bool = False) -> tuple[str, str]:
        """Una caché de Hugging Face que la persona ya tenía, fuera del almacén. Con `enlazado`, el almacén llega a
        ella por un enlace. Devuelve (la caché tal como la nombra Brida, su carpeta de verdad)."""
        real = f"{self.v}/cache-propia/hub"
        _escribir(f"{real}/blobs/dd/{PROPIO}", 90_000)
        _escribir(f"{real}/blobs/ee/{SOLO}", 80_000)
        for repo, blob in (("models--org--propio", f"dd/{PROPIO}"), ("models--org--solo", f"ee/{SOLO}")):
            os.makedirs(f"{real}/{repo}/snapshots/r")
            os.symlink(f"{real}/blobs/{blob}", f"{real}/{repo}/snapshots/r/m.gguf")
        hub = real
        if enlazado:
            hub = f"{self.v}/enlace-hub"
            os.symlink(real, hub)
        self.alm.HUB = hub
        return hub, real

    def _registrar(self, **pesos):
        with open(self.alm.CATALOGOS[0], "w") as f:
            json.dump({k: {"motor": "llamacpp", "pesos": v} for k, v in pesos.items()}, f)

    def test_cache_de_modelos_en_otra_carpeta(self):
        for enlazado in (False, True):
            with self.subTest(enlazado=enlazado):
                if enlazado:
                    shutil.rmtree(f"{self.v}/cache-propia")
                hub, _ = self._hub_aparte(enlazado)
                self._registrar(mio=f"{hub}/models--org--propio/snapshots/r/m.gguf")
                r = self.alm.calcular()
                repos = {x["repo"]: x for x in r["huggingface"]}
                self.assertEqual([u["modelo"] for u in repos["org/propio"]["usado_por"]], ["mio"])
                self.assertGreaterEqual(repos["org/propio"]["bytes"], 90_000)
                self.assertTrue(repos["org/solo"]["huerfano"])
                self.assertIn("org/usado", repos)   # la caché que cuelga del almacén se sigue viendo
                aparte = [c for c in r["carpetas"] if c["ruta"] == hub]
                self.assertEqual([c["tipo"] for c in aparte], ["caché de Hugging Face"])
                self.assertGreaterEqual(aparte[0]["bytes"], 170_000)
                propuestas = [e["ruta"] for e in r["propuesta_limpieza"]["elementos"]]
                self.assertFalse([p for p in propuestas if PROPIO in p or SOLO in p or "propio" in p], propuestas)

    def test_la_carpeta_de_raices_json_llega_al_inventario(self):
        casa = f"{self.v}/casa"
        hub, almacen = f"{casa}/.cache/huggingface/hub", f"{casa}/Brida/AI"
        _escribir(f"{hub}/models--org--previo/snapshots/r/m.gguf", 40_000)
        os.makedirs(almacen)
        os.makedirs(f"{casa}/.config/brida")
        with open(f"{casa}/.config/brida/raices.json", "w") as f:
            json.dump({"nvme": almacen, "hf_hub": hub}, f)
        entorno_casa = {k: v for k, v in os.environ.items() if not k.startswith(("GESTOR_", "BRIDA_", "HF_"))}
        r = subprocess.run([sys.executable, "-c", "import json; from gestor_modelos import almacenamiento as a; "
                            "print(json.dumps(a.calcular()))"], cwd=LIB, capture_output=True, text=True,
                           env={**entorno_casa, "HOME": casa, "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stderr[-2000:])
        d = json.loads(r.stdout.splitlines()[-1])
        self.assertEqual((d["raiz"], [x["repo"] for x in d["huggingface"]]), (almacen, ["org/previo"]), d)

    def test_los_modelos_que_quedaron_en_este_mac_se_siguen_viendo(self):
        with mock.patch.dict(os.environ, {"HOME": f"{self.v}/casa"}):
            _escribir(f"{self.v}/casa/Brida/AI/huggingface/hub/models--org--anterior/snapshots/r/m.gguf", 40_000)
            self.assertIn("org/anterior", [x["repo"] for x in self.alm.calcular()["huggingface"]])

    def test_un_modelo_registrado_por_un_enlace_no_sale_como_huerfano(self):
        hub, real = self._hub_aparte()
        os.symlink(f"{hub}/models--org--propio/snapshots/r/m.gguf", f"{self.v}/atajo.gguf")
        _escribir(f"{real}/blobs/ff/{DIRECTO}", 60_000)
        os.makedirs(f"{self.v}/fuera/Enlazada")
        _escribir(f"{self.v}/fuera/Enlazada/w.safetensors", 5000)
        os.symlink(f"{self.v}/fuera/Enlazada", f"{self.alm.RAIZ}/models/Enlazada")
        self._registrar(atajo=f"{self.v}/atajo.gguf", blob=f"{hub}/blobs/ff/{DIRECTO}",
                        carpeta=f"{self.alm.RAIZ}/models/Enlazada/w.safetensors")
        r = self.alm.calcular()
        repos = {x["repo"]: x for x in r["huggingface"]}
        self.assertEqual([u["modelo"] for u in repos["org/propio"]["usado_por"]], ["atajo"])
        self.assertEqual({c["nombre"]: c["huerfano"] for c in r["modelos"]}["Enlazada"], False)
        propuestas = [e["ruta"] for e in r["propuesta_limpieza"]["elementos"]]
        self.assertFalse([p for p in propuestas if DIRECTO in p or "propio" in p or "Enlazada" in p], propuestas)

    def test_la_limpieza_no_ofrece_la_estructura_propia_vacia(self):
        raiz = self.alm.RAIZ
        propias = ("cache", "generaciones", "llama.cpp", "torch", "imagen", "runtimes", "comfyui", "packs")
        for nombre in (*propias, "elegida/generaciones", "ajena/dentro", "con-enlaces"):
            os.makedirs(f"{raiz}/{nombre}")
        os.symlink(self.v, f"{raiz}/con-enlaces/otro")
        os.symlink(self.v, f"{raiz}/enlazada")
        with mock.patch.object(rutas, "GENERACIONES", f"{raiz}/elegida/generaciones"):
            r = self.alm.calcular()
        vacias = {os.path.basename(e["ruta"]) for e in r["propuesta_limpieza"]["elementos"]
                  if e["tipo"] == "carpeta_vacia"}
        self.assertEqual(vacias, {"vacia", "ajena"})

    def test_la_lectura_guardada_es_de_esa_cache_de_modelos(self):
        guardado = {}
        with mock.patch("gestor_modelos.util.guardar_json", lambda _r, d, *_a: guardado.update(d)), \
                mock.patch("gestor_modelos.util.leer_json", lambda *_a: guardado):
            self.alm.guardar_cache({"estado": "ok", "raiz": self.alm.RAIZ})
            self.assertIsNotNone(self.alm._cache()[0])
            self._hub_aparte()
            self.assertIsNone(self.alm._cache()[0])

    def test_el_volumen_es_el_disco_del_mac_y_no_la_carpeta_del_almacen(self):
        self.assertEqual(self.alm._volumen()["ruta"], "/")

    def test_solo_propone_lo_que_sobra_y_nunca_la_carpeta_que_lo_contiene(self):
        hub, ollama = self.alm.HUB, self.alm.OLLAMA
        _escribir(f"{hub}/models--org--usado/blobs/comun", 900)
        for rev in ("nueva", "vieja"):
            os.symlink("../../blobs/comun", f"{hub}/models--org--usado/snapshots/{rev}/config.json")
        _escribir(f"{ollama}/blobs/sha256-otra", 100)

        def propuestos(tipo):
            return [(e["ruta"], e.get("partes")) for e in self.alm.calcular()["propuesta_limpieza"]["elementos"]
                    if e["tipo"] == tipo]

        repo = f"{hub}/models--org--usado"
        self.assertEqual(propuestos("revision_antigua"), [(f"{repo}/snapshots/vieja", [f"{repo}/blobs/b2"])])
        self.assertEqual([r for r, _ in propuestos("capas_sin_manifiesto")],
                         [f"{ollama}/blobs/sha256-otra", f"{ollama}/blobs/sha256-suelta"])
        with open(f"{ollama}/manifests/registry.ollama.ai/library/mod/roto", "w") as f:
            f.write("{")
        self.assertEqual(propuestos("capas_sin_manifiesto"), [], "un manifiesto sin leer puede citarlas")

    def _con_revision_vieja(self, hub):
        """Un repositorio registrado por su revisión nueva; la vieja tiene un blob propio y otro del almacén común."""
        repo = f"{hub}/models--org--dos"
        _escribir(f"{repo}/blobs/propio", 20_000)
        _escribir(f"{hub}/blobs/ee/{SOLO}", 30_000)
        os.symlink(f"../../blobs/ee/{SOLO}", f"{repo}/blobs/enlace")
        for nombre in ("m", "propio", "enlace"):   # la nueva trae otra versión de los mismos archivos
            _escribir(f"{repo}/snapshots/nueva/{nombre}.gguf", 10)
        os.makedirs(f"{repo}/snapshots/vieja")
        for nombre in ("propio", "enlace"):
            os.symlink(f"../../blobs/{nombre}", f"{repo}/snapshots/vieja/{nombre}.gguf")
        self._registrar(dos=f"{repo}/snapshots/nueva/m.gguf")
        return repo

    def _vieja(self, repo):
        return next((e for r, e in self._propuestas("revision_antigua").items() if r.startswith(repo + "/")), None)

    def test_la_revision_antigua_de_otra_biblioteca_se_propone_blob_a_blob(self):
        repo = self._con_revision_vieja(f"{self._biblioteca_anterior()}/huggingface/hub")
        vieja = self._vieja(repo)
        self.assertEqual((vieja["ruta"], vieja["partes"]),
                         (f"{repo}/snapshots/vieja", [f"{repo}/blobs/enlace", f"{repo}/blobs/propio"]))
        self.assertGreaterEqual(vieja["bytes"], 50_000)
        # Un repositorio del almacén de ahora usa los dos: el archivo propio se queda y del común solo sobraría el enlace.
        otro = f"{self.alm.HUB}/models--org--externo/blobs"
        os.makedirs(otro)
        os.symlink(f"{repo}/blobs/propio", f"{otro}/a")
        self.assertEqual(self._vieja(repo)["partes"], [f"{repo}/blobs/enlace"])
        os.symlink(f"{os.path.dirname(repo)}/blobs/ee/{SOLO}", f"{otro}/b")
        self.assertIsNone(self._vieja(repo), "no liberaría nada")

    def test_la_revision_que_usa_un_modelo_por_un_enlace_se_conserva(self):
        repo = self._con_revision_vieja(self.alm.HUB)
        self.assertIsNotNone(self._vieja(repo))
        for destino in (f"{repo}/snapshots/vieja/propio.gguf", f"{repo}/blobs/propio", f"{repo}/snapshots/vieja"):
            with self.subTest(destino=destino):
                os.symlink(destino, f"{self.v}/atajo")
                self._registrar(dos=f"{repo}/snapshots/nueva/m.gguf", atajo=f"{self.v}/atajo")
                self.assertIsNone(self._vieja(repo))
                os.unlink(f"{self.v}/atajo")

    def test_sin_poder_leer_algo_no_se_propone_ninguna_revision_antigua(self):
        repo = self._con_revision_vieja(f"{self._biblioteca_anterior()}/huggingface/hub")
        _escribir(f"{repo}/refs/main", 4)
        self.assertIsNotNone(self._vieja(repo))
        for ruta in (f"{repo}/refs/main", f"{repo}/refs", f"{repo}/snapshots/nueva", f"{self.alm.HUB}/models--org--externo"):
            with self.subTest(ruta=ruta):
                modo = os.stat(ruta).st_mode
                os.chmod(ruta, 0)
                try:
                    self.assertIsNone(self._vieja(repo))
                    self.assertTrue(self.alm.calcular()["avisos"])
                finally:
                    os.chmod(ruta, modo)
        with mock.patch.object(self.alm.bibliotecas, "exigir_todas", side_effect=OSError("Viejo no está conectado")):
            self.assertIsNone(self._vieja(repo))

    def test_las_capas_sueltas_de_ollama_se_proponen_en_cada_biblioteca(self):
        ollama = f"{self._biblioteca_anterior()}/ollama/models"
        _escribir(f"{ollama}/blobs/sha256-otra", 3000)
        manifiesto = f"{ollama}/manifests/registry.ollama.ai/library/viejo/latest"
        os.makedirs(os.path.dirname(manifiesto))
        with open(manifiesto, "w") as f:
            json.dump({"layers": []}, f)
        sueltas = {f"{self.alm.OLLAMA}/blobs/sha256-suelta", f"{ollama}/blobs/sha256-otra"}
        self.assertEqual(set(self._propuestas("capas_sin_manifiesto")), sueltas)
        self.assertIn("viejo:latest", [o["nombre"] for o in self.alm.calcular()["ollama"]])
        # La que cita el modelo de una y es un enlace a la de la otra no sobra en ninguna.
        os.symlink(f"{self.alm.OLLAMA}/blobs/sha256-suelta", f"{ollama}/blobs/sha256-prestada")
        with open(manifiesto, "w") as f:
            json.dump({"layers": [{"digest": "sha256:prestada"}]}, f)
        self.assertEqual(set(self._propuestas("capas_sin_manifiesto")), {f"{ollama}/blobs/sha256-otra"})
        with open(manifiesto, "w") as f:
            f.write("{")
        self.assertEqual(self._propuestas("capas_sin_manifiesto"), {}, "puede citar las de cualquiera")
        # Una biblioteca que llega por un enlace a la misma carpeta no repite sus modelos.
        shutil.rmtree(ollama)
        os.symlink(self.alm.OLLAMA, ollama)
        self.assertEqual([o["nombre"] for o in self.alm.calcular()["ollama"]], ["mod:latest"])

    def test_una_instantanea_que_no_se_lee_entera_deja_sin_saber_que_blobs_sobran(self):
        repo = self._con_revision_vieja(self.alm.HUB)
        exclusivos = lambda: self.alm._blobs_exclusivos(repo, ["nueva", "vieja"], ["vieja"], [])   # noqa: E731
        self.assertEqual(set(exclusivos()), {f"{repo}/blobs/propio", f"{repo}/blobs/enlace"})
        os.chmod(f"{repo}/snapshots/nueva", 0)
        self.addCleanup(os.chmod, f"{repo}/snapshots/nueva", 0o755)
        self.assertIsNone(exclusivos())

    def _propuestas(self, tipo):
        return {e["ruta"]: e for e in self.alm.calcular()["propuesta_limpieza"]["elementos"] if e["tipo"] == tipo}

    def test_un_blob_comun_es_huerfano_si_no_lo_enlaza_nadie_diga_lo_que_diga_su_lista(self):
        for resto in (".lock", ".refs"):   # ni el cerrojo ni la lista de referencias son un blob
            _escribir(self.comun + resto, 1)
        with open(self.comun + ".refs", "w") as f:
            f.write("models--org--borrado/blobs/aa\n")   # la lista no nombra al repositorio que sí lo enlaza
        with open(self.sin_repo + ".refs", "w") as f:
            f.write("models--org--usado/blobs/bb\n")     # y aquí nombra a uno que ya no lo enlaza
        self.assertEqual(set(self._propuestas("blob_sin_repo")), {self.sin_repo})
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "en"}):
            self.assertIn("(it belonged to models--org--usado)", self._propuestas("blob_sin_repo")[self.sin_repo]["motivo"])
            os.unlink(self.sin_repo + ".refs")
            self.assertIn("no model uses it; if", self._propuestas("blob_sin_repo")[self.sin_repo]["motivo"])

    def test_no_se_propone_lo_que_usa_un_kernel_otra_carpeta_de_la_cache_o_un_enlace_de_fuera(self):
        self.assertIn(self.sin_repo, self._propuestas("blob_sin_repo"))
        enlaces = [f"{self.alm.HUB}/kernels--org--k/blobs/k", f"{self.alm.HUB}/tipo-nuevo--org--k/blobs/k",
                   f"{self.alm.rutas.IMAGEN}/vae/k.safetensors"]
        for enlace in enlaces:
            with self.subTest(enlace=enlace):
                os.makedirs(os.path.dirname(enlace), exist_ok=True)
                os.symlink(self.sin_repo, enlace)
                self.assertEqual(self._propuestas("blob_sin_repo"), {})
                self.assertNotIn("org/k", [r["repo"] for r in self.alm.calcular()["huggingface"]])
                os.unlink(enlace)

    def test_si_un_enlace_no_se_puede_leer_no_se_propone_ningun_blob_comun(self):
        with mock.patch.object(self.alm.rutas, "realpath_acotado", lambda r: None):
            r = self.alm.calcular()
        self.assertFalse([e for e in r["propuesta_limpieza"]["elementos"] if e["tipo"] == "blob_sin_repo"])
        self.assertTrue(r["avisos"])

    def _biblioteca_anterior(self, raiz=None):
        """Declara otra biblioteca de la persona, además de la que se inventaría."""
        raiz = raiz or f"{self.v}/anterior"
        parche = mock.patch.object(self.alm.bibliotecas, "_declaradas", lambda: iter([(raiz, None)]))
        parche.start()
        self.addCleanup(parche.stop)
        return raiz

    def test_se_propone_el_blob_que_nadie_usa_de_cualquiera_de_las_bibliotecas(self):
        suelto = f"{self._biblioteca_anterior()}/huggingface/hub/blobs/dd/{PROPIO}"
        _escribir(suelto, 60_000)
        self.assertEqual(set(self._propuestas("blob_sin_repo")), {self.sin_repo, suelto})

    def test_no_se_propone_el_blob_que_solo_usa_otra_biblioteca(self):
        anterior = self._biblioteca_anterior()
        for enlace in (f"{anterior}/imagen/vae/k.safetensors", f"{anterior}/huggingface/hub/models--org--k/blobs/k",
                       f"{anterior}/huggingface/hub/tipo-nuevo--org--k/blobs/k"):
            with self.subTest(enlace=enlace):
                os.makedirs(os.path.dirname(enlace), exist_ok=True)
                self.assertIn(self.sin_repo, self._propuestas("blob_sin_repo"))
                os.symlink(self.sin_repo, enlace)
                self.assertEqual(self._propuestas("blob_sin_repo"), {})
                os.unlink(enlace)

    def test_con_el_disco_de_una_biblioteca_fuera_no_se_propone_ningun_blob_comun_y_se_dice(self):
        self._biblioteca_anterior("/Volumes/DiscoQueNoEsta/AI")
        r = self.alm.calcular()
        self.assertFalse([e for e in r["propuesta_limpieza"]["elementos"] if e["tipo"] == "blob_sin_repo"])
        self.assertTrue([a for a in r["avisos"] if "conectado" in a], r["avisos"])

    def test_un_repo_huerfano_no_promete_liberar_lo_que_comparte(self):
        olvidado = f"{self.alm.HUB}/models--org--olvidado"
        solo_suyo = f"{self.alm.HUB}/blobs/dd/{'dd' * 32}"
        _escribir(solo_suyo, 9000)
        os.makedirs(f"{olvidado}/blobs")
        os.symlink(self.comun, f"{olvidado}/blobs/b1")
        os.symlink(solo_suyo, f"{olvidado}/blobs/b3")
        propuesta = self._propuestas("huerfano_repo_hf")[olvidado]
        self.assertGreaterEqual(propuesta["bytes"], 11_000)
        self.assertLess(propuesta["bytes"], 50_000)

    def test_la_revision_antigua_no_cuenta_lo_que_usa_otro_repo(self):
        usado = f"{self.alm.HUB}/models--org--usado"
        antes = self._propuestas("revision_antigua")[f"{usado}/snapshots/vieja"]["bytes"]
        os.symlink(self.sin_repo, f"{usado}/blobs/b4")
        os.symlink("../../blobs/b4", f"{usado}/snapshots/vieja/n.gguf")
        _escribir(f"{usado}/snapshots/nueva/n.gguf", 10)
        os.makedirs(f"{self.alm.HUB}/models--org--externo/blobs")
        os.symlink(self.sin_repo, f"{self.alm.HUB}/models--org--externo/blobs/b4")
        self.assertEqual(self._propuestas("revision_antigua")[f"{usado}/snapshots/vieja"]["bytes"], antes)

    def test_sin_volumen_montado(self):
        self.alm.montado = lambda: False
        r = self.alm.calcular()
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "no_montado"))

    def test_cableado(self):
        src = open(entorno.binario_repositorio("modelos-control"), encoding="utf-8").read()
        self.assertIn('"playground", "almacenamiento",', src)
        import io
        from gestor_modelos import app_api
        self.assertEqual(app_api.despachar(["almacenamiento", "--borrar"], io.StringIO(""))["estado"], "error")


if __name__ == "__main__":
    unittest.main()
