"""Cliente del banco de voces. Corre con el Python del entorno de mlx-audio (`python -I`), que trae `websockets`, y no
importa nada del gestor. Habla con el servicio de voz por las mismas rutas que la app.

Lee UNA receta por stdin (JSON) y emite eventos JSON por stdout, uno por línea, como los demás ejecutores:
  {"evento": "cargado"} · {"evento": "progreso", "hechos": n, "total": m}
  {"evento": "hecho", "archivos": [], "metricas": {"voz": {...}, "dictado": {...}}}
  {"evento": "error", "codigo": "...", "mensaje": "..."}

Receta:
  {"url_http", "url_ws", "token", "cabecera", "repeticiones", "carpeta",
   "dictado": {"alias", "audios": {idioma: [wav de 16 kHz, …]}, "medir": true},
   "voz": {"alias", "voz", "idioma", "frases": {idioma: [texto, …]}, "larga": {idioma: texto}} | null}

El banco mide lo que nota la persona, y quien lo lanza calcula los errores con los textos que devuelve:
- voz: hasta tener la primera frase completa, que es como la pide la app; hasta el primer trozo con flujo; y, tras cortar
  una respuesta larga, hasta que suena la siguiente. Cada frase se transcribe para comprobar qué se entendió;
- dictado: el audio entra a su ritmo real; se mide desde el inicio hasta el primer texto y desde que se cierra el turno
  hasta el texto final.
"""
import base64
import io
import json
import os
import statistics
import sys
import time
import urllib.request
import wave

MUESTREO = 16000
TROZO_S = 0.1
PLAZO_S = 180


