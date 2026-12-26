"""Datos envejecidos: un campo nulo o ausente, un archivo vacío o a medio escribir. Ninguna sección cae por una ficha mala.

El estado es sintético, con la misma forma que deja un Mac con meses de uso: motores actualizados y sin actualizar, medidas,
peticiones, trabajos, recomendaciones y novedades. Cada caso estropea una sola cosa y repite las lecturas que la usan.
"""
from __future__ import annotations

import copy
import json
import os
import time
import unittest
from unittest import mock

from gestor_modelos import (actualizaciones_elemento, app_api, autoaprovision, benchmark_multimedia, errores_internos, estado,
                            generar_recursos, historial, limpieza_motores, medidas, motores, novedades, recomendaciones, rutas, util)

AHORA = time.time()
MODELOS = {"uno-4b": {"nombre": "Uno 4B", "motor": "llamacpp", "contexto": 32768, "puerto": 8801, "servicio": None, "compartido": None,
                      "pesos_gib": 4.0, "vision": False, "motores": {"llamacpp": {"ruta": "/no/existe/uno.gguf"}}},
           "dos-8b": {"nombre": "Dos 8B", "motor": "mlx-serve", "contexto": 65536, "pesos_gib": 8.0}}
CANDIDATO = {"repo": "ejemplo/uno-GGUF", "origen": "ejemplo/uno", "motor": "llamacpp", "vision": False, "contexto": 32768,
             "puntuacion": 0.8, "nivel": "objetivo", "tok_s": 40.0, "tok_s_ref": 30, "profundidad_ref": 32768,
             "a_32k": {"contexto": 32768, "cabe": True, "memoria_gib": 6.0, "margen_gib": 20.0},
             "tendencia_hf": {"trending_score": 10, "likes": 200, "modificado": "2026-12-01"},
             "evaluaciones": {"repo": "ejemplo/uno", "propio": True, "verificados": 0, "resultados": [
                 {"dataset": "ejemplo/prueba", "tarea": "t", "valor": 70.5, "fecha": "2026-11-01"}]}}
NOVEDAD = {"nombre": "motor-x", "repo": "ejemplo/motor-x", "enlace": "https://example.com", "fuente": "GitHub", "fecha": "2026-12-01",
           "actualizado": "2026-12-20T00:00:00Z", "resumen": "un motor", "topics": ["mlx"], "categoria": "motor_texto", "estrellas": 5}
PETICION = {"ts": AHORA - 60, "id": "a1", "instancia": "mcode", "modelo": "uno-4b", "motor": "llamacpp", "stream": True, "prompt_tokens": 100,
            "completion_tokens": 20, "total_s": 2.0, "ttft_s": 0.5, "cached_tokens": 50, "prefill_s": 0.4, "decode_tok_s": 40.0}
GENERADO = {"id": "0a1b2c3d", "tipo": "generar", "estado": "completado", "creado": AHORA - 100, "actualizado": AHORA - 50, "meta": {
    "receta": {"tipo": "imagen", "modo": "txt2img", "motor_id": "mflux", "parametros": {"ancho": 512, "alto": 512, "pasos": 4},
               "modelo": {"id": "m", "revision": "r"}, "plantilla": {"id": "p"}, "componentes": {"vae": {"id": "v"}},
               "loras": [{"id": "l", "peso": 1.0}]},
    "metricas": {"total_s": 10.0, "generacion_s": 8.0, "pasos": 4}}}
