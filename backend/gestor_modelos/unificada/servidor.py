"""Servidor HTTP endurecido para la API local unificada (OpenAI / Anthropic / Ollama).

Seguridad por defecto:
- Solo loopback (`127.0.0.1`, `localhost`, `::1`), salvo con `--red`: la puerta a la red local, que abre `red_local` en
  un proceso aparte, no arranca sin clave y solo atiende a equipos de la misma red.
- Solo atiende a programas de este Mac: `Host`, `Origin` y `Content-Type` los mira `acceso_local`.
- Respuesta `OPTIONS` explícita sin CORS abierto (`*`).
- Mitigación Slowloris: timeouts de socket/lectura, tope de conexiones concurrentes y presupuesto
  global de memoria para cuerpos en vuelo.
- 413 y `Transfer-Encoding: chunked` cierran la conexión limpiamente sin desincronizar keep-alive.
- Autenticación opcional por entorno (`UNIFICADA_TOKEN`) o Keychain de macOS, nunca por argv.
  Se rechazan tokens vacíos. Sin token configurado, opera solo en loopback bajo las protecciones
  de `acceso_local` y límites de concurrencia/timeout.

Gateway:
- `--gestor` es obligatorio (sin valor por defecto): indica explícitamente la instancia de
  `mcode-servidor` a la que reenviar, por su dirección o por su nombre. Por su nombre se le sigue si cambia de puerto.
- Se lanza bajo demanda y se cierra sola tras `--inactividad` minutos sin peticiones (10 por defecto)
  para que el reposo de `mcode-servidor` vuelva a descargar los modelos.
"""
from __future__ import annotations

import argparse
import http.client
import json
import os
import secrets
import socket
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import unquote, urlparse

from .. import acceso_local, puertos_gestores
from .metricas import Metricas
from .sse import (
    AdaptadorAnthropicStream,
    AdaptadorOllamaChatStream,
    AdaptadorOllamaGenerateStream,
    AdaptadorResponsesStream,
    ejecutar_stream,
    parsear_bloque_sse,
)
from .traduccion import (
    peticion_anthropic_a_chat,
    peticion_ollama_chat_a_chat,
    peticion_ollama_generate_a_chat,
    peticion_responses_a_chat,
    respuesta_anthropic_desde_chat,
    respuesta_ollama_chat_desde_chat,
    respuesta_ollama_generate_desde_chat,
    respuesta_responses_desde_chat,
)

HOSTES_LOOPBACK = ("127.0.0.1", "localhost", "::1")
DEFAULT_PUERTO = 8920
MAX_CUERPO_BYTES = 16 * 1024 * 1024
DEFAULT_MAX_MEMORIA_CUERPOS = 64 * 1024 * 1024
DEFAULT_TIMEOUT = 30.0
DEFAULT_MAX_CONEXIONES = 64
DEFAULT_INACTIVIDAD_MIN = 10.0
SIN_CLAVE_EN_RED = "la red local exige una clave en UNIFICADA_TOKEN"


class CuerpoGrande(Exception):
    """El cuerpo de la petición supera el límite admisible."""


class TransferEncodingNoSoportado(Exception):
    """La petición usa Transfer-Encoding (p. ej. chunked), no soportado."""


class CabeceraInvalida(Exception):
    """Cabecera HTTP inválida (p. ej. Content-Length no entero o negativo)."""


class TiempoAgotado(Exception):
    """Tiempo de lectura del cuerpo agotado."""


class MemoriaCuerposAgotada(Exception):
    """Presupuesto global de memoria para cuerpos concurrentes agotado."""


class ErrorConfig(ValueError):
    """Configuración inválida del servidor unificado."""


class ErrorGateway(Exception):
    """El gateway no responde (timeout o conexión rechazada)."""


def analizar_host(host: str) -> str:
    """Solo loopback: cualquier otro host levanta ErrorConfig."""
    host = (host or "").strip().lower()
    if host not in HOSTES_LOOPBACK:
        raise ErrorConfig(
            f"solo se admite loopback ({', '.join(HOSTES_LOOPBACK)}); recibido: «{host}»"
        )
    return host


def validar_token(token: str | None) -> str | None:
    """Valida que un token suministrado no esté vacío ni solo espacios."""
    if token is None:
        return None
    if not isinstance(token, str) or not token.strip():
        raise ErrorConfig("el token de autenticación no puede estar vacío")
    return token


