"""Servicio de voz en tiempo real del gestor: el servidor de mlx-audio (WebSocket `/v1/realtime`, compatible con OpenAI
Realtime, y `/v1/audio/transcriptions`) envuelto por el gestor. Corre con el Python del entorno de mlx-audio (`python -I`) y
no importa nada del gestor.

El servidor de mlx-audio no tiene autenticación. Aquí:
- solo escucha en 127.0.0.1;
- una guardia ASGI exige un Host de loopback (contra DNS rebinding) y la cabecera `X-Gestor-Token` con el token de esta
  sesión, también en el WebSocket (se cierra con 1008 antes de aceptarlo);
- solo carga los modelos de la lista cerrada que le da el gestor (alias → instantánea en la biblioteca), nunca un nombre
  libre del cliente, y sin red (HF_HUB_OFFLINE=1);
- se apaga solo tras `reposo_s` segundos sin peticiones ni conexiones abiertas.

Configuración por stdin (JSON): {"puerto", "token", "modelos": {alias: ruta}, "tiempo_real": alias|null, "reposo_s",
"tipos": {alias: model_type}?, "descarga_s"?, "cerrojo": ruta del cerrojo de turno, "cerrojo_fd": fd heredado con pass_fds}.

Cerrojo de turno: el gestor cubre el arranque tomando el cerrojo antes de lanzarlo y pasa el fd con pass_fds; el hijo cierra
ese fd al empezar a servir y toma el propio cerrojo —con el camino de `cerrojo`— durante cada carga de modelo, no durante
toda la vida del servicio (una generación con mlx-audio puede arrancar mientras el servicio esté vivo). La reserva de carga
sigue cubriendo el arranque.

Los alias con `tipos` (Kokoro, que no declara `model_type` y cuya carpeta es la revisión) se cargan como en
`voz_ejecutor.py`, con `tts.utils.load_model(ruta, model_type=...)`. Todo se carga al primer uso, nunca al arrancar, y un
modelo sin peticiones durante `descarga_s` sale de memoria aunque el servicio siga vivo.

El dictado en vivo pide a mlx-audio una sesión incremental (`create_streaming_session`). Los modelos que solo
transcriben audios enteros, como Qwen3-ASR, la reciben de `SesionPorRelectura`.
"""
import contextlib
import difflib
import hmac
import json
import math
import os
import re
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from gestor_modelos import util

HOSTS_LOOPBACK = {"127.0.0.1", "localhost", "[::1]", "::1"}
# Revisión de seguridad: solo las rutas que usa el gestor. POST /v1/audio/separations carga un modelo con
# `SAMAudio.from_pretrained(<nombre del cliente>)` sin pasar por `model_provider` (se salta la lista cerrada y la
# puerta de memoria), y POST /v1/models carga modelos: las dos quedan fuera.
RUTAS = {("websocket", "/v1/realtime"), ("websocket", "/v1/audio/transcriptions/realtime"),
         ("http", "GET", "/"), ("http", "GET", "/v1/models"), ("http", "POST", "/v1/audio/speech"),
         ("http", "POST", "/v1/audio/transcriptions"), ("http", "GET", "/v1/audio/voices")}



CERROJO_CARGA_ESPERA_S = 3.0   # espera total acotada (mismo plazo que la gestión de turno del gestor)


class _CerrojoCarga:
    """Cerrojo de turno de carga del modelo en el ejecutor: toma el flock del fichero del motor al cargar el modelo
    y lo suelta al terminar la carga. No lo mantiene el servicio durante toda su vida: eso dejaría una generación
    aplazada hasta 600 s. El gestor sigue cubriendo el arranque del servicio y pasa el fd heredado por pass_fds;
    el hijo lo cierra al empezar a servir y toma el propio cerrojo por carga."""

    def __init__(self, ruta: str | None, espera_s: float | None = None):
        self.ruta = str(ruta or "") or None
        self.espera_s = espera_s
        self._cerrojo = None

    def _espera_s(self) -> float:
        # El plazo se lee en tiempo de llamada: así la espera es parcheable en pruebas.
        return float(self.espera_s) if self.espera_s is not None else float(CERROJO_CARGA_ESPERA_S)

    def __enter__(self):
        if not self.ruta:
            return None
        limite = time.monotonic() + self._espera_s()
        while True:
            cerrojo = util.cerrojo(self.ruta, no_bloqueante=True, plazo_s=0.05)
            cerrojo.__enter__()
            if cerrojo.adquirido:
                self._cerrojo = cerrojo
                return cerrojo.descriptor
            cerrojo.__exit__(None, None, None)
            if time.monotonic() >= limite:
                raise ValueError("el cerrojo de carga sigue tomado tras la espera")
            time.sleep(0.05)

    def __exit__(self, *exc):
        cerrojo = self._cerrojo
        self._cerrojo = None
        if cerrojo is not None:
            cerrojo.__exit__(*exc)


