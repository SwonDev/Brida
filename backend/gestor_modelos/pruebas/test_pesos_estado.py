"""Cada forma que puede tener un modelo en el disco, con su respuesta exacta. Las mismas que comprueba Rust."""
from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2]))
from gestor_modelos import pesos_estado, rutas  # noqa: E402
from gestor_modelos.pruebas import casos_deteccion as banco  # noqa: E402

CASOS = json.loads(banco.JSON.read_text(encoding="utf-8"))


class PesosEstadoTests(unittest.TestCase):
    def disco(self, caso: dict) -> str:
        carpeta = tempfile.TemporaryDirectory()
        self.addCleanup(carpeta.cleanup)
        raiz = os.path.realpath(carpeta.name)
        banco.montar(raiz, caso["disco"])
        self.addCleanup(banco.abrir, raiz, caso["disco"])
        return raiz

    def test_el_banco_guardado_es_el_que_se_describe(self):
        self.assertEqual(banco.JSON.read_text(encoding="utf-8"), banco.documento())

    def test_cada_caso_tiene_su_respuesta(self):
        for caso in CASOS:
            raiz = self.disco(caso)
            for p in caso["preguntas"]:
                with self.subTest(caso=caso["nombre"], pregunta=p):
                    if "modelo" in p:
                        self.assertEqual(pesos_estado.modelo(os.path.join(raiz, p["modelo"])), p["estado"])
                    else:
                        carpetas = [os.path.join(raiz, c) for c in p["repositorio"]]
                        self.assertEqual(pesos_estado.repositorio(carpetas), (p["estado"], p["papel"]))

    def test_un_disco_que_no_esta_no_es_un_modelo_sin_instalar(self):
        with mock.patch.object(rutas, "volumen_caido", return_value="el disco no está conectado"):
            self.assertEqual(pesos_estado.modelo("/Volumes/no-esta/uno.gguf"), "no_se_sabe")
            self.assertEqual(pesos_estado.carpeta("/Volumes/no-esta/dos"), "no_se_sabe")
            self.assertEqual(pesos_estado.repositorio(["/Volumes/no-esta/hub/models--a--b/snapshots/c"]), ("no_se_sabe", None))

    def test_un_disco_que_se_va_a_mitad_no_borra_el_modelo(self):
        caso = next(c for c in CASOS if c["nombre"] == "safetensors con su índice")
        carpeta = os.path.join(self.disco(caso), caso["preguntas"][1]["modelo"])
        abrir, veces = open, []

        def se_va(ruta, *a, **k):
            if str(ruta).endswith(".safetensors"):
                veces.append(ruta)
                if len(veces) == 2:
                    raise OSError(5, "Input/output error")
            return abrir(ruta, *a, **k)

        pesos_estado._recordado.cache_clear()
        with mock.patch("builtins.open", se_va):
            self.assertEqual(pesos_estado.modelo(carpeta), "no_se_sabe")
        self.assertEqual(pesos_estado.modelo(carpeta), "instalado")   # al volver no queda nada dudoso recordado

    def test_un_archivo_reescrito_con_la_fecha_puesta_atras_se_vuelve_a_mirar(self):
        with tempfile.TemporaryDirectory() as tmp:
            ruta = os.path.join(os.path.realpath(tmp), "modelo.gguf")
            bueno = banco.gguf()
            Path(ruta).write_bytes(bueno)
            antes = os.stat(ruta)
            self.assertEqual(pesos_estado.modelo(ruta), "instalado")
            Path(ruta).write_bytes(b"NOPE" + bueno[4:])   # mismo tamaño, ya no es un GGUF
            os.utime(ruta, ns=(antes.st_atime_ns, antes.st_mtime_ns))   # el reloj vuelve a la fecha anterior
            self.assertEqual(pesos_estado.modelo(ruta), "danado")


if __name__ == "__main__":
    unittest.main()