def leer_token_keychain(servicio: str) -> str:
    """Lee un token desde el llavero de macOS sin exponerlo en argv."""
    servicio = (servicio or "").strip()
    if not servicio:
        raise ErrorConfig("el nombre de servicio del Keychain no puede estar vacío")
    try:
        res = subprocess.run(
            ["security", "find-generic-password", "-s", servicio, "-w"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except Exception as e:
        raise ErrorConfig(f"no se pudo consultar el Keychain ({servicio}): {e}")
    if res.returncode != 0:
        raise ErrorConfig(f"no se encontró el token en Keychain para «{servicio}»")
    return validar_token(res.stdout.rstrip("\r\n")) or ""


class _PresupuestoMemoria:
    """Limita la memoria total ocupada simultáneamente por cuerpos en vuelo."""

    def __init__(self, limite_bytes: int) -> None:
        self._limite = max(1, int(limite_bytes))
        self._en_uso = 0
        self._lock = threading.Lock()

    def reservar(self, n: int) -> bool:
        if n <= 0:
            return True
        with self._lock:
            if self._en_uso + n > self._limite:
                return False
            self._en_uso += n
            return True

    def liberar(self, n: int) -> None:
        if n <= 0:
            return
        with self._lock:
            self._en_uso = max(0, self._en_uso - n)


class _Gateway:
    def __init__(self, url: str, timeout: float = 600) -> None:
        self.timeout = timeout
        self.instancia = url if url in puertos_gestores.FABRICA else None
        if self.instancia:
            return
        parsed = urlparse(url)
        if parsed.scheme not in ("http", "https"):
            raise ErrorConfig(f"gestor_url inválida: {url} (se espera http/https)")
        host = (parsed.hostname or "").strip().lower()
        if host not in HOSTES_LOOPBACK:
            raise ErrorConfig(
                f"solo se admite loopback como gestor ({', '.join(HOSTES_LOOPBACK)}); recibido: «{host}»"
            )
        self.host = host
        self.puerto = parsed.port or (443 if parsed.scheme == "https" else 80)

    def _destino(self) -> tuple[str, int]:
        if self.instancia:
            return "127.0.0.1", puertos_gestores.puerto(self.instancia)
        return self.host, self.puerto

    def abrir(self, metodo: str, ruta: str, cuerpo: bytes | None = None):
        # Durante el relevo solo se repite la conexión. Una pregunta enviada no se repite.
        limite = time.monotonic() + min(12, self.timeout)
        while True:
            conn = http.client.HTTPConnection(*self._destino(), timeout=self.timeout)
            try:
                conn.connect()
                break
            except OSError as error:
                conn.close()
                if not isinstance(error, ConnectionRefusedError) or time.monotonic() >= limite:
                    raise ErrorGateway("no se pudo conectar con el servicio local") from error
                time.sleep(0.05)
        cabeceras = {}
        if cuerpo is not None:
            cabeceras = {
                "Content-Type": "application/json",
                "Content-Length": str(len(cuerpo)),
                "Accept": "application/json",
            }
        try:
            conn.request(metodo, ruta, body=cuerpo, headers=cabeceras)
            resp = conn.getresponse()
        except Exception:
            try:
                conn.close()
            except Exception:
                pass
            raise ErrorGateway("no se pudo conectar con el servicio local")
        return conn, resp


def _normalizar_ruta_metrica(metodo: str, ruta: str) -> str:
    """Devuelve una etiqueta de baja cardinalidad para Prometheus."""
    mapa = {
        "/health": "health",
        "/metrics": "metrics",
        "/v1/models": "openai.models",
        "/models": "openai.models",
        "/v1/chat/completions": "openai.chat",
        "/v1/completions": "openai.completions",
        "/v1/embeddings": "openai.embeddings",
        "/v1/responses": "openai.responses",
        "/v1/messages": "anthropic.messages",
        "/api/version": "ollama.version",
        "/api/tags": "ollama.tags",
        "/api/show": "ollama.show",
        "/api/chat": "ollama.chat",
        "/api/generate": "ollama.generate",
        "/api/embeddings": "ollama.embeddings",
        "/api/embed": "ollama.embed",
    }
    if ruta in mapa:
        return mapa[ruta]
    if ruta.startswith("/v1/models/"):
        return "openai.models"
    return "desconocida"


class _ServidorLimitado(ThreadingHTTPServer):
    """ThreadingHTTPServer con tope de conexiones, soporte IPv6, cierre por inactividad y log conciso."""

    daemon_threads = True
    allow_reuse_address = True

    def __init__(
        self,
        server_address,
        RequestHandlerClass,
        max_conexiones: int,
        inactividad_seg: float = 0.0,
    ) -> None:
        if ":" in server_address[0]:
            self.address_family = socket.AF_INET6
        self._semaforo = threading.BoundedSemaphore(max(1, int(max_conexiones)))
        self._inactividad_seg = max(0.0, float(inactividad_seg))
        self._lock_actividad = threading.Lock()
        self._ultimo_uso = time.monotonic()
        self._en_vuelo = 0
        self._cerrado_por_inactividad = False
        self._parar_vigia = threading.Event()
        super().__init__(server_address, RequestHandlerClass)

    def handle_error(self, request, client_address) -> None:
        _, exc, _ = sys.exc_info()
        nombre = type(exc).__name__ if exc is not None else "Error"
        detalle = str(exc) if exc is not None else ""
        if isinstance(client_address, tuple) and len(client_address) >= 2:
            cli = f"{client_address[0]}:{client_address[1]}"
        else:
            cli = str(client_address)
        print(f"[unificada] error en conexión {cli}: {nombre}: {detalle}", file=sys.stderr)

    def _vigilar_inactividad(self) -> None:
        paso = min(1.0, max(0.05, self._inactividad_seg / 4.0))
        while not self._parar_vigia.wait(paso):
            with self._lock_actividad:
                inactivo = self._en_vuelo == 0 and (
                    (time.monotonic() - self._ultimo_uso) >= self._inactividad_seg
                )
            if inactivo:
                self._cerrado_por_inactividad = True
                try:
                    self.shutdown()
                except Exception:
                    pass
                return

    def serve_forever(self, poll_interval: float = 0.5) -> None:
        if self._inactividad_seg > 0:
            with self._lock_actividad:
                self._ultimo_uso = time.monotonic()
            self._parar_vigia.clear()
            hilo = threading.Thread(target=self._vigilar_inactividad, daemon=True)
            hilo.start()
        try:
            super().serve_forever(poll_interval=poll_interval)
        finally:
            self._parar_vigia.set()

    def server_close(self) -> None:
        self._parar_vigia.set()
        super().server_close()

    def process_request(self, request, client_address) -> None:
        if not self._semaforo.acquire(blocking=False):
            cuerpo = b'{"error":{"message":"demasiadas conexiones concurrentes","type":"rate_limit_error"}}'
            resp = (
                b"HTTP/1.1 503 Service Unavailable\r\n"
                b"Content-Type: application/json; charset=utf-8\r\n"
                + f"Content-Length: {len(cuerpo)}\r\n".encode()
                + b"Connection: close\r\n\r\n"
                + cuerpo
            )
            try:
                request.settimeout(1.0)
                request.sendall(resp)
            except Exception:
                pass
            finally:
                self.shutdown_request(request)
            return
        with self._lock_actividad:
            self._en_vuelo += 1
        t = threading.Thread(
            target=self._procesar_con_tope,
            args=(request, client_address),
            daemon=True,
        )
        t.start()

    def _marcar_uso(self) -> None:
        """Renueva la inactividad. Lo llama cada petición real; los sondeos de la app no la renuevan."""
        with self._lock_actividad:
            self._ultimo_uso = time.monotonic()

    def _procesar_con_tope(self, request, client_address) -> None:
        try:
            self.process_request_thread(request, client_address)
        finally:
            with self._lock_actividad:
                self._en_vuelo = max(0, self._en_vuelo - 1)
            self._semaforo.release()


# La app consulta estas rutas con la cabecera de sondeo; no son uso real y no renuevan la inactividad.
CABECERA_SONDEO = "X-Unificada-Sondeo"
RUTAS_SONDEO_HTTP = frozenset({"/metrics", "/v1/models", "/health"})


class _Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "api-unificada"

    _gateway: _Gateway
    _token: str | None
    _metricas: Metricas
    _max_cuerpo: int
    _timeout: float
    _presupuesto_memoria: _PresupuestoMemoria
    _nombre_en_red: str | None = None   # con `--red`, el nombre de este Mac en la red (vacío si no tiene)

    def setup(self) -> None:
        self.timeout = self._timeout
        super().setup()
        try:
            self.connection.settimeout(self._timeout)
        except Exception:
            pass

    def log_message(self, *args) -> None:
        pass

    # --- validación DNS rebinding, CSRF y CORS ---

    def _acceso_fallo(self, ruta: str, ruta_metrica: str, t0: float) -> bool:
        """Devuelve True si la petición no viene de quien puede hacerla (ya se le respondió el motivo)."""
        en_la_red = None
        if self._nombre_en_red is not None:
            propias = {self.connection.getsockname()[0], self._nombre_en_red.lower()} - {""}
            en_la_red = acceso_local.EnLaRed(self.client_address[0], frozenset(propias))
        rechazo = acceso_local.revisar(self.command, self.path, self.headers, en_la_red)
        if rechazo is None:
            return False
        acceso_local.descartar_cuerpo(self)
        self.close_connection = True
        self._error_protocolo(rechazo.codigo, ruta, rechazo.mensaje, ruta_metrica=ruta_metrica, t0=t0, cerrar=True)
        return True

    # --- helpers de respuesta ---

    def _escribir_json(
        self,
        estatus: int,
        cuerpo: dict,
        headers: dict | None = None,
        cerrar: bool = False,
    ) -> None:
        datos = json.dumps(cuerpo, ensure_ascii=False).encode("utf-8")
        if cerrar:
            self.close_connection = True
        self.send_response(estatus)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(datos)))
        if cerrar:
            self.send_header("Connection", "close")
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        try:
            self.wfile.write(datos)
        except Exception:
            pass

    def _responder_texto(self, estatus: int, texto: bytes, content_type: str) -> None:
        self.send_response(estatus)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(texto)))
        self.end_headers()
        try:
            self.wfile.write(texto)
        except Exception:
            pass

    def _chunked_write(self, datos: bytes) -> None:
        self.wfile.write(b"%X\r\n" % len(datos) + datos + b"\r\n")
        self.wfile.flush()

    def _chunked_fin(self) -> None:
        self.wfile.write(b"0\r\n\r\n")
        self.wfile.flush()

    def _leer_cuerpo(self) -> bytes:
        if acceso_local.cabecera_entera(self.headers, "Transfer-Encoding"):
            self.close_connection = True
            raise TransferEncodingNoSoportado(
                "Transfer-Encoding en la petición no está soportado; envía Content-Length"
            )
        raw_cl = acceso_local.cabecera_entera(self.headers, "Content-Length")
        if not raw_cl:
            return b""
        try:
            n = int(raw_cl)
        except ValueError:
            self.close_connection = True
            raise CabeceraInvalida("Content-Length inválido")
        if n < 0:
            self.close_connection = True
            raise CabeceraInvalida("Content-Length negativo")
        if n > self._max_cuerpo:
            self.close_connection = True
            raise CuerpoGrande(f"cuerpo de {n} bytes excede el límite de {self._max_cuerpo}")
        if n == 0:
            return b""
        if not self._presupuesto_memoria.reservar(n):
            self.close_connection = True
            raise MemoriaCuerposAgotada("presupuesto de memoria de cuerpos agotado")
        try:
            deadline = time.monotonic() + self._timeout
            partes: list[bytes] = []
            restante = n
            # Vacía primero, sin bloquear, todo lo que rfile haya preleído junto a las cabeceras: su
            # búfer puede superar 64 KiB y lo que quede en él ya no llega por el socket.
            self.connection.settimeout(0.0)
            while restante > 0:
                try:
                    preleido = self.rfile.read1(min(restante, 65536))
                except (BlockingIOError, socket.timeout, TimeoutError):
                    break
                if not preleido:
                    break
                partes.append(preleido)
                restante -= len(preleido)
            while restante > 0:
                queda_t = deadline - time.monotonic()
                if queda_t <= 0:
                    self.close_connection = True
                    raise TiempoAgotado("tiempo agotado leyendo el cuerpo de la petición")
                try:
                    self.connection.settimeout(min(self._timeout, max(0.001, queda_t)))
                    trozo = self.connection.recv(min(restante, 65536))
                except (socket.timeout, TimeoutError):
                    self.close_connection = True
                    raise TiempoAgotado("tiempo agotado leyendo el cuerpo de la petición")
                except OSError:
                    self.close_connection = True
                    raise TiempoAgotado("conexión interrumpida leyendo el cuerpo")
                if not trozo:
                    self.close_connection = True
                    raise TiempoAgotado("conexión cerrada antes de completar el cuerpo")
                partes.append(trozo)
                restante -= len(trozo)
            return b"".join(partes)
        finally:
            try:
                self.connection.settimeout(self._timeout)
            except Exception:
                pass
            self._presupuesto_memoria.liberar(n)

    def _auth_fallo(self, ruta: str, ruta_metrica: str, t0: float) -> bool:
        if not self._token:
            return False
        auth = self.headers.get("Authorization") or ""
        api_key = self.headers.get("x-api-key") or ""
        ok = False
        if auth.startswith("Bearer "):
            ok = secrets.compare_digest(auth[len("Bearer "):], self._token)
        elif api_key:
            ok = secrets.compare_digest(api_key, self._token)
        if ok:
            return False
        self._error_auth(ruta)
        self._registrar_metricas(ruta_metrica, t0, codigo=401)
        return True

    def _error_auth(self, ruta: str) -> None:
        if ruta.startswith("/api/"):
            self._escribir_json(401, {"error": "token inválido"})
        elif ruta.startswith("/v1/messages"):
            self._escribir_json(
                401,
                {"type": "error", "error": {"type": "authentication_error", "message": "token inválido"}},
            )
        else:
            self._escribir_json(
                401,
                {
                    "error": {
                        "message": "token inválido",
                        "type": "authentication_error",
                        "param": None,
                        "code": None,
                    }
                },
            )

    def _error_protocolo(
        self,
        codigo: int,
        ruta: str,
        mensaje: str,
        ruta_metrica: str | None = None,
        t0: float | None = None,
        cerrar: bool = False,
    ) -> None:
        if ruta.startswith("/api/"):
            self._escribir_json(codigo, {"error": mensaje}, cerrar=cerrar)
        elif ruta.startswith("/v1/messages"):
            tipo_err = "invalid_request_error" if 400 <= codigo < 500 else "server_error"
            self._escribir_json(
                codigo,
                {"type": "error", "error": {"type": tipo_err, "message": mensaje}},
                cerrar=cerrar,
            )
        else:
            tipo_err = "invalid_request_error" if 400 <= codigo < 500 else "server_error"
            self._escribir_json(
                codigo,
                {"error": {"message": mensaje, "type": tipo_err, "param": None, "code": None}},
                cerrar=cerrar,
            )
        if ruta_metrica is not None and t0 is not None:
            self._registrar_metricas(ruta_metrica, t0, codigo=codigo)

    def _registrar_metricas(
        self,
        ruta: str,
        t0: float,
        ttft: float | None = None,
        prompt: int | None = None,
        completion: int | None = None,
        codigo: int = 200,
    ) -> None:
        duracion = time.time() - t0
        toks = None
        # reloj: lo que dura algo en marcha
        if completion and duracion > 0.05:
            toks = round(completion / duracion, 3)
        self._metricas.registrar(
            ruta, codigo, duracion, ttft=ttft, prompt=prompt, completion=completion, toks_por_s=toks
        )

    def _gateway_get(self, ruta: str):
        conn, resp = self._gateway.abrir("GET", ruta)
        try:
            cuerpo = resp.read()
            headers = {k.lower(): v for k, v in resp.getheaders() if v}
            return resp.status, headers, cuerpo
        finally:
            try:
                resp.close()
            finally:
                conn.close()

    def _gateway_post(self, ruta: str, cuerpo: bytes):
        conn, resp = self._gateway.abrir("POST", ruta, cuerpo)
        try:
            cuerpo_resp = resp.read()
            headers = {k.lower(): v for k, v in resp.getheaders() if v}
            return resp.status, headers, cuerpo_resp
        finally:
            try:
                resp.close()
            finally:
                conn.close()

    def _error_desde_gateway(
        self, status: int, cuerpo_resp: bytes, ruta: str, ruta_metrica: str, t0: float
    ) -> None:
        try:
            datos = json.loads(cuerpo_resp) if cuerpo_resp else {}
        except Exception:
            datos = {}
        mensaje = datos.get("error") or {}
        if isinstance(mensaje, dict):
            texto = mensaje.get("message") or (str(mensaje) if mensaje else "el servicio local devolvió un error")
        elif isinstance(mensaje, str):
            texto = mensaje
        else:
            texto = "el servicio local devolvió un error"
        cod = 502 if status >= 500 else status
        self._error_protocolo(cod, ruta, texto, ruta_metrica=ruta_metrica, t0=t0)

    # --- despacho HTTP ---

    def do_GET(self) -> None:
        self._dispatch("GET")

    def do_POST(self) -> None:
        self._dispatch("POST")

    def do_OPTIONS(self) -> None:
        ruta = self.path.split("?", 1)[0].rstrip("/") or "/"
        ruta_metrica = _normalizar_ruta_metrica("OPTIONS", ruta)
        t0 = time.time()
        if self._acceso_fallo(ruta, ruta_metrica, t0):
            return
        self.send_response(204)
        self.send_header("Allow", "GET, POST, OPTIONS")
        self.send_header("Vary", "Origin")
        self.send_header("Content-Length", "0")
        self.end_headers()
        self._registrar_metricas(ruta_metrica, t0, codigo=204)

    def _dispatch(self, metodo: str) -> None:
        ruta = self.path.split("?", 1)[0].rstrip("/") or "/"
        sondeo = (
            metodo == "GET"
            and ruta in RUTAS_SONDEO_HTTP
            and self.headers.get(CABECERA_SONDEO) == "1"
        )
        if not sondeo:
            self.server._marcar_uso()  # type: ignore[attr-defined]
        try:
            self._dispatch_ruta(metodo)
        finally:
            if not sondeo:
                self.server._marcar_uso()  # type: ignore[attr-defined]

    def _dispatch_ruta(self, metodo: str) -> None:
        ruta = self.path.split("?", 1)[0].rstrip("/") or "/"
        ruta_metrica = _normalizar_ruta_metrica(metodo, ruta)
        t0 = time.time()
        try:
            if self._acceso_fallo(ruta, ruta_metrica, t0):
                return
            if self._auth_fallo(ruta, ruta_metrica, t0):
                return

            if metodo == "GET" and ruta == "/health":
                return self._salud(t0)
            if metodo == "GET" and ruta == "/metrics":
                return self._metrics(t0)
            if metodo == "GET" and ruta in ("/v1/models", "/models"):
                return self._models(t0)
            if metodo == "GET" and ruta.startswith("/v1/models/"):
                return self._modelo_uno(ruta, t0)
            if metodo == "POST" and ruta == "/v1/chat/completions":
                return self._chat_relay(t0)
            if metodo == "POST" and ruta == "/v1/completions":
                return self._comp_passthrough(t0)
            if metodo == "POST" and ruta == "/v1/embeddings":
                return self._embeddings_passthrough(t0)
            if metodo == "POST" and ruta == "/v1/responses":
                return self._responses(t0)
            if metodo == "POST" and ruta == "/v1/messages":
                return self._messages(t0)
            if metodo in ("GET", "POST") and ruta == "/api/version":
                return self._ollama_version(t0)
            if metodo == "GET" and ruta == "/api/tags":
                return self._ollama_tags(t0)
            if metodo == "POST" and ruta == "/api/show":
                return self._ollama_show(t0)
            if metodo == "POST" and ruta == "/api/chat":
                return self._ollama_chat(t0)
            if metodo == "POST" and ruta == "/api/generate":
                return self._ollama_generate(t0)
            if metodo == "POST" and ruta == "/api/embeddings":
                return self._ollama_embeddings(t0)
            if metodo == "POST" and ruta == "/api/embed":
                return self._ollama_embed(t0)

            self._error_protocolo(
                404, ruta, f"ruta desconocida: {metodo} {ruta}", ruta_metrica=ruta_metrica, t0=t0
            )
        except CuerpoGrande as e:
            self._error_protocolo(413, ruta, str(e), ruta_metrica=ruta_metrica, t0=t0, cerrar=True)
        except TransferEncodingNoSoportado as e:
            self._error_protocolo(501, ruta, str(e), ruta_metrica=ruta_metrica, t0=t0, cerrar=True)
        except CabeceraInvalida as e:
            self._error_protocolo(400, ruta, str(e), ruta_metrica=ruta_metrica, t0=t0, cerrar=True)
        except TiempoAgotado as e:
            self._error_protocolo(408, ruta, str(e), ruta_metrica=ruta_metrica, t0=t0, cerrar=True)
        except MemoriaCuerposAgotada as e:
            self._error_protocolo(503, ruta, str(e), ruta_metrica=ruta_metrica, t0=t0, cerrar=True)
        except ErrorGateway as e:
            self._error_protocolo(502, ruta, str(e), ruta_metrica=ruta_metrica, t0=t0)
        except Exception as e:
            self._error_protocolo(
                500, ruta, f"error interno: {type(e).__name__}: {e}",
                ruta_metrica=ruta_metrica, t0=t0,
            )

    # --- endpoints básicos ---

    def _salud(self, t0: float) -> None:
        try:
            estatus, headers, cuerpo = self._gateway_get("/health")
            self._responder_texto(estatus, cuerpo, headers.get("content-type") or "application/json")
            self._registrar_metricas("health", t0, codigo=estatus)
        except ErrorGateway as e:
            self._error_protocolo(503, "/health", str(e), ruta_metrica="health", t0=t0)

    def _metrics(self, t0: float) -> None:
        self._responder_texto(
            200,
            self._metricas.prometheus().encode("utf-8"),
            "text/plain; version=0.0.4; charset=utf-8",
        )
        self._registrar_metricas("metrics", t0, codigo=200)

    def _models(self, t0: float) -> None:
        estatus, headers, cuerpo = self._gateway_get("/v1/models")
        self._responder_texto(estatus, cuerpo, headers.get("content-type") or "application/json")
        self._registrar_metricas("openai.models", t0, codigo=estatus)

    def _modelos_del_gateway(self, ruta: str, ruta_metrica: str, t0: float) -> list[dict] | None:
        """Los modelos de `/v1/models`, o None con el fallo del gateway ya contestado: no es una lista vacía."""
        estatus, _, cuerpo = self._gateway_get("/v1/models")
        if estatus != 200:
            return self._error_desde_gateway(estatus, cuerpo, ruta, ruta_metrica, t0)
        try:
            datos = json.loads(cuerpo)
        except ValueError:
            datos = None
        modelos = (datos.get("data") or []) if isinstance(datos, dict) else None
        if not isinstance(modelos, list):
            return self._error_protocolo(502, ruta, "el servicio local devolvió una respuesta que Brida no entiende", ruta_metrica=ruta_metrica, t0=t0)
        return [m for m in modelos if isinstance(m, dict)]

    def _modelo_uno(self, ruta: str, t0: float) -> None:
        ident = unquote(ruta.rsplit("/", 1)[-1])
        modelos = self._modelos_del_gateway(ruta, "openai.models", t0)
        if modelos is None:
            return
        found = next((m for m in modelos if m.get("id") == ident), None)
        if found:
            self._escribir_json(200, found)
            self._registrar_metricas("openai.models", t0, codigo=200)
        else:
            self._error_protocolo(
                404, ruta, f"modelo desconocido: {ident}", ruta_metrica="openai.models", t0=t0
            )

    # --- OpenAI passthrough ---

    def _chat_relay(self, t0: float) -> None:
        crudo = self._leer_cuerpo()
        self._relay_raw("/v1/chat/completions", crudo, "openai.chat", t0)

    def _comp_passthrough(self, t0: float) -> None:
        crudo = self._leer_cuerpo()
        self._relay_raw("/v1/completions", crudo, "openai.completions", t0)

    def _embeddings_passthrough(self, t0: float) -> None:
        crudo = self._leer_cuerpo()
        self._relay_raw("/v1/embeddings", crudo, "openai.embeddings", t0)

    def _relay_raw(self, ruta: str, cuerpo: bytes, ruta_metrica: str, t0: float) -> None:
        conn, resp = self._gateway.abrir("POST", ruta, cuerpo)
        try:
            estatus = resp.status
            ct = resp.getheader("Content-Type") or "application/json"
            if estatus != 200:
                cuerpo_resp = resp.read()
                self._responder_texto(estatus, cuerpo_resp, ct)
                self._registrar_metricas(ruta_metrica, t0, codigo=estatus)
                return
            if "text/event-stream" in ct:
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream; charset=utf-8")
                self.send_header("Cache-Control", "no-cache")
                self.send_header("Transfer-Encoding", "chunked")
                self.end_headers()
                ttft = None
                uso = None
                buffer = b""

                def metricas_evento(evento):
                    nonlocal ttft, uso
                    if evento is None:
                        return
                    for r in evento.get("choices") or []:
                        delta = r.get("delta") or {}
                        if delta.get("content"):
                            if ttft is None:
                                ttft = time.time() - t0
                            break
                    if evento.get("usage"):
                        uso = evento["usage"]

                codigo_stream = 200
                try:
                    while True:
                        trozo = resp.read1(65536)
                        if not trozo:
                            break
                        self._chunked_write(trozo)
                        buffer += trozo
                        while b"\n\n" in buffer:
                            bloque, buffer = buffer.split(b"\n\n", 1)
                            metricas_evento(parsear_bloque_sse(bloque))
                except Exception as exc:
                    codigo_stream = 502
                    err_ev = (
                        f"data: {json.dumps({'error': {'message': f'conexión con el servicio local interrumpida: {exc}', 'type': 'server_error'}}, ensure_ascii=False)}\n\n"
                    ).encode("utf-8")
                    try:
                        self._chunked_write(err_ev)
                    except Exception:
                        pass
                if buffer.strip():
                    metricas_evento(parsear_bloque_sse(buffer))
                try:
                    self._chunked_fin()
                except Exception:
                    pass
                self._registrar_metricas(
                    ruta_metrica,
                    t0,
                    ttft=ttft,
                    prompt=((uso or {}).get("prompt_tokens") or None),
                    completion=((uso or {}).get("completion_tokens") or None),
                    codigo=codigo_stream,
                )
                return
            cuerpo_resp = resp.read()
            self._responder_texto(estatus, cuerpo_resp, ct)
            prompt = completion = None
            try:
                uso = json.loads(cuerpo_resp).get("usage") or {}
                prompt = uso.get("prompt_tokens") or None
                completion = uso.get("completion_tokens") or None
            except Exception:
                pass
            self._registrar_metricas(
                ruta_metrica, t0, prompt=prompt, completion=completion, codigo=estatus
            )
        finally:
            try:
                resp.close()
            finally:
                conn.close()

    # --- OpenAI Responses API ---

    def _responses(self, t0: float) -> None:
        crudo = self._leer_cuerpo()
        try:
            peticion = json.loads(crudo or b"{}")
        except Exception:
            return self._error_protocolo(
                400, "/v1/responses", "cuerpo JSON inválido", ruta_metrica="openai.responses", t0=t0
            )
        if not peticion.get("model"):
            return self._error_protocolo(
                400, "/v1/responses", "falta «model»", ruta_metrica="openai.responses", t0=t0
            )
        chat, avisos = peticion_responses_a_chat(peticion)
        extra_headers = {"X-Unificada-Warning": "; ".join(avisos)} if avisos else None
        cuerpo_chat = json.dumps(chat, ensure_ascii=False).encode("utf-8")
        if bool(peticion.get("stream")):
            return ejecutar_stream(
                self,
                cuerpo_chat,
                "/v1/responses",
                "openai.responses",
                AdaptadorResponsesStream(peticion),
                lambda cr: respuesta_responses_desde_chat(peticion, cr),
                t0,
                extra_headers=extra_headers,
            )
        status, _, cuerpo_resp = self._gateway_post("/v1/chat/completions", cuerpo_chat)
        if status != 200:
            return self._error_desde_gateway(status, cuerpo_resp, "/v1/responses", "openai.responses", t0)
        try:
            chat_resp = json.loads(cuerpo_resp)
        except Exception:
            return self._error_protocolo(
                502, "/v1/responses", "el servicio local devolvió una respuesta que Brida no entiende",
                ruta_metrica="openai.responses", t0=t0,
            )
        uso = chat_resp.get("usage") or {}
        self._registrar_metricas(
            "openai.responses", t0,
            prompt=uso.get("prompt_tokens") or None,
            completion=uso.get("completion_tokens") or None,
            codigo=200,
        )
        self._escribir_json(200, respuesta_responses_desde_chat(peticion, chat_resp), headers=extra_headers)

    # --- Anthropic Messages ---

    def _messages(self, t0: float) -> None:
        crudo = self._leer_cuerpo()
        try:
            peticion = json.loads(crudo or b"{}")
        except Exception:
            return self._error_protocolo(
                400, "/v1/messages", "cuerpo JSON inválido", ruta_metrica="anthropic.messages", t0=t0
            )
        if not peticion.get("model"):
            return self._error_protocolo(
                400, "/v1/messages", "falta «model»", ruta_metrica="anthropic.messages", t0=t0
            )
        if peticion.get("max_tokens") is None:
            return self._error_protocolo(
                400, "/v1/messages", "falta «max_tokens»", ruta_metrica="anthropic.messages", t0=t0
            )
        chat = peticion_anthropic_a_chat(peticion)
        cuerpo_chat = json.dumps(chat, ensure_ascii=False).encode("utf-8")
        if bool(peticion.get("stream")):
            return ejecutar_stream(
                self,
                cuerpo_chat,
                "/v1/messages",
                "anthropic.messages",
                AdaptadorAnthropicStream(peticion),
                lambda cr: respuesta_anthropic_desde_chat(peticion, cr),
                t0,
            )
        status, _, cuerpo_resp = self._gateway_post("/v1/chat/completions", cuerpo_chat)
        if status != 200:
            return self._error_desde_gateway(status, cuerpo_resp, "/v1/messages", "anthropic.messages", t0)
        try:
            chat_resp = json.loads(cuerpo_resp)
        except Exception:
            return self._error_protocolo(
                502, "/v1/messages", "el servicio local devolvió una respuesta que Brida no entiende",
                ruta_metrica="anthropic.messages", t0=t0,
            )
        uso = chat_resp.get("usage") or {}
        self._registrar_metricas(
            "anthropic.messages", t0,
            prompt=uso.get("prompt_tokens") or None,
            completion=uso.get("completion_tokens") or None,
            codigo=200,
        )
        self._escribir_json(200, respuesta_anthropic_desde_chat(peticion, chat_resp))

    # --- Ollama ---

    def _ollama_version(self, t0: float) -> None:
        self._escribir_json(200, {"version": "1.0.0"})
        self._registrar_metricas("ollama.version", t0, codigo=200)

    def _ollama_tags(self, t0: float) -> None:
        models = self._modelos_del_gateway("/api/tags", "ollama.tags", t0)
        if models is None:
            return
        self._escribir_json(
            200,
            {
                "models": [
                    {
                        "name": m.get("id"),
                        "model": m.get("id"),
                        "modified_at": "",
                        "size": 0,
                        "digest": "",
                        "details": {
                            "parent_model": "",
                            "format": "",
                            "family": "",
                            "families": [],
                            "parameter_size": "",
                            "quantization_level": "",
                        },
                    }
                    for m in models
                ]
            },
        )
        self._registrar_metricas("ollama.tags", t0, codigo=200)

    def _ollama_show(self, t0: float) -> None:
        crudo = self._leer_cuerpo()
        try:
            peticion = json.loads(crudo or b"{}")
        except Exception:
            return self._error_protocolo(
                400, "/api/show", "cuerpo JSON inválido", ruta_metrica="ollama.show", t0=t0
            )
        modelo = peticion.get("model") or peticion.get("name")
        if not modelo:
            return self._error_protocolo(
                400, "/api/show", "falta «model»", ruta_metrica="ollama.show", t0=t0
            )
        modelos = self._modelos_del_gateway("/api/show", "ollama.show", t0)
        if modelos is None:
            return
        if modelo not in {m.get("id") for m in modelos}:
            return self._error_protocolo(
                404, "/api/show", f"modelo «{modelo}» no encontrado",
                ruta_metrica="ollama.show", t0=t0,
            )
        self._escribir_json(
            200,
            {
                "license": "",
                "modelfile": "",
                "template": "",
                "parameters": "",
                "details": {
                    "parent_model": "",
                    "format": "",
                    "family": "",
                    "families": [],
                    "parameter_size": "",
                    "quantization_level": "",
                },
                "model": modelo,
            },
        )
        self._registrar_metricas("ollama.show", t0, codigo=200)

    def _ollama_chat(self, t0: float) -> None:
        crudo = self._leer_cuerpo()
        try:
            peticion = json.loads(crudo or b"{}")
        except Exception:
            return self._error_protocolo(
                400, "/api/chat", "cuerpo JSON inválido", ruta_metrica="ollama.chat", t0=t0
            )
        if not peticion.get("model"):
            return self._error_protocolo(
                400, "/api/chat", "falta «model»", ruta_metrica="ollama.chat", t0=t0
            )
        chat, es_stream = peticion_ollama_chat_a_chat(peticion)
        cuerpo_chat = json.dumps(chat, ensure_ascii=False).encode("utf-8")
        if es_stream:
            return ejecutar_stream(
                self,
                cuerpo_chat,
                "/api/chat",
                "ollama.chat",
                AdaptadorOllamaChatStream(peticion),
                lambda cr: respuesta_ollama_chat_desde_chat(peticion, cr),
                t0,
            )
        status, _, cuerpo_resp = self._gateway_post("/v1/chat/completions", cuerpo_chat)
        if status != 200:
            return self._error_desde_gateway(status, cuerpo_resp, "/api/chat", "ollama.chat", t0)
        try:
            chat_resp = json.loads(cuerpo_resp)
        except Exception:
            return self._error_protocolo(
                502, "/api/chat", "el servicio local devolvió una respuesta que Brida no entiende", ruta_metrica="ollama.chat", t0=t0
            )
        uso = chat_resp.get("usage") or {}
        self._registrar_metricas(
            "ollama.chat", t0,
            prompt=uso.get("prompt_tokens") or None,
            completion=uso.get("completion_tokens") or None,
            codigo=200,
        )
        self._escribir_json(200, respuesta_ollama_chat_desde_chat(peticion, chat_resp))

    def _ollama_generate(self, t0: float) -> None:
        crudo = self._leer_cuerpo()
        try:
            peticion = json.loads(crudo or b"{}")
        except Exception:
            return self._error_protocolo(
                400, "/api/generate", "cuerpo JSON inválido", ruta_metrica="ollama.generate", t0=t0
            )
        if not peticion.get("model"):
            return self._error_protocolo(
                400, "/api/generate", "falta «model»", ruta_metrica="ollama.generate", t0=t0
            )
        chat, es_stream = peticion_ollama_generate_a_chat(peticion)
        cuerpo_chat = json.dumps(chat, ensure_ascii=False).encode("utf-8")
        if es_stream:
            return ejecutar_stream(
                self,
                cuerpo_chat,
                "/api/generate",
                "ollama.generate",
                AdaptadorOllamaGenerateStream(peticion),
                lambda cr: respuesta_ollama_generate_desde_chat(peticion, cr),
                t0,
            )
        status, _, cuerpo_resp = self._gateway_post("/v1/chat/completions", cuerpo_chat)
        if status != 200:
            return self._error_desde_gateway(status, cuerpo_resp, "/api/generate", "ollama.generate", t0)
        try:
            chat_resp = json.loads(cuerpo_resp)
        except Exception:
            return self._error_protocolo(
                502, "/api/generate", "el servicio local devolvió una respuesta que Brida no entiende",
                ruta_metrica="ollama.generate", t0=t0,
            )
        uso = chat_resp.get("usage") or {}
        self._registrar_metricas(
            "ollama.generate", t0,
            prompt=uso.get("prompt_tokens") or None,
            completion=uso.get("completion_tokens") or None,
            codigo=200,
        )
        self._escribir_json(200, respuesta_ollama_generate_desde_chat(peticion, chat_resp))

    def _ollama_embeddings(self, t0: float) -> None:
        crudo = self._leer_cuerpo()
        try:
            peticion = json.loads(crudo or b"{}")
        except Exception:
            return self._error_protocolo(
                400, "/api/embeddings", "cuerpo JSON inválido",
                ruta_metrica="ollama.embeddings", t0=t0,
            )
        if not peticion.get("model"):
            return self._error_protocolo(
                400, "/api/embeddings", "falta «model»",
                ruta_metrica="ollama.embeddings", t0=t0,
            )
        prompt = peticion.get("prompt") or peticion.get("input") or ""
        entrada = prompt if isinstance(prompt, list) else [prompt]
        cuerpo_embed = {"model": peticion["model"], "input": entrada}
        status, _, cuerpo_resp = self._gateway_post(
            "/v1/embeddings", json.dumps(cuerpo_embed, ensure_ascii=False).encode("utf-8")
        )
        if status != 200:
            return self._error_desde_gateway(
                status, cuerpo_resp, "/api/embeddings", "ollama.embeddings", t0
            )
        try:
            datos = json.loads(cuerpo_resp)
        except Exception:
            return self._error_protocolo(
                502, "/api/embeddings", "el servicio local devolvió una respuesta que Brida no entiende",
                ruta_metrica="ollama.embeddings", t0=t0,
            )
        data = datos.get("data") or []
        embedding = data[0].get("embedding") if data else None
        self._registrar_metricas(
            "ollama.embeddings", t0,
            prompt=((datos.get("usage") or {}).get("prompt_tokens") or None),
            codigo=200,
        )
        self._escribir_json(200, {"embedding": embedding})

    def _ollama_embed(self, t0: float) -> None:
        crudo = self._leer_cuerpo()
        try:
            peticion = json.loads(crudo or b"{}")
        except Exception:
            return self._error_protocolo(
                400, "/api/embed", "cuerpo JSON inválido", ruta_metrica="ollama.embed", t0=t0
            )
        if not peticion.get("model"):
            return self._error_protocolo(
                400, "/api/embed", "falta «model»", ruta_metrica="ollama.embed", t0=t0
            )
        raw_input = peticion.get("input")
        if raw_input is None:
            raw_input = peticion.get("prompt") or ""
        entrada = raw_input if isinstance(raw_input, list) else [raw_input]
        cuerpo_embed = {"model": peticion["model"], "input": entrada}
        status, _, cuerpo_resp = self._gateway_post(
            "/v1/embeddings", json.dumps(cuerpo_embed, ensure_ascii=False).encode("utf-8")
        )
        if status != 200:
            return self._error_desde_gateway(status, cuerpo_resp, "/api/embed", "ollama.embed", t0)
        try:
            datos = json.loads(cuerpo_resp)
        except Exception:
            return self._error_protocolo(
                502, "/api/embed", "el servicio local devolvió una respuesta que Brida no entiende", ruta_metrica="ollama.embed", t0=t0
            )
        data = datos.get("data") or []
        embeddings = [item.get("embedding") for item in data if "embedding" in item]
        uso = datos.get("usage") or {}
        prompt_tok = int(uso.get("prompt_tokens") or 0)
        self._registrar_metricas("ollama.embed", t0, prompt=prompt_tok or None, codigo=200)
        self._escribir_json(
            200,
            {
                "model": peticion["model"],
                "embeddings": embeddings,
                "prompt_eval_count": prompt_tok,
            },
        )