def ruta_permitida(scope) -> bool:
    ruta = str(scope.get("path") or "")
    if scope["type"] == "websocket":
        return ("websocket", ruta) in RUTAS
    return ("http", str(scope.get("method") or "").upper(), ruta) in RUTAS


class Guardia:
    """Middleware ASGI: Host de loopback y token, o 403 (HTTP) / cierre 1008 (WebSocket). Lleva la cuenta de la
    actividad para el apagado por reposo."""

    def __init__(self, app, token: str):
        self.app, self.token = app, token
        self.ultima = time.monotonic()
        self.abiertas = 0
        self.cerrojo = threading.Lock()

    def _permitido(self, scope) -> bool:
        cab = {k.decode("latin-1").lower(): v.decode("latin-1") for k, v in scope.get("headers") or []}
        host = cab.get("host", "")
        nombre = host.rsplit(":", 1)[0] if not host.startswith("[") else host.split("]")[0] + "]"
        return nombre in HOSTS_LOOPBACK and hmac.compare_digest(cab.get("x-gestor-token", ""), self.token)

    async def __call__(self, scope, receive, send):
        if scope["type"] not in ("http", "websocket"):
            return await self.app(scope, receive, send)
        if not self._permitido(scope) or not ruta_permitida(scope):
            if scope["type"] == "websocket":
                return await send({"type": "websocket.close", "code": 1008})
            await send({"type": "http.response.start", "status": 403,
                        "headers": [(b"content-type", b"application/json")]})
            return await send({"type": "http.response.body", "body": b'{"error":"prohibido"}'})
        with self.cerrojo:
            self.ultima = time.monotonic()
            self.abiertas += 1
        try:
            return await self.app(scope, receive, send)
        finally:
            with self.cerrojo:
                self.abiertas -= 1
                self.ultima = time.monotonic()

    def ociosa_desde(self) -> float | None:
        with self.cerrojo:
            return None if self.abiertas else time.monotonic() - self.ultima


# ── Dictado en vivo con modelos que transcriben audios enteros ────────────────────────────────────────────────
MUESTREO_DICTADO = 16000
RELECTURA_MIN_S = 0.8        # audio nuevo entre dos lecturas
RELECTURA_COSTE = 4          # la GPU se dedica al dictado, como mucho, una quinta parte del tiempo
TRAMO_S = 25                 # a partir de aquí el tramo se cierra en su pausa más clara
PAUSA_BUSCADA_S = 5
TOKENS_BASE, TOKENS_POR_S = 64, 15
SILENCIO_RMS = 0.004         # por debajo no hay voz: leerlo solo produciría frases inventadas
_CJK = r"\u3040-\u30ff\u3400-\u9fff\uf900-\ufaff\uff00-\uffef\u3000-\u303f"
_UNIDAD = re.compile(rf"[{_CJK}]|[^\s{_CJK}]+")   # una palabra o un carácter chino o japonés


def _unidades(texto: str) -> list[re.Match]:
    return list(_UNIDAD.finditer(texto))


def prefijo_estable(anterior: str, actual: str) -> str:
    """El comienzo en que coinciden dos lecturas seguidas, sin la última unidad: puede estar a medio decir."""
    previas, nuevas = _unidades(anterior), _unidades(actual)
    iguales = 0
    for a, b in zip(previas, nuevas):
        if a.group() != b.group():
            break
        iguales += 1
    iguales = min(iguales, len(nuevas) - 1)
    return actual[:nuevas[iguales - 1].end()] if iguales > 0 else ""


def resto_por_emitir(emitido: str, final: str) -> str:
    """Lo que falta de `final` tras lo ya emitido. Si la lectura final corrige algo emitido, se sigue desde la palabra
    que le corresponde: lo enviado no se puede retirar."""
    if final.startswith(emitido):
        return final[len(emitido):]
    enviadas, finales = _unidades(emitido), _unidades(final)
    bloques = difflib.SequenceMatcher(None, [u.group().lower() for u in enviadas],
                                      [u.group().lower() for u in finales], autojunk=False).get_matching_blocks()
    ultimo = next((b for b in reversed(bloques) if b.size), None)
    desde = len(enviadas) if ultimo is None else ultimo.b + len(enviadas) - ultimo.a
    return final[finales[desde - 1].end():] if 0 < desde < len(finales) else ""


def _unir(trozos: list):
    import numpy as np
    return np.concatenate(trozos)


