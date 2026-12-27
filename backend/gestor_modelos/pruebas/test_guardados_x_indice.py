# portabilidad: fixture sintético — publicaciones de X inventadas
"""Buscar lo guardado de X por significado: el índice se pone al día solo y, sin servicio, se busca por palabras."""
from __future__ import annotations

import contextlib
import http.server
import io
import json
import os
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import app_api, busqueda_semantica, guardados_x, guardados_x_indice, rutas   # noqa: E402
from gestor_modelos.pruebas.test_guardados_x import elemento, en_el_dia   # noqa: E402

# Lo que «significa» cada palabra para el servicio de prueba: las de una fila se parecen entre sí.
IDEAS = (("memoria", "ram", "ahorrar"), ("video", "clips", "pelicula"), ("rust", "prestamos", "compilador"))


class Servicio(http.server.ThreadingHTTPServer):
    """Habla como el servicio de embeddings, en este Mac y en un puerto cualquiera."""

    def __init__(self):
        super().__init__(("127.0.0.1", 0), Peticion)
        self.documentos: list[str] = []
        self.rechaza: str | None = None
        self.url = f"http://127.0.0.1:{self.server_address[1]}"


class Peticion(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        cuerpo = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.server.rechaza and any(self.server.rechaza in texto for texto in cuerpo["input"]):
            return self.send_error(400)
        if cuerpo["task"] == "document":
            self.server.documentos += cuerpo["input"]
        datos = [{"index": i, "embedding": [0.1, *(float(sum(p in guardados_x._plano(t) for p in idea)) for idea in IDEAS)]}
                 for i, t in enumerate(cuerpo["input"])]
        respuesta = json.dumps({"data": datos}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(respuesta)))
        self.end_headers()
        self.wfile.write(respuesta)