# ---------------------------------------------------------------------------
# Arranque
# ---------------------------------------------------------------------------

def crear_servidor(
    host: str = "127.0.0.1",
    puerto: int = DEFAULT_PUERTO,
    gestor_url: str | None = None,
    token: str | None = None,
    metricas: Metricas | None = None,
    max_cuerpo: int | None = None,
    timeout: float | None = None,
    max_conexiones: int | None = None,
    max_memoria_cuerpos: int | None = None,
    inactividad: float | None = None,
    nombre_en_red: str | None = None,
) -> _ServidorLimitado:
    """Crea el servidor (no lo arranca). Exige gestor_url y valida loopback y token no vacío. Con `nombre_en_red` escucha
    en la red local, y entonces la clave es obligatoria."""
    if not gestor_url or not isinstance(gestor_url, str) or not gestor_url.strip():
        raise ErrorConfig("falta gestor_url (--gestor es obligatorio)")
    token_val = validar_token(token)
    if nombre_en_red is None:
        host = analizar_host(host)
    elif token_val is None:
        raise ErrorConfig(SIN_CLAVE_EN_RED)
    else:
        host = "0.0.0.0"
    gateway = _Gateway(gestor_url)
    cap = max_cuerpo if max_cuerpo is not None else MAX_CUERPO_BYTES
    tout = float(timeout) if timeout is not None else DEFAULT_TIMEOUT
    if tout <= 0:
        raise ErrorConfig("timeout debe ser positivo")
    max_conn = int(max_conexiones) if max_conexiones is not None else DEFAULT_MAX_CONEXIONES
    if max_conn <= 0:
        raise ErrorConfig("max_conexiones debe ser positivo")
    max_mem = (
        int(max_memoria_cuerpos)
        if max_memoria_cuerpos is not None
        else DEFAULT_MAX_MEMORIA_CUERPOS
    )
    inact_min = DEFAULT_INACTIVIDAD_MIN if inactividad is None else float(inactividad)
    if inact_min < 0:
        raise ErrorConfig("inactividad no puede ser negativa")
    presupuesto = _PresupuestoMemoria(max_mem)

    class Handler(_Handler):
        _nombre_en_red = nombre_en_red

    try:
        srv = _ServidorLimitado(
            (host, puerto),
            Handler,
            max_conexiones=max_conn,
            inactividad_seg=inact_min * 60.0,
        )
    except OSError as e:
        raise ErrorConfig(f"no se puede escuchar en {host}:{puerto}: {e}") from e
    srv._gateway = gateway  # type: ignore[attr-defined]
    srv._token = token_val  # type: ignore[attr-defined]
    srv._metricas = metricas or Metricas()  # type: ignore[attr-defined]

    Handler._gateway = gateway
    Handler._token = token_val
    Handler._metricas = srv._metricas  # type: ignore[attr-defined]
    Handler._max_cuerpo = cap
    Handler._timeout = tout
    Handler._presupuesto_memoria = presupuesto
    return srv


