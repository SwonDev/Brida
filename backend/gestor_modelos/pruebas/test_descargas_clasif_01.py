"""Cola de descargas: los fallos de la cola de descargas vistos al usarla de verdad.

1. Los fragmentos `model-0000N-of-00003.safetensors` de `mlx-community/MiniMax-Music3-mxfp8` (un repo MLX
   completo) se clasificaban como `componente-comfyui`; un repo MLX o transformers se descarga como modelo entero
   (todos los fragmentos más `config.json`, el tokenizador y los demás metadatos) y se clasifica por su formato real.
2. `speridlabs/idol/config.json` se rechazaba con «solo archivos .safetensors o .gguf (nunca pickle)»; los
   metadatos seguros se permiten por extensión y contenido, y el pickle (.bin, .pt, .pth, .pkl, .ckpt) sigue rechazado.
3. El resumen usaba un nombre de volumen obsoleto; el destino sale de la ruta efectiva y nunca
   se fija en el texto, y ningún texto del backend de producción incluye el nombre de volumen obsoleto.
4. «Descargar modelo X» sin URL de archivo en un repo de componentes (Comfy-Org/*) ya no baja el repo entero:
   cada componente se planifica solo, con su carpeta (la vía de la plantilla/flujo).

Sin red: respuestas reales de la API del Hub recortadas a fixtures (hf_*.json) servidas por un servidor local, y
dobles para credenciales, perfil, motores y lectura de archivos. El llavero real no se toca (credenciales dobladas)
y ningún test abre diálogos. Se exige aislamiento (GESTOR_PRUEBA): el estado real de descargas no se toca.
"""
from __future__ import annotations

import contextlib
import copy
import http.server
import importlib.machinery
import importlib.util
import io
import json
import os
import sys
import threading
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
if LIB not in sys.path:
    sys.path.insert(0, LIB)

from gestor_modelos import descargas, hardware, hf, motores, rutas  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

RUTA_DE_VOLUMEN = "/Volumes/"
# Raíz del árbol en el que corre la prueba: el sandbox de aislamiento cuelga de ella y su ruta
# completa puede contener la marca por azar (p. ej. una carpeta de borrador). Los textos de
# producción se buscan sin ese prefijo para que la comparación no dependa de la ruta de ejecución.
RAIZ_ARBOL = os.path.realpath(os.path.join(LIB, ".."))


def _texto_sin_raiz_arbol(texto: str) -> str:
    """Texto de producción sin el prefijo de la raíz del árbol (ver RAIZ_ARBOL)."""
    return texto.replace(RAIZ_ARBOL, "")


FIXTURES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures")
PERFIL = {"ram_gib": 128, "techo_wired_gib": 128, "wired_reposo_gib": 20, "gpu_mib": 0}

REPO_MUSICA = "mlx-community/MiniMax-Music3-mxfp8"
FRAGMENTO_MUSICA = "model-00001-of-00003.safetensors"
# Los 10 archivos del modelo entero: las 3 partes, el config, el índice, el scheduler, el tokenizador y la card.
ESPERADOS_MUSICA = {
    "model-00001-of-00003.safetensors", "model-00002-of-00003.safetensors", "model-00003-of-00003.safetensors",
    "config.json", "model.safetensors.index.json", "scheduler/scheduler_config.json",
    "tokenizer/chat_template.jinja", "tokenizer/tokenizer.json", "tokenizer/tokenizer_config.json",
    "README.md",
}

REPO_IDOL = "speridlabs/idol"
REPO_KREA = "Comfy-Org/Krea-2"
REPO_CHAT = "Qwen/Qwen3.5-0.8B"


def setUpModule():
    # Las pruebas de descargas exigen aislamiento (incidente): sin GESTOR_PRUEBA no arrancan.
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA apuntando a una carpeta de pruebas; "
                           "el estado real de descargas no se toca desde las pruebas")


class Servidor:
    """Servidor HTTP local que sirve los fixtures de la API del Hub (sin red exterior)."""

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


