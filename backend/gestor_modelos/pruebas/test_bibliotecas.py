# portabilidad: fixture sintético — casas, discos y modelos inventados en carpetas temporales.
"""Cambiar de almacén empezando de cero no pierde nada: lo que había sigue en su sitio y Brida lo sigue usando.

Cada escenario se monta en una casa temporal y se mira desde un proceso nuevo, como hace la app con cada orden.
"""

import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

from gestor_modelos import almacenamiento_config as ac
from gestor_modelos.pruebas import casos_deteccion as banco

LIB = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
COMMIT = "a" * 40
REPO = "black--FLUX.2-klein"
AJENAS = ("GESTOR_TEST_INTERNO", "GESTOR_PRUEBA", "GESTOR_PRUEBA_RAIZ", "GESTOR_TMP_PRUEBAS", "BRIDA_TMP",
          "BRIDA_DATA_ROOT", "BRIDA_PROJECT_ROOT", "BRIDA_CONFIG_DIR", "HF_HUB_CACHE", "HF_HOME")
PREAMBULO = """
import json, os, sys
from unittest import mock
from gestor_modelos import almacenamiento, almacenamiento_config as ac, bibliotecas, generar, motores, rutas
rutas._asegurar_raices()
CASA = os.path.expanduser("~")
def responder(**datos): print("RESPUESTA " + json.dumps(datos, ensure_ascii=False))
"""


def escribir(ruta: str, contenido: str | bytes | None = None) -> str:
    """Sin contenido, unos pesos enteros de verdad: si un modelo está lo decide lo que hay dentro del archivo."""
    if contenido is None:
        contenido = banco.gguf() if ruta.endswith(".gguf") else banco.safetensors() if ruta.endswith(".safetensors") else "x"
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "wb") as f:
        f.write(contenido.encode() if isinstance(contenido, str) else contenido)
    return ruta


class Casa(unittest.TestCase):
    """Una casa temporal con su configuración; el código de Brida corre en procesos aparte."""

    def setUp(self):
        self.casa = os.path.realpath(tempfile.mkdtemp(prefix="bibliotecas-"))
        self.addCleanup(shutil.rmtree, self.casa, True)
        self.config = os.path.join(self.casa, ".config", "brida")

    def guardar(self, nombre: str, datos: dict) -> None:
        escribir(os.path.join(self.config, nombre), json.dumps(datos))

    def leer(self, nombre: str) -> dict:
        with open(os.path.join(self.config, nombre), encoding="utf-8") as f:
            return json.load(f)

    def en_proceso(self, codigo: str) -> dict:
        env = {k: v for k, v in os.environ.items() if k not in AJENAS}
        env.update(HOME=self.casa, TMPDIR=self.casa, PYTHONPATH=LIB, PYTHONDONTWRITEBYTECODE="1")
        r = subprocess.run([sys.executable, "-c", PREAMBULO + codigo], capture_output=True, text=True, env=env,
                           cwd=LIB, timeout=180)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return json.loads(next(x for x in r.stdout.splitlines() if x.startswith("RESPUESTA "))[len("RESPUESTA "):])

    def empezar_vacio(self, nueva: str) -> None:
        """«Empezar vacío» desde el backend."""
        self.en_proceso(f"""
ac.cambiar_almacenamiento({{"nvme": {nueva!r}}}, home=CASA, carpeta_personal_ruta=CASA, sincronizar_modulo_rutas=False)
responder()
""")

    def poblar(self, biblioteca: str) -> None:
        escribir(f"{biblioteca}/imagen/loras/mia.safetensors")
        escribir(f"{biblioteca}/imagen/checkpoints/modelo.safetensors")
        escribir(f"{biblioteca}/models/Mi-GGUF/w.gguf")
        snap = f"{biblioteca}/huggingface/hub/models--{REPO}/snapshots/{COMMIT}"
        escribir(f"{snap}/model_index.json", '{"_class_name": "Flux2KleinPipeline"}')
        escribir(f"{snap}/transformer/m.safetensors")
        escribir(f"{snap}/vae/m.safetensors")


