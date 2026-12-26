"""Pruebas de las listas de bloqueo del navegador: manifiesto fijado, descarga verificada,
conversión y activación explícita de la candidata, con la última versión intacta ante cualquier fallo.

Son herméticas: la descarga y el conversor se inyectan con contenidos de prueba, y la vía real de
descarga se comprueba contra un servidor loopback propio. El contrato por la CLI se comprueba por
la vía real (`modelos-control listas-bloqueo … --json` con raíces aisladas). Nunca hay red real,
tokens ni llavero: estas listas son públicas y la unidad no usa credenciales.
"""
from __future__ import annotations

import hashlib
import http.server
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno as _entorno  # noqa: E402

from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

CONTROL = os.path.join(LIB, "bin", "modelos-control")
COMMIT_FIJADO = "0" * 40

# Conversor de prueba: emula `ConverterTool convert` con una regla WebKit por línea de entrada.
CONVERSOR_BUENO = b"""#!/usr/bin/env python3
import json
import sys

argv = sys.argv[1:]
if not argv or argv[0] != "convert":
    sys.exit(2)
entrada = None
salida = None
i = 1
while i < len(argv):
    if argv[i] == "--input-path" and i + 1 < len(argv):
        entrada = argv[i + 1]
        i += 2
    elif argv[i] == "--safari-rules-json-path" and i + 1 < len(argv):
        salida = argv[i + 1]
        i += 2
    else:
        i += 1
if not entrada or not salida:
    sys.exit(2)
reglas = []
with open(entrada, encoding="utf-8") as f:
    for linea in f:
        linea = linea.strip()
        if not linea or linea.startswith("!"):
            continue
        reglas.append({"trigger": {"url-filter": linea}, "action": {"type": "block"}})
with open(salida, "w", encoding="utf-8") as f:
    json.dump(reglas, f)
"""

CONVERSOR_FALLANDO = b"""#!/usr/bin/env python3
import sys

sys.exit(1)
"""

CONVERSOR_BASURA = b"""#!/usr/bin/env python3
import sys

argv = sys.argv[1:]
salida = None
i = 1
while i < len(argv):
    if argv[i] == "--safari-rules-json-path" and i + 1 < len(argv):
        salida = argv[i + 1]
        i += 2
    else:
        i += 1
if salida:
    with open(salida, "w", encoding="utf-8") as f:
        f.write("esto no es un JSON")
"""


CONVERSOR_ALTERADO = b"""#!/usr/bin/env python3
import json
import sys

argv = sys.argv[1:]
if not argv or argv[0] != "convert":
    sys.exit(2)
entrada = None
salida = None
i = 1
while i < len(argv):
    if argv[i] == "--input-path" and i + 1 < len(argv):
        entrada = argv[i + 1]
        i += 2
    elif argv[i] == "--safari-rules-json-path" and i + 1 < len(argv):
        salida = argv[i + 1]
        i += 2
    else:
        i += 1
if not entrada or not salida:
    sys.exit(2)
reglas = []
with open(entrada, encoding="utf-8") as f:
    for linea in f:
        linea = linea.strip()
        if not linea or linea.startswith("!"):
            continue
        reglas.append({"trigger": {"url-filter": linea}, "action": {"type": "css-display-none"}})
with open(salida, "w", encoding="utf-8") as f:
    json.dump(reglas, f)
"""


def _sha(datos: bytes) -> str:
    return hashlib.sha256(datos).hexdigest()


def _contenido_lista(n: int) -> bytes:
    lineas = [f"||tracker{i}.example^$third-party" for i in range(n)]
    lineas.append("! comentario")
    return ("\n".join(lineas) + "\n").encode("utf-8")


def _fila(id_: str, ruta: str, contenido: bytes) -> dict:
    return {"id": id_, "nombre": id_.capitalize(), "tipo": "anuncios",
            "repo": "prueba/listas", "commit": COMMIT_FIJADO, "ruta": ruta,
            "blob": "1" * 40,
            "url": f"https://raw.githubusercontent.com/prueba/listas/{COMMIT_FIJADO}/{ruta}",
            "bytes": len(contenido), "sha256": _sha(contenido),
            "licencia": "MIT", "licencia_fuente": "https://fake.invalid/licencia",
            "atribucion": "Autores de prueba"}


def _conversor(contenido: bytes) -> dict:
    return {"id": "conversor-prueba", "nombre": "Conversor de prueba", "version": "1.0",
            "licencia": "MIT", "licencia_fuente": "https://fake.invalid/licencia",
            "atribucion": "prueba", "url": "https://fake.invalid/conversor",
            "bytes": len(contenido), "sha256": _sha(contenido),
            "safari_version": "26.0", "max_json_bytes": 67108864}


def _falso_descargar(contenidos: dict):
    """Sirve el contenido cuyo SHA-256 coincide con el pedido; si no existe, la red «cayó»."""

    def descargar(url: str, destino: str, bytes_esperados: int, sha256: str) -> None:
        contenido = contenidos.get(sha256)
        if contenido is None:
            raise OSError(f"sin contenido para {sha256[:12]}")
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        with open(destino, "wb") as f:
            f.write(contenido)

    return descargar


