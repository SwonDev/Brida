"""Servidor HTTP del gestor: rutas, proxy de chat y reenvío de peticiones al motor."""

from __future__ import annotations

import json
import select
import socket
import sys
import threading
import time
import http.client
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from gestor_modelos import claves_motor, cuerpo_http, cuerpo_peticion, idioma, modalidades, motivos_encendido
from gestor_modelos.acceso_local import SoloEsteMac

from .contexto import GRACIA, INSTANCIA, LIB, log, registrar_error_cierre
from .memoria import (
    RECHAZO_MEMORIA,
    _anotar_huella,
    _anotar_huella_puerto,
    anotar_corte,
    motivo_encendiendose,
    motivo_ocupado,
)
from .peticiones import (
    ACTIVAS,
    ESPERAS,
    Turno,
    _RE_TEXTO,
    _cerrojo_activas,
    actividad,
    anotar_ajenos,
    neutralizar_marcas_imagen,
    preparar_imagenes,
    registrar_peticion,
    marcar_uso,
    registrar_uso,
    registro_uso,
    sesion_de,
    tokens_estimados,
    traducir_razonamiento,
    volcar_peticion,
)
from .procesos_motor import MODELO_PERDIDO, nombre_visible, recuperar_compartido
from .lanzamiento import _contacto, consultar_health_mtplx, ident_de_modelo, puerto_de_modelo, puerto_dedicado

gestor = None

# ─── HTTP ────────────────────────────────────────────────────────────────────

MAX_HILOS_HTTP = 64
PLAZO_COMPROBAR_S = 10   # lo que se insiste al servidor de una modalidad que tarda
# Plazo por operación de socket, no para la petición completa: cierra escrituras bloqueadas
# cuando el cliente dejó de leer y permite que una subida activa dure más si sigue avanzando.
PLAZO_ESCRITURA_CLIENTE_S = 10.0


def _comprobar_modalidad(ident: str, spec: dict, puerto: int, ruta: str) -> str | None:
    """El motivo de no mandar nada al servidor de una modalidad; `None` si atiende en su puerto y es el suyo. Al que
    tarda, o del que no se sabe de quién es, se le vuelve a preguntar hasta `PLAZO_COMPROBAR_S`."""
    fin = time.monotonic() + PLAZO_COMPROBAR_S
    while True:
        contesta = _contacto(puerto, ruta)
        suyo = contesta and gestor.es_su_servidor(ident, spec, puerto, sin_servicio=True)
        if suyo:
            return None
        if contesta is False or contesta is None and time.monotonic() >= fin:
            return f"el servidor de «{ident}» (:{puerto}) no responde"
        if contesta and (suyo is False or time.monotonic() >= fin):
            clave = "dedicado_puerto_ajeno" if suyo is False else "dedicado_sin_comprobar"
            return idioma.texto(clave, modelo=ident, puerto=str(puerto))
        time.sleep(0.5)


class ServidorGestor(ThreadingHTTPServer):
    """Servidor HTTP con concurrencia acotada y cierre que no espera a los relés."""

    daemon_threads = True
    block_on_close = False
    request_queue_size = 64

    def __init__(self, direccion, handler, *, limite_hilos: int = MAX_HILOS_HTTP):
        if limite_hilos < 1:
            raise ValueError("el límite de hilos debe ser positivo")
        self._cupos_http = threading.BoundedSemaphore(limite_hilos)
        super().__init__(direccion, handler)

    def process_request(self, request, client_address):
        if not self._cupos_http.acquire(blocking=False):
            cuerpo = b'{"error":{"message":"gestor ocupado; vuelve a intentarlo"}}'
            try:
                request.settimeout(1.0)
                request.sendall(
                    b"HTTP/1.1 503 Service Unavailable\r\n"
                    b"Content-Type: application/json; charset=utf-8\r\n"
                    b"Connection: close\r\n"
                    b"Retry-After: 1\r\n"
                    + f"Content-Length: {len(cuerpo)}\r\n\r\n".encode("ascii")
                    + cuerpo
                )
            except OSError as error:
                registrar_error_cierre("no se pudo enviar la respuesta de saturación", error)
            finally:
                self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self._cupos_http.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._cupos_http.release()

    def handle_error(self, request, client_address):
        error = sys.exc_info()[1]
        if isinstance(error, (BrokenPipeError, ConnectionResetError, ConnectionAbortedError, TimeoutError)):
            return   # los cierres de cliente durante un stream son normales
        super().handle_error(request, client_address)


