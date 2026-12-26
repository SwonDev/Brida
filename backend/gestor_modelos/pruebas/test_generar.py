"""`generar` de imagen. En un subproceso con GESTOR_PRUEBA y una carpeta temporal creada por la prueba bajo el
aislamiento de pruebas (nunca datos reales). Sin motores reales: los adaptadores son dobles."""
from __future__ import annotations

import hashlib
import io
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import casos_deteccion as banco   # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
NVME_PRUEBAS = os.environ.get("GESTOR_TMP_PRUEBAS", rutas.NVME_PRUEBAS)
CANARIO = "canario-b20-7f3a9c una casa azul junto al mar"
SHA = "c" * 64


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        # A4: con BRIDA_TMP relativo el subproceso calcula otra NVME_PRUEBAS que el envoltorio y rechaza
        # GESTOR_PRUEBA; se resuelve a ruta absoluta antes de usarse y se rechaza una vacía.
        bt = os.environ.get("BRIDA_TMP", "").strip()
        if not bt:
            raise RuntimeError("BRIDA_TMP vacía o ausente: el envoltorio de b20 necesita una raíz temporal")
        os.environ["BRIDA_TMP"] = str(Path(bt).resolve())
        # La carpeta temporal vive bajo el aislamiento de pruebas (BRIDA_TMP), no bajo el volumen de modelos:
        # la prueba corre igual con o sin él montado.
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        caja = tempfile.mkdtemp(prefix="gestor-b20-", dir=rutas.NVME_PRUEBAS)
        try:
            r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_generar", "-v"],
                               cwd=LIB, capture_output=True, text=True,
                               env={**{k: v for k, v in os.environ.items() if k != "GESTOR_PRUEBA_RAIZ"},
                                "GESTOR_PRUEBA": caja,
                                    "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        finally:
            shutil.rmtree(caja, ignore_errors=True)  # El sandbox del subproceso no deja residuos
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class Base(unittest.TestCase):
    def setUp(self):
        _firma_clave.sin_firma(self)
        from gestor_modelos import generar, motores, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.g, self.rutas = generar, rutas
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="b20-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        for nombre, valor in (("IMAGEN", os.path.join(self.raiz, "imagen")), ("GENERACIONES", os.path.join(self.raiz, "gen")),
                              ("COMFYUI", os.path.join(self.raiz, "comfyui")), ("HF_HUB", os.path.join(self.raiz, "hub"))):
            p = mock.patch.object(rutas, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        nvme_prueba = os.path.join(self.raiz, "nvme")
        os.makedirs(nvme_prueba, exist_ok=True)
        p = mock.patch.object(rutas, "NVME", nvme_prueba)
        p.start()
        self.addCleanup(p.stop)
        self.ckpt = self.modelo("checkpoints/SDXL 1.0/prueba.safetensors", base="SDXL 1.0")
        p = parches_motores.parchear(motores, "binario", lambda m: f"/runtimes/{m}/actual/bin")
        p.start()
        self.addCleanup(p.stop)

    def modelo(self, rel, base=None, marcas=None, sha=SHA, nombre="Prueba"):
        ruta = os.path.join(self.rutas.IMAGEN, rel)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as fichero:
            fichero.write(banco.pesos(rel))
        ficha = {"origen": "civitai", "nombre": nombre, "baseModel": base, "sha256": sha, **(marcas or {})}
        with open(ruta + ".civitai.json", "w", encoding="utf-8") as fichero:
            json.dump(ficha, fichero)
        return rel

    def datos(self, **cambios):
        d = {"version_contrato": 1, "tipo": "imagen", "modo": "txt2img", "motor_id": "comfyui",
             "plantilla": {"id": "sdxl-txt2img", "version": 1}, "modelo": {"id": self.ckpt, "sha256": SHA},
             "prompt": CANARIO, "negativo": "", "parametros": {"pasos": 4, "seed": 7}}
        d.update(cambios)
        return d

    def error(self, **cambios):
        with self.assertRaises(self.g.ErrorEntrada) as c:
            self.g.validar(self.datos(**cambios))
        return c.exception.codigo


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestValidar(Base):
    def test_receta_congelada(self):
        receta, plantilla, recurso = self.g.validar(self.datos())
        self.assertEqual(receta["plantilla"]["sha256"], plantilla["sha256"])
        self.assertEqual((receta["modelo"]["sha256"], receta["modelo"]["familia"]), (SHA, "sdxl"))
        self.assertEqual((receta["parametros"]["ancho"], receta["parametros"]["pasos"], receta["parametros"]["seed"]),
                         (1024, 4, 7))
        self.assertTrue(receta["contenido_adultos"])                        # activado por omisión
        self.assertNotIn("prompt", json.dumps(self.g._publica(receta)).replace('"prompt"', ""))
        self.assertNotIn(CANARIO, json.dumps(self.g._publica(receta)))

    def test_rechazos_de_entrada(self):
        self.assertEqual(self.error(grafo={"1": {}}), "entrada")                 # nunca un grafo libre
        self.assertEqual(self.error(tipo="video"), "no_disponible")
        self.assertEqual(self.error(modo="video"), "no_disponible")
        self.assertEqual(self.error(modo="img2img"), "plantilla")                # la plantilla es de txt2img
        self.assertEqual(self.error(loras=[{"id": "x"}]), "recurso")
        self.assertEqual(self.error(motor_id="ollama"), "entrada")
        self.assertEqual(self.error(plantilla={"id": "sdxl-txt2img", "version": 9}), "plantilla")
        self.assertEqual(self.error(plantilla={"id": "mflux-flux", "version": 1}), "plantilla")   # otro motor
        self.assertEqual(self.error(modelo={"id": self.ckpt, "sha256": "d" * 64}), "hash")
        self.assertEqual(self.error(modelo={"id": "../../etc/passwd", "sha256": SHA}), "recurso")
        self.assertEqual(self.error(prompt="  "), "entrada")
        self.assertEqual(self.error(prompt="a\x00b"), "entrada")
        self.assertEqual(self.error(parametros={"ancho": 1001}), "entrada")       # múltiplo de 8
        self.assertEqual(self.error(parametros={"pasos": 0}), "entrada")
        self.assertEqual(self.error(parametros={"sampler": "rm -rf"}), "entrada")
        self.assertEqual(self.error(parametros={"otro": 1}), "entrada")
        self.assertEqual(self.error(parametros={"seed": True}), "entrada")

    def test_familia_y_negativo_de_flux(self):
        flux = self.modelo("checkpoints/Flux.1 D/flux.safetensors", base="Flux.1 D")
        self.assertEqual(self.error(modelo={"id": flux, "sha256": SHA}), "plantilla")   # sdxl con un Flux
        datos = self.datos(modelo={"id": flux, "sha256": SHA}, plantilla={"id": "flux-txt2img", "version": 1},
                           parametros={})
        self.assertEqual(self.g.validar(datos)[0]["modelo"]["familia"], "flux")
        with self.assertRaises(self.g.ErrorEntrada):
            self.g.validar({**datos, "negativo": "borroso"})                         # Flux no tiene rama negativa

    def test_repo_de_mflux_en_la_cache_de_hf(self):
        rev = "a" * 40
        snap = os.path.join(self.rutas.HF_HUB, "models--mflux-community--flux2-klein-4b-mflux-q4", "snapshots", rev)
        for d in ("transformer", "vae", "text_encoder"):
            os.makedirs(os.path.join(snap, d))
            open(os.path.join(snap, d, "0.safetensors"), "wb").write(banco.pesos("0.safetensors"))
        r = next(r for r in self.g.recursos() if r["motor"] == "mflux")
        self.assertEqual((r["id"], r["familia"], r["revision"]), (f"hf:mflux-community/flux2-klein-4b-mflux-q4@{rev}",
                                                                  "flux2", rev))
        datos = self.datos(motor_id="mflux", plantilla={"id": "mflux-flux2", "version": 1},
                           modelo={"id": r["id"], "revision": rev}, parametros={"pasos": 4, "seed": 1})
        receta, plantilla, _ = self.g.validar(datos)
        self.assertEqual((plantilla["binario"], receta["parametros"]["pasos"]), ("mflux-generate-flux2", 4))
        self.assertEqual(self.error(motor_id="mflux", plantilla={"id": "mflux-flux2", "version": 1},
                                    modelo={"id": r["id"], "revision": "b" * 40}), "hash")
        self.assertEqual(self.error(motor_id="mflux", plantilla={"id": "mflux-flux", "version": 1},
                                    modelo={"id": r["id"], "revision": rev}), "plantilla")    # FLUX.1 con un FLUX.2

    def test_clasificacion_imagen_mflux(self):
        from gestor_modelos import hf
        info = {"repo": "mflux-community/flux-1-schnell-mflux-q4", "library_name": "mflux", "pipeline_tag": "text-to-image",
                "tags": ["mflux", "mlx", "safetensors"], "config": {},
                "archivos": [{"ruta": "transformer/0.safetensors", "tam": 9}, {"ruta": "vae/0.safetensors", "tam": 9}]}
        c = hf.clasificar(info)
        self.assertEqual((c["formato"], c["tipo"]), ("imagen-mflux", "imagen"))   # ni MLX de chat ni checkpoint

    def test_png_sin_metadatos(self):
        """MFLUX metía el prompt en el PNG (prueba real): toda imagen de la carpeta sale sin texto ni EXIF."""
        import struct
        import zlib

        def bloque(tipo, datos):
            return struct.pack(">I", len(datos)) + tipo + datos + struct.pack(">I", zlib.crc32(tipo + datos) & 0xFFFFFFFF)
        ihdr = bloque(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 0, 0, 0, 0))
        idat = bloque(b"IDAT", zlib.compress(b"\x00\x00"))
        png = (b"\x89PNG\r\n\x1a\n" + ihdr + bloque(b"tEXt", b"prompt\x00" + CANARIO.encode()) + idat
               + bloque(b"eXIf", CANARIO.encode()) + bloque(b"IEND", b""))
        ruta = os.path.join(self.raiz, "x.png")
        open(ruta, "wb").write(png)
        self.assertTrue(self.g.sin_metadatos_png(ruta))
        limpio = open(ruta, "rb").read()
        self.assertNotIn(CANARIO.encode(), limpio)
        self.assertEqual(limpio, b"\x89PNG\r\n\x1a\n" + ihdr + idat + bloque(b"IEND", b""))   # píxeles intactos
        self.assertFalse(self.g.sin_metadatos_png(ruta))
        open(ruta, "wb").write(png[:-6] + b"roto!!")
        with self.assertRaises(RuntimeError):
            self.g.sin_metadatos_png(ruta)

    def test_modelo_base_de_mflux(self):
        p = self.g.plantillas()
        self.assertEqual(self.g.base_de_mflux("mflux-community/flux2-klein-4b-mflux-q4", p[("mflux-flux2", 1)]),
                         "flux2-klein-4b")
        self.assertEqual(self.g.base_de_mflux("mflux-community/flux-1-schnell-mflux-q4", p[("mflux-flux", 1)]), "schnell")
        with self.assertRaises(RuntimeError):
            self.g.base_de_mflux("org/desconocido", p[("mflux-flux", 1)])

    def test_lora_no_es_un_modelo(self):
        lora = self.modelo("loras/SDXL 1.0/estilo.safetensors", base="SDXL 1.0")
        self.assertEqual(self.error(modelo={"id": lora, "sha256": SHA}), "recurso")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEtapa2(Base):
    """img2img, inpaint, upscale y varias LoRA."""
    PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 40

    def imagen(self, nombre="entrada.png", datos=None):
        ruta = os.path.join(self.rutas.GENERACIONES, "entradas", nombre)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        open(ruta, "wb").write(datos if datos is not None else self.PNG)
        return ruta

    def lora(self, rel="loras/SDXL 1.0/estilo.safetensors", base="SDXL 1.0", **kw):
        return self.modelo(rel, base=base, sha="d" * 64, **kw)

    def test_img2img_con_entrada_validada(self):
        ruta = self.imagen()
        receta, _, _ = self.g.validar(self.datos(modo="img2img", plantilla={"id": "sdxl-img2img", "version": 1},
                                                 entradas=[{"rol": "imagen", "ruta": ruta}], parametros={"denoise": 0.4}))
        e = receta["entradas"][0]
        self.assertEqual((e["rol"], e["mime"], e["extension"], receta["parametros"]["denoise"]), ("imagen", "image/png", ".png", 0.4))
        self.assertEqual(e["sha256"], self.g._sha_archivo(ruta))
        base = dict(modo="img2img", plantilla={"id": "sdxl-img2img", "version": 1})
        self.assertEqual(self.error(**base), "entrada")                                       # falta la imagen
        self.assertEqual(self.error(**base, entradas=[{"rol": "imagen", "ruta": "/etc/hosts"}]), "entrada")
        self.assertEqual(self.error(**base, entradas=[{"rol": "imagen", "ruta": self.imagen("x.png", b"no es png")}]),
                         "entrada")                                                           # por contenido
        enlace = os.path.join(self.rutas.GENERACIONES, "entradas", "enlace.png")
        os.symlink(ruta, enlace)
        self.assertEqual(self.error(**base, entradas=[{"rol": "imagen", "ruta": enlace}]), "entrada")
        self.assertEqual(self.error(**base, entradas=[{"rol": "mascara", "ruta": ruta}]), "entrada")   # rol equivocado

    def test_inpaint_pide_imagen_y_mascara(self):
        im, ma = self.imagen("i.png"), self.imagen("m.png")
        base = dict(modo="inpaint", plantilla={"id": "sdxl-inpaint", "version": 1})
        self.assertEqual(self.error(**base, entradas=[{"rol": "imagen", "ruta": im}]), "entrada")
        receta, plantilla, _ = self.g.validar(self.datos(**base, entradas=[{"rol": "imagen", "ruta": im},
                                                                           {"rol": "mascara", "ruta": ma}]))
        g = self.g.grafo_comfyui(plantilla, receta, "p", {"imagen": "j/imagen.png", "mascara": "j/mascara.png"})
        self.assertEqual((g["4"]["inputs"]["image"], g["5"]["inputs"]["image"]), ("j/imagen.png", "j/mascara.png"))

    def test_upscale_sin_modelo_ni_prompt_y_con_modelo(self):
        ruta = self.imagen()
        simple = dict(modo="upscale", plantilla={"id": "upscale-simple", "version": 1}, modelo=None, prompt="",
                      entradas=[{"rol": "imagen", "ruta": ruta}], parametros={"factor": 2.0})
        receta, _, recurso = self.g.validar(self.datos(**simple))
        self.assertEqual((receta["modelo"], recurso), (None, None))
        self.assertEqual(self.error(**{**simple, "prompt": "algo"}), "entrada")
        up = self.modelo("upscale_models/4x.safetensors", sha="e" * 64)
        receta, plantilla, _ = self.g.validar(self.datos(modo="upscale", plantilla={"id": "upscale-modelo", "version": 1},
                                                         modelo={"id": up, "sha256": "e" * 64}, prompt="",
                                                         entradas=[{"rol": "imagen", "ruta": ruta}], parametros={}))
        g = self.g.grafo_comfyui(plantilla, receta, "p", {"imagen": "j/imagen.png"})
        self.assertEqual(g["2"]["inputs"]["model_name"], "4x.safetensors")
        self.assertEqual(self.error(modo="upscale", plantilla={"id": "upscale-modelo", "version": 1}, prompt="",
                                    entradas=[{"rol": "imagen", "ruta": ruta}]), "recurso")   # un checkpoint no vale

    def test_varias_loras_en_cadena(self):
        ids = [self.lora(f"loras/SDXL 1.0/estilo-{i}.safetensors") for i in range(1, 41)]
        loras = [{"id": ident, "sha256": "d" * 64, "peso_modelo": 0.8 if i == 0 else 1.0,
                  "peso_clip": 0.5 if i == 0 else 1.0} for i, ident in enumerate(ids)]
        receta, plantilla, _ = self.g.validar(self.datos(loras=loras))
        g = self.g.grafo_comfyui(plantilla, receta, "p")
        self.assertEqual(len([n for n in g if n.startswith("lora")]), 40)
        self.assertEqual((g["lora1"]["inputs"]["model"], g["lora2"]["inputs"]["model"],
                          g["lora40"]["inputs"]["model"]), (["1", 0], ["lora1", 0], ["lora39", 0]))
        self.assertEqual((g["lora1"]["inputs"]["lora_name"], g["lora1"]["inputs"]["strength_clip"]),
                         (os.path.join("SDXL 1.0", "estilo-1.safetensors"), 0.5))
        self.assertEqual(g["5"]["inputs"]["model"], ["lora40", 0])                # el muestreador usa toda la cadena
        self.assertEqual(g["2"]["inputs"]["clip"], ["lora40", 1])
        self.assertEqual(g["6"]["inputs"]["vae"], ["1", 2])                       # el VAE sigue del checkpoint

    def test_cadena_no_pisa_un_nodo_de_plantilla_con_el_mismo_nombre(self):
        ident = self.lora()
        receta, plantilla, _ = self.g.validar(self.datos(loras=[{"id": ident, "sha256": "d" * 64}]))
        plantilla["grafo"]["lora1"] = {"class_type": "NodoDePlantilla", "inputs": {"model": ["1", 0]}}

        grafo = self.g.grafo_comfyui(plantilla, receta, "p")

        self.assertEqual(grafo["lora1"]["class_type"], "NodoDePlantilla")
        self.assertEqual(grafo["lora2"]["inputs"]["model"], ["1", 0])
        self.assertEqual(grafo["5"]["inputs"]["model"], ["lora2", 0])

    def test_rechazos_de_loras(self):
        a = self.lora()
        flux = self.lora("loras/Flux.1 D/f.safetensors", base="Flux.1 D")
        menor = self.lora("loras/SDXL 1.0/m.safetensors", marcas={"minor": True})
        sexual = self.lora("loras/SDXL 1.0/s.safetensors", nombre="nude child")
        self.assertEqual(self.error(loras=[{"id": flux, "sha256": "d" * 64}]), "plantilla")    # otra familia
        self.assertEqual(self.error(loras=[{"id": a, "sha256": "0" * 64}]), "hash")
        self.assertEqual(self.error(loras=[{"id": a, "sha256": "d" * 64}] * 2), "entrada")    # repetida
        self.assertEqual(self.error(loras=[{"id": a, "sha256": "d" * 64, "peso_modelo": 3}]), "entrada")
        self.assertEqual(self.error(loras=[{"id": menor, "sha256": "d" * 64}]), "contenido")
        self.assertEqual(self.error(loras=[{"id": sexual, "sha256": "d" * 64}]), "contenido")
        self.assertEqual(self.error(modo="upscale", plantilla={"id": "upscale-simple", "version": 1}, modelo=None,
                                    prompt="", entradas=[{"rol": "imagen", "ruta": self.imagen()}],
                                    loras=[{"id": a, "sha256": "d" * 64}]), "plantilla")    # no aplica LoRA

    def test_copia_de_entradas_comprueba_el_hash(self):
        ruta = self.imagen()
        receta, _, _ = self.g.validar(self.datos(modo="img2img", plantilla={"id": "sdxl-img2img", "version": 1},
                                                 entradas=[{"rol": "imagen", "ruta": ruta}]))
        nombres = self.g._copiar_entradas(receta, "job1")
        copia = os.path.join(self.rutas.GENERACIONES, "entradas", "job1", "imagen.png")
        self.assertEqual((nombres, open(copia, "rb").read()), ({"imagen": "job1/imagen.png"}, self.PNG))
        open(ruta, "wb").write(self.PNG + b"cambio")
        with self.assertRaises(RuntimeError):
            self.g._copiar_entradas(receta, "job2")

    def test_contrato_de_recursos_para_la_app(self):
        self.lora()
        d = self.g.recursos_contrato()
        self.assertTrue(d["motores"]["comfyui"]["aplica_lora"])
        self.assertTrue(d["motores"]["mflux"]["aplica_lora"])
        lora = next(r for r in d["recursos"] if r["carpeta"] == "loras")
        self.assertEqual(lora["plantillas"], ["sdxl-img2img@v1", "sdxl-inpaint@v1", "sdxl-txt2img@v1"])
        simple = next(p for p in d["plantillas"] if p["id"] == "upscale-simple")
        self.assertEqual((simple["requiere_modelo"], simple["requiere_prompt"], simple["entradas_requeridas"]),
                         (False, False, ["imagen"]))
        self.assertNotIn("loras_max", d["limites"])
        for nodo in ("LoadImage", "LoadImageMask", "SetLatentNoiseMask", "ImageCompositeMasked",
                     "UpscaleModelLoader", "ImageUpscaleWithModel", "ImageScaleBy"):
            self.assertIn(nodo, self.g.nodos_comfyui())                           # la prueba de humo los exige


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestContenido(Base):
    def test_exclusiones_fijas(self):
        menor = self.modelo("checkpoints/SDXL 1.0/m.safetensors", base="SDXL 1.0", marcas={"minor": True})
        self.assertEqual(self.error(modelo={"id": menor, "sha256": SHA}), "contenido")
        for prompt in ("a nude child", "niña desnuda", "16 years old, nsfw", "explicit loli", "colegiala erótica"):
            self.assertEqual(self.error(prompt=prompt), "contenido", prompt)
        poi = self.modelo("checkpoints/SDXL 1.0/p.safetensors", base="SDXL 1.0", marcas={"poi": True})
        self.assertEqual(self.error(modelo={"id": poi, "sha256": SHA}, prompt="naked portrait"), "contenido")

    def test_lo_que_si_se_permite(self):
        poi = self.modelo("checkpoints/SDXL 1.0/p.safetensors", base="SDXL 1.0", marcas={"poi": True})
        self.g.validar(self.datos(modelo={"id": poi, "sha256": SHA}, prompt="retrato en un parque"))
        self.g.validar(self.datos(prompt="nude adult woman, 25 years old"))      # adultos: activado por omisión
        self.g.validar(self.datos(prompt="a beach at sunset", negativo="child, nsfw, nude"))   # el negativo excluye
        self.g.validar(self.datos(prompt="18 years old, portrait"))
        self.assertEqual(self.error(prompt="nude adult woman", contenido_adultos=False), "contenido")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestGrafo(Base):
    def test_solo_huecos_tipados(self):
        receta, plantilla, _ = self.g.validar(self.datos())
        g = self.g.grafo_comfyui(plantilla, receta, "imagen/2026-11-24/abc/salida")
        self.assertEqual(g["1"]["inputs"]["ckpt_name"], os.path.join("SDXL 1.0", "prueba.safetensors"))
        self.assertEqual(g["2"]["inputs"]["text"], CANARIO)
        self.assertEqual(g["5"]["inputs"]["steps"], 4)
        self.assertEqual(g["7"]["inputs"]["filename_prefix"], "imagen/2026-11-24/abc/salida")
        self.assertNotIn("$", json.dumps(g).replace(CANARIO, ""))
        self.assertIn("SaveImage", self.g.nodos_comfyui())


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestTrabajo(Base):
    def iniciar(self, **cambios):
        lanzados = []
        sal = self.g.iniciar(self.datos(**cambios), lanzar=lanzados.append)
        return sal, lanzados

    def test_iniciar_devuelve_el_job_y_el_prompt_solo_va_a_la_receta(self):
        from gestor_modelos import trabajos
        sal, lanzados = self.iniciar()
        self.assertEqual((sal["estado"], sal["cancelable"], lanzados), ("aceptado", True, [sal["job_id"]]))
        registro = open(trabajos._ruta(sal["job_id"]), encoding="utf-8").read()
        self.assertNotIn(CANARIO, registro)                                     # ni en ~/.local/state
        receta = os.path.join(sal["carpeta"], "receta.json")
        self.assertIn(CANARIO, open(receta, encoding="utf-8").read())
        self.assertEqual(stat.S_IMODE(os.stat(receta).st_mode), 0o600)
        self.assertTrue(sal["carpeta"].startswith(os.path.join(self.rutas.GENERACIONES, "imagen")))
        self.assertIsNone(self.g.estado("no-existe"))
        claves = {"version_contrato", "job_id", "tipo", "estado", "paso", "cancelable", "progreso", "vista_previa",
                  "salidas", "aplazado", "receta", "carpeta", "metricas", "red", "lee_llavero", "error",
                  "efimero", "guardada", "efimera_huella",                   # Aditivas, siempre presentes
                  "componentes", "espera", "construccion"}                  # componentes, cola de memoria y versiones de un objeto por piezas
        self.assertEqual(set(sal), claves)

    def test_sin_motor_instalado(self):
        from gestor_modelos import motores
        with parches_motores.parchear(motores, "binario", lambda m: None):
            sal = self.g.iniciar(self.datos(), lanzar=lambda j: None)
        self.assertEqual((sal["estado"], sal["error"]["codigo"], sal["job_id"]), ("error", "motor", None))

    def ejecutar(self, adaptador=None, turno=None):
        sal, _ = self.iniciar()
        fin = self.g.ejecutar(sal["job_id"], adaptadores={"comfyui": adaptador or self.adaptador_ok},
                              turno=turno or self.turno_ok)
        return sal, fin, self.g.estado(sal["job_id"])

    @staticmethod
    def turno_ok(trabajo, motor, bytes_modelo):
        import contextlib

        @contextlib.contextmanager
        def ctx():
            yield ""
        return ctx()

    def adaptador_ok(self, trabajo, receta, plantilla, carpeta):
        for m in ("listo", "aceptado", "primer_paso", "fin"):
            trabajo.marca(m)
        trabajo.publicar(progreso={"hechos": 4, "total": 4, "unidad": "pasos"})
        ruta = os.path.join(carpeta, "salida_00001_.png")
        with open(ruta, "wb") as fichero:
            fichero.write(b"\x89PNG imagen")
        return [{"ruta": ruta, "mime": "image/png", "bytes": 11, "sha256": self.g._sha_archivo(ruta)}]

    def test_completado_con_salidas_y_receta(self):
        sal, fin, est = self.ejecutar()
        self.assertEqual((fin["estado"], est["estado"], len(est["salidas"])), ("completado", "completado", 1))
        self.assertEqual(est["vista_previa"]["ruta"], est["salidas"][0]["ruta"])
        with open(os.path.join(sal["carpeta"], "receta.json"), encoding="utf-8") as archivo:
            receta = json.load(archivo)
        self.assertEqual(receta["salidas"][0]["sha256"], est["salidas"][0]["sha256"])
        m = est["metricas"]
        self.assertEqual((m["tipo"], m["pasos"], m["imagenes"], m["resolucion"]), ("imagen", 4, 1, "1024x1024"))
        self.assertEqual(receta["metricas"]["resolucion"], "1024x1024")
        # El tiempo solo vale para el Mac que lo midió: la receta dice cuál fue.
        self.assertIn("chip", receta["metricas"])
        self.assertIn("nucleos_gpu", receta["metricas"])

    def test_ejecutar_cierra_la_receta_que_lee(self):
        nvme_prueba = os.path.join(self.raiz, "nvme")
        os.makedirs(nvme_prueba, exist_ok=True)
        with mock.patch.object(self.rutas, "NVME", nvme_prueba):
            sal, _ = self.iniciar()
        apertura_real = open
        recetas_abiertas = []

        def observar_apertura(ruta, *args, **kwargs):
            try:
                es_receta = os.path.basename(os.fspath(ruta)) == "receta.json"
            except TypeError:
                es_receta = False
            fichero = apertura_real(ruta, *args, **kwargs)
            if es_receta:
                recetas_abiertas.append(fichero)
            return fichero

        with mock.patch.object(self.rutas, "NVME", nvme_prueba):
            with mock.patch("builtins.open", side_effect=observar_apertura):
                self.g.ejecutar(sal["job_id"], adaptadores={"comfyui": self.adaptador_ok}, turno=self.turno_ok)

        self.assertTrue(recetas_abiertas)
        self.assertTrue(all(fichero.closed for fichero in recetas_abiertas))

    def test_metricas_de_imagen(self):
        marcas = {"listo": 12.0, "aceptado": 12.5, "primer_paso": 15.5, "fin": 19.5}
        m = self.g.metricas_imagen(marcas, 10.0, {"motor_id": "comfyui", "parametros": {"pasos": 8, "ancho": 832,
                                                                                         "alto": 832}}, 2)
        self.assertEqual((m["duracion_s"], m["arranque_s"], m["carga_s"], m["generacion_s"], m["segundos_por_paso"],
                          m["segundos_por_imagen"], m["imagenes_por_s"], m["resolucion"]),
                         (9.5, 2.0, 3.0, 4.0, 0.5, 3.5, 0.2857, "832x832"))
        vacia = self.g.metricas_imagen({}, 10.0, {"parametros": {}}, 0)
        self.assertIsNone(vacia["carga_s"])
        self.assertIsNone(vacia["segundos_por_imagen"])         # sin dato, null; nunca una cifra inventada

    def test_aplazado_sin_estados_nuevos(self):
        import contextlib

        @contextlib.contextmanager
        def sin_sitio(trabajo, motor, b):
            yield None
        _, _, est = self.ejecutar(turno=sin_sitio)
        self.assertEqual(est["estado"], "completado")
        self.assertIn("no se desplazó a nadie", est["aplazado"]["motivo"])

    def test_cancelado_y_fallido(self):
        def cancela(*a):
            raise self.g.Cancelado()
        _, _, est = self.ejecutar(adaptador=cancela)
        self.assertEqual((est["estado"], est["error"]["codigo"]), ("cancelado", "cancelado"))

        def rompe(*a):
            raise RuntimeError(f"ComfyUI salió con 1: {CANARIO}")
        sal, _, est = self.ejecutar(adaptador=rompe)
        self.assertEqual(est["estado"], "fallido")

    def test_cancelar_antes_de_arrancar_y_terminal(self):
        sal, _ = self.iniciar()
        self.assertEqual(self.g.cancelar(sal["job_id"])["estado"], "cancelado")
        self.assertEqual(self.g.cancelar(sal["job_id"])["error"]["codigo"], "terminal")

    def test_turno_cola_de_uno_y_memoria(self):
        sal, _ = self.iniciar()
        t = self.g._Trabajo(__import__("gestor_modelos.trabajos", fromlist=["x"]), sal["job_id"])
        with self.g._turno(t, "comfyui", 0, memoria=lambda b: (True, "")) as sitio:
            self.assertEqual(sitio, "")
            self.assertTrue(self.g.motor_ocupado("comfyui"))
            with self.g._turno(t, "comfyui", 0, espera=0, memoria=lambda b: (True, ""), dormir=lambda s: None) as otro:
                self.assertIsNone(otro)                                       # cola de uno por motor
        self.assertFalse(self.g.motor_ocupado("comfyui"))
        with self.g._turno(t, "comfyui", 0, espera=0, memoria=lambda b: (False, "poca"), dormir=lambda s: None) as s:
            self.assertIsNone(s)                                              # sin memoria: aplaza, nunca libera

    def test_cola_publica_quien_ocupa_la_memoria(self):
        # Caso real: un chat cargado ocupa la memoria y la generación espera; la app debe decir quién y cuánto.
        sal, _ = self.iniciar()
        t = self.g._Trabajo(__import__("gestor_modelos.trabajos", fromlist=["x"]), sal["job_id"])
        chats = {"chats": [{"id": "inkling", "nombre": "Inkling 2 Mini", "ocupa_gib": 61.1, "crecimiento_gib": 17.8}],
                 "libre_gib": -6.5}
        with mock.patch("gestor_modelos.memoria.disponible_para_generar", return_value=chats):
            with self.g._turno(t, "comfyui", int(3.1 * 1024 ** 3), espera=0.3, memoria=lambda b: (False, "poca"),
                               dormir=lambda s: None) as s:
                self.assertIsNone(s)
        espera = self.g.estado(sal["job_id"])["espera"]
        self.assertEqual(espera["necesita_gib"], 3.1)
        self.assertEqual(espera["libre_gib"], -6.5)
        self.assertEqual(espera["apagar"], ["inkling"])
        self.assertEqual(espera["ocupantes"], [{"id": "inkling", "nombre": "Inkling 2 Mini", "ocupa_gib": 61.1,
                                                 "crecimiento_gib": 17.8}])
        self.assertIn("poca", espera["motivo"])
        self.assertEqual(espera["causa"], "memoria")

        with self.g._turno(t, "comfyui", 0, memoria=lambda b: (True, ""), dormir=lambda s: None):
            self.assertIsNone(self.g.estado(sal["job_id"])["espera"])   # le tocó: ya no espera

    def _mundo_lleno(self, *, contesta=(), fijados=(), qwen=40.0):
        """Una creación de 30 GB con 5 libres, Qwen y Otro encendidos: (trabajo, encendidos, vueltos a encender, lo que espera)."""
        from gestor_modelos import carga, memoria, retencion, trabajos as tm
        sal, _ = self.iniciar()
        tm.iniciar(sal["job_id"], pid=os.getpid())
        gib, encendidos, vueltos, contesta = {"qwen": qwen, "otro": 3.0}, {"qwen", "otro"}, [], list(contesta)

        def estado():
            return {"libre_gib": 5.0 + sum(g for i, g in gib.items() if i not in encendidos), "disponible_gib": 1.0,
                    "chats": [{"id": i, "nombre": i.title(), "ocupa_gib": gib[i], "crecimiento_gib": 0.0} for i in sorted(encendidos)]}

        def apagar(ident):
            encendidos.discard(ident)
            return {"estado": "aplicado"}

        def volver(ident, apagados):
            vueltos.extend(m["id"] for m in apagados)
            return []
        for objetivo, nombre, valor in (
                (memoria, "disponible_para_generar", estado), (memoria, "catalogo", dict), (carga, "volver_a_encender", volver),
                (carga, "_activo", lambda i: {"activo": i in encendidos}), (carga, "apagar_acordado", apagar),
                (carga, "contestando", lambda i: bool(contesta) and contesta.pop(0)), (retencion, "ultimo_uso", lambda i: 1),
                (retencion, "de", lambda i: {"mantener": i in fijados})):
            parche = mock.patch.object(objetivo, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)
        return self.g._Trabajo(tm, sal["job_id"]), encendidos, vueltos, lambda: self.g.estado(sal["job_id"])

    def _pedir_sitio(self, t, **datos):
        from gestor_modelos import app_api
        return app_api.despachar(["generar", "sitio", "--json-stdin"], stdin=io.StringIO(json.dumps(
            {"version_contrato": 1, "job_id": t.jid, "modelos": ["qwen"], **datos})))

    def _turno_lleno(self, t, encendidos, dormir, **otro):
        return self.g._turno(t, "comfyui", 30 * 1024 ** 3, memoria=lambda b: ("qwen" not in encendidos, "poca"), dormir=dormir, **otro)

    def test_la_persona_puede_hacer_sitio_apagando_lo_que_la_espera_nombra(self):
        """La creación apaga el modelo cuando deja de contestar, y solo el que se ha aceptado."""
        t, encendidos, _, estado = self._mundo_lleno(contesta=[True, False])
        pasos = []

        def dormir(_):
            pasos.append(estado()["paso"])
            if len(pasos) == 1:
                self.assertEqual(estado()["espera"]["apagar"], ["qwen"], "con Otro no bastaría")
                self.assertEqual(self._pedir_sitio(t, modelos=["cualquiera"])["error"]["codigo"], "estado", "solo lo que la espera nombra")
                self.assertEqual(self._pedir_sitio(t, modelos=[])["error"]["codigo"], "entrada")
                self.assertIsNone(self._pedir_sitio(t)["error"])
        self.assertEqual(self._pedir_sitio(t)["error"]["codigo"], "estado", "todavía no espera a nadie")
        with self._turno_lleno(t, encendidos, dormir) as sitio:
            self.assertIsNotNone(sitio)
        self.assertEqual((encendidos, [m["id"] for m in t.apagados]), ({"otro"}, ["qwen"]))
        self.assertIn("esperando a que Qwen termine de contestar", pasos[1])

    def test_no_se_ofrece_apagar_lo_que_la_persona_mantiene_ni_lo_que_no_basta(self):
        for nombre, mundo in (("fijado", {"fijados": ["qwen"]}), ("ni así cabe", {"qwen": 10.0})):
            with self.subTest(nombre):
                t, encendidos, _, estado = self._mundo_lleno(**mundo)

                def dormir(_, t=t, estado=estado):
                    self.assertEqual(estado()["espera"]["apagar"], [])
                    self.assertEqual(self._pedir_sitio(t)["error"]["codigo"], "estado")
                with self._turno_lleno(t, encendidos, dormir, espera=0.05) as sitio:
                    self.assertIsNone(sitio)
                self.assertEqual(encendidos, {"qwen", "otro"})

    def test_apagar_en_el_ultimo_momento_no_aplaza_la_creacion(self):
        t, encendidos, _, _ = self._mundo_lleno()
        t.publicar(espera={"causa": "memoria", "apagar": ["qwen"], "ocupantes": [{"id": "qwen", "nombre": "Qwen"}]})
        self.assertIsNone(self._pedir_sitio(t)["error"])
        with self._turno_lleno(t, encendidos, lambda _: None, espera=0) as sitio:
            self.assertIsNotNone(sitio, "ya hay sitio")

    def test_si_la_creacion_no_sale_el_modelo_que_se_apago_vuelve(self):
        import contextlib
        def falla(*_a):
            raise RuntimeError("el motor no arranca")

        def cancela(*_a):
            raise self.g.Cancelado()

        def con_sitio(hay):
            @contextlib.contextmanager
            def turno(trabajo, motor, b):
                trabajo.apagados.append({"id": "qwen", "nombre": "Qwen"})
                yield hay
            return turno
        for nombre, adaptador, hay, vuelve in (("falla", falla, "", ["qwen"]), ("se cancela", cancela, "", ["qwen"]),
                                               ("se aplaza", None, None, ["qwen"]), ("sale", None, "", [])):
            with self.subTest(nombre):
                _, _, vueltos, _ = self._mundo_lleno()
                _, _, est = self.ejecutar(turno=con_sitio(hay), **({"adaptador": adaptador} if adaptador else {}))
                self.assertEqual(vueltos, vuelve)
                dicho = ((est["error"] or est["aplazado"] or {}).get("mensaje") or (est["aplazado"] or {}).get("motivo") or "")
                self.assertEqual("Qwen se está encendiendo otra vez" in dicho, bool(vuelve), dicho)

    def test_la_espera_de_memoria_no_cuenta_lo_que_se_espero_al_motor(self):
        sal, _ = self.iniciar()
        t = self.g._Trabajo(__import__("gestor_modelos.trabajos", fromlist=["x"]), sal["job_id"])
        reloj, vistas = [1000.0], []
        ocupado = self.g._turno(t, "comfyui", 0, memoria=lambda b: (True, ""))
        ocupado.__enter__()

        def dormir(_):
            vistas.append(self.g.estado(sal["job_id"])["espera"])
            reloj[0] += 120
            if len(vistas) == 1:
                ocupado.__exit__(None, None, None)   # el motor queda libre, pero aún falta memoria

        with mock.patch.object(self.g.time, "time", lambda: reloj[0]), \
                self.g._turno(t, "comfyui", 0, memoria=lambda b: (len(vistas) > 2, "poca"), dormir=dormir) as sitio:
            self.assertIsNotNone(sitio)
        self.assertEqual([(e["causa"], e["desde"]) for e in vistas],
                         [("motor", 1000.0), ("memoria", 1120.0), ("memoria", 1120.0)])

    def test_despacho(self):
        from gestor_modelos import app_api
        d = app_api.despachar(["generar-recursos", "--json"], stdin=io.StringIO(""))
        self.assertIsNone(d["error"])
        self.assertIn("sdxl-txt2img@v1", next(r for r in d["recursos"] if r["id"] == self.ckpt)["plantillas"])
        sal = app_api.despachar(["generar", "--json-stdin"], stdin=io.StringIO(json.dumps(self.datos(tipo="3d"))))
        self.assertEqual(sal["error"]["codigo"], "no_disponible")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEtapa3(Base):
    """Vídeo con MiniMax H3 por ComfyUI: componentes, LoRA solo de modelo, rejilla de fotogramas."""
    GIB = 1024 ** 3

    def setUp(self):
        super().setUp()
        self.dit = self.modelo("diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors",
                               sha="1" * 64, nombre="H3 int8")
        self.te = self.modelo("text_encoders/huggingface/qwen3vl_32b_minimax_h3_int8_convrot.safetensors", sha="2" * 64)
        self.vv = self.modelo("vae/huggingface/minimax_h3_video_vae_fp16.safetensors", sha="3" * 64)
        self.va = self.modelo("vae/huggingface/minimax_h3_audio_vae_fp32.safetensors", sha="4" * 64)

    def video(self, **cambios):
        d = {"tipo": "video", "modo": "txt2vid", "plantilla": {"id": "h3-t2v", "version": 1},
             "modelo": {"id": self.dit, "sha256": "1" * 64}, "negativo": "",
             "parametros": {"ancho": 832, "alto": 480, "fotogramas": 124, "pasos": 8, "seed": 3}}
        d.update(cambios)
        return d

    def test_familia_h3_y_base_conocida_manda(self):
        self.assertEqual(self.g._familia(None, "minimax_h3_video_vae_fp16.safetensors"), "h3")
        self.assertEqual(self.g._familia("MiniMax H3", "x.safetensors"), "h3")
        self.assertEqual(self.g._familia("Other", "H3_Motion_BoosterV2.safetensors"), "h3")
        self.assertEqual(self.g._familia("SDXL 1.0", "estilo_h3_v2.safetensors"), "sdxl")
        self.assertIsNone(self.g._familia(None, "photh3nix.safetensors"))

    def test_txt2vid_elige_los_componentes_y_rellena_el_grafo(self):
        lora = self.modelo("loras/huggingface/minimax_h3_fl2v_turbo_8step.safetensors", sha="5" * 64)
        receta, plantilla, _ = self.g.validar(self.datos(**self.video(
            loras=[{"id": lora, "sha256": "5" * 64, "peso_modelo": 0.9}])))
        self.assertEqual({k: v["id"] for k, v in receta["componentes"].items()},
                         {"codificador": self.te, "vae_video": self.vv, "vae_audio": self.va})
        g = self.g.grafo_comfyui(plantilla, receta, "video/2026/x/salida")
        self.assertEqual((g["1"]["class_type"], g["1"]["inputs"]["unet_name"]),
                         ("UNETLoader", "huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"))
        self.assertEqual((g["2"]["inputs"]["clip_name"], g["2"]["inputs"]["type"]),
                         ("huggingface/qwen3vl_32b_minimax_h3_int8_convrot.safetensors", "minimax"))
        self.assertEqual((g["3"]["inputs"]["vae_name"], g["4"]["inputs"]["vae_name"]),
                         ("huggingface/minimax_h3_video_vae_fp16.safetensors",
                          "huggingface/minimax_h3_audio_vae_fp32.safetensors"))
        self.assertEqual(g["lora1"], {"class_type": "LoraLoaderModelOnly", "inputs": {
            "model": ["1", 0], "lora_name": "huggingface/minimax_h3_fl2v_turbo_8step.safetensors",
            "strength_model": 0.9}})
        self.assertEqual((g["6"]["inputs"]["model"], g["9"]["inputs"]["model"]), (["lora1", 0], ["lora1", 0]))
        self.assertEqual(g["5"]["inputs"]["clip"], ["2", 0])          # el codificador no pasa por la LoRA
        self.assertEqual((g["5"]["inputs"]["length"], g["5"]["inputs"]["prompt"], g["14"]["inputs"]["format"]),
                         (124, CANARIO, "mp4"))
        self.assertNotIn("first_frame", g["5"]["inputs"])
        self.assertFalse(any(isinstance(v, str) and v.startswith("$") for n in g.values() for v in n["inputs"].values()))

    def test_pila_h3_encadena_sulphur3_y_turbo_solo_sobre_modelo(self):
        sulphur = self.modelo("loras/huggingface/s3_raw_lora.safetensors", base="MiniMax H3", sha="6" * 64)
        turbo = self.modelo("loras/huggingface/minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors",
                            base="MiniMax H3", sha="7" * 64)
        receta, plantilla, _ = self.g.validar(self.datos(**self.video(loras=[
            {"id": sulphur, "sha256": "6" * 64, "peso_modelo": 1.0},
            {"id": turbo, "sha256": "7" * 64, "peso_modelo": 0.75},
        ])))

        g = self.g.grafo_comfyui(plantilla, receta, "video/2026/x/salida")
        self.assertEqual(g["lora1"], {"class_type": "LoraLoaderModelOnly", "inputs": {
            "model": ["1", 0], "lora_name": "huggingface/s3_raw_lora.safetensors", "strength_model": 1.0}})
        self.assertEqual(g["lora2"], {"class_type": "LoraLoaderModelOnly", "inputs": {
            "model": ["lora1", 0],
            "lora_name": "huggingface/minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors",
            "strength_model": 0.75}})
        self.assertEqual((g["6"]["inputs"]["model"], g["9"]["inputs"]["model"]),
                         (["lora2", 0], ["lora2", 0]))
        self.assertEqual(g["5"]["inputs"]["clip"], ["2", 0])

    def test_componentes_varios_hash_y_falta(self):
        otro = self.modelo("vae/huggingface/minimax_h3_video_vae_int8_convrot.safetensors", sha="6" * 64)
        self.assertEqual(self.error(**self.video()), "entrada")                       # dos VAE de vídeo: hay que elegir
        receta, _, _ = self.g.validar(self.datos(**self.video(componentes={"vae_video": {"id": otro, "sha256": "6" * 64}})))
        self.assertEqual(receta["componentes"]["vae_video"]["id"], otro)
        self.assertEqual(self.error(**self.video(componentes={"vae_video": {"id": otro, "sha256": "0" * 64}})), "hash")
        self.assertEqual(self.error(**self.video(componentes={"vae_video": {"id": self.va, "sha256": "4" * 64}})),
                         "recurso")                                                   # el de audio no es de vídeo
        self.assertEqual(self.error(**self.video(componentes={"otro": {"id": otro}})), "entrada")
        os.unlink(os.path.join(self.rutas.IMAGEN, self.te))
        self.assertEqual(self.error(**self.video(componentes={"vae_video": {"id": otro, "sha256": "6" * 64}})),
                         "recurso")                                                   # sin codificador

    def test_rejilla_de_fotogramas_y_lora_de_otra_familia(self):
        for n, bien in ((124, True), (22, True), (362, True), (125, False), (17, False), (379, False)):
            p = {"ancho": 832, "alto": 480, "fotogramas": n, "pasos": 8, "seed": 3}
            if bien:
                self.g.validar(self.datos(**self.video(parametros=p)))
            else:
                self.assertEqual(self.error(**self.video(parametros=p)), "entrada", n)
        sdxl = self.modelo("loras/SDXL 1.0/estilo.safetensors", base="SDXL 1.0", sha="7" * 64)
        self.assertEqual(self.error(**self.video(loras=[{"id": sdxl, "sha256": "7" * 64}])), "plantilla")
        self.assertEqual(self.error(**self.video(negativo="feo")), "entrada")        # MiniMax MiniMax H3 no tiene negativo

    def test_img2vid_usa_la_imagen_como_primer_fotograma(self):
        ruta = os.path.join(self.rutas.GENERACIONES, "entradas", "inicio.png")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        open(ruta, "wb").write(b"\x89PNG\r\n\x1a\n" + b"\x00" * 40)
        base = self.video(modo="img2vid", plantilla={"id": "h3-i2v", "version": 1})
        self.assertEqual(self.error(**base), "entrada")                               # falta la imagen
        entrada = {"rol": "imagen", "ruta": ruta}
        receta, plantilla, _ = self.g.validar(self.datos(**base, entradas=[{**entrada, "origen_job_id": "616a4c12"}]))
        self.assertEqual(receta["entradas"][0]["origen_job_id"], "616a4c12")          # el vídeo que se continúa
        self.assertNotIn("origen_job_id", self.g.validar(self.datos(**base, entradas=[entrada]))[0]["entradas"][0])
        self.assertEqual(self.error(**base, entradas=[{**entrada, "origen_job_id": "../otro"}]), "entrada")
        g = self.g.grafo_comfyui(plantilla, receta, "p", {"imagen": "j/imagen.png"})
        self.assertEqual((g["15"]["inputs"]["image"], g["5"]["inputs"]["first_frame"]), ("j/imagen.png", ["15", 0]))

    def test_memoria_de_pico_y_metricas(self):
        receta = {"tipo": "video", "modelo": {"bytes": 20 * self.GIB},
                  "componentes": {"codificador": {"bytes": 25 * self.GIB}, "vae_video": {"bytes": 5 * self.GIB},
                                  "vae_audio": {"bytes": self.GIB}}, "loras": [{"bytes": 2 * self.GIB}]}
        self.assertEqual(self.g.necesidad_bytes(receta), int(45 * self.GIB * 1.5 + 6 * self.GIB + 2 * self.GIB
                                                              + 6 * self.GIB))
        imagen = {"tipo": "imagen", "modelo": {"bytes": 6 * self.GIB}, "loras": []}
        self.assertEqual(self.g.necesidad_bytes(imagen), int(6 * self.GIB * 1.6 + 4 * self.GIB))
        # SD 1.5 medido (cf38836d): 10,79 GiB de caída real; la previsión no puede
        # quedar más de un 15 % por debajo y debe crecer con la resolución.
        sd15 = {"tipo": "imagen", "motor_id": "comfyui",
                "modelo": {"bytes": 2_132_625_894, "familia": "sd15",
                           "id": "checkpoints/SD 1.5/DreamShaper8_pruned.safetensors"},
                "loras": [{"bytes": 37_861_176}, {"bytes": 18_986_312}, {"bytes": 37_876_496}],
                "parametros": {"ancho": 512, "alto": 512}}
        prevista = self.g.necesidad_bytes(sd15)
        self.assertGreaterEqual(prevista, 10.79 * self.GIB / 1.15)
        sd15_grande = dict(sd15, parametros={"ancho": 1024, "alto": 1024})
        self.assertGreater(self.g.necesidad_bytes(sd15_grande), prevista)
        m = self.g.metricas_video({"listo": 5.0, "aceptado": 6.0, "primer_paso": 16.0, "fin": 56.0}, 0.0,
                                  {"motor_id": "comfyui", "parametros": {"fotogramas": 120, "pasos": 8, "ancho": 832,
                                                                         "alto": 480}},
                                  [{"bytes": 1000}])
        self.assertEqual((m["tipo"], m["generacion_s"], m["segundos_por_paso"], m["duracion_clip_s"],
                          m["segundos_por_segundo_de_video"], m["resolucion"], m["bytes"]),
                         ("video", 40.0, 5.0, 5.0, 10.0, "832x480", 1000))
        self.assertEqual(self.g._mime("/x/salida_00001_.mp4"), "video/mp4")

    def test_contrato_de_recursos_y_plantillas(self):
        c = self.g.recursos_contrato()
        self.assertIsNone(c["error"])
        t2v = next(p for p in c["plantillas"] if p["id"] == "h3-t2v")
        self.assertEqual((t2v["tipo"], t2v["lora_clase"], sorted(t2v["componentes"])),
                         ("video", "LoraLoaderModelOnly", ["codificador", "vae_audio", "vae_video"]))
        r = {x["id"]: x for x in c["recursos"]}
        tpl = {f"{p['id']}@v{p['version']}": p for p in self.g.recursos_contrato()["plantillas"]}
        self.assertEqual(tpl["wan22-14b-t2v@v1"]["restricciones"], [["pasos_alto", "<", "pasos"]])
        self.assertEqual((tpl["h3-t2v@v1"]["restricciones"], tpl["h3-txt2img@v1"]["flujo_oficial"]),
                         ([], "image_minimax_h3_t2i"))
        sul_id = "loras/huggingface/s3_raw_lora.safetensors"
        for clave in ("h3-t2v@v1", "h3-i2v@v1", "h3-fl2va@v1", "h3-txt2img@v1"):
            self.assertEqual([x["id"] for x in tpl[clave]["loras_obligatorias"]], [sul_id])
        for clave in ("h3-t2v@v1", "h3-i2v@v1", "h3-fl2va@v1"):
            self.assertEqual([x["archivo"] for x in tpl[clave]["loras_recomendadas"]],
                             ["minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors"])
        self.assertEqual(tpl["h3-txt2img@v1"]["loras_recomendadas"], [])
        self.assertEqual(sorted(x["plantilla"] for x in r[self.vv]["componente_de"]),
                         ["h3-fl2va@v1", "h3-i2v@v1", "h3-t2v@v1", "h3-txt2img@v1"])   # También MiniMax H3 en modo imagen
        self.assertEqual({x["componente"] for x in r[self.va]["componente_de"]}, {"vae_audio"})
        self.assertEqual(sorted(r[self.dit]["plantillas"]), ["h3-fl2va@v1", "h3-i2v@v1", "h3-t2v@v1",
                                                             "h3-txt2img@v1"])
        sdxl = next(p for p in c["plantillas"] if p["id"] == "sdxl-txt2img")
        self.assertEqual((sdxl["componentes"], sdxl["lora_clase"]), ({}, "LoraLoader"))

    def test_exclusiones_fijas_tambien_en_video(self):
        menor = self.modelo("loras/huggingface/h3_menor.safetensors", sha="8" * 64, marcas={"minor": True})
        self.assertEqual(self.error(**self.video(loras=[{"id": menor, "sha256": "8" * 64}])), "contenido")

    def test_coleccion_de_civitai_sin_ficha_falla_cerrada(self):
        # Como deja `plan ejecutar` la caché de HF: snapshot → ../../../../blobs/<sha256>, y el enlace de ComfyUI →
        # el snapshot.
        repo = os.path.join(self.rutas.HF_HUB, "models--Sentinel7--h3")
        snap = os.path.join(repo, "snapshots", "e" * 40, "2840146", "3228867")
        os.makedirs(snap)
        os.makedirs(os.path.join(repo, "blobs"))
        open(os.path.join(repo, "blobs", "9" * 64), "wb").write(banco.pesos("x.safetensors"))
        real = os.path.join(snap, "H3_Motion_BoosterV2.safetensors")
        os.symlink(os.path.join("..", "..", "..", "..", "blobs", "9" * 64), real)
        self.assertTrue(os.path.isfile(real))
        enlace = os.path.join(self.rutas.IMAGEN, "loras", "huggingface", "H3_Motion_BoosterV2.safetensors")
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(real, enlace)
        rel = "loras/huggingface/H3_Motion_BoosterV2.safetensors"
        r = {x["id"]: x for x in self.g.recursos()}[rel]
        sha = r["sha256"]                                    # el nombre del blob, como en la caché real
        self.assertEqual((r["familia"], r["verificado"], sha), ("h3", False, "9" * 64))
        self.assertEqual(self.error(**self.video(loras=[{"id": rel, "sha256": sha}])), "contenido")
        json.dump({"origen": "civitai", "sin_verificar": True, "nsfw": True}, open(enlace + ".civitai.json", "w"))
        self.assertFalse({x["id"]: x for x in self.g.recursos()}[rel]["verificado"])
        self.assertEqual(self.error(**self.video(loras=[{"id": rel, "sha256": sha}])), "contenido")
        json.dump({"origen": "civitai", "nombre": "Booster", "baseModel": "MiniMax H3", "sha256": sha, "nsfw": True},
                  open(enlace + ".civitai.json", "w"))
        receta, _, _ = self.g.validar(self.datos(**self.video(loras=[{"id": rel, "sha256": sha}])))
        self.assertEqual(receta["loras"][0]["id"], rel)
        self.assertTrue({x["id"]: x for x in self.g.recursos()}[rel]["verificado"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEtapa4Voz(Base):
    """Voz con mlx-audio: inventario por config.json, TTS, clonación, STT y el ejecutor fijo."""
    WAV = b"RIFF\x24\x00\x00\x00WAVEfmt " + b"\x00" * 40

    def snapshot(self, repo, config, voces=()):
        rev = "a" * 40 if "Kokoro" not in repo else "b" * 40
        snap = os.path.join(self.rutas.HF_HUB, "models--" + repo.replace("/", "--"), "snapshots", rev)
        os.makedirs(snap, exist_ok=True)
        json.dump(config, open(os.path.join(snap, "config.json"), "w"))
        open(os.path.join(snap, "model.safetensors"), "wb").write(banco.pesos("model.safetensors"))
        for v in voces:
            os.makedirs(os.path.join(snap, "voices"), exist_ok=True)
            open(os.path.join(snap, "voices", f"{v}.safetensors"), "wb").write(banco.pesos("voz.safetensors"))
        return {"id": f"hf:{repo}@{rev}", "revision": rev}

    def setUp(self):
        super().setUp()
        talker = {"spk_id": {"serena": 1, "ryan": 2}, "codec_language_id": {"spanish": 1, "english": 2, "beijing_dialect": 3}}
        self.custom = self.snapshot("mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-bf16",
                                    {"model_type": "qwen3_tts", "tts_model_type": "custom_voice", "talker_config": talker})
        self.base = self.snapshot("mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16",
                                  {"model_type": "qwen3_tts", "tts_model_type": "base",
                                   "talker_config": {"codec_language_id": {"spanish": 1}}})
        self.kokoro = self.snapshot("mlx-community/Kokoro-82M-bf16", {"istftnet": {}, "multispeaker": True},
                                    voces=("ef_dora", "em_alex", "af_heart"))
        self.voxtral = self.snapshot("mlx-community/Voxtral-Mini-4B-Realtime-2602-fp16", {"model_type": "voxtral_realtime"})
        self.whisper = self.snapshot("mlx-community/whisper-large-v3-turbo", {"model_type": "whisper"})
        self.otro = self.snapshot("org/llm-cualquiera", {"model_type": "llama"})

    def audio(self, nombre="voz.wav", datos=None):
        ruta = os.path.join(self.rutas.GENERACIONES, "entradas", nombre)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        open(ruta, "wb").write(self.WAV if datos is None else datos)
        return ruta

    def voz(self, plantilla, modelo, modo="tts", **cambios):
        d = {"tipo": "audio_voz", "modo": modo, "motor_id": "mlx-audio", "plantilla": {"id": plantilla, "version": 1},
             "modelo": modelo, "prompt": CANARIO, "negativo": "", "parametros": {}}
        d.update(cambios)
        return d

    def test_inventario_por_config(self):
        r = {x["id"]: x for x in self.g.recursos() if x["motor"] == "mlx-audio"}
        self.assertEqual({x["familia"] for x in r.values()},
                         {"qwen3_tts_custom", "qwen3_tts_base", "kokoro", "voxtral_realtime", "whisper"})
        self.assertNotIn(self.otro["id"], r)
        self.assertEqual((r[self.custom["id"]]["voces"], r[self.custom["id"]]["idiomas"]),
                         (["ryan", "serena"], ["auto", "spanish", "english"]))
        self.assertEqual((r[self.kokoro["id"]]["voces"], r[self.kokoro["id"]]["idiomas"]),
                         (["af_heart", "ef_dora", "em_alex"], ["e", "f", "h", "i", "p"]))
        c = self.g.recursos_contrato()
        self.assertEqual(sorted(r[self.custom["id"]]["plantillas"] if "plantillas" in r[self.custom["id"]] else
                                next(x for x in c["recursos"] if x["id"] == self.custom["id"])["plantillas"]),
                         ["qwen3tts-tts@v1"])

    def test_tts_con_voz_idioma_e_instrucciones(self):
        receta, _, _ = self.g.validar(self.datos(**self.voz("qwen3tts-tts", self.custom, instrucciones="con calma")))
        self.assertEqual((receta["parametros"]["voz"], receta["parametros"]["idioma"], receta["instrucciones"]),
                         ("serena", "spanish", "con calma"))
        self.assertEqual(self.error(**self.voz("qwen3tts-tts", self.custom, parametros={"voz": "nadie"})), "entrada")
        self.assertEqual(self.error(**self.voz("qwen3tts-tts", self.custom, parametros={"voz": "../x"})), "entrada")
        self.assertEqual(self.error(**self.voz("qwen3tts-tts", self.custom, instrucciones="x" * 501)), "entrada")
        k, _, _ = self.g.validar(self.datos(**self.voz("kokoro-tts", self.kokoro)))
        self.assertEqual((k["parametros"]["voz"], k["parametros"]["idioma"]), ("ef_dora", "e"))
        self.assertEqual(self.error(**self.voz("kokoro-tts", self.kokoro, instrucciones="alegre")), "entrada")
        self.assertEqual(self.error(**self.voz("kokoro-tts", self.kokoro, parametros={"idioma": "a"})), "entrada")
        self.assertEqual(self.error(**self.voz("kokoro-tts", self.custom)), "plantilla")      # otra familia
        self.assertEqual(self.error(**self.voz("qwen3tts-tts", self.custom, prompt="")), "entrada")

    def test_clonacion_pide_referencia_y_nunca_contenido_sexual(self):
        ref = self.audio()
        base = self.voz("qwen3tts-clonacion", self.base, "clonacion", texto_referencia="hola, esto es una prueba",
                        consentimiento="propia")
        receta, _, _ = self.g.validar(self.datos(**base, entradas=[{"rol": "referencia", "ruta": ref}]))
        self.assertEqual((receta["entradas"][0]["mime"], receta["texto_referencia"]), ("audio/wav", "hola, esto es una prueba"))
        self.assertEqual(self.error(**base), "entrada")                                            # sin referencia
        self.assertEqual(self.error(**{**base, "texto_referencia": ""}, entradas=[{"rol": "referencia", "ruta": ref}]),
                         "entrada")
        png = self.audio("no.wav", b"\x89PNG\r\n\x1a\n" + b"\x00" * 20)
        self.assertEqual(self.error(**base, entradas=[{"rol": "referencia", "ruta": png}]), "entrada")
        sexual = {**base, "prompt": "una escena de sexo explícito", "contenido_adultos": True}
        self.assertEqual(self.error(**sexual, entradas=[{"rol": "referencia", "ruta": ref}]), "contenido")
        tts = self.voz("qwen3tts-tts", self.custom, prompt="una escena de sexo explícito", contenido_adultos=True)
        self.g.validar(self.datos(**tts))                       # sin clonar voz real: solo las exclusiones fijas

    def test_consentimiento_obligatorio_en_clonacion(self):
        ref = self.audio()
        base = dict(texto_referencia="hola", entradas=[{"rol": "referencia", "ruta": ref}])
        for malo in ({}, {"consentimiento": None}, {"consentimiento": "si"}, {"consentimiento": True}):
            self.assertEqual(self.error(**self.voz("qwen3tts-clonacion", self.base, "clonacion", **base, **malo)),
                             "consentimiento", malo)
        for bueno in ("propia", "autorizada"):
            receta, _, _ = self.g.validar(self.datos(**self.voz("qwen3tts-clonacion", self.base, "clonacion", **base,
                                                                consentimiento=bueno)))
            self.assertEqual(receta["consentimiento"], bueno)                 # va a receta.json, sin datos personales
        self.assertEqual(self.error(**self.voz("qwen3tts-tts", self.custom, consentimiento="propia")), "entrada")
        t = next(p for p in self.g.recursos_contrato()["plantillas"] if p["id"] == "qwen3tts-clonacion")
        self.assertEqual((t["requiere_consentimiento"], t["consentimientos"]), (True, ["propia", "autorizada"]))

    def test_stt_con_audio_y_sin_prompt(self):
        mp3 = self.audio("v.mp3", b"ID3\x04\x00" + b"\x00" * 30)
        receta, _, _ = self.g.validar(self.datos(**self.voz("voxtral-stt", self.voxtral, "stt", prompt="",
                                                                entradas=[{"rol": "audio", "ruta": mp3}])))
        self.assertEqual(receta["entradas"][0]["mime"], "audio/mpeg")
        self.assertEqual(self.error(**self.voz("voxtral-stt", self.voxtral, "stt", entradas=[{"rol": "audio", "ruta": mp3}])),
                         "entrada")                                                                # con prompt
        w, _, _ = self.g.validar(self.datos(**self.voz("whisper-stt", self.whisper, "stt", prompt="",
                                                           parametros={"idioma": "es"},
                                                           entradas=[{"rol": "audio", "ruta": mp3}])))
        self.assertEqual(w["parametros"]["idioma"], "es")

    def test_textos_fuera_del_registro_y_memoria(self):
        from gestor_modelos import trabajos
        ref = self.audio()
        datos = self.datos(**self.voz("qwen3tts-clonacion", self.base, "clonacion", texto_referencia="canario-ref-91ab",
                                      consentimiento="autorizada", entradas=[{"rol": "referencia", "ruta": ref}]))
        sal = self.g.iniciar(datos, lanzar=lambda j: None)
        registro = open(trabajos._ruta(sal["job_id"]), encoding="utf-8").read()
        self.assertNotIn("canario-ref-91ab", registro)
        self.assertNotIn(CANARIO, registro)
        self.assertNotIn("texto_referencia", sal["receta"])
        self.assertTrue(sal["carpeta"].startswith(os.path.join(self.rutas.GENERACIONES, "audio_voz")))
        self.assertEqual(self.g.necesidad_bytes({"tipo": "audio_voz", "modelo": {"bytes": 4 * 1024 ** 3}}),
                         int(4 * 1024 ** 3 * 1.5 + 2 * 1024 ** 3))

    def test_ejecutor_fijo_texto_por_stdin(self):
        from gestor_modelos import generar_motores_audio, motores
        venv = os.path.join(self.raiz, "mlx-audio", ".venv", "bin")
        os.makedirs(venv)
        os.symlink(sys.executable, os.path.join(venv, "python"))
        open(os.path.join(venv, "mlx_audio.tts.generate"), "w").write("")
        doble = os.path.join(self.raiz, "ejecutor_doble.py")
        open(doble, "w").write(
            "import json, os, sys\n"
            "r = json.loads(sys.stdin.read())\n"
            "open(os.path.join(r['salida'], 'argv.txt'), 'w').write(json.dumps(sys.argv))\n"
            "ruta = os.path.join(r['salida'], 'salida.wav')\n"
            "open(ruta, 'wb').write(b'RIFF....WAVE')\n"
            "assert os.path.isfile(r['referencia']) and r['texto_referencia']\n"
            "print(json.dumps({'evento': 'listo'}), flush=True)\n"
            "print(json.dumps({'evento': 'cargado', 'segundos': 0.1}), flush=True)\n"
            "print(json.dumps({'evento': 'hecho', 'archivos': [{'ruta': ruta, 'mime': 'audio/wav'}],"
            " 'metricas': {'duracion_audio_s': 2.0, 'generacion_s': 1.0, 'factor_tiempo_real': 2.0}}), flush=True)\n")
        ref = self.audio()
        datos = self.datos(**self.voz("qwen3tts-clonacion", self.base, "clonacion", texto_referencia="frase de referencia",
                                      consentimiento="propia", entradas=[{"rol": "referencia", "ruta": ref}]))
        with parches_motores.parchear(motores, "binario", lambda m: os.path.join(venv, "mlx_audio.tts.generate")), \
                mock.patch.object(generar_motores_audio, "EJECUTOR_VOZ", doble):
            sal = self.g.iniciar(datos, lanzar=lambda j: None)
            fin = self.g.ejecutar(sal["job_id"], turno=TestTrabajo.turno_ok)
        est = self.g.estado(sal["job_id"])
        self.assertEqual(fin["estado"], "completado", est.get("error"))
        self.assertEqual(est["salidas"][0]["mime"], "audio/wav")
        self.assertEqual((est["metricas"]["tipo"], est["metricas"]["factor_tiempo_real"]), ("audio_voz", 2.0))
        argv = open(os.path.join(sal["carpeta"], "argv.txt")).read()
        self.assertNotIn(CANARIO, argv)
        self.assertNotIn("frase de referencia", argv)
        self.assertFalse(os.path.exists(os.path.join(self.rutas.GENERACIONES, "entradas", sal["job_id"])))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEtapa5Musica(TestEtapa4Voz):
    """Música con MiniMax Music 3 por mlx-audio: descripción en `prompt`, `letra` obligatoria."""

    def setUp(self):
        super().setUp()
        self.musica = self.snapshot("mlx-community/MiniMax-Music3-mxfp8", {"model_type": "minimax_music3",
                                                                          "sample_rate": 44100})

    def cancion(self, **cambios):
        d = {"tipo": "musica", "modo": "txt2music", "motor_id": "mlx-audio",
             "plantilla": {"id": "minimax-music3", "version": 1}, "modelo": self.musica,
             "prompt": "pop acústico cálido, 96 BPM", "letra": "[verse]\nLuz de la mañana\n[chorus]\nCanta conmigo",
             "negativo": "", "parametros": {"duracion": 30}}
        d.update(cambios)
        return d

    def test_inventario_por_config(self):   # el de la voz, más la música
        r = {x["id"]: x for x in self.g.recursos() if x["motor"] == "mlx-audio"}
        self.assertEqual(r[self.musica["id"]]["familia"], "minimax_music3")
        c = {x["id"]: x for x in self.g.recursos_contrato()["recursos"]}
        self.assertEqual(c[self.musica["id"]]["plantillas"], ["minimax-music3@v1"])

    def test_validacion_de_la_cancion(self):
        receta, _, _ = self.g.validar(self.datos(**self.cancion()))
        self.assertEqual((receta["tipo"], receta["parametros"]["duracion"], receta["parametros"]["pasos"]),
                         ("musica", 30, 30))
        self.assertIn("[chorus]", receta["letra"])
        self.assertEqual(self.error(**self.cancion(letra="")), "entrada")                 # letra obligatoria
        self.assertEqual(self.error(**self.cancion(negativo="ruido")), "entrada")         # sin rama negativa
        self.assertEqual(self.error(**self.cancion(parametros={"duracion": 361})), "entrada")
        self.assertEqual(self.error(**self.cancion(parametros={"pasos": 31})), "entrada")
        self.assertEqual(self.error(**self.cancion(letra="[verse]\nuna niña desnuda")), "contenido")
        self.g.validar(self.datos(**self.cancion(letra="[instrumental]")))
        self.assertEqual(self.g.necesidad_bytes({"tipo": "musica", "modelo": {"bytes": 13 * 1024 ** 3}}),
                         int(13 * 1024 ** 3 * 1.3 + 4 * 1024 ** 3))

    def test_la_letra_queda_fuera_del_registro(self):
        from gestor_modelos import trabajos
        sal = self.g.iniciar(self.datos(**self.cancion(letra="[verse]\ncanario-letra-55c1")), lanzar=lambda j: None)
        self.assertNotIn("canario-letra-55c1", open(trabajos._ruta(sal["job_id"]), encoding="utf-8").read())
        self.assertNotIn("letra", sal["receta"])
        self.assertTrue(sal["carpeta"].startswith(os.path.join(self.rutas.GENERACIONES, "musica")))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEtapa6Idol(Base):
    """3D con IDOL: imagen → Gaussian Splat (.ply), por su ejecutor fijo."""
    PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 40

    def entrada(self):
        ruta = os.path.join(self.rutas.GENERACIONES, "entradas", "objeto.png")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        open(ruta, "wb").write(self.PNG)
        return ruta

    def splat(self, **cambios):
        d = {"version_contrato": 1, "tipo": "3d", "modo": "img2splat", "motor_id": "idol-sdk",
             "plantilla": {"id": "idol-splat", "version": 1}, "modelo": None, "prompt": "", "negativo": "",
             "entradas": [{"rol": "imagen", "ruta": self.entrada()}], "parametros": {}}
        d.update(cambios)
        return d

    def error3d(self, **cambios):
        with self.assertRaises(self.g.ErrorEntrada) as c:
            self.g.validar(self.splat(**cambios))
        return c.exception.codigo

    def test_pesos_idol_sin_mock(self):
        # La guarda de contenido no rompe al motor IDOL. Registro de IDOL y contenido
        # correcto en la caché HF de la prueba; nada de mock de _pesos_motor.
        bloque = {"repo": "speridlabs/idol", "commit": "a" * 40, "papel": "idol",
                  "archivos": [{"ruta": "denoiser.safetensors", "sha256": hashlib.sha256(self.PNG).hexdigest()}]}
        snap = os.path.join(self.rutas.HF_HUB, "models--" + bloque["repo"].replace("/", "--"),
                            "snapshots", bloque["commit"])
        os.makedirs(os.path.dirname(os.path.join(snap, "denoiser.safetensors")), exist_ok=True)
        with open(os.path.join(snap, "denoiser.safetensors"), "wb") as f:
            f.write(self.PNG)
        from gestor_modelos import motores
        with parches_motores.parchear(motores, "registro", lambda: {"idol-sdk": {"pesos": [bloque]}}), \
             mock.patch.object(self.rutas, "dentro_nvme", lambda p: True):
            resultado = self.g._pesos_motor("idol-sdk")
        self.assertEqual(set(resultado), {"idol"})

    def test_pesos_idol_con_registro_real_y_sha_falso(self):
        # Registro real de motores.json y dentro_nvme real, sin mock
        # de ninguno; el contenido de prueba con sha falso debe fallar con «el sha256 no
        # es el de la lista cerrada», no con «no declara sha256».
        from gestor_modelos import motores
        for bloque in motores.registro()["idol-sdk"]["pesos"]:
            snap = os.path.join(self.rutas.HF_HUB, "models--" + bloque["repo"].replace("/", "--"),
                                "snapshots", bloque["commit"])
            for a in bloque["archivos"]:
                ruta = os.path.join(snap, *a["ruta"].split("/"))
                os.makedirs(os.path.dirname(ruta), exist_ok=True)
                with open(ruta, "wb") as f:
                    f.write(b"contenido de prueba con sha falso")
        with self.assertRaises(RuntimeError) as c:
            self.g._pesos_motor("idol-sdk")
        mensaje = str(c.exception)
        self.assertNotIn("no declara sha256", mensaje)
        self.assertIn("el sha256 no es el de la lista cerrada", mensaje)

    def test_validacion_y_memoria(self):
        receta, _, _ = self.g.validar(self.splat())
        p = receta["parametros"]
        self.assertEqual((p["modo_entrada"], p["pasos"], p["gaussianos"], p["cfg"]), ("synthetic", 50, 262144, 3.0))
        self.assertEqual(self.error3d(entradas=[]), "entrada")
        self.assertEqual(self.error3d(prompt="un dragón"), "entrada")                  # IDOL no es texto a 3D
        self.assertEqual(self.error3d(parametros={"gaussianos": 262145}), "entrada")   # múltiplo de 32
        self.assertEqual(self.error3d(parametros={"gaussianos": 2 ** 21}), "entrada")
        self.assertEqual(self.error3d(parametros={"modo_entrada": "foto"}), "entrada")
        gib = 1024 ** 3
        # Medido en MPS: 39,2 GiB con 65 536 gaussianos; la puerta cubre ese pico.
        self.assertEqual(self.g.necesidad_bytes({"tipo": "3d", "parametros": {"gaussianos": 262144}}), 52 * gib)
        self.assertGreaterEqual(self.g.necesidad_bytes({"tipo": "3d", "parametros": {"gaussianos": 65536}}), 39.2 * gib)

    def test_ejecutor_fijo_y_salidas(self):
        from gestor_modelos import generar_ejecutores, motores
        venv = os.path.join(self.raiz, "rt", "actual", ".venv", "bin")
        os.makedirs(venv)
        os.makedirs(os.path.join(self.raiz, "rt", "actual", "idol-sdk"))
        os.symlink(sys.executable, os.path.join(venv, "python"))
        doble = os.path.join(self.raiz, "idol_doble.py")
        open(doble, "w").write(
            "import json, os, sys\nr = json.loads(sys.stdin.read())\n"
            "assert os.environ.get('HF_HUB_OFFLINE') == '1' and os.path.isfile(r['imagen'])\n"
            "assert r['gaussianos'] == 65536 and r['modo'] == 'real'\n"
            "ply = os.path.join(r['salida'], 'salida.ply'); open(ply, 'wb').write(b'ply\\nformat binary')\n"
            "png = os.path.join(r['salida'], 'entrada-preparada.png'); open(png, 'wb').write(b'\\x89PNG\\r\\n\\x1a\\n')\n"
            "print(json.dumps({'evento': 'hecho', 'archivos': [{'ruta': ply, 'mime': 'application/x-ply'},"
            " {'ruta': png, 'mime': 'image/png'}], 'metricas': {'gaussianos': 65536, 'pasos': 10, 'dispositivo': 'mps'}}),"
            " flush=True)\n")
        with parches_motores.parchear(motores, "binario", lambda m: os.path.join(venv, "python")), \
                mock.patch.object(generar_ejecutores, "EJECUTOR_3D", doble), \
                mock.patch.object(generar_ejecutores, "_pesos_motor", lambda ident, carpetas=(): {"idol": "/x", "dinov3": "/x",
                                                                                       "flux2_vae": "/x"}):
            sal = self.g.iniciar(self.splat(parametros={"gaussianos": 65536, "pasos": 10, "modo_entrada": "real"}),
                                 lanzar=lambda j: None)
            fin = self.g.ejecutar(sal["job_id"], turno=TestTrabajo.turno_ok)
        est = self.g.estado(sal["job_id"])
        self.assertEqual(fin["estado"], "completado", est.get("error"))
        self.assertEqual([s["mime"] for s in est["salidas"]], ["application/x-ply", "image/png"])
        self.assertEqual((est["metricas"]["tipo"], est["metricas"]["gaussianos"]), ("3d", 65536))
        self.assertEqual(est["vista_previa"]["mime"], "image/png")
        self.assertTrue(sal["carpeta"].startswith(os.path.join(self.rutas.GENERACIONES, "3d")))
        self.assertFalse(os.path.exists(os.path.join(self.rutas.GENERACIONES, "entradas", sal["job_id"])))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMusicaComfyUI(Base):
    """YuE2 y ACE-Step 1.5 por ComfyUI, con plantillas de los blueprints oficiales."""

    def setUp(self):
        super().setUp()
        self.yue = self.modelo("checkpoints/huggingface/yue2_3b_int8_convrot.safetensors", sha="a" * 64)
        self.ace = self.modelo("checkpoints/huggingface/ace_step_1.5_turbo_aio.safetensors", sha="b" * 64)
        self.sheet = self.modelo("audio_encoders/huggingface/sheetsage2_bf16.safetensors", sha="e" * 64)

    def cancion(self, plantilla, modelo, sha, **cambios):
        d = {"version_contrato": 1, "tipo": "musica", "modo": "txt2music", "motor_id": "comfyui",
             "plantilla": {"id": plantilla, "version": 1}, "modelo": {"id": modelo, "sha256": sha},
             "prompt": "pop indie con voz femenina", "letra": "[verse]\nLuz de la mañana\n[chorus]\nCanta",
             "negativo": "", "parametros": {}}
        d.update(cambios)
        return d

    def test_yue2_familia_letra_y_grafo(self):
        self.assertEqual(self.g._familia(None, "yue2_3b_int8_convrot.safetensors"), "yue2")
        self.assertEqual(self.g._familia(None, "ace_step_1.5_turbo_aio.safetensors"), "ace_step15")
        receta, plantilla, _ = self.g.validar(self.cancion("yue2-txt2music", self.yue, "a" * 64))
        g = self.g.grafo_comfyui(plantilla, receta, "musica/x/salida")
        self.assertEqual((g["2"]["inputs"]["lyrics"], g["2"]["inputs"]["style"], g["2"]["inputs"]["abc"]),
                         (receta["letra"], receta["prompt"], ""))
        self.assertEqual((g["5"]["inputs"]["steps"], g["7"]["class_type"], g["7"]["inputs"]["format"]),
                         (32, "SaveAudioAdvanced", "flac"))
        with self.assertRaises(self.g.ErrorEntrada):
            self.g.validar(self.cancion("yue2-txt2music", self.yue, "a" * 64, letra=""))
        with self.assertRaises(self.g.ErrorEntrada):                                  # una LoRA o modelo de otra familia
            self.g.validar(self.cancion("yue2-txt2music", self.ace, "b" * 64))

    def test_cover_con_audio_y_sheetsage(self):
        ruta = os.path.join(self.rutas.GENERACIONES, "entradas", "tema.wav")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        open(ruta, "wb").write(b"RIFF\x24\x00\x00\x00WAVEfmt " + b"\x00" * 40)
        receta, plantilla, _ = self.g.validar(self.cancion("yue2-cover", self.yue, "a" * 64, modo="cover",
                                                           entradas=[{"rol": "audio", "ruta": ruta}]))
        self.assertEqual(receta["componentes"]["codificador_audio"]["id"], self.sheet)
        g = self.g.grafo_comfyui(plantilla, receta, "p", {"audio": "j/audio.wav"})
        self.assertEqual((g["8"]["inputs"]["audio"], g["2"]["inputs"]["abc"], g["2"]["inputs"]["mode"]),
                         ("j/audio.wav", ["10", 0], "melody"))
        self.assertEqual(g["9"]["inputs"]["audio_encoder_name"], "huggingface/sheetsage2_bf16.safetensors")

    def test_ace_step_parametros(self):
        receta, plantilla, _ = self.g.validar(self.cancion("ace-step15-txt2music", self.ace, "b" * 64,
                                                           parametros={"bpm": 96, "tonalidad": "A minor"}))
        g = self.g.grafo_comfyui(plantilla, receta, "p")
        e = g["2"]["inputs"]
        self.assertEqual((e["bpm"], e["keyscale"], e["language"], e["timesignature"], g["6"]["inputs"]["steps"]),
                         (96, "A minor", "es", "4", 8))
        with self.assertRaises(self.g.ErrorEntrada):
            self.g.validar(self.cancion("ace-step15-txt2music", self.ace, "b" * 64, parametros={"tonalidad": "H dur"}))

    def info_musica(self, **cambios):
        """Un `/object_info` con las formas reales de ComfyUI 0.46: combos (`COMBO` con `options`), combos clásicos (la
        lista como tipo) y DynamicCombo (opciones con `key`). Las opciones son las de nodes_ace.py y nodes_yue2.py."""
        tonos = [f"{r} {q}" for q in ("major", "minor") for r in
                 ("C", "C#", "Db", "D", "D#", "Eb", "E", "F", "F#", "Gb", "G", "G#", "Ab", "A", "A#", "Bb", "B")]
        especiales = {
            ("TextEncodeAceStepAudio1.5", "keyscale"): ("COMBO", {"options": cambios.get("tonos", tonos)}),
            ("TextEncodeAceStepAudio1.5", "language"): ("COMBO", {"options": ["ca", "de", "en", "es", "fr", "it", "ja",
                                                                               "ko", "pt", "zh", "unknown"]}),
            ("TextEncodeAceStepAudio1.5", "timesignature"): ("COMBO", {"options": ["2", "3", "4", "6"]}),
            ("YuE2GenerateMusic", "mode"): ("COMBO", {"options": ["full", "melody"]}),
            ("SheetSage2AudioToABC", "mode"): ("COMBO", {"options": ["melody", "full"]}),
            ("KSampler", "sampler_name"): (cambios.get("samplers", ["euler", "dpm_2", "dpmpp_2m"]), {}),
            ("KSampler", "scheduler"): (["simple", "sgm_uniform", "karras"], {}),
            ("SaveAudioAdvanced", "format"): ("COMFY_DYNAMICCOMBO_V3", {"options": [{"key": "flac", "inputs": {}},
                                                                                   {"key": "mp3", "inputs": {}}]}),
        }
        info = {}
        for (ident, _), pl in self.g.plantillas().items():
            if not set(pl.get("familias") or []) & {"yue2", "ace_step15"}:
                continue
            for nodo in pl["grafo"].values():
                req = info.setdefault(nodo["class_type"], {"input": {"required": {}}})["input"]["required"]
                for nombre in nodo["inputs"]:
                    req[nombre] = especiales.get((nodo["class_type"], nombre), ("STRING", {}))
        return info

    def problemas_musica(self, info):
        return [x for x in self.g.problemas_de_plantillas(info) if x.startswith(("yue2-", "ace-step15-"))]

    def test_plantillas_frente_a_object_info(self):
        self.assertEqual(self.problemas_musica(self.info_musica()), [])
        sin_db = self.problemas_musica(self.info_musica(tonos=["C major", "A minor"]))
        self.assertTrue(any("«Db major» en «keyscale»" in x for x in sin_db), sin_db)
        sin_dpm = self.problemas_musica(self.info_musica(samplers=["euler"]))
        self.assertTrue(any("«dpm_2» en «sampler_name»" in x for x in sin_dpm), sin_dpm)
        self.assertEqual(self.g._opciones(("COMFY_DYNAMICCOMBO_V3", {"options": [{"key": "flac"}]})), ["flac"])
        self.assertIsNone(self.g._opciones(("INT", {"default": 1})))
        self.assertIsNone(self.g._opciones(("COMFY_DYNAMICCOMBO_V3", {"options": [{"nombre": "x"}]})))

    def test_lm_de_musica_en_gpu(self):
        receta, _, _ = self.g.validar(self.cancion("yue2-txt2music", self.yue, "a" * 64))
        self.assertEqual(self.g.opciones_comfyui(receta), ["--gpu-only"])
        self.assertEqual(self.g.opciones_comfyui({"modelo": {"familia": "h3"}}), [])   # MiniMax MiniMax H3 e imagen, como se
                                                                                       # midieron

    def test_memoria_de_seed_vc_cuenta_el_stt_previo(self):
        from gestor_modelos import generar_recursos
        gib = 1024 ** 3
        receta = {"tipo": "audio_voz", "motor_id": "seed-vc", "modelo": None}
        with mock.patch.object(generar_recursos, "_stt_disponible", lambda: {"bytes": 9 * gib}):
            self.assertEqual(self.g.necesidad_bytes(receta), int(9 * gib * 1.5 + 2 * gib))   # ≥ 14,6 GiB medidos
        with mock.patch.object(generar_recursos, "_stt_disponible", lambda: {"bytes": 1 * gib}):
            self.assertEqual(self.g.necesidad_bytes(receta), 6 * gib)

    def test_memoria_de_idol_por_comfyui_crece_con_los_gaussianos(self):
        gib = 1024 ** 3
        receta = {"tipo": "3d", "motor_id": "comfyui", "modelo": {"bytes": gib}, "componentes": {"vae": {"bytes": gib}},
                  "parametros": {"gaussianos": 131072}}
        self.assertEqual(self.g.necesidad_bytes(receta), 11 * gib)
        receta["parametros"]["gaussianos"] = 262144
        self.assertEqual(self.g.necesidad_bytes(receta), 13 * gib)
        self.assertEqual(self.g.necesidad_bytes({**receta, "motor_id": "idol-sdk"}), 52 * gib)

    def test_memoria_de_mflux_crece_con_los_pixeles_hasta_un_megapixel(self):
        gib = 1024 ** 3
        de = lambda lado: self.g.necesidad_bytes({"tipo": "imagen", "motor_id": "mflux", "modelo": {"bytes": 0},
                                                  "parametros": {"ancho": lado, "alto": lado}}) / gib
        self.assertEqual([de(512), de(1024), de(2048)], [1.0, 4.0, 4.0])

    def test_familias_de_idol_y_de_qwen3_asr(self):
        self.assertEqual(self.g._familia(None, "idol_fp16.safetensors"), "idol")
        self.assertIsNone(self.g._familia(None, "idol_decoder_fp16.safetensors"))
        self.assertEqual(self.g.familia_audio({"model_type": "qwen3_asr"}, "x/y"), "qwen3_asr")
        self.assertIsNone(self.g.familia_audio({"model_type": "qwen3_asr", "thinker_config": {
            "model_type": "qwen3_forced_aligner"}}, "x/y"))

    def test_la_plantilla_de_idol_encaja_en_los_nodos_de_comfyui_y_su_ply_se_recoge(self):
        """Los nodos, con las entradas que declara ComfyUI 0.48.0, y la clave con la que `SaveGLB` publica el archivo."""
        with mock.patch.dict(sys.modules, {"aiohttp": mock.Mock()}):  # lo trae el entorno de ComfyUI
            from gestor_modelos import comfyui_cliente
        uno = lambda *n: {k: ["X"] for k in n}
        nodos = {"UNETLoader": uno("unet_name", "weight_dtype"), "CLIPVisionLoader": uno("clip_name"),
                 "VAELoader": uno("vae_name"), "LoadBackgroundRemovalModel": uno("bg_removal_name"),
                 "LoadImage": uno("image"), "RemoveBackground": uno("bg_removal_model", "image"),
                 "TripoSplatPreprocessImage": uno("image", "mask", "erode_radius", "size"),
                 "TripoSplatConditioning": uno("clip_vision", "vae", "image"),
                 "KSampler": uno("model", "seed", "steps", "cfg", "sampler_name", "scheduler", "positive", "negative",
                                 "latent_image", "denoise"),
                 "VAEDecodeTripoSplat": uno("samples", "vae", "num_gaussians", "seed"),
                 "SplatToFile3D": {**uno("splat"), "format": ["COMBO", {"options": ["ply", "ksplat", "spz"]}]},
                 "SaveGLB": uno("mesh", "filename_prefix")}
        info = {k: {"input": {"required": v}} for k, v in nodos.items()}
        info["RemoveBackground"]["input"]["optional"] = uno("resolution")
        self.assertEqual([p for p in self.g.problemas_de_plantillas(info) if p.startswith("idol-comfy-splat@")], [])
        guardado = {"filename": "x.ply", "subfolder": "", "type": "output"}
        self.assertEqual(comfyui_cliente.salidas({"outputs": {"13": {"3d": [guardado]}, "7": {"images": [
            {**guardado, "type": "temp"}]}}}), [guardado])

    def test_memoria_musica_comfyui_con_codificador(self):
        gib = 1024 ** 3
        receta = {"tipo": "musica", "motor_id": "comfyui", "modelo": {"bytes": 4 * gib},
                  "componentes": {"codificador_audio": {"bytes": 1 * gib}}, "loras": []}
        self.assertEqual(self.g.necesidad_bytes(receta), int(5 * gib * 1.5 + 4 * gib))

    def test_duracion_flac(self):
        import struct as st
        hz, canales, bits, total = 44100, 2, 16, 44100 * 20
        x = (hz << 44) | ((canales - 1) << 41) | ((bits - 1) << 36) | total
        info = b"\x00" * 10 + x.to_bytes(8, "big") + b"\x00" * 16
        ruta = os.path.join(self.raiz, "c.flac")
        open(ruta, "wb").write(b"fLaC" + b"\x80" + st.pack(">I", 34)[1:] + info)
        self.assertEqual(self.g.duracion_flac(ruta), (20.0, 44100, 2))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEfimeras(Base):
    """La salida efímera solo queda con «Guardar»; descartarla o dejarla caducar la borra."""

    def setUp(self):
        super().setUp()
        from gestor_modelos.pruebas import _nvme_simulado
        # `firmas.registrar` resuelve la raíz de ranuras y sondearía el volumen real.
        _nvme_simulado.sustituir_deteccion(self, _nvme_simulado.volumen_simulado(self))

    def terminada(self, jid):
        from gestor_modelos import trabajos
        t = trabajos.leer(jid)
        carpeta = t["meta"]["carpeta"]
        salida = os.path.join(carpeta, "salida.png")
        open(salida, "wb").write(b"\x89PNG")
        trabajos.actualizar(jid, estado="completado", meta={**t["meta"], "salidas": [{"ruta": salida, "mime": "image/png"}],
                                                            "vista_previa": {"ruta": salida}})
        return carpeta, salida

    def test_guardar_mueve_a_su_carpeta_y_descartar_borra(self):
        from gestor_modelos import firmas_ranuras
        # Este caso cubre el guardado normal sin ranura; la firma se prueba por separado.
        sin_ranura = mock.patch.object(firmas_ranuras, "_fijar_ranura", return_value=None)
        sin_ranura.start()
        self.addCleanup(sin_ranura.stop)
        self.assertEqual(self.error(efimero="sí"), "entrada")
        sal = self.g.iniciar(self.datos(efimero=True), lanzar=lambda j: None)
        self.assertTrue(sal.get("job_id"), sal)
        carpeta, salida = self.terminada(sal["job_id"])
        self.assertIn(os.sep + ".efimeras" + os.sep, carpeta)
        receta = json.load(open(os.path.join(carpeta, "receta.json")))
        receta["salidas"] = [{"ruta": salida, "mime": "image/png"}]   # como la deja el proceso al terminar
        with open(os.path.join(carpeta, "receta.json"), "w") as f:
            json.dump(receta, f)
        self.assertEqual(self.g.descartar({"version_contrato": 1, "job_id": "zz"})["error"]["codigo"], "trabajo")
        g = self.g.guardar({"version_contrato": 1, "job_id": sal["job_id"]})
        self.assertIsNone(g["error"], g)
        self.assertTrue(g["efimero"] and g["guardada"])
        with open(os.path.join(g["carpeta"], "receta.json")) as f:   # E2E: la receta del disco también se mueve
            self.assertEqual([x["ruta"] for x in json.load(f)["salidas"]], [x["ruta"] for x in g["salidas"]])
        self.assertFalse(os.path.exists(carpeta))
        self.assertTrue(os.path.isfile(g["salidas"][0]["ruta"]) and "/imagen/" in g["salidas"][0]["ruta"])
        self.assertEqual(self.g.guardar({"version_contrato": 1, "job_id": sal["job_id"]})["error"]["codigo"], "estado")
        otra = self.g.iniciar(self.datos(efimero=True), lanzar=lambda j: None)
        carpeta2, _ = self.terminada(otra["job_id"])
        d = self.g.descartar({"version_contrato": 1, "job_id": otra["job_id"]})
        self.assertEqual((d["error"], d["salidas"]), (None, []))
        self.assertFalse(os.path.exists(carpeta2))
        normal = self.g.iniciar(self.datos(), lanzar=lambda j: None)           # sin efimero: como siempre
        self.terminada(normal["job_id"])
        self.assertEqual(self.g.guardar({"version_contrato": 1, "job_id": normal["job_id"]})["error"]["codigo"], "trabajo")

    def test_con_clave_de_brida_guardar_y_descartar_exigen_firma(self):
        import base64
        import subprocess
        from gestor_modelos import firmas
        for n in (firmas.ESTADO, firmas.NONCES):
            self.addCleanup(lambda r=self.rutas.estado(n): os.path.exists(r) and os.unlink(r))
        priv = os.path.join(self.raiz, "clave.pem")
        subprocess.run(["/usr/bin/openssl", "ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", priv],
                       check=True, capture_output=True)
        der = subprocess.run(["/usr/bin/openssl", "ec", "-in", priv, "-pubout", "-outform", "DER"],
                             check=True, capture_output=True).stdout
        sal = self.g.iniciar(self.datos(efimero=True), lanzar=lambda j: None)
        carpeta, _ = self.terminada(sal["job_id"])
        huella = self.g.estado(sal["job_id"])["efimera_huella"]
        self.assertTrue(huella.startswith("sha256:"))
        self.assertIsNone(firmas.registrar({"version_contrato": 1, "clave_publica": base64.b64encode(der).decode()})["error"])
        self.exigir_firma()
        jid = sal["job_id"]
        self.assertEqual(self.g.descartar({"version_contrato": 1, "job_id": jid})["error"]["codigo"], "firma")
        self.assertEqual(self.g.guardar({"version_contrato": 1, "job_id": jid,
                                         "confirmacion": {"confirmado": True, "huella": huella}})["error"]["codigo"], "firma")
        self.assertEqual(self.g.guardar({"version_contrato": 1, "job_id": jid, "confirmacion": {
            "confirmado": True, "huella": "sha256:otra"}})["error"]["codigo"], "confirmacion")
        self.assertTrue(os.path.isdir(carpeta))                                  # nada se tocó
        # La caducidad no la inicia el usuario: descarta sin firma.
        self.assertEqual(self.g.purgar_efimeras(ahora=time.time() + self.g.VIDA_EFIMERA_S + 60), [jid])
        self.assertFalse(os.path.exists(carpeta))

    def test_caduca_sin_guardar(self):
        sal = self.g.iniciar(self.datos(efimero=True), lanzar=lambda j: None)
        carpeta, _ = self.terminada(sal["job_id"])
        self.assertEqual(self.g.purgar_efimeras(), [])                          # aún dentro de su plazo
        self.assertEqual(self.g.purgar_efimeras(ahora=time.time() + self.g.VIDA_EFIMERA_S + 60), [sal["job_id"]])
        self.assertFalse(os.path.exists(carpeta))

@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestProcedencia(Base):
    """Procedencia, licencia como dato, cuantización, requisitos y compatibilidad de las LoRA."""

    def hf(self, rel, repo="org/repo-h3", sha="c" * 40, readme=None):
        snap = os.path.join(self.rutas.HF_HUB, "models--" + repo.replace("/", "--"), "snapshots", sha)
        destino = os.path.join(snap, os.path.basename(rel))
        os.makedirs(snap, exist_ok=True)
        Path(destino).write_bytes(banco.pesos(rel))
        if readme:
            open(os.path.join(snap, "README.md"), "w").write(readme)
        ruta = os.path.join(self.rutas.IMAGEN, rel)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        os.symlink(destino, ruta)
        return rel

    def test_procedencia_licencia_y_compatibilidad(self):
        modelo = self.hf("diffusion_models/huggingface/minimax_h3_int8_convrot.safetensors",
                         readme="---\nlicense: other\n---\n# H3\n")
        lora = self.modelo("loras/huggingface/h3_estilo.safetensors", base="MiniMax H3")
        c = self.g.recursos_contrato()
        self.assertIsNone(c["error"])
        por = {r["id"]: r for r in c["recursos"]}
        p = por[modelo]["procedencia"]
        self.assertEqual((p["fuente"], p["repo"], p["revision"], p["licencia"]), ("huggingface", "org/repo-h3", "c" * 40, "other"))
        self.assertEqual((por[modelo]["cuantizacion"], por[modelo]["familia_fuente"]), ("int8_convrot", "nombre"))
        self.assertEqual(por[lora]["procedencia"]["fuente"], "civitai")
        # Una ficha de HF guardada como .civitai.json mantiene su origen HF.
        rel = self.hf("loras/huggingface/s3_raw_lora.safetensors", repo="SulphurAI/Sulphur-3", sha="9ecc" + "0" * 36)
        ruta = os.path.join(self.rutas.IMAGEN, rel)
        json.dump({"origen": "huggingface", "baseModel": "MiniMaxAI/MiniMax-H3",
                   "repo": "SulphurAI/Sulphur-3", "sha256": "e" * 64},
                  open(ruta + ".civitai.json", "w"))
        c2 = self.g.recursos_contrato()
        por2 = {r["id"]: r for r in c2["recursos"]}
        self.assertEqual(por2[rel]["origen"], "huggingface")
        self.assertEqual(por2[rel]["procedencia"]["fuente"], "huggingface")
        self.assertEqual(por[lora]["familia_fuente"], "base_civitai")
        self.assertIn(modelo, [x["modelo"] for x in por[lora]["compatible_con"]])
        self.assertIn("base de Civitai", por[lora]["compatible_con"][0]["motivo"])
        # El sidecar de `planificar` manda sobre el enlace; y el relleno lo escribe para lo
        # bajado antes.
        hechos = self.g.completar_procedencia_hf(info=lambda repo, rev: {"licencia": "cc-by-nc-4.0", "gated": False})
        self.assertIn(modelo, hechos)
        self.assertEqual(self.g.procedencia(por[modelo])["licencia"], "cc-by-nc-4.0")
        self.assertEqual(self.g.completar_procedencia_hf(info=lambda repo, rev: self.fail("ya tiene sidecar")), [])

class TestExclusionesMultilingues(unittest.TestCase):
    """Revisión de seguridad: las exclusiones fijas en los idiomas de Haru, no solo en inglés y español."""

    def test_sexual_y_menores_en_otros_idiomas(self):
        from gestor_modelos import generar as g
        for t in ("une scène de sexe", "Porno auf Deutsch", "uma mulher nua", "голая женщина", "做爱的场景", "セックスの話",
                  "섹스 장면"):
            self.assertTrue(g.es_sexual(g._normal(t)), t)
        for t in ("Bonjour, comment ça va ?", "Привет, как дела?", "你好，今天天气很好", "sexto día", "continuer"):
            self.assertFalse(g.es_sexual(g._normal(t)), t)
        self.assertIsNotNone(g.comprobar_contenido(["une enfant nue"], []))
        self.assertIsNotNone(g.comprobar_contenido(["幼女 セックス"], []))
        self.assertIsNone(g.comprobar_contenido(["un enfant joue au parc"], []))           # menores sin nada sexual: sí
        self.assertIsNone(g.comprobar_contenido(["erotische Szene zweier Erwachsener"], []))   # adultos: sí
        self.assertEqual(set(g.patrones_sexuales()), {"palabras", "subcadenas"})

class TestClasificacionAudio(unittest.TestCase):
    """`planificar` reconoce los repos MLX de voz y música (para mlx-audio) y no los toma por MLX de
    chat."""

    def info(self, biblioteca, tags, config, pipeline=None, repo="mlx-community/x"):
        return {"repo": repo, "archivos": [{"ruta": "config.json", "tam": 10}, {"ruta": "model.safetensors", "tam": 10}],
                "tags": tags, "library_name": biblioteca, "config": config, "pipeline_tag": pipeline}

    def test_formato_tipo_y_modalidad(self):
        from gestor_modelos import descargas, hf
        casos = [
            (self.info("mlx-audio", [], {"model_type": "qwen3_tts"}, "text-to-speech"), "audio_voz"),
            (self.info("mlx", ["mlx"], {"istftnet": {}}, "text-to-speech", "mlx-community/Kokoro-82M-bf16"), "audio_voz"),
            (self.info("mlx", ["mlx"], {"model_type": "whisper"}, "automatic-speech-recognition"), "audio"),
            (self.info("mlx-audio", [], {"model_type": "minimax_music3"}, "text-to-audio"), "musica"),
        ]
        for info, modalidad in casos:
            c = hf.clasificar(info)
            self.assertEqual((c["formato"], c["tipo"]), ("audio-mlx", "audio"), info["config"])
            self.assertEqual(descargas._modalidad_preparada(info, c), modalidad)
        chat = hf.clasificar(self.info("mlx", ["mlx", "conversational"], {"model_type": "qwen3"}, "text-generation"))
        self.assertEqual((chat["formato"], chat["tipo"]), ("mlx", "chat"))


class TestComponenteHF(unittest.TestCase):
    """Un archivo suelto de HF va a su carpeta de ComfyUI; la cabecera se lee con Range, nunca el archivo."""

    def test_carpeta_por_ruta_o_por_tensores(self):
        from gestor_modelos import hf
        self.assertEqual(hf.carpeta_comfyui("diffusion_models/minimax_h3_fl2va_pruned_int8_convrot.safetensors"),
                         "diffusion_models")
        self.assertEqual(hf.carpeta_comfyui("unet/x.safetensors"), "diffusion_models")
        self.assertEqual(hf.carpeta_comfyui("vae/minimax_h3_audio_vae_fp32.safetensors"), "vae")
        self.assertEqual(hf.carpeta_comfyui("2840146/3228867/H3_Motion_BoosterV2.safetensors",
                                            ["diffusion_model.blocks.0.attn.lora_A.weight"]), "loras")
        self.assertEqual(hf.carpeta_comfyui("modelo.safetensors", ["model.diffusion_model.x.weight"]), "checkpoints")
        self.assertEqual(hf.carpeta_comfyui("../vae/x.safetensors"), "checkpoints")

    def test_cabecera_remota_con_dos_rangos(self):
        import struct
        from gestor_modelos import hf
        cabecera = json.dumps({"__metadata__": {}, "a.lora_down.weight": {}, "a.lora_up.weight": {}}).encode()
        cuerpo = struct.pack("<Q", len(cabecera)) + cabecera
        pedidas = []

        class Resp(io.BytesIO):
            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

        def abrir(req, timeout=None):
            pedidas.append(req.get_header("Range"))
            a, b = (int(x) for x in req.get_header("Range")[6:].split("-"))
            self.assertIn("/resolve/" + "f" * 40 + "/", req.full_url)
            return Resp(cuerpo[a:b + 1])
        claves = hf.claves_safetensors_remotas("org/repo", "f" * 40, "1/2/x.safetensors", abrir=abrir)
        self.assertEqual((sorted(claves), pedidas), (["a.lora_down.weight", "a.lora_up.weight"],
                                                      ["bytes=0-7", f"bytes=8-{7 + len(cabecera)}"]))
        self.assertEqual(hf.claves_safetensors_remotas("org/repo", "main", "x.safetensors", abrir=abrir), [])
        self.assertEqual(hf.claves_safetensors_remotas("org/repo", "f" * 40, "x.bin", abrir=abrir), [])

    def test_el_token_no_sigue_la_redireccion_a_otro_host(self):
        import http.server
        import threading
        from gestor_modelos import hf
        vistas = []

        class Manejador(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                vistas.append((self.path, self.headers.get("Authorization")))
                if self.path.startswith("/resolve"):
                    self.send_response(302)
                    self.send_header("Location", "https://cdn.example/firmada")
                    self.end_headers()
                else:
                    self.send_response(200)
                    self.end_headers()
                    self.wfile.write(b"ok")

            def log_message(self, *a):
                pass
        srv = http.server.HTTPServer(("127.0.0.1", 0), Manejador)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.shutdown)
        pedidas = []

        hosts = []

        def abrir_https(self_opener, req, *a, **k):   # el segundo salto (https) no sale a la red: se registra
            pedidas.append((req.full_url, req.get_header("Authorization")))
            hosts.append(req.get_header("Host"))
            raise OSError("sin red en la prueba")
        url = f"http://127.0.0.1:{srv.server_port}/resolve/x"
        req = hf.urllib.request.Request(url, headers={"Authorization": "Bearer secreto", "Range": "bytes=0-7"})
        original = hf.urllib.request.OpenerDirector.open

        def abrir(self_opener, r, *a, **k):
            if r.full_url.startswith("https://"):
                return abrir_https(self_opener, r)
            return original(self_opener, r, *a, **k)
        with mock.patch.object(hf.urllib.request.OpenerDirector, "open", abrir):
            with self.assertRaises(OSError):
                hf._abrir_sin_reenviar_token(req, timeout=5)
        self.assertEqual(vistas, [("/resolve/x", "Bearer secreto")])         # el token, solo al primer host
        self.assertEqual(pedidas, [("https://cdn.example/firmada", None)])   # la redirección, sin él
        self.assertEqual(hosts, [None])                                     # ni el Host del primer salto


if __name__ == "__main__":
    unittest.main()