class EnlacesDelEstudio(Casa):
    """Un modelo descargado se ve en `imagen/` por un enlace: tiene que valer también cuando la biblioteca se mueva."""

    ENLAZAR = """
from gestor_modelos import imagen
from gestor_modelos.pruebas import casos_deteccion as banco
hub = os.path.join(rutas.HF_HUB, "models--org--sdxl")
peso = os.path.join(hub, "snapshots", "abc", "sdxl.safetensors")
os.makedirs(os.path.dirname(peso)); os.makedirs(os.path.join(hub, "blobs"))
open(os.path.join(hub, "blobs", "b1"), "wb").write(banco.pesos("b1", b"peso"))
open(os.path.join(hub, "blobs", "b2"), "wb").write(banco.pesos("b2", b"vae"))
os.symlink("../../blobs/b1", peso)
vae = os.path.join(os.path.dirname(peso), "v.safetensors")
os.symlink("../../blobs/b2", vae)
enlaces = [imagen.enlazar_para_comfyui(peso),
           os.path.join(rutas.IMAGEN, generar._enlazar_cache({"enlazado": False, "ruta_real": vae, "carpeta": "vae",
                                                              "archivo": "v.safetensors"})["id"])]
responder(apuntan=[os.readlink(e) for e in enlaces], leidos=[open(e, "rb").read().rpartition(b"}")[2].decode() for e in enlaces])
"""

    def test_en_la_misma_biblioteca_son_relativos_y_aguantan_la_mudanza(self):
        self.guardar("raices.json", {"nvme": f"{self.casa}/Brida/AI"})
        hecho = self.en_proceso(self.ENLAZAR)
        self.assertEqual(hecho["apuntan"], [
            "../../../huggingface/hub/models--org--sdxl/snapshots/abc/sdxl.safetensors",
            "../../../huggingface/hub/models--org--sdxl/blobs/b2"])
        self.assertEqual(hecho["leidos"], ["peso", "vae"])
        os.makedirs(f"{self.casa}/disco")
        shutil.move(f"{self.casa}/Brida/AI", f"{self.casa}/disco/AI")
        self.guardar("raices.json", {"nvme": f"{self.casa}/disco/AI"})
        self.assertEqual(self.en_proceso("responder(ids=[r['id'] for r in generar.recursos()])")["ids"],
                         ["checkpoints/huggingface/sdxl.safetensors", "vae/huggingface/v.safetensors"])

    def test_por_un_atajo_a_la_biblioteca_tambien_se_leen(self):
        os.makedirs(f"{self.casa}/disco/AI")
        os.symlink(f"{self.casa}/disco/AI", f"{self.casa}/atajo")
        self.guardar("raices.json", {"nvme": f"{self.casa}/atajo"})
        self.assertEqual(self.en_proceso(self.ENLAZAR)["leidos"], ["peso", "vae"])

    def test_hacia_una_cache_de_fuera_son_absolutos(self):
        self.guardar("raices.json", {"nvme": f"{self.casa}/Brida/AI", "hf_hub": f"{self.casa}/cache/hub"})
        for apunta in self.en_proceso(self.ENLAZAR)["apuntan"]:
            self.assertTrue(apunta.startswith(f"{self.casa}/cache/hub/"), apunta)