class BaseDescargasClasif(unittest.TestCase):
    """Fixtures reales recortados + dobles: reducción real de `info_modelo` sobre el servidor local."""

    FIXTURES_REPO = ("hf_minimax_music3_mxfp8.json", "hf_idol.json", "hf_comfyorg_krea2.json", "hf_qwen35_08b.json")

    @classmethod
    def setUpClass(cls):
        cls.por_repo = {}
        for nombre in cls.FIXTURES_REPO:
            with open(os.path.join(FIXTURES, nombre), encoding="utf-8") as f:
                datos = json.load(f)
            cls.por_repo[datos["id"]] = datos

        def respuestas(ruta):
            datos = cls.por_repo.get(ruta[len("/api/models/"):])
            return json.dumps(datos).encode() if datos else None

        cls.srv = Servidor(respuestas)
        cls._host = mock.patch.object(hf, "HOST", cls.srv.url())
        cls._host.start()

    @classmethod
    def tearDownClass(cls):
        cls._host.stop()
        cls.srv.cerrar()

    def info(self, repo: str) -> dict:
        """La reducción real de `info_modelo` sobre el fixture del repo."""
        return hf.info_modelo(repo)

    @contextlib.contextmanager
    def dobles(self, repo: str, *, info: dict | None = None, leer=None):
        """Dobles sin red ni llavero: credenciales, perfil, motores, lectura de archivos y claves remotas."""
        if info is None:
            info = self.info(repo)
        if leer is None:
            leer = lambda *a, **k: json.dumps({"model_type": "x"}).encode()
        with mock.patch.object(descargas.credenciales, "leer", lambda _p: None), \
             mock.patch.object(hf, "info_modelo", lambda *a, **k: copy.deepcopy(info)), \
             mock.patch.object(hf, "completar_config", lambda i, _t=None: i), \
             mock.patch.object(hf, "leer_archivo", leer), \
             mock.patch.object(hardware, "perfil", lambda: PERFIL), \
             mock.patch.object(descargas, "_ya_dado_de_alta", lambda _r, _s: None), \
             parches_motores.parchear(motores, "instalado", lambda _i: True), \
             mock.patch.object(hf, "claves_safetensors_remotas", lambda *a, **k: []):
            yield

    def preparar(self, repo: str, archivo: str | None = None, *, info: dict | None = None,
                 leer=None, **extra) -> dict:
        entrada = {"origen": "hf", "repo": repo, "revision": None, "archivo": archivo, **extra}
        with self.dobles(repo, info=info, leer=leer):
            return descargas.preparar(entrada)


class TestModeloCompleto(BaseDescargasClasif):
    """Un repo MLX o transformers completo se descarga entero y se clasifica por su formato real."""

    def test_un_fragmento_del_repo_mlx_se_planifica_como_modelo_entero(self):
        plan = self.preparar(REPO_MUSICA, archivo=FRAGMENTO_MUSICA)
        clas = plan["clasificacion"]
        self.assertEqual(clas["formato"], "audio-mlx")
        self.assertEqual(clas["tipo"], "audio")
        self.assertNotIn("carpeta_comfyui", clas)          # no es un componente de ComfyUI
        self.assertEqual(plan["modalidad"], "musica")      # MiniMax Music 3 por su config
        archivos = set(plan["plan"]["archivos"])
        self.assertEqual(archivos, ESPERADOS_MUSICA)      # todas las partes + config + tokenizador + metadatos
        tamanos = {a["ruta"]: a["tam"] for a in plan["archivos_info"]}
        self.assertEqual(plan["bytes"], sum(tamanos[r] for r in archivos))

    def test_los_tres_fragmentos_y_los_metadatos_caben_en_un_solo_plan(self):
        # La orden de prueba encoló los fragmentos por separado; cada uno planifica el MISMO modelo entero, no un archivo.
        for fragmento in ("model-00002-of-00003.safetensors", "model-00003-of-00003.safetensors"):
            with self.subTest(fragmento=fragmento):
                plan = self.preparar(REPO_MUSICA, archivo=fragmento)
                self.assertEqual(plan["clasificacion"]["formato"], "audio-mlx")
                self.assertIn(FRAGMENTO_MUSICA, plan["plan"]["archivos"])

    def test_el_repo_mlx_es_modelo_completo_y_no_componentes(self):
        info = self.info(REPO_MUSICA)
        self.assertTrue(hf.es_repo_modelo_completo(info, hf.clasificar(info)))
        self.assertFalse(hf.es_repo_componentes(info))

    def test_un_fragmento_suelto_de_un_repo_chat_sigue_bajando_el_modelo_entero(self):
        # Regresión: un archivo suelto de un repo de chat ya bajaba el modelo entero; el arreglo no lo cambia.
        plan = self.preparar(REPO_CHAT, archivo="model.safetensors-00001-of-00001.safetensors")
        self.assertEqual(plan["clasificacion"]["formato"], "hf-safetensors")
        self.assertEqual(plan["clasificacion"]["tipo"], "chat")
        self.assertGreater(len(plan["plan"]["archivos"]), 1)


