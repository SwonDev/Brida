"""Humo semántico: fixtures locales, validación de salida y guardia de red.

Qué se prueba, con dobles y sin red:
- el contrato de fixtures (revisión inmutable, SHA-256 y bytes de cada archivo, rutas seguras);
- que una fixture ausente aplaza y una corrupta falla cerrado;
- que el humo valida la salida (texto/chat, imagen, audio y vídeo) y no solo el arranque;
- que Rapid y Ollama usan la fixture local y que Ollama nunca hace `pull`;
- que Prism carga Bonsai+LoRA y devuelve texto, y falla si la salida está vacía o el modelo es otro;
- que ninguna petición del humo sale de loopback.

Todo el estado va al sandbox de pruebas (`GESTOR_PRUEBA`); no se arranca ningún motor real ni se
descarga nada.
"""

from __future__ import annotations

import json
import os
import shutil
import socket
import struct
import tempfile
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
import wave
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

from gestor_modelos import almacenamiento_config, hf, humo_fixtures, humo_motores, humo_salida, rutas

REVISION = "a" * 40


def _sha(datos: bytes) -> str:
    import hashlib

    return hashlib.sha256(datos).hexdigest()


def _sandbox() -> str:
    return tempfile.mkdtemp(prefix="a37-u5-", dir=rutas.NVME_PRUEBAS)


def _fixture(
    base: str,
    ident: str,
    archivos: dict[str, bytes],
    *,
    modelo: str = "humo",
    ruta_modelo: str = "modelo",
    tipo: str = "texto",
    extra: dict | None = None,
    revision: str = REVISION,
) -> str:
    carpeta = os.path.join(base, ident)
    os.makedirs(carpeta, exist_ok=True)
    for relativa, datos in archivos.items():
        destino = os.path.join(carpeta, relativa)
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        with open(destino, "wb") as f:
            f.write(datos)
    humo_fixtures.crear(
        ident, carpeta, revision=revision, modelo=modelo, tipo=tipo, ruta_modelo=ruta_modelo, archivos_extra=extra
    )
    return carpeta


def _catalogo_de(ident: str, carpeta: str) -> dict:
    """Catálogo que fija la fixture sintética ya creada (para las pruebas de humo de motor; el pin real va aparte)."""
    with open(os.path.join(carpeta, "manifest.json"), encoding="utf-8") as f:
        m = json.load(f)
    spec = {clave: m.get(clave) for clave in ("revision", "modelo", "tipo", "ruta_modelo", "prompt", "archivos_extra")}
    spec["archivos"] = [{**a, "url": "https://huggingface.co/x/" + a["ruta"]} for a in m["archivos"]]
    return {ident: spec}


def _png(ancho: int = 2, alto: int = 3) -> bytes:
    def bloque(tipo: bytes, datos: bytes) -> bytes:
        return struct.pack(">I", len(datos)) + tipo + datos + struct.pack(">I", zlib.crc32(tipo + datos))

    ihdr = struct.pack(">IIBBBBB", ancho, alto, 8, 2, 0, 0, 0)
    fila = b"\x00" + b"\x00\x00\x00" * ancho
    return (
        b"\x89PNG\r\n\x1a\n"
        + bloque(b"IHDR", ihdr)
        + bloque(b"IDAT", zlib.compress(fila * alto))
        + bloque(b"IEND", b"")
    )


def _puerto_cerrado() -> int:
    with socket.socket() as sonda:
        sonda.bind(("127.0.0.1", 0))
        return int(sonda.getsockname()[1])


def _spec_http(base_url: str, archivos: dict[str, bytes], **extra) -> dict:
    entradas = [
        {"ruta": ruta, "url": f"{base_url}/{ruta}", "bytes": len(datos), "sha256": _sha(datos)}
        for ruta, datos in archivos.items()
    ]
    spec = {
        "revision": REVISION,
        "modelo": "humo-descarga",
        "tipo": "texto",
        "ruta_modelo": "modelo",
        "archivos": entradas,
    }
    spec.update(extra)
    return spec


def _no_salir(*args, **kwargs):
    """Opener inyectado que falla si la fixture intenta salir a la red real."""
    raise AssertionError(f"el opener por defecto no debe invocarse: {args[:1]}")


def _residuos(base: str, ident: str = "rapid-chat") -> list[str]:
    """Restos de una descarga: carpetas de paso. El archivo `.lock` es permanente a propósito y no cuenta."""
    return sorted(
        n for n in os.listdir(base)
        if n.startswith(f".{ident}") and not n == f".{ident}.lock"
    )


def _abrir_http_local(url: str, *, permitir_http_local: bool = True, timeout: float = 5, **kwargs):
    """Opener inyectado que solo sirve http a loopback (el servidor de prueba): nada sale a Internet.

    Usa la misma política de redirección que el opener real, para ejercitar el rechazo de un 302 externo
    sin tocar la red."""
    partes = urllib.parse.urlsplit(url)
    if partes.scheme != "http" or (partes.hostname or "") not in {"127.0.0.1", "localhost", "::1"}:
        raise AssertionError(f"la prueba no debe abrir {url}")
    validar = kwargs.pop("validar_redireccion", None) or humo_fixtures._validador_de_redireccion(permitir_http_local)
    return urllib.request.build_opener(hf.RedireccionSegura(validar)).open(
        urllib.request.Request(url), timeout=timeout
    )


class _ServidorFixtures:
    """Servidor HTTP local mínimo: sirve ruta -> bytes; `redirecciones` responde 302 y `truncar` corta el cuerpo."""

    def __init__(self, contenido: dict[str, bytes], *, redirecciones: dict[str, str] | None = None,
                 truncar: dict[str, int] | None = None):
        self.contenido = contenido
        self.redirecciones = dict(redirecciones or {})
        self.truncar = dict(truncar or {})
        self.peticiones: list[str] = []
        servidor = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                servidor.peticiones.append(self.path)
                destino = servidor.redirecciones.get(self.path) or servidor.redirecciones.get(self.path.lstrip("/"))
                if destino:
                    self.send_response(302)
                    self.send_header("Location", destino)
                    self.end_headers()
                    return
                datos = servidor.contenido.get(self.path) or servidor.contenido.get(self.path.lstrip("/"))
                if datos is None:
                    self.send_error(404)
                    return
                cortar = servidor.truncar.get(self.path.lstrip("/"))
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(len(datos)))
                self.end_headers()
                self.wfile.write(datos if cortar is None else datos[:cortar])
                self.wfile.flush()
                if cortar is not None:
                    self.close_connection = True  # cierre abrupto: menos bytes que los anunciados (transporte cortado)

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.hilo = threading.Thread(target=self.httpd.serve_forever, daemon=True)

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self.httpd.server_address[1]}"

    def __enter__(self):
        self.hilo.start()
        return self

    def __exit__(self, *args):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.hilo.join(timeout=5)


