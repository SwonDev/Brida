"""Quién usa cada modelo, qué se ha medido, qué falló y qué le falta, con los datos que Brida ya guarda."""
from __future__ import annotations

import json
import sqlite3
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import (actualizaciones, alta, artefactos, autoajuste, busqueda_semantica, catalogo_magnitude, componentes,
                            estado, estado_sistema, generaciones, grafo, historial, indice_instalados,
                            inventario_almacenamientos, medidas, mejoras_modelo, memoria, motores, novedades, operaciones, procesos, rutas)
from gestor_modelos.pruebas import _parches_motores as parches_motores

REPO = "org/Modelo-GGUF"
SHA = "a" * 40
CATALOGO = {
    "modelo-a": {"nombre": "Modelo A", "motor": "llamacpp", "motores": {"llamacpp": {}, "omlx": {}},
                 "origen_descarga": {"fuente": "huggingface", "repo": REPO, "commit": SHA}},
    "modelo-b": {"nombre": "Modelo B", "motor": "omlx", "borradores_disponibles": ["/pesos/b/draft-b.gguf"]},
}


REGISTRO_REAL = motores.registro()


class FuentesGrafo(unittest.TestCase):
    """Dos modelos de muestra y las fuentes de las que lee el grafo, sin tocar las reales."""

    def setUp(self):
        carpeta = tempfile.TemporaryDirectory()
        self.addCleanup(carpeta.cleanup)
        self.tmp = Path(carpeta.name)
        self.peticiones = []
        self.salud = {}
        self.entradas = []
        self.aprendido = []
        self.medidas = {}
        self.memoria = {}
        self.disco = (None, None)
        self.cache = self.tmp / "actualizaciones.json"
        self.borrador = str(self.tmp / "draft-b.gguf")
        Path(self.borrador).write_bytes(b"GGUF")
        self.catalogo = {**CATALOGO, "modelo-b": {**CATALOGO["modelo-b"], "borradores_disponibles": [self.borrador]}}
        for objeto, nombre, valor in (
            (historial, "DB", str(self.tmp / "h.sqlite3")), (historial, "PETICIONES", str(self.tmp / "p.jsonl")),
            (historial, "CURSOR", str(self.tmp / "c.json")), (actualizaciones, "CACHE", str(self.cache)),
            (alta, "PENDIENTES", str(self.tmp / "pendientes.json")),
            (rutas, "HARNESSES_CONECTADOS", str(self.tmp / "conectados.json")),
            (rutas, "guardados_x", lambda: str(self.tmp / "guardados.json")), (novedades, "CACHE_X", str(self.tmp / "x.json"))):
            self._parche(parches_motores.parchear(objeto, nombre, valor))
        for objeto, nombre, funcion in (
            (estado_sistema, "_catalogo", lambda: self.catalogo),
            (mejoras_modelo, "_ruta", lambda: str(self.tmp / "mejoras.json")),
            (motores, "registro", lambda: {"llamacpp": {"nombre": "llama.cpp"}, "omlx": {"nombre": "oMLX"}}),
            (estado, "instancias", lambda: {"omp": (8001, 9001), "programar": (8002, 9002), "studio": (8003, 9003)}),
            (procesos, "escucha", lambda puerto, espera=0.05: puerto in self.salud),
            (procesos, "http_json", lambda puerto, ruta, espera=2.0: self.salud.get(puerto)),
            (estado_sistema, "_ultimas_peticiones", lambda: {}),
            (medidas, "representativas", lambda: self.medidas), (memoria, "_leer", lambda: self.memoria),
            (operaciones, "historial", lambda **_: {"entradas": self.entradas}),
            (artefactos, "locales_hf", lambda repo: []), (indice_instalados, "leer", lambda: []),
            (inventario_almacenamientos, "recoger", lambda catalogo: {}), (componentes, "mapa", lambda: {}),
            (generaciones, "listar", lambda datos: {"elementos": []}),
            (catalogo_magnitude, "aceleradores_repo", lambda repo: []),
            (actualizaciones, "_estado_local", lambda carpeta, archivos=None: self.disco),
            (autoajuste, "informe", lambda: {"modelos": self.aprendido}),
            (busqueda_semantica, "_fichas_hf_cache", lambda: {REPO: {"base_model": "marca/Modelo-9B"}})):
            self._parche(parches_motores.parchear(objeto, nombre, side_effect=funcion))

    def _parche(self, parche):
        parche.start()
        self.addCleanup(parche.stop)

    def _usar(self, instancia, modelo, veces=1):
        with open(self.tmp / "p.jsonl", "a", encoding="utf-8") as f:
            for _ in range(veces):
                f.write(json.dumps({"ts": time.time(), "instancia": instancia, "modelo": modelo, "motor": "omlx"}) + "\n")
        historial.ingerir()

    def comprobado(self, estado="al_dia", *, ts=None, revision=SHA, local=None, **cambios):
        """Deja la última comprobación de actualizaciones de `modelo-a` en ese estado."""
        fila = {"id": "modelo-a", "origen": "huggingface", "estado": estado, "disponible": None,
                "instalado": {"repo": REPO, "revision": revision}, **cambios}
        self.cache.write_text(json.dumps({"ts": time.time() if ts is None else ts, "modelos": [fila],
                                          "local": {"modelo-a": local or {}}}), encoding="utf-8")

    def consultar(self, ident):
        return grafo.consultar({"version_contrato": 1, "id": ident})

    def relaciones(self, ident, tipo):
        return [r for r in self.consultar(ident)["relaciones"] if r["tipo"] == tipo]