class SesionPorRelectura:
    """El protocolo de sesión de mlx-audio (`feed`, `close`, `step`, `done`) sobre un modelo que transcribe audios
    enteros: relee el tramo abierto cada poco y emite solo lo que dos lecturas seguidas confirman."""

    input_sample_rate = MUESTREO_DICTADO

    def __init__(self, transcribir, reloj=time.monotonic, unir=None):
        self._transcribir, self._reloj, self._unir = transcribir, reloj, unir or _unir
        self._trozos: list = []        # el tramo abierto
        self._energias: list[float] = []   # RMS de cada trozo
        self._muestras = self._leidas = 0
        self._proxima = 0.0
        self._anterior = self._emitido = ""
        self._hay_texto = self._cerrada = self.done = False

    def feed(self, samples) -> None:
        if len(samples):
            self._trozos.append(samples)
            self._energias.append(math.sqrt(sum(x * x for x in samples.tolist()) / len(samples)))
            self._muestras += len(samples)

    def close(self) -> None:
        self._cerrada = True

    def step(self, *, max_decode_tokens: int = 4) -> list[str]:
        if self.done:
            return []
        if self._cerrada:
            self.done = True
            return self._cerrar_tramo(len(self._trozos))
        if self._muestras >= TRAMO_S * MUESTREO_DICTADO:
            return self._cerrar_tramo(self._pausa())
        if self._muestras - self._leidas < RELECTURA_MIN_S * MUESTREO_DICTADO or self._reloj() < self._proxima:
            return []
        inicio = self._reloj()
        texto = self._leer(len(self._trozos))
        fin = self._reloj()
        self._leidas, self._proxima = self._muestras, fin + RELECTURA_COSTE * (fin - inicio)
        estable, self._anterior = prefijo_estable(self._anterior, texto), texto
        return self._emitir(estable[len(self._emitido):]) if estable.startswith(self._emitido) else []

    def _pausa(self) -> int:
        """Cuántos trozos cierra el tramo: hasta el más silencioso de los últimos segundos, incluido."""
        primero, muestras = len(self._trozos), 0
        while primero > 1 and muestras < PAUSA_BUSCADA_S * MUESTREO_DICTADO:
            primero -= 1
            muestras += len(self._trozos[primero])
        return min(range(primero, len(self._trozos)), key=self._energias.__getitem__) + 1

    def _leer(self, trozos: int) -> str:
        if max(self._energias[:trozos], default=0.0) < SILENCIO_RMS:
            return ""
        return str(self._transcribir(self._unir(self._trozos[:trozos])) or "").strip()

    def _cerrar_tramo(self, trozos: int) -> list[str]:
        deltas = self._emitir(resto_por_emitir(self._emitido, self._leer(trozos)))
        self._trozos, self._energias = self._trozos[trozos:], self._energias[trozos:]
        self._muestras, self._leidas = sum(map(len, self._trozos)), 0
        self._anterior = self._emitido = ""
        return deltas

    def _emitir(self, delta: str) -> list[str]:
        if not delta:
            return []
        if self._hay_texto and not self._emitido and not re.match(rf"[\s{_CJK}]", delta):
            visible = " " + delta   # separa este tramo del anterior
        else:
            visible = delta
        self._emitido += delta
        self._hay_texto = True
        return [visible]


def con_sesion(modelo):
    """El modelo de dictado con sesión en vivo: la suya, si la trae, o `SesionPorRelectura` sobre su `generate`."""
    if not hasattr(modelo, "create_streaming_session") and callable(getattr(modelo, "generate", None)):
        def transcribir(audio):
            # Un límite acorde con lo que se puede decir en ese tiempo: sin él, un modelo que se repite bloquea la sesión.
            tope = TOKENS_BASE + TOKENS_POR_S * len(audio) // MUESTREO_DICTADO
            return getattr(modelo.generate(audio, verbose=False, max_tokens=tope), "text", "")

        def crear(temperature: float = 0.0):
            return SesionPorRelectura(transcribir)
        modelo.create_streaming_session = crear
    return modelo


def _cargar_tts(ruta: str, tipo: str):
    from mlx_audio.tts.utils import load_model
    return load_model(ruta, model_type=tipo)