def _jpeg(ancho: int = 4, alto: int = 5) -> bytes:
    sof = b"\xff\xc0" + struct.pack(">H", 11) + b"\x08" + struct.pack(">HH", alto, ancho) + b"\x01\x01\x11\x00"
    return (
        b"\xff\xd8"
        + b"\xff\xe0"
        + struct.pack(">H", 16)
        + b"JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00"
        + sof
        + b"\x00" * 64
        + b"\xff\xd9"
    )


def _wav(segundos: float = 0.25, hz: int = 8000, canales: int = 1) -> bytes:
    fd, ruta = tempfile.mkstemp(suffix=".wav")
    os.close(fd)
    try:
        with wave.open(ruta, "wb") as w:
            w.setnchannels(canales)
            w.setsampwidth(2)
            w.setframerate(hz)
            w.writeframes(b"\x00\x00" * int(hz * segundos) * canales)
        with open(ruta, "rb") as f:
            return f.read()
    finally:
        os.unlink(ruta)


def _flac(segundos: float = 0.5, hz: int = 44100, canales: int = 2) -> bytes:
    total = int(hz * segundos)
    x = (hz << 44) | ((canales - 1) << 41) | ((16 - 1) << 36) | total
    streaminfo = b"\x00" * 10 + struct.pack(">Q", x) + b"\x00" * 16
    return b"fLaC" + b"\x80\x00\x00\x22" + streaminfo + b"\x00" * 64


def _caja(tipo: bytes, contenido: bytes) -> bytes:
    return struct.pack(">I", 8 + len(contenido)) + tipo + contenido


def _mp4(segundos: float = 2.0, ancho: int = 320, alto: int = 240) -> bytes:
    ftyp = _caja(b"ftyp", b"isom\x00\x00\x02\x00isomiso2mp41")
    mvhd = _caja(
        b"mvhd", b"\x00\x00\x00\x00" + b"\x00" * 8 + struct.pack(">II", 1000, int(segundos * 1000)) + b"\x00" * 80
    )
    tkhd = _caja(
        b"tkhd", b"\x00\x00\x00\x00" + b"\x00" * 20 + b"\x00" * 52 + struct.pack(">II", ancho << 16, alto << 16)
    )
    moov = _caja(b"moov", mvhd + _caja(b"trak", tkhd))
    libre = _caja(b"free", b"\x00" * 1024)
    return ftyp + libre + moov