class TestMetadatosSeguros(BaseDescargasClasif):
    """Los metadatos seguros se permiten por extensión y contenido; el pickle sigue rechazado."""

    def test_un_config_json_se_planifica_como_metadato_seguro(self):
        plan = self.preparar(REPO_IDOL, archivo="config.json",
                             leer=lambda *a, **k: json.dumps({"model_type": "idol"}).encode())
        self.assertEqual(plan["clasificacion"]["formato"], "componente-comfyui")
        self.assertEqual(plan["plan"]["archivos"], ["config.json"])
        tamanos = {a["ruta"]: a["tam"] for a in self.info(REPO_IDOL)["archivos"]}
        self.assertEqual(plan["bytes"], tamanos["config.json"])

    def test_un_tokenizer_se_acepta_en_la_via_de_componente(self):
        # Vía de componente (repo que no es modelo entero): su tokenizer se admite por nombre conocido.
        info = self.info(REPO_IDOL)
        info["archivos"].append({"ruta": "tokenizer.model", "tam": 500_000, "sha256": None})
        plan = self.preparar(REPO_IDOL, archivo="tokenizer.model", info=info,
                             leer=lambda *a, **k: b"\x00sentencepiece binary")
        self.assertEqual(plan["plan"]["archivos"], ["tokenizer.model"])
        # sentencepiece es binario por naturaleza: se admite por nombre conocido, sin comprobación de texto.

    def test_el_pickle_sigue_rechazado(self):
        info = self.info(REPO_IDOL)
        for mala in ("pesos.bin", "pesos.pt", "pesos.pth", "pesos.pkl", "pesos.ckpt", "pesos.pickle"):
            with self.subTest(mala=mala):
                info["archivos"].append({"ruta": mala, "tam": 1000, "sha256": None})
                with self.assertRaises(ValueError) as cm:
                    self.preparar(REPO_IDOL, archivo=mala, info=info)
                self.assertIn("pickle", str(cm.exception))
                info["archivos"].pop()   # una fila por caso

    def test_un_json_que_no_es_json_se_rechaza(self):
        with self.assertRaises(ValueError) as cm:
            self.preparar(REPO_IDOL, archivo="config.json", leer=lambda *a, **k: b"\x80\x02}q\x00 pickle")
        self.assertIn("no es JSON válido", str(cm.exception))

    def test_un_texto_binario_se_rechaza(self):
        with self.assertRaises(ValueError) as cm:
            self.preparar(REPO_IDOL, archivo="README.md", leer=lambda *a, **k: b"\xff\xfedatos binarios")
        self.assertIn("no es texto UTF-8", str(cm.exception))
        with self.assertRaises(ValueError) as cm:
            self.preparar(REPO_IDOL, archivo="README.md", leer=lambda *a, **k: b"hola\x00mundo")
        self.assertIn("caracteres de control", str(cm.exception))

    def test_el_codigo_sigue_rechazado(self):
        info = self.info(REPO_IDOL)
        for malo in ("nodo.py", "modelo.onnx", "modelo.h5"):
            with self.subTest(malo=malo):
                info["archivos"].append({"ruta": malo, "tam": 1000, "sha256": None})
                with self.assertRaises(ValueError) as cm:
                    self.preparar(REPO_IDOL, archivo=malo, info=info)
                self.assertIn("código o formato ejecutable", str(cm.exception))
                info["archivos"].pop()

    def test_una_extension_no_admitida_se_rechaza(self):
        info = self.info(REPO_IDOL)
        info["archivos"].append({"ruta": "datos.csv", "tam": 1000, "sha256": None})
        with self.assertRaises(ValueError) as cm:
            self.preparar(REPO_IDOL, archivo="datos.csv", info=info)
        self.assertIn("solo se admiten pesos", str(cm.exception))

    def test_un_metadato_demasiado_grande_se_rechaza_sin_leerlo(self):
        info = self.info(REPO_IDOL)
        fila = next(a for a in info["archivos"] if a["ruta"] == "config.json")
        fila["tam"] = 9 * 1024 * 1024   # el tope se comprueba antes de leer: no debe leerse el archivo

        def no_leer(*a, **k):
            raise AssertionError("un metadato fuera de tope no debe leerse")

        with self.assertRaises(ValueError) as cm:
            self.preparar(REPO_IDOL, archivo="config.json", info=info, leer=no_leer)
        self.assertIn("demasiado grande", str(cm.exception))

    def test_si_el_contenido_no_se_puede_comprobar_se_rechaza(self):
        def cortar(*a, **k):
            raise hf.ErrorRemoto("corte de red al leer el metadato")

        with self.assertRaises(ValueError) as cm:
            self.preparar(REPO_IDOL, archivo="config.json", info=self.info(REPO_IDOL), leer=cortar)
        self.assertIn("no se pudo comprobar el contenido", str(cm.exception))

    def test_un_safetensors_suelto_sigue_siendo_componente(self):
        # Regresión `generar`: un peso suelto de un repo que no es modelo entero sigue planificándose solo.
        plan = self.preparar(REPO_IDOL, archivo="denoiser.safetensors")
        self.assertEqual(plan["clasificacion"]["formato"], "componente-comfyui")
        self.assertEqual(plan["clasificacion"]["carpeta_comfyui"], "checkpoints")
        self.assertEqual(plan["plan"]["archivos"], ["denoiser.safetensors"])


