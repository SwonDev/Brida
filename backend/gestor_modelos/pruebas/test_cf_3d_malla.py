"""`img2mesh` con TRELLIS.2-4B sobre TRELLIS-Silicon. En un subproceso con GESTOR_PRUEBA y una
carpeta temporal creada por la prueba bajo el aislamiento de pruebas (nunca los reales). Sin motor real,
sin red y sin llavero: el ejecutor, el instalador y el humo son dobles que leen el estado de la carpeta de prueba.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock
from pathlib import Path

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import generar_ejecutores, generar_reglas, rutas  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

NVME_PRUEBAS = os.environ.get("GESTOR_TMP_PRUEBAS", rutas.NVME_PRUEBAS)

COMMIT_PORT = "eaae74ab54e355653c4ab8cc10c27e7461857564"
DEPS_METAL = {
    "mtlbvh": "fe6660bdb7de5a12ea00bd96df2e21bdcbdd40b1",
    "mtldiffrast": "db3186be168a495f43ea095f7311a18a4de0a74c",
    "mtlmesh": "5e6749356ba39b15489c99487f55840d49923da7",
    "mtlgemm": "c2e5d3fa15152bc4aef65773cab1ded5a1855d38",
    "trellis2-apple": "6055b868734af6e12769d229d90580e775fae9f0",
}
COMMIT_T2 = "75fbf0183001ed9876c8dbb35de6b68552ee08bd"
COMMIT_UTILS3D = "9a4eb15e4021b67b12c460c7057d642626897ec8"
PESOS_COMMITS = {
    "microsoft/TRELLIS.2-4B": "af44b45f2e35a493886929c6d786e563ec68364d",
    "microsoft/TRELLIS-image-large": "25e0d31ffbebe4b5a97464dd851910efc3002d96",
    "ZhengPeng7/BiRefNet": "e2bf8e4460fc8fa32bba5ea4d94b3233d367b0e4",
    "facebook/dinov3-vitl16-pretrain-lvd1689m": "ea8dc2863c51be0a264bab82070e3e8836b02d51",
}


def glb_minimo() -> bytes:
    """GLB válido mínimo: cabecera glTF 2 + chunk JSON (asset, scenes, nodes, meshes)."""
    raiz = {"asset": {"version": "2.0", "generator": "prueba"}, "scene": 0,
            "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0}],
            "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
            "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
            "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": 36}],
            "buffers": [{"byteLength": 36}]}
    crudo = json.dumps(raiz, separators=(",", ":")).encode("utf-8")
    crudo += b" " * ((4 - len(crudo) % 4) % 4)
    binario = struct.pack("<3f", 0.0, 0.0, 0.0) + struct.pack("<3f", 1.0, 0.0, 0.0) + struct.pack("<3f", 0.0, 1.0, 0.0)
    binario += b"\x00" * ((4 - len(binario) % 4) % 4)
    total = 12 + 8 + len(crudo) + 8 + len(binario)
    return (struct.pack("<4sII", b"glTF", 2, total) + struct.pack("<II", len(crudo), 0x4E4F534A) + crudo
            + struct.pack("<II", len(binario), 0x004E4942) + binario)


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        # El directorio de GESTOR_PRUEBA y la biblioteca temporal viven bajo el aislamiento de pruebas
        # (BRIDA_TMP), no bajo el volumen de modelos: la prueba corre igual con o sin él montado.
        # El directorio se borra al terminar: la prueba no deja residuo en pruebas-gestor/.
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        d = tempfile.mkdtemp(prefix="gestor-cf3d-", dir=rutas.NVME_PRUEBAS)
        nvme_prueba = os.path.join(d, "nvme")
        os.makedirs(nvme_prueba, exist_ok=True)
        try:
            r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_cf_3d_malla", "-v"],
                               cwd=LIB, capture_output=True, text=True,
                               env={**os.environ, "GESTOR_PRUEBA": d,
                                    "GESTOR_TEST_INTERNO": "1", "GESTOR_PRUEBA_RAIZ": nvme_prueba,
                                    "PYTHONDONTWRITEBYTECODE": "1"})
            self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])
            # El resumen «Ran N tests» lo escribe unittest al final de stderr; ≥1 test ejecutado de verdad.
            self.assertRegex(r.stderr, r"Ran [1-9]\d* tests", "el subproceso no ejecutó ningún test")
        finally:
            shutil.rmtree(d, ignore_errors=True)


class Base(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import generar, motores
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.g, self.rutas, self.motores = generar, rutas, motores
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="cf3d-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        for nombre, valor in (("IMAGEN", os.path.join(self.raiz, "imagen")), ("GENERACIONES", os.path.join(self.raiz, "gen")),
                              ("COMFYUI", os.path.join(self.raiz, "comfyui")), ("HF_HUB", os.path.join(self.raiz, "hub"))):
            p = mock.patch.object(rutas, nombre, valor)
            p.start()
            self.addCleanup(p.stop)

    PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 40

    def entrada(self) -> str:
        # `_entradas` solo admite imágenes bajo AI/generaciones y con firma real PNG, JPEG o WebP.
        ruta = os.path.join(self.rutas.GENERACIONES, "entradas", "objeto.png")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(self.PNG)
        return ruta

    def datos_malla(self, **cambios):
        d = {"version_contrato": 1, "tipo": "3d", "modo": "img2mesh", "motor_id": "trellis-silicon",
             "plantilla": {"id": "trellis-malla", "version": 1}, "modelo": None, "prompt": "", "negativo": "",
             "entradas": [{"rol": "imagen", "ruta": self.entrada()}], "parametros": {}}
        d.update(cambios)
        return d

    def error_malla(self, **cambios):
        with self.assertRaises(self.g.ErrorEntrada) as c:
            self.g.validar(self.datos_malla(**cambios))
        return c.exception.codigo


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestRegistro(Base):
    def test_trellis_fijado_con_sus_sha(self):
        m = self.motores.registro()["trellis-silicon"]
        o = m["origen"]
        self.assertEqual((o["tipo"], o["repo"], o["commit"]), ("github-commit", "sanchez-kim/trellis-silicon", COMMIT_PORT))
        self.assertEqual({d["dir"]: d["commit"] for d in o["deps_metal"]}, DEPS_METAL)
        self.assertEqual((o["trellis2_commit"], o["utils3d_commit"]), (COMMIT_T2, COMMIT_UTILS3D))
        self.assertEqual((m["licencia"], m["binario"], m["humo"], m["clase"]),
                         ("MIT", "trellis-silicon/.venv/bin/python", "trellis-silicon", "runtime_dedicado"))
        self.assertEqual(o["setup"], "setup.sh")
        self.assertEqual({p["repo"]: p["commit"] for p in m["pesos"]}, PESOS_COMMITS)
        # La identidad compuesta lleva el torch del lock del port (requirements.lock: torch 2.12.1).
        self.assertEqual(self.motores.identidad_version(m, "c-eaae74a"), "c-eaae74a+t2.12")

    def test_cada_peso_declara_su_referencia(self):
        m = self.motores.registro()["trellis-silicon"]
        for bloque in m["pesos"]:
            for a in bloque["archivos"]:
                self.assertNotEqual(bool(a.get("sha256")), bool(a.get("git_oid")), f"{bloque['repo']}/{a['ruta']}")
                # El oid git de un peso es el de su puntero LFS: nunca coincide con el contenido descargado.
                self.assertTrue(a.get("sha256") or not a["ruta"].endswith(".safetensors"), f"{bloque['repo']}/{a['ruta']}")
                self.assertGreater(int(a.get("bytes") or 0), 0)
        cond = [b for b in m["pesos"] if b.get("papel") == "condicionador"][0]
        self.assertEqual((cond["licencia"], cond["requiere_aceptacion"]["gated"]), ("dinov3-license", "manual"))

    def test_el_sha256_de_dinov3_reproduce_el_oid_que_publica_hugging_face(self):
        # Hugging Face oculta el sha256 de los repositorios restringidos, pero no el oid git de su puntero LFS.
        cond = next(b for b in self.motores.registro()["trellis-silicon"]["pesos"] if b["papel"] == "condicionador")
        peso = next(a for a in cond["archivos"] if a["ruta"] == "model.safetensors")
        puntero = f"version https://git-lfs.github.com/spec/v1\noid sha256:{peso['sha256']}\nsize {peso['bytes']}\n".encode()
        self.assertEqual(hashlib.sha1(b"blob %d\0" % len(puntero) + puntero).hexdigest(),
                         "5fe30316feaa07b25590197bfad7216e9747863d")

    def test_pide_la_memoria_que_publica_su_port(self):
        def gib(pipeline):
            return self.g.necesidad_bytes({"tipo": "3d", "motor_id": "trellis-silicon",
                                           "parametros": {"pipeline": pipeline}}) / 1024 ** 3
        self.assertEqual((gib("512"), gib("1024")), (20, 24))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestContenidoPesos(Base):
    """La comprobación de contenido de `_pesos_motor` (sha256) tiene prueba y detecta la mutación.

    Se crea la instantánea real bajo la caché HF de prueba y se ejercita el sha256 con archivos de contenido
    conocido. `dentro_nvme` se sustituye por `True` para aislar la comprobación de contenido: el sandbox de
    prueba no tiene el volumen de datos real montado y esa guarda es la validación de ruta, no lo que se prueba aquí.
    """

    def _bloque(self, repo, commit, rel, contenido, sha, gated=False, git_oid=None):
        snap = os.path.join(self.rutas.HF_HUB, "models--" + repo.replace("/", "--"), "snapshots", commit)
        destino = os.path.join(snap, *rel.split("/"))
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        with open(destino, "wb") as f:
            f.write(contenido)
        a = {"ruta": rel, "bytes": len(contenido)}
        if sha:
            a["sha256"] = sha
        if git_oid:
            a["git_oid"] = git_oid
        return {"repo": repo, "commit": commit, "papel": "principal", "gated": gated, "archivos": [a]}

    def _ejecutar(self, bloque):
        with parches_motores.parchear(self.motores, "registro", lambda: {"trellis-silicon": {"pesos": [bloque]}}), \
             mock.patch.object(self.rutas, "dentro_nvme", lambda p: True):
            return self.g._pesos_motor("trellis-silicon")

    def test_sha_correcto_no_falla(self):
        contenido = b"peso-de-prueba"
        self._ejecutar(self._bloque("acme/m", "a" * 40, "m.bin", contenido, hashlib.sha256(contenido).hexdigest()))

    def test_sha_incorrecto_falla(self):
        with self.assertRaises(RuntimeError) as c:
            self._ejecutar(self._bloque("acme/m", "a" * 40, "m.bin", b"peso", "0" * 64))
        self.assertIn("no es el de la lista cerrada", str(c.exception))

    def test_no_gated_sin_sha_falla(self):
        with self.assertRaises(RuntimeError) as c:
            self._ejecutar(self._bloque("acme/m", "a" * 40, "m.bin", b"peso", ""))
        self.assertIn("no declara sha256", str(c.exception))

    def test_restringido_sin_sha_tambien_falla(self):
        with self.assertRaises(RuntimeError) as c:
            self._ejecutar(self._bloque("acme/m", "a" * 40, "m.bin", b"peso", "", gated=True))
        self.assertIn("no declara sha256", str(c.exception))

    def test_idol_pesa_con_git_oid_correcto(self):
        # IDOL con registro real y git_oid correcto debe pasar.
        import subprocess
        idol = self.motores.registro()["idol-sdk"]
        pesos_bloque = idol["pesos"][0]
        contenido = b"peso-de-prueba"
        r = subprocess.run(["git", "hash-object", "--stdin"], input=contenido.decode(), capture_output=True, text=True)
        bloque = {"repo": pesos_bloque["repo"], "commit": pesos_bloque["commit"], "papel": "principal",
                  "archivos": [{"ruta": "config.json", "git_oid": r.stdout.strip()}]}
        snap = os.path.join(self.rutas.HF_HUB, "models--" + bloque["repo"].replace("/", "--"), "snapshots", bloque["commit"])
        os.makedirs(os.path.dirname(os.path.join(snap, "config.json")), exist_ok=True)
        with open(os.path.join(snap, "config.json"), "wb") as f:
            f.write(contenido)
        with parches_motores.parchear(self.motores, "registro", lambda: {"idol-sdk": {"pesos": [bloque]}}), \
             mock.patch.object(self.rutas, "dentro_nvme", lambda p: True):
            pesos = self.g._pesos_motor("idol-sdk")
        self.assertIn("principal", pesos)

    def test_git_oid_incorrecto_falla(self):
        # Un git_oid incorrecto en un peso no restringido debe fallar. El git_oid incorrecto es el
        # mecanismo de integridad de config JSONs sin LFS (sin sha256).
        with self.assertRaises(RuntimeError) as c:
            self._ejecutar(self._bloque("acme/m", "a" * 40, "m.bin", b"peso", None, git_oid="0" * 40))
        self.assertIn("no es el del commit", str(c.exception))

    def test_git_oid_correcto_pasa(self):
        # Un git_oid correcto en un peso no restringido debe pasar.
        import subprocess
        contenido = b"peso-de-prueba"
        r = subprocess.run(["git", "hash-object", "--stdin"], input=contenido.decode(), capture_output=True, text=True)
        oid = r.stdout.strip()
        self._ejecutar(self._bloque("acme/m", "a" * 40, "m.bin", contenido, None, git_oid=oid))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestPlantillaYReceta(Base):
    def test_img2mesh_publicado_con_modelo_fijo(self):
        plantilla = self.g.plantillas()[("trellis-malla", 1)]
        self.assertEqual((plantilla["motor"], plantilla["tipo"], plantilla["modo"]),
                         ("trellis-silicon", "3d", "img2mesh"))
        self.assertEqual(plantilla["entradas_requeridas"], ["imagen"])
        self.assertFalse(plantilla["requiere_prompt"])
        self.assertFalse(plantilla["requiere_modelo"])
        self.assertTrue(plantilla["sha256"])

    def test_receta_congelada_lleva_modelo_revision_licencia(self):
        receta, plantilla, recurso = self.g.validar(self.datos_malla())
        self.assertIsNone(recurso)
        self.assertEqual(receta["modelo"], {"id": "microsoft/TRELLIS.2-4B",
                                            "revision": PESOS_COMMITS["microsoft/TRELLIS.2-4B"], "licencia": "MIT"})
        self.assertEqual(receta["plantilla"]["sha256"], plantilla["sha256"])
        self.assertEqual((receta["parametros"]["pipeline"], receta["parametros"]["pasos"]), ("512", 12))
        self.assertNotIn("prompt", json.dumps(self.g._publica(receta)).replace('"prompt"', ""))

    def test_rechazos_de_validacion(self):
        self.assertEqual(self.error_malla(entradas=[]), "entrada")       # la plantilla se valida antes que el prompt
        self.assertEqual(self.error_malla(modo="img2splat"), "plantilla")        # la plantilla es de img2mesh

    def test_modelo_fijo_fuera_de_la_lista_cerrada_se_rechaza(self):
        reales = self.g.plantillas()
        rota = {**reales[("trellis-malla", 1)],
                "modelo_fijo": {"id": "microsoft/TRELLIS.2-4B", "revision": "f" * 40, "licencia": "MIT"}}
        with mock.patch.object(generar_reglas, "plantillas", lambda: {("trellis-malla", 1): rota}):
            self.assertEqual(self.error_malla(), "plantilla")
        malformada = {**reales[("trellis-malla", 1)], "modelo_fijo": {"id": "microsoft/TRELLIS.2-4B"}}
        with mock.patch.object(generar_reglas, "plantillas", lambda: {("trellis-malla", 1): malformada}):
            self.assertEqual(self.error_malla(), "entrada")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEjecutor(Base):
    def test_ejecutar_con_generador_inyectado(self):
        from gestor_modelos import trellis_ejecutor as te
        salida = os.path.join(self.raiz, "salida")
        os.makedirs(salida)
        glb = os.path.join(salida, "malla.glb")

        def doble(r, pipeline, pasos, semilla):
            self.assertEqual((pipeline, pasos, semilla), ("512", 12, 7))
            self.assertTrue(os.path.isfile(r["imagen"]))
            with open(glb, "wb") as f:
                f.write(glb_minimo())
            return {"glb": glb, "metricas": {"vertices": 8, "triangulos": 12, "backend": "metal",
                                             "carga_s": 1.0, "generacion_s": 2.0, "dispositivo": "mps"}}

        hecho = te.ejecutar({"imagen": self.entrada(), "salida": salida, "pipeline": "512",
                             "pasos": 12, "semilla": 7}, generador=doble)
        self.assertEqual(hecho["evento"], "hecho")
        self.assertEqual(hecho["archivos"][0]["mime"], "model/gltf-binary")
        self.assertTrue(os.path.isfile(glb))
        self.assertEqual(hecho["metricas"]["triangulos"], 12)

    def test_generar_real_con_dobles_de_core(self):
        # Recorre `_generar_real` (sin generador inyectado) con dobles que reproducen la firma y las claves
        # exactas de `trellis_silicon.core` en el commit fijado: load_pipeline(resolución) y
        # generate_glb(pipe, imagen, *, seed, pipeline_type, ...) -> {glb_path, vertices, triangles, gen_time, backend}.
        from gestor_modelos import trellis_ejecutor as te
        salida = os.path.join(self.raiz, "salida")
        os.makedirs(salida)
        glb = os.path.join(salida, "malla.glb")
        recibidos: dict = {}

        class Pipe:
            pass

        class WatchdogEmptyMeshError(Exception):
            pass

        def load_pipeline(resolucion):
            recibidos["load_pipeline"] = resolucion
            return Pipe()

        def generate_glb(pipe, imagen, *, seed, pipeline_type, texture_size, no_texture, output_base, steps):
            recibidos["pipe_es_objeto"] = isinstance(pipe, Pipe)
            recibidos["pipeline_type"] = pipeline_type
            recibidos["seed"] = seed
            with open(glb, "wb") as f:
                f.write(glb_minimo())
            return {"glb_path": glb, "vertices": 8, "triangles": 12, "gen_time": 2.5, "backend": "metal"}

        core = types.ModuleType("trellis_silicon.core")
        core.WatchdogEmptyMeshError = WatchdogEmptyMeshError
        core.load_pipeline = load_pipeline
        core.generate_glb = generate_glb
        image_input = types.ModuleType("trellis_silicon.image_input")
        image_input.open_image = lambda ruta: f"imagen:{ruta}"
        paquete = types.ModuleType("trellis_silicon")
        paquete.__path__ = []
        paquete.core = core
        paquete.image_input = image_input
        torch = types.ModuleType("torch")
        torch.backends = types.SimpleNamespace(mps=types.SimpleNamespace(is_available=lambda: True))
        torch.mps = types.SimpleNamespace(driver_allocated_memory=lambda: 8 * 1024 ** 3)

        with mock.patch.dict(sys.modules, {"trellis_silicon": paquete, "trellis_silicon.core": core,
                                           "trellis_silicon.image_input": image_input, "torch": torch}):
            hecho = te.ejecutar({"imagen": self.entrada(), "salida": salida, "pipeline": "512",
                                 "pasos": 12, "semilla": 7})

        # La resolución viaja como texto hasta pipeline_type; el pipeline cargado va como primer argumento.
        self.assertEqual(recibidos["load_pipeline"], "512")
        self.assertEqual(recibidos["pipeline_type"], "512")
        self.assertTrue(recibidos["pipe_es_objeto"])
        # La métrica lee la clave real `triangles` del pipeline, no una clave inventada.
        self.assertEqual(hecho["metricas"]["triangulos"], 12)
        self.assertEqual(hecho["metricas"]["pipeline"], "512")
        # El evento `hecho` debe ser serializable: ningún objeto se cuela en las métricas.
        json.dumps(hecho)

    def test_errores_de_entrada_y_glb_ausente(self):
        from gestor_modelos import trellis_ejecutor as te
        salida = os.path.join(self.raiz, "salida")
        os.makedirs(salida)
        base = {"imagen": self.entrada(), "salida": salida, "pipeline": "512"}
        with self.assertRaises(ValueError):
            te.ejecutar({**base, "imagen": "/no-existe"})
        with self.assertRaises(ValueError):
            te.ejecutar({**base, "pipeline": "768"})
        with self.assertRaises(ValueError):
            te.ejecutar({**base, "pasos": 0})
        with self.assertRaises(RuntimeError):
            te.ejecutar(base, generador=lambda r, p, s, sem: {"glb": "/no-existe"})

    def test_protocolo_main_con_receta_invalida(self):
        ejecutor = os.path.join(LIB, "gestor_modelos", "trellis_ejecutor.py")
        r = subprocess.run([sys.executable, "-I", ejecutor],
                           input=json.dumps({"imagen": "/no-existe", "salida": self.raiz}),
                           capture_output=True, text=True, timeout=60,
                           env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": self.raiz})
        self.assertEqual(r.returncode, 1)
        eventos = [json.loads(l) for l in r.stdout.strip().splitlines()]
        self.assertEqual([e["evento"] for e in eventos], ["listo", "error"])
        self.assertEqual(eventos[-1]["codigo"], "ejecucion")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestAdaptador(Base):
    @staticmethod
    def turno_ok(trabajo, motor, bytes_modelo):
        import contextlib

        @contextlib.contextmanager
        def ctx():
            yield ""
        return ctx()

    def test_genera_glb_con_procedencia_en_la_receta(self):
        venv = os.path.join(self.raiz, "rt", "actual", "trellis-silicon", ".venv", "bin")
        os.makedirs(venv)
        os.symlink(sys.executable, os.path.join(venv, "python"))
        doble = os.path.join(self.raiz, "trellis_doble.py")
        with open(doble, "w", encoding="utf-8") as f:
            f.write(
                "import json, os, sys\n"
                "r = json.loads(sys.stdin.read())\n"
                "assert os.environ.get('HF_HUB_OFFLINE') == '1', 'sin modo offline'\n"
                "assert os.environ.get('HF_HUB_CACHE'), 'sin caché HF gestionada'\n"
                "assert os.path.isfile(r['imagen']), 'falta la imagen'\n"
                "assert r['pipeline'] == '512' and r['pasos'] == 12 and r['semilla'] == 7, r\n"
                "glb = os.path.join(r['salida'], 'malla.glb')\n"
                "with open(glb, 'wb') as f:\n"
                "    f.write(b'glTF\\x02\\x00\\x00\\x00' + b'\\x00' * 12)\n"
                "print(json.dumps({'evento': 'hecho', 'archivos': [{'ruta': glb, 'mime': 'model/gltf-binary'}],"
                " 'metricas': {'vertices': 8, 'triangulos': 12, 'backend': 'metal', 'dispositivo': 'mps'}}),"
                " flush=True)\n")
        with parches_motores.parchear(self.motores, "binario", lambda m: os.path.join(venv, "python")), \
                mock.patch.object(generar_ejecutores, "EJECUTOR_TRELLIS", doble), \
                mock.patch.object(generar_ejecutores, "_pesos_motor", lambda ident, carpetas=(): {"trellis2": "/x"}):
            sal = self.g.iniciar(self.datos_malla(parametros={"pipeline": "512", "pasos": 12, "seed": 7}),
                                 lanzar=lambda j: None)
            self.assertEqual(sal["estado"], "aceptado", sal.get("error"))
            fin = self.g.ejecutar(sal["job_id"], turno=self.turno_ok)
        est = self.g.estado(sal["job_id"])
        self.assertEqual(fin["estado"], "completado", est.get("error"))
        self.assertEqual([s["mime"] for s in est["salidas"]], ["model/gltf-binary"])
        self.assertTrue(est["salidas"][0]["ruta"].endswith("malla.glb"))
        self.assertEqual((est["metricas"]["vertices"], est["metricas"]["triangulos"], est["metricas"]["backend"]),
                         (8, 12, "metal"))
        receta = os.path.join(est["carpeta"], "receta.json")
        datos = json.load(open(receta, encoding="utf-8"))
        self.assertEqual(datos["modelo"], {"id": "microsoft/TRELLIS.2-4B",
                                           "revision": PESOS_COMMITS["microsoft/TRELLIS.2-4B"], "licencia": "MIT"})
        self.assertEqual(stat.S_IMODE(os.stat(receta).st_mode), 0o600)

    def test_motor_no_instalado_y_pesos_faltantes(self):
        with parches_motores.parchear(self.motores, "binario", lambda m: None):
            sal = self.g.iniciar(self.datos_malla(), lanzar=lambda j: None)
            self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("error", "motor"))
        # Binario real (existe) pero pesos de la lista cerrada ausentes: el trabajo falla con el motivo de descarga.
        python = os.path.join(self.raiz, "python-doble")
        with open(python, "wb") as f:
            f.write(b"#!/bin/sh\n")
        with parches_motores.parchear(self.motores, "binario", lambda m: python), \
                mock.patch.object(generar_ejecutores, "_pesos_motor",
                                  lambda ident, carpetas=(): (_ for _ in ()).throw(
                                      RuntimeError("falta microsoft/TRELLIS.2-4B: descárgalo"))):
            sal = self.g.iniciar(self.datos_malla(), lanzar=lambda j: None)
            self.assertEqual(sal["estado"], "aceptado", sal.get("error"))
            fin = self.g.ejecutar(sal["job_id"], turno=self.turno_ok)
            est = self.g.estado(sal["job_id"])
            self.assertEqual(fin["estado"], "fallido")
            self.assertIn("microsoft/TRELLIS.2-4B", est["error"]["mensaje"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestInstalador(Base):
    def _info(self):
        return {"version": "c-eaae74a+t2.12", "commit": COMMIT_PORT}

    def test_prepara_metaltoolchain_fija_deps_y_ejecuta_setup(self):
        codigo = os.path.join(self.raiz, "trellis-silicon")
        os.makedirs(codigo)
        comandos, runs = [], []

        def correr_fake(orden, cwd=None, timeout=1800):
            comandos.append(orden)
            return ""

        class Resultado:
            def __init__(self, rc=0, out=""):
                self.returncode, self.stdout, self.stderr = rc, out, ""

        def run_fake(orden, **kw):
            runs.append((orden, kw.get("env")))
            if "import PIL" in " ".join(orden):
                return Resultado(0, "13.0.0\n")
            return Resultado()

        revs = {os.path.join(codigo, "TRELLIS.2"): COMMIT_T2,
                os.path.join(codigo, "deps", "utils3d"): COMMIT_UTILS3D}
        for d in self.motores.registro()["trellis-silicon"]["origen"]["deps_metal"]:
            revs[os.path.join(codigo, "deps", d["dir"])] = d["commit"]
        with parches_motores.parchear(self.motores, "_correr", correr_fake), \
                mock.patch.object(self.motores.subprocess, "run", run_fake), \
                parches_motores.parchear(self.motores, "_uv", lambda: "/usr/bin/uv"), \
                parches_motores.parchear(self.motores, "_rev_parse", lambda c: revs.get(c, "")):
            registro = self.motores._preparar_setup(self.motores.registro()["trellis-silicon"],
                                                   self._info(), codigo, "2026-12-12T00:00:00Z", None)
        self.assertEqual(registro["deps_verificadas"], 7)
        self.assertEqual(registro["commit"], COMMIT_PORT)
        # MetalToolchain comprobado antes que nada.
        self.assertEqual(runs[0][0], ["xcrun", "-f", "metal"])
        # setup.sh con TRELLIS.2 fijado y el stack Metal obligatorio.
        setup = [r for r in runs if r[0][0] == "bash" and r[0][1] == "setup.sh"]
        self.assertEqual(len(setup), 1)
        self.assertEqual(setup[0][1]["TRELLIS2_COMMIT"], COMMIT_T2)
        self.assertEqual(setup[0][1]["STRICT_METAL"], "1")

    def test_precarga_las_deps_que_el_script_deja_flotantes(self):
        codigo = os.path.join(self.raiz, "trellis-silicon")
        os.makedirs(codigo)
        comandos = []

        def correr_fake(orden, cwd=None, timeout=1800):
            comandos.append(orden)
            return ""

        class Resultado:
            def __init__(self, rc=0, out=""):
                self.returncode, self.stdout, self.stderr = rc, out, ""

        def run_fake(orden, **kw):
            if "import PIL" in " ".join(orden):
                return Resultado(0, "13.0.0\n")
            return Resultado(0, "")

        revs = {os.path.join(codigo, "TRELLIS.2"): COMMIT_T2,
                os.path.join(codigo, "deps", "utils3d"): COMMIT_UTILS3D}
        for d in self.motores.registro()["trellis-silicon"]["origen"]["deps_metal"]:
            revs[os.path.join(codigo, "deps", d["dir"])] = d["commit"]
        with parches_motores.parchear(self.motores, "_correr", correr_fake), \
                mock.patch.object(self.motores.subprocess, "run", run_fake), \
                parches_motores.parchear(self.motores, "_uv", lambda: "/usr/bin/uv"), \
                parches_motores.parchear(self.motores, "_rev_parse", lambda c: revs.get(c, "")):
            self.motores._preparar_setup(self.motores.registro()["trellis-silicon"],
                                         self._info(), codigo, "2026-12-12T00:00:00Z", None)
        fetches = [c for c in comandos if "fetch" in c]
        self.assertEqual(len(fetches), 5)   # las cinco deps Metal se traen a su SHA fijado
        shas = {c[-1] for c in fetches}
        self.assertEqual(shas, set(DEPS_METAL.values()))

    def test_segunda_pasada_no_repita_lo_fijado(self):
        codigo = os.path.join(self.raiz, "trellis-silicon")
        os.makedirs(codigo)
        comandos = []

        def correr_fake(orden, cwd=None, timeout=1800):
            comandos.append(orden)
            return ""

        class Resultado:
            def __init__(self, rc=0, out=""):
                self.returncode, self.stdout, self.stderr = rc, out, ""

        def run_fake(orden, **kw):
            if "import PIL" in " ".join(orden):
                return Resultado(0, "13.0.0\n")
            return Resultado(0, "")

        # Estado ya instalado: las deps existen en su commit (lo que deja la pasada anterior).
        revs = {os.path.join(codigo, "TRELLIS.2"): COMMIT_T2,
                os.path.join(codigo, "deps", "utils3d"): COMMIT_UTILS3D}
        for d in self.motores.registro()["trellis-silicon"]["origen"]["deps_metal"]:
            carpeta = os.path.join(codigo, "deps", d["dir"])
            os.makedirs(carpeta, exist_ok=True)
            revs[carpeta] = d["commit"]
        with parches_motores.parchear(self.motores, "_correr", correr_fake), \
                mock.patch.object(self.motores.subprocess, "run", run_fake), \
                parches_motores.parchear(self.motores, "_uv", lambda: "/usr/bin/uv"), \
                parches_motores.parchear(self.motores, "_rev_parse", lambda c: revs.get(c, "")):
            self.motores._preparar_setup(self.motores.registro()["trellis-silicon"],
                                         self._info(), codigo, "2026-12-12T00:00:00Z", None)
            self.motores._preparar_setup(self.motores.registro()["trellis-silicon"],
                                         self._info(), codigo, "2026-12-12T00:00:00Z", None)
        self.assertEqual([c for c in comandos if "fetch" in c], [])   # nada se vuelve a clonar

    def test_commit_que_no_cuadra_falla_cerrado(self):
        codigo = os.path.join(self.raiz, "trellis-silicon")
        os.makedirs(codigo)

        class Resultado:
            def __init__(self, rc=0, out=""):
                self.returncode, self.stdout, self.stderr = rc, out, ""

        def run_fake(orden, **kw):
            if "import PIL" in " ".join(orden):
                return Resultado(0, "13.0.0\n")
            return Resultado(0, "")

        revs = {os.path.join(codigo, "TRELLIS.2"): COMMIT_T2,
                os.path.join(codigo, "deps", "utils3d"): COMMIT_UTILS3D,
                os.path.join(codigo, "deps", "mtlgemm"): "a" * 40}   # mtlgemm en otro commit
        for d in self.motores.registro()["trellis-silicon"]["origen"]["deps_metal"]:
            revs.setdefault(os.path.join(codigo, "deps", d["dir"]), d["commit"])
        with parches_motores.parchear(self.motores, "_correr", lambda orden, cwd=None, timeout=1800: ""), \
                mock.patch.object(self.motores.subprocess, "run", run_fake), \
                parches_motores.parchear(self.motores, "_uv", lambda: "/usr/bin/uv"), \
                parches_motores.parchear(self.motores, "_rev_parse", lambda c: revs.get(c, "")):
            with self.assertRaises(self.motores.SinMotor):
                self.motores._preparar_setup(self.motores.registro()["trellis-silicon"],
                                             self._info(), codigo, "2026-12-12T00:00:00Z", None)

    def test_sin_metaltoolchain_no_se_instala_la_ruta_fallback(self):
        codigo = os.path.join(self.raiz, "trellis-silicon")
        os.makedirs(codigo)

        class Resultado:
            def __init__(self, rc=0, out=""):
                self.returncode, self.stdout, self.stderr = rc, out, "sin metal"

        rc = {"valor": 1}

        def run_fake(orden, **kw):
            if orden[0] == "xcrun":
                return Resultado(rc["valor"])
            if orden[0] == "xcodebuild":
                rc["valor"] = 0    # la descarga arregla el xcrun
                return Resultado(0)
            if "import PIL" in " ".join(orden):
                return Resultado(0, "13.0.0")
            return Resultado(0)

        revs = {os.path.join(codigo, "TRELLIS.2"): COMMIT_T2,
                os.path.join(codigo, "deps", "utils3d"): COMMIT_UTILS3D}
        for d in self.motores.registro()["trellis-silicon"]["origen"]["deps_metal"]:
            revs[os.path.join(codigo, "deps", d["dir"])] = d["commit"]
        with parches_motores.parchear(self.motores, "_correr", lambda orden, cwd=None, timeout=1800: ""), \
                mock.patch.object(self.motores.subprocess, "run", run_fake), \
                parches_motores.parchear(self.motores, "_uv", lambda: "/usr/bin/uv"), \
                parches_motores.parchear(self.motores, "_rev_parse", lambda c: revs.get(c, "")):
            self.motores._preparar_setup(self.motores.registro()["trellis-silicon"],
                                         self._info(), codigo, "2026-12-12T00:00:00Z", None)
        # Si la descarga tampoco arregla el xcrun, la instalación aborta con motivo.
        rc["valor"] = 1

        def run_roto(orden, **kw):
            return Resultado(1)

        with parches_motores.parchear(self.motores, "_correr", lambda orden, cwd=None, timeout=1800: ""), \
                mock.patch.object(self.motores.subprocess, "run", run_roto), \
                parches_motores.parchear(self.motores, "_rev_parse", lambda c: revs.get(c, "")):
            with self.assertRaises(self.motores.SinMotor) as c:
                self.motores._preparar_setup(self.motores.registro()["trellis-silicon"],
                                             self._info(), codigo, "2026-12-12T00:00:00Z", None)
        self.assertIn("MetalToolchain", str(c.exception))

    def test_instala_el_lock_con_hashes_y_comprueba_pillow(self):
        # Tras setup.sh se instala el runtime desde el lock con hashes de la unidad (--require-hashes)
        # en el .venv del port y se comprueba que pillow es 13.0.0 (la ruta de las imágenes de terceros).
        codigo = os.path.join(self.raiz, "trellis-silicon")
        os.makedirs(codigo)
        comandos = []

        class Resultado:
            def __init__(self, rc=0, out=""):
                self.returncode, self.stdout, self.stderr = rc, out, ""

        pil = {"valor": "13.0.0"}

        def run_fake(orden, **kw):
            comandos.append(orden)
            if orden[0] == "/usr/bin/uv":
                return Resultado(0, "")
            if "import PIL" in " ".join(orden):
                return Resultado(pil.get("rc", 0), pil["valor"] + "\n")
            return Resultado(0, "")

        revs = {os.path.join(codigo, "TRELLIS.2"): COMMIT_T2,
                os.path.join(codigo, "deps", "utils3d"): COMMIT_UTILS3D}
        for d in self.motores.registro()["trellis-silicon"]["origen"]["deps_metal"]:
            revs[os.path.join(codigo, "deps", d["dir"])] = d["commit"]

        def preparar():
            self.motores._preparar_setup(self.motores.registro()["trellis-silicon"],
                                         self._info(), codigo, "2026-12-12T00:00:00Z", None)

        with parches_motores.parchear(self.motores, "_correr", lambda orden, cwd=None, timeout=1800: ""), \
                mock.patch.object(self.motores.subprocess, "run", run_fake), \
                parches_motores.parchear(self.motores, "_uv", lambda: "/usr/bin/uv"), \
                parches_motores.parchear(self.motores, "_rev_parse", lambda c: revs.get(c, "")):
            preparar()   # pillow 13.0.0: la sonda no cierra
            lock = [c for c in comandos if c[0] == "/usr/bin/uv" and "--require-hashes" in c]
            self.assertEqual(len(lock), 1)
            self.assertTrue(lock[0][-1].endswith(os.path.join("locks", "trellis-silicon.lock")))
            pil["valor"] = "12.3.0"   # otra versión: debe abortar con motivo
            with self.assertRaises(self.motores.SinMotor) as c:
                preparar()
            self.assertIn("13.0.0", str(c.exception))
            pil["valor"] = "13.0.0"
            pil["rc"] = 1   # la sonda con rc=1: debe fallar cerrado
            with self.assertRaises(self.motores.SinMotor) as c:
                preparar()
            self.assertIn("13.0.0", str(c.exception))
            self.assertIn("rc=1", str(c.exception))
            pil["rc"] = 0


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestHumo(Base):
    def test_trellis_importa_con_mps(self):
        from gestor_modelos import humo_motores

        class Resultado:
            def __init__(self, rc, out):
                self.returncode, self.stdout, self.stderr = rc, out, ""

        with mock.patch.object(humo_motores.subprocess, "run", lambda *a, **k: Resultado(0, "MPS 2.12.1\n")):
            estado, detalle = humo_motores._trellis("/rt/python", "/raiz")
            self.assertEqual(estado, "ok")
            self.assertIn("2.12.1", detalle)
        with mock.patch.object(humo_motores.subprocess, "run", lambda *a, **k: Resultado(0, "SIN_MPS 2.12.1\n")):
            estado, _ = humo_motores._trellis("/rt/python", "/raiz")
            self.assertEqual(estado, "fallo")
        with mock.patch.object(humo_motores.subprocess, "run", lambda *a, **k: Resultado(1, "")):
            estado, _ = humo_motores._trellis("/rt/python", "/raiz")
            self.assertEqual(estado, "fallo")
        # El humo del registro es trellis-silicon, así que el dispatch cae en esta rama.
        self.assertEqual(self.motores.registro()["trellis-silicon"]["humo"], "trellis-silicon")


if __name__ == "__main__":
    unittest.main()