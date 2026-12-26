"""Medida de la conversación en vivo con Haru, con Fish Realtime1-Mini o con la voz de SherryOmni, en este Mac y con sus
pesos instalados.

  ./python-control -m gestor_modelos.conversacion_banco --modelo fish --referencia voz.wav --texto-referencia "lo que dice" \\
      --consentimiento propia
  ./python-control -m gestor_modelos.conversacion_banco --modelo haru --referencia voz.wav --consentimiento propia
  ./python-control -m gestor_modelos.conversacion_banco --modelo sherry --contesta http://127.0.0.1:8790/v1 --contesta-modelo qwen4

Arranca el servicio como la app, le dice por el WebSocket las preguntas de cada idioma con una voz del sistema y a su ritmo
real, y mide lo que nota la persona:
- `respuesta_s`: desde que acaba la pregunta hasta que se oye la respuesta;
- `corte_s`: desde que se habla encima de una respuesta larga hasta que calla;
- `fallos`: preguntas sin respuesta en `PLAZO_RESPUESTA_S`.
Lo que contesta queda en el resultado para leerlo; no se puntúa solo. La referencia es la voz de quien lanza la medida o
una autorizada: `--consentimiento propia|autorizada`. Con Sherry quien piensa es el modelo del Asistente: la medida hace el
papel de la app y le pasa cada turno a `--contesta`, sin herramientas; su voz no necesita referencia.

El cliente es este mismo archivo ejecutado con el Python del motor, que trae `websockets`; por eso el gestor solo se importa
al lanzar la medida.
"""
from __future__ import annotations

import argparse
import array
import json
import os
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
import wave

HZ = 24000
TRAMA = 3200
TRAMA_S = TRAMA / HZ
UMBRAL_VOZ = 0.05           # pico de una trama con voz; por debajo es el soplo con que algunas voces empiezan
SILENCIO_FIN_S = 1.2        # silencio seguido que da por terminada una respuesta: entre dos frases puede haber casi un segundo
PLAZO_RESPUESTA_S = 30.0
IDIOMAS = {"fish": ("en", "zh"), "haru": ("es", "en", "zh"), "sherry": ("es", "en", "zh")}
SISTEMA = {"es": "Hablas en voz alta con una persona, en español de España. Contesta en pocas frases y sin listas.",
           "en": "You are talking out loud with a person, in English. Answer in a few sentences, without lists.",
           "zh": "你正在用中文与人口头交谈。请用几句话回答，不要列表。"}
# Una pregunta que obliga a una respuesta larga, para poder cortarla.
LARGA = {"es": "Cuéntame un cuento largo sobre un faro.", "en": "Tell me a long story about a lighthouse.",
         "zh": "给我讲一个关于灯塔的长故事。"}


class Contesta:
    """El papel de la app: manda cada turno al modelo del Asistente y devuelve al servicio lo que hay que decir."""

    def __init__(self, ws, url: str, modelo: str, idioma: str):
        self.ws, self.url, self.modelo = ws, url.rstrip("/"), modelo
        self.mensajes = [{"role": "system", "content": SISTEMA[idioma]}]
        self.turno = 0

    def oido(self, texto: str, turno: int) -> None:
        self.turno = turno
        self.mensajes.append({"role": "user", "content": texto})
        threading.Thread(target=self._responde, args=(turno, list(self.mensajes)), daemon=True).start()

    def _responde(self, turno: int, mensajes: list[dict]) -> None:
        cuerpo = {"model": self.modelo, "messages": mensajes, "stream": True, "max_tokens": 600, "reasoning_effort": "none"}
        dicho = ""
        with urllib.request.urlopen(urllib.request.Request(self.url + "/chat/completions", json.dumps(cuerpo).encode(),
                                                           {"Content-Type": "application/json"}), timeout=120) as r:
            for linea in r:
                if self.turno != turno:
                    return
                if linea.startswith(b"data: ") and b"[DONE]" not in linea:
                    for opcion in json.loads(linea[6:]).get("choices") or []:
                        if texto := (opcion.get("delta") or {}).get("content"):
                            dicho += texto
                            self.ws.send(json.dumps({"tipo": "di", "texto": texto, "turno": turno}))
        self.mensajes.append({"role": "assistant", "content": dicho})
        self.ws.send(json.dumps({"tipo": "dicho", "turno": turno}))


