"""Ming-Image 0.2 por ComfyUI nativo: catálogo, plantilla, inspección, placeholders, motor y memoria.

Cubre la integración declarativa de Ming-Image-0.2-Design (pesos de Comfy-Org) con el motor ComfyUI ya
registrado: la plantilla `ming02-txt2img` y sus tres componentes oficiales (DiT, codificador de texto y
VAE), su inspección contra el /object_info de ComfyUI 0.48.2, la resolución de sus placeholders en el
grafo, la selección de motor (con la oferta `motor instalar` de `motor-instalar` si el motor no está
instalado) y la reserva de memoria conservadora de familia sin medida.

Sin red: el repo de pesos se sirve desde su fixture grabado (`hf_comfyorg_ming_image.json`) por un
servidor local, y la inspección usa el /object_info grabado en vivo de los nodos Ming
(`object_info_comfyui_0482_ming.json`). Credenciales dobladas: el llavero real no se toca y ninguna
prueba abre diálogos. Se exige aislamiento (GESTOR_PRUEBA); todo se escribe dentro del sandbox.
"""
from __future__ import annotations

import contextlib
import copy
import hashlib
import http.server
import io
import json
import os
import re
import sys
import threading
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
if LIB not in sys.path:
    sys.path.insert(0, LIB)

from gestor_modelos import descargas, hardware, hf, inspector_comfyui, motor_mflux, motores, rutas  # noqa: E402
from gestor_modelos.pruebas import casos_deteccion as banco   # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

FIXTURES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures")
PERFIL = {"ram_gib": 128, "techo_wired_gib": 128, "wired_reposo_gib": 20, "gpu_mib": 0}

REPO = "Comfy-Org/Ming-Image"
REVISION = "6d403d8d73dcad7de33d60c856ceeb1e6a90e591"   # commit fijado del repo (revisión inmutable)
FLUJO = "image_ming_image_01_design_t2i"
PLANTILLA_ID = "ming02-txt2img"
_DIT_ARCHIVO = "ming_image_0.2_design_int8_convrot.safetensors"
_COD_ARCHIVO = "ming_image_0.2_ling_mini_2.0_int8_convrot.safetensors"
_VAE_ARCHIVO = "ming_image_vae_bf16.safetensors"
# Las rutas de repo de los tres componentes del flujo oficial → (carpeta ComfyUI, tamaño, sha256 LFS).
OFICIALES = {
    f"diffusion_models/{_DIT_ARCHIVO}": ("diffusion_models", 6175239953,
                                         "40732a86d99e47df8decc99acdee45ee42fd5d7ea6d3c70d5b6d40ec999a55a1"),
    f"text_encoders/{_COD_ARCHIVO}": ("text_encoders", 19507670525,
                                      "ea4403f8b20a46585273e277ea3ce505e0b96469e0b6ff3e9884654691fd9310"),
    f"vae/{_VAE_ARCHIVO}": ("vae", 253816696, "7f5bed402dc8c77dc2e0ab1929a85d4df433b7cf7b599dfa8c353da98db0b90a"),
}
# Ids de recurso en la biblioteca de imagen del sandbox (carpeta/huggingface/archivo), como los deja la descarga.
DIT = f"diffusion_models/huggingface/{_DIT_ARCHIVO}"
COD = f"text_encoders/huggingface/{_COD_ARCHIVO}"
VAE = f"vae/huggingface/{_VAE_ARCHIVO}"
KREA2 = "diffusion_models/huggingface/krea2_turbo_int8_convrot.safetensors"
NODOS_MING = {"UNETLoader", "CLIPLoader", "VAELoader", "CLIPTextEncode", "ModelSamplingFlux",
              "ModelAttentionBackend", "BasicGuider", "BasicScheduler", "KSamplerSelect", "RandomNoise",
              "EmptyLatentImage", "SamplerCustomAdvanced", "VAEDecode", "SaveImageAdvanced"}


def setUpModule():
    # Estas pruebas exigen aislamiento: colocan archivos y leen estado dentro del sandbox.
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con la suite (GESTOR_PRUEBA); el estado real no se toca")


