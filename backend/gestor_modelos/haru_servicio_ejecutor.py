"""Servicio de conversación full-duplex del gestor, por un WebSocket en 127.0.0.1: Haru-4B con el paquete oficial haru_mlx o Fish
Realtime1-Mini con mlx-audio (`fish_sesion`). Corre con el Python del entorno de su motor (`python -I`) y del gestor solo usa
`util`.

Seguridad, como el servicio de voz:
- solo 127.0.0.1; el saludo del WebSocket exige un Host de loopback y la cabecera `X-Gestor-Token` (403 si no);
- el modelo y la voz de referencia los fija el gestor al arrancar (rutas en la biblioteca ya validadas); el cliente no
  puede pedir otro modelo ni otra ruta;
- una sola sesión a la vez; se apaga tras `reposo_s` sin conexiones;
- sin red (HF_HUB_OFFLINE=1): el checkpoint se carga de su carpeta local;
- exclusiones (Haru habla con la voz de una persona real): el texto que va diciendo Haru se comprueba con los
  patrones fijos que manda el gestor (por palabras completas y, en chino, japonés y coreano, por subcadena). El audio
  sale con RETRASO_TRAMAS tramas de retraso: una trama solo se envía cuando ya se comprobó el texto de las siguientes,
  porque una palabra puede ocupar varios tokens (uno por trama). Si coincide, las tramas retenidas no se envían, se
  manda `{"tipo": "error", "codigo": "contenido"}` y se cierra la conversación. Lo que dice el usuario no se filtra.

Protocolo (`ws://127.0.0.1:<p>/v1/duplex`):
- el cliente manda binario: audio del micrófono, mono float32 little-endian a 24 kHz, en bloques de cualquier tamaño;
- el servidor manda binario: el audio de Haru, tramas de 3200 muestras float32 (133 ms); y texto JSON
  `{"tipo": "texto", "texto": "..."}` con lo que dice, `{"tipo": "listo"}` al empezar y `{"tipo": "fin"}` al acabar;
- el cliente puede mandar texto JSON `{"tipo": "fin"}` para cerrar.
- Sherry manda además `{"tipo": "oido", "texto", "turno"}` con lo que ha dicho la persona (el mismo `turno` dos veces: el
  segundo texto sustituye al primero), `{"tipo": "corta", "texto"}` cuando la interrumpen, con lo que llegó a oírse, y
  `{"tipo": "acaba", "turno", "parte", "entera"}` al terminar de decir cada parte, y `entera` solo si se dijo toda. Si
  contesta el Asistente, el cliente le manda qué decir: `{"tipo": "di", "texto", "turno", "parte"}` según se escribe,
  `{"tipo": "dicho", "turno", "parte"}` al acabar esa parte y `{"tipo": "calla", "turno"}` para que pare. `parte` es un número
  que elige el cliente, distinto para cada cosa que manda decir en un turno. Un `dicho` con `"pregunta": true` dice que esa
  parte pide permiso para algo: lo siguiente que se oiga se transcribe sin la conversación delante y llega con
  `"sin_contexto": true` en `oido`. Solo eso puede aprobar una acción.

Configuración por stdin (JSON): {"conversador", "puerto", "token", "modelo", "referencia", "sistema", "reposo_s",
"codigo" (Haru) o "atd", "voz", "bits" y "texto_referencia" (Fish),
o los campos de `sherry_sesion.abrir` (Sherry),
"exclusiones": {"palabras": [patrones], "subcadenas": [patrones]}, "cerrojo": ruta del cerrojo de turno,
"cerrojo_fd": fd heredado con pass_fds}.

Cerrojo de turno: el gestor cubre el arranque tomando el cerrojo antes de lanzarlo y pasa el fd con pass_fds; el hijo cierra
ese fd al empezar a servir y toma el propio cerrojo —con el camino de `cerrojo`— durante cada conversación, no durante toda la
vida del servicio. La reserva de carga sigue cubriendo el arranque.
"""
import asyncio
import collections
import contextlib
import hmac
import json
import os
import re
import sys
import threading
import time
import unicodedata

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from gestor_modelos import util