class LoAnteriorSigueALaVista(Casa):
    INVENTARIO = """
completo = almacenamiento.calcular()
responder(estudio=sorted(r["id"] for r in generar.recursos()),
          modelos=sorted(os.path.basename(e["ruta"]) for e in completo["modelos"] + completo["huggingface"]),
          hub=bibliotecas.hub_de("black/FLUX.2-klein", "a" * 40))
"""

    def _comprobar(self, anterior: str):
        self.poblar(anterior)
        self.guardar("raices.json", {"nvme": anterior})
        antes = self.en_proceso(self.INVENTARIO)
        self.assertEqual(len(antes["estudio"]), 3, antes)
        self.empezar_vacio(f"{self.casa}/disco/AI")
        despues = self.en_proceso(self.INVENTARIO)
        self.assertEqual(despues["estudio"], antes["estudio"])
        self.assertEqual(despues["hub"], f"{anterior}/huggingface/hub")
        self.assertEqual(despues["modelos"], ["Mi-GGUF", f"models--{REPO}"])
        self.assertEqual(despues["modelos"], antes["modelos"])

    def test_desde_el_almacen_del_disco_del_mac(self):
        self._comprobar(f"{self.casa}/Brida/AI")

    def test_desde_una_carpeta_propia(self):
        self._comprobar(f"{self.casa}/Modelos/AI")
        declarado = self.leer("almacenamiento.json")
        self.assertNotIn("troncal", declarado, "sin troncal elegido no se inventa uno")
        self.assertEqual([(a["tipos"], a["bibliotecas"]) for a in declarado["adicionales"]],
                         [([], [{"raiz": f"{self.casa}/Modelos/AI"}])])

    def test_ida_y_vuelta_no_deja_restos(self):
        a, b = f"{self.casa}/Modelos/AI", f"{self.casa}/disco/AI"
        self.poblar(a)
        self.guardar("raices.json", {"nvme": a})
        self.empezar_vacio(b)
        self.poblar(b)
        self.empezar_vacio(a)
        adicionales = self.leer("almacenamiento.json")["adicionales"]
        self.assertEqual([x["bibliotecas"] for x in adicionales], [[{"raiz": b}]])
        os.makedirs(f"{self.casa}/otro")
        self.empezar_vacio(f"{self.casa}/otro/AI")
        self.assertEqual({x["raiz"] for y in self.leer("almacenamiento.json")["adicionales"] for x in y["bibliotecas"]},
                         {a, b})

    def test_una_copia_a_medias_en_la_nueva_no_tapa_los_modelos_buenos(self):
        anterior, nueva = f"{self.casa}/Brida/AI", f"{self.casa}/disco/AI"
        self.poblar(anterior)
        self.guardar("raices.json", {"nvme": anterior})
        # Lo que deja la app al cortarse: todas las carpetas, algún archivo y el diario.
        for raiz, carpetas, _ in os.walk(anterior):
            for carpeta in carpetas:
                os.makedirs(os.path.join(nueva, os.path.relpath(os.path.join(raiz, carpeta), anterior)), exist_ok=True)
        escribir(f"{nueva}/.brida-progreso.json", '{"origen": "/x", "completados": {"a": "b"}}')
        antes = self.en_proceso(self.INVENTARIO)
        self.empezar_vacio(nueva)
        self.assertEqual(self.en_proceso(self.INVENTARIO), antes)
        self.assertEqual(self.en_proceso(f"""
responder(snapshot=bibliotecas.snapshot("black/FLUX.2-klein", {COMMIT!r}), modelo=bibliotecas.modelo("Mi-GGUF"))
"""), {"snapshot": f"{anterior}/huggingface/hub/models--{REPO}/snapshots/{COMMIT}", "modelo": f"{anterior}/models/Mi-GGUF"})
        self.assertEqual(sorted(os.listdir(f"{self.casa}/disco")), [".AI.brida-copia", "AI"])
        with open(f"{self.casa}/disco/.AI.brida-copia/.brida-progreso.json", encoding="utf-8") as f:
            self.assertEqual(json.load(f), {"origen": "/x", "completados": {"a": "b"}, "estuvoEnSuSitio": True},
                             "la app sabrá que ahí puede haber descargas de la persona")

    def test_si_no_se_puede_anotar_que_estuvo_a_la_vista_no_se_aparta(self):
        nueva = f"{self.casa}/disco/AI"
        escribir(f"{nueva}/.brida-progreso.json", '{"completados": {}}')
        escribir(f"{nueva}/models/mio/w.gguf", "descargado")
        r = self.en_proceso(f"""
with mock.patch.object(ac.Path, "read_text", side_effect=PermissionError("sin permiso")):
    try:
        ac._apartar_copia_a_medias({nueva!r})
        responder(aviso=None)
    except PermissionError as error:
        responder(aviso=str(error))
""")
        self.assertEqual(r["aviso"], "sin permiso")
        self.assertTrue(os.path.isfile(f"{nueva}/models/mio/w.gguf"))

    def test_una_biblioteca_sin_modelos_no_se_declara(self):
        os.makedirs(f"{self.casa}/Modelos/AI/huggingface/hub")
        self.guardar("raices.json", {"nvme": f"{self.casa}/Modelos/AI"})
        self.empezar_vacio(f"{self.casa}/disco/AI")
        self.assertFalse(os.path.exists(os.path.join(self.config, "almacenamiento.json")))

    def test_si_falla_a_medias_todo_queda_como_estaba(self):
        anterior = f"{self.casa}/Modelos/AI"
        self.poblar(anterior)
        self.guardar("raices.json", {"nvme": anterior})
        self.en_proceso(f"""
original = ac._escribir_atomico_0600
def falla(destino, contenido):
    if destino.name == "rutas.env": raise OSError("disco lleno")
    original(destino, contenido)
with mock.patch.object(ac, "_escribir_atomico_0600", falla):
    try: ac.cambiar_almacenamiento({{"nvme": CASA + "/disco/AI"}}, home=CASA, carpeta_personal_ruta=CASA,
                                   sincronizar_modulo_rutas=False)
    except OSError: responder()
""")
        self.assertEqual(self.leer("raices.json"), {"nvme": anterior})
        self.assertFalse(os.path.exists(os.path.join(self.config, "almacenamiento.json")))