class TestFixtures(unittest.TestCase):
    def setUp(self):
        self.base = _sandbox()
        self.addCleanup(shutil.rmtree, self.base, True)

    def test_una_fixture_valida_declara_revision_sha_y_bytes(self):
        _fixture(self.base, "rapid-chat", {"modelo/config.json": b"{}"}, modelo="humo-rapid")
        fx = humo_fixtures.cargar("rapid-chat", raiz=self.base)
        self.assertEqual(fx.revision, REVISION)
        self.assertEqual(fx.modelo, "humo-rapid")
        self.assertTrue(os.path.isdir(fx.ruta_modelo()))
        self.assertRegex(fx.sha256_manifiesto(), r"^[0-9a-f]{64}$")

    def test_sin_fixture_se_aplaza_con_causa(self):
        with self.assertRaises(humo_fixtures.FixtureAusente) as error:
            humo_fixtures.cargar("rapid-chat", raiz=self.base)
        self.assertIn("rapid-chat", str(error.exception))

    def test_hash_o_tamano_que_no_coincide_falla_cerrado(self):
        _fixture(self.base, "rapid-chat", {"modelo/config.json": b"{}"}, modelo="humo-rapid")
        with open(os.path.join(self.base, "rapid-chat", "modelo", "config.json"), "wb") as f:
            f.write(b"[]")
        with self.assertRaises(humo_fixtures.FixtureInvalida) as error:
            humo_fixtures.cargar("rapid-chat", raiz=self.base)
        self.assertIn("SHA-256", str(error.exception))

    def test_revision_mutable_o_ausente_no_vale(self):
        for revision in ("main", "v1.0.0", ""):
            with self.subTest(revision=revision):
                carpeta = _fixture(self.base, "x-" + (revision or "vacia"), {"modelo/config.json": b"{}"}, modelo="m")
                if revision:
                    with self.assertRaises(humo_fixtures.FixtureInvalida):
                        humo_fixtures.crear("x-" + revision, carpeta, revision=revision, modelo="m")
                else:
                    manifiesto = os.path.join(carpeta, "manifest.json")
                    with open(manifiesto, encoding="utf-8") as f:
                        datos = json.load(f)
                    datos["revision"] = ""
                    with open(manifiesto, "w", encoding="utf-8") as f:
                        json.dump(datos, f)
                    with self.assertRaises(humo_fixtures.FixtureInvalida):
                        humo_fixtures.cargar("x-vacia", raiz=self.base)

    def test_ruta_que_sale_de_la_fixture_se_rechaza(self):
        _fixture(self.base, "rapid-chat", {"modelo/config.json": b"{}"}, modelo="humo-rapid")
        manifiesto = os.path.join(self.base, "rapid-chat", "manifest.json")
        with open(manifiesto, encoding="utf-8") as f:
            datos = json.load(f)
        datos["archivos"] = [{"ruta": "../fuera", "bytes": 1, "sha256": "0" * 64}]
        with open(manifiesto, "w", encoding="utf-8") as f:
            json.dump(datos, f)
        with self.assertRaises(humo_fixtures.FixtureInvalida):
            humo_fixtures.cargar("rapid-chat", raiz=self.base)

    def test_el_modelo_tiene_que_estar_declarado_con_su_sha(self):
        _fixture(self.base, "rapid-chat", {"modelo/config.json": b"{}"}, modelo="humo-rapid")
        manifiesto = os.path.join(self.base, "rapid-chat", "manifest.json")
        with open(manifiesto, encoding="utf-8") as f:
            datos = json.load(f)
        otro = os.path.join(self.base, "rapid-chat", "otro.txt")
        with open(otro, "wb") as f:
            f.write(b"x")
        datos["archivos"] = [{"ruta": "otro.txt", "bytes": 1, "sha256": __import__("hashlib").sha256(b"x").hexdigest()}]
        with open(manifiesto, "w", encoding="utf-8") as f:
            json.dump(datos, f)
        with self.assertRaises(humo_fixtures.FixtureInvalida) as error:
            humo_fixtures.cargar("rapid-chat", raiz=self.base)
        self.assertIn("no está declarado", str(error.exception))

    def test_raiz_persistente_en_datos_y_tmp_en_pruebas(self):
        self.assertEqual(humo_fixtures.raiz_fixtures({"BRIDA_HUMO_FIXTURES": "/tmp/fixtures"}), "/tmp/fixtures")
        self.assertEqual(
            humo_fixtures.raiz_fixtures({"GESTOR_PRUEBA": "/x", "BRIDA_TMP": "/tmp/brida-u5"}),
            "/tmp/brida-u5/humo",
        )
        self.assertEqual(
            humo_fixtures.raiz_fixtures({"BRIDA_TMP": "/tmp/brida-u5"}),
            os.path.join(rutas.raiz_datos(), "humo"),
        )

    def test_la_raiz_de_datos_sigue_la_regla_de_la_app(self):
        """Sin `BRIDA_DATA_ROOT` la raíz es la de la app: troncal, o Application Support; nunca una ruta inventada."""
        with mock.patch.dict(os.environ, {"BRIDA_DATA_ROOT": ""}, clear=False):
            with mock.patch.object(almacenamiento_config, "cargar", return_value={"version": 1, "troncal": {"ruta": "/v"}}), \
                    mock.patch.object(almacenamiento_config, "raiz_troncal", return_value=Path("/v")), \
                    mock.patch.object(almacenamiento_config, "raiz_datos", return_value=Path("/v/Brida/Datos")):
                self.assertEqual(rutas.raiz_datos(), "/v/Brida/Datos")
            # Troncal declarado pero no disponible: `raiz_datos` es None y, sin sandbox de pruebas ni `BRIDA_TMP`,
            # la fixture se aplaza con causa en vez de caer a una ruta del Mac que no existe.
            with mock.patch.object(almacenamiento_config, "cargar", return_value={"version": 1, "troncal": {"ruta": "/v"}}), \
                    mock.patch.object(almacenamiento_config, "raiz_troncal", return_value=None), \
                    mock.patch.object(almacenamiento_config, "raiz_datos", return_value=None), \
                    mock.patch.object(rutas, "PRUEBA", ""), mock.patch.object(rutas, "NVME_PRUEBAS", ""):
                self.assertIsNone(rutas.raiz_datos())
                with self.assertRaises(humo_fixtures.FixtureAusente):
                    humo_fixtures.raiz_fixtures({})
            # Sin troncal, la raíz de datos es la carpeta de la app en Application Support.
            with mock.patch.object(almacenamiento_config, "cargar", return_value={"version": 1}), \
                    mock.patch.object(almacenamiento_config, "carpeta_personal", return_value=Path("/casa")):
                self.assertEqual(
                    rutas.raiz_datos(), os.path.join("/casa", "Library", "Application Support", "Brida")
                )

    def test_estado_lista_validas_y_corruptas(self):
        _fixture(self.base, "rapid-chat", {"modelo/config.json": b"{}"}, modelo="humo-rapid")
        os.makedirs(os.path.join(self.base, "rota"))
        filas = {f["id"]: f for f in humo_fixtures.estado(self.base)}
        self.assertEqual(filas["rapid-chat"]["estado"], "ok")
        self.assertEqual(filas["rota"]["estado"], "fallo")


