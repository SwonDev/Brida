# portabilidad: fixture sintético — publicaciones de X inventadas
"""Destacar, etiquetar y apuntar en lo guardado de X, sin estropear el archivo que también escribe la app."""
from __future__ import annotations

import fcntl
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
from gestor_modelos import app_api, guardados_x, guardados_x_anotar, rutas   # noqa: E402

FECHA = 1_790_000_000.123456


def elemento(n: int, *, respuestas=(), **marcador) -> dict:
    return {"id": f"0000{n}", "clave": f"https://x.com/ana/status/{n}", "coleccion": "Guardados", "campo_nuevo": {"n": n},
            "raiz": {"usuario": "ana", "identificador": str(n), "urlCanonica": f"https://x.com/ana/status/{n}", "texto": f"Texto {n}",
                     "fecha": FECHA, "medios": [], "enlaces": []},
            "respuestas": [{"identificador": str(r), "texto": "sigue"} for r in respuestas],
            "procedencia": {"origen": "marcadorX", "capturadaEn": FECHA, "paginaOrigen": "https://x.com"},
            **({"marcador": {"etiquetas": [], "creado": FECHA, "actualizado": FECHA, "investigacion": "completa",
                             "integracion": "no_propuesta", "entidades": [], **marcador}} if marcador else {})}


