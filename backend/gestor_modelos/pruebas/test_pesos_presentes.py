# portabilidad: fixture sintético — rutas y repositorios inventados en una carpeta temporal
"""Tener el motor no es tener el modelo: `instalado` solo es cierto con todos sus pesos en alguna biblioteca."""
import json
import os
import tempfile
import unittest
from unittest import mock

from gestor_modelos import bibliotecas, estado_sistema, motores, pesos_presentes
from gestor_modelos.pruebas import _parches_motores as parches_motores, casos_deteccion as banco

REV = "a" * 40


class TestPesosPresentes(unittest.TestCase):
    def setUp(self):
        carpeta = tempfile.TemporaryDirectory()
        self.addCleanup(carpeta.cleanup)
        self.base = os.path.realpath(carpeta.name)
        self.hubs = [os.path.join(self.base, "actual"), os.path.join(self.base, "anterior")]
        self.registro = {}
        for parche in (mock.patch.object(bibliotecas, "hubs", lambda: self.hubs),
                       parches_motores.parchear(motores, "instalado", lambda ident: True)):
            parche.start()
            self.addCleanup(parche.stop)

    def escribe(self, ruta, contenido=None):
        """Sin contenido, unos pesos enteros de verdad."""
        if contenido is None:
            contenido = banco.gguf() if ruta.endswith(".gguf") else banco.safetensors()
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(contenido)
        return ruta

    def copia(self, repo, archivo="model.safetensors", hub=0, contenido=None):
        return self.escribe(os.path.join(self.hubs[hub], "models--" + repo.replace("/", "--"), "snapshots", REV, archivo), contenido)

    def filas(self, catalogo=None):
        return {f["id"]: f["instalado"] for f in estado_sistema.modelos_servicio(
            registro=lambda: self.registro, catalogo=lambda: catalogo or {}, recursos=[], plantillas={},
            pedir=lambda url: {"status": self.salud}, proceso=lambda srv: None)}

    salud = "parado"

    def test_motor_con_lista_cerrada(self):
        self.registro["voz"] = {
            "gestion": "registro",
            "pesos": [{"repo": "org/voz", "commit": REV, "archivos": [{"ruta": "config.json", "bytes": 2},
                                                                     {"ruta": "model.safetensors", "bytes": len(banco.safetensors())}]}],
            "modelos_conocidos": [{"id": "voz-4b", "repo": "org/voz", "modalidad": "audio_voz"}]}
        self.assertEqual(self.filas(), {}, "el motor está; el modelo, no")
        self.copia("org/voz", "config.json", hub=1, contenido=b"{}")
        self.copia("org/voz", hub=1, contenido=b"pe")
        self.assertEqual(self.filas(), {}, "a medias")
        self.copia("org/voz", hub=1)
        self.assertEqual(self.filas(), {"voz-4b": True}, "vale cualquier biblioteca")

    def test_bloque_del_catalogo_acepta_el_tamano_de_mlx_vlm(self):
        bloque = {"repo": "org/vlm", "commit": REV,
                  "archivos": [{"ruta": "model.safetensors", "sha256": "", "tam": len(banco.safetensors())}]}
        self.copia("org/vlm")
        self.assertTrue(pesos_presentes.del_bloque(bloque))

    def test_bloque_y_servicio_rechazan_carpetas_que_fingen_pesos(self):
        carpeta = os.path.join(self.hubs[0], "models--org--vlm", "snapshots", REV, "model.safetensors")
        os.makedirs(carpeta)
        bloque = {"repo": "org/vlm", "commit": REV,
                  "archivos": [{"ruta": "model.safetensors", "bytes": os.stat(carpeta).st_size}]}
        self.assertFalse(pesos_presentes.del_bloque(bloque), "una carpeta no es un archivo de pesos")
        suelto = os.path.join(self.base, "suelto")
        os.makedirs(os.path.join(suelto, "model.safetensors"))
        self.assertFalse(pesos_presentes.del_catalogo({"ruta": suelto}), "ni en una carpeta de servicio")

    def test_servicio_con_carpeta_o_en_la_cache(self):
        self.registro["decide"] = {"gestion": "servicio", "modalidades": ["decision"],
                                   "modelo": {"id": "decide", "repo": "org/decide", "ruta": "~/modelos/decide"}}
        with mock.patch.dict(os.environ, {"HOME": self.base}):
            self.assertEqual(self.filas(), {"decide": False})
            self.copia("org/decide", "config.json", hub=1, contenido=b'{"model_type": "decide"}')
            en_cache = self.copia("org/decide", hub=1)
            self.assertEqual(self.filas(), {"decide": True}, "ya no está donde dice, pero sí en la caché")
            os.unlink(en_cache)
            self.escribe(os.path.join(self.base, "modelos", "decide", "model.safetensors"))
            self.assertEqual(self.filas(), {"decide": False}, "unos pesos sin su configuración no se pueden cargar")
            self.escribe(os.path.join(self.base, "modelos", "decide", "config.json"), b'{"model_type": "decide"}')
            self.assertEqual(self.filas(), {"decide": True})

    def test_servicio_en_marcha_los_tiene_donde_sea(self):
        self.registro["vector"] = {"gestion": "servicio", "servicio": {"url": "http://127.0.0.1:1", "salud": "/health"},
                                   "modelo": {"id": "vector", "repo": "org/vector", "pesos": "org/vector-mlx"}}
        self.assertEqual(self.filas(), {"vector": False})
        self.salud = "ok"
        self.assertEqual(self.filas(), {"vector": True})

    def test_catalogo(self):
        partes = [self.escribe(os.path.join(self.base, f"m-0000{n}-of-00002.gguf"), banco.gguf(trozo=(n - 1, 2))) for n in (1, 2)]
        catalogo = {"partido": {"motor": "llamacpp", "ruta": partes[0]}, "ollama": {"motor": "ollama", "modelo_ollama": "x:1"},
                    "otro-motor": {"motor": "llamacpp", "ruta": partes[0],
                                   "motores": {"llamacpp": {"ruta": os.path.join(self.base, "no-esta.gguf")}}}}
        for motor in ("llamacpp", "ollama"):
            self.registro[motor] = {"gestion": "registro"}
        self.assertEqual(self.filas(catalogo), {"partido": True, "ollama": True, "otro-motor": False})
        os.unlink(partes[1])
        self.assertFalse(self.filas(catalogo)["partido"], "le falta una parte")

    def test_un_disco_que_no_contesta_no_desinstala_nada(self):
        """Ni sí ni no: `null`, que la app enseña como «sin comprobar»."""
        self.registro["llamacpp"] = {"gestion": "registro"}
        self.registro["decide"] = {"gestion": "servicio", "modelo": {"id": "decide", "repo": "org/decide", "ruta": "/Volumes/X/decide"}}
        catalogo = {"chat": {"motor": "llamacpp", "ruta": "/Volumes/X/chat.gguf"}}
        with mock.patch.object(pesos_presentes.rutas, "volumen_caido", return_value="no está conectado"):
            self.assertEqual(self.filas(catalogo), {"chat": None, "decide": None})
        catalogo["chat"]["ruta"] = self.registro["decide"]["modelo"]["ruta"] = os.path.join(self.base, "no-esta")
        self.assertEqual(self.filas(catalogo), {"chat": False, "decide": False})

    def test_un_repositorio_con_indice_necesita_todas_sus_partes(self):
        self.copia("org/m", "model.safetensors.index.json",
                   contenido=json.dumps({"weight_map": {"a": "uno.safetensors", "b": "dos.safetensors"}}).encode())
        self.copia("org/m", "config.json", contenido=b'{"model_type": "x"}')
        self.copia("org/m", "uno.safetensors")
        self.assertFalse(pesos_presentes.del_repositorio("org/m"))
        self.copia("org/m", "dos.safetensors")
        self.assertTrue(pesos_presentes.del_repositorio("org/m"))


if __name__ == "__main__":
    unittest.main()