class TestDescarga(unittest.TestCase):
    """La fixture se descarga sola, con allowlist, SHA y publicación atómica; sin red se aplaza."""

    def setUp(self):
        self.base = _sandbox()
        self.addCleanup(shutil.rmtree, self.base, True)

    def _asegurar(self, spec: dict, ident: str = "rapid-chat", *, abrir=None, **extra):
        # `abrir` SIEMPRE explícito: el opener por defecto quedó enlazado al definir `asegurar`, así que un
        # parche de `_abrir_remoto` no lo interceptaría. Inyectarlo es lo que impide cualquier salida a la red.
        return humo_fixtures.asegurar(
            ident,
            raiz=self.base,
            catalogo={ident: spec},
            permitir_en_pruebas=True,
            permitir_http_local=True,
            timeout=5,
            abrir=abrir if abrir is not None else _no_salir,
            **extra,
        )

    def test_el_catalogo_valida_y_cabe_en_el_presupuesto(self):
        total = sum(int(a["bytes"]) for spec in humo_fixtures.CATALOGO.values() for a in spec["archivos"])
        self.assertGreater(total, 0)
        self.assertLessEqual(total, humo_fixtures.MAXIMO_TOTAL_BYTES)
        for ident, spec in humo_fixtures.CATALOGO.items():
            with self.subTest(ident=ident):
                humo_fixtures._validar_spec(ident, spec)
                self.assertLessEqual(sum(int(a["bytes"]) for a in spec["archivos"]), humo_fixtures.MAXIMO_FIXTURE_BYTES)
                self.assertIn(spec.get("licencia"), humo_fixtures._LICENCIAS_PERMISIVAS)

    def test_las_fixtures_de_texto_son_modelos_actuales_con_licencia_permisiva(self):
        # Solo modelos de 2026 y de familias actuales (Qwen3.5): nada de Qwen2.5/SmolLM2 (2024).
        vigentes = {
            "rapid-chat": ("Qwen3.5", humo_fixtures._REPO_RAPID),
            "ollama-chat": ("Qwen3.5", humo_fixtures._REPO_OLLAMA),
        }
        for ident, (familia, repo) in vigentes.items():
            with self.subTest(ident=ident):
                self.assertIn(familia, repo)
                spec = humo_fixtures.CATALOGO[ident]
                self.assertEqual(spec["licencia"], "apache-2.0")
                for viejo in ("Qwen2.5", "SmolLM2"):
                    self.assertNotIn(viejo, repo)
        self.assertNotIn("Qwen2.5", humo_fixtures._REPO_RAPID)
        self.assertNotIn("SmolLM2", humo_fixtures._REPO_OLLAMA)

    def test_una_licencia_no_permisiva_se_rechaza(self):
        spec = _spec_http("https://huggingface.co", {"modelo/config.json": b"{}"}, licencia="cc-by-nc-4.0")
        with self.assertRaises(humo_fixtures.FixtureInvalida) as error:
            humo_fixtures._validar_spec("rapid-chat", spec)
        self.assertIn("licencia", str(error.exception))

    def test_descarga_correcta_y_publicacion_atomica(self):
        contenido = {"modelo/config.json": b"{}", "modelo/pesos.bin": b"x" * 4096}
        with _ServidorFixtures(contenido) as servidor:
            fixture = self._asegurar(_spec_http(servidor.url, contenido), abrir=_abrir_http_local)
            self.assertEqual(servidor.peticiones.count("/modelo/config.json"), 1)
        self.assertEqual(fixture.revision, REVISION)
        self.assertEqual(fixture.modelo, "humo-descarga")
        self.assertEqual(Path(fixture.ruta("modelo/pesos.bin")).read_bytes(), b"x" * 4096)
        self.assertEqual(humo_fixtures.cargar("rapid-chat", raiz=self.base).revision, REVISION)
        restos = _residuos(self.base)
        self.assertEqual(restos, [], f"quedaron restos de la descarga: {restos}")
        # El candado es permanente: tras una descarga completa sigue en su sitio (borrarlo abriría la
        # carrera `unlink` + `flock` de `test_borrar_el_candado_permitiria_dos_titulares`).
        self.assertTrue(
            os.path.exists(os.path.join(self.base, ".rapid-chat.lock")),
            "el archivo de candado no debe borrarse al terminar la descarga",
        )

    def test_sha_erroneo_falla_cerrado_y_no_deja_restos(self):
        contenido = {"modelo/config.json": b"{}"}
        with _ServidorFixtures(contenido) as servidor:
            spec = _spec_http(servidor.url, contenido)
            servidor.contenido["/modelo/config.json"] = b"[]"
            with self.assertRaises(humo_fixtures.FixtureInvalida) as error:
                self._asegurar(spec, abrir=_abrir_http_local)
        self.assertIn("SHA-256", str(error.exception))
        self.assertFalse(os.path.exists(os.path.join(self.base, "rapid-chat")))
        self.assertEqual(_residuos(self.base), [])

    def test_sin_red_aplaza_con_causa_y_reintenta_en_la_siguiente(self):
        puerto = _puerto_cerrado()
        spec = {
            "revision": REVISION,
            "modelo": "humo-descarga",
            "tipo": "texto",
            "ruta_modelo": "modelo",
            "archivos": [
                {
                    "ruta": "modelo/config.json",
                    "url": f"http://127.0.0.1:{puerto}/modelo/config.json",
                    "bytes": 2,
                    "sha256": _sha(b"{}"),
                }
            ],
        }
        with self.assertRaises(humo_fixtures.FixtureAusente) as error:
            self._asegurar(spec, abrir=_abrir_http_local)
        self.assertIn("no se pudo descargar", str(error.exception))
        self.assertFalse(os.path.exists(os.path.join(self.base, "rapid-chat")))

        contenido = {"modelo/config.json": b"{}"}
        with _ServidorFixtures(contenido) as servidor:
            fixture = self._asegurar(_spec_http(servidor.url, contenido), abrir=_abrir_http_local)
        self.assertEqual(fixture.revision, REVISION)

    def test_url_fuera_de_la_allowlist_se_rechaza_sin_pedirla(self):
        spec = _spec_http("https://example.invalid", {"modelo/config.json": b"{}"})
        # `abrir` explícito y fallón: la validación es previa a la red, así que nunca llega a invocarse.
        with mock.patch.object(humo_fixtures, "_abrir_remoto", side_effect=AssertionError("no debe salir")):
            with self.assertRaises(humo_fixtures.FixtureInvalida) as error:
                self._asegurar(spec)
        self.assertIn("allowlist", str(error.exception))

    def test_una_fixture_demasiado_grande_se_rechaza_antes_de_la_red(self):
        spec = {
            "revision": REVISION,
            "modelo": "humo-descarga",
            "tipo": "texto",
            "ruta_modelo": "modelo",
            "archivos": [
                {
                    "ruta": "modelo/config.json",
                    "url": "https://huggingface.co/x/y/resolve/" + REVISION + "/config.json",
                    "bytes": humo_fixtures.MAXIMO_FIXTURE_BYTES + 1,
                    "sha256": "0" * 64,
                }
            ],
        }
        with self.assertRaises(humo_fixtures.FixtureInvalida) as error:
            self._asegurar(spec)
        self.assertIn("máximo", str(error.exception))

    def test_una_fixture_sintetica_se_genera_sin_red(self):
        datos = b"hola"
        spec = {
            "revision": REVISION,
            "modelo": "humo-sintetico",
            "tipo": "texto",
            "ruta_modelo": "modelo",
            "archivos": [
                {
                    "ruta": "modelo/texto.txt",
                    "sintetica": {"tipo": "texto", "contenido": "hola"},
                    "bytes": len(datos),
                    "sha256": _sha(datos),
                }
            ],
        }
        fixture = humo_fixtures.asegurar(
            "rapid-chat",
            raiz=self.base,
            catalogo={"rapid-chat": spec},
            permitir_en_pruebas=True,
            abrir=_no_salir,
        )
        self.assertEqual(Path(fixture.ruta("modelo/texto.txt")).read_bytes(), datos)

    def test_una_carpeta_incompleta_no_se_pisa(self):
        os.makedirs(os.path.join(self.base, "rapid-chat"))
        with self.assertRaises(humo_fixtures.FixtureInvalida) as error:
            self._asegurar(_spec_http("https://huggingface.co", {"modelo/config.json": b"{}"}))
        self.assertIn("incompleta", str(error.exception))
        self.assertTrue(os.path.isdir(os.path.join(self.base, "rapid-chat")))

    def test_redireccion_a_host_externo_se_rechaza_sin_conectar(self):
        contenido = {"modelo/config.json": b"{}"}
        externo = "https://example.com/payload"
        with _ServidorFixtures(contenido, redirecciones={"/modelo/config.json": externo}) as servidor:
            with self.assertRaises(humo_fixtures.FixtureInvalida) as error:
                self._asegurar(_spec_http(servidor.url, contenido), abrir=_abrir_http_local)
            # El host externo no se abrió: la única petición fue al origen local.
            self.assertEqual(servidor.peticiones, ["/modelo/config.json"])
        self.assertIn("redirección de fixture fuera de la allowlist", str(error.exception))
        self.assertFalse(os.path.exists(os.path.join(self.base, "rapid-chat")))
        self.assertEqual(_residuos(self.base), [])
        # Un salto a un CDN oficial del Hub sí se autoriza; otro host, no (política, sin red).
        for permitido in ("https://us.aws.cdn.hf.co/xet-bridge-us/x", "https://cdn-lfs-us-1.hf.co/repos/x"):
            self.assertEqual(humo_fixtures._validar_redireccion(permitido), permitido)
        for otro in ("https://example.com/x", "http://huggingface.co/x", "https://evil.hf.co/x"):
            with self.subTest(otro=otro), self.assertRaises(humo_fixtures.FixtureInvalida):
                humo_fixtures._validar_redireccion(otro)

    def test_fixture_preexistente_con_sha_distinto_al_pin_se_rechaza_y_sin_pin_se_acepta(self):
        datos = b"old"
        carpeta = _fixture(self.base, "rapid-chat", {"modelo/file": b"evil"}, modelo="humo-rapid")
        # Carpeta autoconsistente con bytes `evil`; el pin del catálogo la quiere con `old` (SHA distinto).
        spec = {
            "revision": REVISION, "modelo": "humo-rapid", "tipo": "texto", "ruta_modelo": "modelo",
            "archivos": [{"ruta": "modelo/file", "url": "https://huggingface.co/x/modelo/file",
                          "bytes": len(datos), "sha256": _sha(datos)}],
        }
        with self.assertRaises(humo_fixtures.FixtureInvalida) as error:
            self._asegurar(spec)
        self.assertIn("pin", str(error.exception))
        # No se sobrescribe ni se borra la carpeta preexistente.
        self.assertEqual(Path(os.path.join(carpeta, "modelo/file")).read_bytes(), b"evil")
        self.assertTrue(os.path.isfile(os.path.join(carpeta, "manifest.json")))
        # Si el catálogo fija exactamente esos bytes, la carpeta preexistente se acepta sin tocar la red.
        spec_coincide = {
            **spec,
            "archivos": [{"ruta": "modelo/file", "url": "https://huggingface.co/x/modelo/file",
                          "bytes": len(b"evil"), "sha256": _sha(b"evil")}],
        }
        with mock.patch.object(humo_fixtures, "_abrir_remoto", side_effect=AssertionError("no debe salir")):
            fixture = self._asegurar(spec_coincide)
        self.assertEqual(Path(fixture.ruta("modelo/file")).read_bytes(), b"evil")

    def test_descarga_truncada_es_transporte_y_reintenta(self):
        contenido = {"modelo/pesos.bin": b"x" * 64}
        with _ServidorFixtures(contenido, truncar={"modelo/pesos.bin": 8}) as servidor:
            spec = _spec_http(servidor.url, contenido)
            with self.assertRaises(humo_fixtures.FixtureAusente) as error:
                self._asegurar(spec, abrir=_abrir_http_local)
            self.assertIn("se cortó", str(error.exception))
            self.assertFalse(os.path.exists(os.path.join(self.base, "rapid-chat")))
            self.assertEqual(_residuos(self.base), [])
            # El reintento contra el servidor completo publica la fixture.
            servidor.truncar.clear()
            fixture = self._asegurar(spec, abrir=_abrir_http_local)
        self.assertEqual(Path(fixture.ruta("modelo/pesos.bin")).read_bytes(), b"x" * 64)

    def test_cargar_fixture_reintenta_en_cada_comprobacion(self):
        _fixture(self.base, "rapid-chat", {"modelo/config.json": b"{}"}, modelo="humo-rapid")
        fixture = humo_fixtures.cargar("rapid-chat", raiz=self.base)
        with mock.patch.object(
            humo_fixtures,
            "asegurar",
            side_effect=[humo_fixtures.FixtureAusente("sin red"), fixture],
        ):
            primero, fallo1 = humo_motores._cargar_fixture("rapid-chat")
            segundo, fallo2 = humo_motores._cargar_fixture("rapid-chat")
        self.assertIsNone(primero)
        self.assertEqual(fallo1[0], "aplazada")
        self.assertIn("sin red", fallo1[1])
        self.assertIs(segundo, fixture)
        self.assertIsNone(fallo2)

    def test_dos_comprobaciones_simultaneas_hacen_una_sola_descarga(self):
        """Un candado del sistema operativo: la segunda entra mientras la primera descarga y aplaza."""
        contenido = {"modelo/pesos.bin": b"x" * 4096}
        entrar = threading.Event()
        seguir = threading.Event()
        resultado = {}
        with _ServidorFixtures(contenido) as servidor:
            spec = _spec_http(servidor.url, contenido)

            def opener_bloqueado(url, **kwargs):
                entrar.set()
                self.assertTrue(seguir.wait(20), "la primera descarga no se desbloqueó")
                return _abrir_http_local(url, **kwargs)

            def primera():
                try:
                    resultado["fixture"] = humo_fixtures.asegurar(
                        "rapid-chat", raiz=self.base, catalogo={"rapid-chat": spec}, permitir_en_pruebas=True,
                        permitir_http_local=True, timeout=5, abrir=opener_bloqueado,
                    )
                except Exception as error:  # noqa: BLE001 — se re-lanza en el hilo principal
                    resultado["error"] = error

            hilo = threading.Thread(target=primera)
            hilo.start()
            self.assertTrue(entrar.wait(20), "la primera comprobación no adquirió el candado")
            # Segunda comprobación mientras la primera tiene el candado tomado: aplaza, no descarga.
            with self.assertRaises(humo_fixtures.FixtureAusente) as error:
                humo_fixtures.asegurar(
                    "rapid-chat", raiz=self.base, catalogo={"rapid-chat": spec}, permitir_en_pruebas=True,
                    permitir_http_local=True, timeout=5, abrir=_no_salir,
                )
            self.assertIn("otra comprobación está descargando", str(error.exception))
            self.assertIn("pid=", str(error.exception))
            seguir.set()
            hilo.join(20)
        self.assertNotIn("error", resultado)
        self.assertEqual(resultado["fixture"].revision, REVISION)
        self.assertEqual(servidor.peticiones.count("/modelo/pesos.bin"), 1)
        self.assertEqual(_residuos(self.base), [])

    def test_liberar_el_candado_propio_no_toca_el_archivo_de_otra_invocacion(self):
        """Liberar suelta el `flock` propio y deja intacto el archivo de candado (nunca lo borra)."""
        os.makedirs(self.base, mode=0o700, exist_ok=True)
        candado = os.path.join(self.base, ".rapid-chat.lock")
        descriptor, ruta = humo_fixtures._adquirir_candado("rapid-chat", self.base)
        with open(ruta, encoding="utf-8") as f:
            self.assertIn("pid=", f.read())
        inodo_antes = os.stat(candado).st_ino
        humo_fixtures._liberar_candado(descriptor)
        # El archivo sigue siendo el mismo inodo: no se borró ni se reemplazó.
        self.assertTrue(os.path.exists(candado))
        self.assertEqual(os.stat(candado).st_ino, inodo_antes)
        # Y otra invocación puede adquirirlo y liberarlo sin tocar el archivo.
        descriptor_ajeno, ruta_ajena = humo_fixtures._adquirir_candado("rapid-chat", self.base)
        humo_fixtures._liberar_candado(descriptor_ajeno)
        self.assertTrue(os.path.exists(candado))

    def test_borrar_el_candado_permitiria_dos_titulares(self):
        """Regresión de la carrera `unlink` + `flock`, sobre la invariante visible: nunca dos descargas.

        Con el candado de A tomado, B abre el mismo inodo. Si al liberar A **borrase** el archivo (lo que hacía
        una versión anterior), B se quedaría con el candado de un inodo borrado y una comprobación nueva crearía
        otro inodo y también entraría: dos descargas. Aquí se comprueba que, con el `asegurar()` real, la
        comprobación nueva aplaza y no descarga; con la versión que borraba, esta prueba falla.
        """
        import fcntl

        contenido = {"modelo/config.json": b"{}"}
        with _ServidorFixtures(contenido) as servidor:
            spec = _spec_http(servidor.url, contenido)
            os.makedirs(self.base, mode=0o700, exist_ok=True)
            descriptor_a, ruta = humo_fixtures._adquirir_candado("rapid-chat", self.base)
            descriptor_b = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o600)  # mismo inodo, aún sin bloquear
            with self.assertRaises(BlockingIOError):
                fcntl.flock(descriptor_b, fcntl.LOCK_EX | fcntl.LOCK_NB)
            humo_fixtures._liberar_candado(descriptor_a)
            self.assertTrue(os.path.exists(ruta), "el candado no debe borrarse al liberar")
            fcntl.flock(descriptor_b, fcntl.LOCK_EX | fcntl.LOCK_NB)  # B se lo queda (mismo inodo que A dejó)
            # B sigue siendo el único titular: `asegurar()` aplaza y no pide nada al servidor.
            with self.assertRaises(humo_fixtures.FixtureAusente) as error:
                self._asegurar(spec)
            self.assertIn("otra comprobación está descargando", str(error.exception))
            self.assertEqual(servidor.peticiones, [])
            fcntl.flock(descriptor_b, fcntl.LOCK_UN)
            os.close(descriptor_b)

    def test_un_proceso_que_muere_libera_el_candado(self):
        """El candado lo sostiene el kernel: si la descarga muere, la siguiente comprobación lo adquiere."""
        import subprocess
        import sys

        os.makedirs(self.base, mode=0o700, exist_ok=True)
        codigo = (
            "import fcntl, os, time\n"
            f"fd = os.open({os.path.join(self.base, '.rapid-chat.lock')!r}, os.O_RDWR | os.O_CREAT, 0o600)\n"
            "fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)\n"
            "print('tomado', flush=True)\n"
            "time.sleep(60)\n"
        )
        hijo = subprocess.Popen([sys.executable, "-c", codigo], stdout=subprocess.PIPE, text=True)
        try:
            self.assertEqual(hijo.stdout.readline().strip(), "tomado")
            contenido = {"modelo/config.json": b"{}"}
            with _ServidorFixtures(contenido) as servidor:
                spec = _spec_http(servidor.url, contenido)
                with self.assertRaises(humo_fixtures.FixtureAusente):
                    self._asegurar(spec, abrir=_no_salir)
                hijo.kill()  # muere con el candado tomado
                hijo.wait(10)
                fixture = self._asegurar(spec, abrir=_abrir_http_local)
            self.assertEqual(fixture.revision, REVISION)
            self.assertEqual(_residuos(self.base), [])
        finally:
            if hijo.poll() is None:
                hijo.kill()
                hijo.wait(10)
            hijo.stdout.close()

    def test_el_candado_no_depende_del_mtime(self):
        """Ninguna prueba necesita envejecer `mtime`: el candado tomado aplaza aunque su mtime sea viejo."""
        contenido = {"modelo/pesos.bin": b"x" * 64}
        entrar = threading.Event()
        seguir = threading.Event()

        def opener_bloqueado(url, **kwargs):
            entrar.set()
            self.assertTrue(seguir.wait(20))
            return _abrir_http_local(url, **kwargs)

        with _ServidorFixtures(contenido) as servidor:
            spec = _spec_http(servidor.url, contenido)
            hilo = threading.Thread(
                target=lambda: humo_fixtures.asegurar(
                    "rapid-chat", raiz=self.base, catalogo={"rapid-chat": spec}, permitir_en_pruebas=True,
                    permitir_http_local=True, timeout=5, abrir=opener_bloqueado,
                )
            )
            hilo.start()
            try:
                self.assertTrue(entrar.wait(20))
                candado = os.path.join(self.base, ".rapid-chat.lock")
                # Envejecer el candado de la descarga activa no debe permitir una segunda descarga.
                antiguo = 1_000_000_000
                os.utime(candado, (antiguo, antiguo))
                with self.assertRaises(humo_fixtures.FixtureAusente):
                    humo_fixtures.asegurar(
                        "rapid-chat", raiz=self.base, catalogo={"rapid-chat": spec}, permitir_en_pruebas=True,
                        permitir_http_local=True, timeout=5, abrir=_no_salir,
                    )
            finally:
                seguir.set()
                hilo.join(20)