HOSTS_LOOPBACK = {"127.0.0.1", "localhost", "[::1]", "::1"}
VENTANA = 400   # caracteres del texto reciente de Haru que se comprueban (una palabra puede llegar en varias tramas)
RETRASO_TRAMAS = 2   # ~267 ms: el audio de una trama sale cuando ya se comprobó el texto de las dos siguientes


CADA_ADELANTO_S = 0.015   # cada cuánto se mira si hay algo que no puede esperar a la próxima trama del micrófono
CERROJO_ESPERA_S = 3.0   # espera total acotada (mismo plazo que la gestión de turno del gestor)


async def _tomar_cerrojo_turno(ruta: str | None, espera_s: float | None = None):
    """Toma el cerrojo de turno del motor (un solo modelo residente: no se toma por carga; la carga ocurre al
    arrancar, pero sí durante la conversación, que usa la memoria del modelo). Devuelve el cerrojo adquirido, o
    None si no llegó a tiempo. El plazo se lee en tiempo de llamada, no en la definición: así la espera es
    parcheable en pruebas."""
    ruta = str(ruta or "")
    if not ruta:
        return None
    plazo = float(espera_s) if espera_s is not None else float(CERROJO_ESPERA_S)
    limite = time.monotonic() + plazo
    while True:
        cerrojo = util.cerrojo(ruta, no_bloqueante=True, plazo_s=0.05)
        cerrojo.__enter__()
        if cerrojo.adquirido:
            return cerrojo
        cerrojo.__exit__(None, None, None)
        if time.monotonic() >= limite:
            return None
        await asyncio.sleep(0.05)


def _soltar_cerrojo_turno(cerrojo) -> None:
    if cerrojo is not None:
        cerrojo.__exit__(None, None, None)


def excluido(texto: str, palabras: list, subcadenas: list = (), final: bool = False) -> bool:
    """¿El texto reciente de Haru dice algo excluido? Se normaliza como `generar._normal` (NFKC y casefold).
    - `palabras`: salvo al final, sin la última palabra si aún no está completa (no cortar por «sex» lo que será
      «sexto»);
    - `subcadenas` (chino, japonés y coreano, sin espacios entre palabras): sobre todo el texto."""
    t = unicodedata.normalize("NFKC", texto).casefold()
    completo = t if final else re.sub(r"\w+$", "", t)
    return any(p.search(completo) for p in palabras) or any(p.search(t) for p in subcadenas)


def permitido(cabeceras: dict, token: str) -> bool:
    """Host de loopback y el token de la sesión (comparación de tiempo constante)."""
    host = str(cabeceras.get("host") or "")
    nombre = host.split("]")[0] + "]" if host.startswith("[") else host.rsplit(":", 1)[0]
    return nombre in HOSTS_LOOPBACK and hmac.compare_digest(str(cabeceras.get("x-gestor-token") or ""), token)


async def _adelantar(sesion, ws, emitir, uno_a_uno, connection_closed) -> None:
    """Manda sin esperar al micrófono lo que la sesión no quiere retener (`adelanta`). Acaba con la conversación."""
    with contextlib.suppress(connection_closed):
        while True:
            await asyncio.sleep(CADA_ADELANTO_S)
            async with uno_a_uno:
                if (trama := sesion.adelanta()) is not None and not await emitir(trama):
                    return await ws.close()