class TestTextosEfectivos(BaseDescargasClasif):
    """El destino sale de la ruta efectiva y ningún texto enseña la ruta de un volumen."""

    def test_el_destino_del_resumen_sale_de_la_ruta_efectiva(self):
        plan = {"repo": "org/modelo", "clasificacion": {"formato": "audio-mlx", "tipo": "audio", "vision": False}}
        que, destino, despues = descargas.resumen_hf(plan)
        self.assertEqual(destino, descargas.ruta_visible(rutas.HF_HUB))
        self.assertIn("org/modelo (audio-mlx)", que)
        for texto in (que, destino, despues):
            self.assertNotIn(RUTA_DE_VOLUMEN, _texto_sin_raiz_arbol(texto))

    def test_el_despues_coincide_con_lo_que_hara_el_alta(self):
        casos = (
            (("chat", "gguf"), "menú y en los programas"),
            (("imagen", "componente-comfyui"), "carpeta de ComfyUI"),
            (("imagen", "imagen-archivo"), "carpeta de ComfyUI"),
            (("audio", "audio-mlx"), "caché de HF"),
            (("embeddings", "embeddings-mlx"), "caché de HF"),
            (("imagen", "imagen-mflux"), "caché de HF"),
            (("motor", "pesos-motor"), "caché de HF"),
        )
        for (tipo, formato), pista in casos:
            with self.subTest(formato=formato):
                plan = {"repo": "org/m", "clasificacion": {"formato": formato, "tipo": tipo, "vision": False}}
                _, _, despues = descargas.resumen_hf(plan)
                self.assertIn(pista, despues)
                self.assertNotIn(RUTA_DE_VOLUMEN, _texto_sin_raiz_arbol(despues))