class TestSalida(unittest.TestCase):
    def setUp(self):
        self.base = _sandbox()
        self.addCleanup(shutil.rmtree, self.base, True)

    def _ruta(self, nombre: str, datos: bytes) -> str:
        ruta = os.path.join(self.base, nombre)
        with open(ruta, "wb") as f:
            f.write(datos)
        return ruta

    def test_texto_vacio_corrupto_o_con_nul(self):
        for datos in (b"", b"   \n", b"hola\x00", b"\xff\xfe"):
            with self.subTest(datos=datos), self.assertRaises(humo_salida.SalidaInvalida):
                humo_salida.validar_texto(datos)
        self.assertEqual(humo_salida.validar_texto("  hola  "), "  hola  ")

    def test_chat_valido_y_modelo_distinto(self):
        bueno = {"model": "humo", "choices": [{"message": {"content": "ok"}}]}
        self.assertEqual(humo_salida.validar_chat(bueno, modelo="humo"), "ok")
        with self.assertRaises(humo_salida.ModeloDistinto):
            humo_salida.validar_chat({**bueno, "model": "otro"}, modelo="humo")
        for malo in (
            {},
            {"choices": []},
            {"choices": [{"message": {"content": ""}}]},
            {"choices": [{"message": {"content": 3}}]},
        ):
            with self.subTest(malo=malo), self.assertRaises(humo_salida.SalidaInvalida):
                humo_salida.validar_chat(malo, modelo="humo")

    def test_peticion_con_otro_modelo_se_rechaza(self):
        with self.assertRaises(humo_salida.ModeloDistinto):
            humo_salida.validar_peticion_modelo({"model": "otro"}, "humo")
        self.assertEqual(humo_salida.validar_peticion_modelo({"model": "humo"}, "humo"), "humo")

    def test_imagen_png_y_jpeg_con_dimensiones(self):
        png = self._ruta("a.png", _png(2, 3))
        self.assertEqual(humo_salida.validar_imagen(png, ancho=2, alto=3)["tipo"], "image/png")
        jpeg = self._ruta("a.jpg", _jpeg(4, 5))
        self.assertEqual(humo_salida.validar_imagen(jpeg, ancho=4, alto=5)["tipo"], "image/jpeg")
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_salida.validar_imagen(png, ancho=3, alto=3)
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_salida.validar_imagen(self._ruta("vacia.png", b""))

    def test_audio_wav_y_flac_con_duracion_muestreo_y_canales(self):
        wav = self._ruta("a.wav", _wav(0.25, 8000, 1))
        info = humo_salida.validar_audio(wav, duracion_s=0.25, hz=8000, canales=1)
        self.assertEqual(info["tipo"], "audio/wav")
        flac = self._ruta("a.flac", _flac(0.5, 44100, 2))
        info = humo_salida.validar_audio(flac, duracion_s=0.5, hz=44100, canales=2)
        self.assertEqual(info["tipo"], "audio/flac")
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_salida.validar_audio(wav, duracion_s=2.0)
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_salida.validar_audio(self._ruta("roto.wav", b"RIFF\x00\x00\x00\x00WAVE"))

    def test_video_mp4_con_duracion_y_dimensiones(self):
        mp4 = self._ruta("a.mp4", _mp4(2.0, 320, 240))
        info = humo_salida.validar_video(mp4, duracion_s=2.0, ancho=320, alto=240)
        self.assertAlmostEqual(info["duracion_s"], 2.0, places=3)
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_salida.validar_video(mp4, duracion_s=8.0)
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_salida.validar_video(self._ruta("mal.mp4", b"nada"))

    def test_validar_salida_por_tipo(self):
        texto = self._ruta("a.txt", b"hola")
        self.assertEqual(humo_salida.validar_salida({"tipo": "texto"}, texto)["texto"], "hola")
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_salida.validar_salida({"tipo": "audio"}, texto)
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_salida.validar_salida({"tipo": "otro"}, texto)


