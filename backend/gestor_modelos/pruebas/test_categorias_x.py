# portabilidad: fixture sintético — publicaciones de X inventadas
"""Las categorías de lo guardado de X: qué entra en cada una y cómo las cambia el Asistente."""
from __future__ import annotations

import io
import json
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import app_api, categorias_x, guardados_x, rutas   # noqa: E402

CASOS = json.loads((Path(__file__).parent / "fixtures" / "categorias_x.json").read_text("utf-8"))


def elemento(n: int, texto: str, enlaces=(), autor="uno") -> dict:
    return {"id": f"{n}", "coleccion": "Guardados", "respuestas": [], "marcador": None,
            "procedencia": {"origen": "marcadorX", "capturadaEn": 1_790_000_000 + n},
            "raiz": {"usuario": autor, "identificador": f"{n}", "urlCanonica": f"https://x.com/{autor}/status/{n}", "texto": texto,
                     "medios": [], "enlaces": [{"url": e, "acortado": False} for e in enlaces]}}


class CategoriasTests(unittest.TestCase):
    def setUp(self):
        carpeta = tempfile.TemporaryDirectory()
        self.addCleanup(carpeta.cleanup)
        self.guardados = Path(carpeta.name) / "guardados.json"
        self.archivo = self.guardados.parent / "categorias.json"
        parche = mock.patch.object(rutas, "guardados_x", lambda: str(self.guardados))
        parche.start()
        self.addCleanup(parche.stop)
        self.guardados.write_text(json.dumps({"version": 6, "elementos": [
            elemento(n, c["texto"], c["enlaces"], c["autor"]) for n, c in enumerate(CASOS["casos"], 1)]}), "utf-8")

    def guardar(self, **entrada) -> dict:
        return app_api.despachar(["x-guardados", "categoria", "--json-stdin"],
                                 io.StringIO(json.dumps({"version_contrato": 1, **entrada})))

    def reparto(self) -> list[list[str]]:
        filas = guardados_x.consultar({"limite": 100})["guardados"]
        return [f["categorias"] for f in sorted(filas, key=lambda f: int(f["id"]))]

    def test_cada_publicacion_cae_donde_dice_la_tabla_que_comparte_con_la_app(self):
        self.assertEqual(self.guardar(**CASOS["propia"])["estado"], "ok")
        self.assertEqual(self.reparto(), [c["en"] for c in CASOS["casos"]])

    def test_el_asistente_crea_anade_y_no_quita(self):
        primera = self.guardar(nombre="Salud", pistas=["donate blood"])
        self.assertEqual((primera["estado"], primera["nueva"], primera["coincidencias"]), ("ok", True, 1))
        self.assertEqual(stat.S_IMODE(self.archivo.stat().st_mode), 0o600)
        segunda = self.guardar(nombre="salud", enlaces=["https://x.com/uno/status/7"])
        self.assertEqual((segunda["nueva"], segunda["pistas"], segunda["coincidencias"]), (False, ["donate blood"], 2))
        self.assertEqual([c["nombre"] for c in categorias_x.leer(str(self.archivo))], [*(nombre for _, nombre, _ in categorias_x.DE_SERIE), "Salud"])
        self.assertEqual(guardados_x.consultar({"texto": "salud"})["coincidencias"], 2)

    def test_lo_quitado_a_mano_manda_y_volver_a_pedirlo_lo_devuelve(self):
        categorias = categorias_x.leer(str(self.archivo))
        categorias[0]["excluidas"] = ["1"]
        self.archivo.write_text(json.dumps({"version": 1, "categorias": categorias}), "utf-8")
        self.assertNotIn("Blood", self.reparto()[0])
        self.guardar(nombre="Blood", enlaces=["https://x.com/uno/status/1"])
        self.assertIn("Blood", self.reparto()[0])

    def test_lo_que_no_vale_no_toca_el_archivo(self):
        for entrada in ({"nombre": "  "}, {"nombre": "x" * 41}, {"nombre": "A", "enlaces": ["https://x.com/uno/status/999"]},
                        {"nombre": "A", "enlaces": ["https://x.com/uno"]}, {"nombre": "A", "pistas": "b"}, {"nombre": "A", "otro": 1}):
            with self.subTest(entrada=entrada):
                self.assertEqual(self.guardar(**entrada)["estado"], "error")
                self.assertFalse(self.archivo.exists())
        self.archivo.write_text('{"version": 9, "categorias": []}', "utf-8")
        self.assertEqual(self.guardar(nombre="A")["error"]["codigo"], "categoria")
        self.assertEqual(guardados_x.consultar({})["error"]["codigo"], "ilegible")
        self.assertEqual(self.archivo.read_text("utf-8"), '{"version": 9, "categorias": []}')

    def test_las_de_serie_son_las_mismas_que_en_la_app(self):
        fuente = Path(os.environ.get("GESTOR_ORDENES_SWIFT") or Path(LIB).parent /
                      "App/Sources/GestorModelosCore/Runner/OrdenBackend.swift").parents[1] / "X" / "CategoriasX.swift"
        if not fuente.is_file():
            self.skipTest("sin las fuentes de la app")
        texto = fuente.read_text("utf-8").split("deSerie = [", 1)[1].split("\n    ]", 1)[0]
        for id_, nombre, pistas in categorias_x.DE_SERIE:
            suyas = texto.split(id_, 1)[1].split("])", 1)[0]
            self.assertIn(f'nombre: "{nombre}"', suyas)
            self.assertEqual(suyas.split("pistas: [", 1)[1].count('"') // 2, len(pistas))
            for pista in pistas:
                self.assertIn(f'"{pista}"', suyas)


if __name__ == "__main__":
    unittest.main()
