"""Pruebas de civitai.py: elección segura de archivo, carpetas por tipo, destino saneado y descarga con
reanudación, verificación SHA-256 y clave que no llega al host redirigido (servidores locales, sin red).

`fixtures/civitai_version_2514310.json` y `civitai_modelo_827184.json` son respuestas reales de la API pública
grabadas sin token (se recortaron `images` y las descripciones).

    cd ~/.local/lib && python3.12 -m unittest discover -s gestor_modelos/pruebas -t.
"""
from __future__ import annotations

import copy
import hashlib
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import civitai, hf, rutas  # noqa: E402
from gestor_modelos.pruebas.test_hf import Servidor, _json, fixture  # noqa: E402

TOKEN = "a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6"
CONTENIDO = bytes(range(256)) * 4096 + b"final"          # ~1 MiB, no vacío


def sha(datos: bytes) -> str:
    return hashlib.sha256(datos).hexdigest()


class TestElegirArchivo(unittest.TestCase):
    def setUp(self):
        self.v = fixture("civitai_version_2514310.json")

    def test_primary_real(self):
        a = civitai.elegir_archivo(self.v)
        self.assertEqual(a["name"], "WAI-Nsfw-Illustrious-16.safetensors")
        self.assertEqual(a["formato"], "safetensors")
        self.assertEqual(a["sha256"], "a5f58eb1c33616c4f06bca55af39876a7b817913cd829caa8acb111b770c85cc")
        self.assertEqual(self.v["files"][0]["hashes"]["SHA256"][:4], "A5F5")      # el original no se toca

    def test_por_id_y_gguf(self):
        otro = copy.deepcopy(self.v["files"][0])
        otro.update({"id": 7, "primary": False, "name": "x.gguf", "metadata": {"format": "GGUF"}})
        self.v["files"].append(otro)
        self.assertEqual(civitai.elegir_archivo(self.v, 7)["formato"], "gguf")
        self.assertEqual(civitai.elegir_archivo(self.v)["id"], 2402203)
        with self.assertRaises(ValueError):
            civitai.elegir_archivo(self.v, 999)

    def test_rechazos_con_motivo(self):
        def con(**cambios):
            v = copy.deepcopy(self.v)
            v["files"][0].update(cambios)
            return v
        casos = [
            (con(metadata={"format": "PickleTensor"}), "formato"),
            (con(metadata={}), "formato"),
            (con(pickleScanResult="Pending"), "pickle"),
            (con(pickleScanResult=None), "pickle"),
            (con(virusScanResult="Danger"), "virus"),
            (con(hashes={"AutoV2": "AAAA"}), "huella"),
            (con(hashes={"SHA256": ""}), "huella"),
            (con(hashes={"SHA256": "zz"}), "huella"),
            ({**self.v, "files": []}, "descargable"),
        ]
        for version, palabra in casos:
            with self.subTest(palabra=palabra):
                with self.assertRaises(ValueError) as cm:
                    civitai.elegir_archivo(version)
                self.assertIn(palabra, str(cm.exception))


class TestDestino(unittest.TestCase):
    def setUp(self):
        self.v = fixture("civitai_version_2514310.json")
        self.a = civitai.elegir_archivo(self.v)

    def test_carpetas_por_tipo(self):
        esperadas = {"Checkpoint": "checkpoints", "LORA": "loras", "LoCon": "loras", "DoRA": "loras", "VAE": "vae",
                     "TextualInversion": "embeddings", "Controlnet": "controlnet", "Upscaler": "upscale_models",
                     "UNet": "diffusion_models", "TextEncoder": "text_encoders", "CLIPVision": "clip_vision"}
        self.assertEqual(civitai.CARPETAS, esperadas)
        for tipo, carpeta in esperadas.items():
            self.assertEqual(civitai.destino(self.v, self.a, tipo).split("/")[-3], carpeta)

    def test_tipos_que_no_son_de_imagen(self):
        for tipo in ("LLM", "Workflows", "Wildcards", "MotionModule", "Other", "", None):
            with self.subTest(tipo=tipo):
                with self.assertRaises(ValueError) as cm:
                    civitai.destino(self.v, self.a, tipo)
                self.assertIn("no es un modelo de imagen", str(cm.exception))

    def test_ruta_real_y_extension(self):
        self.assertEqual(civitai.destino(self.v, self.a, "Checkpoint"),
                         f"{rutas.IMAGEN}/checkpoints/Illustrious/WAI-Nsfw-Illustrious-16.safetensors")
        gguf = {**self.a, "formato": "gguf", "name": "modelo.v1.5.GGUF"}
        self.assertTrue(civitai.destino(self.v, gguf, "UNet").endswith("/diffusion_models/Illustrious/modelo.v1.5.gguf"))

    def test_saneado_contra_rutas_hostiles(self):
        hostil = {**self.a, "name": "../../../etc/pa\x00ss\nwd/..\\x:y?.ckpt"}
        v = {**self.v, "baseModel": "../../Pony/\x07 XL"}
        ruta = civitai.destino(v, hostil, "LORA")
        relativa = os.path.relpath(ruta, rutas.IMAGEN)
        self.assertEqual(len(relativa.split(os.sep)), 3)
        for parte in relativa.split(os.sep):
            self.assertNotIn("..", parte)
            self.assertFalse(parte.startswith("."))
            self.assertFalse(any(ord(c) < 32 for c in parte))
            self.assertNotIn("\\", parte)
        self.assertTrue(ruta.endswith(".safetensors"))
        self.assertEqual(civitai.destino({**self.v, "baseModel": None}, {**self.a, "name": "..."}, "VAE").split("/")[-2:],
                         ["otros", "modelo-2514310.safetensors"])