class TestRed(unittest.TestCase):
    def test_solo_loopback(self):
        for url in ("http://127.0.0.1:8080/x", "http://localhost:1/x", "http://[::1]:9/x"):
            self.assertIn(humo_salida.exigir_loopback(url), {"127.0.0.1", "localhost", "::1"})
        for url in (
            "https://huggingface.co/x",
            "http://example.com/x",
            "ftp://127.0.0.1/x",
            "http://127.0.0.1@example.com/x",
            "",
        ):
            with self.subTest(url=url), self.assertRaises(humo_salida.RedProhibida):
                humo_salida.exigir_loopback(url)

    def test_json_externo_falla_antes_de_abrir(self):
        with mock.patch.object(humo_salida.urllib.request, "build_opener", side_effect=AssertionError("no debe abrir")):
            with self.assertRaises(humo_salida.RedProhibida):
                humo_motores._json("http://example.com/v1/models")


class TestRapidYOllama(unittest.TestCase):
    def setUp(self):
        self.base = _sandbox()
        self.addCleanup(shutil.rmtree, self.base, True)
        self.env = mock.patch.dict(os.environ, {"BRIDA_HUMO_FIXTURES": self.base})
        self.env.start()
        self.addCleanup(self.env.stop)

    def test_rapid_sin_fixture_aplaza_sin_arrancar(self):
        with mock.patch.object(humo_motores.subprocess, "run", side_effect=AssertionError("no debe arrancar")):
            estado, detalle = humo_motores._rapid_mlx("/bin/falso", self.base)
        self.assertEqual(estado, "aplazada")
        self.assertIn("rapid-chat", detalle)

    def test_ollama_sin_fixture_aplaza_y_nunca_hace_pull(self):
        with (
            mock.patch.object(humo_motores, "verificar_cli_ollama", return_value=("ok", "CLI")),
            mock.patch.object(humo_motores, "_puerto", return_value=1),
            mock.patch.object(rutas, "exigir_nvme", lambda: None),
            mock.patch.object(rutas, "OLLAMA_SMOKE", os.path.join(self.base, "ollama")),
            mock.patch.object(humo_motores.subprocess, "run", side_effect=AssertionError("no debe llamar a ollama")),
        ):
            estado, detalle = humo_motores._ollama("/bin/true", self.base)
        self.assertEqual(estado, "aplazada")
        self.assertIn("ollama-chat", detalle)

    def test_ollama_crea_desde_la_fixture_sin_pull(self):
        gguf = b"GGUF" + b"\x00" * 64
        _fixture(self.base, "ollama-chat", {"modelo.gguf": gguf}, modelo="humo-fixture", ruta_modelo="modelo.gguf")
        fx = humo_fixtures.cargar("ollama-chat", raiz=self.base)
        registro = os.path.join(self.base, "argv.txt")

        def binario(ruta: str, contenido: str) -> str:
            with open(ruta, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\n" + contenido + "\n")
            os.chmod(ruta, 0o755)
            return ruta

        falso = binario(os.path.join(self.base, "ollama"), f'printf "%s\\n" "$@" > "{registro}"\nexit 0')
        humo_motores._crear_modelo_ollama(falso, fx, {"PATH": "/usr/bin:/bin"}, self.base)
        with open(registro, encoding="utf-8") as f:
            argv = f.read().splitlines()
        self.assertEqual(argv[:2], ["create", "humo-fixture"])
        self.assertNotIn("pull", argv)
        with open(os.path.join(self.base, "Modelfile"), encoding="utf-8") as f:
            modelfile = f.read()
        self.assertIn("FROM " + fx.ruta_modelo(), modelfile)

    def test_ollama_create_fallido_falla_cerrado(self):
        _fixture(
            self.base,
            "ollama-chat",
            {"modelo.gguf": b"GGUF" + b"\x00" * 64},
            modelo="humo-fixture",
            ruta_modelo="modelo.gguf",
        )
        fx = humo_fixtures.cargar("ollama-chat", raiz=self.base)
        falso = os.path.join(self.base, "ollama")
        with open(falso, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\necho 'no pude crear' >&2\nexit 1\n")
        os.chmod(falso, 0o755)
        with self.assertRaises(humo_salida.SalidaInvalida):
            humo_motores._crear_modelo_ollama(falso, fx, {"PATH": "/usr/bin:/bin"}, self.base)

    def test_fixture_de_ollama_sin_magia_gguf_falla(self):
        _fixture(
            self.base,
            "ollama-chat",
            {"modelo.gguf": b"NOPE" + b"\x00" * 8},
            modelo="humo-fixture",
            ruta_modelo="modelo.gguf",
        )
        fx = humo_fixtures.cargar("ollama-chat", raiz=self.base)
        with self.assertRaises(humo_fixtures.FixtureInvalida):
            humo_motores._crear_modelo_ollama("/bin/true", fx, {}, self.base)


SERVIDOR_PRISM = r"""#!%(python)s
import json, os, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
argv = sys.argv
if "--version" in argv:
    print("version: 0.7.0-dev (build 12178, commit 03ec60072)")
    raise SystemExit(0)
if "--help" in argv:
    print("--lora-scaled --lora-init-without-apply --cache-type-k --flash-attn --api-key-file --no-webui --no-slots --parallel")
    raise SystemExit(0)
modelo = argv[argv.index("-m") + 1]
puerto = int(argv[argv.index("--port") + 1])
clave = open(argv[argv.index("--api-key-file") + 1]).read().strip()
modo = os.path.join(os.path.dirname(sys.argv[0]), "modo")
modo = open(modo).read().strip() if os.path.exists(modo) else "ok"
class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def _json(self, datos, codigo=200):
        self.send_response(codigo)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(datos).encode())
    def do_GET(self):
        if self.headers.get("Authorization") != "Bearer " + clave:
            return self._json({"error": "sin clave"}, 401)
        if self.path == "/health":
            return self._json({"status": "ok"})
        if self.path == "/props":
            otro = "otro-modelo.gguf" if modo == "otro" else os.path.basename(modelo)
            return self._json({"model_path": "/modelos/" + otro})
        return self._json({}, 404)
    def do_POST(self):
        if self.headers.get("Authorization") != "Bearer " + clave:
            return self._json({"error": "sin clave"}, 401)
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if modo == "vacio":
            return self._json({"content": ""})
        return self._json({"content": "texto de la fixture"})
ThreadingHTTPServer(("127.0.0.1", puerto), H).serve_forever()
"""


class TestPrism(unittest.TestCase):
    def setUp(self):
        self.base = _sandbox()
        self.addCleanup(shutil.rmtree, self.base, True)
        self.env = mock.patch.dict(os.environ, {"BRIDA_HUMO_FIXTURES": self.base})
        self.env.start()
        self.addCleanup(self.env.stop)

    def _prism(self, modo: str = "ok"):
        raiz = os.path.join(self.base, "prism-runtime")
        os.makedirs(raiz, exist_ok=True)
        binario = os.path.join(raiz, "llama-server")
        with open(binario, "w", encoding="utf-8") as f:
            f.write(SERVIDOR_PRISM % {"python": os.path.realpath(os.sys.executable)})
        os.chmod(binario, 0o755)
        if modo != "ok":
            with open(os.path.join(raiz, "modo"), "w", encoding="utf-8") as f:
                f.write(modo)
        carpeta = _fixture(
            self.base,
            "prism-bonsai",
            {"bonsai.gguf": b"GGUF" + b"\x00" * 64, "lora.safetensors": b"lora" * 4},
            modelo="bonsai",
            ruta_modelo="bonsai.gguf",
            extra={"lora": "lora.safetensors"},
        )
        with mock.patch.object(humo_fixtures, "CATALOGO", _catalogo_de("prism-bonsai", carpeta)):
            return humo_motores._llamacpp_prism(binario, raiz)

    def test_prism_carga_bonsai_lora_y_devuelve_texto(self):
        estado, detalle = self._prism()
        self.assertEqual(estado, "ok", detalle)
        self.assertIn("Bonsai+LoRA", detalle)

    def test_prism_salida_vacia_falla(self):
        estado, detalle = self._prism("vacio")
        self.assertEqual(estado, "fallo")
        self.assertIn("salida no válida", detalle)

    def test_prism_otro_modelo_falla(self):
        estado, detalle = self._prism("otro")
        self.assertEqual(estado, "fallo")
        self.assertIn("otro modelo", detalle)

    def test_prism_sin_fixture_aplaza(self):
        raiz = os.path.join(self.base, "runtime")
        os.makedirs(raiz, exist_ok=True)
        binario = os.path.join(raiz, "llama-server")
        with open(binario, "w", encoding="utf-8") as f:
            f.write(SERVIDOR_PRISM % {"python": os.path.realpath(os.sys.executable)})
        os.chmod(binario, 0o755)
        estado, detalle = humo_motores._llamacpp_prism(binario, raiz)
        self.assertEqual(estado, "aplazada")
        self.assertIn("prism-bonsai", detalle)


if __name__ == "__main__":
    unittest.main()