class TestRepoComponentes(BaseDescargasClasif):
    """Un repo de componentes (Comfy-Org/*) no se baja entero por nombre."""

    def test_por_nombre_no_se_baja_el_repo_entero(self):
        with self.assertRaises(ValueError) as cm:
            self.preparar(REPO_KREA)
        mensaje = str(cm.exception)
        self.assertIn("componentes", mensaje)
        self.assertIn("plantilla", mensaje)       # la vía correcta: los componentes que pide la plantilla
        self.assertNotIn(RUTA_DE_VOLUMEN, _texto_sin_raiz_arbol(mensaje))

    def test_el_repo_de_componentes_no_es_modelo_completo(self):
        info = self.info(REPO_KREA)
        self.assertFalse(hf.es_repo_modelo_completo(info, hf.clasificar(info)))
        self.assertTrue(hf.es_repo_componentes(info))

    def test_un_componente_suelto_se_planifica_solo_con_su_carpeta(self):
        archivo = "text_encoders/qwen3vl_4b_fp8_scaled.safetensors"
        plan = self.preparar(REPO_KREA, archivo=archivo)
        self.assertEqual(plan["clasificacion"]["formato"], "componente-comfyui")
        self.assertEqual(plan["clasificacion"]["carpeta_comfyui"], "text_encoders")
        self.assertEqual(plan["plan"]["archivos"], [archivo])

    def test_el_componente_explicito_de_un_flujo_oficial_sigue_funcionando(self):
        # Regresión `componentes`: la carpeta del blueprint manda aunque el archivo venga de
        # otro repo.
        archivo = "vae/qwen_image_vae.safetensors"
        plan = self.preparar(REPO_KREA, archivo=archivo, componente_comfyui="vae")
        self.assertEqual(plan["clasificacion"]["formato"], "componente-comfyui")
        self.assertEqual(plan["clasificacion"]["carpeta_comfyui"], "vae")
        self.assertEqual(plan["plan"]["archivos"], [archivo])


class TestRutaDelCli(BaseDescargasClasif):
    """La vía real del CLI (`modelos-control descargar-modelo`) con estado y HOME aislados."""

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        os.environ["GESTOR_LIB"] = LIB   # el CLI lee GESTOR_LIB al cargarse: el borrador, nunca la Brida instalada
        cargador = importlib.machinery.SourceFileLoader("modelos_control", os.path.join(LIB, "bin", "modelos-control"))
        spec = importlib.util.spec_from_loader("modelos_control", cargador)
        cls.mc = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.mc)

    @classmethod
    def tearDownClass(cls):
        super().tearDownClass()

    def test_descargar_un_repo_de_componentes_se_rechaza_sin_encolar_nada(self):
        buf = io.StringIO()
        with self.dobles(REPO_KREA), \
             mock.patch.object(descargas, "encolar") as encolar, \
             mock.patch.object(descargas, "lanzar_trabajador"), \
             contextlib.redirect_stdout(buf):
            self.mc.descargar_modelo(REPO_KREA, sin_preguntar=True)
        self.assertTrue(buf.getvalue().startswith("No se puede descargar:"), buf.getvalue())
        self.assertIn("componentes", buf.getvalue())
        encolar.assert_not_called()

    def test_el_resumen_de_una_descarga_hf_sale_de_la_ruta_efectiva(self):
        sha = self.info(REPO_MUSICA)["sha"]
        url = f"https://huggingface.co/{REPO_MUSICA}/blob/{sha}/{FRAGMENTO_MUSICA}"
        buf = io.StringIO()
        with self.dobles(REPO_MUSICA), \
             mock.patch.object(descargas, "encolar", return_value={"id": "abc12345"}) as encolar, \
             mock.patch.object(descargas, "lanzar_trabajador"), \
             contextlib.redirect_stdout(buf):
            self.mc.descargar_modelo(url, sin_preguntar=True)
        encolar.assert_called_once()
        entrada, resumen = encolar.call_args[0]
        self.assertEqual(entrada["archivo"], FRAGMENTO_MUSICA)
        self.assertEqual(resumen["que"], f"{REPO_MUSICA} (audio-mlx)")
        self.assertEqual(resumen["destino"], descargas.ruta_visible(rutas.HF_HUB))
        self.assertNotIn(RUTA_DE_VOLUMEN, _texto_sin_raiz_arbol(json.dumps(resumen, ensure_ascii=False)))
        self.assertIn("Descarga en cola (abc12345)", buf.getvalue())


if __name__ == "__main__":
    unittest.main()