class CadaLectorUsaLaMismaLista(Casa):
    """Voz, autopiloto, motores, catálogo y vigilante encuentran lo de la biblioteca anterior."""

    def setUp(self):
        super().setUp()
        self.anterior, self.nueva = f"{self.casa}/Modelos/AI", f"{self.casa}/disco/AI"
        self.poblar(self.anterior)
        self.guardar("raices.json", {"nvme": self.anterior})
        self.empezar_vacio(self.nueva)
        os.makedirs(f"{self.nueva}/huggingface/hub", exist_ok=True)

    def test_una_descarga_a_medias_en_la_nueva_no_tapa_la_buena(self):
        escribir(f"{self.nueva}/huggingface/hub/models--{REPO}/blobs/x.incomplete")
        r = self.en_proceso("""
snap = bibliotecas.snapshot("black/FLUX.2-klein", "a" * 40)
responder(snap=snap, contiene=bibliotecas.hub_que_contiene(snap), destino=rutas.HF_HUB)
""")
        self.assertTrue(r["snap"].startswith(self.anterior), r)
        self.assertEqual(r["contiene"], f"{self.anterior}/huggingface/hub")
        self.assertEqual(r["destino"], f"{self.nueva}/huggingface/hub", "lo nuevo se descarga en la vigente")

    def test_cache_unica_enlaza_los_repositorios_de_todas(self):
        escribir(f"{self.nueva}/huggingface/hub/models--org--nuevo/refs/main")
        escribir(f"{self.nueva}/huggingface/hub/models--{REPO}/blobs/x.incomplete")
        r = self.en_proceso("""
destino = CASA + "/unica"
bibliotecas.cache_unica(destino)
sin_revision = {n: os.readlink(os.path.join(destino, n)) for n in sorted(os.listdir(destino))}
bibliotecas.cache_unica(destino, [("black/FLUX.2-klein", "a" * 40)])
responder(sin=sin_revision, con={n: os.readlink(os.path.join(destino, n)) for n in sorted(os.listdir(destino))})
""")
        en_la_nueva = f"{self.nueva}/huggingface/hub/models--{REPO}"
        self.assertEqual(r["sin"], {f"models--{REPO}": en_la_nueva,
                                    "models--org--nuevo": f"{self.nueva}/huggingface/hub/models--org--nuevo"})
        self.assertEqual(r["con"][f"models--{REPO}"], f"{self.anterior}/huggingface/hub/models--{REPO}",
                         "con la revisión pedida, el enlace pasa a la caché que la tiene")

    def test_con_una_sola_biblioteca_la_cache_es_la_de_siempre(self):
        self.guardar("almacenamiento.json", {"version": 1, "adicionales": []})
        r = self.en_proceso("""
responder(cache=bibliotecas.cache_unica(CASA + "/unica"), creada=os.path.exists(CASA + "/unica"))
""")
        self.assertEqual(r, {"cache": f"{self.nueva}/huggingface/hub", "creada": False})

    def test_voz_autopiloto_y_comfyui(self):
        r = self.en_proceso("""
from gestor_modelos import autopiloto, voz_servicio
from gestor_modelos.pruebas import _parches_motores as parches_motores
os.makedirs(CASA + "/base")
opciones = generar._otras_carpetas_comfyui(CASA + "/base")
pesos = {"repo": "black/FLUX.2-klein", "commit": "a" * 40, "archivos": [{"ruta": "vae/m.safetensors"}]}
grafo = {"elementos": [], "bloqueos": [], "dependencias": []}
with parches_motores.parchear(motores, "componentes", lambda m: [pesos]), \\
        parches_motores.parchear(motores, "registro", lambda: {"m": {"pesos": [pesos], "gestion": "registro"}}):
    autopiloto._grafo_motor("m", grafo, b9=lambda ident: {"estado": "error"})
componente = next(e for e in grafo["elementos"] if e["tipo"] == "componente")
responder(voz=voz_servicio._snapshot("hf:black/FLUX.2-klein@" + "a" * 40),
          comfyui=json.load(open(opciones[1])) if opciones else None, reutilizado=componente["reutilizado"])
""")
        self.assertTrue(r["voz"].startswith(self.anterior), r)
        self.assertTrue(r["reutilizado"], "el autopiloto no vuelve a descargar lo que ya está")
        self.assertEqual(r["comfyui"]["biblioteca_0"]["base_path"], f"{self.anterior}/imagen")
        self.assertEqual(r["comfyui"]["biblioteca_0"]["loras"], "loras")

    def test_lotes_y_modelos_sin_motor_propio(self):
        r = self.en_proceso("""
from gestor_modelos import modelo_ejecutable, pesos_presentes
snap = bibliotecas.snapshot("black/FLUX.2-klein", "a" * 40)
bloque = {"repo": "black/FLUX.2-klein", "commit": "a" * 40,
          "archivos": [{"ruta": "vae/m.safetensors", "bytes": os.path.getsize(snap + "/vae/m.safetensors")}]}
responder(entero=pesos_presentes.del_bloque(bloque), instantanea=modelo_ejecutable.instantanea("black/FLUX.2-klein")[0])
""")
        self.assertTrue(r["entero"], "un lote no vuelve a pedir lo que ya está")
        self.assertTrue(r["instantanea"].startswith(self.anterior), r)

    def test_los_modelos_sin_motor_propio_siguen_con_la_nueva_vacia_o_a_medias(self):
        ver = """
from gestor_modelos import modelo_ejecutable
lista = modelo_ejecutable.listar()
responder(error=lista["error"], repos=[m["repo"] for m in lista["modelos"]],
          instantanea=modelo_ejecutable.instantanea("black/FLUX.2-klein")[0])
"""
        shutil.rmtree(f"{self.nueva}/huggingface", ignore_errors=True)
        for a_medias in (False, True):
            with self.subTest(a_medias=a_medias):
                if a_medias:
                    escribir(f"{self.nueva}/huggingface/hub/models--{REPO}/blobs/x.incomplete")
                r = self.en_proceso(ver)
                self.assertIsNone(r["error"])
                self.assertEqual(r["repos"], ["black/FLUX.2-klein"])
                self.assertTrue(r["instantanea"].startswith(self.anterior), r)

    def test_comfyui_no_carga_codigo_de_una_biblioteca_anterior(self):
        escribir(f"{self.anterior}/imagen/custom_nodes/gestor_guardia/__init__.py", "raise SystemExit")
        escribir(f"{self.anterior}/imagen/is_default/x.safetensors")
        r = self.en_proceso("""
os.makedirs(CASA + "/base")
responder(comfyui=json.load(open(generar._otras_carpetas_comfyui(CASA + "/base")[1])))
""")
        self.assertIn("loras", r["comfyui"]["biblioteca_0"])
        self.assertFalse({"custom_nodes", "is_default"} & set(r["comfyui"]["biblioteca_0"]), r)

    def test_catalogo_del_chat_y_vigilante(self):
        chat = '{"model_type": "qwen3", "architectures": ["Qwen3ForCausalLM"], "num_hidden_layers": 2}'
        vision = '{"architectures": ["Qwen3_5ForConditionalGeneration"], "text_config": {"num_hidden_layers": 2}}'
        # Piezas sueltas de un asistente de voz: dice que genera, pero no trae un modelo de lenguaje que Brida pueda cargar.
        piezas = '{"architectures": ["OmniForConditionalGeneration"], "talker_config": {"text_config": {"num_hidden_layers": 2}}}'
        for nombre, config in (("chat", chat), ("vision", vision), ("piezas", piezas)):
            repo = f"{self.anterior}/huggingface/hub/models--org--{nombre}"
            escribir(f"{repo}/refs/main", COMMIT)
            escribir(f"{repo}/snapshots/{COMMIT}/config.json", config)
            escribir(f"{repo}/snapshots/{COMMIT}/model.safetensors")
        r = self.en_proceso(f"""
from importlib import machinery, util as importar
def cargar(nombre, ruta):
    cargador = machinery.SourceFileLoader(nombre, ruta)
    modulo = importar.module_from_spec(importar.spec_from_loader(nombre, cargador))
    cargador.exec_module(modulo)
    return modulo
catalogo = cargar("mcode_catalogo", {os.path.join(LIB, "bin", "mcode-catalogo")!r})
vigilante = cargar("modelos_vigilante", {os.path.join(LIB, "bin", "modelos-vigilante")!r})
responder(models=dict(catalogo.entradas_de_models()), hf=[m["repo"] for m in vigilante.detectar_hf({{}})])
""")
        self.assertEqual(r["models"], {"Mi-GGUF": f"{self.anterior}/models/Mi-GGUF"})
        self.assertEqual(sorted(r["hf"]), ["org/chat", "org/vision"])