class _SinRedirecciones(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


# La petición lleva el token del servicio local: no sale por el proxy del sistema ni sigue una redirección.
SIN_PROXY = urllib.request.build_opener(urllib.request.ProxyHandler({}), _SinRedirecciones())


def leer_wav(origen) -> tuple[bytes, int]:
    """PCM mono de 16 bits y su muestreo. La cabecera de un WAV con flujo no conoce su longitud: se lee hasta el final."""
    with wave.open(origen, "rb") as w:
        if w.getsampwidth() != 2:
            raise ValueError("el audio no es PCM de 16 bits")
        pcm, canales = w.readframes(w.getnframes()), w.getnchannels()
        if canales > 1:
            muestras = memoryview(pcm).cast("h")
            pcm = muestras[::canales].tobytes()
        return pcm, w.getframerate()


class Voz:
    """`POST /v1/audio/speech` como lo hace la app."""

    def __init__(self, receta: dict, reloj=time.monotonic):
        self.receta, self.ficha, self.reloj = receta, receta["voz"], reloj

    def _pedir(self, texto: str, flujo: bool):
        cuerpo = {"model": self.ficha["alias"], "input": texto, "response_format": "wav", "stream": flujo}
        cuerpo.update({campo: self.ficha[clave] for campo, clave in (("voice", "voz"), ("lang_code", "idioma"))
                       if self.ficha.get(clave)})
        peticion = urllib.request.Request(
            self.receta["url_http"] + "/v1/audio/speech", data=json.dumps(cuerpo).encode(),
            headers={"Content-Type": "application/json", self.receta["cabecera"]: self.receta["token"]})
        return SIN_PROXY.open(peticion, timeout=PLAZO_S)

    def frase(self, texto: str) -> tuple[float, bytes]:
        inicio = self.reloj()
        with self._pedir(texto, False) as r:
            audio = r.read()
        return self.reloj() - inicio, audio

    def con_flujo(self, texto: str) -> float:
        inicio = self.reloj()
        with self._pedir(texto, True) as r:
            r.read(4096)   # más que la cabecera: ya hay audio
            return self.reloj() - inicio

    def interrupcion(self, larga: str, siguiente: str) -> float:
        r = self._pedir(larga, True)
        r.read(4096)
        inicio = self.reloj()
        r.close()
        with self._pedir(siguiente, False) as otra:
            otra.read()
        return self.reloj() - inicio


class Dictado:
    """Un turno por `/v1/realtime` como lo hace la app: audio en trozos, cierre y texto final."""

    def __init__(self, receta: dict, conectar=None, reloj=time.monotonic, dormir=time.sleep):
        self.receta, self.reloj, self.dormir = receta, reloj, dormir
        self.conectar = conectar or self._conectar

    def _conectar(self):
        from websockets.sync.client import connect
        # Sin pings: el servidor no los contesta mientras carga el modelo o transcribe.
        return connect(self.receta["url_ws"] + "?model=" + self.receta["dictado"]["alias"], proxy=None,
                       additional_headers={self.receta["cabecera"]: self.receta["token"]}, open_timeout=PLAZO_S,
                       ping_interval=None)

    def turno(self, pcm: bytes, muestreo: int, *, tiempo_real: bool) -> dict:
        paso = int(muestreo * TROZO_S) * 2
        with self.conectar() as ws:
            ws.send(json.dumps({"type": "session.update", "session": {"audio": {"input": {
                "format": {"type": "audio/pcm", "rate": muestreo}, "turn_detection": None}}}}))
            inicio, primero = self.reloj(), None
            for n, desde in enumerate(range(0, len(pcm), paso)):
                ws.send(json.dumps({"type": "input_audio_buffer.append",
                                    "audio": base64.b64encode(pcm[desde:desde + paso]).decode()}))
                if tiempo_real:
                    while (espera := inicio + (n + 1) * TROZO_S - self.reloj()) > 0:
                        try:
                            evento = self._evento(ws, espera)
                        except TimeoutError:
                            break
                        if primero is None and evento.get("delta"):
                            primero = self.reloj() - inicio
            cierre = self.reloj()
            ws.send(json.dumps({"type": "input_audio_buffer.commit"}))
            while True:
                evento = self._evento(ws, PLAZO_S)
                if primero is None and evento.get("delta"):
                    primero = self.reloj() - inicio
                if str(evento.get("type")).endswith("input_audio_transcription.completed"):
                    return {"texto": str(evento.get("transcript") or "").strip(), "primer_texto_s": primero,
                            "texto_final_s": self.reloj() - cierre}

    @staticmethod
    def _evento(ws, plazo: float) -> dict:
        evento = json.loads(ws.recv(timeout=plazo))
        if evento.get("type") == "error":
            raise RuntimeError("el servicio de dictado devolvió un error")
        return evento


def mediana(valores) -> float | None:
    validos = [v for v in valores if v is not None]
    return round(statistics.median(validos), 3) if validos else None


def medir_voz(voz: Voz, dictado: Dictado, repeticiones: int, avanzar) -> dict:
    sal = {}
    for idioma, frases in voz.ficha["frases"].items():
        espera, flujo, corte, textos, fallos = [], [], [], [], 0
        voz_lista = False
        for texto in frases:
            for vuelta in range(repeticiones):
                try:
                    if not voz_lista:   # la primera petición carga el modelo: es otra medida
                        voz.frase(frases[0])
                        voz_lista = True
                    segundos, audio = voz.frase(texto)
                    espera.append(segundos)
                    if vuelta == 0:
                        pcm, muestreo = leer_wav(io.BytesIO(audio))
                        textos.append({"esperado": texto,
                                       "oido": dictado.turno(pcm, muestreo, tiempo_real=False)["texto"]})
                        flujo.append(voz.con_flujo(texto))
                        corte.append(voz.interrupcion(voz.ficha["larga"][idioma], texto))
                except Exception:   # noqa: BLE001 — cualquier fallo de la petición es un fallo medido
                    fallos += 1
            avanzar()
        sal[idioma] = {"espera_s": mediana(espera), "primer_trozo_s": mediana(flujo), "interrupcion_s": mediana(corte),
                       "textos": textos, "fallos": fallos, "peticiones": len(frases) * repeticiones}
    return sal


def medir_dictado(dictado: Dictado, audios: dict, repeticiones: int, avanzar) -> dict:
    sal = {}
    for idioma, casos in audios.items():
        primero, final, textos, fallos = [], [], [], 0
        for caso in casos:
            pcm, muestreo = leer_wav(caso["ruta"])
            for vuelta in range(repeticiones):
                try:
                    turno = dictado.turno(pcm, muestreo, tiempo_real=True)
                except Exception:   # noqa: BLE001 — cualquier fallo del turno es un fallo medido
                    fallos += 1
                    continue
                primero.append(turno["primer_texto_s"])
                final.append(turno["texto_final_s"])
                if vuelta == 0:
                    textos.append({"esperado": caso["texto"], "oido": turno["texto"]})
            avanzar()
        sal[idioma] = {"espera_s": mediana(final), "primer_texto_s": mediana(primero), "interrupcion_s": None,
                       "textos": textos, "fallos": fallos, "peticiones": len(casos) * repeticiones}
    return sal


def main() -> int:
    salida = os.fdopen(os.dup(1), "w", encoding="utf-8")   # los eventos; el stdout normal pasa a ser stderr
    os.dup2(2, 1)
    sys.stdout = sys.stderr

    def emitir(**ev):
        salida.write(json.dumps(ev, ensure_ascii=False) + "\n")
        salida.flush()

    try:
        receta = json.loads(sys.stdin.read())
        audios, voz = receta["dictado"]["audios"], receta.get("voz")
        medir = bool(receta["dictado"].get("medir"))
        total = (sum(map(len, audios.values())) if medir else 0) + (sum(map(len, voz["frases"].values())) if voz else 0)
        hechos = 0

        def avanzar():
            nonlocal hechos
            hechos += 1
            emitir(evento="progreso", hechos=hechos, total=total)

        dictado = Dictado(receta)
        calentamiento = next(iter(audios.values()))[0]
        dictado.turno(*leer_wav(calentamiento["ruta"]), tiempo_real=False)   # carga el modelo fuera de la medida
        emitir(evento="cargado")
        repeticiones = int(receta["repeticiones"])
        emitir(evento="hecho", archivos=[], metricas={
            "dictado": medir_dictado(dictado, audios, repeticiones, avanzar) if medir else None,
            "voz": medir_voz(Voz(receta), dictado, repeticiones, avanzar) if voz else None})
        return 0
    except Exception as e:   # noqa: BLE001
        emitir(evento="error", codigo="ejecucion", mensaje=f"{type(e).__name__} en el banco de voces")
        return 1


if __name__ == "__main__":
    sys.exit(main())