class GrafoHechosTests(FuentesGrafo):
    def test_harness_que_uso_el_modelo_en_los_dos_sentidos(self):
        self._usar("omp", "modelo-a", 3)
        self._usar("studio", "modelo-a")      # otro equipo, no un harness
        self._usar("programar", "retirado")   # ya no está en el catálogo
        ida, = self.relaciones("modelo:modelo-a", "harness")
        self.assertEqual((ida["nodo"]["id"], ida["nodo"]["etiqueta"], ida["estado"], ida["evidencia"]),
                         ("harness:omp", "OMP", "verificado", "peticiones"))
        self.assertEqual((ida["datos"]["peticiones"], ida["datos"]["en_uso"]), (3, False))
        vuelta, = self.relaciones("harness:omp", "harness")
        self.assertEqual((vuelta["sentido"], vuelta["nodo"]["id"]), ("entrante", "modelo:modelo-a"))
        for sin_modelos in ("harness:studio", "harness:programar"):
            self.assertEqual(self.consultar(sin_modelos)["error"]["codigo"], "no_encontrado", sin_modelos)
        # Un modelo que nadie ha usado lo dice, no se inventa un harness.
        self.assertEqual([r["estado"] for r in self.relaciones("modelo:modelo-b", "harness")], ["desconocido"])

    def test_la_ultima_vez_se_da_en_hora_local(self):
        self._usar("omp", "modelo-a", 2)
        with sqlite3.connect(historial.DB) as c:   # y lo que una Brida anterior apuntó en hora local
            c.execute("INSERT INTO horas (hora, modelo, motor, version, instancia, peticiones) "
                      "VALUES ('2025-01-01T10', 'modelo-a', 'omlx', '?', 'omp', 5)")
        from gestor_modelos import grafo_hechos
        self.assertEqual(grafo_hechos._peticiones(), {("omp", "modelo-a"): {
            "peticiones": 7, "ultima": time.strftime("%Y-%m-%d %H:00:00")}})

    def test_harness_en_uso_ahora(self):
        self.salud = {8002: {"status": "ok", "modelo": "modelo-b"}, 8001: {"status": "ok", "modelo": None}}
        ida, = self.relaciones("modelo:modelo-b", "harness")
        self.assertEqual((ida["nodo"]["id"], ida["evidencia"], ida["datos"]["en_uso"]),
                         ("harness:programar", "gestor.health", True))
        self.assertEqual(self.relaciones("harness:programar", "harness")[0]["nodo"]["id"], "modelo:modelo-b")

    def test_el_repositorio_encuentra_los_datos_guardados_por_id(self):
        self._usar("omp", "modelo-a")
        self.assertEqual(self.relaciones(f"modelo:{REPO}", "harness")[0]["nodo"]["id"], "harness:omp")

    def test_motores_declarados_como_diccionario(self):
        self.assertEqual({r["nodo"]["id"] for r in self.relaciones("modelo:modelo-a", "motor_compatible")},
                         {"motor:llamacpp", "motor:omlx"})
        self.assertIn("modelo:modelo-a", {r["nodo"]["id"] for r in self.relaciones("motor:omlx", "motor_compatible")})

    def test_medida_y_ajuste_aprendido(self):
        self.medidas = {"modelo-a": {"llamacpp": {"benchmark": {
            "fecha": "2026-12-01 10:00:00", "contexto": 8192, "tok_s_mediana": 42.5, "ttft_visible_mediana_s": 0.4}}}}
        self.memoria = {"modelo-a": {"llamacpp": {"actualizado": "2026-12-02 10:00:00", "puntos": [
            {"contexto": 4096, "huella_gib": 10.0, "pico_gib": 0.5}, {"contexto": 8192, "huella_gib": 11.0}]},
            "omlx": {"puntos": []}}}
        medida, = self.relaciones("modelo:modelo-a", "medida")
        self.assertEqual((medida["nodo"]["etiqueta"], medida["nodo"]["datos"]["tok_s"], medida["nodo"]["datos"]["ttft_s"]),
                         ("llama.cpp", 42.5, 0.4))
        ajuste, = self.relaciones("modelo:modelo-a", "ajuste")
        self.assertEqual((ajuste["nodo"]["id"], ajuste["nodo"]["datos"]["puntos"]), ("ajuste:llamacpp:modelo-a", 2))
        for nodo in (medida["nodo"]["id"], ajuste["nodo"]["id"]):
            self.assertIn("modelo:modelo-a", {r["nodo"]["id"] for r in self.consultar(nodo)["relaciones"]}, nodo)

    def test_fallo_con_su_reparacion(self):
        def entrada(n, dia, resultado, tipo="actualizacion_modelo", objeto=REPO, titulo="Actualización de modelo"):
            return {"id": f"trabajo:{n}", "fecha": f"2026-12-0{dia} 10:00:00", "tipo": tipo, "titulo": titulo,
                    "objeto": objeto, "resultado": resultado, "detalle": "sin espacio" if resultado == "fallido" else None}
        self.entradas = [
            entrada(1, 1, "completado"), entrada(2, 2, "fallido"), entrada(3, 3, "completado", tipo="benchmark"),
            entrada(4, 4, "completado"), entrada(5, 5, "completado", "gestion_modelo", "modelo-a", "Restauración del modelo"),
            entrada(6, 6, "fallido", objeto="otro/modelo"), entrada(7, 7, "fallido", objeto="modelo-a")]
        self.assertEqual({r["nodo"]["id"] for r in self.relaciones("modelo:modelo-a", "incidencia")},
                         {"incidencia:trabajo:2", "incidencia:trabajo:7"})
        self.assertEqual({r["nodo"]["id"] for r in self.relaciones("modelo:modelo-a", "reparacion")},
                         {"reparacion:trabajo:4", "reparacion:trabajo:5"})
        # El fallo lleva a lo que lo resolvió; uno sin resolver no inventa reparación.
        self.assertEqual([r["nodo"]["id"] for r in self.relaciones("incidencia:trabajo:2", "reparacion")],
                         ["reparacion:trabajo:4"])
        self.assertEqual(self.relaciones("incidencia:trabajo:7", "reparacion"), [])

    def test_un_respaldo_no_arregla_un_traslado(self):
        def gestion(n, dia, resultado, titulo):
            return {"id": f"trabajo:{n}", "fecha": f"2026-12-0{dia} 10:00:00", "tipo": "gestion_modelo",
                    "titulo": titulo, "objeto": "modelo-a", "resultado": resultado, "detalle": None}
        self.entradas = [gestion(1, 4, "fallido", "Traslado del modelo"),
                         gestion(2, 5, "completado", "Respaldo del modelo")]
        self.assertEqual(self.relaciones("incidencia:trabajo:1", "reparacion"), [])
        self.assertEqual(self.relaciones("modelo:modelo-a", "reparacion"), [])
        self.entradas.append(gestion(3, 6, "completado", "Traslado del modelo"))
        self.assertEqual([r["nodo"]["id"] for r in self.relaciones("incidencia:trabajo:1", "reparacion")],
                         ["reparacion:trabajo:3"])

    def test_mejoras_disponibles_con_su_accion(self):
        self.comprobado(local={"mejoras": [{"clase": "vision", "archivo": "mmproj-F16.gguf", "bytes": 900}]})
        vision, = self.relaciones("modelo:modelo-a", "mejora")
        self.assertEqual((vision["nodo"]["datos"], vision["nodo"]["accion"]),
                         ({"clase": "vision", "archivo": "mmproj-F16.gguf", "bytes": 900, "en_disco": False},
                          {"tipo": "cambiar_mejora", "clase": "vision", "activar": True}))
        # El motor que usa el segundo modelo no lee borradores: se dice, y solo se enseña el archivo.
        borrador, sin_comprobar = self.relaciones("modelo:modelo-b", "mejora")[::-1]
        self.assertEqual((sin_comprobar["estado"], sin_comprobar["nodo"]["datos"]), ("desconocido", {"motivo": "nunca"}))
        self.assertEqual(borrador["nodo"]["accion"], {"tipo": "mostrar_archivo", "ruta": self.borrador})
        self.assertTrue(borrador["nodo"]["datos"]["otro_motor"])
        self.assertEqual(self.relaciones(borrador["nodo"]["id"], "mejora")[0]["nodo"]["id"], "modelo:modelo-b")
        # Cuando ya tiene el proyector, deja de ofrecerse.
        proyector = self.tmp / "mmproj.gguf"
        proyector.touch()
        con_vision = {**CATALOGO, "modelo-a": {**CATALOGO["modelo-a"], "vision": True, "mmproj": str(proyector)}}
        with mock.patch.object(estado_sistema, "_catalogo", return_value=con_vision):
            self.assertEqual([r["estado"] for r in self.relaciones("modelo:modelo-a", "mejora")], ["ninguno"])

    def _escribir(self, nombre, datos):
        (self.tmp / nombre).write_text(json.dumps(datos), encoding="utf-8")

    def test_programa_conectado_que_aun_no_lo_ha_usado(self):
        self._escribir("conectados.json", {"conexiones": {
            "claude-code": {"automatica": True, "modelo": {"idBackend": "modelo-b"}},
            "codex": {"modelo": {"idBackend": "retirado"}}, "roto": None}})
        ida, = self.relaciones("modelo:modelo-b", "harness")
        self.assertEqual((ida["nodo"]["id"], ida["evidencia"], ida["datos"]["conectado"], ida["datos"]["peticiones"]),
                         ("harness:claude-code", "harnesses.conexiones", True, 0))
        self.assertEqual([r["nodo"]["id"] for r in self.relaciones("harness:claude-code", "harness")], ["modelo:modelo-b"])

    def test_lo_que_brida_ajusto_por_el_uso_dice_por_que_y_con_que_medida(self):
        self.aprendido = [{"id": "modelo-a", "campo": "parallel_slots", "motivo": "Atiende 3 a la vez", "medida": "+12 %",
                           "desde": time.time()}, {"id": "modelo-b", "campo": "parallel_slots", "motivo": "otro"}]
        ajuste, = self.relaciones("modelo:modelo-a", "ajuste")
        self.assertEqual((ajuste["nodo"]["datos"]["motivo"], ajuste["nodo"]["datos"]["medida"], ajuste["evidencia"]),
                         ("Atiende 3 a la vez", "+12 %", "autoajuste.informe"))
        self.assertEqual([r["nodo"]["id"] for r in self.relaciones(ajuste["nodo"]["id"], "ajuste")], ["modelo:modelo-a"])

    def test_hallazgos_guardados_y_recogidos_de_x_en_los_dos_sentidos(self):
        def guardado(n, texto, url=None, entidad=None):
            return {"raiz": {"usuario": "ana", "urlCanonica": f"https://x.com/ana/status/{n}", "texto": texto,
                             "enlaces": [{"url": url}] if url else []}, "respuestas": [],
                    "procedencia": {"capturadaEn": 1_790_000_000 + n},
                    "marcador": {"entidades": [{"canonicalId": entidad}]} if entidad else None}
        self._escribir("guardados.json", {"version": 3, "elementos": [
            guardado(1, "Mirad esto", url=f"https://huggingface.co/{REPO}"), guardado(2, "Un truco", entidad="marca/Modelo-9B"),
            guardado(3, "El Modelo-9B vuela en Mac"), guardado(4, "Modelo-9B-Instruct es otro"), guardado(5, "Hablo de un modelo")]})
        self._escribir("x.json", {"ts": time.time(), "items": [
            {"tipo": "modelo", "enlace": "https://x.com/ana/status/1", "autor": "ana", "resumen": "repetido"},
            {"tipo": "modelo", "enlace": "https://x.com/luis/status/9", "autor": "luis", "fecha": "2026-12-20T10:00:00+00:00",
             "resumen": f"Nueva cuantización https://huggingface.co/{REPO}"}]})
        hallazgos = {r["nodo"]["id"]: r["nodo"] for r in self.relaciones("modelo:modelo-a", "hallazgo")}
        self.assertEqual(set(hallazgos), {f"hallazgo:https://x.com/ana/status/{n}" for n in (1, 2, 3)}
                         | {"hallazgo:https://x.com/luis/status/9"})
        self.assertTrue(hallazgos["hallazgo:https://x.com/ana/status/1"]["datos"]["guardado"], "lo guardado manda")
        luis = hallazgos["hallazgo:https://x.com/luis/status/9"]
        self.assertEqual((luis["etiqueta"], luis["datos"]["guardado"], luis["accion"]),
                         ("@luis", False, {"tipo": "abrir_enlace", "url": "https://x.com/luis/status/9"}))
        self.assertEqual([r["nodo"]["id"] for r in self.relaciones(luis["id"], "hallazgo")], ["modelo:modelo-a"])

    def test_una_publicacion_antigua_lleva_a_su_modelo_aunque_haya_muchas_mas(self):
        (self.tmp / "guardados.json").write_text(json.dumps({"version": 1, "elementos": [
            {"raiz": {"usuario": "ana", "urlCanonica": f"https://x.com/ana/status/{n}", "texto": f"Probando {REPO}",
                      "fecha": 1_700_000_000 + n, "enlaces": []}} for n in range(25)]}), encoding="utf-8")
        for n in (24, 0):
            with self.subTest(publicacion=n):
                self.assertEqual([r["nodo"]["id"] for r in self.relaciones(f"hallazgo:https://x.com/ana/status/{n}", "hallazgo")],
                                 ["modelo:modelo-a"])
        # La ficha del modelo sigue enseñando solo las últimas.
        self.assertEqual({r["nodo"]["id"] for r in self.relaciones("modelo:modelo-a", "hallazgo")},
                         {f"hallazgo:https://x.com/ana/status/{n}" for n in range(5, 25)})

    def test_no_haber_ninguno_no_es_no_saberlo(self):
        def estados():
            return {r["tipo"]: r["estado"] for r in self.consultar("modelo:modelo-a")["relaciones"]
                    if r["tipo"] in ("medida", "ajuste", "mejora", "hallazgo", "incidencia")}
        self.assertEqual(estados(), dict.fromkeys(("medida", "ajuste", "mejora", "hallazgo"), "desconocido"))
        self._escribir("x.json", {"ts": time.time(), "items": []})
        self.comprobado()
        self.assertEqual((estados()["mejora"], estados()["hallazgo"]), ("ninguno", "ninguno"))
        ninguna, = self.relaciones("modelo:modelo-a", "mejora")
        self.assertTrue(ninguna["nodo"]["datos"]["fecha"], "dice cuándo se comprobó")

    def test_una_fuente_rota_no_tumba_la_ficha(self):
        self._usar("omp", "modelo-a")
        (self.tmp / "h.sqlite3").write_bytes(b"roto")
        with mock.patch.object(operaciones, "historial", side_effect=OSError("disco")):
            self.assertEqual(self.consultar("modelo:modelo-a")["estado"], "ok")