ESTADO = {
    "estado.json": {"mtplx": {"instalada": "2.13.3", "prueba": "bien", "resultado": "3.1.0: no se pudo", "comprobado": "2026-12-22 13:52:16",
                              "fallo": {"version": "3.1.0", "en": AHORA - 9e4}},
                    "ollama": {"instalada": "v0.40.26", "fallo": None, "resultado": "actualizado", "suceso": "actualizado",
                               "resultado_en": "2026-12-25T04:28:23Z", "comprobado": "2026-12-25T04:28:23Z"}},
    "versiones.json": {"ollama": "v0.40.26", "mtplx": None},
    "ubicacion-motores.json": {"mflux": {"ubicacion": "nvme", "desde": "/x", "job_id": "1", "origen_conservado": None}},
    "motores-instalados.json": {"mflux": {"version": "0.25.0", "versiones": ["0.25.0"], "sha256": None}},
    "motores-integrados.json": {"automatica": True, "motores": {
        "gen-x": {"repo": "ejemplo/x", "procedencia": {"url": "https://example.com", "licencia": "MIT"}, "autorizado": None,
                  "estado": "rechazado", "causa": "licencia", "fecha": AHORA},
        "gen-y": {"repo": "ejemplo/y", "procedencia": {"url": "https://example.com"}, "estado": "rechazado", "causa": "licencia",
                  "fecha": AHORA}}},
    "motores-malos.json": {"comfyui": ["v0.47.0"], "haru-mlx": [{"version": "c-1", "motivo": "no arranca", "fecha": "2026-12-23T03:36:45Z",
                                                                "backend": "x", "causa": "version"}]},
    "actualizaciones-elementos.json": {
        "version_contrato": 1, "canales": {"motor:mflux": {"canal": "estable", "fijada": None, "automatico": True, "autorizacion": None}},
        "comprobado": {"motor:mtplx": {"ts": AHORA, "instalada": None, "estado": "actualizacion", "disponible": "3.1.0", "detalle": None,
                                       "info": {"version": "3.1.0", "publicada": None}}},
        "snapshots": {"s1": {"elemento": "motor:mtplx", "categoria": "motor", "creado": None, "archivo": "s1.json"}},
        "global": {}, "pasada_motores": AHORA, "pasada_completa": AHORA, "ultimo_automatico": {"fallidos": 1}},
    "autoaprovision-disparador.json": {"version": 1, "ancla": {"mono": 1.0, "muro": 2.0}, "eventos": {"ocio": AHORA}, "lease": None,
                                       "pendiente": None, "reintento": {"fallos": 0, "hasta": 0.0},
                                       "ultima": {"motivo": "ocio", "clave": "ocio", "fecha": AHORA, "aplicar": False, "estado": "ok",
                                                  "error": None, "resumen": {"fallidos": 1}}},
    "recomendaciones.json": {"fecha": "2026-12-25 22:55", "candidatos": [CANDIDATO, {**CANDIDATO, "repo": "ejemplo/dos-GGUF"}],
                             "versiones_de_lo_instalado": [], "descartes": {}},
    "novedades-motores.json": {"ts": AHORA, "fuentes": ["GitHub"], "errores": [], "novedades": [NOVEDAD, {**NOVEDAD, "repo": "ejemplo/y"}]},
    "medidas.jsonl": [{"fecha": "2026-12-06 22:47:00", "tipo": "embeddings", "modelo": "uno-4b", "motor": "llamacpp", "textos_s": 5.0,
                       "estado": "ok", "job_id": None}, {"fecha": "2026-12-06 22:48:00", "tipo": "benchmark", "modelo": "uno-4b",
                                                         "motor": "llamacpp", "resumen": {"tok_s": 40.0}, "revision": None}],
    "peticiones.jsonl": [PETICION, {**PETICION, "id": "a2"}],
    "trabajos/0a1b2c3d.json": GENERADO, "trabajos/0a1b2c3e.json": {**GENERADO, "id": "0a1b2c3e"},
}
FALTA = object()


def puntos(valor, camino=()):
    """Cada campo y cada ficha; de las listas, la primera."""
    if isinstance(valor, dict):
        for clave, v in valor.items():
            yield (*camino, clave)
            yield from puntos(v, (*camino, clave))
    elif isinstance(valor, list) and valor:
        yield (*camino, 0)
        yield from puntos(valor[0], (*camino, 0))