class Handler(SoloEsteMac, BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "mcode-servidor"
    timeout = PLAZO_ESCRITURA_CLIENTE_S

    def log_message(self, *a):
        pass

    def _sin_encender(self, ident: str, motivo: str) -> dict:
        """El error con el que se contesta a quien pidió `ident`: el motivo, dicho para la persona."""
        return {"error": {"message": motivos_encendido.para_la_persona(motivo, ident, nombre_visible)}}

    def _json(self, datos: dict, codigo: int = 200) -> None:
        cuerpo = json.dumps(datos).encode()
        self.send_response(codigo)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)

    def do_GET(self) -> None:
        if cuerpo_http.leer(self) is None:   # no se usa, pero sin leer se tomaría por la petición siguiente
            return
        ruta = self.path.split("?")[0].rstrip("/")

        if ruta == "/health":
            modelo = gestor.backend_modelo
            motor_activo, causa = gestor.motor_activo()
            datos = {"status": "ok", "instancia": INSTANCIA, "modelo": modelo, "motor": motor_activo,
                     "sesiones": gestor.sesiones, "en_vuelo": gestor.en_vuelo,
                     "kv": gestor.kv.estado(), "respuestas": gestor.respondiendo()}
            dedicados = {m: n for m, n in datos["respuestas"].items()
                         if puerto_dedicado(gestor.catalogo.get(m) or {})}
            if dedicados:
                datos["dedicados_en_vuelo"] = dedicados
            if causa:
                datos["motor_causa"] = causa
            if motor_activo == "mtplx":
                datos["salud_mtplx"] = consultar_health_mtplx(gestor.puerto_activo)
            if gestor.contexto_efectivo is not None:
                datos["contexto"] = gestor.contexto_efectivo
            if gestor.paralelismo_efectivo is not None:
                datos["paralelismo"] = gestor.paralelismo_efectivo
            if GRACIA >= 30:
                datos["ttl_s"] = GRACIA
            if gestor.contexto_aviso:
                datos["contexto_aviso"] = gestor.contexto_aviso
            return self._json(datos)

        if ruta == "/actividad":   # Peticiones en curso de esta instancia (sin texto)
            return self._json(actividad())

        if ruta == "/metrics":   # Prometheus SOLO si el usuario lo activa (ajuste «prometheus_http»); loopback
            try:
                sys.path.insert(0, LIB) if LIB not in sys.path else None
                from gestor_modelos import rutas as _rutas
                if not _rutas.ajuste("prometheus_http"):
                    return self._json({"error": {"message": "métricas Prometheus desactivadas"}}, 404)
                cuerpo = open(_rutas.estado("metricas.prom"), "rb").read()
            except OSError:
                cuerpo = b""
            self.send_response(200)
            self.send_header("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
            self.send_header("Content-Length", str(len(cuerpo)))
            self.end_headers()
            self.wfile.write(cuerpo)
            return

        if ruta in ("/v1/models", "/models"):
            gestor.refrescar_catalogo()
            # El catálogo es estático: nunca depende de lo que esté cargado. El
            # selector de mcode tiene 10 s de timeout y lanza 502 si falla.
            datos = [{"id": ident, "object": "model",
                      "display_name": ident.replace("-", " ").title(),
                      "owned_by": "mcode-servidor"}
                     for ident in sorted(modalidades.solo_chat(gestor.catalogo))]
            return self._json({"object": "list", "data": datos})

        if ruta.startswith("/v1/"):
            return self._proxy("GET")
        self._json({"error": {"message": f"ruta desconocida: {self.path}"}}, 404)

    def do_POST(self) -> None:
        # El `finally` es la red de seguridad del cliente sin envoltorio: al acabar
        # cada petición se reprograma la descarga por inactividad (si no hay sesión
        # de envoltorio). Así omp —que no abre el socket— también suelta su modelo.
        try:
            ruta = self.path.split("?")[0].rstrip("/")
            if ruta in ("/abortar", "/descargar") and (cuerpo := cuerpo_http.leer(self)) is None:
                return
            if ruta == "/abortar":
                try:
                    pid = str(json.loads(cuerpo[:1024] or b"{}").get("id") or "")
                except ValueError:
                    pid = ""
                with _cerrojo_activas:
                    act = ACTIVAS.get(pid)
                    if act:
                        act["abortar"].set()
                        act["fase"] = "cancelando"
                return self._json({"abortada": pid} if act else {"error": {"message": "no hay ninguna petición con ese id"}},
                                  200 if act else 404)
            if ruta == "/descargar":
                # Descarga a demanda (`mcode-servidor --descargar`): suelta la memoria
                # ya, sin esperar a la gracia. La siguiente petición lo recarga. Con
                # `?si_ocioso=1` (lo pide otra instancia que va a cargar) no se corta una
                # respuesta en marcha: se contesta 409 y esa instancia avisa a su harness.
                with gestor.lock:
                    if "si_ocioso=1" in self.path and gestor.respondiendo().get(gestor.backend_modelo or ""):
                        return self._json({"ocupado": gestor.backend_modelo,
                                           "instancia": INSTANCIA}, 409)
                    antes = gestor.backend_modelo
                    if gestor.temporizador:
                        gestor.temporizador.cancel()
                    gestor.parar_backend()
                log(f"descarga pedida a mano ({antes or 'nada cargado'})")
                return self._json({"descargado": antes})
            gestor.contar_en_vuelo(1)
            try:   # la petición ya cuenta mientras llega su cuerpo: nadie apaga el modelo entretanto
                if (cuerpo := cuerpo_http.leer(self)) is None:
                    return
                if ruta.endswith("/chat/completions"):
                    return self._chat(cuerpo)
                if self.path.startswith("/v1/"):
                    return self._proxy("POST", cuerpo)
                self._json({"error": {"message": f"ruta desconocida: {self.path}"}}, 404)
            finally:
                gestor.contar_en_vuelo(-1)
        finally:
            gestor.programar_descarga_si_sin_envoltorio()

    # --- petición de chat --------------------------------------------------

    def _proxy(self, metodo: str, crudo: bytes = b"") -> None:
        """Rutas /v1/ que no son chat (audio, OCR, reranker…): van al servidor dedicado de su modelo.

        El modelo sale del cuerpo (JSON o multipart) o de la consulta. La clonación sin consentimiento
        confirmado se rechaza antes de tocar el motor. La respuesta del motor se devuelve tal cual.

        Una modalidad NO pasa por asegurar_backend: nunca desaloja ni reapunta al chat propio. Solo
        comprueba la salud de su puerto compartido y reenvía. El chat (sin modalidad) va como siempre.
        """
        tipo = self.headers.get("Content-Type", "")
        formulario = bool(crudo) and modalidades.es_formulario(tipo)
        if formulario:   # antes que el modelo: si no se puede leer, tampoco se sabe cuál pide
            campos = modalidades.campos_de_formulario(tipo, crudo)
            if motivo := cuerpo_peticion.motivo_formulario(None if campos is None else [n for n, _ in campos]):
                return self._json({"error": {"message": motivo}}, 400)
        ident = modalidades.modelo_de_peticion(self.path, tipo, crudo)
        gestor.refrescar_catalogo()
        if not ident or ident not in gestor.catalogo:
            return self._json({"error": {"message": f"falta «model» o no está en el catálogo: {ident or '—'}"}}, 400)
        spec = gestor.catalogo.get(ident) or {}
        modalidad = spec.get("modalidad")
        if not modalidad and not cuerpo_peticion.ruta_admitida(metodo, self.path):
            return self._json({"error": {"message": idioma.texto("ruta_no_admitida", ruta=self.path[:200])}}, 403)
        if not formulario:
            crudo, sobran, motivo = cuerpo_peticion.revisar_json(crudo)
            anotar_ajenos(ident, sobran)
            if motivo:
                return self._json({"error": {"message": motivo}}, 400)
        if modalidad:
            if not modalidades.ruta_permitida(modalidad, metodo, self.path):
                return self._json({"error": {"message": f"ruta no permitida para «{ident}» ({modalidad}): {self.path}"}}, 403)
            motivo = modalidades.validar_clonacion(self.path, crudo)
            if motivo:
                return self._json({"error": {"message": motivo}}, 403)
            if modalidad == "musica" and metodo == "GET":
                param = modalidades.param_archivo_en(self.path)
                if param:
                    return self._json({"error": {"message": f"parámetro de archivo no permitido para «{ident}» ({modalidad}): {param}"}}, 403)
            srv = spec.get("compartido") or {}
            puerto = int(srv.get("puerto") or spec.get("puerto") or 0)
            if not puerto:
                return self._json(self._sin_encender(ident, f"«{ident}» no declara su puerto compartido"), 503)
            if motivo := _comprobar_modalidad(ident, spec, puerto, modalidades.ruta_salud(spec.get("motor"))):
                return self._json(self._sin_encender(ident, motivo), 503)
            peticion = urllib.request.Request(
                modalidades.url_de_reenvio(puerto, self.path),
                data=crudo if metodo == "POST" else None, method=metodo,
                headers={"Content-Type": tipo or "application/json"} if tipo or metodo == "POST" else {})
            turno = Turno(gestor.kv, 0, 0, modelo=ident)   # no espera sitio, pero nadie apaga su servidor a media respuesta
            turno.responde(gestor)
            marcar_uso(ident)
            try:
                return self._reenviar(ident, peticion)
            finally:
                marcar_uso(ident)
                turno.soltar()
        motivo = modalidades.validar_clonacion(self.path, crudo)
        if motivo:
            return self._json({"error": {"message": motivo}}, 403)
        # Como el chat: con otro modelo respondiendo en esta instancia espera su turno, y mientras responde nadie lo apaga.
        registrar_uso(ident, self.client_address)
        turno = Turno(gestor.kv, gestor.capacidad_kv(ident) or (1 << 60), tokens_estimados(crudo), modelo=ident,
                      en_marcha=lambda: gestor.en_marcha(ident))
        try:
            if not self._esperar_turno(turno, threading.Event()):
                if turno.ocupado:
                    self._json(self._sin_encender(ident, self._otro_ocupado(ident, turno)), 503)
                return   # si no, el cliente se fue mientras esperaba
            self._anotar_espera(ident, turno)
            ok, motivo = gestor.asegurar_backend(ident, turno=turno)
            if not ok:
                return self._json(self._sin_encender(ident, motivo), 503)
            if crudo and spec.get("motor") == "mlx" and not modalidades.es_formulario(tipo):
                crudo = self._reapuntar_modelo(crudo, json.loads(crudo))
            self._reenviar(ident, urllib.request.Request(
                modalidades.url_de_reenvio(puerto_de_modelo(ident), self.path),
                data=crudo if metodo == "POST" else None, method=metodo,
                headers={"Content-Type": tipo or "application/json"} if tipo or metodo == "POST" else {}))
        finally:
            registrar_uso(ident, self.client_address)
            turno.soltar()

    def _reenviar(self, ident: str, peticion: urllib.request.Request) -> None:
        """La respuesta del servidor de `ident`, tal cual."""
        try:
            with urllib.request.urlopen(peticion, timeout=900) as r:
                codigo, cabecera, cuerpo = r.status, r.headers.get("Content-Type"), r.read()
        except urllib.error.HTTPError as e:
            codigo, cabecera, cuerpo = e.code, e.headers.get("Content-Type"), e.read()
        except OSError as e:
            return self._json({"error": {"message": f"el servidor de «{ident}» no responde: {e}"}}, 502)
        self.send_response(codigo)
        self.send_header("Content-Type", cabecera or "application/octet-stream")
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)

    def _error_sse(self, mensaje: str) -> None:
        """Un error después de haber mandado el 200 solo puede ir por el stream."""
        marco = json.dumps({"error": {"message": mensaje, "type": "servidor_mcode"}})
        self._chunk(f"data: {marco}\n\ndata: [DONE]\n\n".encode())
        self._cerrar_chunked()

    def _chunk(self, datos: bytes) -> None:
        self.wfile.write(f"{len(datos):X}\r\n".encode() + datos + b"\r\n")
        self.wfile.flush()

    def _cerrar_chunked(self) -> None:
        """Escribe una sola vez el terminador HTTP del stream SSE."""
        if getattr(self, "_chunked_cerrado", False):
            return
        self.wfile.write(b"0\r\n\r\n")
        self.wfile.flush()
        self._chunked_cerrado = True

    def _chat(self, crudo: bytes) -> None:
        # HTTP/1.1 reutiliza esta instancia del Handler en keep-alive; cada respuesta
        # SSE necesita su propio terminador chunked.
        self._chunked_cerrado = False
        crudo = preparar_imagenes(crudo)
        try:
            peticion = json.loads(crudo)
        except Exception:
            return self._json({"error": {"message": "cuerpo JSON inválido"}}, 400)

        ident = peticion.get("model") or ""
        # mcode puede mandar el id con prefijo del proveedor; se recorta solo si el id
        # completo no está en el catálogo (los de LM Studio llevan `/` de verdad).
        gestor.refrescar_catalogo()
        ident = ident_de_modelo(ident, gestor.catalogo)
        if motivo := cuerpo_peticion.motivo_medios(peticion):
            return self._json({"error": {"message": motivo}}, 400)
        sobran = cuerpo_peticion.quitar_ajenos(peticion)
        anotar_ajenos(ident, sobran)
        # El motor recibe el id del catálogo: con otro nombre, algunos buscarían ese modelo por su cuenta.
        otro_nombre = ident in gestor.catalogo and peticion.get("model") != ident
        if otro_nombre:
            peticion["model"] = ident
        if sobran or otro_nombre:
            crudo = cuerpo_peticion.volcar(peticion)
        if ident == "lfm3-1.7b":
            mensajes = peticion.get("messages")
            if isinstance(mensajes, list) and any(
                isinstance(mensaje, dict) and isinstance(mensaje.get("content"), list)
                and any(isinstance(parte, dict) and parte.get("type") in ("image_url", "input_image", "image")
                        for parte in mensaje["content"])
                for mensaje in mensajes
            ):
                ident = "lfm3-vl-2b"
        crudo = traducir_razonamiento(ident, peticion, crudo)
        crudo = neutralizar_marcas_imagen(crudo)
        self._ident = ident
        self._sesion = sesion_de(peticion)
        registrar_uso(ident, self.client_address)
        volcar_peticion(ident, crudo)
        streaming = peticion.get("stream") is True

        capacidad = gestor.capacidad_kv(ident) or (1 << 60)
        turno = Turno(gestor.kv, capacidad, tokens_estimados(crudo), modelo=ident,
                      exclusiva=ident in ("lfm3-1.7b", "lfm3-vl-2b"), en_marcha=lambda: gestor.en_marcha(ident))
        self._turno = turno
        try:
            self._servir_chat(crudo, peticion, ident, streaming, turno)
        finally:
            registrar_uso(ident, self.client_address)
            if turno:
                turno.soltar()

    def _anotar_espera(self, ident: str, turno: Turno) -> None:
        if turno.esperado >= 1:
            log(f"{ident}: una petición de ~{turno.estimados} tokens esperó {turno.esperado:.0f} s "
                f"a caber en la caché KV compartida ({turno.capacidad} tokens)")

    def _otro_ocupado(self, ident: str, turno: Turno) -> str:
        """El turno se da antes de encender: el otro modelo puede estar respondiendo o encendiéndose todavía."""
        if gestor.respondiendo().get(turno.ocupado or ""):
            log(f"{ident}: {turno.ocupado} sigue respondiendo en esta instancia y no caben los dos; no espero más")
            return motivo_ocupado(ident, turno.ocupado)
        log(f"{ident}: {turno.ocupado} sigue encendiéndose en esta instancia y no caben los dos; no espero más")
        return motivo_encendiendose(ident, turno.ocupado)

    def _esperar_turno(self, turno: Turno, abandonado: threading.Event) -> bool:
        """Espera su sitio mirando cada segundo que el cliente siga conectado.

        El latido SSE (cada 5 s) también lo delata, pero tarde: un cliente que se va
        justo antes de que le toque llegaría a ocupar el backend.
        """
        hecho = threading.Event()

        def vigilar() -> None:
            while not hecho.wait(1):
                try:
                    legible, _, _ = select.select([self.connection], [], [], 0)
                    if legible and not self.connection.recv(1, socket.MSG_PEEK):
                        return abandonado.set()
                except Exception:
                    return abandonado.set()

        threading.Thread(target=vigilar, daemon=True).start()
        try:
            return turno.esperar(abandonado)
        finally:
            hecho.set()

    def _servir_chat(self, crudo: bytes, peticion: dict, ident: str, streaming: bool,
                     turno: Turno | None) -> None:
        if not streaming:
            # Sin stream no hay dónde mandar keepalives: se bloquea y se responde
            # al final. Los timeouts reales son los de undici (300 s), cabe de sobra.
            if turno:
                if not self._esperar_turno(turno, threading.Event()):
                    if turno.ocupado:
                        self._json(self._sin_encender(ident, self._otro_ocupado(ident, turno)), 503)
                    return   # si no, el cliente se fue mientras esperaba
                self._anotar_espera(ident, turno)
            ok, motivo = gestor.asegurar_backend(ident, turno=turno)
            if not ok:
                return self._json(self._sin_encender(ident, motivo), 503)
            if self._es_mlx(ident):
                crudo = self._reapuntar_modelo(crudo, peticion)
            return self._relay(crudo, streaming=False)

        # Con stream: 200 y cabecera YA, para que el cliente no espere en seco.
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()

        resultado: dict = {}
        listo = threading.Event()
        abandonado = threading.Event()

        def arrancar():
            if turno:
                if not self._esperar_turno(turno, abandonado):
                    resultado["ok"], resultado["motivo"] = False, (
                        self._otro_ocupado(ident, turno) if turno.ocupado else "el cliente se fue mientras esperaba")
                    return listo.set()
                self._anotar_espera(ident, turno)
            resultado["ok"], resultado["motivo"] = gestor.asegurar_backend(ident, turno=turno)
            listo.set()

        with _cerrojo_activas:
            ESPERAS[id(turno)] = {"modelo": ident, "sesion": self._sesion, "inicio": time.time(), "turno": turno}
        hilo = threading.Thread(target=arrancar, daemon=True)
        hilo.start()

        # Mientras carga, se manda un comentario SSE cada 5 s. Los cuatro parsers
        # de mcode ignoran las líneas ':' (conforme a la spec), así que NUNCA se
        # cuela texto en la respuesta del asistente. Es cinturón y tirantes: los
        # timeouts reales son de 300 s, pero mantener la conexión viva no cuesta nada.
        try:
            while not listo.wait(timeout=5):
                aviso = ("esperando sitio en la caché KV (otra petición la ocupa)"
                         if turno and not turno.admitido else f"cargando {ident}")
                try:
                    self._chunk(f": {aviso}\n\n".encode())
                except Exception:
                    abandonado.set()   # deja la cola; el `finally` de _chat suelta el turno
                    return
        finally:
            with _cerrojo_activas:
                ESPERAS.pop(id(turno), None)

        if resultado.get("ok") and self._es_mlx(ident):
            crudo = self._reapuntar_modelo(crudo, peticion)

        if not resultado.get("ok"):
            return self._error_sse(self._sin_encender(ident, resultado.get("motivo") or "")["error"]["message"])

        self._relay(crudo, streaming=True, ya_cabecera=True)

    def _es_mlx(self, ident: str) -> bool:
        return (gestor.catalogo.get(ident) or {}).get("motor") == "mlx"

    def _reapuntar_modelo(self, crudo: bytes, peticion: dict) -> bytes:
        """Adapta a MLX el modelo y los roles que MCode envía en la petición.

        mlx_lm.server resuelve el modelo con `self._model_map.get(model_path,
        model_path)`, y su mapa SOLO tiene la clave `default_model`. Si le llega
        `"lfm2.5-8b-a1b-mlx"` la usa tal cual como si fuera un repo de HuggingFace y
        falla al cargarlo. Con `default_model` resuelve al que ya tiene cargado.

        MCode usa el rol OpenAI `developer`; mlx_lm.server no lo acepta y devuelve
        «Unexpected message role». En el adaptador local se normaliza a `system`,
        conservando el orden y el contenido de cada mensaje.

        Es la única excepción al relay de bytes: solo se normalizan estos campos.
        """
        reescribir = peticion.get("model") != "default_model"
        mensajes = peticion.get("messages")
        if isinstance(mensajes, list):
            for mensaje in mensajes:
                if isinstance(mensaje, dict) and mensaje.get("role") == "developer":
                    mensaje["role"] = "system"
                    reescribir = True

        if not reescribir:
            return crudo
        peticion["model"] = "default_model"
        return json.dumps(peticion).encode()

    def _recuperar_backend(self, motivo: str, ya_cabecera: bool) -> tuple[bool, str]:
        """El backend murió a mitad de petición: se vuelve a asegurar (lo relanza). Si no se puede, también por qué."""
        ident = getattr(self, "_ident", "")
        if not ident:
            return False, ""
        log(f"{ident}: el backend se cortó sin haber respondido nada ({motivo[:100]}); lo relanzo y reintento")
        resultado: dict = {}
        listo = threading.Event()

        turno = self._turno
        turno.deja_de_responder()   # ya no hay quien responda: mientras se vuelve a encender no está ocupado

        def relanzar():
            resultado["ok"], resultado["motivo"] = gestor.asegurar_backend(ident, turno=turno)
            listo.set()

        threading.Thread(target=relanzar, daemon=True).start()
        while not listo.wait(timeout=5):
            if ya_cabecera:
                try:
                    self._chunk(f": relanzando {ident}\n\n".encode())
                except Exception:
                    return False, ""
        if not resultado.get("ok"):
            log(f"{ident}: no pude relanzarlo ({resultado.get('motivo')})")
        return bool(resultado.get("ok")), resultado.get("motivo") or ""

    def _pasar_a_respaldo(self, ident: str, detalle: str, ya_cabecera: bool) -> bool:
        """mlx-serve rechazó por memoria: se cambia al respaldo del modelo.

        Su admisión planifica sobre la RAM libre de verdad y, con Brave o ChatGPT
        abiertos, rechaza prompts largos («requires ~3300MB GPU memory but only
        ~2493MB available», medido). El GGUF de respaldo (fork de PrismML, pesos
        por mmap SIN mlock) sí arranca en esa situación: macOS comprime las otras
        apps y el modelo va algo más lento, pero responde. Se hace aquí para que
        el harness no vea nunca el error; la próxima vez que el modelo se cargue
        desde cero se vuelve a intentar con mlx-serve.
        """
        spec = gestor.catalogo.get(ident) or {}
        if not spec.get("respaldo") or not (gestor.backend_etiqueta or "").startswith("mlx-serve"):
            return False
        log(f"{ident}: mlx-serve rechaza por memoria ({detalle[:120]}); paso al respaldo")
        resultado: dict = {}
        listo = threading.Event()

        turno = self._turno
        turno.deja_de_responder()

        def cambiar():
            resultado["ok"], resultado["motivo"] = gestor.asegurar_backend(ident, solo_respaldo=True, turno=turno)
            listo.set()

        threading.Thread(target=cambiar, daemon=True).start()
        while not listo.wait(timeout=5):
            if ya_cabecera:
                try:
                    self._chunk(f": cambiando {ident} a su respaldo\n\n".encode())
                except Exception:
                    return False
        if not resultado.get("ok"):
            log(f"{ident}: el respaldo tampoco pudo arrancar ({resultado.get('motivo')})")
        return bool(resultado.get("ok"))

    def _relay(self, crudo: bytes, streaming: bool, ya_cabecera: bool = False,
               reintento: bool = True) -> None:
        """Bombea la respuesta del backend tal cual, sin re-serializar nada."""
        # El cierre chunked (`0\r\n\r\n`) SOLO va si la respuesta salió enmarcada
        # como chunked. Si el camino de error contesta con `Content-Length`, ese
        # cierre sería basura extra tras el JSON y rompería la conexión keep-alive.
        enmarcado = ya_cabecera
        # Bytes de respuesta del backend ya entregados al cliente. Mientras sea 0, un
        # backend que muere (lo mata algo, se cae) se puede relanzar y reintentar sin
        # que el harness lo note: no ha visto ni un token.
        reenviado = 0
        delegado = False

        # Vigía del cliente, en paralelo al bombeo. Dos trabajos:
        #  · Si el cliente se va (omp cancela, reintenta, se cierra), se corta la
        #    conexión con el backend AL MOMENTO y llama-server cancela la tarea. Antes
        #    solo se notaba al escribir el primer token: un reintento cancelado siguió
        #    130 s de prefill ocupando el único slot mientras el mensaje nuevo del
        #    usuario esperaba en cola.
        #  · Latido SSE cada 10 s mientras el backend hace el prefill (aún no ha salido
        #    ni un byte suyo, así que nunca parte un evento): con prompts largos los
        #    harness no ven la conexión muerta.
        cerrojo = threading.Lock()
        fin = threading.Event()
        cliente_fuera = threading.Event()
        abortar = threading.Event()
        vivo: dict = {"conn": None}

        def cortar_backend() -> None:
            cliente_fuera.set()
            conexion = vivo.get("conn")
            if conexion is not None:
                try:
                    if conexion.sock is not None:
                        conexion.sock.shutdown(socket.SHUT_RDWR)   # desbloquea request/getresponse/read
                except OSError as error:
                    registrar_error_cierre("no se pudo interrumpir la conexión con el motor", error)
                try:
                    conexion.close()
                except OSError as error:
                    registrar_error_cierre("no se pudo cerrar la conexión con el motor", error)

        def conectar_backend() -> tuple[http.client.HTTPConnection, http.client.HTTPResponse]:
            puerto = puerto_de_modelo(getattr(self, "_ident", ""))
            conexion = http.client.HTTPConnection("127.0.0.1", puerto, timeout=600)
            conexion.connect()
            vivo["conn"] = conexion
            if cliente_fuera.is_set():
                cortar_backend()
                raise ConnectionAbortedError("el cliente cerró la conexión mientras arrancaba el motor")
            token_puente = claves_motor.leer_token(puerto)
            autorizacion = (f"Bearer {token_puente}" if token_puente else
                            self.headers.get("Authorization", "Bearer local"))
            conexion.request(
                "POST", self.path.partition("#")[0], body=crudo,
                headers={"Content-Type": "application/json",
                         "Authorization": autorizacion},
            )
            return conexion, conexion.getresponse()

        def vigilar_cliente() -> None:
            ultimo = time.time()
            while not fin.wait(1):
                # `/abortar` cancela la generación, pero el cliente sigue esperando
                # la respuesta: no confundas ese caso con un cierre del socket.
                if abortar.is_set():
                    continue
                try:
                    legible, _, _ = select.select([self.connection], [], [], 0)
                    if legible and not self.connection.recv(1, socket.MSG_PEEK):
                        if abortar.is_set():
                            continue
                        return cortar_backend()
                except Exception:
                    return cortar_backend()
                if streaming and enmarcado_ref["v"] and reenviado_ref["v"] == 0 and time.time() - ultimo >= 10:
                    try:
                        with cerrojo:
                            self._chunk(b": procesando el prompt\n\n")
                    except Exception:
                        return cortar_backend()
                    ultimo = time.time()

        enmarcado_ref = {"v": enmarcado}
        reenviado_ref = {"v": 0}
        threading.Thread(target=vigilar_cliente, daemon=True).start()
        t0, primer, cola = time.monotonic(), None, b""   # registro por petición (solo cifras)
        import uuid
        pid = uuid.uuid4().hex[:12]
        ident_act = getattr(self, "_ident", "")
        with _cerrojo_activas:
            iguales = [a for a in ACTIVAS.values() if a["modelo"] == ident_act]
            for a in iguales:
                a["simultaneas"] = max(a["simultaneas"], len(iguales) + 1)
            ACTIVAS[pid] = {"id": pid, "modelo": ident_act, "motor": (gestor.catalogo.get(ident_act) or {}).get("motor"),
                            "instancia": INSTANCIA, "sesion": getattr(self, "_sesion", None), "stream": streaming,
                            "inicio": time.time(), "fase": "prefill",
                            "bytes_peticion": len(crudo), "trozos": 0, "ttft_s": None, "abortar": abortar,
                            "simultaneas": len(iguales) + 1}
        try:
            conexion, r = conectar_backend()
            if r.status >= 400:
                detalle = r.read().decode("utf-8", "replace")[:400]
                ident = getattr(self, "_ident", "")
                if registro_uso.agotada(detalle):
                    anotar_corte(ident, registro_uso.SIN_MEMORIA)
                if (reintento and r.status == 404 and MODELO_PERDIDO.search(detalle)
                        and recuperar_compartido(ident, detalle)):
                    delegado = True
                    fin.set()
                    return self._relay(crudo, streaming, ya_cabecera or enmarcado, reintento=False)
                if (reintento and RECHAZO_MEMORIA.search(detalle)
                        and self._pasar_a_respaldo(ident, detalle, ya_cabecera)):
                    delegado = True
                    fin.set()
                    return self._relay(crudo, streaming, ya_cabecera or enmarcado, reintento=False)
                if ya_cabecera:
                    self._error_sse(f"el motor devolvió {r.status}: {detalle}")
                else:
                    enmarcado = False
                    self._json({"error": {"message": f"backend {r.status}: {detalle}"}}, r.status)
                return
            if not ya_cabecera:
                self.send_response(r.status)
                for k, v in r.headers.items():
                    if k.lower() in ("transfer-encoding", "content-length", "connection"):
                        continue
                    self.send_header(k, v)
                self.send_header("Transfer-Encoding", "chunked")
                self.end_headers()
                enmarcado = True
                enmarcado_ref["v"] = True
            while True:
                # read1: lo que haya disponible, sin esperar a juntar 8 KB. Con
                # read(8192) los tokens salían en ráfagas de ~40.
                trozo = r.read1(8192)
                if not trozo:
                    break
                try:
                    with cerrojo:
                        self._chunk(trozo)
                except Exception:
                    cliente_fuera.set()
                    return   # el cliente se fue: no hay a quién responder
                reenviado += len(trozo)
                reenviado_ref["v"] = reenviado
                if primer is None and _RE_TEXTO.search(trozo):
                    primer = time.monotonic()
                    act = ACTIVAS.get(pid)
                    if act:
                        act["fase"], act["ttft_s"] = "generando", round(primer - t0, 3)
                cola = (cola + trozo)[-16384:]
                if pid in ACTIVAS:
                    ACTIVAS[pid]["trozos"] += 1
                if abortar.is_set():
                    log(f"{ident_act}: petición {pid} cancelada desde la app")
                    if ya_cabecera or enmarcado:
                        with cerrojo:
                            self._error_sse("petición cancelada desde el gestor")
                    break
            registrar_peticion(getattr(self, "_ident", ""), streaming, t0, primer, cola, pid)
            try:   # `capacidad` nunca puede cortar una respuesta
                _c = gestor.catalogo.get(ident_act) or {}
                if puerto_dedicado(_c):
                    _anotar_huella_puerto(ident_act, puerto_de_modelo(ident_act), _c.get("contexto"),
                                       _c.get("motor_elegido") or _c.get("motor"))
                elif gestor.backend_modelo == ident_act:
                    if not gestor.backend_externo:
                        _anotar_huella(ident_act, gestor.backend_pid, _c.get("contexto"),
                                    _c.get("motor_elegido") or _c.get("motor"))
                    else:
                        _anotar_huella_puerto(ident_act, gestor.puerto_activo, _c.get("contexto"),
                                           _c.get("motor_elegido") or _c.get("motor"))
            except Exception as e:
                log(f"memoria: no pude anotar la memoria de {ident_act} ({type(e).__name__})")
        except Exception as e:
            if cliente_fuera.is_set():
                log(f"{getattr(self, '_ident', '')}: el cliente se fue; tarea cancelada en el backend")
                return
            # El backend se cortó ANTES de entregar nada (el vigilante de huérfanos lo
            # mató a mitad de un prefill y omp mostró «IncompleteRead»): se relanza y
            # se repite la petición una vez, sin que el harness lo vea.
            sin_encender = None
            if reintento and reenviado == 0:
                relanzado, motivo = self._recuperar_backend(str(e), ya_cabecera or enmarcado)
                if relanzado:
                    delegado = True
                    fin.set()   # el vigía de esta llamada se retira: el reintento trae el suyo
                    return self._relay(crudo, streaming, ya_cabecera or enmarcado, reintento=False)
                sin_encender = self._sin_encender(ident_act, motivo) if motivo else None
            if ya_cabecera or enmarcado:
                self._error_sse(sin_encender["error"]["message"] if sin_encender
                                else f"error al hablar con el motor: {e}")
            else:
                enmarcado = False
                self._json(sin_encender or {"error": {"message": str(e)}}, 503 if sin_encender else 502)
        finally:
            fin.set()
            with _cerrojo_activas:
                ACTIVAS.pop(pid, None)
            conexion = vivo.get("conn")
            if conexion is not None:
                try:
                    conexion.close()
                except OSError as error:
                    registrar_error_cierre("no se pudo cerrar la conexión con el motor", error)
            # Si la respuesta la terminó un reintento, el cierre chunked ya lo escribió él.
            if enmarcado and not delegado and not cliente_fuera.is_set():
                try:
                    self._cerrar_chunked()
                except Exception:
                    pass