def _resolver_token_entorno_o_keychain(keychain_servicio: str | None) -> str | None:
    if "UNIFICADA_TOKEN" in os.environ:
        return validar_token(os.environ["UNIFICADA_TOKEN"])
    servicio = keychain_servicio or os.environ.get("UNIFICADA_KEYCHAIN_SERVICIO")
    if servicio:
        return leer_token_keychain(servicio)
    return None


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "API local unificada (OpenAI / Anthropic / Ollama) delante del gateway mcode-servidor. "
            "Se lanza bajo demanda y se cierra tras --inactividad minutos sin peticiones. "
            "El token se pasa solo por UNIFICADA_TOKEN o Keychain (--keychain-servicio), nunca por argv."
        )
    )
    parser.add_argument(
        "--host",
        default="127.0.0.1",
        help="host a escuchar (solo loopback: 127.0.0.1, localhost, ::1)",
    )
    parser.add_argument(
        "--puerto", type=int, default=DEFAULT_PUERTO, help=f"puerto (por defecto {DEFAULT_PUERTO})"
    )
    parser.add_argument(
        "--gestor",
        required=True,
        help="gateway mcode-servidor, obligatorio: su URL base (p. ej. http://127.0.0.1:8790) o su nombre (p. ej. mcode)",
    )
    parser.add_argument(
        "--inactividad",
        type=float,
        default=DEFAULT_INACTIVIDAD_MIN,
        help=f"minutos sin peticiones antes de cerrarse (por defecto {int(DEFAULT_INACTIVIDAD_MIN)}; 0 desactiva)",
    )
    parser.add_argument(
        "--keychain-servicio",
        default=None,
        help="nombre de servicio en el llavero de macOS para leer el token Bearer",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=DEFAULT_TIMEOUT,
        help=f"timeout de socket/lectura en segundos (por defecto {DEFAULT_TIMEOUT})",
    )
    parser.add_argument(
        "--max-conexiones",
        type=int,
        default=DEFAULT_MAX_CONEXIONES,
        help=f"máximo de conexiones concurrentes (por defecto {DEFAULT_MAX_CONEXIONES})",
    )
    parser.add_argument(
        "--red",
        action="store_true",
        help="atiende a los equipos de la red local; exige una clave en UNIFICADA_TOKEN",
    )
    args = parser.parse_args(argv)

    try:
        token = _resolver_token_entorno_o_keychain(args.keychain_servicio)
        host = analizar_host(args.host)
        if args.red and "UNIFICADA_TOKEN" not in os.environ:
            raise ErrorConfig(SIN_CLAVE_EN_RED)
        server = crear_servidor(
            host=host,
            puerto=args.puerto,
            gestor_url=args.gestor,
            token=token,
            timeout=args.timeout,
            max_conexiones=args.max_conexiones,
            inactividad=args.inactividad,
            nombre_en_red=os.environ.get("UNIFICADA_NOMBRE", "") if args.red else None,
        )
    except (ErrorConfig, OSError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 2

    host, puerto_real = server.server_address[:2]
    auth = "con token (entorno/Keychain)" if token else "sin token (solo loopback + Host/Origin/CSRF)"
    inact = f"inactividad {args.inactividad:g} min" if args.inactividad > 0 else "sin cierre por inactividad"
    print(f"API unificada (OpenAI/Anthropic/Ollama) — {host}:{puerto_real} — {auth} — {inact} — gestor {args.gestor}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nparando…")
    finally:
        if server._cerrado_por_inactividad:
            print("cerrada por inactividad")
        server.server_close()
    return 0
