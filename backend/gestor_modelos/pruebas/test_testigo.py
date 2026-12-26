"""El testigo mira por su cuenta: no usa nada de Brida, y aun así llega a lo mismo que ella en cada forma de disco."""
from __future__ import annotations

import ast
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

sys.path.insert(0, os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2]))
from gestor_modelos import testigo  # noqa: E402
from gestor_modelos.pruebas import casos_deteccion as banco  # noqa: E402

CASOS = json.loads(banco.JSON.read_text(encoding="utf-8"))
# Preguntas que el testigo no tiene cómo contestar igual, y por qué. Ninguna más.
NO_LAS_VE = {
    "un tensor más nuevo que Brida, con el tamaño que publica su repositorio": "no compara tamaños con el listado",
    "un archivo con otro tamaño que el publicado": "no compara tamaños con el listado",
    "un modelo de imagen con sus componentes": "no sabe qué componentes lleva",
    "a un modelo de imagen le falta un componente": "no sabe qué componentes lleva",
    "una descarga cortada antes del primer archivo de pesos": "lo dice de la biblioteca entera, no de una carpeta",
    "un modelo a medias que trae dentro otro entero": "mira cada carpeta por separado",
    "una carpeta sin permiso": "lo dice de la biblioteca entera", "enlaces que dan vueltas": "para él no hay archivo",
    "un archivo sin permiso": "", "una copia que no se deja leer y otra entera": "lo dice de la biblioteca entera",
}