class TestFicha(unittest.TestCase):
    def test_ficha_con_licencia_y_sin_clave(self):
        v, m = fixture("civitai_version_2514310.json"), fixture("civitai_modelo_827184.json")
        a = civitai.elegir_archivo(v)
        f = civitai.ficha(v, a, m, sha256=a["sha256"], url=v["downloadUrl"])
        self.assertEqual((f["modelo_id"], f["version_id"], f["tipo"], f["baseModel"]), (827184, 2514310, "Checkpoint", "Illustrious"))
        self.assertEqual(f["licencia"], {"allowNoCredit": True, "allowCommercialUse": ["Image", "RentCivit"], "allowDerivatives": True})
        self.assertEqual(f["url"], "https://civitai.com/models/827184?modelVersionId=2514310")
        self.assertEqual(f["trainedWords"], [])
        self.assertNotIn("token", json.dumps(f).lower())
        minima = civitai.ficha(None, None, None, sha256="AB" * 32, url="https://civitai.com/api/download/models/55?fileId=1")
        self.assertEqual((minima["version_id"], minima["sha256"]), (55, "ab" * 32))


class TestApi(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        v, m = fixture("civitai_version_2514310.json"), fixture("civitai_modelo_827184.json")

        def respuestas(ruta, peticion):
            if ruta == "/api/v1/model-versions/2514310":
                return _json(v)
            if ruta == "/api/v1/models/827184":
                return _json(m)
            if ruta == "/api/v1/me":
                if peticion[2].get("authorization") == f"Bearer {TOKEN}":
                    return _json({"id": 12345, "username": "persona", "tier": "free", "status": "active", "email": "x@y.z"})
                return 401, {}, b'{"error":"Unauthorized"}'
            return 404, {}, b'{"error":"Not found"}'
        cls.srv = Servidor(respuestas)
        cls.parches = (
            mock.patch.object(civitai, "BASE", cls.srv.url("/api/v1")),
            # El doble de servidor ocupa el lugar de Civitai: se autoriza como destino de la clave.
            mock.patch.object(civitai, "HOSTS_AUTH", {"127.0.0.1", "localhost"}),
            # Y como nombre cuya dirección (el bucle local) no se comprueba al conectar.
            mock.patch.object(hf, "_hosts_exentos", lambda: frozenset({"localhost"})),
            mock.patch.object(hf, "_redirecciones_exentas", lambda: frozenset({"localhost"})),
        )
        for parche in cls.parches:
            parche.start()

    @classmethod
    def tearDownClass(cls):
        for parche in cls.parches:
            parche.stop()
        cls.srv.cerrar()

    def test_version_y_modelo(self):
        self.assertEqual(civitai.version(2514310)["baseModel"], "Illustrious")
        self.assertEqual(civitai.modelo(827184)["type"], "Checkpoint")
        with self.assertRaises(hf.NoEncontrado):
            civitai.version(1)
        for malo in (0, -3, "5", True):
            with self.assertRaises(ValueError):
                civitai.version(malo)

    def test_me_valida_y_no_devuelve_datos_personales(self):
        r = civitai.me(TOKEN)
        self.assertEqual(r, {"usuario": "persona", "id": 12345, "estado": "active", "nivel": "free"})
        self.assertEqual(self.srv.peticiones[-1][2]["authorization"], f"Bearer {TOKEN}")
        self.assertNotIn(TOKEN, self.srv.peticiones[-1][1])
        with self.assertRaises(ValueError) as cm:
            civitai.me("0" * 32)
        self.assertNotIn("0" * 32, str(cm.exception))
        with self.assertRaises(ValueError):
            civitai.me("")


class TestDescarga(unittest.TestCase):
    """Servidor «civitai» (127.0.0.1) que redirige con 307 a un «R2» en `localhost` con otro puerto."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.imagen = os.path.join(self.tmp.name, "NVME", "imagen")
        os.makedirs(self.imagen)
        self.contenido = CONTENIDO
        self.modo = "normal"
        self.r2 = Servidor(self.sirve_r2, "127.0.0.1")
        self.v, self.m = fixture("civitai_version_2514310.json"), fixture("civitai_modelo_827184.json")
        self.civitai = Servidor(self.sirve_civitai)
        self.addCleanup(self.r2.cerrar)
        self.addCleanup(self.civitai.cerrar)
        for parche in (mock.patch.object(rutas, "NVME", os.path.join(self.tmp.name, "NVME")),
                       mock.patch.object(rutas, "IMAGEN", self.imagen),
                       mock.patch.object(civitai, "HOSTS_AUTH", {"127.0.0.1", "localhost"}),
                       # El «R2» en `localhost` es el bucle local: su par no se comprueba.
                       mock.patch.object(hf, "_hosts_exentos", lambda: frozenset({"localhost"})),
                       mock.patch.object(hf, "_redirecciones_exentas", lambda: frozenset({"localhost"})),
                       mock.patch.object(civitai, "BASE", self.civitai.url("/api/v1"))):
            parche.start()
            self.addCleanup(parche.stop)
        self.destino = os.path.join(self.imagen, "checkpoints", "Illustrious", "modelo.safetensors")

    def sirve_civitai(self, ruta, peticion):
        if ruta == "/api/v1/model-versions/2514310":
            return _json(self.v)
        if ruta == "/api/v1/models/827184":
            return _json(self.m)
        if ruta.startswith("/api/v1/"):
            return 404, {}, b'{"error":"no existe"}'
        return 307, {"Location": self.r2.url("/blob?X-Amz-Signature=FIRMA", host="localhost")}, b""

    def sirve_r2(self, ruta, peticion):
        datos = self.contenido
        rango = peticion[2].get("range")
        if self.modo == "html":
            return 200, {"Content-Type": "text/html"}, b"<html>inicia sesion</html>"
        if self.modo == "truncado":
            return 200, {"Content-Type": "application/octet-stream", "Content-Length": str(len(datos))}, datos[: len(datos) // 2]
        if self.modo == "sin_rango":
            return 200, {"Content-Type": "application/octet-stream"}, datos
        if self.modo == "ya_completo" and rango:
            return 416, {"Content-Range": f"bytes */{len(datos)}"}, b""
        if rango:
            inicio = int(rango.split("=")[1].split("-")[0])
            return 206, {"Content-Type": "application/octet-stream",
                         "Content-Range": f"bytes {inicio}-{len(datos) - 1}/{len(datos)}"}, datos[inicio:]
        return 200, {"Content-Type": "application/octet-stream"}, datos

    def url(self) -> str:
        return self.civitai.url("/api/download/models/2514310")

    def test_raiz_de_imagenes_todavia_inexistente(self):
        """Regresión: con la carpeta de imágenes sin crear, el destino se rechazaba como «fuera»."""
        os.rmdir(self.imagen)
        ruta = civitai.descargar(self.url(), self.destino, sha(self.contenido), None)
        self.assertEqual(ruta, self.destino)
        self.assertTrue(os.path.isfile(self.destino))

    def test_descarga_verifica_renombra_y_la_clave_no_llega_al_r2(self):
        avisos = []
        ruta = civitai.descargar(self.url(), self.destino, sha(self.contenido).upper(), TOKEN,
                                 al_progreso=lambda n, t: avisos.append((n, t)))
        self.assertEqual(ruta, self.destino)
        with open(self.destino, "rb") as f:
            self.assertEqual(f.read(), self.contenido)
        self.assertFalse(os.path.exists(self.destino + ".part"))
        self.assertEqual(self.civitai.peticiones[0][2].get("authorization"), f"Bearer {TOKEN}")
        self.assertNotIn("authorization", self.r2.peticiones[0][2])
        self.assertNotIn(TOKEN, self.civitai.peticiones[0][1] + self.r2.peticiones[0][1])
        self.assertEqual(avisos[-1], (len(self.contenido), len(self.contenido)))
        with open(self.destino + ".civitai.json", encoding="utf-8") as f:
            ficha = f.read()
        self.assertNotIn(TOKEN, ficha)
        self.assertEqual(json.loads(ficha)["version_id"], 2514310)
        self.assertEqual(json.loads(ficha)["sha256"], sha(self.contenido))

    def test_la_ficha_se_completa_sola_con_la_firma_del_contrato(self):
        """Los demás módulos llaman `descargar(url, destino, sha256, token, al_progreso)` sin más argumentos."""
        civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN, None)
        with open(self.destino + ".civitai.json", encoding="utf-8") as f:
            ficha = json.load(f)
        self.assertEqual((ficha["nombre"], ficha["tipo"], ficha["baseModel"]), ("WAI-illustrious-SDXL", "Checkpoint", "Illustrious"))
        self.assertEqual(ficha["licencia"], {"allowNoCredit": True, "allowCommercialUse": ["Image", "RentCivit"], "allowDerivatives": True})
        self.assertEqual((ficha["modelo_id"], ficha["version_id"]), (827184, 2514310))
        self.assertEqual(ficha["url"], "https://civitai.com/models/827184?modelVersionId=2514310")
        metadatos = [p for p in self.civitai.peticiones if p[1].startswith("/api/v1/")]
        self.assertEqual(len(metadatos), 2)
        self.assertTrue(all(p[2].get("authorization") == f"Bearer {TOKEN}" for p in metadatos))
        self.assertNotIn(TOKEN, json.dumps(ficha))

    def test_metadatos_con_el_archivo_cuyo_sha_coincide(self):
        v, a, m = civitai._metadatos(self.url(), self.v["files"][0]["hashes"]["SHA256"].lower(), None)
        self.assertEqual((a["name"], a["formato"], m["id"]), ("WAI-Nsfw-Illustrious-16.safetensors", "safetensors", 827184))

    def test_si_falla_la_consulta_de_metadatos_el_archivo_se_conserva(self):
        with mock.patch.object(civitai, "BASE", self.civitai.url("/api/v1/inexistente")):
            ruta = civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN)
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), self.contenido)
        with open(self.destino + ".civitai.json", encoding="utf-8") as f:
            ficha = json.load(f)
        self.assertEqual((ficha["version_id"], ficha["sha256"], ficha["nombre"]), (2514310, sha(self.contenido), None))

    def test_la_ficha_usa_la_version_y_el_modelo_si_se_dan(self):
        v, m = fixture("civitai_version_2514310.json"), fixture("civitai_modelo_827184.json")
        a = civitai.elegir_archivo(v)
        civitai.descargar(self.url(), self.destino, sha(self.contenido), None, version=v, archivo=a, modelo=m)
        with open(self.destino + ".civitai.json", encoding="utf-8") as f:
            ficha = json.load(f)
        self.assertEqual((ficha["baseModel"], ficha["tipo"], ficha["licencia"]["allowDerivatives"]), ("Illustrious", "Checkpoint", True))

    def test_la_clave_no_se_envia_a_un_host_que_no_es_civitai(self):
        # El doble es local: lo autorizo como destino de la redirección, pero NO de la clave. El
        # rechazo de destinos privados se prueba aparte en test_hf y test_app_despacho.
        real = hf.rutas.destino_publico
        local = lambda url, permitidos=(): True if "localhost" in url else real(url, permitidos)
        with (
            mock.patch.object(civitai, "HOSTS_AUTH", {"civitai.com"}),
            mock.patch.object(hf.rutas, "destino_publico", local),
        ):
            civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN)
        self.assertNotIn("authorization", self.civitai.peticiones[0][2])

    def test_reanuda_un_part_con_range(self):
        os.makedirs(os.path.dirname(self.destino))
        corte = 300_000
        with open(self.destino + ".part", "wb") as f:
            f.write(self.contenido[:corte])
        civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN)
        self.assertEqual(self.civitai.peticiones[0][2].get("range"), f"bytes={corte}-")
        self.assertEqual(self.r2.peticiones[0][2].get("range"), f"bytes={corte}-")      # el Range sobrevive a la redirección
        with open(self.destino, "rb") as f:
            self.assertEqual(f.read(), self.contenido)

    def test_servidor_que_ignora_el_rango_reinicia_el_part(self):
        self.modo = "sin_rango"
        os.makedirs(os.path.dirname(self.destino))
        with open(self.destino + ".part", "wb") as f:
            f.write(b"basura-previa")
        civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN)
        with open(self.destino, "rb") as f:
            self.assertEqual(f.read(), self.contenido)

    def test_part_ya_completo_responde_416_y_se_acepta(self):
        self.modo = "ya_completo"
        os.makedirs(os.path.dirname(self.destino))
        with open(self.destino + ".part", "wb") as f:
            f.write(self.contenido)
        civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN)
        with open(self.destino, "rb") as f:
            self.assertEqual(f.read(), self.contenido)

    def test_sha_distinto_borra_solo_su_part_y_no_deja_el_archivo(self):
        os.makedirs(os.path.dirname(self.destino))
        ajeno = os.path.join(os.path.dirname(self.destino), "otro.safetensors.part")
        with open(ajeno, "wb") as f:
            f.write(b"de otra descarga")
        with self.assertRaises(hf.ErrorIntegridad):
            civitai.descargar(self.url(), self.destino, "0" * 64, TOKEN)
        self.assertFalse(os.path.exists(self.destino))
        self.assertFalse(os.path.exists(self.destino + ".part"))
        self.assertFalse(os.path.exists(self.destino + ".civitai.json"))
        self.assertTrue(os.path.exists(ajeno))

    def test_corte_a_mitad_deja_el_part_para_reanudar(self):
        self.modo = "truncado"
        with self.assertRaises(civitai.ErrorCivitai):
            civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN)
        self.assertFalse(os.path.exists(self.destino))
        self.assertEqual(os.path.getsize(self.destino + ".part"), len(self.contenido) // 2)

    def test_pagina_html_en_vez_del_archivo(self):
        self.modo = "html"
        with self.assertRaises(civitai.ErrorCivitai) as cm:
            civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN)
        self.assertIn("página", str(cm.exception))
        self.assertFalse(os.path.exists(self.destino + ".part"))

    def test_cancelacion_conserva_el_part(self):
        with mock.patch.object(civitai, "BLOQUE", 65536):
            with self.assertRaises(hf.Cancelado):
                civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN, al_progreso=lambda n, t: True)
        self.assertTrue(os.path.getsize(self.destino + ".part") > 0)
        self.assertFalse(os.path.exists(self.destino))

    def test_destino_existente_solo_se_omite_con_el_mismo_sha(self):
        civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN)
        n = len(self.civitai.peticiones)
        civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN)
        self.assertEqual(len(self.civitai.peticiones), n)
        with self.assertRaises(ValueError):
            civitai.descargar(self.url(), self.destino, "1" * 64, TOKEN)
        with open(self.destino, "rb") as f:
            self.assertEqual(f.read(), self.contenido)

    def test_validaciones_previas(self):
        with self.assertRaises(ValueError):
            civitai.descargar(self.url(), self.destino, "", TOKEN)                           # sin hash no se descarga
        with self.assertRaises(ValueError):
            civitai.descargar(self.url(), os.path.join(self.tmp.name, "fuera.safetensors"), sha(b"x"), TOKEN)
        with self.assertRaises(ValueError):
            civitai.descargar(self.url(), os.path.join(self.imagen, "..", "fuera.safetensors"), sha(b"x"), TOKEN)
        with self.assertRaises(ValueError):
            civitai.descargar("file:///etc/passwd", self.destino, sha(b"x"), TOKEN)
        with self.assertRaises(ValueError):
            civitai.descargar("http://ejemplo.com/a", self.destino, sha(b"x"), TOKEN)         # solo https (o bucle local)
        with self.assertRaises(ValueError):
            civitai.descargar(self.url(), self.destino, sha(b"x"), "mal token\n")

    def test_sin_nvme_no_descarga(self):
        with mock.patch.object(rutas, "NVME", os.path.join(self.tmp.name, "no-montado")):
            with self.assertRaises(rutas.SinNvme):
                civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN)
        self.assertEqual(self.civitai.peticiones, [])

    def test_symlink_de_destino_que_escapa_se_rechaza(self):
        fuera = os.path.join(self.tmp.name, "fuera")
        os.makedirs(fuera)
        os.symlink(fuera, os.path.join(self.imagen, "checkpoints"))
        with self.assertRaises(ValueError):
            civitai.descargar(self.url(), self.destino, sha(self.contenido), TOKEN)
        self.assertEqual(os.listdir(fuera), [])


if __name__ == "__main__":
    unittest.main()
