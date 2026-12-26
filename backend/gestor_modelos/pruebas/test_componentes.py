"""`componentes`, parte 1: el mapa oficial de componentes desde los blueprints de ComfyUI y la detección de la clase de
modelo por la cabecera, con caché. Sin ComfyUI real: blueprints de prueba y un detector simulado."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)


from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import casos_deteccion as banco   # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_componentes", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-b29-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


def _blueprint(models) -> dict:
    return {"nodes": [{"type": "UNETLoader", "properties": {"models": models}}]}


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestComponentes(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import componentes, motores, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.c = componentes
        self.raiz = tempfile.mkdtemp(prefix="comfy-", dir=os.environ["GESTOR_PRUEBA"])
        os.makedirs(os.path.join(self.raiz, "blueprints"))
        flux = [{"name": "flux1-dev.safetensors", "directory": "diffusion_models",
                 "url": "https://huggingface.co/Comfy-Org/flux1-dev/resolve/main/flux1-dev.safetensors"},
                {"name": "ae.safetensors", "directory": "vae",
                 "url": "https://huggingface.co/Comfy-Org/Lumina_Image_2.0_Repackaged/resolve/main/split_files/vae/ae.safetensors"},
                {"name": "clip_l.safetensors", "directory": "text_encoders",
                 "url": "https://huggingface.co/comfyanonymous/flux_text_encoders/resolve/main/clip_l.safetensors?download=true"},
                {"name": "malo.safetensors", "directory": "vae", "url": "https://ejemplo.com/malo.safetensors"},
                {"name": "salto.safetensors", "directory": "vae",
                 "url": "https://huggingface.co/a/b/resolve/main/../salto.safetensors"},
                {"name": "codigo.py", "directory": "vae", "url": "https://huggingface.co/a/b/resolve/main/codigo.py"},
                {"name": "x.safetensors", "directory": "/etc", "url": "https://huggingface.co/a/b/resolve/main/x.safetensors"}]
        with open(os.path.join(self.raiz, "blueprints", "Text to Image (Flux.1 Dev).json"), "w") as f:
            json.dump(_blueprint(flux), f)
        with open(os.path.join(self.raiz, "blueprints", "Sin modelos.json"), "w") as f:
            json.dump({"nodes": []}, f)
        p = parches_motores.parchear(motores, "version_instalada", lambda ident: "v0.46.0")
        p.start()
        self.addCleanup(p.stop)

    def test_mapa_solo_hf_y_carpetas_conocidas(self):
        m = self.c.mapa(self.raiz)
        self.assertEqual(len(m["flujos"]), 1)
        f = m["flujos"][0]
        self.assertEqual([a["nombre"] for a in f["principales"]], ["flux1-dev.safetensors"])
        self.assertEqual(sorted(a["nombre"] for a in f["componentes"]), ["ae.safetensors", "clip_l.safetensors"])
        clip = next(a for a in f["componentes"] if a["nombre"] == "clip_l.safetensors")
        self.assertEqual((clip["repo"], clip["ruta"], clip["carpeta"]),
                         ("comfyanonymous/flux_text_encoders", "clip_l.safetensors", "text_encoders"))
        self.assertEqual(m["descartadas"], 4)                     # otro host, «..», código y carpeta ajena
        self.assertEqual([x["flujo"] for x in self.c.flujos_de("flux1-dev.safetensors", m)],
                         ["Text to Image (Flux.1 Dev)"])

    def test_detectar_en_cache(self):
        archivo = os.path.join(self.raiz, "modelo.safetensors")
        with open(archivo, "wb") as f:
            f.write(banco.pesos("x.safetensors"))
        llamadas = []

        def ejecutar(orden, env):
            llamadas.append(orden)
            self.assertEqual(env["HF_HUB_OFFLINE"], "1")
            return json.dumps({"ruta": os.path.realpath(archivo), "clase": "Flux", "modo": "diffusion_model",
                               "trae_vae": False, "trae_codificador": False, "error": None}) + "\n"
        r = self.c.detectar([archivo, os.path.join(self.raiz, "no.safetensors"), os.path.join(self.raiz, "a.gguf")],
                            ejecutar=ejecutar)
        self.assertEqual(r[archivo]["clase"], "Flux")
        self.assertEqual(r[os.path.join(self.raiz, "no.safetensors")]["error"], "no existe")
        self.assertEqual(self.c.detectar([archivo], ejecutar=ejecutar)[archivo]["clase"], "Flux")
        self.assertEqual(len(llamadas), 1)                        # la segunda vez, de la caché


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestResolverYGrupo(unittest.TestCase):
    MAPA = {"comfyui": "v0.46.0", "flujos": [
        {"flujo": "Text to Image (Flux.1 Dev)",
         "principales": [{"nombre": "flux1-dev.safetensors", "carpeta": "diffusion_models", "repo": "a/b", "ruta": "flux1-dev.safetensors", "rama": "main"}],
         "componentes": [{"nombre": "ae.safetensors", "carpeta": "vae", "repo": "a/v", "ruta": "ae.safetensors", "rama": "main"},
                         {"nombre": "t5.safetensors", "carpeta": "text_encoders", "repo": "a/t", "ruta": "t5.safetensors", "rama": "main"},
                         {"nombre": "lora.safetensors", "carpeta": "loras", "repo": "a/l", "ruta": "lora.safetensors", "rama": "main"}]}]}
    CLASIF = {"flux1-dev.safetensors": {"clase": "Flux", "config": {"depth": 19}}}

    def _conf(self, prep):
        """Confirmación firmada para `generar.componentes` (patrón Clave/firma)."""
        from gestor_modelos import firmas
        return _firma_clave.confirmacion(firmas, self.clave, "generar.componentes", prep["confirmacion"]["huella"])

    def setUp(self):
        from gestor_modelos import componentes, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.c = componentes
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        from gestor_modelos import firmas
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)

    def det(self, resultado):
        return lambda rutas_: {r: resultado for r in rutas_}

    def test_resolver(self):
        r = self.c.resolver("/x/modelo.safetensors", m=self.MAPA, clasif=self.CLASIF, instalados={("vae", "ae.safetensors")},
                            detectar_fn=self.det({"clase": "Flux", "modo": "diffusion_model", "trae_vae": False,
                                                  "trae_codificador": False, "config": {"depth": 19}}))
        self.assertEqual((r["estado"], r["flujo"], r["exacto"]), ("faltan", "Text to Image (Flux.1 Dev)", True))
        self.assertEqual([a["nombre"] for a in r["faltan"]], ["t5.safetensors"])     # el VAE ya está; las LoRA no se piden
        otra = self.c.resolver("/x/m.safetensors", m=self.MAPA, clasif=self.CLASIF, instalados=set(),
                               detectar_fn=self.det({"clase": "Flux", "modo": "diffusion_model", "config": {"depth": 5}}))
        self.assertEqual((otra["estado"], otra["exacto"]), ("faltan", False))       # misma clase, otra variante
        aio = self.c.resolver("/x/m.safetensors", m=self.MAPA, clasif=self.CLASIF, instalados=set(),
                              detectar_fn=self.det({"clase": "SDXL", "modo": "checkpoint", "trae_vae": True,
                                                    "trae_codificador": True}))
        self.assertEqual(aio["estado"], "completo")
        nada = self.c.resolver("/x/m.safetensors", m=self.MAPA, clasif=self.CLASIF, instalados=set(),
                               detectar_fn=self.det({"clase": "QwenImage", "modo": "diffusion_model"}))
        self.assertEqual(nada["estado"], "sin_flujo")
        self.assertEqual(self.c.resolver("/x/m.safetensors", m=self.MAPA, clasif=self.CLASIF, instalados=set(),
                                         detectar_fn=self.det({"clase": None, "error": "x"}))["estado"], "desconocido")

    def test_grupo_con_una_confirmacion(self):
        from gestor_modelos import firmas, rutas
        modelo = os.path.join(rutas.IMAGEN, "diffusion_models", "flux-prueba.safetensors")
        os.makedirs(os.path.dirname(modelo), exist_ok=True)
        with open(modelo, "wb") as f:
            f.write(banco.pesos("x.safetensors"))
        self.addCleanup(os.unlink, modelo)
        falta = [{"nombre": "t5.safetensors", "carpeta": "text_encoders", "repo": "a/t", "ruta": "t5.safetensors"}]
        planes = []

        def planificar(entrada):
            self.assertEqual(entrada["componente_comfyui"], "text_encoders")
            planes.append(entrada)
            return {"estado": "listo", "plan_id": "p1", "huella": "h1", "referencia": {"hf": {"revision": "c" * 40}},
                    "destino": {"bytes_necesarios": 10}, "archivos": [{"sha256": "d" * 64}]}
        with mock.patch.object(self.c, "resolver", lambda ruta: {"estado": "faltan", "clase": "Flux", "faltan": falta,
                                                                  "necesarios": falta, "flujo": "F", "exacto": True}):
            prep = self.c.componentes({"version_contrato": 1, "modelo": "diffusion_models/flux-prueba.safetensors"},
                                      planificar=planificar)
        self.assertEqual((prep["estado"], prep["planes"][0]["revision"], prep["bytes"]), ("preparado", "c" * 40, 10))
        ejecutados = []

        def ejecutar(plan_id, datos, firma_verificada):
            ejecutados.append((plan_id, datos["confirmacion"]["huella"], firma_verificada))
            return {"job_id": "j1"}
        mala = self.c.componentes({"version_contrato": 1, "grupo_id": prep["grupo_id"],
                                   "confirmacion": {"confirmado": True, "huella": "sha256:otra"}}, ejecutar=ejecutar)
        self.assertEqual((mala["error"]["codigo"], ejecutados), ("confirmacion", []))
        ok = self.c.componentes({"version_contrato": 1, "grupo_id": prep["grupo_id"],
                                 "confirmacion": self._conf(prep)},
                                ejecutar=ejecutar)
        self.assertEqual((ok["estado"], ejecutados), ("aceptado", [("p1", "h1", True)]))
        otra_vez = self.c.componentes({"version_contrato": 1, "grupo_id": prep["grupo_id"],
                                       "confirmacion": self._conf(prep)},
                                      ejecutar=ejecutar)
        self.assertEqual(otra_vez["error"]["codigo"], "grupo")                  # un solo uso
        self.assertIn("generar.componentes", firmas.ACCIONES)
        for malo in ({"modelo": "../../etc/passwd"}, {"modelo": "no/existe.safetensors"}, {"grupo_id": "zz"}, {"otro": 1}):
            self.assertIsNotNone(self.c.componentes({"version_contrato": 1, **malo})["error"], malo)



def _sha(ruta):
    import hashlib
    with open(ruta, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def _arch(nombre, carpeta, repo="Comfy-Org/x"):
    return {"nombre": nombre, "carpeta": carpeta, "repo": repo, "ruta": f"{carpeta}/{nombre}", "rama": "main"}


# `componentes` parte 4: cada plantilla nueva, su modelo y sus componentes oficiales (rol
# → nombre).
CASOS = {
    "qwen-image21-txt2img": ("qwen_image_2.1_int8_convrot.safetensors",
                             {"codificador": ("text_encoders", "qwen3vl_8b_int8_convrot.safetensors"),
                              "vae": ("vae", "qwen_image_2.1_vae_bf16.safetensors")}),
    "h3-txt2img": ("minimax_h3_fl2va_pruned_int8_convrot.safetensors",
                   {"codificador": ("text_encoders", "qwen3vl_32b_minimax_h3_int8_convrot.safetensors"),
                    "vae_video": ("vae", "minimax_h3_video_vae_fp16.safetensors")}),
    "flux1-dif-txt2img": ("flux1-krea-dev_fp8_scaled.safetensors",
                          {"clip_l": ("text_encoders", "clip_l.safetensors"),
                           "t5": ("text_encoders", "t5xxl_fp16.safetensors"), "vae": ("vae", "ae.safetensors")}),
    "flux3-klein-txt2img": ("flux3-image-klein-base-int8-convrot.safetensors",
                            {"codificador": ("text_encoders", "qwen3vl_4b_int8_convrot.safetensors"),
                             "vae": ("vae", "flux2-vae.safetensors")}),
    "zimage-txt2img": ("z_image_turbo_bf16.safetensors",
                       {"codificador": ("text_encoders", "qwen_3_4b.safetensors"), "vae": ("vae", "ae.safetensors")}),
    "krea2-txt2img": ("krea2_turbo_int8_convrot.safetensors",
                      {"codificador": ("text_encoders", "qwen3vl_4b_fp8_scaled.safetensors"),
                       "vae": ("vae", "qwen_image_vae.safetensors")}),
    "ming02-txt2img": ("ming_image_0.2_design_int8_convrot.safetensors",
                       {"codificador": ("text_encoders", "ming_image_0.2_ling_mini_2.0_int8_convrot.safetensors"),
                        "vae": ("vae", "ming_image_vae_bf16.safetensors")}),
    "ideogram46-txt2img": ("ideogram_4.6_int8_convrot.safetensors",
                           {"codificador": ("text_encoders", "qwen3vl_8b_int8_convrot.safetensors"),
                            "vae": ("vae", "flux2-vae.safetensors"),
                            "redactor": ("loras", "qwen3vl_8b_ideogram_4.6_magic_prompt_lora_bf16.safetensors")}),
    "wan22-14b-t2v": ("wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors",
                      {"modelo_bajo": ("diffusion_models", "wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors"),
                       "codificador": ("text_encoders", "umt5_xxl_fp8_e4m3fn_scaled.safetensors"),
                       "vae": ("vae", "wan_2.1_vae.safetensors")}),
    "wan22-5b-t2v": ("wan2.2_ti2v_5B_fp16.safetensors",
                     {"codificador": ("text_encoders", "umt5_xxl_fp8_e4m3fn_scaled.safetensors"),
                      "vae": ("vae", "wan2.2_vae.safetensors")}),
}
MAPA4 = {"comfyui": "v0.46.0", "plantillas_oficiales": "0.1.137", "flujos": [
    {"flujo": "image_qwen_image_2_1_t2i", "fuente": "plantilla",
     "principales": [_arch("qwen_image_2.1_int8_convrot.safetensors", "diffusion_models", "Comfy-Org/Qwen-Image-2.1")],
     "componentes": [_arch("qwen3vl_8b_int8_convrot.safetensors", "text_encoders", "Comfy-Org/Qwen3-VL"),
                     _arch("qwen_image_2.1_vae_bf16.safetensors", "vae", "Comfy-Org/Qwen-Image-2.1"),
                     _arch("qwen3.5_9b_qwen_image_2.1_pe_t2i.int8_convrot.safetensors", "text_encoders",
                           "Comfy-Org/Qwen-Image-2.1")]},
    {"flujo": "video_minimax_h3_t2v", "fuente": "plantilla", "principales": [],
     "componentes": [_arch("minimax_h3_audio_vae_fp32.safetensors", "vae"),
                     _arch("minimax_h3_video_vae_fp16.safetensors", "vae"),
                     _arch("qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors", "text_encoders"),
                     _arch("qwen3vl_32b_minimax_h3_int8_convrot.safetensors", "text_encoders")]},
    {"flujo": "flux1_krea_dev", "fuente": "plantilla", "principales": [],
     "componentes": [_arch("clip_l.safetensors", "text_encoders"), _arch("t5xxl_fp16.safetensors", "text_encoders"),
                     _arch("ae.safetensors", "vae")]},
    {"flujo": "image_flux3_klein_t2i", "fuente": "plantilla", "principales": [],
     "componentes": [_arch("qwen3vl_4b_int8_convrot.safetensors", "text_encoders"),
                     _arch("flux2-vae.safetensors", "vae")]},
    {"flujo": "image_z_image_turbo", "fuente": "plantilla", "principales": [],
     "componentes": [_arch("qwen_3_4b.safetensors", "text_encoders")]},
    {"flujo": "image_krea2_turbo_t2i_int8", "fuente": "plantilla", "principales": [],
     "componentes": [_arch("qwen3vl_4b_fp8_scaled.safetensors", "text_encoders", "Comfy-Org/Krea-2"),
                     _arch("qwen_image_vae.safetensors", "vae", "Comfy-Org/Qwen-Image")]},
    {"flujo": "video_wan2_2_14B_t2v", "fuente": "plantilla",
     "principales": [_arch("wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors", "diffusion_models"),
                     _arch("wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors", "diffusion_models")],
     "componentes": [_arch("wan_2.1_vae.safetensors", "vae")]},
    {"flujo": "video_wan2_2_5B_ti2v", "fuente": "plantilla", "principales": [],
     "componentes": [_arch("umt5_xxl_fp8_e4m3fn_scaled.safetensors", "text_encoders"),
                     _arch("wan2.2_vae.safetensors", "vae")]},
    {"flujo": "image_ming_image_01_design_t2i", "fuente": "plantilla",
     "principales": [_arch("ming_image_0.2_design_int8_convrot.safetensors", "diffusion_models", "Comfy-Org/Ming-Image")],
     "componentes": [_arch("ming_image_0.2_ling_mini_2.0_int8_convrot.safetensors", "text_encoders", "Comfy-Org/Ming-Image"),
                     _arch("ming_image_vae_bf16.safetensors", "vae", "Comfy-Org/Ming-Image")]},
    {"flujo": "image_ideogram_4_6_text_to_image", "fuente": "plantilla",
     "principales": [_arch("ideogram_4.6_int8_convrot.safetensors", "diffusion_models", "ideogram-ai/Ideogram-4.6-dev-Comfy")],
     "componentes": [_arch("qwen3vl_8b_ideogram_4.6_magic_prompt_lora_bf16.safetensors", "loras",
                           "ideogram-ai/Ideogram-4.6-dev-Comfy")]}]}


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestParte4(unittest.TestCase):
    """Plantillas del gestor para modelos de solo difusión: el comparador común de `generar` y `resolver`."""

    def setUp(self):
        from gestor_modelos import componentes, generar, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.c, self.g, self.rutas = componentes, generar, rutas
        self.det = {}   # nombre de archivo → detección simulada (para las equivalencias)
        for nombre, valor in (("mapa_en_cache", lambda: MAPA4),
                              ("detectar", lambda rs, **k: {r: self.det.get(os.path.basename(r), {"clase": "X"})
                                                            for r in rs})):
            p = mock.patch.object(componentes, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        self.addCleanup(self._vaciar)

    def _vaciar(self):
        import shutil
        for c in ("diffusion_models", "text_encoders", "vae", "loras"):
            shutil.rmtree(os.path.join(self.rutas.IMAGEN, c), ignore_errors=True)

    def poner(self, carpeta, nombre, contenido=b"x"):
        ruta = os.path.join(self.rutas.IMAGEN, carpeta, "huggingface", nombre)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(banco.pesos(nombre, contenido))
        return ruta

    def validar(self, plantilla, modelo):
        ruta = os.path.join(self.rutas.IMAGEN, "diffusion_models", "huggingface", modelo)
        p = self.g.plantillas()[(plantilla, 1)]
        return self.g.validar({"version_contrato": 1, "tipo": p["tipo"], "modo": p["modo"], "motor_id": "comfyui",
                               "plantilla": {"id": plantilla, "version": 1}, "prompt": "un faro al amanecer",
                               "modelo": {"id": f"diffusion_models/huggingface/{modelo}",
                                          "sha256": _sha(ruta)}})

    def test_completo_si_y_solo_si_valida(self):
        for pid, (modelo, comps) in CASOS.items():
            for quitar in [None, *comps]:
                with self.subTest(plantilla=pid, sin=quitar):
                    self._vaciar()
                    ruta = self.poner("diffusion_models", modelo)
                    for rol, (carpeta, nombre) in comps.items():
                        if rol != quitar:
                            self.poner(carpeta, nombre)
                    r = self.c.resolver(ruta, plantilla={"id": pid, "version": 1})
                    if quitar is None:
                        self.assertEqual(r["estado"], "completo", r)
                        receta = self.validar(pid, modelo)[0]
                        self.assertEqual(sorted(receta["componentes"]), sorted(comps))
                    else:
                        self.assertEqual(r["estado"], "faltan", r)
                        self.assertEqual([(f["rol"], f["nombre"]) for f in r["faltan"]], [(quitar, comps[quitar][1])])
                        self.assertTrue(r["faltan"][0]["repo"])
                        with self.assertRaises(self.g.ErrorEntrada) as e:
                            self.validar(pid, modelo)
                        self.assertEqual(e.exception.codigo, "recurso")

    def test_no_pide_el_mejorador_de_prompts_opcional(self):
        ruta = self.poner("diffusion_models", "qwen_image_2.1_int8_convrot.safetensors")
        r = self.c.resolver(ruta)
        self.assertEqual(sorted(f["nombre"] for f in r["faltan"]),
                         ["qwen3vl_8b_int8_convrot.safetensors", "qwen_image_2.1_vae_bf16.safetensors"])
        self.assertEqual(r["plantillas"], ["qwen-image21-txt2img"])

    def test_equivalencia_medida_y_preferencia(self):
        ruta = self.poner("diffusion_models", "qwen_image_2.1_int8_convrot.safetensors")
        self.poner("vae", "qwen_image_2.1_vae_bf16.safetensors")
        self.poner("text_encoders", "qwen3vl_4b_int8_convrot.safetensors")          # otro codificador: no vale
        self.det["qwen3vl_4b_int8_convrot.safetensors"] = {"te_modelo": "QWEN3VL_4B"}
        self.assertEqual(self.c.resolver(ruta)["estado"], "faltan")
        self.poner("text_encoders", "qwen3vl_8b_bf16.safetensors")                   # la misma pieza en bf16
        self.det["qwen3vl_8b_bf16.safetensors"] = {"te_modelo": "QWEN3VL_8B"}
        r = self.c.resolver(ruta)
        self.assertEqual(r["estado"], "completo")
        cod = next(n for n in r["necesarios"] if n["rol"] == "codificador")
        self.assertTrue(cod["equivalente"])
        receta = self.validar("qwen-image21-txt2img", "qwen_image_2.1_int8_convrot.safetensors")[0]
        self.assertTrue(receta["componentes"]["codificador"]["id"].endswith("qwen3vl_8b_bf16.safetensors"))
        # Con el oficial instalado también, se elige el oficial (sin «hay varios»).
        self.poner("text_encoders", "qwen3vl_8b_int8_convrot.safetensors")
        receta = self.validar("qwen-image21-txt2img", "qwen_image_2.1_int8_convrot.safetensors")[0]
        self.assertTrue(receta["componentes"]["codificador"]["id"].endswith("qwen3vl_8b_int8_convrot.safetensors"))

    def test_el_tipo_solo_no_basta_para_un_codificador_ajustado(self):
        ruta = self.poner("diffusion_models", "minimax_h3_fl2va_pruned_int8_convrot.safetensors")
        self.poner("vae", "minimax_h3_video_vae_fp16.safetensors")
        self.poner("text_encoders", "qwen3vl_32b_instruct_int8.safetensors")       # Qwen3-VL-32B estándar
        self.det["qwen3vl_32b_instruct_int8.safetensors"] = {"te_modelo": "QWEN3VL_32B"}
        pl = {"id": "h3-txt2img", "version": 1}
        self.assertEqual(self.c.resolver(ruta, plantilla=pl)["estado"], "faltan")
        self.poner("text_encoders", "qwen3vl_32b_minimax_h3_w4a8.safetensors")     # el de MiniMax H3 en otra cuantización
        self.det["qwen3vl_32b_minimax_h3_w4a8.safetensors"] = {"te_modelo": "QWEN3VL_32B"}
        r = self.c.resolver(ruta, plantilla=pl)
        self.assertEqual(r["estado"], "completo")
        self.assertTrue(next(n for n in r["necesarios"] if n["rol"] == "codificador")["instalado"]
                        .endswith("qwen3vl_32b_minimax_h3_w4a8.safetensors"))

    def test_una_deteccion_que_falla_no_tumba_generar(self):
        modelo = "qwen_image_2.1_int8_convrot.safetensors"
        self.poner("diffusion_models", modelo)
        self.poner("vae", "qwen_image_2.1_vae_bf16.safetensors")
        self.poner("text_encoders", "qwen3vl_8b_bf16.safetensors")

        def roto(rs, **k):
            raise subprocess.TimeoutExpired("detector", 300)
        with mock.patch.object(self.c, "detectar", roto):
            with self.assertRaises(self.g.FaltaComponente):     # sin detección, sin equivalencia: falta, sin excepción rara
                self.validar("qwen-image21-txt2img", modelo)

    def test_origen_verificado_entre_varios_repos(self):
        m = {"flujos": [{"flujo": "a", "principales": [], "componentes": [_arch("ae.safetensors", "vae", "org/otro")]},
                        {"flujo": "b", "principales": [], "componentes": [_arch("ae.safetensors", "vae", "org/bueno")]}]}
        regla = {"carpeta": "vae", "oficiales": ["ae.safetensors"], "firma_forma": "f1"}
        firmas = {"org/otro": "f0", "org/bueno": "f1"}
        with mock.patch.object(self.c, "cabecera_remota", lambda repo, ruta, rama: repo):
            o = self.c._origen_verificado("ae.safetensors", regla, m, detectar_fn=lambda rs: {
                r: {"firma_forma": firmas[r]} for r in rs})
        self.assertEqual((o["repo"], o["origen_verificado"]), ("org/bueno", True))

    def test_vae_con_la_misma_forma_y_otra_raiz_no_vale(self):
        ruta = self.poner("diffusion_models", "wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors")
        self.poner("diffusion_models", "wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors")
        self.poner("text_encoders", "umt5_xxl_fp8_e4m3fn_scaled.safetensors")
        self.poner("vae", "qwen_image_vae.safetensors")             # misma forma que el de Wan 2.1, otros pesos
        self.det["qwen_image_vae.safetensors"] = {"firma_forma": "43f0ce13a84213d98f3824d7"}
        r = self.c.resolver(ruta, plantilla={"id": "wan22-14b-t2v", "version": 1})
        self.assertEqual([f["rol"] for f in r["faltan"]], ["vae"])
        self.poner("vae", "wan_2.1_vae_fp32.safetensors")           # el de Wan en otra precisión: sí
        self.det["wan_2.1_vae_fp32.safetensors"] = {"firma_forma": "43f0ce13a84213d98f3824d7"}
        self.assertEqual(self.c.resolver(ruta, plantilla={"id": "wan22-14b-t2v", "version": 1})["estado"], "completo")

    def test_wan_a14b_dos_modelos(self):
        alto = "wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors"
        ruta = self.poner("diffusion_models", alto)
        self.poner("text_encoders", "umt5_xxl_fp8_e4m3fn_scaled.safetensors")
        self.poner("vae", "wan_2.1_vae.safetensors")
        self.poner("diffusion_models", "mi_wan22_t2v_low_noise_merge.safetensors")   # uno de Civitai, por su familia
        datos = {"version_contrato": 1, "tipo": "video", "modo": "txt2vid", "motor_id": "comfyui",
                 "plantilla": {"id": "wan22-14b-t2v", "version": 1}, "prompt": "olas en una playa",
                 "modelo": {"id": f"diffusion_models/huggingface/{alto}",
                            "sha256": _sha(ruta)}}
        with self.assertRaises(self.g.FaltaComponente):  # no se mezcla con el experto FP8 al no declarar cuantización
            self.g.validar(datos)
        self.poner("diffusion_models", "wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors")   # el oficial, preferido   # el oficial, preferido
        receta, plantilla, _ = self.g.validar(datos)
        self.assertTrue(receta["componentes"]["modelo_bajo"]["id"].endswith("wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors"))
        grafo = self.g.grafo_comfyui(plantilla, receta, "x")
        self.assertEqual((grafo["2"]["inputs"]["unet_name"], grafo["10"]["inputs"]["end_at_step"],
                          grafo["11"]["inputs"]["start_at_step"]),
                         ("huggingface/wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors", 10, 10))
        with self.assertRaises(self.g.ErrorEntrada) as e:
            self.g.validar({**datos, "parametros": {"pasos": 10, "pasos_alto": 10}})
        self.assertEqual(e.exception.codigo, "entrada")
        G = 1024 ** 3   # Familia wan-14b, calibrada con el pico medido (98,4 GiB con 66,03 de pesos)
        r = {"tipo": "video", "modelo": {"id": alto, "bytes": 10 * G},
             "componentes": {"modelo_bajo": {"id": "wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors", "bytes": 10 * G},
                             "codificador": {"id": "umt5_xxl_fp8_e4m3fn_scaled.safetensors", "bytes": 5 * G},
                             "vae": {"id": "wan_2.1_vae.safetensors", "bytes": G}}}
        self.assertEqual(self.g._familia_memoria(r)["clave"], "wan-14b")
        self.assertEqual(self.g.necesidad_bytes(r), int(1.15 * 51 * G + 0.6771 * 640 * 640 * 81 / 1e6 * G))

    def test_requisitos_wan_cuantizados_usan_pareja_y_fit_actual(self):
        G = 1024 ** 3
        def recurso(nombre, carpeta, familia, gib, plantilla=False):
            id = f"{carpeta}/huggingface/{nombre}"
            return {"id": id, "carpeta": carpeta, "motor": "comfyui", "nombre": nombre, "archivo": nombre,
                    "bytes": int(gib * G), "familia": familia,
                    "plantillas": ["wan22-14b-t2v@v1"] if plantilla else [], "origen": "huggingface", "base": None}

        inventario = [
            recurso("GingerLabs_Wan2.2_T2V_A14B_High_Q5_K_M.gguf", "diffusion_models", "wan22_t2v_alto", 10.05, True),
            recurso("GingerLabs_Wan2.2_T2V_A14B_High_Q4_K_M.gguf", "diffusion_models", "wan22_t2v_alto", 8.99, True),
            recurso("GingerLabs_Wan2.2_T2V_A14B_Low_Q5_K_M.gguf", "diffusion_models", "wan22_t2v_bajo", 10.05),
            recurso("GingerLabs_Wan2.2_T2V_A14B_Low_Q4_K_M.gguf", "diffusion_models", "wan22_t2v_bajo", 8.99),
            recurso("umt5_xxl_fp8_e4m3fn_scaled.safetensors", "text_encoders", None, 6.27),
            recurso("wan_2.1_vae.safetensors", "vae", None, 0.24)
        ]
        plantilla = self.g.plantillas()[("wan22-14b-t2v", 1)]

        def candidatos(regla, items):
            return [(0, r) for r in items if r.get("carpeta") == regla.get("carpeta")
                    and (not regla.get("familia") or r.get("familia") == regla["familia"])]

        from gestor_modelos import generar_recursos
        with mock.patch.object(self.c, "candidatos", side_effect=candidatos), \
                mock.patch.object(generar_recursos, "memoria_suficiente",
                                  side_effect=lambda necesidad: (necesidad < int(59 * G), "según umbral de fixture")):
            self.g._enriquecer(inventario, [plantilla])

        altos = {r["cuantizacion"]: r for r in inventario if r["familia"] == "wan22_t2v_alto"}
        self.assertAlmostEqual(altos["q5_k_m"]["requisitos"]["memoria_estimada_bytes"] / G, 60.3, delta=0.2)
        self.assertAlmostEqual(altos["q4_k_m"]["requisitos"]["memoria_estimada_bytes"] / G, 57.8, delta=0.2)
        self.assertFalse(altos["q5_k_m"]["requisitos"]["cabe_ahora"])
        self.assertTrue(altos["q4_k_m"]["requisitos"]["cabe_ahora"])
        self.assertEqual(altos["q4_k_m"]["requisitos"]["con_componentes"], ["codificador", "modelo_bajo", "vae"])


    def test_h3_int4_prefiere_el_codificador_de_la_misma_cuantizacion(self):
        self._vaciar()
        modelo = "minimax_h3_fl2va_pruned_int4_convrot.safetensors"
        self.poner("diffusion_models", modelo)
        self.poner("text_encoders", "qwen3vl_32b_minimax_h3_int4_convrot.safetensors")
        self.poner("text_encoders", "qwen3vl_32b_minimax_h3_int8_convrot.safetensors")
        self.poner("vae", "minimax_h3_video_vae_fp16.safetensors")
        self.poner("vae", "minimax_h3_audio_vae_fp32.safetensors")
        receta = self.validar("h3-t2v", modelo)[0]
        self.assertTrue(receta["componentes"]["codificador"]["id"].endswith(
            "qwen3vl_32b_minimax_h3_int4_convrot.safetensors"))


    def test_lora_por_parejas_en_wan_a14b(self):
        alto = "wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors"
        ruta = self.poner("diffusion_models", alto)
        self.poner("diffusion_models", "wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors")
        self.poner("text_encoders", "umt5_xxl_fp8_e4m3fn_scaled.safetensors")
        self.poner("vae", "wan_2.1_vae.safetensors")
        la = self.poner("loras", "wan2.2_t2v_lightx2v_4steps_lora_v1.1_high_noise.safetensors", b"a")
        lb = self.poner("loras", "wan2.2_t2v_lightx2v_4steps_lora_v1.1_low_noise.safetensors", b"b")
        self.addCleanup(lambda: __import__("shutil").rmtree(os.path.join(self.rutas.IMAGEN, "loras"), ignore_errors=True))
        lora = lambda ruta_, modelo=None: {"id": "loras/huggingface/" + os.path.basename(ruta_), "sha256": _sha(ruta_),
                                           **({"modelo": modelo} if modelo else {})}
        datos = {"version_contrato": 1, "tipo": "video", "modo": "txt2vid", "motor_id": "comfyui",
                 "plantilla": {"id": "wan22-14b-t2v", "version": 1}, "prompt": "olas",
                 "modelo": {"id": f"diffusion_models/huggingface/{alto}", "sha256": _sha(ruta)}}
        receta, plantilla, _ = self.g.validar({**datos, "loras": [lora(la, "alto"), lora(lb, "bajo")]})
        self.assertEqual([l["modelo"] for l in receta["loras"]], ["alto", "bajo"])
        grafo = self.g.grafo_comfyui(plantilla, receta, "x")
        self.assertEqual((grafo["3"]["inputs"]["model"], grafo["4"]["inputs"]["model"]),
                         (["lora_alto1", 0], ["lora_bajo1", 0]))
        for malas, codigo in (([lora(la)], "entrada"),                       # sin `modelo`
                              ([lora(la, "medio")], "entrada"),
                              ([lora(lb, "alto")], "plantilla")):           # la de bajo ruido en el modelo alto
            with self.assertRaises(self.g.ErrorEntrada) as e:
                self.g.validar({**datos, "loras": malas})
            self.assertEqual(e.exception.codigo, codigo, malas)
        rec = {r["id"]: r for r in self.g.recursos_contrato()["recursos"]}
        self.assertIn("wan22-14b-t2v@v1", rec["loras/huggingface/" + os.path.basename(lb)]["plantillas"])
        with self.assertRaises(self.g.ErrorEntrada):                        # en una plantilla de un modelo, sin `modelo`
            self.g._loras({"loras": [lora(la, "alto")]}, self.g.plantillas()[("sdxl-txt2img", 1)], "sdxl", [])

    def test_origen_preferido_el_del_flujo_de_la_plantilla(self):
        m = {"flujos": [{"flujo": "otro", "principales": [], "componentes": [_arch("x.safetensors", "vae", "terceros/x")]},
                        {"flujo": "el_bueno", "principales": [], "componentes": [_arch("x.safetensors", "vae", "org/y")]}]}
        regla = {"carpeta": "vae", "oficiales": ["x.safetensors"]}
        self.assertEqual(self.c._origen_verificado("x.safetensors", regla, m, flujo="el_bueno")["repo"], "org/y")
        m["flujos"][1]["componentes"][0]["repo"] = "Comfy-Org/y"
        self.assertEqual(self.c._origen_verificado("x.safetensors", regla, m)["repo"], "Comfy-Org/y")

    def test_preferencia_entre_oficiales(self):
        modelo = "flux1-krea-dev_fp8_scaled.safetensors"
        self.poner("diffusion_models", modelo)
        for n in ("clip_l.safetensors", "t5xxl_fp8_e4m3fn_scaled.safetensors", "t5xxl_fp16.safetensors"):
            self.poner("text_encoders", n)
        self.poner("vae", "ae.safetensors")
        receta = self.validar("flux1-dif-txt2img", modelo)[0]
        self.assertTrue(receta["componentes"]["t5"]["id"].endswith("t5xxl_fp16.safetensors"))

    def test_h3_sin_plantilla_pide_tambien_el_vae_de_audio(self):
        ruta = self.poner("diffusion_models", "minimax_h3_fl2va_pruned_int8_convrot.safetensors")
        self.poner("text_encoders", "qwen3vl_32b_minimax_h3_int8_convrot.safetensors")
        self.poner("vae", "minimax_h3_video_vae_fp16.safetensors")
        self.assertEqual(self.c.resolver(ruta, plantilla={"id": "h3-txt2img", "version": 1})["estado"], "completo")
        todo = self.c.resolver(ruta)                       # las tres plantillas: el vídeo lleva audio
        self.assertEqual([(f["rol"], f["nombre"]) for f in todo["faltan"]],
                         [("vae_audio", "minimax_h3_audio_vae_fp32.safetensors")])
        self.assertEqual(self.c.resolver(ruta, plantilla={"id": "qwen-image21-txt2img", "version": 1})["estado"],
                         "sin_plantilla")

    def test_sin_plantilla_no_descarga(self):
        ruta = self.poner("diffusion_models", "modelo_raro.safetensors")
        with mock.patch.object(self.c, "resolver", lambda r, **k: {"estado": "faltan", "plantillas": [], "faltan": [
                _arch("t5.safetensors", "text_encoders")]}):
            r = self.c.componentes({"version_contrato": 1, "modelo": "diffusion_models/huggingface/modelo_raro.safetensors"},
                                   planificar=lambda e: self.fail("no debe planificar"))
        self.assertEqual(r["estado"], "sin_plantilla")
        self.assertTrue(os.path.exists(ruta))
        self.assertEqual(self.c.componentes({"version_contrato": 1, "modelo": "x.safetensors",
                                             "plantilla": {"id": "../x", "version": 1}})["error"]["codigo"], "entrada")

    def test_generar_devuelve_el_grupo_y_recursos_dice_que_falta(self):
        modelo = "qwen_image_2.1_int8_convrot.safetensors"
        ruta = self.poner("diffusion_models", modelo)
        self.poner("vae", "qwen_image_2.1_vae_bf16.safetensors")
        rec = {r["id"]: r for r in self.g.recursos_contrato()["recursos"]}
        estado = rec[f"diffusion_models/huggingface/{modelo}"]["componentes"]["qwen-image21-txt2img@v1"]
        self.assertEqual(estado, {"estado": "faltan", "faltan": [{"rol": "codificador", "carpeta": "text_encoders",
                                                                  "oficial": "qwen3vl_8b_int8_convrot.safetensors"}]})
        self.assertIn({"plantilla": "qwen-image21-txt2img@v1", "componente": "vae"},
                      rec["vae/huggingface/qwen_image_2.1_vae_bf16.safetensors"]["componente_de"])
        pedidos = []
        grupo = {"estado": "preparado", "grupo_id": "a" * 16, "faltan": [{"rol": "codificador"}], "bytes": 9,
                 "efectos": ["descarga"], "confirmacion": {"requerida": True, "huella": "sha256:x", "confirmado": False},
                 "red": {"usa": True, "proveedores": ["hf"]}, "lee_llavero": True, "error": None}
        with mock.patch.object(self.c, "componentes", lambda d: pedidos.append(d) or grupo):
            r = self.g.iniciar({"version_contrato": 1, "tipo": "imagen", "modo": "txt2img", "motor_id": "comfyui",
                                "plantilla": {"id": "qwen-image21-txt2img", "version": 1}, "prompt": "un faro",
                                "modelo": {"id": f"diffusion_models/huggingface/{modelo}",
                                           "sha256": _sha(ruta)}},
                               lanzar=lambda j: self.fail("no debe lanzar nada"))
        self.assertEqual((r["estado"], r["error"]["codigo"], r["componentes"]["grupo_id"]), ("error", "recurso", "a" * 16))
        self.assertEqual(pedidos[0]["plantilla"], {"id": "qwen-image21-txt2img", "version": 1})
        self.assertEqual((r["red"]["usa"], r["lee_llavero"]), (True, True))     # lo dice: consultó HF
        self.assertIsNone(self.g._error("x", "y")["componentes"])           # la clave siempre está

    def test_familias_nuevas(self):
        f = self.g._familia
        for base, nombre, esperada in ((None, "qwen_image_2.1_int8_convrot.safetensors", "qwen_image21"),
                                       (None, "qwen_image_2512_fp8_e4m3fn.safetensors", "qwen_image"),
                                       (None, "flux3-image-klein-int8-convrot.safetensors", "flux3"),
                                       (None, "flux-2-klein-4b.safetensors", "flux2"),
                                       (None, "minimax_h3_image_pruned_int8_convrot.safetensors", "h3_imagen"),
                                       (None, "z_image_turbo_bf16.safetensors", "zimage"),
                                       ("Qwen 2.1", "x", "qwen_image21"), ("Flux.3 Klein", "x", "flux3"),
                                       ("Flux 3 Video", "x", None), ("Flux.1 Krea", "x", "flux"),
                                       ("MiniMax H3 Image", "x", "h3_imagen"), ("Krea 2 Turbo", "x", "krea2"),
                                       (None, "p_q_image_2.1_8_steps_v0.1_comfyui_bf16.safetensors", "qwen_image21"),
                                       (None, "flux_3d_style_lora.safetensors", "flux"),
                                       (None, "wan2.2_i2v_high_noise_14B_fp8_scaled.safetensors", "wan22_i2v_alto"),
                                       ("Wan Video 2.2 T2V-A14B", "estilo_low_noise.safetensors", "wan22_t2v_bajo"),
                                       ("Wan Video 2.2 T2V-A14B", "flower.safetensors", "wan22_t2v"),
                                       (None, "wan2.2_ti2v_5B_fp16.safetensors", "wan22_5b"),
                                       (None, "ideogram_4.6_int8_convrot.safetensors", "ideogram46"),
                                       ("Ideogram 4.6", "x", "ideogram46"), (None, "ideogram_4_int8.safetensors", None),
                                       (None, "qwen3vl_8b_ideogram_4.6_magic_prompt_lora_bf16.safetensors", None)):
            self.assertEqual(f(base, nombre), esperada, (base, nombre))

    def test_autogrow_con_minimo_cero_es_opcional(self):
        p = self.g.plantillas()[("qwen-image21-txt2img", 1)]
        oi = {}
        for nodo in p["grafo"].values():
            oi[nodo["class_type"]] = {"input": {"required": {k: ["X", {}] for k in nodo["inputs"]}}}
        oi["TextEncodeQwenImage21"]["input"]["required"]["images"] = ["COMFY_AUTOGROW_V3", {"template": {"min": 0}}]
        propios = lambda: [x for x in self.g.problemas_de_plantillas(oi) if x.startswith("qwen-image21-txt2img")]
        self.assertEqual(propios(), [])
        oi["TextEncodeQwenImage21"]["input"]["required"]["images"] = ["COMFY_AUTOGROW_V3", {"template": {"min": 1}}]
        self.assertEqual(len(propios()), 1)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMapaConPlantillasOficiales(unittest.TestCase):
    def test_lee_el_paquete_del_venv_sin_las_de_pago(self):
        from gestor_modelos import componentes, motores, rutas
        base = tempfile.mkdtemp(prefix="comfy4-", dir=os.environ["GESTOR_PRUEBA"])
        os.makedirs(os.path.join(base, "ComfyUI", "blueprints"))
        sp = os.path.join(base, ".venv", "lib", "python3.12", "site-packages")
        tpl = os.path.join(sp, "comfyui_workflow_templates_json", "templates")
        os.makedirs(tpl)
        os.makedirs(os.path.join(sp, "comfyui_workflow_templates_json-0.1.137.dist-info"))
        qwen = [{"name": "qwen_image_2.1_int8_convrot.safetensors", "directory": "diffusion_models",
                 "url": "https://huggingface.co/Comfy-Org/Qwen-Image-2.1/resolve/main/diffusion_models/"
                        "qwen_image_2.1_int8_convrot.safetensors"}]
        for nombre in ("image_qwen_image_2_1_t2i.json", "api_bfl_flux3_t2i.json", "index.json"):
            with open(os.path.join(tpl, nombre), "w") as f:
                json.dump(_blueprint(qwen), f)
        with parches_motores.parchear(motores, "version_instalada", lambda ident: "v0.46.0"):
            m = componentes.mapa(os.path.join(base, "ComfyUI"))
        self.assertEqual(m["plantillas_oficiales"], "0.1.137")
        self.assertEqual([(f["flujo"], f["fuente"]) for f in m["flujos"]], [("image_qwen_image_2_1_t2i", "plantilla")])
        self.assertEqual(componentes.origen_de("qwen_image_2.1_int8_convrot.safetensors", "diffusion_models", m)["repo"],
                         "Comfy-Org/Qwen-Image-2.1")
        # La caché se rehace si cambia la versión del paquete de plantillas (aunque ComfyUI sea el mismo).
        llamadas = []
        guardado = {"comfyui": "v0.46.0", "plantillas_oficiales": "0.1.136", "flujos": [1]}
        from gestor_modelos import util
        util.guardar_json(rutas.estado(componentes.ARCHIVO), guardado, 0o600)
        with parches_motores.parchear(motores, "version_instalada", lambda ident: "v0.46.0"), \
                mock.patch.object(componentes, "plantillas_oficiales", lambda *a: (tpl, "0.1.137")), \
                mock.patch.object(componentes, "mapa", lambda *a: llamadas.append(1) or m):
            self.assertIs(componentes.mapa_en_cache(), m)
        self.assertEqual(llamadas, [1])


if __name__ == "__main__":
    unittest.main()