class Cliente:
    """Manda el micrófono a ritmo real, con silencio cuando no se habla, y anota cuándo llega voz."""

    def __init__(self, ws, reloj=time.monotonic, contesta=None):
        self.ws, self.reloj, self.contesta = ws, reloj, contesta
        self.siguiente = reloj()
        self.textos: list[str] = []
        self.oidos: list[str] = []

    def trama(self, muestras=None) -> bool:
        """Envía una trama y dice si en su hueco llegó audio con voz."""
        self.ws.send(muestras or bytes(TRAMA * 4))
        self.siguiente += TRAMA_S
        voz = False
        while (queda := self.siguiente - self.reloj()) > 0:
            try:
                mensaje = self.ws.recv(timeout=queda)
            except TimeoutError:
                break
            if isinstance(mensaje, bytes):
                voz = voz or max(map(abs, array.array("f", mensaje)), default=0.0) > UMBRAL_VOZ
                continue
            evento = json.loads(mensaje)
            if evento.get("tipo") == "error":
                raise RuntimeError(str(evento.get("mensaje") or "error del servicio"))
            if evento.get("tipo") == "texto":
                self.textos.append(str(evento.get("texto") or ""))
            elif evento.get("tipo") == "oido":
                self.oidos.append(str(evento.get("texto") or ""))
                if self.contesta:
                    self.contesta.oido(self.oidos[-1], int(evento.get("turno") or 0))
            elif evento.get("tipo") == "corta" and self.contesta:
                self.contesta.turno = -1                   # deja de mandar lo que quedaba de la respuesta cortada
        return voz

    def decir(self, tramas: list[bytes]) -> None:
        for muestras in tramas:
            self.trama(muestras)

    def hasta(self, voz: bool, plazo: float, seguidas: int = 1) -> float | None:
        """Segundos hasta que empieza la voz o hasta el inicio del silencio; `None` si no pasa en el plazo."""
        inicio, racha = self.reloj(), 0
        while self.reloj() - inicio < plazo:
            racha = racha + 1 if self.trama() is voz else 0
            if racha == seguidas:
                return max(0.0, self.reloj() - inicio - (seguidas - 1) * TRAMA_S)
        return None


def leer_tramas(ruta: str) -> list[bytes]:
    with wave.open(ruta, "rb") as w:
        if (w.getframerate(), w.getnchannels(), w.getsampwidth()) != (HZ, 1, 2):
            raise ValueError("la pregunta debe ser un WAV mono de 24 kHz y 16 bits")
        pcm = array.array("h", w.readframes(w.getnframes()))
    tramas = []
    for desde in range(0, len(pcm), TRAMA):
        trozo = array.array("f", (m / 32768 for m in pcm[desde:desde + TRAMA]))
        trozo.extend([0.0] * (TRAMA - len(trozo)))
        tramas.append(trozo.tobytes())
    return tramas


def conversar(cliente: Cliente, preguntas: list[list[bytes]], larga: list[bytes]) -> dict:
    fin = round(SILENCIO_FIN_S / TRAMA_S)
    respuestas, fallos = [], 0
    for pregunta in preguntas:
        cliente.decir(pregunta)
        espera = cliente.hasta(True, PLAZO_RESPUESTA_S)
        if espera is None:
            fallos += 1
            continue
        respuestas.append(espera)
        cliente.hasta(False, PLAZO_RESPUESTA_S, fin)
    cliente.decir(larga)
    corte = None
    if cliente.hasta(True, PLAZO_RESPUESTA_S) is None:
        fallos += 1
    else:
        for _ in range(round(1.0 / TRAMA_S)):   # un segundo de respuesta antes de hablar encima
            cliente.trama()
        inicio, encima, racha = cliente.reloj(), iter(preguntas[0]), 0
        while cliente.reloj() - inicio < PLAZO_RESPUESTA_S and racha < 3:
            racha = 0 if cliente.trama(next(encima, None)) else racha + 1
        corte = max(0.0, cliente.reloj() - inicio - racha * TRAMA_S) if racha == 3 else None
        fallos += corte is None
    return {"respuesta_s": round(statistics.median(respuestas), 3) if respuestas else None,
            "corte_s": None if corte is None else round(corte, 3), "fallos": fallos,
            "contestado": "".join(cliente.textos).strip(), "oido": cliente.oidos}


def _cliente() -> int:
    from websockets.sync.client import connect
    receta, sal = json.loads(sys.stdin.read()), {}
    for idioma, rutas_wav in receta["preguntas"].items():
        with connect(receta["url"], additional_headers={receta["cabecera"]: receta["token"]}, proxy=None,
                     open_timeout=60, ping_interval=None, max_size=None) as ws:
            contesta = Contesta(ws, *receta["contesta"], idioma) if receta.get("contesta") else None
            sal[idioma] = conversar(Cliente(ws, contesta=contesta), [leer_tramas(r) for r in rutas_wav[:-1]], leer_tramas(rutas_wav[-1]))
    print(json.dumps(sal, ensure_ascii=False))
    return 0


