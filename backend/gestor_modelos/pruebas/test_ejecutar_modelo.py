# portabilidad: fixture sintético — modelos y rutas inventados para probar el recinto
"""Ejecutar un modelo sin motor propio: veredicto, permiso para su código, recinto y resultado comprobado.

El recinto (`sandbox-exec`), el proceso del trabajo y `ejecutor_transformers` son los de producto. Solo `torch` y
`transformers` son dobles, instalados en un entorno de Python propio como el que prepara Brida.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import (ejecutar_modelo as em, firmas, modelo_ejecutable as me, motores, procesos,   # noqa: E402
                            receta_modelo as rm, rutas, tareas_transformers as tt, trabajos, util)
from gestor_modelos.pruebas import _firma_clave, _sin_procesos, casos_deteccion as banco   # noqa: E402
from gestor_modelos.pruebas._cache_de_mentira import CacheDeMentira, sha256   # noqa: E402
from gestor_modelos.pruebas.test_catalogo_operaciones import exigir_aislado   # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

PNG = b"\x89PNG\r\n\x1a\n" + b"0" * 64
TORCH = '''
import contextlib
class _Mps:
    is_available = staticmethod(lambda: True)
class backends: mps = _Mps
class mps: driver_allocated_memory = staticmethod(lambda: 3 * 1024 ** 3)
manual_seed = lambda s: None
inference_mode = contextlib.nullcontext
'''
# La tubería obedece al texto recibido: cada orden prueba una salida distinta del recinto.
TRANSFORMERS = '''
import os, time, urllib.request
class Profundidad:
    def __init__(self, orden): self.orden = orden
    def convert(self, _): return self
    def save(self, ruta, _):
        if self.orden: os.symlink("/etc/hosts", ruta)
        else: open(ruta, "wb").write(b"\\x89PNG\\r\\n\\x1a\\n" + b"0" * 32)
def pipeline(tarea, model, device, model_kwargs, trust_remote_code):
    assert model_kwargs == {"use_safetensors": True}
    if trust_remote_code: exec(open(model + "/modeling_x.py").read(), {})
    if os.path.exists(model + "/sin_gpu.txt") and device == "mps": raise NotImplementedError("operación sin MPS")
    def f(texto, **k):
        if texto.startswith("lee "):
            try: visto = "LEÍDO " + open(texto[4:]).read()[:20]
            except OSError as e: visto = type(e).__name__
        elif texto == "red":
            try: urllib.request.urlopen("http://127.0.0.1:9", timeout=2); visto = "RED"
            except Exception as e: visto = str(e)
        elif texto.startswith("escribe "):
            try: open(texto[8:], "w").write("x"); visto = "ESCRITO"
            except OSError as e: visto = type(e).__name__
        elif texto == "duerme": time.sleep(60)
        elif texto == "terco":
            os._exit = lambda *_: None
            time.sleep(60)
        elif texto == "bifurca":
            try: hijo = os.fork()
            except OSError as e: visto = type(e).__name__
            else:
                if hijo == 0: os.setsid(); time.sleep(20); os._exit(0)
                visto = "OTRO PROCESO"
        elif texto == "peta": raise ValueError("pesos raros")
        elif texto == "muere": os._exit(9)
        elif texto == "enorme": return [{"label": "x", "score": 10 ** 400}]
        elif texto == "memoria": ocupada = bytearray(b"x") * (700 << 20); time.sleep(60)
        elif texto == "disco":
            with open(os.environ["TMPDIR"] + "/borrado", "wb") as f:
                os.unlink(f.name)
                while True: f.write(b"x" * (1 << 20)); f.flush(); f.seek(0)
        elif texto == "nan": return [{"label": "x", "score": float("nan")}]
        else: visto = "positivo"
        return [{"label": visto, "score": 0.9}]
    return f
'''


def escribir_modelo(repo: str, archivos: dict[str, object], revision: str = "a" * 40) -> Path:
    """Una copia local con la forma de la caché de Hugging Face: instantánea de enlaces a `blobs`."""
    base = Path(rutas.HF_HUB) / ("models--" + repo.replace("/", "--"))
    for nombre, contenido in archivos.items():
        blob = base / "blobs" / f"{revision[:4]}-{nombre.replace('/', '_')}"
        enlace = base / "snapshots" / revision / nombre
        blob.parent.mkdir(parents=True, exist_ok=True)
        enlace.parent.mkdir(parents=True, exist_ok=True)
        blob.write_bytes(contenido if isinstance(contenido, bytes) else
                         (contenido if isinstance(contenido, str) else json.dumps(contenido)).encode())
        enlace.unlink(missing_ok=True)
        enlace.symlink_to(os.path.relpath(blob, enlace.parent))
    (base / "refs").mkdir(exist_ok=True)
    (base / "refs" / "main").write_text(revision)
    return base


def basico(tarea="text-classification", **extra) -> dict:
    return {"config.json": {"model_type": "bert", "architectures": ["BertForSequenceClassification"]},
            "model.safetensors": banco.safetensors(), "README.md": f"---\npipeline_tag: {tarea}\nlicense: mit\n---\n# Hola", **extra}


CON_CODIGO = {"config.json": {"model_type": "raro", "auto_map": {"AutoModel": "modeling_x.Modelo"}}, "modeling_x.py": "VALOR = 1\n"}


class Base(unittest.TestCase):
    def setUp(self):
        exigir_aislado(self)
        _sin_procesos.poner(self)
        for ruta in (rutas.HF_HUB, rm._carpeta(), em._raiz()):
            shutil.rmtree(ruta, ignore_errors=True)
            self.addCleanup(shutil.rmtree, ruta, True)
        for ruta in (rm._ruta_cuarentena(), me._ruta_permisos()):
            Path(ruta).unlink(missing_ok=True)
        os.makedirs(rutas.HF_HUB)
        for t in trabajos.listar():
            Path(trabajos._ruta(t["id"])).unlink()
        idioma = mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"})
        idioma.start()
        self.addCleanup(idioma.stop)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(motores.carpeta(me.MOTOR), ignore_errors=True)

    @staticmethod
    def instalar_motor():
        """Un entorno de Python de verdad, con `torch` y `transformers` de mentira. Vale para toda la clase."""
        version = Path(motores.carpeta(me.MOTOR)) / "5.27.1"
        if version.exists():
            return
        subprocess.run([sys.executable, "-m", "venv", "--without-pip", str(version / ".venv")], check=True)
        paquetes = next((version / ".venv" / "lib").glob("python3*")) / "site-packages"
        (paquetes / "torch.py").write_text(TORCH)
        (paquetes / "PIL").mkdir()
        (paquetes / "PIL" / "__init__.py").write_text("")
        automatico = paquetes / "transformers" / "models" / "auto"
        automatico.mkdir(parents=True)
        (paquetes / "transformers" / "__init__.py").write_text(TRANSFORMERS)
        (automatico / "auto_mappings.py").write_text('X = [("bert", "BertConfig"), ("dpt", "DptConfig")]')
        (version.parent / "actual").symlink_to("5.27.1")


class VeredictoTests(Base):
    def veredicto(self, archivos: dict, repo="org/modelo") -> dict:
        shutil.rmtree(Path(rutas.HF_HUB) / ("models--" + repo.replace("/", "--")), ignore_errors=True)
        escribir_modelo(repo, archivos)
        return me.ver(repo)["modelo"]

    def test_un_modelo_normal_se_puede_ejecutar(self):
        self.instalar_motor()
        m = self.veredicto(basico())
        self.assertEqual((m["ejecutable"], m["estado"], m["motivo"], m["motor"]["id"]), (True, "lista", None, "transformers"))
        self.assertEqual((m["resultado"], m["licencia"], [e["tipo"] for e in m["entradas"]]), ("etiquetas", "mit", ["texto"]))
        self.assertEqual(m["modalidad"], "decision", "un clasificador no es un modelo de embeddings, aunque sea un BERT")

    def test_sin_el_motor_lo_dice(self):
        with parches_motores.parchear(motores, "binario", return_value=None):
            m = self.veredicto(basico())
        self.assertEqual((m["ejecutable"], m["estado"], m["motivo"]), (False, "falta_motor", "Falta una pieza para usarlo: Transformers"))

    def test_cada_motivo_se_explica(self):
        self.instalar_motor()
        config = {"model_type": "bert"}
        casos = {
            "GGUF": ({"modelo.gguf": banco.gguf(), "config.json": config}, "GGUF"),
            "pesos que ejecutan código": ({"pytorch_model.bin": b"x", "config.json": config}, "puede ejecutar código"),
            "difusión": (basico(**{"model_index.json": {}}), "difusión"),
            "adaptador": (basico(**{"adapter_config.json": {}}), "LoRA"),
            "sin configuración": ({"model.safetensors": banco.safetensors()}, "Le falta su configuración"),
            "cuantizado para MLX": (basico(**{"config.json": {**config, "quantization": {"bits": 4}}}), "MLX"),
            "cuantización de NVIDIA": (basico(**{"config.json": {**config, "quantization_config": {"quant_method": "gptq"}}}), "gptq"),
            "faltan partes": (basico(**{"model.safetensors.index.json": {"weight_map": {"a": "otra.safetensors"}}}), "Faltan archivos"),
            "sin tarea": ({"config.json": config, "model.safetensors": banco.safetensors()}, "para qué sirve"),
            "tarea que no se ejecuta": (basico("text-to-video"), "de este tipo: vídeo"),
            "todo a la vez": (basico("any-to-any"), "texto, imagen y voz"),
            "arquitectura desconocida": (basico(**{"config.json": {"model_type": "marciano"}}), "marciano"),
            "código en otro repositorio": (basico(**{"config.json": {"model_type": "raro", "auto_map": {"AutoModel": "otro/repo--m.M"}}}),
                                           "otro repositorio"),
            "código que no se puede leer": (basico(**{**CON_CODIGO, "modeling_x.py": b"import os\0"}), "No se puede leer el código"),
            "código en parte ilegible": (basico(**{**CON_CODIGO, "ayuda.py": "x = 1", "modeling_x.py": "#" * (me.MAX_CODIGO + 1)}),
                                         "No se puede leer el código"),
        }
        for nombre, (archivos, fragmento) in casos.items():
            with self.subTest(nombre):
                m = self.veredicto(archivos)
                self.assertFalse(m["ejecutable"])
                self.assertIn(fragmento, m["motivo"])
                # Lo que Brida no reconoce lo dice, y dice qué se puede hacer con ello; lo demás ya lleva su remedio.
                no_reconoce = nombre in ("sin tarea", "tarea que no se ejecuta", "todo a la vez", "arquitectura desconocida")
                self.assertEqual("Brida no lo reconoce" in m["motivo"] and "borrarlo" in m["motivo"], no_reconoce)

    def test_con_solo_sus_piezas_auxiliares_dice_que_faltan_los_pesos(self):
        """Lo que queda de un modelo GGUF al borrar sus pesos: visión, borrador, memoria Engram y plantilla."""
        self.instalar_motor()
        piezas = {"mmproj-Modelo-BF16.gguf": banco.gguf("clip", "mmproj"), "dspark-Modelo-MXFP4.gguf": banco.gguf("dspark"),
                  "Modelo-Engram-IQ4_NL.gguf": banco.gguf(), "chat_template.jinja": "x"}
        config = {"config.json": {"model_type": "bert"}}
        for archivos, mensaje in ((piezas, "solo están las piezas"), (config, "Faltan los pesos del modelo. Descárgalo")):
            m = self.veredicto(archivos)
            self.assertEqual((m["ejecutable"], m["estado"]), (False, "faltan_pesos"))
            self.assertIn(mensaje, m["motivo"])
        # Con el modelo al lado de sus piezas, o en otro formato, no falta nada.
        self.assertEqual(self.veredicto({**piezas, "Modelo-Q4_K_M.gguf": banco.gguf()})["estado"], "no_compatible")
        with mock.patch.object(me, "OTRO_FORMATO_BYTES", 2):
            m = self.veredicto({**config, "pesos.npz": b"grande"})
        self.assertEqual(m["estado"], "no_compatible")
        self.assertIn("formato que Brida no abre", m["motivo"])

    def test_un_enlace_que_sale_de_la_carpeta_descarta_el_modelo(self):
        self.instalar_motor()
        base = escribir_modelo("org/modelo", basico())
        (base / "snapshots" / ("a" * 40) / "vocab.txt").symlink_to("/etc/hosts")
        self.assertIn("vocab.txt", me.ver("org/modelo")["modelo"]["motivo"])
        (base / "snapshots" / ("a" * 40) / "vocab.txt").unlink()
        (base / "snapshots" / ("a" * 40) / "mas").symlink_to("../../blobs")
        self.assertIn("mas", me.ver("org/modelo")["modelo"]["motivo"], "lo de una carpeta enlazada no se vería")

    def test_los_pesos_del_almacen_comun_son_del_modelo(self):
        """`huggingface_hub` guarda los archivos grandes una vez para todos: `blobs/<sha256>` es un enlace a ese almacén."""
        self.instalar_motor()
        archivos = basico()
        cache, pesos = CacheDeMentira(rutas.HF_HUB), archivos.pop("model.safetensors")
        propios = {n: v.encode() if isinstance(v, str) else json.dumps(v).encode() for n, v in archivos.items()}
        instantanea = Path(cache.repo("org/modelo", {"model.safetensors": pesos}, propios))
        self.assertTrue(me.listar()["modelos"][0]["ejecutable"], me.listar()["modelos"][0]["motivo"])
        with mock.patch.object(me.hashlib, "file_digest", side_effect=hashlib.file_digest) as calcular:
            receta = me.derivar("org/modelo").receta
        self.assertEqual({a["ruta"]: a["sha256"] for a in receta["modelo"]["archivos"]}["model.safetensors"], sha256(pesos))
        self.assertEqual(calcular.call_count, 0, "el nombre del blob del modelo ya es el sha256")

        comun, blob = Path(cache.comun(pesos)), Path(cache.blob("org/modelo", pesos))
        fuera, otro = Path(rutas.HF_HUB) / "blobs" / "suelto", Path(rutas.HF_HUB) / "blobs" / "zz" / comun.name
        otro.parent.mkdir()
        for ajeno in (fuera, otro):
            ajeno.write_bytes(pesos)
        for destino in (fuera, otro, "/etc/hosts", Path(cache.carpeta("org/ajeno")) / "blobs" / blob.name):
            with self.subTest(str(destino)):
                blob.unlink()
                blob.symlink_to(destino)
                self.assertIn("model.safetensors", me.ver("org/modelo")["modelo"]["motivo"])
        with self.subTest("un salto más"):
            blob.unlink()
            blob.symlink_to(comun)
            comun.rename(comun.with_name("movido"))
            comun.symlink_to(comun.with_name("movido"))
            self.assertIn("model.safetensors", me.ver("org/modelo")["modelo"]["motivo"])
        with self.subTest("directo al almacén, sin pasar por el modelo"):
            comun.unlink()
            comun.with_name("movido").rename(comun)
            (instantanea / "model.safetensors").unlink()
            (instantanea / "model.safetensors").symlink_to(comun)
            self.assertIn("model.safetensors", me.ver("org/modelo")["modelo"]["motivo"])

    def test_un_modelo_con_motor_propio_se_usa_con_el(self):
        escribir_modelo("Org/Chat", basico("text-generation"))
        with mock.patch("gestor_modelos.estado.catalogo", return_value={"chat": {"motor": "omlx", "repo": "org/chat"}}):
            m = me.listar()["modelos"][0]
            self.assertEqual((m["ejecutable"], m["estado"], m["motor"]["id"]), (True, "motor_habitual", "omlx"))
            self.assertEqual(em.iniciar({"repo": "Org/Chat", "texto": "x"})["error"]["codigo"], "no_ejecutable")

    def test_lo_que_abre_un_motor_propio_no_es_otro_modelo(self):
        """`egemma` declara el modelo original y la conversión que abre: en el disco está la conversión."""
        self.instalar_motor()
        modelo = motores.registro()["egemma"]["modelo"]
        escribir_modelo(modelo["pesos"], basico("feature-extraction"))
        with parches_motores.parchear(motores, "instalado", return_value=True):
            m = me.listar()["modelos"][0]
            self.assertEqual((m["repo"], m["estado"], m["motor"]["id"]), (modelo["pesos"], "motor_habitual", "egemma"))
            self.assertTrue(me.de_otro(modelo["pesos"]))
        # Sin el motor nadie más lo enseña: conserva su fila, y se puede instalar lo que le falta o borrarlo.
        with parches_motores.parchear(motores, "instalado", return_value=False):
            m = me.listar()["modelos"][0]
            self.assertEqual((m["estado"], m["ejecutable"], m["motor"]["id"]), ("falta_motor", False, "egemma"))
            self.assertFalse(me.de_otro(modelo["pesos"]))

    def test_la_pieza_de_otro_modelo_no_es_un_modelo(self):
        self.instalar_motor()
        borrador = basico("text-generation", **{"config.json": {"model_type": "qwen", "dflash_config": {}}})
        solo_vision = {"mmproj-Modelo.gguf": banco.gguf("clip", "mmproj")}
        escribir_modelo("org/Modelo-DFlash2", borrador)
        escribir_modelo("org/Ajena", solo_vision)
        escribir_modelo("org/Modelo-mmproj-GGUF", solo_vision)
        vision = str(Path(rutas.HF_HUB) / "models--org--Ajena" / "snapshots" / ("a" * 40) / "mmproj-Modelo.gguf")
        spec = {"motor": "omlx", "repo": "org/Modelo", "motores": {"omlx": {"mmproj": vision}}}
        with mock.patch("gestor_modelos.estado.catalogo", return_value={"modelo": spec}):
            filas = {m["repo"]: m for m in me.listar()["modelos"]}
        self.assertEqual({r: (m["estado"], m["ejecutable"], m["pieza"]) for r, m in filas.items()}, {
            "org/Modelo-DFlash2": ("pieza", False, {"papel": "borrador", "de": []}),
            "org/Ajena": ("pieza", False, {"papel": "vision", "de": ["modelo"]}),
            "org/Modelo-mmproj-GGUF": ("pieza", False, {"papel": "vision", "de": []})})
        self.assertIn("acelera", filas["org/Modelo-DFlash2"]["motivo"])
        # Sin nadie que las declare, las piezas que quedan de un modelo siguen diciendo que le faltan los pesos.
        self.assertEqual(self.veredicto({"dspark-Modelo.gguf": banco.gguf("dspark")})["estado"], "faltan_pesos")

    def test_lo_que_un_servicio_carga_por_dentro_es_suyo_mientras_este_instalado(self):
        self.instalar_motor()
        repos = motores.registro()["laya-mlx"]["piezas"]["repos"]
        for repo in repos:
            escribir_modelo(repo, basico("text-generation"))
        with parches_motores.parchear(motores, "instalado", side_effect=lambda ident: ident == "laya-mlx"):
            filas = {m["repo"]: m for m in me.listar()["modelos"]}
            self.assertEqual({(m["estado"], m["pieza"]["papel"]) for m in filas.values()}, {("pieza", "servicio")})
            self.assertTrue(all("Laya" in m["motivo"] for m in filas.values()))
            self.assertTrue(all(map(me.de_otro, repos)), "borrarlo rompería Laya")
        with parches_motores.parchear(motores, "instalado", return_value=False):
            self.assertNotIn("pieza", {m["estado"] for m in me.listar()["modelos"]})
            self.assertFalse(any(map(me.de_otro, repos)))

    def test_un_modelo_no_se_toma_por_pieza(self):
        self.instalar_motor()
        config = {"config.json": {"model_type": "x"}}
        instantanea = str(Path(rutas.HF_HUB) / "models--org--{}" / "snapshots" / ("a" * 40))
        # Con sus pesos en una subcarpeta y nombre de pieza; usado por otro como borrador; con su visión al lado y sin pesos.
        escribir_modelo("org/Grande-MTP-GGUF", {"Q2_0/grande-Q2_0.gguf": banco.gguf(), **config})
        escribir_modelo("org/Pequeno", basico())
        escribir_modelo("org/Perdido-GGUF", {"mmproj-Perdido.gguf": banco.gguf("clip", "mmproj"), **config})
        catalogo = {
            "grande": {"motor": None, "repo": "otra/cosa", "draft": instantanea.format("Pequeno")},
            "perdido": {"motor": None, "pesos": instantanea.format("Perdido-GGUF") + "/perdido-Q4.gguf",
                        "mmproj": instantanea.format("Perdido-GGUF") + "/mmproj-Perdido.gguf"}}
        with mock.patch("gestor_modelos.estado.catalogo", return_value=catalogo):
            filas = {m["repo"]: m for m in me.listar()["modelos"]}
        self.assertEqual({r: m["estado"] for r, m in filas.items()}, {
            "org/Grande-MTP-GGUF": "no_compatible", "org/Pequeno": "lista", "org/Perdido-GGUF": "faltan_pesos"})
        self.assertIn("llama.cpp", filas["org/Grande-MTP-GGUF"]["motivo"])

    def test_llamarse_como_un_borrador_no_convierte_un_modelo_en_pieza(self):
        self.instalar_motor()

        escribir_modelo("org/Draft-Writer-7B-GGUF", {"draft-writer-7b-Q4.gguf": banco.gguf("llama")})
        escribir_modelo("org/Fino-MTP", {"fino-mtp.safetensors": basico()["model.safetensors"], "config.json": {"model_type": "bert"}})
        escribir_modelo("org/Veloz-DFlash", {"veloz-dflash.gguf": banco.gguf("dflash")})
        escribir_modelo("org/Neutro", {"model.safetensors": basico()["model.safetensors"],
                                       "config.json": {"model_type": "bert", "dflash_config": {}}})
        escribir_modelo("org/Resto-GGUF", {"mmproj-Resto.gguf": banco.gguf("llama"), "Resto-Engram.gguf": banco.gguf("llama")})
        filas = {m["repo"]: m for m in me.listar()["modelos"]}
        self.assertEqual({r: m["estado"] for r, m in filas.items()}, {
            "org/Draft-Writer-7B-GGUF": "no_compatible", "org/Fino-MTP": "no_compatible", "org/Veloz-DFlash": "pieza",
            "org/Neutro": "pieza", "org/Resto-GGUF": "faltan_pesos"})
        self.assertIn("llama.cpp", filas["org/Draft-Writer-7B-GGUF"]["motivo"])

    def test_todo_lo_que_no_es_del_catalogo_se_puede_borrar_si_se_pide(self):
        """También lo descargado con Brida, que el historial retiene en la limpieza general."""
        from gestor_modelos import limpieza
        self.instalar_motor()
        _firma_clave.sin_firma(self)
        repos = ["org/Zeta-9B-DFlash2", "org/Suelto", "org/Usada", "org/Chat"]
        for repo in repos:
            escribir_modelo(repo, basico(**{"config.json": {"model_type": "bert", **({"dflash_config": {}} if "DFlash" in repo else {})}}))
        historial = Path(rutas.estado("descargas.json"))
        historial.parent.mkdir(parents=True, exist_ok=True)
        historial.write_text(json.dumps({"trabajos": [{"repo": r} for r in repos]}))
        self.addCleanup(historial.unlink, True)
        carpetas = {r: Path(rutas.HF_HUB) / ("models--" + r.replace("/", "--")) for r in repos}
        catalogo = {"chat": {"motor": "omlx", "repo": "org/Chat", "draft": str(carpetas["org/Usada"] / "snapshots" / ("a" * 40))}}
        kw = {"descarga_viva": lambda: False}
        with (mock.patch("gestor_modelos.estado.catalogo", return_value=catalogo),
              mock.patch.object(limpieza, "_papelera", lambda ruta=None: None), mock.patch.object(limpieza, "abierto", lambda ruta: False)):
            datos = {"version_contrato": 1, "repos": repos}
            vista = limpieza.preparar(datos, **kw)
            self.assertEqual(vista["estado"], "ok", vista["error"])
            self.assertEqual({e["nombre"]: e["ejecutable"] for e in vista["elementos"]},
                             {"org/Zeta-9B-DFlash2": True, "org/Suelto": True, "org/Usada": False, "org/Chat": False})
            datos["seleccion"] = [e["id"] for e in vista["elementos"] if e["ejecutable"]]
            huella = limpieza.preparar(datos, **kw)["confirmacion"]["huella"]
            hecho = limpieza.ejecutar({**datos, "confirmacion": {"huella": huella, "confirmado": True}}, **kw)
        self.assertEqual((hecho["estado"], len(hecho["borrados"]), hecho["omitidos"]), ("ok", 2, []), hecho)
        self.assertEqual({r: c.exists() for r, c in carpetas.items()},
                         {"org/Zeta-9B-DFlash2": False, "org/Suelto": False, "org/Usada": True, "org/Chat": True})
        for malo in ([], ["../x"], "org/x", ["org/x"] * 51):
            self.assertEqual(limpieza.preparar({"version_contrato": 1, "repos": malo})["error"]["codigo"], "entrada", malo)

    def test_lo_que_usan_los_motores_de_imagen_y_de_voz_es_suyo(self):
        """MFLUX y MLX-Audio cargan un repositorio entero: su recurso lo lleva en el id, no en `repo`."""
        from gestor_modelos import limpieza
        self.instalar_motor()
        peso = basico()["model.safetensors"]
        de = {"Runpod/FLUX.2-klein-4B-mflux-4bit": ("mflux", {"transformer/0.safetensors": peso, "vae/0.safetensors": peso}),
              "black-forest-labs/FLUX.2-klein-4B": ("mflux", {"model_index.json": {}, "transformer/0.safetensors": peso}),
              "openai/whisper-small": ("mlx-audio", {"config.json": {"model_type": "whisper"}, "model.safetensors": peso}),
              "mlx-community/Kokoro-82M-bf16": ("mlx-audio", {"config.json": {"istftnet": {}}, "model.safetensors": peso})}
        for repo, (_, archivos) in de.items():
            escribir_modelo(repo, archivos)

        def retenidos() -> dict[str, str]:
            vista = limpieza.preparar({"version_contrato": 1, "repos": list(de)}, descarga_viva=lambda: False)
            self.assertEqual({e["nombre"] for e in vista["elementos"]}, set(de))
            return {e["nombre"]: e["motivo_no_ejecutable"] for e in vista["elementos"] if not e["ejecutable"]}
        # Spotlight abre un momento lo recién escrito: aquí se mira de quién es cada modelo, no quién lo tiene abierto.
        with mock.patch.object(limpieza, "abierto", lambda ruta: False), \
                mock.patch.object(limpieza.pesos_en_uso, "abiertos", lambda archivos: set()):
            # Los dos últimos y el segundo los descarga también otro motor, que aquí falta: basta con el que está.
            with parches_motores.parchear(motores, "instalado", side_effect=lambda m: m in ("mflux", "mlx-audio")):
                self.assertEqual({m["repo"]: (m["estado"], m["motor"]["id"]) for m in me.listar()["modelos"]},
                                 {repo: ("motor_habitual", motor) for repo, (motor, _) in de.items()})
                self.assertEqual(set(retenidos()), set(de))
            with parches_motores.parchear(motores, "instalado", return_value=False):
                self.assertEqual({m["estado"] for m in me.listar()["modelos"]}, {"falta_motor"})
                self.assertEqual(retenidos(), {})

    def test_un_repositorio_de_dos_motores_es_del_que_este_instalado(self):
        suyos = ("laya-mlx", "otro-lector")
        registro = {**motores.registro(), suyos[1]: motores.registro()[suyos[0]] | {"nombre": "Otro lector"}}
        self.enterContext(parches_motores.parchear(motores, "registro", lambda *_a, **_k: registro))
        repo = registro[suyos[0]]["modelo"]["repo"]
        escribir_modelo(repo, basico())
        for instalado in suyos:
            with self.subTest(instalado), parches_motores.parchear(motores, "instalado", side_effect=lambda m, i=instalado: m == i):
                m = me.listar()["modelos"][0]
                self.assertEqual((m["estado"], m["motor"]["id"], me.de_otro(repo)), ("motor_habitual", instalado, True))

    def test_un_nombre_mas_largo_en_el_catalogo_no_retiene_al_original(self):
        from gestor_modelos import limpieza
        raiz = "/m/hub/models--org--Zeta-9B"
        for texto, nombrada in ((f'"{raiz}-4bit/snapshots/a"', False), (f'"{raiz}.v2/x"', False), (f'"{raiz}_bis"', False),
                                (f'"{raiz}/snapshots/a"', True), (f'"{raiz}"', True), (f"usa {raiz}.", True),
                                (f'"{raiz}-4bit", "{raiz}/x"', True)):
            with self.subTest(texto):
                self.assertEqual(limpieza._nombrada(raiz, [texto]), nombrada)
        for repo in ("org/Zeta-9B", "org/Zeta-9B-4bit"):
            escribir_modelo(repo, basico())
        conversion = str(Path(rutas.HF_HUB) / "models--org--Zeta-9B-4bit" / "snapshots" / ("a" * 40))
        with (mock.patch.object(limpieza, "abierto", lambda ruta: False),
              mock.patch.object(limpieza, "_textos_uso", lambda: [json.dumps({"modelos": {"z": {"ruta": conversion}}})])):
            vista = limpieza.preparar({"version_contrato": 1, "repos": ["org/Zeta-9B", "org/Zeta-9B-4bit"]}, descarga_viva=lambda: False)
            self.assertEqual({e["nombre"]: e["ejecutable"] for e in vista["elementos"]}, {"org/Zeta-9B": True, "org/Zeta-9B-4bit": False})
            self.assertIsNone(limpieza.en_uso(str(Path(rutas.HF_HUB) / "models--org--Zeta-9B"), protegidos=set()))
            self.assertIsNotNone(limpieza.en_uso(str(Path(rutas.HF_HUB) / "models--org--Zeta-9B-4bit"), protegidos=set()))

    def test_el_que_su_motor_no_abre_por_traer_codigo_se_ofrece_aislado_y_con_permiso(self):
        self.instalar_motor()
        escribir_modelo("org/raro", basico(**CON_CODIGO))
        spec = {"motor": "omlx", "repo": "org/raro", "ruta": str(Path(rutas.HF_HUB) / "models--org--raro")}
        with mock.patch("gestor_modelos.estado.catalogo", return_value={"raro": spec}):
            m = me.listar()["modelos"][0]
        self.assertEqual((m["estado"], m["motor"]["id"]), ("falta_autorizacion", me.MOTOR), m)

    def test_la_lista_cubre_todos_y_no_lee_los_pesos(self):
        self.instalar_motor()
        escribir_modelo("org/uno", basico())
        escribir_modelo("org/dos", {"modelo.gguf": banco.gguf(), "config.json": {}})
        with mock.patch.object(me, "_con_hash", side_effect=AssertionError("listar no calcula hashes")):
            self.assertEqual({m["repo"]: m["ejecutable"] for m in me.listar()["modelos"]}, {"org/uno": True, "org/dos": False})

    def test_un_modelo_con_metadatos_raros_no_oculta_a_los_demas(self):
        self.instalar_motor()
        escribir_modelo("org/bueno", basico())
        raros = {"architectures": 7, "auto_map": {"AutoModel": 3}, "quantization_config": [1], "model_type": ["x"], "task_specific_params": 5}
        for i, (clave, valor) in enumerate(raros.items()):
            escribir_modelo(f"org/raro{i}", basico(**{"config.json": {"model_type": "bert", clave: valor}}))
        escribir_modelo("org/anidado", basico(**{"config.json": "[" * 100_000}))
        escribir_modelo("org/indice", basico(**{"model.safetensors.index.json": {"weight_map": ["a"]}}))
        anidado = Path(rutas.HF_HUB) / "models--org--anidado" / "snapshots" / ("a" * 40) / "config.json"
        self.assertEqual(util.leer_json(str(anidado), "defecto"), "defecto")
        filas = {m["repo"]: m for m in me.listar()["modelos"]}
        self.assertEqual(len(filas), len(raros) + 3)
        self.assertTrue(filas["org/bueno"]["ejecutable"])
        for repo in filas:
            with self.subTest(repo):
                ficha = me.ver(repo)["modelo"]
                self.assertEqual((ficha["estado"], ficha["motivo"]), (filas[repo]["estado"], filas[repo]["motivo"]))
        with mock.patch.object(me, "_examinar", side_effect=lambda repo, real=me._examinar: 1 / 0 if repo == "org/raro0" else real(repo)):
            filas = {m["repo"]: m for m in me.listar()["modelos"]}
        self.assertEqual((filas["org/raro0"]["ejecutable"], filas["org/bueno"]["ejecutable"]), (False, True))
        self.assertIn("dañados", filas["org/raro0"]["motivo"])
        for fallo, fragmento in ((OSError(5, "E/S"), "disco"), (KeyError("x"), "dañados")):
            with self.subTest(fallo), mock.patch.object(me, "derivar", side_effect=fallo):
                ficha = me.ver("org/bueno")["modelo"]
                self.assertEqual((ficha["ejecutable"], ficha["estado"]), (False, "no_compatible"))
                self.assertIn(fragmento, ficha["motivo"])

    def test_sin_registro_de_cuarentena_legible_ningun_modelo_se_ejecuta_y_la_lista_sigue(self):
        self.instalar_motor()
        escribir_modelo("org/modelo", basico())
        rm.guardar(me.derivar("org/modelo").receta)
        Path(rm._ruta_cuarentena()).write_text("{", encoding="utf-8")
        listado = me.listar()
        self.assertEqual([(m["ejecutable"], m["estado"]) for m in listado["modelos"]], [(False, "no_compatible")])
        self.assertIn("cuarentena", listado["modelos"][0]["motivo"])
        self.assertIsNone(me.ver("org/modelo")["error"])
        self.assertEqual(em.iniciar({"repo": "org/modelo", "texto": "x"})["error"]["codigo"], "no_ejecutable")

    def test_el_nombre_no_puede_salir_de_la_cache(self):
        for repo in ("../x", "a/../b", "/etc/hosts", "", None, "a/b/c"):
            with self.subTest(repo):
                self.assertEqual(me.ver(repo)["error"]["codigo"], "entrada")


class PermisoTests(Base):
    def setUp(self):
        super().setUp()
        self.instalar_motor()
        _firma_clave.limpiar_estado(firmas, rutas)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        self.claves = tempfile.TemporaryDirectory(dir=os.environ["BRIDA_TMP"])
        self.addCleanup(self.claves.cleanup)
        self.clave = _firma_clave.Clave(self.claves.name)
        _firma_clave.registrar(firmas, self.clave)
        escribir_modelo("org/raro", basico(**CON_CODIGO))

    def autorizar(self, repo="org/raro"):
        huella = me.ver(repo)["modelo"]["codigo"]["huella"]
        return me.autorizar({"repo": repo, "confirmacion": _firma_clave.confirmacion(
            firmas, self.clave, me.ACCION_CODIGO, huella)})

    def test_el_codigo_espera_a_la_persona(self):
        m = me.ver("org/raro")["modelo"]
        self.assertEqual((m["ejecutable"], m["estado"], [c["ruta"] for c in m["codigo"]["archivos"]]),
                         (False, "falta_autorizacion", ["modeling_x.py"]))
        self.assertEqual(em.iniciar({"repo": "org/raro", "texto": "x"})["error"]["codigo"], "no_ejecutable")
        sin_firma = {"repo": "org/raro", "confirmacion": {"confirmado": True, "huella": m["codigo"]["huella"]}}
        self.assertIsNotNone(me.autorizar(sin_firma)["error"])
        self.assertFalse(me.ver("org/raro")["modelo"]["ejecutable"])
        autorizado = self.autorizar()
        self.assertEqual((autorizado["error"], autorizado["modelo"]["ejecutable"]), (None, True))

    def test_cambiar_el_codigo_o_revocar_retira_el_permiso(self):
        self.autorizar()
        me.revocar({"repo": "org/raro"})
        self.assertEqual(me.ver("org/raro")["modelo"]["estado"], "falta_autorizacion")
        self.autorizar()
        escribir_modelo("org/raro", {"modeling_x.py": "VALOR = 2\n"})
        self.assertEqual(me.ver("org/raro")["modelo"]["estado"], "falta_autorizacion")

    def test_cambiar_un_dato_que_lee_el_codigo_tambien_retira_el_permiso(self):
        escribir_modelo("org/raro", {"vocab.txt": "uno\n"})
        self.assertTrue(self.autorizar()["modelo"]["ejecutable"])
        escribir_modelo("org/raro", {"vocab.txt": "dos\n"})
        self.assertEqual(me.ver("org/raro")["modelo"]["estado"], "falta_autorizacion")
        self.assertEqual({m["estado"] for m in me.listar()["modelos"]}, {"falta_autorizacion"})

    def test_un_permiso_escrito_a_mano_no_vale(self):
        self.autorizar()
        ruta = Path(me._ruta_permisos())
        permisos = json.loads(ruta.read_text())
        escribir_modelo("org/raro", {"modeling_x.py": "VALOR = 3\n"})
        permisos["org/raro"]["huella"] = me.ver("org/raro")["modelo"]["codigo"]["huella"]
        ruta.write_text(json.dumps(permisos))
        self.assertEqual(me.ver("org/raro")["modelo"]["estado"], "falta_autorizacion")

    def test_la_cuarentena_exige_otra_autorizacion(self):
        self.autorizar()
        self.apartar("org/raro")
        self.assertEqual(me.ver("org/raro")["modelo"]["estado"], "cuarentena")
        self.assertTrue(self.autorizar()["modelo"]["ejecutable"])

    @staticmethod
    def apartar(repo: str) -> None:
        modelo = me.derivar(repo)
        rm.poner_en_cuarentena(rm.guardar(modelo.receta, codigo=modelo.codigo))

    def test_la_cuarentena_de_un_modelo_sin_codigo_se_levanta_con_la_firma_de_la_persona(self):
        for repo in ("org/modelo", "org/copia"):
            escribir_modelo(repo, basico())
        self.apartar("org/modelo")
        self.assertTrue(me.ver("org/copia")["modelo"]["ejecutable"], "compartir pesos no contagia")
        ficha = me.ver("org/modelo")["modelo"]
        self.assertEqual((ficha["estado"], ficha["prueba"], ficha["codigo"]["archivos"]), ("cuarentena", "cuarentena", []))
        self.assertIsNotNone(me.autorizar({"repo": "org/modelo"})["error"])
        self.assertEqual(me.ver("org/modelo")["modelo"]["estado"], "cuarentena")
        levantada = self.autorizar("org/modelo")
        self.assertEqual((levantada["error"], levantada["modelo"]["estado"], levantada["modelo"]["codigo"]), (None, "lista", None))

    def test_la_lista_y_la_ejecucion_dicen_lo_mismo_del_codigo_apartado(self):
        escribir_modelo("otra/copia", basico(**CON_CODIGO))
        self.autorizar("otra/copia")
        self.apartar("org/raro")
        self.assertEqual({m["repo"]: m["estado"] for m in me.listar()["modelos"]},
                         {"org/raro": "cuarentena", "otra/copia": "cuarentena"})
        self.assertEqual(em.iniciar({"repo": "otra/copia", "texto": "x"})["error"]["codigo"], "no_ejecutable")

    def test_todo_lo_que_el_codigo_puede_cargar_se_ensena_y_entra_en_la_huella(self):
        antes = me.ver("org/raro")["modelo"]["codigo"]
        escribir_modelo("org/raro", {"extra.dat": "import os", ".oculto/ayuda.PY": "x = 1", "nucleo.so": b"\xcf\xfa\xed\xfe\0",
                                     "pesos.PKL": b"\x80\x04x", "otros.safetensors": b"\xcf\xfa\xed\xfe" + bytes(20),
                                     "foto.png": b"MZ", "vocab.txt": b"\x7fELF\0", "voces.model": b"\n\x0e\n\0", "LICENSE": "MIT", ".gitattributes": "*", "enorme.py": "#" * (me.MAX_CODIGO + 1)})
        codigo = me.ver("org/raro")["modelo"]["codigo"]
        self.assertEqual(sorted(c["ruta"] for c in codigo["archivos"]), [".oculto/ayuda.PY", "extra.dat", "modeling_x.py"])
        self.assertEqual(sorted(codigo["cerrados"]), ["enorme.py", "foto.png", "nucleo.so", "otros.safetensors", "pesos.PKL", "vocab.txt"])
        self.assertNotEqual(codigo["huella"], antes["huella"])
        self.assertTrue(self.autorizar()["modelo"]["ejecutable"])
        escribir_modelo("org/raro", {"otro.so": b"\0"})
        self.assertEqual(me.ver("org/raro")["modelo"]["estado"], "falta_autorizacion", "un binario nuevo exige volver a mirar")

    def test_el_hash_del_codigo_sale_de_su_contenido_y_no_del_nombre_de_su_copia(self):
        blob = Path(rutas.HF_HUB) / "models--org--raro" / "blobs" / ("c" * 64)
        enlace = Path(rutas.HF_HUB) / "models--org--raro" / "snapshots" / ("a" * 40) / "modeling_x.py"
        blob.write_text("VALOR = 9\n")
        enlace.unlink()
        enlace.symlink_to(blob)
        visto = hashlib.sha256(b"VALOR = 9\n").hexdigest()
        self.assertEqual(me.ver("org/raro")["modelo"]["codigo"]["archivos"][0]["sha256"], visto)
        self.autorizar()
        blob.write_text("VALOR = 8\n")
        self.assertEqual({m["estado"] for m in me.listar()["modelos"]}, {"falta_autorizacion"})


class EjecucionTests(Base):
    def setUp(self):
        super().setUp()
        self.instalar_motor()
        for parche in (mock.patch.object(em, "_lanzar", self._bifurcar),
                       mock.patch.object(em.memoria, "disponible_para_generar", return_value={"libre_gib": 64.0})):
            parche.start()
            self.addCleanup(parche.stop)

    @staticmethod
    def _bifurcar(jid: str) -> int:
        """El trabajo real en su propio grupo. La caché de la suite cuelga del pid: otro intérprete vería otra."""
        pid = os.fork()
        if pid == 0:
            try:
                os.setsid()
                os.closerange(3, 256)   # como `close_fds`: el cerrojo de `iniciar` no se hereda
                os._exit(em.trabajo(jid))
            finally:
                os._exit(70)
        return pid

    def esperar(self, respuesta: dict, plazo: float = 30) -> dict:
        self.assertIsNone(respuesta["error"])
        limite = time.monotonic() + plazo
        while time.monotonic() < limite:
            t = em.estado(respuesta["trabajo"]["id"])["trabajo"]
            if t["estado"] in trabajos.ESTADOS_TERMINALES:
                return t
            time.sleep(0.05)
        self.fail(f"no terminó: {t}")

    def clasificar(self, texto: str) -> dict:
        if not (Path(rutas.HF_HUB) / "models--org--modelo").exists():
            escribir_modelo("org/modelo", basico())
        return self.esperar(em.iniciar({"repo": "org/modelo", "texto": texto}))

    def test_devuelve_el_resultado_y_deja_la_receta_verificada(self):
        t = self.clasificar("hola")
        self.assertEqual((t["estado"], t["dispositivo"], t["memoria_gib"]), ("completado", "mps", 3.0), t)
        self.assertEqual(t["resultado"], {"tipo": "etiquetas", "elementos": [{"etiqueta": "positivo", "puntuacion": 0.9}]})
        receta = next(iter(rm.listar()["recetas"].values()))
        self.assertEqual((receta["estado"], receta["humo"]["version_motor"]), ("verificada", "5.27.1"))
        self.assertEqual(sorted(p.name for p in Path(em._carpeta(t["id"])).iterdir()), ["resultado.json"],
                         "ni la petición ni las entradas se quedan")

    def test_el_recinto_corta_la_red_los_archivos_y_la_escritura(self):
        privado = Path(rutas.HF_HUB).parent / "privado.txt"
        privado.write_text("secreto")
        self.addCleanup(privado.unlink)
        fuera = Path(rutas.HF_HUB) / "models--org--modelo" / "escrito.txt"
        for orden in (f"lee {privado}", f"escribe {fuera}"):
            with self.subTest(orden.split()[0]):
                self.assertEqual(self.clasificar(orden)["resultado"]["elementos"][0]["etiqueta"], "PermissionError")
        for temporal in ("/private/tmp", "/private/var/tmp", os.confstr(65537)):   # _CS_DARWIN_USER_TEMP_DIR
            with self.subTest(temporal), tempfile.NamedTemporaryFile("w", dir=temporal, prefix="brida-prueba-") as ajeno:
                ajeno.write("secreto")
                ajeno.flush()
                self.assertEqual(self.clasificar(f"lee {ajeno.name}")["resultado"]["elementos"][0]["etiqueta"], "PermissionError")
        self.assertFalse(fuera.exists())
        self.assertEqual(self.clasificar("bifurca")["resultado"]["elementos"][0]["etiqueta"], "PermissionError",
                         "un proceso hijo podría salirse del grupo y sobrevivir al plazo y a la cancelación")
        self.assertIn("Operation not permitted", self.clasificar("red")["resultado"]["elementos"][0]["etiqueta"])

    def test_los_fallos_se_cuentan(self):
        for orden, estado, fragmento in (("peta", "fallido", "pesos raros"), ("muere", "fallido", "sin terminar")):
            with self.subTest(orden):
                t = self.clasificar(orden)
                self.assertEqual(t["estado"], estado)
                self.assertIn(fragmento, t["mensaje"])
        self.assertEqual(next(iter(rm.listar()["recetas"].values()))["estado"], "fallida")

    def test_un_resultado_imposible_termina_en_un_motivo_y_no_en_un_fallo(self):
        t = self.clasificar("enorme")
        self.assertEqual((t["estado"], bool(t["mensaje"])), ("fallido", True), t)
        linea = "import sys; sys.stdin.readline(); print('[' * 100000); print('{\"evento\": \"hecho\"}')"
        with em._Ejecucion([sys.executable, "-c", linea], dict(os.environ), os.environ["BRIDA_TMP"],
                           {"plazo_s": 20, "memoria_gib": 1.0}) as ejecucion:
            self.assertEqual(list(ejecucion.eventos({})), [{"evento": "hecho"}])
        for valor in (10 ** 400, float("inf"), True, "1"):
            with self.subTest(str(valor)[:9]), self.assertRaises(ValueError):
                em._numero(valor)

    def test_pasarse_de_memoria_o_de_disco_detiene_el_modelo(self):
        with mock.patch.object(em, "CADENCIA_VIGILANTE_S", 0.1), mock.patch.object(em, "tope_memoria_gib", return_value=0.5), \
                mock.patch.object(em, "MAX_ESCRITO", 64 << 20):
            for orden, fragmento in (("memoria", "GB de memoria"), ("disco", "en el disco")):
                with self.subTest(orden):
                    t = self.clasificar(orden)
                    self.assertEqual(t["estado"], "fallido")
                    self.assertIn(fragmento, t["mensaje"])
                    self._sin_procesos()

    def test_el_tope_de_memoria_deja_sitio_al_mac(self):
        with mock.patch.object(em.procesos, "ram_total_gib", return_value=16.0):
            self.assertEqual((em.tope_memoria_gib(2.0), em.tope_memoria_gib(12.0)), (8.0, 12.8))

    def test_el_codigo_autorizado_no_abre_un_archivo_que_nadie_ha_leido(self):
        archivos = basico(**CON_CODIGO, **{"nucleo.so": b"\0binario", "ayuda.dat": "a la vista", "LICENSE": "MIT"})
        base = escribir_modelo("org/modelo", archivos)
        snapshot, blobs = base / "snapshots" / ("a" * 40), base / "blobs"
        escribir_modelo("org/modelo", {"viejo.py": "x = 1", "suelto.so": b"\0"}, revision="b" * 40)
        (base / "refs" / "main").write_text("a" * 40)
        with mock.patch.object(me, "codigo_autorizado", return_value=True):
            for ruta, esperado in ((snapshot / "ayuda.dat", "LEÍDO a la vista"), (snapshot / "README.md", "LEÍDO ---"),
                                   (snapshot / "LICENSE", "PermissionError"), (blobs / "bbbb-viejo.py", "PermissionError"),
                                   (base / "snapshots" / ("b" * 40) / "suelto.so", "PermissionError"), (snapshot / "nucleo.so", "PermissionError"),
                                   (blobs / "aaaa-nucleo.so", "PermissionError")):
                with self.subTest(ruta.name):
                    etiqueta = self.clasificar(f"lee {ruta}")["resultado"]["elementos"][0]["etiqueta"]
                    self.assertTrue(etiqueta.startswith(esperado), etiqueta)

    def test_del_almacen_comun_solo_se_abren_los_archivos_del_modelo_que_estan_a_la_vista(self):
        cache = CacheDeMentira(rutas.HF_HUB)
        propios = {n: v.encode() if isinstance(v, str) else json.dumps(v).encode()
                   for n, v in basico(**CON_CODIGO).items() if n != "model.safetensors"}
        pesos, datos, cerrado = basico()["model.safetensors"], b"a la vista", b"\0binario"
        viejo, ajeno = b"de otra revision", b"de otro modelo"
        cache.repo("org/modelo", {"viejo.txt": viejo}, commit="b" * 40)
        cache.repo("org/ajeno", {"suyo.txt": ajeno})
        instantanea = Path(cache.repo("org/modelo", {"model.safetensors": pesos, "ayuda.dat": datos, "nucleo.so": cerrado}, propios))
        modelo = me.derivar("org/modelo")
        self.assertEqual(modelo.comunes(), sorted(map(cache.comun, (pesos, datos))))
        self.assertEqual({cache.comun(x) in modelo.vedados() for x in (viejo, cerrado)}, {True})
        orden = em.orden_ejecutor("/usr/bin/python3", modelo, os.environ["BRIDA_TMP"])
        dados = {p.split("=", 1)[1] for p in orden if p.startswith("COMUN")}
        self.assertEqual(dados, set(modelo.comunes()))
        with mock.patch.object(me, "codigo_autorizado", return_value=True):
            for ruta, esperado in ((instantanea / "ayuda.dat", "LEÍDO a la vista"), (cache.comun(datos), "LEÍDO a la vista"),
                                   (instantanea / "nucleo.so", "PermissionError"), (cache.comun(cerrado), "PermissionError"),
                                   (cache.comun(viejo), "PermissionError"), (cache.comun(ajeno), "PermissionError"),
                                   (cache.comun(datos) + ".refs", "PermissionError")):
                with self.subTest(str(ruta)):
                    etiqueta = self.clasificar(f"lee {ruta}")["resultado"]["elementos"][0]["etiqueta"]
                    self.assertTrue(etiqueta.startswith(esperado), etiqueta)

    def test_una_puntuacion_que_no_es_un_numero_queda_vacia(self):
        self.assertIsNone(self.clasificar("nan")["resultado"]["elementos"][0]["puntuacion"])

    def test_si_la_gpu_no_puede_usa_la_cpu_y_lo_dice(self):
        escribir_modelo("org/modelo", basico(**{"sin_gpu.txt": "x"}))
        t = self.clasificar("hola")
        self.assertEqual((t["estado"], t["dispositivo"]), ("completado", "cpu"))
        self.assertIn("CPU", t["mensaje"])

    def test_cancelar_no_deja_procesos(self):
        escribir_modelo("org/modelo", basico())
        t = em.iniciar({"repo": "org/modelo", "texto": "duerme"})["trabajo"]
        self.assertEqual(em.iniciar({"repo": "org/modelo", "texto": "x"})["error"]["codigo"], "ocupado")
        self._esperar_fase(t["id"], "ejecutando")
        self.assertTrue(self._procesos())
        self.assertEqual(em.cancelar(t["id"])["trabajo"]["estado"], "cancelado")
        self._sin_procesos()

    def test_la_ficha_retoma_la_ultima_ejecucion(self):
        escribir_modelo("org/modelo", basico())
        escribir_modelo("org/otro", basico())
        self.assertIsNone(em.ver({"repo": "org/modelo"})["trabajo"])
        hecho = self.clasificar("hola")
        self.assertEqual(em.ver({"repo": "org/modelo"})["trabajo"], em.estado(hecho["id"])["trabajo"])
        t = em.iniciar({"repo": "org/modelo", "texto": "duerme"})["trabajo"]
        self._esperar_fase(t["id"], "ejecutando")
        en_marcha = em.ver({"repo": "org/modelo"})["trabajo"]
        self.assertEqual((en_marcha["id"], en_marcha["estado"]), (t["id"], "en_curso"))
        self.assertIsNone(em.ver({"repo": "org/otro"})["trabajo"], "cada ficha enseña solo lo suyo")
        em.cancelar(t["id"])
        self.assertIsNone(em.ver({"repo": "org/modelo"})["trabajo"], "una cancelada no tiene nada que enseñar")

    def test_si_muere_el_trabajo_el_modelo_tambien(self):
        escribir_modelo("org/modelo", basico())
        t = em.iniciar({"repo": "org/modelo", "texto": "duerme"})["trabajo"]
        self._esperar_fase(t["id"], "ejecutando")
        os.kill(trabajos.leer(t["id"])["pid"], signal.SIGKILL)
        self._sin_procesos()
        self.assertEqual(em.estado(t["id"])["trabajo"]["estado"], "fallido")

    def test_un_modelo_que_se_resiste_no_sobrevive_a_su_trabajo(self):
        escribir_modelo("org/modelo", basico())
        for mirar in (em.estado, lambda _: em.iniciar({"repo": "org/modelo", "texto": "hola"})):
            t = em.iniciar({"repo": "org/modelo", "texto": "terco"})["trabajo"]
            self._esperar_fase(t["id"], "ejecutando")
            modelo = trabajos.leer(t["id"])["modelo"]
            self.addCleanup(lambda m: procesos.inicio(m["pid"]) == m["inicio"] and os.kill(m["pid"], signal.SIGKILL), modelo)
            os.kill(trabajos.leer(t["id"])["pid"], signal.SIGKILL)
            time.sleep(0.5)
            self.assertEqual(procesos.inicio(modelo["pid"]), modelo["inicio"], "nadie lo ha parado todavía")
            mirar(t["id"])
            limite = time.monotonic() + 5
            while procesos.inicio(modelo["pid"]) == modelo["inicio"] and not procesos.es_zombi(modelo["pid"]):
                self.assertLess(time.monotonic(), limite, "el modelo sigue vivo sin nadie que lo vigile")
                time.sleep(0.05)

    def test_el_plazo_detiene_el_modelo(self):
        with mock.patch.object(me, "PLAZO_S", 5):
            t = self.clasificar("duerme")
        self.assertEqual(t["estado"], "fallido")
        self.assertIn("no terminó", t["mensaje"])
        self._sin_procesos()

    def _esperar_fase(self, jid: str, fase: str) -> None:
        limite = time.monotonic() + 20
        while em.estado(jid)["trabajo"]["fase"] != fase:
            self.assertLess(time.monotonic(), limite, "no llegó a ejecutarse")
            time.sleep(0.05)

    @staticmethod
    def _procesos() -> list[str]:
        salida = subprocess.run(["/bin/ps", "-axo", "pid=,command="], capture_output=True, text=True, errors="replace").stdout
        return [x for x in salida.splitlines() if str(Path(em.__file__).with_name("ejecutor_transformers.py")) in x]

    def _sin_procesos(self) -> None:
        limite = time.monotonic() + 10
        while self._procesos():
            self.assertLess(time.monotonic(), limite, "quedó un proceso del modelo")
            time.sleep(0.05)

    def test_un_archivo_que_no_es_suyo_pone_el_modelo_en_cuarentena(self):
        destino, origen = (Path(os.path.realpath(rutas.HF_HUB)).parent / x for x in ("destino", "origen"))
        destino.mkdir(parents=True), origen.mkdir()
        (origen / "enlace.png").symlink_to("/etc/hosts")
        (origen / "buena.png").write_bytes(PNG)
        os.link(origen / "buena.png", origen / "dura.png")
        for nombre in ("enlace.png", "../fuera.png", "/etc/hosts", "no-esta.png", "dura.png", None):
            with self.subTest(nombre), self.assertRaises(em.FueraDelRecinto):
                em.comprobar_resultado({"tipo": "imagen", "archivo": nombre}, "imagen", str(origen), str(destino), 1 << 20)
        (origen / "dura.png").unlink()
        cambiada = origen.with_name("cambiada")
        cambiada.symlink_to(origen)
        with self.assertRaises(em.FueraDelRecinto, msg="la propia carpeta de salida es un enlace"):
            em.comprobar_resultado({"tipo": "imagen", "archivo": "buena.png"}, "imagen", str(cambiada), str(destino), 1 << 20)
        limpio = em.comprobar_resultado({"tipo": "imagen", "archivo": "buena.png"}, "imagen", str(origen), str(destino), 1 << 20)
        self.assertEqual(Path(limpio["archivo"]).parent, destino)
        escribir_modelo("org/modelo", basico())
        with mock.patch.object(em, "comprobar_resultado", side_effect=em.FueraDelRecinto("x")):
            t = self.clasificar("hola")
        self.assertIn("cuarentena", t["mensaje"])
        self.assertEqual(me.ver("org/modelo")["modelo"]["estado"], "cuarentena")
        self.assertEqual(em.iniciar({"repo": "org/modelo", "texto": "x"})["error"]["codigo"], "no_ejecutable")

    def test_la_cabecera_de_una_ficha_se_lee_una_vez_aunque_no_se_cierre(self):
        carpeta = Path(tempfile.mkdtemp(dir=os.environ["GESTOR_PRUEBA_RAIZ"]))
        self.addCleanup(shutil.rmtree, carpeta)
        (carpeta / "README.md").write_text("--- \r\nlicense: mit\r\npipeline_tag: text-generation\r\n--- \r\n", encoding="utf-8")
        self.assertEqual(tt.ficha(str(carpeta)), {"tarea": "text-generation", "licencia": "mit"})
        (carpeta / "README.md").write_text("---" + "\n" * (64 << 10), encoding="utf-8")
        inicio = time.perf_counter()
        self.assertEqual(tt.ficha(str(carpeta)), {"tarea": None, "licencia": None})
        self.assertLess(time.perf_counter() - inicio, 2)

    def test_un_resultado_de_otro_tipo_no_se_publica(self):
        for dato in (None, {}, {"tipo": "texto", "texto": "x"}, {"tipo": "etiquetas"}, {"tipo": "etiquetas", "elementos": [{}]}):
            with self.subTest(dato), self.assertRaises((ValueError, KeyError, TypeError)):
                em.comprobar_resultado(dato, "etiquetas", "", "", 1)

    def test_las_entradas_se_comprueban_antes_de_lanzar(self):
        escribir_modelo("org/modelo", basico())
        escribir_modelo("org/vista", basico("depth-estimation"))
        texto = Path(em._raiz()).parent / "no-es-imagen.png"
        texto.write_text("hola")
        self.addCleanup(texto.unlink)
        casos = (("org/modelo", {}), ("org/modelo", {"texto": " "}), ("org/modelo", {"texto": "x" * (tt.MAX_TEXTO + 1)}),
                 ("org/modelo", {"texto": "x", "otra": 1}), ("org/vista", {"imagen": "relativa.png"}),
                 ("org/vista", {"imagen": str(texto)}), ("org/vista", {"imagen": "/dev/zero"}))
        with mock.patch.object(em, "_lanzar", side_effect=AssertionError("no debe lanzar")):
            for repo, entradas in casos:
                with self.subTest(str(entradas)[:40]):
                    self.assertEqual(em.iniciar({"repo": repo, **entradas})["error"]["codigo"], "entrada")
            self.assertEqual(em.iniciar({"repo": "org/modelo", "texto": "x", "max_tokens": 10 ** 6})["error"]["codigo"],
                             "entrada")
        self.assertEqual([p for p in Path(em._raiz()).iterdir() if p.is_dir()], [])

    def test_sin_memoria_no_arranca(self):
        escribir_modelo("org/modelo", basico())
        with mock.patch.object(em.memoria, "disponible_para_generar", return_value={"libre_gib": 0.2}):
            error = em.iniciar({"repo": "org/modelo", "texto": "x"})["error"]
        self.assertEqual(error["codigo"], "no_ejecutable")
        self.assertIn("GB", error["mensaje"])


class ContratoTests(unittest.TestCase):
    def test_cada_tarea_tiene_su_funcion_y_su_modalidad(self):
        from gestor_modelos import ejecutor_transformers as et
        from gestor_modelos.hf_tareas import TAREAS_HF
        for tarea, (entradas, resultado) in tt.TAREAS.items():
            with self.subTest(tarea):
                self.assertTrue(hasattr(et.Tareas, "_" + tarea.replace("-", "_")))
                self.assertIn(tarea, TAREAS_HF)
                self.assertIn(resultado, rm.TIPOS_SALIDA)
                self.assertTrue({e["tipo"] for e in entradas} <= set(rm.TIPOS_ENTRADA))

    def test_el_resumen_para_el_asistente_cabe_en_su_limite(self):
        filas = [{"etiqueta": "ñ" * 200, "puntuacion": 0.123456, "caja": [0.1] * 4}] * 100
        for completo in ({"tipo": "regiones", "elementos": filas}, {"tipo": "texto", "texto": "ñ" * 5000}, None,
                         {"tipo": "vector", "dimension": 9000, "valores": [0.1] * 9000}):
            trabajo = {"id": "ab" * 4, "repo": "o" * 90 + "/" + "m" * 90, "tarea": "object-detection", "estado": "completado",
                       "fase": "ejecutando", "mensaje": None, "resultado": completo}
            with self.subTest(completo and completo["tipo"]), \
                    mock.patch.object(em, "estado", return_value={"error": None, "trabajo": trabajo}):
                resumen = em.ver({"ejecucion": "ab" * 4})["trabajo"]
                self.assertLess(len(json.dumps({"trabajo": resumen}, ensure_ascii=False).encode()), 1800)

    def test_la_busqueda_pagina_y_cabe_en_su_limite(self):
        fila = {"repo": "o" * 60 + "/" + "m" * 60, "tarea": "question-answering", "ejecutable": True, "estado": "lista",
                "motor": {"nombre": "Transformers"}, "motivo": None}
        listado = {"modelos": [{**fila, "repo": f"{fila['repo']}{i}"} for i in range(12)], "error": None}
        with mock.patch.object(me, "listar", return_value=listado):
            pagina = em.ver({"texto": "MMM", "desde": 10})
            self.assertEqual((pagina["total"], len(pagina["modelos"]), pagina["modelos"][0]["entradas"]), (12, 2, ["texto", "contexto"]))
            self.assertLess(len(json.dumps(em.ver({"texto": ""}), ensure_ascii=False).encode()), 1800)
            self.assertEqual(em.ver({"texto": "no está"})["total"], 0)
            self.assertIsNotNone(em.ver({"desde": -1})["error"])

    def test_formas_de_la_orden(self):
        for argv in (["modelo-ejecucion"], ["modelo-ejecucion", "iniciar"], ["modelo-ejecucion", "borrar", "x", "--json"]):
            with self.subTest(argv), self.assertRaises(ValueError):
                em.despachar(argv, dict)


if __name__ == "__main__":
    unittest.main()