def _sha(ruta: str) -> str:
    with open(ruta, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def _fixture(nombre: str) -> dict:
    with open(os.path.join(FIXTURES, nombre), encoding="utf-8") as f:
        return json.load(f)


class Servidor:
    """Servidor HTTP local que sirve el fixture del repo (sin red exterior)."""

    def __init__(self, respuestas):
        self.respuestas = respuestas
        servidor = self

        class Manejador(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_GET(self):
                cuerpo = servidor.respuestas(self.path.split("?", 1)[0])
                if cuerpo is None:
                    self.send_error(404)
                    return
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                try:
                    self.wfile.write(cuerpo)
                except OSError:
                    pass

        self.http = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Manejador)
        self.puerto = self.http.server_address[1]
        threading.Thread(target=self.http.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()

    def url(self) -> str:
        return f"http://127.0.0.1:{self.puerto}"

    def cerrar(self):
        self.http.shutdown()
        self.http.server_close()


class BaseAislada(unittest.TestCase):
    """Coloca los archivos de Ming bajo la biblioteca de imagen del sandbox y los retira al terminar."""

    def setUp(self):
        from gestor_modelos import generar
        self.g = generar
        self.plantilla = generar.plantillas()[(PLANTILLA_ID, 1)]
        self.puestos = []

    def poner(self, id_recurso: str, contenido: bytes = b"x") -> str:
        destino = os.path.join(rutas.IMAGEN, id_recurso)
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        with open(destino, "wb") as f:
            f.write(banco.pesos(id_recurso, contenido))
        self.puestos.append(destino)
        return destino

    def tearDown(self):
        for ruta in self.puestos:
            with contextlib.suppress(OSError):
                os.unlink(ruta)

    def datos(self, id_recurso: str, **extra) -> dict:
        return {"version_contrato": 1, "tipo": "imagen", "modo": "txt2img", "motor_id": "comfyui",
                "plantilla": {"id": PLANTILLA_ID, "version": 1},
                "prompt": "un póster de feria con tipografía grande y secciones",
                "modelo": {"id": id_recurso, "sha256": _sha(os.path.join(rutas.IMAGEN, id_recurso))}, **extra}


class TestCatalogo(BaseAislada):
    """El registro de Ming: plantilla, componentes oficiales con revisión/hash/tamaño y licencias aparte."""

    def test_la_plantilla_esta_registrada(self):
        p = self.plantilla
        self.assertEqual((p["motor"], p["tipo"], p["modo"]), ("comfyui", "imagen", "txt2img"))
        self.assertEqual(p["familias"], ["ming"])
        self.assertEqual(p["carpeta_modelo"], "diffusion_models")
        self.assertEqual(p["flujo_oficial"], FLUJO)
        self.assertTrue(p["requiere_modelo"] and p["requiere_prompt"])
        self.assertFalse(p["admite_negativo"])
        self.assertEqual(sorted(p["componentes"]), ["codificador", "vae"])
        self.assertEqual(p["componentes"]["codificador"]["carpeta"], "text_encoders")
        self.assertEqual(p["componentes"]["vae"]["carpeta"], "vae")
        self.assertEqual(p["componentes"]["codificador"]["oficiales"], [_COD_ARCHIVO])
        self.assertEqual(p["componentes"]["vae"]["oficiales"], [_VAE_ARCHIVO])

    def test_la_descripcion_dice_para_que_sirve_y_en_que_destaca(self):
        d = self.plantilla["descripcion"]
        self.assertIn("texto a imagen", d)
        self.assertIn("diseño", d)
        self.assertIn("alfa", d)   # la salida RGBA es lo que la distingue
        self.assertIn(FLUJO, d)    # de dónde sale la plantilla

    def test_los_tres_componentes_llevan_revision_hashes_y_tamanos(self):
        fix = _fixture("hf_comfyorg_ming_image.json")
        self.assertEqual(fix["sha"], REVISION)
        por_ruta = {s["rfilename"]: s for s in fix["siblings"]}
        for ruta_repo, (carpeta, tam, sha) in OFICIALES.items():
            with self.subTest(componente=ruta_repo):
                s = por_ruta[ruta_repo]
                self.assertEqual(s["size"], tam)
                self.assertEqual(s["lfs"]["sha256"], sha)
                self.assertTrue(ruta_repo.startswith(carpeta + "/"))   # la carpeta del flujo oficial
        # lo que la plantilla y el DiT piden son archivos de este repo, en sus carpetas oficiales
        pl = self.plantilla
        pide = {pl["componentes"][rol]["oficiales"][0]: pl["componentes"][rol]["carpeta"]
                 for rol in ("codificador", "vae")}
        pide[_DIT_ARCHIVO] = "diffusion_models"
        for nombre, carpeta in pide.items():
            self.assertIn(f"{carpeta}/{nombre}", por_ruta)

    def test_los_componentes_fijan_la_revision_del_repo(self):
        # La plantilla fija la revisión inmutable del repo; una revisión nueva solo entra por
        # actualización verificada, nunca siguiendo main a ciegas.
        for rol in ("codificador", "vae"):
            self.assertEqual(self.plantilla["componentes"][rol]["revision"], REVISION)

    def test_la_licencia_de_los_pesos_va_aparte_de_la_del_motor(self):
        fix = _fixture("hf_comfyorg_ming_image.json")
        licencia_pesos = (fix.get("cardData") or {}).get("license")
        licencia_motor = motores.registro()["comfyui"]["licencia"]
        self.assertEqual(licencia_pesos, "mit")
        self.assertEqual(licencia_motor, "GPL-3.0-only")
        self.assertNotEqual(licencia_pesos, licencia_motor)   # son registros distintos, nunca se funden

    def test_la_lista_curada_incluye_la_plantilla_y_sus_nodos(self):
        """El consumidor de la app (`comfyui-lista-curada`) ve la plantilla y exige sus nodos."""
        sal = inspector_comfyui.lista_curada()
        self.assertIn(f"{PLANTILLA_ID}@1", sal["plantillas"])
        self.assertTrue(NODOS_MING.issubset(set(sal["nodos"])))

    def test_ninguna_plantilla_mflux_nombra_ming(self):
        """Ming va por ComfyUI nativo: el adaptador MFlux no gana plantillas ni código específicos de Ming."""
        from gestor_modelos import generar
        for (_, _), p in generar.plantillas().items():
            if p["motor"] != "mflux":
                continue
            self.assertNotIn("ming", json.dumps(p, ensure_ascii=False).lower(),
                             f"la plantilla mflux {p['id']} nombra Ming")
        fuente = open(os.path.join(LIB, "gestor_modelos", "motor_mflux.py"), encoding="utf-8").read().lower()
        self.assertNotIn("ming", fuente)


class TestInspeccionObjectInfo(BaseAislada):
    """La plantilla supera la inspección contra el /object_info grabado en vivo de ComfyUI 0.48.2."""

    def setUp(self):
        super().setUp()
        self.oi = _fixture("object_info_comfyui_0482_ming.json")

    def problemas(self, oi=None):
        return [x for x in self.g.problemas_de_plantillas(oi if oi is not None else self.oi)
                if x.startswith(PLANTILLA_ID)]

    def test_el_fixture_cubre_todos_los_nodos_de_la_plantilla(self):
        clases = {n["class_type"] for n in self.plantilla["grafo"].values()}
        self.assertEqual(clases, NODOS_MING)
        self.assertEqual(set(self.oi), NODOS_MING)

    def test_la_plantilla_supera_la_inspeccion(self):
        self.assertEqual(self.problemas(), [])

    def test_un_tipo_de_codificador_que_el_nodo_no_admite_se_detecta(self):
        oi = copy.deepcopy(self.oi)
        tipos = oi["CLIPLoader"]["input"]["required"]["type"][0]
        self.assertIn("qwen_image", tipos)
        oi["CLIPLoader"]["input"]["required"]["type"][0] = [t for t in tipos if t != "qwen_image"]
        self.assertTrue(any("«qwen_image»" in x and "«type»" in x for x in self.problemas(oi)))

    def test_un_sampler_o_scheduler_que_no_existe_se_detecta(self):
        oi = copy.deepcopy(self.oi)
        self.assertIn("euler", oi["KSamplerSelect"]["input"]["required"]["sampler_name"][1]["options"])
        oi["KSamplerSelect"]["input"]["required"]["sampler_name"][1]["options"] = ["ddpm"]
        self.assertTrue(any("«euler»" in x for x in self.problemas(oi)))
        oi = copy.deepcopy(self.oi)
        self.assertIn("simple", oi["BasicScheduler"]["input"]["required"]["scheduler"][1]["options"])
        oi["BasicScheduler"]["input"]["required"]["scheduler"][1]["options"] = ["karras"]
        self.assertTrue(any("«simple»" in x for x in self.problemas(oi)))

    def test_una_entrada_que_el_nodo_no_tiene_se_detecta(self):
        oi = copy.deepcopy(self.oi)
        oi["UNETLoader"]["input"]["required"]["algo_raro"] = ["INT", {}]
        self.assertTrue(any("«algo_raro»" in x for x in self.problemas(oi)))

    def test_una_obligatoria_que_la_plantilla_no_rellena_se_detecta(self):
        oi = copy.deepcopy(self.oi)
        self.assertIn("weight_dtype", oi["UNETLoader"]["input"]["required"])
        del oi["UNETLoader"]["input"]["required"]["weight_dtype"]
        # la plantilla rellena weight_dtype; al quitarlo del nodo, la plantilla pone una entrada
        # que el nodo ya no conoce y la inspección lo señala
        self.assertTrue(any("weight_dtype" in x for x in self.problemas(oi)))


class TestPlaceholdersYReceta(BaseAislada):
    """`_comfyui`/`grafo_comfyui` resuelven los placeholders de la plantilla; nada de código específico de Ming."""

    def test_validar_resuelve_modelo_y_componentes(self):
        self.poner(DIT)
        self.poner(COD)
        self.poner(VAE)
        receta, plantilla, recurso = self.g.validar(self.datos(DIT))
        self.assertEqual(plantilla["id"], PLANTILLA_ID)
        self.assertEqual(recurso["familia"], "ming")
        self.assertEqual(sorted(receta["componentes"]), ["codificador", "vae"])
        self.assertTrue(receta["componentes"]["codificador"]["id"].endswith(_COD_ARCHIVO))
        self.assertTrue(receta["componentes"]["vae"]["id"].endswith(_VAE_ARCHIVO))
        self.assertEqual((receta["parametros"]["ancho"], receta["parametros"]["pasos"]), (1024, 12))

    def test_el_grafo_rellena_todos_los_placeholders(self):
        self.poner(DIT)
        self.poner(COD)
        self.poner(VAE)
        receta, plantilla, _ = self.g.validar(self.datos(DIT, parametros={"ancho": 1024, "alto": 1024,
                                                                         "pasos": 20, "seed": 4242, "lote": 1}))
        g = self.g.grafo_comfyui(plantilla, receta, "ming-prueba")
        # los nombres que espera el cargador de ComfyUI son relativos a su carpeta (`_relativo`)
        self.assertEqual(g["1"]["inputs"]["unet_name"], f"huggingface/{_DIT_ARCHIVO}")
        self.assertEqual(g["1"]["inputs"]["weight_dtype"], "default")
        self.assertEqual((g["2"]["inputs"]["clip_name"], g["2"]["inputs"]["type"], g["2"]["inputs"]["device"]),
                         (f"huggingface/{_COD_ARCHIVO}", "qwen_image", "default"))
        self.assertEqual(g["3"]["inputs"]["vae_name"], f"huggingface/{_VAE_ARCHIVO}")
        self.assertEqual((g["4"]["inputs"]["text"], g["4"]["inputs"]["clip"]),
                         ("un póster de feria con tipografía grande y secciones", ["2", 0]))
        # El modelo llega vía ModelAttentionBackend (nodo 14), como en el flujo oficial
        self.assertEqual((g["5"]["inputs"]["model"], g["5"]["inputs"]["max_shift"], g["5"]["inputs"]["base_shift"],
                          g["5"]["inputs"]["width"], g["5"]["inputs"]["height"]),
                         (["14", 0], 1.15, 0.5, 1024, 1024))
        self.assertEqual((g["6"]["inputs"]["model"], g["6"]["inputs"]["conditioning"]), (["5", 0], ["4", 0]))
        self.assertEqual((g["7"]["inputs"]["scheduler"], g["7"]["inputs"]["steps"], g["7"]["inputs"]["denoise"]),
                         ("simple", 20, 1.0))
        self.assertEqual(g["8"]["inputs"]["sampler_name"], "euler")
        self.assertEqual(g["9"]["inputs"]["noise_seed"], 4242)
        self.assertEqual((g["10"]["inputs"]["width"], g["10"]["inputs"]["height"], g["10"]["inputs"]["batch_size"]),
                         (1024, 1024, 1))
        self.assertEqual(g["11"]["inputs"], {"noise": ["9", 0], "guider": ["6", 0], "sampler": ["8", 0],
                                             "sigmas": ["7", 0], "latent_image": ["10", 0]})
        self.assertEqual((g["12"]["inputs"]["samples"], g["12"]["inputs"]["vae"]), (["11", 0], ["3", 0]))
        # SaveImageAdvanced con format png; «channels» queda en su defecto «auto» (conserva el alfa)
        self.assertEqual((g["13"]["inputs"]["images"], g["13"]["inputs"]["filename_prefix"], g["13"]["inputs"]["format"]),
                         (["12", 0], "ming-prueba", "png"))
        self.assertEqual(g["14"]["inputs"], {"model": ["1", 0], "attention": "pytorch attention"})
        self.assertNotIn("$", json.dumps(g))   # ningún hueco tipado sobrevive

    def test_la_familia_ming_se_reconoce_y_las_viejas_no_cambian(self):
        f = self.g._familia
        self.assertEqual(f(None, _DIT_ARCHIVO), "ming")
        self.assertEqual(f(None, _COD_ARCHIVO), "ming")
        self.assertEqual(f(None, _VAE_ARCHIVO), "ming")
        # El límite de palabra deja fuera a los FLUX cuyo nombre contiene «…ming image» por subcadena
        self.assertIsNone(f(None, "gaming_image_style.safetensors"))
        self.assertEqual(f(None, "flux1-dev-gaming_image.safetensors"), "flux")
        self.assertEqual(f(None, "flux_1_dev_streaming_image_fp8.safetensors"), "flux")
        # regresión de las familias existentes (código compartido): ninguna se mueve
        self.assertEqual(f(None, "krea2_turbo_int8_convrot.safetensors"), "krea2")
        self.assertEqual(f(None, "qwen_image_2.1_int8_convrot.safetensors"), "qwen_image21")
        self.assertEqual(f(None, "flux3-image-klein-base-int8-convrot.safetensors"), "flux3")
        self.assertEqual(f(None, "z_image_turbo_bf16.safetensors"), "zimage")
        self.assertIsNone(f(None, "algo_raro.safetensors"))

    def test_el_modelo_ming_sirve_para_su_plantilla(self):
        self.poner(DIT)
        self.poner(COD)
        self.poner(VAE)
        self.poner(KREA2)
        inventario = self.g.recursos()
        rec = next(r for r in inventario if r["id"] == DIT)
        self.assertEqual(rec["familia"], "ming")
        self.assertTrue(self.g._modelo_sirve_para(rec, self.plantilla))
        # un modelo de otra familia no sirve para esta plantilla
        rec_krea = next(r for r in inventario if r["id"] == KREA2)
        self.assertFalse(self.g._modelo_sirve_para(rec_krea, self.plantilla))

    def test_faltar_un_componente_se_avisa_con_su_codigo(self):
        self.poner(DIT)
        self.poner(VAE)   # sin el codificador
        with self.assertRaises(self.g.ErrorEntrada) as e:
            self.g.validar(self.datos(DIT))
        self.assertEqual(e.exception.codigo, "recurso")


class TestSeleccionMotor(BaseAislada):
    """Elegir Ming lleva a ComfyUI; sin motor instalado, la oferta es la orden `motor
    instalar` existente."""

    def test_la_plantilla_es_de_comfyui_y_otro_motor_se_rechaza(self):
        self.assertEqual(self.plantilla["motor"], "comfyui")
        self.poner(DIT)   # el rechazo es por el motor, antes de mirar el modelo; el sha se calcula igual
        with self.assertRaises(self.g.ErrorEntrada) as e:
            self.g.validar(self.datos(DIT, motor_id="mflux"))
        self.assertIn("no es de ese motor", str(e.exception))

    def test_un_modelo_de_otra_familia_se_rechaza(self):
        self.poner(KREA2)
        with self.assertRaises(self.g.ErrorEntrada) as e:
            self.g.validar(self.datos(KREA2))
        self.assertEqual(e.exception.codigo, "plantilla")
        self.assertIn("ming", str(e.exception))

    def test_sin_motor_instalado_dice_cual_instalar(self):
        self.poner(DIT)
        self.poner(COD)
        self.poner(VAE)
        lanzados = []
        with parches_motores.parchear(motores, "binario", lambda _m: None):
            sal = self.g.iniciar(self.datos(DIT), lanzar=lambda j: lanzados.append(j))
        self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("error", "motor"))
        self.assertIn("ComfyUI", sal["error"]["mensaje"])
        self.assertEqual(sal["motor"]["id"], "comfyui", "con su id se ofrece instalarlo ahí mismo")
        self.assertEqual(lanzados, [])                             # nada se lanza ni se encola

    def test_con_motor_instalado_el_trabajo_se_acepta_y_lanza(self):
        self.poner(DIT)
        self.poner(COD)
        self.poner(VAE)
        lanzados = []
        casa = os.path.join(rutas.BRIDA_TMP, "casa-ming")
        os.makedirs(casa, exist_ok=True)
        with parches_motores.parchear(motores, "binario", lambda _m: os.path.join(casa, "python")), \
             mock.patch.object(rutas, "NVME", casa):
            sal = self.g.iniciar(self.datos(DIT), lanzar=lambda j: lanzados.append(j))
        self.assertIsNone(sal["error"])
        self.assertTrue(sal["job_id"])
        self.assertEqual(len(lanzados), 1)


class TestDescargaComponentes(unittest.TestCase):
    """Los componentes se planifican solos con su carpeta: revisión fijada, licencia MIT, caché de HF."""

    @classmethod
    def setUpClass(cls):
        datos = _fixture("hf_comfyorg_ming_image.json")
        cuerpo = json.dumps(datos).encode()

        def respuestas(ruta):
            return cuerpo if ruta == f"/api/models/{REPO}" else None

        cls.srv = Servidor(respuestas)
        cls._host = mock.patch.object(hf, "HOST", cls.srv.url())
        cls._host.start()

    @classmethod
    def tearDownClass(cls):
        cls._host.stop()
        cls.srv.cerrar()

    @contextlib.contextmanager
    def dobles(self):
        # la reducción real de `info_modelo` sobre el fixture servido por el servidor local, antes de doblar
        info = hf.info_modelo(REPO)

        def _info_doble(*a, **k):
            # El doble respeta la revisión; solo responde a la fijada del repo (o a «main»), nunca a otra.
            revision = a[1] if len(a) > 1 else k.get("revision")
            if revision not in (None, REVISION):
                raise AssertionError(f"info_modelo pidió una revisión que no es la fijada: {revision!r}")
            return copy.deepcopy(info)

        with mock.patch.object(descargas.credenciales, "leer", lambda _p: None), \
             mock.patch.object(hf, "info_modelo", _info_doble), \
             mock.patch.object(hf, "completar_config", lambda i, _t=None: i), \
             mock.patch.object(hf, "leer_archivo", lambda *a, **k: json.dumps({"model_type": "x"}).encode()), \
             mock.patch.object(hardware, "perfil", lambda: PERFIL), \
             mock.patch.object(descargas, "_ya_dado_de_alta", lambda _r, _s: None), \
             mock.patch.object(hf, "claves_safetensors_remotas", lambda *a, **k: []):
            yield

    def test_cada_componente_se_planifica_solo_con_su_carpeta(self):
        for ruta_repo, (carpeta, tam, sha) in OFICIALES.items():
            with self.subTest(componente=ruta_repo), self.dobles():
                plan = descargas.preparar({"origen": "hf", "repo": REPO, "archivo": ruta_repo})
                self.assertEqual(plan["clasificacion"]["formato"], "componente-comfyui")
                self.assertEqual(plan["clasificacion"]["carpeta_comfyui"], carpeta)
                self.assertEqual(plan["plan"]["archivos"], [ruta_repo])
                self.assertEqual(plan["bytes"], tam)
                self.assertEqual(plan["sha"], REVISION)          # la revisión inmutable del repo
                self.assertEqual(plan["licencia"], "mit")        # la licencia de los pesos
                self.assertEqual(plan["destino"], rutas.HF_HUB)  # la caché de HF: nunca --local-dir
                self.assertEqual(plan["modalidad"], "imagen")

    def test_la_carpeta_del_flujo_oficial_manda_aunque_venga_de_otro_lado(self):
        with self.dobles():
            plan = descargas.preparar({"origen": "hf", "repo": REPO,
                                      "archivo": f"text_encoders/{_COD_ARCHIVO}",
                                      "componente_comfyui": "text_encoders"})
        self.assertEqual(plan["clasificacion"]["carpeta_comfyui"], "text_encoders")
        self.assertEqual(plan["plan"]["archivos"], [f"text_encoders/{_COD_ARCHIVO}"])

    def test_la_revision_fijada_se_usa_al_planificar(self):
        # El plan de descarga usa la revisión que fija la plantilla, no el HEAD de main.
        with self.dobles():
            plan = descargas.preparar({"origen": "hf", "repo": REPO, "archivo": f"text_encoders/{_COD_ARCHIVO}",
                                      "componente_comfyui": "text_encoders", "revision": REVISION})
        self.assertEqual(plan["sha"], REVISION)

    def test_una_revision_que_no_es_la_fijada_se_rechaza(self):
        # El doble de info_modelo solo responde a la revisión fijada (o a main); cualquier otra falla.
        with self.dobles():
            with self.assertRaises(AssertionError):
                descargas.preparar({"origen": "hf", "repo": REPO, "archivo": f"text_encoders/{_COD_ARCHIVO}",
                                    "componente_comfyui": "text_encoders", "revision": "0" * 40})

    def test_la_revision_llega_al_faltan_de_componentes(self):
        # La revisión de la plantilla llega al faltan de componentes (el handler la baja al planificar).
        from gestor_modelos import componentes as comp, generar
        plantilla = generar.plantillas()[(PLANTILLA_ID, 1)]
        m = {"flujos": [{"flujo": FLUJO,
                         "principales": [{"nombre": _DIT_ARCHIVO, "carpeta": "diffusion_models", "repo": REPO,
                                          "ruta": f"diffusion_models/{_DIT_ARCHIVO}", "rama": "main"}],
                         "componentes": [
                             {"nombre": _COD_ARCHIVO, "carpeta": "text_encoders", "repo": REPO,
                              "ruta": f"text_encoders/{_COD_ARCHIVO}", "rama": "main"},
                             {"nombre": _VAE_ARCHIVO, "carpeta": "vae", "repo": REPO,
                              "ruta": f"vae/{_VAE_ARCHIVO}", "rama": "main"}]}]}
        base = {"clase": "diffusion_model", "modo": "diffusion_model", "trae_vae": False,
                "trae_codificador": False, "flujo": None, "exacto": None, "necesarios": [], "faltan": [],
                "plantillas": []}
        res = comp._por_plantillas(base, [plantilla], inventario=[], m=m, detectar_fn=lambda rs: {})
        faltan = {f["rol"]: f for f in res["faltan"]}
        self.assertEqual(faltan["codificador"]["revision"], REVISION)
        self.assertEqual(faltan["vae"]["revision"], REVISION)
        self.assertEqual(faltan["codificador"]["repo"], REPO)

        # El handler real `componentes.componentes()` baja la revisión fijada al planificador
        # para cada archivo que falta. El resolver se inyecta con el `faltan` real de `_por_plantillas`
        # (no un «ok» constante) y el planificador registra lo que recibe.
        ruta_dit = os.path.join(rutas.IMAGEN, DIT)
        os.makedirs(os.path.dirname(ruta_dit), exist_ok=True)
        with open(ruta_dit, "wb") as f:
            f.write(banco.pesos(DIT))

        def quitar_dit():
            with contextlib.suppress(OSError):
                os.unlink(ruta_dit)
        self.addCleanup(quitar_dit)

        recibidas = []

        def planificar(entrada):
            recibidas.append(entrada)
            return {"estado": "listo", "plan_id": f"plan-{len(recibidas)}", "huella": f"huella-{len(recibidas)}",
                    "referencia": {"hf": {"revision": entrada.get("revision")}},
                    "destino": {"bytes_necesarios": 0}, "archivos": []}

        with mock.patch.object(comp, "resolver", lambda ruta, **k: res):
            sal = comp.componentes({"version_contrato": 1, "modelo": DIT,
                                    "plantilla": {"id": PLANTILLA_ID, "version": 1}},
                                   planificar=planificar)
        self.assertEqual(sal["estado"], "preparado")
        self.assertEqual(len(recibidas), 2)   # codificador y VAE: un plan por cada archivo faltante
        por_archivo = {e["archivo"]: e for e in recibidas}
        self.assertEqual(set(por_archivo), {faltan["codificador"]["ruta"], faltan["vae"]["ruta"]})
        for e in recibidas:
            self.assertEqual(e.get("revision"), REVISION)   # la revisión inmutable, en cada archivo
        self.assertEqual({p["archivo"]: p["revision"] for p in sal["planes"]},
                         {faltan["codificador"]["ruta"]: REVISION, faltan["vae"]["ruta"]: REVISION})

    def test_el_repo_entero_no_se_baja_por_nombre(self):
        with self.dobles():
            info = hf.info_modelo(REPO)
            self.assertTrue(hf.es_repo_componentes(info))
            self.assertFalse(hf.es_repo_modelo_completo(info, hf.clasificar(info)))
            with self.assertRaises(ValueError) as cm:
                descargas.preparar({"origen": "hf", "repo": REPO})
        mensaje = str(cm.exception)
        self.assertIn("componentes", mensaje)
        self.assertIn("plantilla", mensaje)   # la vía correcta: los componentes que pide la plantilla


class TestMemoriaConservadora(unittest.TestCase):
    """Hasta medir: el fallback de familia, sin calibración registrada y sin presentar los pesos como pico."""

    RECETA = {"tipo": "imagen", "motor_id": "comfyui",
              "modelo": {"id": DIT, "bytes": OFICIALES[f"diffusion_models/{_DIT_ARCHIVO}"][1], "familia": "ming"},
              "componentes": {"codificador": {"id": COD, "bytes": OFICIALES[f"text_encoders/{_COD_ARCHIVO}"][1]},
                              "vae": {"id": VAE, "bytes": OFICIALES[f"vae/{_VAE_ARCHIVO}"][1]}},
              "loras": [], "parametros": {"ancho": 1024, "alto": 1024}}

    def test_usa_el_fallback_conservador_de_familia_sin_medida(self):
        from gestor_modelos import generar
        familia = generar._familia_memoria(self.RECETA)
        self.assertIsNotNone(familia)
        self.assertEqual(familia["clave"], "sin-medir-imagen")
        self.assertEqual(familia["factor"], 1.0)          # todos los pesos residentes
        self.assertEqual(familia["trabajo_mpx"], 6.0)     # el trabajo del mayor medido
        # ninguna calibración registrada nombra a Ming: no hay evidencia todavía
        nombres = " ".join(os.path.basename(x["id"]) for x in
                           [self.RECETA["modelo"], *self.RECETA["componentes"].values()]).lower()
        for f in generar.FAMILIAS_MEMORIA:
            self.assertNotIn("ming", f["familias"])
            self.assertIsNone(re.search(f["nombres"], nombres), f"calibración {f['clave']} cuela a Ming")

    def test_la_reserva_cuenta_pesos_mas_trabajo_y_no_es_solo_los_pesos(self):
        from gestor_modelos import generar
        gib = 1024 ** 3
        pesos = sum(OFICIALES[r][1] for r in OFICIALES)
        mpx = 1024 * 1024 / 1_000_000
        self.assertEqual(generar.necesidad_bytes(self.RECETA), int(pesos + 6.0 * mpx * gib))
        self.assertGreater(generar.necesidad_bytes(self.RECETA), pesos)   # los pesos no son el pico

    def test_lo_int8_no_se_dobla_como_lo_fp8(self):
        """En MPS solo los fp8 se cargan al doble; los int8_convrot de Ming ocupan lo que pesa."""
        from gestor_modelos import generar
        self.assertEqual(generar._bytes_en_mps({"id": DIT, "bytes": 100}, "comfyui"), 100)
        self.assertEqual(generar._bytes_en_mps({"id": "x_fp8_scaled.safetensors", "bytes": 100}, "comfyui"), 200)


class TestContratoPorLaViaReal(unittest.TestCase):
    """El CLI publica la plantilla y el recurso de Ming con su estado de componentes.

    Se carga el propio `bin/modelos-control` en proceso (mismo aislamiento y misma pid que la prueba, como
    `test_descargas_clasif_01`): el aislamiento de la biblioteca es por proceso, y un subproceso con otra
    pid no vería los archivos colocados.
    """

    @classmethod
    def setUpClass(cls):
        import importlib.machinery
        import importlib.util
        os.environ["GESTOR_LIB"] = LIB   # el CLI lee GESTOR_LIB al cargarse, nunca la instalación
        cargador = importlib.machinery.SourceFileLoader("modelos_control", os.path.join(LIB, "bin", "modelos-control"))
        spec = importlib.util.spec_from_loader("modelos_control", cargador)
        cls.mc = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.mc)
        cls.dit = os.path.join(rutas.IMAGEN, DIT)
        os.makedirs(os.path.dirname(cls.dit), exist_ok=True)
        with open(cls.dit, "wb") as f:
            f.write(banco.pesos(DIT))

    @classmethod
    def tearDownClass(cls):
        with contextlib.suppress(OSError):
            os.unlink(cls.dit)

    def cli(self, *argv) -> dict:
        buf = io.StringIO()
        with mock.patch.object(sys, "argv", ["modelos-control", *argv, "--json"]), \
             contextlib.redirect_stdout(buf):
            rc = self.mc.main()
        self.assertEqual(rc, 0, buf.getvalue()[-2000:])
        return json.loads(buf.getvalue())

    def test_generar_recursos_publica_ming_con_comfyui(self):
        sal = self.cli("generar-recursos")
        tpl = next(p for p in sal["plantillas"] if p["id"] == PLANTILLA_ID)
        self.assertEqual(tpl["motor"], "comfyui")
        self.assertEqual(tpl["flujo_oficial"], FLUJO)
        self.assertEqual(tpl["familias"], ["ming"])
        self.assertEqual(tpl["componentes"]["codificador"]["oficiales"], [_COD_ARCHIVO])
        rec = next(r for r in sal["recursos"] if r["id"] == DIT)
        self.assertEqual(rec["familia"], "ming")
        self.assertEqual(rec["plantillas"], [f"{PLANTILLA_ID}@v1"])
        estado = rec["componentes"][f"{PLANTILLA_ID}@v1"]
        self.assertEqual(estado["estado"], "faltan")   # solo faltan el codificador y el VAE (no colocados aquí)
        self.assertEqual([(f["rol"], f["oficial"]) for f in estado["faltan"]],
                         [("codificador", _COD_ARCHIVO), ("vae", _VAE_ARCHIVO)])

    def test_lista_curada_publica_la_plantilla(self):
        sal = self.cli("comfyui-lista-curada")
        self.assertIn(f"{PLANTILLA_ID}@1", sal["plantillas"])
        self.assertTrue(NODOS_MING.issubset(set(sal["nodos"])))


if __name__ == "__main__":
    unittest.main()