def con(valor, camino, nuevo):
    copia = copy.deepcopy(valor)
    sitio = copia
    for clave in camino[:-1]:
        sitio = sitio[clave]
    if nuevo is FALTA:
        del sitio[camino[-1]]
    else:
        sitio[camino[-1]] = nuevo
    return copia


def escrito(nombre: str, valor) -> bytes:
    if nombre.endswith(".jsonl"):
        return "".join(json.dumps(f) + "\n" for f in valor).encode()
    return json.dumps(valor).encode()


def safetensors_valido() -> bytes:
    """Un safetensors mínimo que de verdad se puede cargar: cabecera con un tensor y su cuerpo."""
    cabecera = json.dumps({"peso": {"dtype": "F16", "shape": [1], "data_offsets": [0, 2]}},
                          separators=(",", ":")).encode()
    return len(cabecera).to_bytes(8, "little") + cabecera + b"\0\0"


class DatosEnvejecidos(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        for nombre, valor in ESTADO.items():
            self.poner(rutas.estado(nombre), escrito(nombre, valor))
        self.catalogo = os.path.join(rutas.ESTADO, "catalogo-envejecido.json")
        self.poner(self.catalogo, escrito("", {"modelos": MODELOS}))
        for objeto, nombre, valor in ((estado, "CATALOGO", self.catalogo), (medidas, "RUTA", rutas.estado("medidas.jsonl")),
                                      (historial, "PETICIONES", rutas.estado("peticiones.jsonl")),
                                      (errores_internos, "anotar", self.anotar)):
            p = mock.patch.object(objeto, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        self.error = None

    def poner(self, ruta, contenido):
        if not os.path.exists(ruta):
            self.addCleanup(lambda: os.path.exists(ruta) and os.unlink(ruta))
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "wb") as f:
            f.write(contenido)

    def anotar(self, _orden, error):
        self.error = error

    def orden(self, *argv):
        """Una orden de verdad: la que falla por dentro responde «error interno» y aquí se ve cuál es."""
        self.error = None
        respuesta = app_api.despachar(list(argv))
        if self.error is not None:
            raise self.error
        return respuesta

    def historial_desde_cero(self):
        for ruta in (historial.CURSOR, historial.DB):
            if os.path.exists(ruta):
                os.unlink(ruta)
        return historial.ingerir()

    def lecturas(self) -> dict:
        """Por archivo, lo que lo lee y cuántas fichas buenas tienen que seguir saliendo pase lo que pase con la primera."""
        registro = {i: motores.registro()[i] for i in ("mtplx", "ollama", "mflux", "comfyui", "haru-mlx")}

        def elementos():   # la fila de cada motor, sin las de todo el catálogo: son cientos de casos
            return len([actualizaciones_elemento._elemento_motor(i, m, actualizaciones_elemento._leer(), AHORA)
                        for i, m in registro.items()])
        ajeno = lambda: len([limpieza_motores._versiones_viejas(i, m) for i, m in registro.items()])  # noqa: E731
        return {
            "estado.json": ((ajeno, 5), (elementos, 5)),
            "ubicacion-motores.json": ((lambda: len([motores.en_nvme(i) for i in motores.registro()]), len(motores.registro())),),
            "motores-integrados.json": ((lambda: len(self.orden("motores-integrados", "--json")["motores"]), 1),),
            "motores-malos.json": ((elementos, 5),),
            "actualizaciones-elementos.json": ((elementos, 5), (lambda: len(actualizaciones_elemento.historial(
                {"version_contrato": 1, "elemento": "motor:mtplx"})), 1)),
            "autoaprovision-disparador.json": ((lambda: len(autoaprovision._vista("ok")), 7),),
            "recomendaciones.json": ((lambda: len(recomendaciones.leer_con_senales()["candidatos"]), 1),),
            "novedades-motores.json": ((lambda: len(recomendaciones.leer_con_senales()["candidatos"]), 2),
                                       (lambda: len(novedades.leer_cache_motores()), 1)),
            "medidas.jsonl": ((lambda: len(medidas.leer()), 1), (lambda: len(benchmark_multimedia.leer()["medidas"]), 2)),
            "peticiones.jsonl": ((self.historial_desde_cero, 1),),
            "trabajos/0a1b2c3d.json": ((lambda: len(benchmark_multimedia.leer()["medidas"]), 2),),
        }

    def comprobar(self, nombre, ruta, contenido, que, lecturas, minimo=True):
        self.poner(ruta, contenido)
        for lectura, quedan in lecturas:
            with self.subTest(archivo=nombre, que=que):
                n = lectura()
                if minimo:
                    self.assertGreaterEqual(n, quedan, "la sección perdió más que la ficha mala")

    def test_un_campo_nulo_o_ausente_solo_quita_su_ficha(self):
        for nombre, lecturas in self.lecturas().items():
            valor, ruta = ESTADO[nombre], rutas.estado(nombre)
            for camino in puntos(valor):
                # Lo que contiene las fichas sí se lleva la lista consigo: entonces basta con que responda.
                dentro = camino[-1] if camino else None
                entera = dentro in ("candidatos", "motores", "novedades") and len(camino) == 1
                for que, nuevo in (("nulo", None), ("falta", FALTA)):
                    self.comprobar(nombre, ruta, escrito(nombre, con(valor, camino, nuevo)), f"{'/'.join(map(str, camino))} {que}",
                                   lecturas, minimo=not entera)
            self.poner(ruta, escrito(nombre, valor))

    def test_un_archivo_vacio_a_medias_o_de_otra_forma_no_tira_la_lectura(self):
        for nombre, lecturas in self.lecturas().items():
            entero, ruta = escrito(nombre, ESTADO[nombre]), rutas.estado(nombre)
            for que, contenido in (("vacío", b""), ("a medias", entero[:len(entero) // 2]), ("lista", b"[]"), ("nulo", b"null"),
                                   ("objeto", b"{}"), ("binario", b"\xff\xfe\x00")):
                self.comprobar(nombre, ruta, contenido, que, lecturas, minimo=False)
            self.poner(ruta, entero)

    def test_una_linea_a_medias_conserva_las_anteriores(self):
        entero = escrito("medidas.jsonl", ESTADO["medidas.jsonl"])
        self.poner(rutas.estado("medidas.jsonl"), entero[:-20])
        self.assertEqual(len(medidas.leer()), 1)

    def test_la_ficha_de_un_peso_con_otra_forma_no_deja_sin_recursos(self):
        for nombre in ("bueno", "malo"):
            self.poner(os.path.join(rutas.IMAGEN, "checkpoints", f"{nombre}.safetensors"), safetensors_valido())
        for ficha in (".civitai.json", ".hf.json"):
            for contenido in (b"[1]", b'"x"', b"null", b"", b"{"):
                with self.subTest(ficha=ficha, contenido=contenido):
                    self.poner(os.path.join(rutas.IMAGEN, "checkpoints", f"malo.safetensors{ficha}"), contenido)
                    vistos = {r["id"] for r in generar_recursos.recursos()}
                    self.assertLessEqual({"checkpoints/bueno.safetensors", "checkpoints/malo.safetensors"}, vistos)

    def test_un_modelo_malo_no_deja_sin_los_demas(self):
        for camino in puntos(MODELOS):
            for que, nuevo in (("nulo", None), ("falta", FALTA), ("texto", "x")):
                with self.subTest(camino=camino, que=que):
                    self.poner(self.catalogo, escrito("", {"modelos": con(MODELOS, camino, nuevo)}))
                    self.assertGreaterEqual(len(estado.catalogo()), 1)
        for contenido in (b"", b"[]", b"null", b"{", b'{"modelos": null}'):
            self.poner(self.catalogo, contenido)
            self.assertEqual(estado.catalogo(), {}, contenido)


if __name__ == "__main__":
    unittest.main()