class PorSignificadoTests(unittest.TestCase):
    def setUp(self):
        carpeta = tempfile.TemporaryDirectory()
        self.addCleanup(carpeta.cleanup)
        self.archivo, self.indice = Path(carpeta.name) / "guardados.json", Path(carpeta.name) / "busqueda" / "guardados-x.json"
        self.servicio = Servicio()
        hilo = threading.Thread(target=self.servicio.serve_forever, daemon=True)
        hilo.start()
        self.addCleanup(self.servicio.server_close)
        self.addCleanup(self.servicio.shutdown)
        for parche in (mock.patch.object(rutas, "guardados_x", lambda: str(self.archivo)),
                       mock.patch.object(rutas, "aislado", lambda: True),
                       mock.patch.object(guardados_x_indice, "_ruta", lambda: str(self.indice)),
                       mock.patch.dict(os.environ, {"GESTOR_EMBEDDINGS_URL": self.servicio.url})):
            parche.start()
            self.addCleanup(parche.stop)
        self.elementos = [elemento(1, "Servir modelos gastando menos RAM", guardado=en_el_dia(22)),
                          elemento(2, "Un generador de clips", guardado=en_el_dia(21)),
                          elemento(3, "Los préstamos explicados", guardado=en_el_dia(20))]
        self.escribir()

    def escribir(self):
        self.archivo.write_text(json.dumps({"version": 6, "elementos": self.elementos}), encoding="utf-8")

    def buscar(self, texto: str, **mas) -> dict:
        salida = guardados_x.buscar({"version_contrato": 1, "texto": texto, **mas})
        self.assertEqual(salida["estado"], "ok", salida["error"])
        return salida

    def ids(self, texto: str, **mas) -> list[int]:
        return [int(r["id"]) for r in self.buscar(texto, **mas)["resultados"]]

    def indexados(self) -> set[int]:
        return {int(i) for i in json.loads(self.indice.read_text("utf-8"))["publicaciones"]}

    @contextlib.contextmanager
    def sin_servicio(self):
        with mock.patch.dict(os.environ, {"GESTOR_EMBEDDINGS_URL": "http://127.0.0.1:9"}):
            yield

    def test_encuentra_lo_que_no_lleva_esas_palabras(self):
        self.assertEqual(guardados_x.consultar({"texto": "ahorrar memoria"})["coincidencias"], 0)
        salida = self.buscar("ahorrar memoria")
        self.assertEqual((salida["modo"], salida["aviso"], salida["total"], salida["sin_indexar"]), ("semantico", None, 3, 0))
        primero, segundo, _ = salida["resultados"]
        self.assertEqual((int(primero["id"]), set(primero)), (1, {"id", "puntuacion"}))
        self.assertGreater(primero["puntuacion"], segundo["puntuacion"])
        self.assertEqual(self.ids("película", limite=1), [2])
        self.assertEqual(self.ids("película", hasta="2026-12-20"), [3], "los filtros siguen valiendo")

    def test_solo_se_rehace_lo_que_cambia_y_sale_lo_que_ya_no_esta(self):
        self.buscar("memoria")
        self.assertEqual(len(self.servicio.documentos), 3)
        self.buscar("memoria")
        self.assertEqual(len(self.servicio.documentos), 3, "nada ha cambiado")
        self.elementos[1]["marcador"]["resumen"] = "Ahora habla de ahorrar memoria"
        self.elementos[2]["coleccion"] = "Otra"
        self.elementos.append(elemento(4, "Un compilador nuevo", guardado=en_el_dia(23)))
        self.escribir()
        self.assertEqual(self.ids("ahorrar en clips", limite=1), [2])
        self.assertEqual([t.split("\n")[1] for t in self.servicio.documentos[3:]], ["Un compilador nuevo", "Un generador de clips"])
        del self.elementos[0]
        self.escribir()
        self.assertNotIn(1, self.ids("memoria"))
        self.assertEqual(self.indexados(), {2, 3, 4})
        self.assertEqual(len(self.servicio.documentos), 5)

    def test_cambiar_la_nota_rehace_solo_esa(self):
        self.buscar("memoria")
        self.elementos[2]["marcador"]["nota"] = "Una película para ahorrar"
        self.escribir()
        self.assertEqual(self.ids("ahorrar en clips", limite=1), [3])
        self.assertEqual([t.split("\n")[1] for t in self.servicio.documentos[3:]], ["Una película para ahorrar"])

    def test_lo_borrado_sale_del_indice_aunque_no_haya_servicio(self):
        self.buscar("memoria")
        self.elementos = self.elementos[:1]
        self.escribir()
        with self.sin_servicio():
            self.buscar("memoria")
        self.assertEqual(self.indexados(), {1})
        self.elementos = []
        self.escribir()
        self.assertEqual(self.buscar("memoria")["resultados"], [])
        self.assertEqual(self.indexados(), set())

    def test_sin_servicio_se_busca_por_palabras_y_se_dice(self):
        with self.sin_servicio():
            salida = self.buscar("RAM modelos")
        self.assertEqual((salida["modo"], salida["aviso"]), ("texto", guardados_x.SIN_SIGNIFICADO))
        self.assertEqual(salida["resultados"], [{"id": "00000001", "puntuacion": 1.0}])

    def test_el_texto_no_sale_de_este_mac(self):
        for url in ("http://localhost:8737", "http://192.0.2.1:8737", "https://ejemplo.org", self.servicio.url + "/otra"):
            with self.subTest(url=url), mock.patch.dict(os.environ, {"GESTOR_EMBEDDINGS_URL": url}), \
                    mock.patch.object(busqueda_semantica, "_post_embeddings") as envio:
                self.assertEqual(self.buscar("RAM")["modo"], "texto")
                envio.assert_not_called()

    def test_lo_que_no_cabe_en_el_plazo_queda_para_la_siguiente(self):
        # El reloj salta 6 s con cada lote de una: caben la consulta y un lote; el segundo ya no.
        reloj = [0.0]
        pedir = guardados_x_indice._pedir

        def pedir_lento(url, textos, tarea, limite):
            reloj[0] += 6 if tarea == "document" else 0
            return pedir(url, textos, tarea, limite + 1000)

        with mock.patch.object(guardados_x_indice, "LOTE", 1), mock.patch.object(guardados_x_indice, "_pedir", pedir_lento), \
                mock.patch.object(guardados_x_indice, "time") as tiempo:
            tiempo.monotonic.side_effect = lambda: reloj[0]
            salida = self.buscar("memoria")
        self.assertEqual((salida["modo"], salida["sin_indexar"], len(salida["resultados"])), ("semantico", 2, 1))
        self.assertIn("2", salida["aviso"])
        self.assertEqual(self.indexados(), {1}, "lo último guardado, primero")
        self.assertEqual(self.buscar("memoria")["sin_indexar"], 0)

    def test_una_publicacion_que_el_servicio_rechaza_no_deja_fuera_a_las_demas(self):
        self.servicio.rechaza = "generador"
        self.assertEqual(self.buscar("memoria")["sin_indexar"], 1)
        self.assertEqual(self.indexados(), {1, 3})

    def test_el_indice_es_privado_no_lleva_texto_y_uno_roto_se_rehace(self):
        self.buscar("memoria")
        self.assertEqual((self.indice.stat().st_mode & 0o777, self.indice.parent.stat().st_mode & 0o777), (0o600, 0o700))
        self.assertNotIn("modelos", self.indice.read_text("utf-8"))
        for contenido in ("{", '{"version": 9}', '{"version": 1, "modelo": "embeddinggemma-2", "publicaciones": {"00000001": ["a", "?"]}}'):
            self.indice.write_text(contenido, encoding="utf-8")
            self.assertEqual(self.ids("memoria", limite=1), [1])
            self.assertEqual(self.indexados(), {1, 2, 3})

    def test_lo_que_se_compara_de_una_publicacion(self):
        uno = elemento(1, "Mirad\u202e esto", guardado=en_el_dia(22), resumen="Un lenguaje", respuestas=["y sigue", "x" * 9000],
                       entidades=[{"nombre": "Blood", "urlsFuente": ["https://github.com/anomalyco/blood?tab=readme"]}])
        uno["raiz"]["enlaces"] = [{"url": "https://t.co/zzz", "acortado": True}]
        texto = guardados_x._para_significado(uno)
        self.assertEqual(texto.split("\n")[:6], ["@ana", "Mirad esto", "Un lenguaje", "Blood", "github.com anomalyco blood", "y sigue"])
        self.assertLessEqual(len(texto), guardados_x.MAX_SIGNIFICADO)

    def test_el_asistente_y_la_busqueda_general(self):
        fila = guardados_x.consultar({"texto": "ahorrar memoria", "por_significado": True, "limite": 1})["guardados"][0]
        self.assertEqual((fila["enlace"], fila["parecido"] > 0.9), ("https://x.com/ana/status/1", True))
        salida = busqueda_semantica.buscar({"consulta": "ahorrar memoria", "ambitos": ["guardados_x"], "limite": 1})
        self.assertEqual((salida["modo"], salida["error"]), ("semantico", None))
        self.assertEqual([(r["id"], r["ambito"], r["titulo"]) for r in salida["resultados"]], [("00000001", "guardados_x", "@ana")])
        con_filtro = busqueda_semantica.buscar({"consulta": "memoria", "ambitos": ["guardados_x"], "limite": 5,
                                                "filtros": {"formato": "mlx"}})
        self.assertEqual(con_filtro["resultados"], [])
        with mock.patch.object(busqueda_semantica, "_documentos", return_value=[]):
            mixta = busqueda_semantica.buscar({"consulta": "ahorrar memoria", "ambitos": ["fichas", "guardados_x"], "limite": 2})
        self.assertEqual([r["id"] for r in mixta["resultados"]][:1], ["00000001"])
        self.archivo.write_text("{", encoding="utf-8")
        self.assertEqual(busqueda_semantica.buscar({"consulta": "a", "ambitos": ["guardados_x"], "limite": 5})["error"]["codigo"],
                         "ilegible")

    def test_la_orden_llega_por_el_servicio_y_pide_un_texto(self):
        def orden(entrada: str) -> dict:
            return app_api.despachar(["x-guardados", "buscar", "--json-stdin"], io.StringIO(entrada))
        self.assertEqual(orden('{"version_contrato": 1, "texto": "memoria", "limite": 1}')["resultados"][0]["id"], "00000001")
        for entrada in ('{"version_contrato": 1}', '{"texto": "  "}', '{"texto": "a", "limite": 0}', '{"texto": "a", "otra": 1}'):
            with self.subTest(entrada=entrada):
                salida = orden(entrada)
                self.assertEqual((salida["estado"], salida["error"]["codigo"], salida["resultados"]), ("error", "entrada", []))


if __name__ == "__main__":
    unittest.main()