class TestListasBloqueoAislado(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        sandbox = tempfile.mkdtemp(prefix="gestor-listas-", dir=rutas.NVME_PRUEBAS)
        try:
            entorno = {k: v for k, v in os.environ.items()
                       if k not in ("GH_TOKEN", "GITHUB_TOKEN", "GITHUB_PERSONAL_ACCESS_TOKEN")}
            entorno.update({"GESTOR_PRUEBA": sandbox, "GESTOR_PRUEBA_RAIZ": _entorno.volumen_de_sandbox(sandbox),
                            "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
            r = subprocess.run(
                [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_listas_bloqueo", "-v"],
                cwd=LIB, capture_output=True, text=True, env=entorno,
            )
        finally:
            shutil.rmtree(sandbox, ignore_errors=True)
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestListasBloqueo(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import listas_bloqueo
        self.lb = listas_bloqueo
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="listas-bloqueo-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.contenido_a = _contenido_lista(3)
        self.contenido_b = _contenido_lista(5)
        self.fila_a = _fila("lista-a", "lista-a.txt", self.contenido_a)
        self.fila_b = _fila("lista-b", "lista-b.txt", self.contenido_b)

    def _catalogo(self, conversor=CONVERSOR_BUENO, filas=None) -> dict:
        return {"version": 1, "conversor": _conversor(conversor),
                "listas": filas if filas is not None else [self.fila_a, self.fila_b]}

    def _contenidos(self, conversor=CONVERSOR_BUENO) -> dict:
        return {_sha(conversor): conversor,
                _sha(self.contenido_a): self.contenido_a,
                _sha(self.contenido_b): self.contenido_b}

    def _base(self) -> str:
        return os.path.join(self.raiz, "listas-bloqueo")

    def _estado_disk(self) -> dict:
        ruta = os.path.join(self._base(), "estado.json")
        with open(ruta, encoding="utf-8") as f:
            return json.load(f)

    def _webkit(self, id_: str) -> bytes:
        with open(os.path.join(self._base(), id_, "webkit.json"), "rb") as f:
            return f.read()

    def _candidata_webkit(self, id_: str) -> bytes:
        with open(os.path.join(self._base(), id_, "webkit.json.candidato"), "rb") as f:
            return f.read()

    def _version(self, contenido: bytes) -> str:
        return f"{COMMIT_FIJADO[:12]}@{_sha(contenido)[:12]}"

    def _identificador(self, id_: str, version: str) -> str:
        """El identificador de la lista que la App pasa tras compilarla con WebKit (mismo
        esquema que `identificadorBase` en ListasBloqueoNavegador.swift)."""
        return f"brida-listas-{id_}-{version.replace('@', '-')}"

    def _activar_candidatas(self, catalogo: dict) -> None:
        """Activa todas las candidatas registradas (lo que haría la App tras compilar con WebKit)."""
        for lista in self.lb.estado(raiz=self.raiz, catalogo=catalogo)["listas"]:
            candidata = lista["candidata"]
            if candidata:
                resultado = self.lb.activar(raiz=self.raiz, catalogo=catalogo,
                                            lista=lista["id"], version=candidata["version"],
                                            compilada=self._identificador(lista["id"], candidata["version"]))
                self.assertIsNone(resultado["error"], resultado["error"])

    def test_primer_ciclo_deja_candidata_y_activar_la_activa(self):
        catalogo = self._catalogo()
        antes = self.lb.estado(raiz=self.raiz, catalogo=catalogo)
        self.assertEqual(antes["activas"], 0)
        self.assertEqual([l["estado"] for l in antes["listas"]], ["sin-datos", "sin-datos"])
        self.assertFalse(os.path.exists(os.path.join(self._base(), "estado.json")),
                         "estado no debe escribir nada")
        resultado = self.lb.actualizar(raiz=self.raiz, catalogo=catalogo,
                                       descargar=_falso_descargar(self._contenidos()),
                                       aleatorio=lambda: 0.0)
        self.assertIsNone(resultado["error"])
        # El primer ciclo deja las dos listas candidatas: nada se activa sin compilar en la App.
        self.assertEqual(resultado["activas"], 0)
        self.assertEqual([l["estado"] for l in resultado["listas"]], ["candidata", "candidata"])
        self.assertEqual([l["candidata"]["version"] for l in resultado["listas"]],
                         [self._version(self.contenido_a), self._version(self.contenido_b)])
        self.assertEqual([l["reglas"] for l in resultado["listas"]], [None, None])
        self.assertEqual(resultado["conversor"]["estado"], "activo")
        binario = os.path.join(self._base(), "conversor", "bin")
        self.assertTrue(os.path.exists(binario))
        self.assertEqual(_sha(Path(binario).read_bytes()), _sha(CONVERSOR_BUENO))
        self.assertTrue(os.access(binario, os.X_OK))
        self.assertFalse(os.path.exists(os.path.join(self._base(), "lista-a", "webkit.json")),
                         "actualizar no debe activar nada")
        # Las candidatas están en disco, verificadas y listas para compilar en la App.
        self.assertEqual(json.loads(self._candidata_webkit("lista-a"))[0]["action"]["type"], "block")
        # La App activa cada candidata con la orden explícita (solo tras compilar con WebKit).
        self._activar_candidatas(catalogo)
        self.assertEqual(self.lb.estado(raiz=self.raiz, catalogo=catalogo)["activas"], 2)
        self.assertEqual(json.loads(self._webkit("lista-a")),
                         [{"trigger": {"url-filter": f"||tracker{i}.example^$third-party"},
                           "action": {"type": "block"}} for i in range(3)])
        disco = self._estado_disk()
        self.assertEqual(disco["listas"]["lista-a"]["estado"], "activa")
        self.assertEqual(disco["listas"]["lista-a"]["version"], self._version(self.contenido_a))
        self.assertIsNone(disco["listas"]["lista-a"]["candidata"])
        self.assertTrue(os.path.exists(os.path.join(self._base(), "lista-a", "origen.txt")))
        self.assertFalse(os.path.exists(os.path.join(self._base(), "lista-a", "webkit.json.candidato")))
        self.assertIsNotNone(disco["ultima_comprobacion"])
        self.assertIsNotNone(disco["proxima_comprobacion"])

    def test_actualizar_deja_candidata_y_no_cambia_la_activa(self):
        # actualizar() deja la versión candidata y no cambia la activa.
        catalogo = self._catalogo()
        self.lb.actualizar(raiz=self.raiz, catalogo=catalogo,
                           descargar=_falso_descargar(self._contenidos()), aleatorio=lambda: 0.0)
        self.lb.activar(raiz=self.raiz, catalogo=catalogo,
                        lista="lista-a", version=self._version(self.contenido_a),
                        compilada=self._identificador("lista-a", self._version(self.contenido_a)))
        webkit_v1 = self._webkit("lista-a")
        # Ciclo 2 con contenido nuevo: la candidata pasa a v2 y la activa v1 no se toca.
        contenido_a2 = _contenido_lista(7)
        fila_a2 = dict(self.fila_a)
        fila_a2["sha256"] = _sha(contenido_a2)
        fila_a2["bytes"] = len(contenido_a2)
        catalogo2 = self._catalogo(filas=[fila_a2, self.fila_b])
        contenidos2 = self._contenidos()
        contenidos2.pop(_sha(self.contenido_a), None)
        contenidos2[_sha(contenido_a2)] = contenido_a2
        resultado2 = self.lb.actualizar(raiz=self.raiz, catalogo=catalogo2,
                                        descargar=_falso_descargar(contenidos2), aleatorio=lambda: 0.0)
        self.assertIsNone(resultado2["error"])
        self.assertEqual([l["estado"] for l in resultado2["listas"]], ["activa", "candidata"])
        self.assertEqual(self._webkit("lista-a"), webkit_v1)
        disco = self._estado_disk()
        self.assertEqual(disco["listas"]["lista-a"]["estado"], "activa")
        self.assertEqual(disco["listas"]["lista-a"]["version"], self._version(self.contenido_a))
        self.assertEqual(disco["listas"]["lista-a"]["candidata"]["version"],
                         self._version(contenido_a2))
        # La App activa la candidata v2 solo después de compilarla con WebKit.
        activada = self.lb.activar(raiz=self.raiz, catalogo=catalogo2,
                                   lista="lista-a", version=self._version(contenido_a2),
                                   compilada=self._identificador("lista-a", self._version(contenido_a2)))
        self.assertIsNone(activada["error"])
        self.assertEqual(self._estado_disk()["listas"]["lista-a"]["version"],
                         self._version(contenido_a2))
        self.assertNotEqual(self._webkit("lista-a"), webkit_v1)

    def test_red_caida_deja_la_ultima_version_valida(self):
        catalogo = self._catalogo()
        self.lb.actualizar(raiz=self.raiz, catalogo=catalogo,
                           descargar=_falso_descargar(self._contenidos()), aleatorio=lambda: 0.0)
        self._activar_candidatas(catalogo)
        webkit_antes = self._webkit("lista-a")
        origen_antes = Path(os.path.join(self._base(), "lista-a", "origen.txt")).read_bytes()

        def red_caida(url, destino, bytes_esperados, sha256):
            raise self.lb.DescargaFallida("conexión rehusada")

        resultado = self.lb.actualizar(raiz=self.raiz, catalogo=catalogo, descargar=red_caida,
                                       aleatorio=lambda: 0.0)
        self.assertEqual(resultado["error"]["codigo"], "red")
        self.assertTrue(resultado["reintentar"])
        self.assertEqual([l["estado"] for l in resultado["listas"]], ["activa", "activa"])
        self.assertEqual(resultado["listas"][0]["error"]["codigo"], "red")
        self.assertEqual(self._webkit("lista-a"), webkit_antes)
        self.assertEqual(Path(os.path.join(self._base(), "lista-a", "origen.txt")).read_bytes(), origen_antes)
        disco = self._estado_disk()
        self.assertEqual(disco["listas"]["lista-a"]["estado"], "activa")
        self.assertEqual(disco["listas"]["lista-a"]["version"], self._version(self.contenido_a))
        self.assertEqual(disco["ultimo_error"]["codigo"], "red")
        for resto in ("origen.txt.descarga", "webkit.json.descarga",
                      "origen.txt.candidato", "webkit.json.candidato"):
            self.assertFalse(os.path.exists(os.path.join(self._base(), "lista-a", resto)))

    def test_hash_distinto_no_es_reintentable_y_conserva_lo_valido(self):
        catalogo = self._catalogo()
        self.lb.actualizar(raiz=self.raiz, catalogo=catalogo,
                           descargar=_falso_descargar(self._contenidos()), aleatorio=lambda: 0.0)
        self._activar_candidatas(catalogo)
        webkit_antes = self._webkit("lista-a")
        contenidos = self._contenidos()
        contenidos[_sha(self.contenido_a)] = b"||otro.contenido^$third-party\n"  # hash distinto
        resultado = self.lb.actualizar(raiz=self.raiz, catalogo=catalogo,
                                       descargar=_falso_descargar(contenidos), aleatorio=lambda: 0.0)
        self.assertEqual(resultado["error"]["codigo"], "hash-distinto")
        self.assertFalse(resultado["reintentar"])
        self.assertEqual(resultado["listas"][0]["error"]["codigo"], "hash-distinto")
        self.assertEqual(self._webkit("lista-a"), webkit_antes)
        self.assertEqual(self._estado_disk()["listas"]["lista-a"]["estado"], "activa")
        self.assertEqual(self._estado_disk()["listas"]["lista-a"]["version"],
                         self._version(self.contenido_a))

    def test_clasificacion_de_la_descarga_real(self):
        from gestor_modelos import motores

        contenido = self.contenido_a
        grande = b"x" * (2 * 1024 * 1024)

        class Manejador(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                datos = grande if self.path == "/grande" else contenido
                self.send_response(200)
                self.send_header("Content-Length", str(len(datos)))
                self.end_headers()
                self.wfile.write(datos)

            def log_message(self, *_args):
                pass

        servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Manejador)
        servidor.daemon_threads = True
        hilo = threading.Thread(target=servidor.serve_forever, daemon=True)
        hilo.start()
        self.addCleanup(servidor.shutdown)
        self.addCleanup(servidor.server_close)
        base = f"http://127.0.0.1:{servidor.server_address[1]}"
        destino = os.path.join(self.raiz, "descarga-real.txt")

        # La descarga real contra el servidor loopback: contenido, hash y tope.
        self.lb._descargar_verificado(f"{base}/lista", destino, len(contenido), _sha(contenido))
        self.assertEqual(Path(destino).read_bytes(), contenido)
        with self.assertRaises(self.lb.HashDistinto):
            self.lb._descargar_verificado(f"{base}/lista", destino + ".2", len(contenido), "0" * 64)
        with self.assertRaises(self.lb.TamanoDistinto):
            self.lb._descargar_verificado(f"{base}/grande", destino + ".3", 10, _sha(grande))
        # Fallo de red real: un puerto sin listener.
        with self.assertRaises(self.lb.DescargaFallida):
            self.lb._descargar_verificado("http://127.0.0.1:1/lista", destino + ".4", 1, "0" * 64)
        # La descarga por defecto exige https: el loopback se rechaza antes de descargar.
        with self.assertRaises(self.lb.DescargaFallida):
            self.lb._descargar_defecto(f"{base}/lista", destino + ".5", 1, "0" * 64)
        # La clasificación del error de la primitiva: hash y tope.
        with parches_motores.parchear(motores, "_descargar",
                               side_effect=motores.HuellaDistinta("la huella no es la publicada")):
            with self.assertRaises(self.lb.HashDistinto):
                self.lb._descargar_defecto("https://fake.invalid/x", destino + ".6", 1, "0" * 64)
        with parches_motores.parchear(motores, "_descargar",
                               side_effect=motores.DescargaExcedida("la descarga es más grande de lo anunciado")):
            with self.assertRaises(self.lb.TamanoDistinto):
                self.lb._descargar_defecto("https://fake.invalid/x", destino + ".7", 1, "0" * 64)

    def test_conversor_fallido_conserva_lo_valido(self):
        catalogo = self._catalogo()
        self.lb.actualizar(raiz=self.raiz, catalogo=catalogo,
                           descargar=_falso_descargar(self._contenidos()), aleatorio=lambda: 0.0)
        self._activar_candidatas(catalogo)
        webkit_antes = self._webkit("lista-a")
        catalogo_malo = self._catalogo(conversor=CONVERSOR_FALLANDO)
        resultado = self.lb.actualizar(raiz=self.raiz, catalogo=catalogo_malo,
                                       descargar=_falso_descargar(self._contenidos(CONVERSOR_FALLANDO)),
                                       aleatorio=lambda: 0.0)
        self.assertEqual(resultado["error"]["codigo"], "conversion")
        self.assertEqual(resultado["listas"][0]["error"]["codigo"], "conversion")
        self.assertTrue(resultado["reintentar"])
        self.assertEqual(self._webkit("lista-a"), webkit_antes)
        self.assertEqual(self._estado_disk()["listas"]["lista-a"]["estado"], "activa")
        self.assertFalse(os.path.exists(os.path.join(self._base(), "lista-a", "webkit.json.descarga")))
        self.assertFalse(os.path.exists(os.path.join(self._base(), "lista-a", "webkit.json.candidato")))

    def test_conversor_con_salida_basura_falla(self):
        catalogo = self._catalogo(conversor=CONVERSOR_BASURA)
        resultado = self.lb.actualizar(raiz=self.raiz, catalogo=catalogo,
                                       descargar=_falso_descargar(self._contenidos(CONVERSOR_BASURA)),
                                       aleatorio=lambda: 0.0)
        self.assertEqual(resultado["error"]["codigo"], "conversion")
        self.assertEqual([l["estado"] for l in resultado["listas"]], ["sin-datos", "sin-datos"])
        self.assertEqual(resultado["listas"][0]["error"]["codigo"], "conversion")
        # La conversión falló antes de escribir candidata: no hay nada que activar.
        self.assertFalse(os.path.exists(os.path.join(self._base(), "lista-a", "webkit.json.candidato")))

    def test_conversor_autodescargado_y_verificado(self):
        catalogo = self._catalogo()
        # Un binario previo alterado, ejecutable y con una conversión válida distinta, no se usa:
        # se sustituye por la descarga fijada. Así la mutación MC (omitir la SHA del binario
        # preexistente) usaría este binario y la prueba caería por el SHA y por el descargador.
        os.makedirs(os.path.join(self._base(), "conversor"), exist_ok=True)
        ruta_bin = os.path.join(self._base(), "conversor", "bin")
        with open(ruta_bin, "wb") as f:
            f.write(CONVERSOR_ALTERADO)
        os.chmod(ruta_bin, 0o755)
        llamadas = []
        falso = _falso_descargar(self._contenidos())

        def descargar_contador(url, destino, bytes_esperados, sha256):
            llamadas.append(url)
            falso(url, destino, bytes_esperados, sha256)

        resultado = self.lb.actualizar(raiz=self.raiz, catalogo=catalogo,
                                       descargar=descargar_contador, aleatorio=lambda: 0.0)
        self.assertIsNone(resultado["error"])
        binario = os.path.join(self._base(), "conversor", "bin")
        # El binario usado tiene el SHA del manifiesto: fue sustituido por la descarga fijada.
        self.assertEqual(_sha(Path(binario).read_bytes()), _sha(CONVERSOR_BUENO))
        # El descargador fue llamado para el conversor: el binario alterado no se reutilizó.
        self.assertIn(catalogo["conversor"]["url"], llamadas)
        # La candidata es la conversión del conversor fijado (acción "block"), no la del alterado.
        reglas_candidata = json.loads(self._candidata_webkit("lista-a"))
        self.assertTrue(reglas_candidata and all(r["action"]["type"] == "block" for r in reglas_candidata))
        # La activación promueve esa candidata al disco activo.
        activada = self.lb.activar(raiz=self.raiz, catalogo=catalogo,
                                   lista="lista-a", version=self._version(self.contenido_a),
                                   compilada=self._identificador("lista-a", self._version(self.contenido_a)))
        self.assertIsNone(activada["error"])
        self.assertEqual(json.loads(self._webkit("lista-a")), reglas_candidata)

    def test_conversor_descargado_con_hash_distinto_no_se_usa(self):
        catalogo = self._catalogo()
        contenidos = self._contenidos()
        contenidos[_sha(CONVERSOR_BUENO)] = b"otro binario"
        resultado = self.lb.actualizar(raiz=self.raiz, catalogo=catalogo,
                                       descargar=_falso_descargar(contenidos), aleatorio=lambda: 0.0)
        self.assertEqual(resultado["error"]["codigo"], "hash-distinto")
        self.assertFalse(os.path.exists(os.path.join(self._base(), "conversor", "bin")))
        self.assertEqual([l["estado"] for l in resultado["listas"]], ["sin-datos", "sin-datos"])

    def test_activar_solo_acepta_candidatas_verificadas(self):
        catalogo = self._catalogo()
        # Sin candidata registrada: no se activa nada.
        resultado = self.lb.activar(raiz=self.raiz, catalogo=catalogo,
                                    lista="lista-a", version="v1")
        self.assertEqual(resultado["error"]["codigo"], "candidata")
        self.assertFalse(os.path.exists(os.path.join(self._base(), "lista-a", "webkit.json")))
        # Identificador no válido: rechazo de entrada, sin tocar rutas.
        resultado = self.lb.activar(raiz=self.raiz, catalogo=catalogo,
                                    lista="../x", version="v1")
        self.assertEqual(resultado["error"]["codigo"], "entrada")
        # Candidata registrada pero ausente en disco.
        self.lb.actualizar(raiz=self.raiz, catalogo=catalogo,
                           descargar=_falso_descargar(self._contenidos()), aleatorio=lambda: 0.0)
        version_v1 = self._version(self.contenido_a)
        os.unlink(os.path.join(self._base(), "lista-a", "webkit.json.candidato"))
        resultado = self.lb.activar(raiz=self.raiz, catalogo=catalogo,
                                    lista="lista-a", version=version_v1)
        self.assertEqual(resultado["error"]["codigo"], "candidata")
        self.assertFalse(os.path.exists(os.path.join(self._base(), "lista-a", "webkit.json")))
        # Candidata en disco alterada: el SHA-256 ya no coincide con la versión verificada.
        self.lb.actualizar(raiz=self.raiz, catalogo=catalogo,
                           descargar=_falso_descargar(self._contenidos()), aleatorio=lambda: 0.0)
        with open(os.path.join(self._base(), "lista-a", "origen.txt.candidato"), "wb") as f:
            f.write(b"||otro.contenido^$third-party\n")
        resultado = self.lb.activar(raiz=self.raiz, catalogo=catalogo,
                                    lista="lista-a", version=version_v1)
        self.assertEqual(resultado["error"]["codigo"], "hash-distinto")
        self.assertFalse(os.path.exists(os.path.join(self._base(), "lista-a", "webkit.json")))
        # Versión que no es la candidata: tampoco se activa.
        self.lb.actualizar(raiz=self.raiz, catalogo=catalogo,
                           descargar=_falso_descargar(self._contenidos()), aleatorio=lambda: 0.0)
        resultado = self.lb.activar(raiz=self.raiz, catalogo=catalogo,
                                    lista="lista-a", version="no-es-la-candidata")
        self.assertEqual(resultado["error"]["codigo"], "candidata")
        disco = self._estado_disk()
        self.assertEqual(disco["listas"]["lista-a"]["estado"], "candidata")
        self.assertIsNone(disco["listas"]["lista-a"]["version"])
        self.assertEqual(disco["listas"]["lista-a"]["candidata"]["version"], version_v1)
        # Sin el identificador de la lista compilada: la orden se rechaza y no cambia nada.
        resultado = self.lb.activar(raiz=self.raiz, catalogo=catalogo,
                                    lista="lista-a", version=version_v1)
        self.assertEqual(resultado["error"]["codigo"], "compilada")
        self.assertEqual(resultado["error"]["mensaje"], "La App debe compilar la lista antes de activarla")
        self.assertFalse(os.path.exists(os.path.join(self._base(), "lista-a", "webkit.json")))
        # Un identificador que no corresponde a la candidata: tampoco se activa.
        resultado = self.lb.activar(raiz=self.raiz, catalogo=catalogo,
                                    lista="lista-a", version=version_v1,
                                    compilada="brida-listas-otra-candidata")
        self.assertEqual(resultado["error"]["codigo"], "compilada")
        self.assertFalse(os.path.exists(os.path.join(self._base(), "lista-a", "webkit.json")))
        # Con el identificador de la lista compilada en esa versión: se activa y el identificador
        # queda guardado junto a la versión activa.
        resultado = self.lb.activar(raiz=self.raiz, catalogo=catalogo,
                                    lista="lista-a", version=version_v1,
                                    compilada=self._identificador("lista-a", version_v1))
        self.assertIsNone(resultado["error"], resultado["error"])
        disco = self._estado_disk()
        self.assertEqual(disco["listas"]["lista-a"]["estado"], "activa")
        self.assertEqual(disco["listas"]["lista-a"]["identificador"],
                         self._identificador("lista-a", version_v1))

    def test_fallo_del_segundo_replace_restaura_el_par(self):
        catalogo = self._catalogo()
        carpeta = os.path.join(self._base(), "lista-a")
        os.makedirs(carpeta, exist_ok=True)
        # Par activo (versión anterior) y candidata nueva (versión distinta y verificada).
        contenido_viejo = b"||viejo.example^$third-party\n"
        contenido_nuevo = b"||nuevo.example^$third-party\n"
        reglas_viejas = [{"trigger": {"url-filter": "viejo\\.example"}, "action": {"type": "block"}}]
        reglas_nuevas = [{"trigger": {"url-filter": "nuevo\\.example"}, "action": {"type": "block"}}]
        version_vieja = self._version(contenido_viejo)
        version_nueva = self._version(contenido_nuevo)
        with open(os.path.join(carpeta, "origen.txt"), "wb") as f:
            f.write(contenido_viejo)
        with open(os.path.join(carpeta, "webkit.json"), "w", encoding="utf-8") as f:
            json.dump(reglas_viejas, f)
        with open(os.path.join(carpeta, "origen.txt.candidato"), "wb") as f:
            f.write(contenido_nuevo)
        with open(os.path.join(carpeta, "webkit.json.candidato"), "w", encoding="utf-8") as f:
            json.dump(reglas_nuevas, f)
        with open(os.path.join(self._base(), "estado.json"), "w", encoding="utf-8") as f:
            json.dump({"version_contrato": 1, "listas": {"lista-a": {
                "estado": "candidata", "version": version_vieja, "reglas": 1,
                "candidata": {"version": version_nueva, "reglas": 1,
                              "fecha": "2026-12-10T00:00:00+00:00"}}}}, f)
        # El segundo replace (el del webkit activo) falla como en un disco con problemas: el par
        # debe quedar como antes y la candidata intacta, sin activarse nada.
        ruta_webkit_activo = os.path.join(carpeta, "webkit.json")
        replace_real = self.lb.os.replace
        def replace_con_fallo(origen, destino):
            if os.fspath(destino) == ruta_webkit_activo:
                raise OSError("simulación de fallo de disco")
            return replace_real(origen, destino)
        self.lb.os.replace = replace_con_fallo
        try:
            resultado = self.lb.activar(raiz=self.raiz, catalogo=catalogo, lista="lista-a",
                                        version=version_nueva,
                                        compilada=self._identificador("lista-a", version_nueva))
        finally:
            self.lb.os.replace = replace_real
        self.assertEqual(resultado["error"]["codigo"], "almacenamiento")
        self.assertEqual(Path(os.path.join(carpeta, "origen.txt")).read_bytes(), contenido_viejo)
        self.assertEqual(json.loads(Path(os.path.join(carpeta, "webkit.json")).read_text(encoding="utf-8")),
                         reglas_viejas)
        self.assertEqual(Path(os.path.join(carpeta, "origen.txt.candidato")).read_bytes(), contenido_nuevo)
        self.assertEqual(json.loads(Path(os.path.join(carpeta, "webkit.json.candidato")).read_text(encoding="utf-8")),
                         reglas_nuevas)
        disco = self._estado_disk()
        self.assertEqual(disco["listas"]["lista-a"]["estado"], "candidata")
        self.assertEqual(disco["listas"]["lista-a"]["candidata"]["version"], version_nueva)
        self.assertFalse(os.path.exists(os.path.join(carpeta, "origen.txt.anterior")))

    def test_reemplazo_con_activo_previo_no_deja_respaldo(self):
        catalogo = self._catalogo()
        carpeta = os.path.join(self._base(), "lista-a")
        os.makedirs(carpeta, exist_ok=True)
        # Activo previo (v1) y candidata (v2) que se activa con éxito.
        contenido_v1 = b"||uno.example^$third-party\n"
        contenido_v2 = b"||dos.example^$third-party\n"
        reglas_v1 = [{"trigger": {"url-filter": "uno\\.example"}, "action": {"type": "block"}}]
        reglas_v2 = [{"trigger": {"url-filter": "dos\\.example"}, "action": {"type": "block"}}]
        version_v1 = self._version(contenido_v1)
        version_v2 = self._version(contenido_v2)
        with open(os.path.join(carpeta, "origen.txt"), "wb") as f:
            f.write(contenido_v1)
        with open(os.path.join(carpeta, "webkit.json"), "w", encoding="utf-8") as f:
            json.dump(reglas_v1, f)
        with open(os.path.join(carpeta, "origen.txt.candidato"), "wb") as f:
            f.write(contenido_v2)
        with open(os.path.join(carpeta, "webkit.json.candidato"), "w", encoding="utf-8") as f:
            json.dump(reglas_v2, f)
        with open(os.path.join(self._base(), "estado.json"), "w", encoding="utf-8") as f:
            json.dump({"version_contrato": 1, "listas": {"lista-a": {
                "estado": "candidata", "version": version_v1, "reglas": 1,
                "candidata": {"version": version_v2, "reglas": 1,
                              "fecha": "2026-12-10T00:00:00+00:00"}}}}, f)
        resultado = self.lb.activar(raiz=self.raiz, catalogo=catalogo, lista="lista-a",
                                    version=version_v2,
                                    compilada=self._identificador("lista-a", version_v2))
        self.assertIsNone(resultado["error"], resultado["error"])
        self.assertEqual(Path(os.path.join(carpeta, "origen.txt")).read_bytes(), contenido_v2)
        self.assertEqual(json.loads(Path(os.path.join(carpeta, "webkit.json")).read_text(encoding="utf-8")),
                         reglas_v2)
        # El respaldo solo protege una activación fallida: al activar con éxito no queda.
        self.assertFalse(os.path.exists(os.path.join(carpeta, "origen.txt.anterior")))
        disco = self._estado_disk()
        self.assertEqual(disco["listas"]["lista-a"]["estado"], "activa")
        self.assertEqual(disco["listas"]["lista-a"]["version"], version_v2)

    def test_doble_fallo_deja_la_candidata_perdida_y_pide_actualizar(self):
        catalogo = self._catalogo()
        carpeta = os.path.join(self._base(), "lista-a")
        os.makedirs(carpeta, exist_ok=True)
        # Activo previo (v1) y candidata (v2); el replace del webkit y la devolución fallan.
        contenido_viejo = b"||viejo.example^$third-party\n"
        contenido_nuevo = b"||nuevo.example^$third-party\n"
        reglas_viejas = [{"trigger": {"url-filter": "viejo\\.example"}, "action": {"type": "block"}}]
        reglas_nuevas = [{"trigger": {"url-filter": "nuevo\\.example"}, "action": {"type": "block"}}]
        version_vieja = self._version(contenido_viejo)
        version_nueva = self._version(contenido_nuevo)
        with open(os.path.join(carpeta, "origen.txt"), "wb") as f:
            f.write(contenido_viejo)
        with open(os.path.join(carpeta, "webkit.json"), "w", encoding="utf-8") as f:
            json.dump(reglas_viejas, f)
        with open(os.path.join(carpeta, "origen.txt.candidato"), "wb") as f:
            f.write(contenido_nuevo)
        with open(os.path.join(carpeta, "webkit.json.candidato"), "w", encoding="utf-8") as f:
            json.dump(reglas_nuevas, f)
        with open(os.path.join(self._base(), "estado.json"), "w", encoding="utf-8") as f:
            json.dump({"version_contrato": 1, "listas": {"lista-a": {
                "estado": "candidata", "version": version_vieja, "reglas": 1,
                "candidata": {"version": version_nueva, "reglas": 1,
                              "fecha": "2026-12-10T00:00:00+00:00"}}}}, f)
        # Doble fallo de disco: el replace del webkit activo y la devolución de la candidata.
        ruta_webkit_activo = os.path.join(carpeta, "webkit.json")
        ruta_origen_candidato = os.path.join(carpeta, "origen.txt.candidato")
        replace_real = self.lb.os.replace
        def replace_doble_fallo(origen, destino):
            if os.fspath(destino) in (ruta_webkit_activo, ruta_origen_candidato):
                raise OSError("simulación de doble fallo de disco")
            return replace_real(origen, destino)
        self.lb.os.replace = replace_doble_fallo
        try:
            resultado = self.lb.activar(raiz=self.raiz, catalogo=catalogo, lista="lista-a",
                                        version=version_nueva,
                                        compilada=self._identificador("lista-a", version_nueva))
        finally:
            self.lb.os.replace = replace_real
        # La candidata se perdió: error estructurado que pide volver a ejecutar actualizar.
        self.assertEqual(resultado["error"]["codigo"], "candidata-perdida")
        self.assertIn("se perdió", resultado["error"]["mensaje"])
        self.assertIn("actualizar", resultado["error"]["mensaje"])
        # El activo vuelve al contenido anterior y no queda respaldo; WebKit sigue con lo anterior.
        self.assertEqual(Path(os.path.join(carpeta, "origen.txt")).read_bytes(), contenido_viejo)
        self.assertEqual(json.loads(Path(os.path.join(carpeta, "webkit.json")).read_text(encoding="utf-8")),
                         reglas_viejas)
        self.assertFalse(os.path.exists(os.path.join(carpeta, "origen.txt.candidato")))
        self.assertFalse(os.path.exists(os.path.join(carpeta, "origen.txt.anterior")))
        disco = self._estado_disk()
        self.assertEqual(disco["listas"]["lista-a"]["estado"], "candidata")
        self.assertEqual(disco["listas"]["lista-a"]["candidata"]["version"], version_nueva)

    def test_manifesto_con_defectos_se_explica(self):
        casos = {
            "sha corto": {"sha256": "abc"},
            "commit mutables": {"commit": "main"},
            "url que no corresponde": {"url": "https://otro.invalid/lista.txt"},
            "tipo desconocido": {"tipo": "todo"},
            "sin atribución": {"atribucion": ""},
            "fuente de licencia no https": {"licencia_fuente": "http://fake.invalid/x"},
        }
        for caso, cambio in casos.items():
            with self.subTest(caso=caso):
                fila = dict(self.fila_a)
                fila.update(cambio)
                resultado = self.lb.estado(raiz=self.raiz, catalogo=self._catalogo(filas=[fila]))
                self.assertEqual(resultado["error"]["codigo"], "catalogo")
                self.assertFalse(resultado["reintentar"])
        resultado = self.lb.estado(raiz=self.raiz, catalogo={"version": 1,
                                                             "conversor": self._catalogo()["conversor"],
                                                             "listas": [{"id": "x"}]})
        self.assertEqual(resultado["error"]["codigo"], "catalogo")
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, dir=self.raiz) as f:
            f.write("{roto")
            ruta_rota = f.name
        self.addCleanup(os.unlink, ruta_rota)
        resultado = self.lb.estado(raiz=self.raiz, ruta_catalogo=ruta_rota)
        self.assertEqual(resultado["error"]["codigo"], "catalogo")

    def test_concurrencia_un_solo_ciclo(self):
        import fcntl

        os.makedirs(self._base(), exist_ok=True)
        with open(os.path.join(self._base(), "ciclo.lock"), "a") as candado:
            fcntl.flock(candado, fcntl.LOCK_EX | fcntl.LOCK_NB)
            resultado = self.lb.actualizar(raiz=self.raiz, catalogo=self._catalogo(),
                                           descargar=_falso_descargar(self._contenidos()))
        self.assertEqual(resultado["error"]["codigo"], "ocupado")
        self.assertTrue(resultado["reintentar"])

    def test_programacion_de_la_comprobacion(self):
        from datetime import datetime, timedelta, timezone

        momento = datetime(2026, 12, 9, 12, 0, 0, tzinfo=timezone.utc)
        resultado = self.lb.actualizar(raiz=self.raiz, catalogo=self._catalogo(),
                                       descargar=_falso_descargar(self._contenidos()),
                                       ahora=momento, aleatorio=lambda: 90.0)
        esperada = (momento + timedelta(seconds=24 * 3600 + 90)).isoformat(timespec="seconds")
        self.assertEqual(resultado["proxima_comprobacion"], esperada)
        self.assertEqual(resultado["ultima_comprobacion"], momento.isoformat(timespec="seconds"))

    def test_nada_de_credenciales_en_las_salidas(self):
        resultado = self.lb.actualizar(raiz=self.raiz, catalogo=self._catalogo(),
                                       descargar=_falso_descargar(self._contenidos()), aleatorio=lambda: 0.0)
        texto = json.dumps(resultado, ensure_ascii=False) + json.dumps(self._estado_disk(), ensure_ascii=False)
        for marca in ("Bearer", "token", "signature", "X-Amz", "api_key", "ghp_"):
            self.assertNotIn(marca, texto)

    def test_contrato_por_la_cli_real(self):
        env = {k: v for k, v in os.environ.items()
               if k not in ("GH_TOKEN", "GITHUB_TOKEN", "GITHUB_PERSONAL_ACCESS_TOKEN")}
        env.update({"GESTOR_LIB": LIB, "BRIDA_DATA_ROOT": self.raiz, "PYTHONDONTWRITEBYTECODE": "1"})
        r = subprocess.run([sys.executable, CONTROL, "listas-bloqueo", "estado", "--json"],
                           capture_output=True, text=True, env=env, cwd=LIB, timeout=120)
        self.assertEqual(r.returncode, 0, r.stderr[-2000:])
        datos = json.loads(r.stdout)
        self.assertEqual(datos["version_contrato"], 1)
        self.assertIsNone(datos["error"])
        self.assertEqual(datos["estado"], "ok")
        self.assertEqual(datos["activas"], 0)
        self.assertEqual([l["estado"] for l in datos["listas"]], ["sin-datos", "sin-datos"])
        r = subprocess.run([sys.executable, CONTROL, "listas-bloqueo", "forma-mala", "--json"],
                           capture_output=True, text=True, env=env, cwd=LIB, timeout=120)
        self.assertEqual(r.returncode, 1)
        datos = json.loads(r.stdout)
        self.assertEqual(datos["error"]["codigo"], "entrada")
        r = subprocess.run([sys.executable, CONTROL, "listas-bloqueo", "estado"],
                           capture_output=True, text=True, env=env, cwd=LIB, timeout=120)
        self.assertEqual(r.returncode, 1)
        self.assertEqual(json.loads(r.stdout)["error"]["codigo"], "entrada")
        # Activación por la CLI real: candidata sembrada con el id del catálogo vivo (easylist). El
        # identificador se deriva con la fórmula del backend (el mismo esquema que usa la App al
        # compilar); no sale de una compilación real, que el backend no puede observar.
        contenido = b"||ads.example^$third-party\n"
        version = f"000000000000@{_sha(contenido)[:12]}"
        identificador = f"brida-listas-easylist-{version.replace('@', '-')}"
        carpeta = os.path.join(self._base(), "easylist")
        os.makedirs(carpeta, exist_ok=True)
        with open(os.path.join(carpeta, "origen.txt.candidato"), "wb") as f:
            f.write(contenido)
        reglas = [{"trigger": {"url-filter": "ads\\.example"}, "action": {"type": "block"}}]
        with open(os.path.join(carpeta, "webkit.json.candidato"), "w", encoding="utf-8") as f:
            json.dump(reglas, f)
        sembrado = {"version_contrato": 1, "listas": {"easylist": {
            "estado": "candidata", "version": None, "reglas": None,
            "candidata": {"version": version, "reglas": 1, "fecha": "2026-12-10T00:00:00+00:00"}}}}
        with open(os.path.join(self._base(), "estado.json"), "w", encoding="utf-8") as f:
            json.dump(sembrado, f)
        # Sin --compilada la CLI rechaza con motivo en español y no cambia nada: la App debe
        # compilar la lista antes de activarla (la candidata sigue en disco y el estado intacto).
        r = subprocess.run([sys.executable, CONTROL, "listas-bloqueo", "activar", "easylist", version, "--json"],
                           capture_output=True, text=True, env=env, cwd=LIB, timeout=120)
        self.assertEqual(r.returncode, 1)
        datos = json.loads(r.stdout)
        self.assertEqual(datos["error"]["codigo"], "compilada")
        self.assertEqual(datos["error"]["mensaje"], "La App debe compilar la lista antes de activarla")
        self.assertFalse(os.path.exists(os.path.join(carpeta, "origen.txt")))
        self.assertFalse(os.path.exists(os.path.join(carpeta, "webkit.json")))
        self.assertTrue(os.path.exists(os.path.join(carpeta, "origen.txt.candidato")))
        self.assertEqual(self._estado_disk()["listas"]["easylist"]["estado"], "candidata")
        # Un identificador que no corresponde a la candidata: también se rechaza y no cambia nada.
        r = subprocess.run([sys.executable, CONTROL, "listas-bloqueo", "activar", "easylist", version,
                            "--compilada", "brida-listas-easylist-otra-version", "--json"],
                           capture_output=True, text=True, env=env, cwd=LIB, timeout=120)
        self.assertEqual(r.returncode, 1)
        self.assertEqual(json.loads(r.stdout)["error"]["codigo"], "compilada")
        self.assertFalse(os.path.exists(os.path.join(carpeta, "origen.txt")))
        # Un sufijo que no es de bloque (ni número) tampoco corresponde: se rechaza y no cambia nada.
        r = subprocess.run([sys.executable, CONTROL, "listas-bloqueo", "activar", "easylist", version,
                            "--compilada", identificador + "-basura", "--json"],
                           capture_output=True, text=True, env=env, cwd=LIB, timeout=120)
        self.assertEqual(r.returncode, 1)
        self.assertEqual(json.loads(r.stdout)["error"]["codigo"], "compilada")
        self.assertFalse(os.path.exists(os.path.join(carpeta, "origen.txt")))
        # El sufijo de bloque exige número: «-bloqueX» no corresponde y se rechaza.
        r = subprocess.run([sys.executable, CONTROL, "listas-bloqueo", "activar", "easylist", version,
                            "--compilada", identificador + "-bloqueX", "--json"],
                           capture_output=True, text=True, env=env, cwd=LIB, timeout=120)
        self.assertEqual(r.returncode, 1)
        self.assertEqual(json.loads(r.stdout)["error"]["codigo"], "compilada")
        self.assertFalse(os.path.exists(os.path.join(carpeta, "origen.txt")))
        # Con el identificador derivado de la candidata (el backend no ve WebKit): la CLI la activa.
        r = subprocess.run([sys.executable, CONTROL, "listas-bloqueo", "activar", "easylist", version,
                            "--compilada", identificador, "--json"],
                           capture_output=True, text=True, env=env, cwd=LIB, timeout=120)
        self.assertEqual(r.returncode, 0, r.stderr[-2000:])
        datos = json.loads(r.stdout)
        self.assertIsNone(datos["error"])
        self.assertEqual(datos["activas"], 1)
        self.assertEqual(Path(os.path.join(carpeta, "origen.txt")).read_bytes(), contenido)
        self.assertEqual(json.loads(Path(os.path.join(carpeta, "webkit.json")).read_text(encoding="utf-8")), reglas)
        self.assertFalse(os.path.exists(os.path.join(carpeta, "origen.txt.candidato")))
        # El identificador queda guardado junto a la versión activa, en estado y en la vista.
        entrada = self._estado_disk()["listas"]["easylist"]
        self.assertEqual(entrada["estado"], "activa")
        self.assertEqual(entrada["identificador"], identificador)
        easylist_vista = next(l for l in datos["listas"] if l["id"] == "easylist")
        self.assertEqual(easylist_vista["identificador"], identificador)
        # Una segunda orden con la misma candidata no cambia nada y responde «candidata»: activar
        # no responde «ok» dos veces (no es idempotente en ese sentido).
        r = subprocess.run([sys.executable, CONTROL, "listas-bloqueo", "activar", "easylist", version,
                            "--compilada", identificador, "--json"],
                           capture_output=True, text=True, env=env, cwd=LIB, timeout=120)
        self.assertEqual(r.returncode, 1)
        self.assertEqual(json.loads(r.stdout)["error"]["codigo"], "candidata")
        self.assertEqual(Path(os.path.join(carpeta, "origen.txt")).read_bytes(), contenido)
        self.assertEqual(self._estado_disk()["listas"]["easylist"]["estado"], "activa")
        # Versión que no es la candidata: la CLI responde el error tipado.
        r = subprocess.run([sys.executable, CONTROL, "listas-bloqueo", "activar", "easylist", "otra-version",
                            "--compilada", identificador, "--json"],
                           capture_output=True, text=True, env=env, cwd=LIB, timeout=120)
        self.assertEqual(r.returncode, 1)
        self.assertEqual(json.loads(r.stdout)["error"]["codigo"], "candidata")
        # Forma no admitida de la orden de activación.
        r = subprocess.run([sys.executable, CONTROL, "listas-bloqueo", "activar", "easylist"],
                           capture_output=True, text=True, env=env, cwd=LIB, timeout=120)
        self.assertEqual(r.returncode, 1)
        self.assertEqual(json.loads(r.stdout)["error"]["codigo"], "entrada")


if __name__ == "__main__":
    unittest.main()