class MejorasDelRepositorioTests(unittest.TestCase):
    INFO = {"sha": SHA, "archivos": [
        {"ruta": "modelo-Q4_K_M.gguf", "tam": 100}, {"ruta": "mmproj-F16.gguf", "tam": 20},
        {"ruta": "mmproj-Q8_0.gguf", "tam": 10}, {"ruta": "mtp/modelo-draft.gguf", "tam": 5}, {"ruta": "README.md"}]}

    def _mejoras(self, *locales):
        return actualizaciones._mejoras_hf({"_pesos": dict.fromkeys(locales)}, self.INFO)

    def test_solo_lo_que_falta(self):
        self.assertEqual(self._mejoras("modelo-Q4_K_M.gguf"), [
            {"clase": "vision", "archivo": "mmproj-Q8_0.gguf", "bytes": 10},
            {"clase": "borrador", "archivo": "mtp/modelo-draft.gguf", "bytes": 5}])
        self.assertEqual([m["clase"] for m in self._mejoras("modelo-Q4_K_M.gguf", "mmproj-F16.gguf")], ["borrador"])
        self.assertEqual(self._mejoras("model.safetensors"), [])

    def test_se_conservan_si_el_repositorio_no_responde(self):
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(actualizaciones, "CACHE", str(Path(tmp) / "a.json")), \
                mock.patch.object(actualizaciones, "inaccesible", return_value=False), \
                mock.patch.object(actualizaciones, "generacion", return_value="g"), \
                mock.patch.object(actualizaciones, "_estado_local", return_value=(None, None)), \
                mock.patch.object(actualizaciones, "_pesos_locales", return_value={"modelo-Q4_K_M.gguf": None}):
            def comprobar(info):
                actualizaciones.comprobar(llamadas={"info_hf": info, "token": lambda _: None}, sidecars=[], recursos=[],
                                          catalogo={"modelo-a": CATALOGO["modelo-a"]})
                return json.loads(Path(actualizaciones.CACHE).read_text(encoding="utf-8"))
            primera = comprobar(lambda repo, token: self.INFO)
            self.assertEqual([m["clase"] for m in primera["local"]["modelo-a"]["mejoras"]], ["vision", "borrador"])
            self.assertNotIn("_mejoras", primera["modelos"][0])

            def sin_red(repo, token):
                raise OSError("sin red")
            self.assertEqual(comprobar(sin_red)["local"]["modelo-a"]["mejoras"], primera["local"]["modelo-a"]["mejoras"])


if __name__ == "__main__":
    unittest.main()