class AnotarTests(unittest.TestCase):
    def setUp(self):
        carpeta = tempfile.TemporaryDirectory()
        self.addCleanup(carpeta.cleanup)
        self.archivo = Path(carpeta.name) / "guardados.json"
        for parche in (mock.patch.object(rutas, "guardados_x", lambda: str(self.archivo)),
                       mock.patch.object(guardados_x_anotar, "ESPERA_S", 0.1)):
            parche.start()
            self.addCleanup(parche.stop)
        self.escribir([elemento(1, etiquetas=["Leída"], tema="rust", loQueVenga=[1]), elemento(2), elemento(3, respuestas=(31, 32), nota="Antes")])

    def escribir(self, elementos, version=6, **raiz):
        self.archivo.write_text(json.dumps({"version": version, "elementos": elementos, **raiz}), "utf-8")

    def leido(self) -> dict:
        return json.loads(self.archivo.read_text("utf-8"))

    def anotar(self, *numeros, **cambios) -> dict:
        return app_api.despachar(["x-guardados", "anotar", "--json-stdin"], io.StringIO(json.dumps(
            {"version_contrato": 1, "enlaces": [f"https://x.com/ana/status/{n}" for n in numeros], **cambios})))

    def test_cambia_solo_lo_pedido_y_conserva_lo_demas(self):
        antes = self.leido()
        self.escribir(antes["elementos"], descartados=["9"], raizNueva="x")
        salida = self.anotar(1, favorita=True, etiquetas=["#Rust", "rust", "  Por   probar "], nota="  Mirar\nel lunes ")
        self.assertEqual((salida["estado"], salida["coincidencias"], salida["cambiadas"]), ("ok", 1, 1), salida["error"])
        self.assertEqual(salida["publicaciones"], [{
            "enlace": "https://x.com/ana/status/1", "favorita": True, "etiquetas": ["Rust", "Por probar"], "nota": "Mirar\nel lunes",
            "cambiada": True, "antes": {"favorita": False, "etiquetas": ["Leída"], "nota": None}}])
        datos = self.leido()
        esperado = antes["elementos"]
        esperado[0]["marcador"] |= {"favorita": True, "etiquetas": ["Rust", "Por probar"], "etiquetasDePersona": True, "nota": "Mirar\nel lunes"}
        self.assertEqual(datos, {"version": 7, "elementos": esperado, "descartados": ["9"], "raizNueva": "x"})
        self.assertEqual(stat.S_IMODE(self.archivo.stat().st_mode), 0o600)
        self.assertEqual(sorted(p.name for p in self.archivo.parent.iterdir()), [".guardados.lock", "guardados.json"])

    def test_sin_marcador_se_crea_uno_como_el_de_la_app(self):
        with mock.patch.object(guardados_x_anotar.time, "time", lambda: 1_800_000_000.5):
            self.anotar(2, favorita=True)
        self.assertEqual(self.leido()["elementos"][1]["marcador"], {
            "etiquetas": [], "creado": 1_800_000_000.5, "actualizado": 1_800_000_000.5, "investigacion": "pendiente",
            "integracion": "no_propuesta", "entidades": [], "favorita": True})

    def test_lo_que_no_cambia_nada_no_se_escribe(self):
        huella = self.archivo.stat().st_mtime_ns, self.archivo.stat().st_ino
        for numeros, cambios in (((2,), {"favorita": False, "nota": ""}), ((3,), {"nota": "Antes"})):
            self.assertEqual((s := self.anotar(*numeros, **cambios))["estado"], "ok", s["error"])
            self.assertEqual(s["cambiadas"], 0)
        self.assertEqual((self.archivo.stat().st_mtime_ns, self.archivo.stat().st_ino), huella)

    def test_se_puede_volver_atras(self):
        self.anotar(1, 3, favorita=True, etiquetas=[], nota="Otra")
        self.assertEqual(self.leido()["elementos"][0]["marcador"]["etiquetas"], [])
        self.anotar(1, 3, favorita=False, nota="")
        for elemento_ in (self.leido()["elementos"][0], self.leido()["elementos"][2]):
            self.assertNotIn("favorita", elemento_["marcador"])
            self.assertNotIn("nota", elemento_["marcador"])

    def test_un_mensaje_del_hilo_vale_por_su_publicacion(self):
        salida = self.anotar(32, 3, favorita=True)
        self.assertEqual([p["enlace"] for p in salida["publicaciones"]], ["https://x.com/ana/status/3"])

    def test_o_todo_o_nada(self):
        antes = self.archivo.read_bytes()
        for numeros, cambios in (
                ((1, 99), {"favorita": True}), ((1,), {}), ((), {"favorita": True}), ((1,), {"favorita": "sí"}), ((1,), {"otra": 1}),
                ((1,), {"etiquetas": [f"e{n}" for n in range(21)]}), ((1,), {"etiquetas": ["a" * 41]}), ((1,), {"etiquetas": ["#"]}),
                ((1,), {"etiquetas": "una"}), ((1,), {"nota": "a" * 4001}), ((1,), {"nota": 3}), (range(100, 151), {"favorita": True})):
            with self.subTest(numeros=numeros, cambios=str(cambios)[:60]):
                salida = self.anotar(*numeros, **cambios)
                self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "entrada"))
                self.assertEqual(self.archivo.read_bytes(), antes)
        enlace = app_api.despachar(["x-guardados", "anotar", "--json-stdin"], io.StringIO(json.dumps(
            {"version_contrato": 1, "enlaces": ["https://malo.example/x.com/ana/status/1"], "favorita": True})))
        self.assertEqual((enlace["error"]["codigo"], self.archivo.read_bytes()), ("entrada", antes))

    def test_los_limites_justos_y_lo_que_no_se_ve(self):
        salida = self.anotar(1, etiquetas=[*(f"e{n}" for n in range(19)), "a" * 40], nota="b" * 4000)
        self.assertEqual((salida["cambiadas"], len(salida["publicaciones"][0]["etiquetas"])), (1, 20))
        self.anotar(1, etiquetas=["uno\u202edos\x07", "Cafe\u0301", "café"], nota="\u200b hola\x00\r\nadiós\ud800 \u200b")
        marcador = self.leido()["elementos"][0]["marcador"]
        self.assertEqual((marcador["etiquetas"], marcador["nota"]), (["uno dos", "Café"], "hola\nadiós"))

    def test_espera_a_la_app_y_no_escribe_a_la_vez(self):
        antes = self.archivo.read_bytes()
        with open(self.archivo.parent / ".guardados.lock", "w") as cerrojo:
            fcntl.flock(cerrojo, fcntl.LOCK_EX)
            salida = self.anotar(1, favorita=True)
        self.assertEqual((salida["error"]["codigo"], self.archivo.read_bytes()), ("ocupado", antes))
        self.assertEqual(self.anotar(1, favorita=True)["estado"], "ok")

    def test_un_archivo_que_no_se_entiende_no_se_toca(self):
        for crudo in ('{"version": 8, "elementos": []}', "{", '{"version": 7}', '{"version": 7, "elementos": [{"raiz": {"identificador": "1"}, "marcador": 3}]}'):
            self.archivo.write_text(crudo, "utf-8")
            with self.subTest(crudo=crudo):
                self.assertEqual(self.anotar(1, favorita=True)["error"]["codigo"], "ilegible")
                self.assertEqual(self.archivo.read_text("utf-8"), crudo)
        self.archivo.unlink()
        self.assertEqual(self.anotar(1, favorita=True)["error"]["codigo"], "entrada")
        self.assertFalse(self.archivo.exists())

    def test_el_cerrojo_no_sigue_un_enlace_simbolico(self):
        ajeno = self.archivo.parent / "ajeno"
        (self.archivo.parent / ".guardados.lock").symlink_to(ajeno)
        self.assertEqual(self.anotar(1, favorita=True)["error"]["codigo"], "ilegible")
        self.assertFalse(ajeno.exists())

    def test_se_consulta_por_favorita_y_por_etiqueta(self):
        self.anotar(1, favorita=True, etiquetas=["Por probar", "C++"])

        def ids(**filtro):
            salida = guardados_x.consultar({"version_contrato": 1, **filtro})
            self.assertEqual(salida["estado"], "ok", salida["error"])
            return sorted(int(g["id"]) for g in salida["guardados"])

        self.assertEqual((ids(favorita=True), ids(favorita=False), ids(etiqueta="#POR PROBAR"), ids(etiqueta="probar")), ([1], [2, 3], [1], []))
        fila, = guardados_x.consultar({"favorita": True})["guardados"]
        self.assertEqual((fila["favorita"], fila["etiquetas"]), (True, ["Por probar", "C++"]))
        for mal in ({"favorita": 1}, {"etiqueta": 3}, {"etiqueta": "a" * 201}):
            self.assertEqual(guardados_x.consultar(mal)["error"]["codigo"], "entrada")


if __name__ == "__main__":
    unittest.main()