async def _conversar(ws, *, cerrojo_ruta, estado, cerrojo_unico, sesion_factory, palabras, subcadenas,
                     audio_a_bytes, bytes_a_trama_audio, connection_closed):
    """Una conversación completa: una sola a la vez (cerrojo único), toma el cerrojo de turno de su motor
    durante la conversación y lo libera en finally (incluida la excepción); proyecta listo/fin y corta por
    contenido excluido o por cierre del cliente. La sesión se inyecta: las pruebas la sustituyen por un doblo.
    """
    if cerrojo_unico.locked():
        await ws.send(json.dumps({"tipo": "error", "mensaje": "ya hay una conversación abierta"}))
        return await ws.close()
    async with cerrojo_unico:
        cerrojo_turno = await _tomar_cerrojo_turno(cerrojo_ruta)
        if cerrojo_turno is None and cerrojo_ruta:
            await ws.send(json.dumps({"tipo": "error", "codigo": "ocupado",
                                      "mensaje": "el motor está en uso; espere a que termine y reintente"}))
            return await ws.close()
        estado["abiertas"] += 1
        sesion = adelantos = None
        uno_a_uno = asyncio.Lock()                          # lo que sale va en orden, venga de una trama o de un adelanto
        try:
            sesion = sesion_factory()
            dicho = {"texto": ""}
            pendientes = collections.deque()
            # Quien sintetiza a partir del texto lo entrega siempre antes que su audio: no hay que retener nada.
            retraso = 0 if getattr(sesion, "texto_por_delante", False) else RETRASO_TRAMAS

            async def emitir(trama, final: bool = False) -> bool:
                """Retiene la trama, comprueba el texto y envía lo que ya está comprobado (todo, al final).
                False si se cortó: entonces no sale nada de lo retenido."""
                if trama is not None:
                    if (corta := getattr(trama, "corta", None)) is not None:
                        pendientes.clear()                 # lo retenido es de la respuesta que se acaba de cortar
                        await ws.send(json.dumps({"tipo": "corta", "texto": corta}, ensure_ascii=False))
                    if oido := getattr(trama, "oido", ""):
                        await ws.send(json.dumps({"tipo": "oido", "texto": oido, "turno": sesion.numero,
                                                  "sin_contexto": getattr(trama, "sin_contexto", False)}, ensure_ascii=False))
                    dicho["texto"] += trama.text or ""
                    pendientes.append((audio_a_bytes(trama.audio), trama.text))
                    final = final or bool(getattr(trama, "done", False))
                if excluido(dicho["texto"], palabras, subcadenas, final=final):
                    pendientes.clear()
                    print("conversación cortada por contenido excluido", file=sys.stderr, flush=True)
                    await ws.send(json.dumps({"tipo": "error", "codigo": "contenido",
                                              "mensaje": "iba a decir algo excluido; se corta"}))
                    return False
                dicho["texto"] = dicho["texto"][-VENTANA:]
                while len(pendientes) > (0 if final else retraso):
                    audio, texto = pendientes.popleft()
                    if audio:
                        await ws.send(audio)
                    if texto:
                        await ws.send(json.dumps({"tipo": "texto", "texto": texto}, ensure_ascii=False))
                if (entera := getattr(trama, "acaba", None)) is not None:
                    await ws.send(json.dumps({"tipo": "acaba", "turno": sesion.numero, "parte": trama.parte, "entera": bool(entera)}))
                return True

            trama = sesion.start()
            await ws.send(json.dumps({"tipo": "listo", "muestreo_hz": 24000, "muestras_por_trama": sesion.frame_samples}))
            if not await emitir(trama):
                return await ws.close()
            if hasattr(sesion, "adelanta"):
                adelantos = asyncio.create_task(_adelantar(sesion, ws, emitir, uno_a_uno, connection_closed))
            async for mensaje in ws:
                estado["ultima"] = time.monotonic()
                if isinstance(mensaje, str):
                    try:
                        orden = json.loads(mensaje)
                    except ValueError:
                        orden = None
                    if isinstance(orden, dict) and orden.get("tipo") == "fin":
                        break
                    if isinstance(orden, dict) and hasattr(sesion, "recibe"):
                        sesion.recibe(orden)
                    continue
                async with uno_a_uno:
                    util = len(mensaje) // 4 * 4        # float32: se descarta un resto que no forme muestra
                    if util:
                        sesion.feed(bytes_a_trama_audio(mensaje[:util]))
                    while sesion.frames_ready:
                        trama = sesion.step()
                        if not await emitir(trama):
                            return await ws.close()
                        if getattr(trama, "done", False):
                            break
            if adelantos:
                adelantos.cancel()
            try:
                if not await emitir(None, final=True):
                    return await ws.close()
                await ws.send(json.dumps({"tipo": "fin"}))
            except connection_closed:
                pass   # el cliente ya se fue: lo retenido no se envía
        finally:
            if adelantos:
                adelantos.cancel()
            if hasattr(sesion, "close"):
                sesion.close()
            estado["abiertas"] -= 1
            estado["ultima"] = time.monotonic()
            _soltar_cerrojo_turno(cerrojo_turno)


