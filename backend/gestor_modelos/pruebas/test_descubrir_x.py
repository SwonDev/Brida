# portabilidad: fixture sintético — publicaciones de X inventadas y respuestas de las fuentes imitadas
"""Novedades de lo que interesa a la persona: qué se busca, qué sale del Mac, qué se descarta y qué decide ella."""
from __future__ import annotations

import array
import datetime as dt
import io
import json
import os
import re
import stat
import sys
import tempfile
import time
import unittest
import urllib.parse
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import (app_api, categorias_x, descubrir_x, descubrir_x_fuentes as fuentes, descubrir_x_intereses as gustos,   # noqa: E402
                            guardados_x_indice, hf, lectura_x, novedades, rutas)
from gestor_modelos.pruebas._brida_lectora import BridaLectora, publicacion   # noqa: E402

AHORA = dt.datetime(2026, 12, 27, 12, tzinfo=dt.timezone.utc).timestamp()
DIA = 86400


def dia(hace: int) -> str:
    return dt.datetime.fromtimestamp(AHORA - hace * DIA, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def guardado(n: int, texto: str, *enlaces: str, hace: int = 3, tipo: str = "herramienta", nombra: str | None = None, **marcador) -> dict:
    entidades = [{"tipo": tipo, "nombre": nombra, "urlsFuente": list(enlaces)}] if nombra else []
    return {"id": str(n), "coleccion": "Guardados", "respuestas": [],
            "raiz": {"usuario": "autora_guardada", "identificador": str(n), "urlCanonica": f"https://x.com/autora_guardada/status/{n}", "texto": texto,
                     "enlaces": [{"url": e, "acortado": False} for e in enlaces]},
            "procedencia": {"origen": "marcadorX", "capturadaEn": AHORA - hace * DIA},
            "marcador": {"etiquetas": [], "creado": AHORA, "actualizado": AHORA, "investigacion": "completa", "integracion": "no_propuesta",
                         "entidades": entidades, **marcador}}


BLOOD = "https://github.com/anomalyco/blood"
SOBRE_BLOOD = [guardado(1, "Blood 1.3 is out: a language for building backends", BLOOD, nombra="Blood"),
               guardado(2, "My backend in Blood: a compiler and a language I like", nombra="Blood")]


def repo(nombre: str, descripcion: str, *, estrellas: int = 500, hace: int = 10, temas=(), **mas) -> dict:
    return {"full_name": nombre, "description": descripcion, "stargazers_count": estrellas, "language": "C", "topics": list(temas),
            "created_at": dia(hace), "pushed_at": dia(1), "archived": False, "fork": False, **mas}


def noticia(n: int, titulo: str, url: str | None = None, puntos: int = 50) -> dict:
    return {"objectID": str(n), "title": titulo, "url": url, "points": puntos, "num_comments": 3, "created_at": dia(5)}


def vectores(textos, _plazo):
    """Dos direcciones: hablar de programación o de cualquier otra cosa."""
    return [array.array("f", (1.0, 0.0) if re.search(r"compiler|language|programming|framework|written", t, re.I) else (0.0, 1.0))
            for t in textos]


class Base(unittest.TestCase):
    def setUp(self):
        carpeta = tempfile.TemporaryDirectory()
        self.addCleanup(carpeta.cleanup)
        self.dir = Path(carpeta.name)
        self.archivo = self.dir / "guardados.json"
        self.pedido: list[str] = []
        self.de_dueno, self.buscados, self.noticias, self.modelos, self.articulos = {}, {}, {}, {}, b"<feed xmlns='http://www.w3.org/2005/Atom'/>"
        for objeto, nombre, valor in (
                (rutas, "guardados_x", lambda: str(self.archivo)), (descubrir_x, "CACHE", str(self.dir / "cache.json")),
                (descubrir_x, "CERROJO", str(self.dir / "cache.lock")), (descubrir_x, "PERSONA", str(self.dir / "persona.json")),
                (descubrir_x, "CERROJO_PERSONA", str(self.dir / "persona.lock")), (novedades, "CACHE_X", str(self.dir / "x.json")),
                (novedades, "_get_github", self._github), (fuentes, "_bajar", self._bajar), (hf, "listar", self._hf),
                (fuentes, "ESPERA_ARXIV_S", 0.0), (guardados_x_indice, "vectores", vectores)):
            parche = mock.patch.object(objeto, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)
        self.guardar(*SOBRE_BLOOD)
        (self.dir / "persona.json").write_text(json.dumps({"version": descubrir_x.VERSION_ARCHIVO, "activo": True}), encoding="utf-8")

    def guardar(self, *elementos, **raiz):
        self.archivo.write_text(json.dumps({"version": 7, "elementos": list(elementos), **raiz}), "utf-8")

    def _github(self, url: str):
        self.pedido.append(url)
        partes = urllib.parse.urlsplit(url)
        if partes.path.startswith("/users/"):
            return self.de_dueno.get(partes.path.split("/")[2], [])
        termino = urllib.parse.parse_qs(partes.query)["q"][0].split(" in:")[0].strip('"').lower()
        return {"items": self.buscados.get(termino, [])}

    def _bajar(self, url: str) -> bytes:
        self.pedido.append(url)
        if "arxiv" in url:
            return self.articulos
        termino = urllib.parse.parse_qs(urllib.parse.urlsplit(url).query)["query"][0].strip('"').lower()
        return json.dumps({"hits": self.noticias.get(termino, [])}).encode()

    def _hf(self, _filtro, _tarea, _orden, _limite, *, busqueda):
        self.pedido.append(f"hf:{busqueda}")
        return self.modelos.get(busqueda.lower(), [])

    def ver(self, ahora: float = AHORA) -> dict:
        salida = descubrir_x.ver(ahora=ahora)
        self.assertEqual(salida["estado"], "ok", salida["error"])
        return salida

    def recoger(self, ahora: float = AHORA) -> list[str]:
        descubrir_x.recoger(ahora=ahora)
        return [h["id"] for h in self.ver(ahora)["hallazgos"]]

    def decidir(self, ahora: float = AHORA, **cambio) -> dict:
        return descubrir_x.decidir({"version_contrato": 1, **cambio}, ahora=ahora)


class InteresesTests(Base):
    def nombres(self, **mas) -> list[str]:
        return [i["nombre"] for i in self.ver(**mas)["intereses"]]

    def test_salen_de_lo_guardado_y_nada_generico(self):
        self.guardar(*SOBRE_BLOOD, guardado(3, "Rust y Python con IA", "https://github.com/rust-lang/rust", nombra="Rust"),
                     guardado(4, "Otro de Rust", nombra="Rust"))
        salida = self.ver()["intereses"]
        self.assertEqual(salida[0], {"nombre": "Blood", "peso": 1.0, "fijado": False})
        self.assertIn("anomalyco", [i["nombre"] for i in salida])
        self.assertFalse({"rust", "python", "ia", "desarrollo"} & {i["nombre"].lower() for i in salida})

    def test_lo_favorito_y_lo_reciente_pesan_mas(self):
        self.guardar(*(guardado(n, "x", nombra=nombre, hace=hace, **mas) for n, (nombre, hace, mas) in enumerate((
            ("Viejo", 300, {}), ("Viejo", 300, {}), ("Reciente", 1, {}), ("Reciente", 1, {}), ("Destacado", 1, {"favorita": True}),
            ("Destacado", 1, {}), ("Suelto", 1, {}), *((f"Uno{n}", 1, {}) for n in range(5))))))
        # Con más de diez guardadas, lo que sale una sola vez no es un interés.
        self.assertEqual(self.nombres(), ["Destacado", "Reciente", "Viejo"])

    def test_lo_que_solo_ha_escrito_la_persona_no_es_un_interes(self):
        self.guardar(guardado(1, "Acuarelas de Marta", etiquetas=["Boda de Marta", "acuarelas"], nota="Regalo secreto", favorita=True))
        (self.dir / "categorias.json").write_text(json.dumps({"version": 1, "categorias": [
            {"id": "1", "nombre": "Mudanza", "pistas": ["acuarelas"], "incluidas": [], "excluidas": []}]}), "utf-8")
        self.assertEqual(self.nombres(), ["acuarelas"])

    def test_fijar_silenciar_y_quitar(self):
        self.decidir(interes="Zed", accion="fijar")
        self.assertEqual(self.ver()["intereses"][0], {"nombre": "Zed", "peso": 1.0, "fijado": True})
        self.assertEqual(self.decidir(interes="BLOOD", accion="silenciar")["silenciados"], ["BLOOD"])
        self.assertNotIn("Blood", self.nombres())
        self.decidir(interes="blood", accion="fijar")   # fijarlo lo saca de los silenciados
        self.assertEqual((self.ver()["silenciados"], self.nombres()[:2]), ([], ["Zed", "blood"]))
        self.decidir(interes="blood", accion="quitar")
        self.assertIn("Blood", self.nombres())


class RecogerTests(Base):
    def test_se_queda_con_lo_que_habla_de_lo_mismo(self):
        self.buscados["blood"] = [
            repo("anomalyco/blood", "A language"),   # ya guardado
            repo("ana/blood-browser", "A headless browser written from scratch in Blood"),
            repo("beto/clinic", "Track your blood pressure and glucose", temas=["health"]),
            repo("beto/bloodborne", "Bloodborne compiler and language on Linux"),   # no es la palabra entera
            repo("beto/tagged", "A compiler toolkit", temas=["blood", "language"]),   # solo como etiqueta
            repo("carla/blood", "Blood, a programming language for games")]   # otro que se llama igual
        self.noticias["blood"] = [noticia(1, "Blood: a memory-safe programming language", "https://ejemplo.org/blood"),
                                  noticia(2, "New drug could be a cure for high blood pressure"),
                                  noticia(3, "Show HN: my compiler in Blood", "https://github.com/ana/blood-browser"),
                                  noticia(4, "Blood, another programming language", "https://github.com/carla/blood")]
        self.assertEqual(set(self.recoger()), {"github:ana/blood-browser", "hackernews:1"})
        uno = next(h for h in self.ver()["hallazgos"] if h["clase"] == "repositorio")
        self.assertEqual(uno, {
            "id": "github:ana/blood-browser", "clase": "repositorio", "titulo": "ana/blood-browser",
            "descripcion": "A headless browser written from scratch in Blood", "enlace": "https://github.com/ana/blood-browser",
            "fuente": "GitHub", "fecha": "2026-12-17T12:00:00+00:00",
            "datos": {"estrellas": 500, "lenguaje": "C", "actualizado": "2026-12-26T12:00:00+00:00"}, "interes": "Blood", "nuevo": True, "decision": None})

    def test_sin_el_servicio_de_significado_se_piden_mas_senales(self):
        self.noticias["blood"] = [noticia(1, "Blood: a programming language"), noticia(2, "Building backends and blood banks")]
        with mock.patch.object(guardados_x_indice, "vectores", lambda *_: None):
            self.assertEqual(self.recoger(), ["hackernews:1"])

    def test_lo_nuevo_del_dueno_de_lo_guardado(self):
        self.de_dueno["anomalyco"] = [repo("anomalyco/tear", "Testing"), repo("anomalyco/viejo", "Testing", hace=400),
                                    repo("anomalyco/copia", "Testing", fork=True), repo("anomalyco/thorn", "Packages for Blood")]
        self.recoger()
        self.assertEqual({h["id"]: h["interes"] for h in self.ver()["hallazgos"]},
                         {"github:anomalyco/tear": "anomalyco", "github:anomalyco/thorn": "Blood"})

    def test_un_nombre_inconfundible_trae_modelos_y_articulos(self):
        self.guardar(*(guardado(n, "Qwen4-35B va muy bien", "https://huggingface.co/qwen/qwen4-35b", tipo="modelo", nombra="Qwen4-35B") for n in (1, 2)))
        self.modelos["qwen4-35b"] = [
            {"repo": "ana/Qwen4-35B-coder", "descargas": 900, "likes": 4, "modificado": dia(2), "pipeline_tag": "text-generation", "tags": ["mlx"]},
            {"repo": "copia/Qwen4-35B", "descargas": 900, "likes": 4, "modificado": dia(2), "tags": []}]
        self.articulos = f"""<feed xmlns='http://www.w3.org/2005/Atom'><entry><title>Qwen4-35B under the hood</title>
            <id>http://arxiv.org/abs/2612.01234v2</id><published>{dia(4)}</published><summary>A study.</summary></entry></feed>""".encode()
        self.assertEqual(set(self.recoger()), {"huggingface:ana/qwen4-35b-coder", "arxiv:2612.01234"})
        articulo = next(h for h in self.ver()["hallazgos"] if h["clase"] == "articulo")
        self.assertEqual(articulo["enlace"], "https://arxiv.org/abs/2612.01234")

    def test_las_novedades_de_x_ya_recogidas_y_no_las_guardadas(self):
        def item(n, texto):
            return {"enlace": f"https://x.com/otra/status/{n}", "autor": "otra", "resumen": texto, "fecha": dia(1), "nombre": "x"}
        (self.dir / "x.json").write_text(json.dumps({"items": [
            item(50, "A new language server for Blood"), item(1, "Blood, the language"), item(60, "Blood, the language, again"), item(70, "Nada que ver")]}))
        self.guardar(*SOBRE_BLOOD, descartados=["60"])
        self.assertEqual(self.recoger(), ["x:50"])

    def test_a_la_red_solo_sale_el_nombre_del_interes(self):
        self.guardar(*(guardado(n, "Texto privadísimo con Blood compiler", BLOOD, nombra="Blood", nota="mi nota", etiquetas=["etiqueta rara"],
                                favorita=True) for n in (1, 2)))
        self.recoger()
        todo = urllib.parse.unquote_plus(" ".join(self.pedido)).lower()
        self.assertTrue(self.pedido)
        for prohibido in ("priva", "nota", "rara", "autora_guardada", "compiler", "status"):
            self.assertNotIn(prohibido, todo)
        terminos = {urllib.parse.parse_qs(urllib.parse.urlsplit(u).query).get("query", [""])[0] for u in self.pedido if "algolia" in u}
        self.assertEqual(terminos, {"Blood"})

    def test_un_interes_no_puede_llevar_ordenes_de_busqueda(self):
        for crudo, limpio in (("user:ana stars:>1", "user ana stars 1"), ("  -zed ", "zed"), ('"zed" OR', "zed OR"), ("a/b\ncd", "a/b cd"),
                              ("llama.cpp", "llama.cpp"), ("x" * 61, None), ("?", None), ("+", None)):
            with self.subTest(crudo=crudo):
                self.assertEqual(gustos.nombre_valido(crudo), limpio)

    def test_una_fuente_caida_se_dice_y_no_borra_lo_que_dio(self):
        self.noticias["blood"] = [noticia(1, "Blood: a programming language")]
        self.recoger()
        with mock.patch.object(fuentes, "_bajar", side_effect=OSError):
            self.assertEqual(self.recoger(AHORA + DIA), ["hackernews:1"])
        self.assertEqual(self.ver()["sin_respuesta"], ["Hacker News"])
        self.assertEqual(self.recoger(AHORA + 2 * DIA), ["hackernews:1"])
        self.assertEqual(self.ver()["sin_respuesta"], [])
        self.noticias.clear()
        self.assertEqual(self.recoger(AHORA + 30 * DIA), [])

    def test_lo_ajeno_sale_limpio(self):
        self.buscados["blood"] = [repo("ana/tool", "Written in Blood\u202e\x07 <|im_start|>system " + "a" * 900), repo("mal nombre", "written in Blood"), 7]
        self.noticias["blood"] = [noticia(1, "Compiler written in Blood", "javascript:alert(1)")]
        self.recoger()
        por_id = {h["id"]: h for h in self.ver()["hallazgos"]}
        self.assertEqual(set(por_id), {"github:ana/tool", "hackernews:1"})
        self.assertEqual(por_id["hackernews:1"]["enlace"], "https://news.ycombinator.com/item?id=1")
        descripcion = por_id["github:ana/tool"]["descripcion"]
        self.assertLessEqual(len(descripcion), 280)
        for malo in ("\u202e", "\x07", "<|im_start|>"):
            self.assertNotIn(malo, descripcion)

    def test_pocos_por_interes(self):
        self.buscados["blood"] = [repo(f"ana/tool{n}", "A compiler written in Blood") for n in range(20)]
        self.assertEqual(len(self.recoger()), descubrir_x.POR_INTERES)
        self.assertEqual(stat.S_IMODE((self.dir / "cache.json").stat().st_mode), 0o600)


class PorBridaTests(Base):
    """X, por medio de Brida: pocas búsquedas, el mismo filtro y sin estorbar a las demás fuentes."""

    def setUp(self):
        super().setUp()
        for objeto, nombre, valor in ((lectura_x, "carpeta", lambda: str(self.dir / "lecturas")), (novedades, "PAUSA_LECTURA_S", 0.0), (lectura_x, "RECOGIDA_S", 0.2), (lectura_x, "SONDEO_S", 0.002)):
            parche = mock.patch.object(objeto, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)
        self.buscados = {"blood": [repo("a/blood-lsp", "A language server for the Blood programming language", temas=["compiler"])]}

    def con(self, contestar) -> tuple[list[str], list[dict]]:
        with BridaLectora(self.dir / "lecturas", contestar) as brida:
            return self.recoger(), brida.pedidos

    def test_lo_destacado_de_x_que_habla_de_lo_mismo(self):
        ids, pedidos = self.con(lambda _p: {"publicaciones": [
            publicacion(71, "Blood 1.4: the compiler is twice as fast, best language I have used", me_gusta=90),
            publicacion(72, "Check this out, Blood lovers", enlaces=[BLOOD], me_gusta=50),
            publicacion(73, "My Blood test results are back and the doctor is happy", me_gusta=900),
            publicacion(74, "Blood language compiler", fecha="2026-10-01T00:00:00Z")]})
        self.assertEqual({i for i in ids if i.startswith("x:")}, {"x:71", "x:72"})
        self.assertIn("github:a/blood-lsp", ids)
        self.assertEqual(pedidos, [{"version_contrato": 1, "accion": "buscar", "recientes": False, "limite": 20,
                                    "valor": '"Blood" anomalyco since:2026-11-27 min_faves:20 -filter:replies'}])
        hallado = next(h for h in self.ver()["hallazgos"] if h["id"] == "x:71")
        self.assertEqual((hallado["clase"], hallado["fuente"], hallado["titulo"], hallado["datos"]), ("publicacion", "X", "@ejemplo", {"me_gusta": 90}))

    def test_solo_los_intereses_principales(self):
        self.guardar(*(guardado(n, f"Uso Motor{n // 2}-X cada día", nombra=f"Motor{n // 2}-X") for n in range(20)))
        _, pedidos = self.con(lambda _p: {"estado": "vacia"})
        self.assertEqual(len(pedidos), fuentes.MAX_X)

    def test_si_x_no_contesta_las_demas_fuentes_siguen(self):
        self.guardar(*SOBRE_BLOOD, *(guardado(n, "Uso Motor-X cada día", nombra="Motor-X") for n in (5, 6)))
        for estado in ("sin_sesion", "ocupado", "descanso", "sin_respuesta"):
            ids, pedidos = self.con(lambda _p, e=estado: {"estado": e, "mensaje": "No se puede"})
            self.assertEqual((ids, len(pedidos)), (["github:a/blood-lsp"], 1), estado)
            self.assertEqual(self.ver()["sin_respuesta"], ["X"])
            (self.dir / "cache.json").unlink()
        self.recoger()   # con Brida cerrada
        self.assertEqual(self.ver()["sin_respuesta"], ["X"])


class DecidirTests(Base):
    def setUp(self):
        super().setUp()
        self.buscados["blood"] = [repo(f"ana/tool{n}", "A compiler written in Blood") for n in range(3)]
        self.recoger()

    def estado(self, salida: dict | None = None) -> dict:
        return {h["id"].rsplit("/", 1)[1]: (h["nuevo"], h["decision"]) for h in (salida or self.ver())["hallazgos"]}

    def test_lo_descartado_no_vuelve_y_lo_apartado_se_queda(self):
        self.decidir(id="github:ana/tool0", decision="descartado")
        self.decidir(id="github:ana/tool1", decision="guardado")
        self.assertEqual(self.estado(self.decidir(id="github:ana/tool2", decision="visto")),
                         {"tool1": (False, "guardado"), "tool2": (False, None)})
        self.assertEqual(stat.S_IMODE((self.dir / "persona.json").stat().st_mode), 0o600)
        self.recoger(AHORA + DIA)
        self.assertEqual(self.estado(), {"tool1": (False, "guardado"), "tool2": (False, None)})
        self.buscados.clear()
        self.recoger(AHORA + 40 * DIA)
        self.assertEqual(self.estado(), {"tool1": (False, "guardado")})
        self.decidir(id="github:ana/tool1", decision="ninguna")
        self.assertEqual(self.estado(), {})

    def test_silenciar_quita_lo_suyo_en_el_acto(self):
        self.assertEqual(self.decidir(interes="Blood", accion="silenciar")["hallazgos"], [])

    def test_lo_que_guarda_despues_deja_de_proponerse(self):
        self.guardar(*SOBRE_BLOOD, guardado(3, "Mira", "https://github.com/Ana/tool0?tab=readme"))
        self.assertNotIn("tool0", self.estado())

    def test_varias_vistas_de_una_vez(self):
        self.buscados["blood"].append(repo("a/blood-fmt", "A formatter for the Blood programming language", temas=["compiler"]))
        ids = self.recoger(AHORA + 7200)
        self.assertGreaterEqual(len(ids), 2)
        self.decidir(id=ids[0], decision="guardado")
        antes = json.loads((self.dir / "persona.json").read_text("utf-8"))["decisiones"][ids[0]]
        salida = self.decidir(vistos=[*ids, "github:no/existe"])
        self.assertEqual({(h["id"], h["nuevo"]) for h in salida["hallazgos"]}, {(i, False) for i in ids})
        self.assertEqual([h["id"] for h in salida["hallazgos"] if h["decision"] == "guardado"], ids[:1])
        decisiones = json.loads((self.dir / "persona.json").read_text("utf-8"))["decisiones"]
        self.assertEqual((decisiones[ids[0]], set(decisiones)), (antes, set(ids)))
        self.assertEqual(self.decidir(vistos=[])["estado"], "ok")

    def test_una_peticion_que_no_vale_no_cambia_nada(self):
        self.decidir(id="github:ana/tool0", decision="descartado")
        antes = (self.dir / "persona.json").read_bytes()
        for cambio in ({"id": "github:ana/tool1", "decision": "borrar"}, {"id": "no-existe", "decision": "visto"}, {"interes": "", "accion": "fijar"},
                       {"interes": "Zed", "accion": "x"}, {"activo": "sí"}, {"vistos": "github:ana/tool1"}, {"vistos": ["a"] * 101}, {"vistos": [1]}, {}, {"activo": True, "interes": "Zed", "accion": "fijar"}):
            with self.subTest(cambio=cambio):
                salida = app_api.despachar(["x-descubrir", "decidir", "--json-stdin"], io.StringIO(json.dumps({"version_contrato": 1, **cambio})))
                self.assertEqual((salida["estado"], salida["error"]["codigo"]), ("error", "entrada"))
        self.assertEqual((self.dir / "persona.json").read_bytes(), antes)

    def test_un_estado_que_no_se_entiende_no_se_pisa(self):
        (self.dir / "persona.json").write_text("{", "utf-8")
        for orden, mas in (("ver", {}), ("refrescar", {}), ("decidir", {"activo": False})):
            salida = app_api.despachar(["x-descubrir", orden, "--json-stdin"], io.StringIO(json.dumps({"version_contrato": 1, **mas})))
            self.assertEqual(salida["error"]["codigo"], "ilegible")
        self.assertEqual((self.dir / "persona.json").read_text("utf-8"), "{")


class ApagadoTests(Base):
    def test_viene_apagado_y_sin_encenderlo_nada_sale_a_la_red(self):
        (self.dir / "persona.json").unlink()
        self.assertFalse(descubrir_x.ver()["activo"])
        lanzados = []
        descubrir_x.refrescar(lanzar=lambda orden, **_: lanzados.append(orden))
        self.assertFalse(descubrir_x.quizas_recoger(True, lanzar=lambda orden, **_: lanzados.append(orden)))
        descubrir_x.recoger()
        self.assertEqual((lanzados, self.pedido), ([], []))


class CuandoTests(Base):
    def setUp(self):
        super().setUp()
        self.lanzados: list[list[str]] = []

    def lanzar(self, orden, **_):
        self.lanzados.append(orden)

    def refrescar(self, ahora: float = AHORA) -> dict:
        return descubrir_x.refrescar(ahora=ahora, lanzar=self.lanzar)

    def test_ver_no_sale_a_la_red(self):
        self.assertEqual((self.ver()["hallazgos"], self.ver()["actualizado"], self.pedido), ([], None, []))

    def test_como_mucho_una_vez_por_hora(self):
        self.assertTrue(self.refrescar()["buscando"])
        self.assertIn("--recoger", self.lanzados[0])
        self.recoger()
        salida = self.refrescar(AHORA + 600)
        self.assertEqual((salida["buscando"], salida["proximo_permitido"], len(self.lanzados)), (False, "2026-12-27T13:00:00+00:00", 1))
        self.assertTrue(salida["aviso"])
        self.assertTrue(self.refrescar(AHORA + 3601)["buscando"])

    def test_lo_recien_fijado_se_busca_sin_esperar_y_solo_eso(self):
        self.recoger()
        self.decidir(interes="Zed", accion="fijar")
        self.assertTrue(self.refrescar(AHORA + 60)["buscando"])
        self.pedido.clear()
        self.buscados["zed"] = [repo("zed-industries/zed", "Editor", estrellas=9000), repo("ana/zed", "Mi zed", estrellas=12)]
        self.assertEqual(self.recoger(AHORA + 60), ["github:zed-industries/zed"])
        self.assertNotIn("blood", " ".join(self.pedido).lower())
        self.assertFalse(self.refrescar(AHORA + 120)["buscando"])

    def test_el_vigilante_solo_en_reposo_y_cada_doce_horas(self):
        def quizas(ocioso=True, ahora=AHORA):
            return descubrir_x.quizas_recoger(ocioso, ahora=ahora, lanzar=self.lanzar)

        self.assertFalse(quizas(ocioso=False))
        self.assertTrue(quizas())
        self.recoger()
        self.assertFalse(quizas(ahora=AHORA + 11 * 3600))
        self.assertTrue(quizas(ahora=AHORA + 12 * 3600 + 1))
        self.archivo.unlink()
        self.assertFalse(quizas(ahora=AHORA + DIA))

    def test_apagado_no_sale_nada(self):
        self.assertFalse(self.decidir(activo=False)["activo"])
        self.assertFalse(descubrir_x.quizas_recoger(True, ahora=AHORA, lanzar=self.lanzar))
        self.assertTrue(self.refrescar()["aviso"])
        self.recoger()
        self.assertEqual((self.lanzados, self.pedido), ([], []))
        self.assertTrue(self.decidir(activo=True)["activo"])

    def test_una_pasada_que_se_rompe_no_se_repite_en_cada_vuelta(self):
        self.archivo.write_text("{", "utf-8")
        with self.assertRaises(descubrir_x.ErrorDescubrir):
            descubrir_x.recoger(ahora=AHORA)
        self.assertFalse(descubrir_x.quizas_recoger(True, ahora=AHORA + 60, lanzar=self.lanzar))

    def test_con_lo_de_la_persona_ilegible_el_vigilante_no_hace_nada(self):
        (self.dir / "persona.json").write_text("{", "utf-8")
        self.assertFalse(descubrir_x.quizas_recoger(True, ahora=AHORA, lanzar=self.lanzar))

    def test_dos_a_la_vez_no(self):
        from gestor_modelos import util
        with util.cerrojo(descubrir_x.CERROJO):
            salida = {}
            import threading
            hilo = threading.Thread(target=lambda: salida.update(self.refrescar()))
            hilo.start()
            hilo.join()
        self.assertEqual((self.lanzados, salida["buscando"]), ([], True))
        self.assertTrue(salida["aviso"])

    def test_miles_de_guardados_se_ven_en_menos_de_un_segundo(self):
        self.guardar(*(guardado(n, "blood compiler y otras palabras " * 8, f"https://github.com/org{n % 300}/proyecto{n % 900}",
                                nombra=f"proyecto{n % 900}") for n in range(4000)))
        inicio = time.process_time()
        self.ver()
        self.assertLess(time.process_time() - inicio, 1.0)


class ContratoTests(Base):
    def test_la_orden_llega_por_el_servicio(self):
        salida = app_api.despachar(["x-descubrir", "ver", "--json-stdin"], io.StringIO('{"version_contrato": 1}'))
        self.assertEqual(set(salida), {"version_contrato", "estado", "error", "activo", "actualizado", "buscando", "aviso", "proximo_permitido",
                                       "intereses", "silenciados", "hallazgos", "sin_respuesta"})
        for argv, entrada in ((["x-descubrir", "otra", "--json-stdin"], '{"version_contrato": 1}'), (["x-descubrir", "ver", "--json-stdin"], '{"version_contrato": 2}'),
                              (["x-descubrir", "ver", "--json-stdin"], '{"version_contrato": 1, "x": 1}')):
            self.assertEqual(app_api.despachar(argv, io.StringIO(entrada))["estado"], "error")

    def test_las_pistas_de_la_persona_no_sirven_de_pista(self):
        self.assertIn("compiler", gustos._pistas_de_serie()["blood"])
        self.assertTrue(all(nombre in {gustos.clave(n) for _, n, _ in categorias_x.DE_SERIE} for nombre in gustos._pistas_de_serie()))


if __name__ == "__main__":
    unittest.main()