@unittest.skipUnless(os.path.exists("/usr/bin/hdiutil"), "solo en macOS")
class ConDosDiscosExternos(Casa):
    """Dos volúmenes APFS de verdad: la identidad se lee del sistema, no se simula."""

    MOTOR = """
responder(runtimes=rutas.RUNTIMES, confianza=ac.identidad_raiz(rutas.RUNTIMES)["confianza"],
          instalable=motores.destino_instalable(rutas.RUNTIMES),
          disponible=motores.destino_runtime_disponible("mlx-vlm"), binario=motores.binario("mlx-vlm"))
"""

    def _montar(self, nombre: str) -> tuple[str, str]:
        punto, imagen = f"{self.casa}/{nombre}", f"{self.casa}/{nombre}.dmg"
        os.mkdir(punto)
        subprocess.run(["/usr/bin/hdiutil", "create", "-quiet", "-size", "20m", "-fs", "APFS", "-volname", nombre,
                        imagen], check=True, timeout=120)
        subprocess.run(["/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", punto, imagen], check=True,
                       timeout=120)
        self.addCleanup(self._desmontar, punto)
        ficha = plistlib.loads(subprocess.run(["/usr/sbin/diskutil", "info", "-plist", punto], check=True,
                                              capture_output=True, timeout=60).stdout)
        return punto, ficha["VolumeUUID"]

    def _desmontar(self, punto: str) -> None:
        if os.path.ismount(punto):
            subprocess.run(["/usr/bin/hdiutil", "detach", "-quiet", "-force", punto], timeout=60)

    def setUp(self):
        super().setUp()
        self.a, uuid = self._montar("Viejo")
        self.b, _ = self._montar("Nuevo")
        self.python = escribir(f"{self.a}/AI/runtimes/mlx-vlm/v1/.venv/bin/python", "#!/bin/sh\n")
        os.chmod(self.python, 0o755)
        os.symlink("v1", f"{self.a}/AI/runtimes/mlx-vlm/actual")
        self.guardar("raices.json", {"nvme": f"{self.a}/AI"})
        self.guardar("almacenamiento.json",
                     {"version": 1, "troncal": {"uuid": uuid, "nombre": "Viejo", "ruta": self.a}})

    def test_los_motores_que_se_quedan_se_siguen_pudiendo_usar(self):
        antes = self.en_proceso(self.MOTOR)
        self.assertTrue(antes["disponible"] and antes["binario"], antes)
        self.empezar_vacio(f"{self.b}/AI")
        self.assertEqual(self.en_proceso(self.MOTOR), antes)
        guardado = self.leer("almacenamiento.json")
        self.assertEqual(guardado["troncal"]["ruta"], self.b)
        self.assertEqual([(x["volumen"]["ruta"], x["tipos"]) for x in guardado["adicionales"]], [(self.a, [])])

    def test_con_el_disco_anterior_fuera_no_se_usa_y_al_volver_si(self):
        self.poblar(f"{self.a}/AI")
        self.empezar_vacio(f"{self.b}/AI")
        lector = "responder(raices=[b.raiz for b in bibliotecas.todas()], estudio=len(generar.recursos()))"
        self.assertEqual(self.en_proceso(lector), {"raices": [f"{self.b}/AI", f"{self.a}/AI"], "estudio": 3})
        self._desmontar(self.a)
        self.assertEqual(self.en_proceso(lector), {"raices": [f"{self.b}/AI"], "estudio": 0})
        fuera = self.en_proceso(self.MOTOR)
        self.assertFalse(fuera["instalable"] or fuera["disponible"] or fuera["binario"], fuera)
        subprocess.run(["/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", self.a, f"{self.a}.dmg"],
                       check=True, timeout=120)
        self.assertEqual(self.en_proceso(lector)["estudio"], 3)


class ElDiscoDelMacNoCubreOtros(Casa):
    def test_no_se_instala_en_un_disco_ausente(self):
        self.guardar("raices.json", {"nvme": f"{self.casa}/Brida/AI", "runtimes": "/Volumes/DiscoAusente/AI/runtimes"})
        os.makedirs(f"{self.casa}/Brida/AI")
        self.guardar("almacenamiento.json",
                     {"version": 1, "troncal": {"uuid": "x", "nombre": "Macintosh HD", "ruta": "/"}})
        r = self.en_proceso("""
responder(runtimes=rutas.RUNTIMES, instalable=motores.destino_instalable(rutas.RUNTIMES),
          confianza=ac.identidad_raiz(rutas.RUNTIMES)["confianza"], casa=ac.identidad_raiz(CASA)["confianza"])
""")
        self.assertEqual(r, {"runtimes": "/Volumes/DiscoAusente/AI/runtimes", "instalable": False,
                             "confianza": ac.DESCONECTADO, "casa": ac.LOCAL})


if __name__ == "__main__":
    unittest.main()