def _hablar(voz: str, texto: str, destino: str) -> None:
    aiff = destino + ".aiff"
    subprocess.run(["say", "-v", voz, "-o", aiff, texto], check=True, capture_output=True, timeout=60)
    subprocess.run(["afconvert", "-f", "WAVE", "-d", f"LEI16@{HZ}", "-c", "1", aiff, destino], check=True,
                   capture_output=True, timeout=60)
    os.unlink(aiff)


def medir(modelo: str, referencia: str = "", texto_referencia: str = "", consentimiento: str = "", *, voz: str = "",
          contesta: tuple[str, str] | None = None) -> dict:
    import shutil

    from . import haru_servicio, motores, rutas, voz_banco
    entradas = os.path.join(rutas.GENERACIONES, "entradas")
    os.makedirs(entradas, mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="conversacion-banco-", dir=entradas) as carpeta:
        preguntas = {}
        for idioma in IDIOMAS[modelo]:
            preguntas[idioma] = []
            for n, texto in enumerate((*voz_banco.FRASES[idioma], LARGA[idioma]), 1):
                destino = os.path.join(carpeta, f"{idioma}-{n}.wav")
                _hablar(voz_banco.VOZ_SISTEMA[idioma], texto, destino)
                preguntas[idioma].append(destino)
        datos = {"version_contrato": 1, "modelo": modelo}
        if modelo == "sherry":
            datos.update({"voz": voz} if voz else {})
        else:
            copia = os.path.join(carpeta, "referencia" + os.path.splitext(referencia)[1].lower())
            shutil.copyfile(referencia, copia)
            datos.update(referencia=copia, consentimiento=consentimiento)
        if modelo == "fish":
            datos["texto_referencia"] = texto_referencia
        inicio = time.monotonic()
        servicio = haru_servicio.iniciar(datos)
        if servicio["estado"] != "activo":
            return {"modelo": servicio["modelo"], "error": servicio["error"] or servicio["aplazado"]}
        arranque = round(time.monotonic() - inicio, 1)
        motor = "haru-mlx" if modelo == "haru" else "mlx-audio"
        try:
            receta = {"url": servicio["url_tiempo_real"], "token": servicio["token"], "cabecera": servicio["cabecera_token"],
                      "preguntas": preguntas, "contesta": contesta}
            python = os.path.join(os.path.dirname(motores.binario(motor)), "python")
            r = subprocess.run([python, "-I", "-B", os.path.abspath(__file__), "--cliente"], input=json.dumps(receta),
                               capture_output=True, text=True, timeout=1800)
            if r.returncode:
                return {"modelo": servicio["modelo"], "error": {"codigo": "medida", "mensaje": r.stderr[-300:]}}
            return {"modelo": servicio["modelo"], "motor": motor, "version": motores.version_instalada(motor),
                    "arranque_s": arranque, "idiomas": json.loads(r.stdout), "error": None}
        finally:
            haru_servicio.parar()


def main() -> int:
    if "--cliente" in sys.argv[1:]:
        return _cliente()
    p = argparse.ArgumentParser(description="Mide la conversación en vivo con los pesos instalados.")
    p.add_argument("--modelo", choices=tuple(IDIOMAS), required=True)
    p.add_argument("--referencia", help="WAV, FLAC o MP3 con la voz que imitará (Haru y Fish)")
    p.add_argument("--texto-referencia", default="", help="lo que dice la grabación (Fish lo necesita)")
    p.add_argument("--consentimiento", choices=("propia", "autorizada"))
    p.add_argument("--voz", default="", help="una de las seis voces de Sherry")
    p.add_argument("--contesta", help="raíz de la API de OpenAI del modelo que contesta con Sherry, acabada en /v1")
    p.add_argument("--contesta-modelo", default="", help="su id")
    a = p.parse_args()
    if a.modelo == "sherry" and not a.contesta:
        p.error("con --modelo sherry hace falta --contesta: ella pone la voz, no la respuesta")
    if a.modelo != "sherry" and not (a.referencia and a.consentimiento):
        p.error("hacen falta --referencia y --consentimiento")
    resultado = medir(a.modelo, a.referencia, a.texto_referencia, a.consentimiento, voz=a.voz,
                      contesta=(a.contesta, a.contesta_modelo) if a.contesta else None)
    print(json.dumps(resultado, ensure_ascii=False, indent=2))
    return 1 if resultado["error"] else 0


if __name__ == "__main__":
    sys.exit(main())