@contextlib.contextmanager
def _abrir_haru(conf: dict):
    """Carga Haru y su voz y da la fábrica de sesiones."""
    sys.path.insert(0, os.path.join(conf["codigo"], "haru_mlx"))
    from haru_mlx import DuplexConfig, DuplexSession, HaruModel
    from haru_mlx.audio import load_audio, prepare_reference
    modelo = HaruModel.from_pretrained(conf["modelo"])
    voz = prepare_reference(load_audio(conf["referencia"]))
    yield lambda: DuplexSession(modelo, system_prompt=conf.get("sistema") or "", reference=voz,
                                config=DuplexConfig(seed=0))


def main() -> int:
    conf = json.loads(sys.stdin.read())
    os.environ["HF_HUB_OFFLINE"] = "1"

    excl = conf.get("exclusiones") or {}
    palabras = [re.compile(p, re.I) for p in (excl.get("palabras") or [])] if isinstance(excl, dict) else []
    subcadenas = [re.compile(p) for p in (excl.get("subcadenas") or [])] if isinstance(excl, dict) else []
    if not palabras:
        raise SystemExit("faltan las exclusiones: no se arranca")   # falla cerrado
    if conf.get("conversador") == "fish":
        from gestor_modelos.fish_sesion import abrir
    elif conf.get("conversador") == "sherry":
        from gestor_modelos.sherry_sesion import abrir
    else:
        abrir = _abrir_haru
    with abrir(conf) as sesion_factory:
        return _servir(conf, sesion_factory, palabras, subcadenas)


def _servir(conf: dict, sesion_factory, palabras: list, subcadenas: list) -> int:
    import http
    import numpy as np
    from websockets.asyncio.server import serve
    from websockets.exceptions import ConnectionClosed

    estado = {"ultima": time.monotonic(), "abiertas": 0}
    cerrojo = asyncio.Lock()

    def solicitud(conexion, peticion):
        cab = {k.lower(): v for k, v in peticion.headers.raw_items()}
        if peticion.path.split("?")[0] != "/v1/duplex" or not permitido(cab, conf["token"]):
            return conexion.respond(http.HTTPStatus.FORBIDDEN, "prohibido\n")
        return None

    async def conversar(ws):
        await _conversar(ws, cerrojo_ruta=conf.get("cerrojo"), estado=estado,
                         cerrojo_unico=cerrojo,
                         sesion_factory=sesion_factory,
                         palabras=palabras, subcadenas=subcadenas,
                         audio_a_bytes=lambda audio: np.asarray(audio, dtype="<f4").tobytes(),
                         bytes_a_trama_audio=lambda data: np.frombuffer(data, dtype="<f4"),
                         connection_closed=ConnectionClosed)

    def vigilar():
        reposo = float(conf.get("reposo_s") or 600)
        while True:
            time.sleep(5)
            if not estado["abiertas"] and time.monotonic() - estado["ultima"] >= reposo:
                print(f"sin uso en {int(reposo)} s: me apago", file=sys.stderr, flush=True)
                os._exit(0)
    threading.Thread(target=vigilar, daemon=True).start()

    async def servir():
        async with serve(conversar, "127.0.0.1", int(conf["puerto"]), process_request=solicitud, max_size=2 ** 22):
            await asyncio.Future()
    # El cerrojo de arranque (el mismo de una generación con su motor) se pasa al hijo con pass_fds para cubrir el
    # arranque del servicio; al empezar a servir, ese fd se cierra y el cerrojo vuelve a ser por conversación.
    fd_heredado = conf.get("cerrojo_fd")
    if fd_heredado is not None:
        try:
            os.close(int(fd_heredado))
        except OSError:
            pass
    asyncio.run(servir())
    return 0


if __name__ == "__main__":
    sys.exit(main())