class TestigoTests(unittest.TestCase):
    def carpeta(self) -> str:
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        return os.path.realpath(t.name)

    def disco(self, caso: dict) -> str:
        raiz = self.carpeta()
        banco.montar(raiz, caso["disco"])
        self.addCleanup(banco.abrir, raiz, caso["disco"])
        return raiz

    def test_no_usa_nada_de_brida(self):
        arbol = ast.parse(Path(testigo.__file__).read_text(encoding="utf-8"))
        usa = {n.name.split(".")[0] for x in ast.walk(arbol) if isinstance(x, ast.Import) for n in x.names}
        usa |= {(x.module or ".").split(".")[0] if not x.level else "." for x in ast.walk(arbol) if isinstance(x, ast.ImportFrom)}
        self.assertLessEqual(usa, set(sys.stdlib_module_names))

    def test_llega_a_lo_mismo_por_su_camino(self):
        comparadas = 0
        for caso in CASOS:
            raiz = self.disco(caso)
            if caso["nombre"] in NO_LAS_VE:
                continue
            for p in caso["preguntas"]:
                with self.subTest(caso=caso["nombre"], pregunta=p):
                    if "modelo" in p:
                        self.assertEqual(testigo.mirar_ruta(os.path.join(raiz, p["modelo"]))["estado"], p["estado"])
                    else:
                        vistos = [c for r in p["repositorio"] for c in testigo.recorrer(os.path.join(raiz, r))["conjuntos"]]
                        self.assertEqual(testigo.resumir(vistos), p["estado"])
                    comparadas += 1
        self.assertGreater(comparadas, 45)

    def test_un_modelo_de_imagen_suelto_esta_entero_para_los_dos(self):
        """Sin `config.json`, lo que lo hace un modelo es su carpeta. Darlo por ausente pedía bajar otra vez uno que está bien."""
        from gestor_modelos import pesos_estado
        for carpeta, estado in (("diffusion_models", "instalado"), ("split_files/diffusion_models", "instalado"), ("checkpoints", "instalado"),
                                ("vae", "no_instalado")):
            with self.subTest(carpeta), tempfile.TemporaryDirectory() as raiz:
                os.makedirs(os.path.join(raiz, carpeta))
                with open(os.path.join(raiz, carpeta, "krea.safetensors"), "wb") as f:
                    f.write(banco.safetensors())
                self.assertEqual(testigo.resumir(testigo.recorrer(raiz)["conjuntos"]), estado)
                self.assertEqual(pesos_estado.repositorio([raiz])[1] == pesos_estado.MODELO, estado == "instalado")

    def test_la_cuantizacion_sale_de_la_cabecera_aunque_el_nombre_mienta(self):
        raiz = self.carpeta()
        Path(raiz, "Q8_0.gguf").write_bytes(banco.gguf(tipo_archivo=12))
        conjunto = testigo.mirar_carpeta(raiz, ["Q8_0.gguf"])[0]
        self.assertEqual(conjunto["cuantizacion"], "Q3_K_M")

    def test_un_proceso_que_acepta_y_no_responde_no_cuenta_como_servidor_encendido(self):
        servidor = socket.socket()
        servidor.bind(("127.0.0.1", 0))
        servidor.listen()
        self.addCleanup(servidor.close)
        aceptado = threading.Event()

        def colgado():
            conexion, _ = servidor.accept()
            aceptado.set()
            conexion.recv(4096)
            threading.Event().wait(0.5)
            conexion.close()

        hilo = threading.Thread(target=colgado, daemon=True)
        hilo.start()
        self.assertFalse(testigo.responde(servidor.getsockname()[1], plazo=0.1))
        self.assertTrue(aceptado.wait(1), "el proceso sintético debe aceptar la conexión")

    def test_un_disco_que_no_contesta_no_lo_deja_parado_ni_pasa_por_vacio(self):
        tubo = os.path.join(self.carpeta(), "hub", "models--a--b", "snapshots", "c", "config.json")
        os.makedirs(os.path.dirname(tubo))
        Path(os.path.dirname(tubo), "model.safetensors").write_bytes(banco.safetensors())
        os.mkfifo(tubo)   # abrirlo espera a quien escriba: como un disco de red caído
        antes = time.monotonic()
        visto = testigo.mirar_modelos([tubo.partition("/models--")[0], self.carpeta()], plazo=2)
        self.assertLess(time.monotonic() - antes, 10)
        self.assertEqual([b["estado"] for b in visto], ["no_contesta", "mirada"])

    def test_ollama_se_lee_de_sus_manifiestos(self):
        raiz = self.carpeta()
        for nombre, capa in (("entero", "aa"), ("cortado", "bb")):
            m = Path(raiz, "manifests", "registry.ollama.ai", "library", nombre, "8b")
            m.parent.mkdir(parents=True)
            m.write_text(json.dumps({"layers": [{"digest": f"sha256:{capa}", "size": 4}]}))
        Path(raiz, "blobs").mkdir()
        Path(raiz, "blobs", "sha256-aa").write_bytes(b"GGUF")
        Path(raiz, "blobs", "sha256-bb").write_bytes(b"GG")
        self.assertEqual({m["nombre"]: m["estado"] for m in testigo.mirar_ollama(raiz)}, {"entero:8b": "instalado", "cortado:8b": "a_medias"})

    def test_las_bibliotecas_salen_de_lo_que_eligio_la_persona_esten_o_no(self):
        casa = self.carpeta()
        config = Path(casa, ".config", "brida")
        config.mkdir(parents=True)
        config.joinpath("raices.json").write_text(json.dumps({"nvme": "/Volumes/Rapido/AI", "hf_hub": "/Volumes/Rapido/hub"}))
        config.joinpath("almacenamiento.json").write_text(json.dumps({"adicionales": [{"bibliotecas": [{"raiz": "/Volumes/Viejo/AI"}]}]}))
        Path(casa, ".lmstudio").mkdir()
        Path(casa, ".lmstudio", "settings.json").write_text(json.dumps({"downloadsFolder": "/Volumes/LM/modelos"}))
        lista = testigo.bibliotecas(casa)
        for esperada in ("/Volumes/Rapido/hub", "/Volumes/Rapido/AI/models", "/Volumes/Viejo/AI/huggingface/hub", "/Volumes/LM/modelos",
                         f"{casa}/.cache/huggingface/hub", f"{casa}/.ollama/models"):
            self.assertIn(esperada, lista)

    def _programa(self, texto: str) -> str:
        ruta = os.path.join(self.carpeta(), "motor", "motor")
        os.makedirs(os.path.dirname(ruta))
        subprocess.run(["/usr/bin/xcrun", "clang", "-x", "c", "-", "-o", ruta], input=texto, text=True, check=True, timeout=120)
        return ruta

    @unittest.skipUnless(os.path.exists("/usr/bin/xcrun") and subprocess.run(["/usr/bin/xcrun", "-f", "clang"], capture_output=True).returncode == 0,
                         "hace falta el compilador de Apple")
    def test_un_motor_dice_su_version_y_uno_roto_no_arranca(self):
        bueno = self._programa('#include <stdio.h>\nint main(){puts("motor v3.2.1 (fast)");return 0;}')
        self.assertEqual(testigo.preguntar_version(bueno), {"arranca": True, "dice": "3.2.1"})
        llama = self._programa('#include <stdio.h>\nint main(){fputs("version: 1.2.0-dev (build 13718, commit x)\\n",stderr);return 0;}')
        self.assertEqual(testigo.preguntar_version(llama), {"arranca": True, "dice": "b13718"})
        self.assertEqual(testigo.preguntar_version(self._programa("#include <stdlib.h>\nint main(){abort();}")), {"arranca": False, "dice": None})
        curioso = self._programa('#include <stdio.h>\nint main(){FILE*f=fopen("%s","r");if(f&&fgetc(f)>=0)puts("v6.6.6");else puts("v1.0.0");}'
                                 % os.path.join(os.path.expanduser("~"), ".secreto"))
        Path(os.path.expanduser("~"), ".secreto").write_text("clave")
        self.addCleanup(os.unlink, os.path.join(os.path.expanduser("~"), ".secreto"))
        self.assertEqual(testigo.preguntar_version(curioso)["dice"], "1.0.0")   # no puede leer la casa de la persona

    def test_un_motor_de_python_sin_su_interprete_no_arranca(self):
        bin_ = Path(self.carpeta(), ".venv", "bin")
        paquete = bin_.parent / "lib" / "python3.13" / "site-packages" / "mi_motor-2.4.0.dist-info"
        bin_.mkdir(parents=True)
        paquete.mkdir(parents=True)
        (bin_ / "mi-motor").write_text("#!/no/esta/python\n")
        self.assertEqual(testigo.preguntar_version(str(bin_ / "mi-motor")), {"arranca": False, "dice": "2.4.0"})
        (bin_ / "mi-motor").write_text("#!/bin/sh\n")
        self.assertEqual(testigo.preguntar_version(str(bin_ / "mi-motor")), {"arranca": None, "dice": "2.4.0"})
        self.assertEqual(testigo.preguntar_version(str(bin_ / "nada")), {"arranca": False, "dice": None})


if __name__ == "__main__":
    unittest.main()