def limitar_modelos(provider, permitidos: dict, tipos: dict | None = None, cargar_tts=_cargar_tts,
                    al_usar=None, cerrojo_ruta=None):
    """Solo los alias de la lista cerrada; cada uno, a su instantánea local. Los alias con tipo se cargan una vez y se
    guardan en `provider.models` con el nombre del alias (así la descarga por inactividad los encuentra). Cuando
    `cerrojo_ruta` está presente, la carga real del modelo toma el cerrojo de turno del motor (el mismo fichero que
    toma una generación) durante la carga y lo suelta al terminar: no se mantiene durante toda la vida del servicio."""
    original = provider.load_model
    tipos = dict(tipos or {})
    cerrojo = _CerrojoCarga(cerrojo_ruta)

    def cargar(nombre):
        nombre = str(nombre or "")
        ruta = permitidos.get(nombre)
        if not ruta:
            raise ValueError("modelo no permitido en el servicio del gestor")
        if al_usar:
            al_usar(nombre)
        # Caliente se sirve sin huella de cerrojo — el alias con tipo se cachea por alias y el alias sin
        # tipo por ruta (el proveedor real cachea por ruta, no por alias).
        if nombre in tipos and nombre in provider.models:
            return provider.models[nombre]
        if nombre not in tipos:
            cache = getattr(provider, "models", None)   # el proveedor real la tiene; un doble mínimo puede no tenerla
            if cache is not None and ruta in cache:
                return cache[ruta]
        with cerrojo:
            if nombre in tipos:
                modelos = provider.models
                if nombre not in modelos:
                    modelos[nombre] = cargar_tts(ruta, tipos[nombre])
                return modelos[nombre]
            return con_sesion(original(ruta))
    provider.load_model = cargar


class DescargaPorInactividad:
    """Saca de memoria los modelos de alias con tipo que llevan `descarga_s` sin usarse y sin peticiones abiertas."""

    def __init__(self, provider, descarga_s: float, reloj=time.monotonic, liberar=None):
        self.provider, self.descarga_s, self.reloj = provider, float(descarga_s), reloj
        self.liberar = liberar or _liberar_mlx
        self.ultimo: dict[str, float] = {}
        self.cerrojo = threading.Lock()

    def usado(self, alias: str) -> None:
        with self.cerrojo:
            self.ultimo[alias] = self.reloj()

    def revisar(self, abiertas: int) -> list[str]:
        if abiertas:
            return []
        ahora, fuera = self.reloj(), []
        with self.cerrojo:
            for alias, cuando in list(self.ultimo.items()):
                if ahora - cuando >= self.descarga_s and alias in self.provider.models:
                    self.provider.models.pop(alias, None)
                    del self.ultimo[alias]
                    fuera.append(alias)
        if fuera:
            self.liberar()
        return fuera


def _liberar_mlx() -> None:
    import gc
    gc.collect()
    try:
        import mlx.core as mx
        mx.clear_cache()
    except Exception:   # sin mlx (pruebas) no hay caché que vaciar
        pass


def main() -> int:
    conf = json.loads(sys.stdin.read())
    if conf.get("tiempo_real"):
        os.environ["MLX_AUDIO_REALTIME_MODEL"] = conf["tiempo_real"]
    import uvicorn
    import mlx_audio.server as srv
    tipos = conf.get("tipos") or {}
    descarga = DescargaPorInactividad(srv.model_provider, float(conf.get("descarga_s") or 120))
    limitar_modelos(srv.model_provider, conf["modelos"], tipos=tipos,
                    al_usar=lambda alias: descarga.usado(alias) if alias in tipos else None,
                    cerrojo_ruta=conf.get("cerrojo"))
    guardia = Guardia(srv.app, conf["token"])
    reposo = float(conf.get("reposo_s") or 600)

    def vigilar():
        while True:
            time.sleep(5)
            with guardia.cerrojo:
                abiertas = guardia.abiertas
            fuera = descarga.revisar(abiertas)
            if fuera:
                print(f"sin uso: libero {', '.join(fuera)}", file=sys.stderr, flush=True)
            ociosa = guardia.ociosa_desde()
            if ociosa is not None and ociosa >= reposo:
                print(f"sin uso en {int(reposo)} s: me apago", file=sys.stderr, flush=True)
                os._exit(0)
    threading.Thread(target=vigilar, daemon=True).start()
    # El cerrojo de arranque (el mismo de una generación con mlx-audio) se pasa al hijo con pass_fds para cubrir el
    # arranque del servicio; al empezar a servir, ese fd se cierra y el cerrojo del modelo pasa a ser por carga del
    # propio ejecutor. Tras esto, una generación puede arrancar aunque el servicio siga vivo.
    fd_heredado = conf.get("cerrojo_fd")
    if fd_heredado is not None:
        try:
            os.close(int(fd_heredado))
        except OSError:
            pass
    uvicorn.run(guardia, host="127.0.0.1", port=int(conf["puerto"]), log_level="warning", access_log=False)
    return 0


if __name__ == "__main__":
    sys.exit(main())
