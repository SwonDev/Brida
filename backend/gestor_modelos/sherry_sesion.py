"""La conversación de viva voz con SherryOmni, con la forma de la sesión de Haru: `start`, `feed`, `frames_ready` y `step`.

Corre dentro de `haru_servicio_ejecutor`. El micrófono marca el paso: por cada trama de entrada sale otra de la misma
duración, con voz o con silencio. Lo que tarda va en hilos aparte, y la voz es siempre la de Sherry (`sherry_voz`).

Quién contesta (`cerebro`):
- `CerebroSherry`: SherryOmni entera, con su oído dentro de Qwen4. Oye el audio, no una transcripción;
- `CerebroAsistente`: un modelo de dictado transcribe el turno y contesta el Asistente de la app, con sus herramientas y
  sus permisos de siempre. Aquí no se ejecuta nada: la app recibe lo dicho y devuelve el texto que hay que decir.

Turnos:
- con `PAUSA_PROVISIONAL_S` de silencio se empieza a preparar la respuesta, y con `PAUSA_FIN_S` se da el turno por
  acabado y empieza a sonar. Si la persona sigue hablando entre medias, lo preparado se tira y el turno continúa. Si lo dicho
  acaba en una palabra que pide otra, se la espera hasta `PAUSA_PENSANDO_S`;
- si habla mientras suena la respuesta, la respuesta se corta y al historial solo va lo que llegó a oírse.
"""
from __future__ import annotations

import base64
import collections
import contextlib
import json
import math
import os
import queue
import re
import secrets
import signal
import socket
import struct
import subprocess
import sys
import threading
import time
import urllib.request

import numpy as np

from .sherry_modelo import CITA, CONTEXTO, HUECO_CITA, ModeloHablado
from .fish_sesion import HZ_MICRO, HZ_PROTOCOLO, MUESTRAS_TRAMA, Remuestreo

BLOQUE = 320                     # 20 ms a 16 kHz: el paso del detector de voz
BLOQUE_S = BLOQUE / HZ_MICRO
PREVIO_S = 0.3                   # lo que se guarda de antes de empezar a hablar, para no comerse la primera sílaba
VOZ_MINIMA_S = 0.12              # menos que esto es un golpe o un clic
CITA_MINIMA, TOKENS_DE_HABLA = 12, 9   # el habla más rápida ronda los siete tokens por segundo
PAUSA_PROVISIONAL_S = 0.12
PAUSA_FIN_S = 0.4
PAUSA_PENSANDO_S = 1.5           # lo que se espera a quien se ha parado en mitad de una frase («apaga el modelo de…»)
INTERRUMPE_S = 0.2               # voz seguida que corta la respuesta
UMBRAL_MINIMO = 0.006            # valor eficaz de una voz baja a un palmo del micrófono
SOBRE_EL_RUIDO = 3.0
MAX_CLIP_S = 30                  # lo que admite el oído de una vez
MAX_TURNO_S = 120
CONTEXTO_TOKENS = 24000          # de 32.768: queda sitio para la respuesta
TOKENS_POR_SEGUNDO = 6.25
RESPUESTA_TOKENS = 832
MAX_CITA_TOKENS = 1200           # dos minutos hablando deprisa
TURNOS_CON_AUDIO = 12            # los más antiguos pasan a ser su transcripción: mandar horas de audio en cada turno pesa
VOZ = "mateo"                    # con «clara», la que antes empieza a hablar: las demás tardan un cuarto de segundo más
SEMILLA = 0
VENTANA = 480                  # 20 ms: el paso con el que se busca dónde empieza la voz
NIVEL_VOZ = 0.02               # valor eficaz; el soplo con que empieza cada frase se queda en la décima parte
SEGUIDAS = 3                   # ventanas con voz que hacen falta: un chasquido suelto dura una
ENTRADA = 3 * VENTANA          # lo que se conserva antes de la voz, para que no arranque de golpe

INSTRUCCIONES = {
    "es": "Conversas de viva voz en español de España. Contesta con naturalidad y en pocas frases, sin listas, símbolos ni "
          "marcas de formato, y escribe con letras los números y las unidades. Si te corrigen, hazles caso.",
    "en": "You are having a spoken conversation in English. Answer naturally in a few sentences, without lists, symbols or "
          "formatting, and spell out numbers and units. If you are corrected, follow the correction.",
    "zh": "你正在用中文进行语音对话。请自然地用几句话回答，不要使用列表、符号或格式标记，数字和单位请用文字表达。如果对方纠正你，请照做。",
}


# `oido`: lo que ha dicho la persona, una vez por turno y antes de la respuesta.
# `corta`: lo que llegó a oírse de una respuesta que la persona acaba de interrumpir.
# `acaba`: con esta trama termina una respuesta; `True` si se ha dicho entera y `False` si la voz falló o se quedó a medias.
# `parte`: cuál de las cosas que mandó decir la app es la que acaba.
TramaSherry = collections.namedtuple("TramaSherry", "audio text done oido corta acaba parte sin_contexto",
                                     defaults=(False, "", None, None, 0, False))


class DetectorVoz:
    """Dice, cada 20 ms, si hay voz. El umbral sigue al ruido de la habitación."""

    def __init__(self):
        self.ruido = UMBRAL_MINIMO / SOBRE_EL_RUIDO
        self.activa = False

    def __call__(self, bloque: np.ndarray) -> bool:
        nivel = float(np.sqrt(np.mean(np.square(bloque)))) if len(bloque) else 0.0
        umbral = max(UMBRAL_MINIMO, self.ruido * SOBRE_EL_RUIDO)
        # Para seguir hablando basta la mitad que para empezar: los finales de frase bajan de volumen.
        self.activa = nivel > (umbral / 2 if self.activa else umbral)
        if not self.activa:
            self.ruido += (nivel - self.ruido) * (0.05 if nivel > self.ruido else 0.2)
        return self.activa


def wav(audio: np.ndarray) -> str:
    """El audio como WAV mono de 16 kHz en base64, que es como lo recibe el servidor."""
    pcm = (np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes()
    cabecera = b"RIFF" + struct.pack("<I", 36 + len(pcm)) + b"WAVEfmt " + struct.pack(
        "<IHHIIHH", 16, 1, 1, HZ_MICRO, HZ_MICRO * 2, 2, 16) + b"data" + struct.pack("<I", len(pcm))
    return base64.b64encode(cabecera + pcm).decode()


def mensaje_hablado(audio: np.ndarray, antes: str = "") -> dict:
    """Un turno de la persona. Lo que pasa de `MAX_CLIP_S` va en varios trozos seguidos."""
    largo = MAX_CLIP_S * HZ_MICRO
    # El oído pide al menos 20 ms por trozo: una cola más corta se une al anterior recortando el silencio final.
    trozos = [audio[i:i + largo] for i in range(0, len(audio), largo)]
    partes = [{"type": "input_audio", "input_audio": {"data": wav(t), "format": "wav"}} for t in trozos if len(t) >= BLOQUE]
    return {"role": "user", "content": ([{"type": "text", "text": antes}] if antes else []) + partes}


# Nadie acaba una frase aquí. Falta «si» a propósito: el oído escribe así algún «sí», y ese no tiene que esperar.
PIDEN_MAS = frozenset(
    "y e o u ni que de del a al en con por para sin sobre desde hasta el la los las un una unos unas mi mis tu tus su sus pero porque "
    "cuando como and or but the an of to in on with for from my your because when".split())
PIDEN_MAS_ZH = ("但是", "因为", "如果", "然后")          # en chino no hay espacios que separen la última palabra


def a_medias(dicho: str) -> bool:
    """Lo dicho se ha quedado en mitad de una frase. El oído no siempre pone el punto final, así que su falta no dice nada."""
    limpio = dicho.rstrip()
    if limpio.endswith((",", "…", "...", ":", "，", "、")):
        return True
    return re.split(r"\s+", limpio.casefold())[-1] in PIDEN_MAS or limpio.endswith(PIDEN_MAS_ZH)


class Palabras:
    """Los tokens de voz de una respuesta que se está escribiendo. Entrega cada palabra cuando ya no puede cambiar."""

    CORTE = re.compile(r"[，。！？、；]|[\u3040-\u30ff\u3400-\u9fff\u0e00-\u0e7f]{8}")

    def __init__(self, ids):
        self.ids, self.cola = ids, queue.Queue()
        self.texto, self.dadas = "", 0
        self.entregado = ""                               # el texto cuyos tokens ya puede decir la voz
        self.agotada = False                              # la voz las ha tomado todas

    def suma(self, texto: str) -> None:
        self.texto += texto
        self._entrega(False)

    def fin(self) -> None:
        self._entrega(True)
        self.cola.put(None)

    def _entrega(self, final: bool) -> None:
        limpio = " ".join(self.texto.split())
        listo = len(limpio) if final else 0
        if not final:
            cortes = [m.end() for m in self.CORTE.finditer(limpio)]
            # La última palabra puede seguir creciendo, salvo que ya la cierre un espacio.
            espacio = len(limpio) if self.texto[-1:].isspace() else limpio.rfind(" ")
            listo = max([espacio, *cortes])
        if listo > self.dadas:
            # Antes que los tokens, para que el filtro lo vea antes de que suene, y con el espacio que cierra la última palabra: sin
            # él, el filtro la daría por incompleta y no la miraría hasta la siguiente.
            cerrada = final or limpio[listo:listo + 1] == " " or (listo == len(limpio) and self.texto[-1:].isspace())
            self.entregado = limpio[:listo] + (" " if cerrada else "")
            for i in self.ids(limpio[self.dadas:listo]):
                self.cola.put(i)
            self.dadas = listo

    def __iter__(self):
        while (i := self.cola.get()) is not None:
            yield i
        self.agotada = True


class Respuesta:
    """Una respuesta en marcha: el texto que llega, la voz ya hecha y lo que se ha oído."""

    def __init__(self, ids):
        self.palabras = Palabras(ids)
        self.audio: collections.deque = collections.deque()
        self.texto, self.dicho = "", ""
        self.muestras = self.oidas = 0
        self.escrita = self.hablada = self.cancelada = False
        self.error: str | None = None
        self.peticion = None
        self.anunciado, self.contado, self.vacia, self.empezada = 0, False, False, False
        self.entera = False                               # se ha dicho todo, sin fallos
        self.parte: int | None = None                     # el número que le puso la app
        self.clip: np.ndarray | None = None               # el audio del turno, a 16 kHz
        self.interrumpe = False                           # para lo que el Asistente estaba diciendo o haciendo
        self.tras_pregunta = False                        # lo dicho puede ser el permiso que se acaba de pedir
        self.sin_contexto = True                          # se ha transcrito sin saber de qué se hablaba

    def cancela(self) -> None:
        self.cancelada = True
        self.palabras.cola.put(None)
        with contextlib.suppress(OSError, AttributeError):
            self.peticion.fp.raw._sock.shutdown(socket.SHUT_RDWR)   # el servidor deja de escribir y el hilo que lee despierta

    def suena_entera(self) -> bool:
        """Si el audio da para decir el texto. Una voz que se queda muda no ha dicho nada, aunque no falle."""
        return self.muestras > 0 and self.muestras >= len(self.texto.strip()) / LETRAS_POR_SEGUNDO_MAXIMAS * HZ_PROTOCOLO

    def oido(self) -> str:
        """El texto que dio tiempo a oír, cortado por palabras."""
        if self.hablada and self.oidas >= self.muestras:
            return self.texto.strip()
        if not self.oidas:
            return ""
        total = max(self.muestras, int(len(self.texto) / LETRAS_POR_SEGUNDO * HZ_PROTOCOLO))
        hasta = int(len(self.texto) * min(1.0, self.oidas / total))
        return self.texto[:hasta].rsplit(" ", 1)[0].strip()


LETRAS_POR_SEGUNDO = 15          # habla normal: sirve para situar un corte cuando aún no está toda la voz hecha
LETRAS_POR_SEGUNDO_MAXIMAS = 30  # más deprisa no habla nadie: si el audio es más corto, falta algo


class CerebroSherry:
    """Pide las respuestas a llama-server, que tiene Qwen4 con el oído y el ajuste de Sherry.

    Cada una son dos pasos sobre la misma caché. Primero el modelo cita lo que ha oído, dentro de su razonamiento; después
    contesta. Contestando de golpe confunde lo que oye; con la cita acierta como por escrito, cuesta unas décimas y da
    la transcripción que ve la persona. La plantilla pone el arranque de la cita (`dicho: true`) y la cita ya hecha
    (`dicho: "…"`)."""

    CITA = CITA

    def __init__(self, url: str, clave: str):
        self.url, self.clave = url, clave

    def _pide(self, mensajes: list[dict], dicho, aparte: list[str] | None = None, **opciones):
        cuerpo = {"messages": mensajes, "reasoning_effort": "low", "chat_template_kwargs": {"dicho": dicho, "aparte": aparte or []},
                  "cache_prompt": True, **opciones}
        return urllib.request.urlopen(urllib.request.Request(
            f"{self.url}/v1/chat/completions", json.dumps(cuerpo).encode(),
            {"Content-Type": "application/json", "Authorization": f"Bearer {self.clave}"}), timeout=120)

    def cita(self, mensajes: list[dict], respuesta: Respuesta, **opciones) -> str:
        # Por trozos: así se puede cortar en cuanto la persona sigue hablando. Y nadie dice más de unas palabras por segundo: si un
        # ruido hace escribir de más, no pasa de ahí.
        segundos = sum(len(p["input_audio"]["data"]) for p in mensajes[-1]["content"] if p.get("type") == "input_audio") * 3 / 4 / 2 / HZ_MICRO
        tope = min(MAX_CITA_TOKENS, int(CITA_MINIMA + segundos * TOKENS_DE_HABLA))
        texto = ""
        with self._pide(mensajes, True, stop=["»"], temperature=0, max_tokens=tope, stream=True, **opciones) as r:
            respuesta.peticion = r
            for linea in r:
                if respuesta.cancelada:
                    return ""
                if linea.startswith(b"data: {"):
                    for opcion in json.loads(linea[6:]).get("choices") or []:
                        delta = opcion.get("delta") or {}
                        texto += (delta.get("reasoning_content") or "") + (delta.get("content") or "")
        # Las comillas de dentro cerrarían la cita antes de tiempo.
        cita = re.sub(r"[«»<>]", "", texto.removeprefix(self.CITA)).strip()
        # De un golpe o un zumbido escribe puntos o una sílaba sin parar: nadie ha dicho nada.
        # Lo que se inventa al oír un ruido suele empezar por puntos («…y el otro…»); una frase dicha entera, nunca, medido.
        palabras = re.findall(r"\w+", cita.casefold())
        inventado = cita.startswith(("...", "…")) and len(palabras) <= 4 or len(palabras) > 4 and len(set(palabras)) <= 2
        return "" if not palabras or inventado else cita

    def escribe(self, mensajes: list[dict], respuesta: Respuesta) -> None:
        try:
            respuesta.dicho = self.cita(mensajes, respuesta)
            respuesta.vacia = not respuesta.dicho
            if respuesta.cancelada or respuesta.vacia:
                return
            with self._pide(mensajes, respuesta.dicho, stream=True, max_tokens=RESPUESTA_TOKENS, temperature=0.7,
                            top_p=0.9) as r:
                respuesta.peticion = r
                for linea in r:
                    if respuesta.cancelada:
                        return
                    if not linea.startswith(b"data: ") or b"[DONE]" in linea:
                        continue
                    for opcion in json.loads(linea[6:]).get("choices") or []:
                        if texto := (opcion.get("delta") or {}).get("content"):
                            respuesta.texto += texto
                            respuesta.palabras.suma(texto)
        except (OSError, ValueError, AttributeError, LookupError) as e:
            if not respuesta.cancelada:
                respuesta.error = f"{type(e).__name__}: {e}"[:200]
        finally:
            respuesta.escrita = True
            respuesta.palabras.fin()


def desde_la_voz(trozos):
    """Quita el silencio con que empieza una respuesta, chasquido incluido: con algunas voces es casi un segundo, que la
    persona notaría como espera."""
    previo = np.zeros(0, np.float32)
    trozos = iter(trozos)
    for trozo in trozos:
        audio = np.concatenate((previo, trozo))
        ventanas = audio[:len(audio) // VENTANA * VENTANA].reshape(-1, VENTANA)
        con_voz = np.sqrt(np.mean(np.square(ventanas), axis=1)) > NIVEL_VOZ
        seguidas = np.flatnonzero(np.convolve(con_voz, np.ones(SEGUIDAS), "valid") == SEGUIDAS) if len(con_voz) >= SEGUIDAS else []
        if len(seguidas):
            yield audio[max(0, int(seguidas[0]) * VENTANA - ENTRADA):]
            yield from trozos
            return
        previo = audio[-(ENTRADA + SEGUIDAS * VENTANA):]


class Altavoz:
    """El hilo de la voz. MLX exige que el modelo se cargue y se use siempre en el mismo."""

    def __init__(self, abrir_voz):
        self.pendientes: queue.Queue = queue.Queue()
        self.lista, self.fallo = threading.Event(), None
        self.voz = None
        threading.Thread(target=self._trabaja, args=(abrir_voz,), daemon=True).start()
        self.lista.wait()
        if self.fallo:
            raise self.fallo

    def _trabaja(self, abrir_voz) -> None:
        try:
            self.voz = abrir_voz()
            for _ in self.voz.audio(self.voz.ids("Hola."), voz=VOZ, semilla=SEMILLA):   # compila antes de la primera frase
                pass
        except Exception as e:      # noqa: BLE001 — lo que falle al cargar se cuenta a quien espera
            self.fallo = e
            return
        finally:
            self.lista.set()
        while (encargo := self.pendientes.get()) is not None:
            encargo()

    def habla(self, respuesta: Respuesta, voz: str) -> None:
        self.pendientes.put(lambda: self._habla(respuesta, voz))

    def _habla(self, respuesta: Respuesta, voz: str) -> None:
        try:
            for trozo in desde_la_voz(self.voz.audio(respuesta.palabras, voz=voz)):
                if respuesta.cancelada:
                    break
                respuesta.audio.append(trozo)
                respuesta.muestras += len(trozo)
            respuesta.entera = respuesta.palabras.agotada and not respuesta.cancelada and respuesta.suena_entera() \
                and not getattr(self.voz, "a_medias", False)
        except Exception as e:      # noqa: BLE001 — una frase que falla no tumba la conversación
            respuesta.error = f"{type(e).__name__}: {e}"[:200]
        finally:
            respuesta.hablada = True

    def haz(self, tarea):
        """Hace `tarea` en este hilo, cuando le toque, y devuelve lo que dé."""
        sal: queue.Queue = queue.Queue()

        def encargo():
            try:
                sal.put((tarea(), None))
            except Exception as e:  # noqa: BLE001 — se vuelve a lanzar donde se espera
                sal.put((None, e))
        self.pendientes.put(encargo)
        valor, fallo = sal.get()
        if fallo:
            raise fallo
        return valor


class CerebroAsistente:
    """El turno se transcribe aquí y lo contesta el Asistente de la app, que manda el texto según lo escribe (`recibe`)."""

    def __init__(self, transcribe):
        self.transcribe = transcribe

    def escribe(self, mensajes: list[dict], respuesta: Respuesta) -> None:
        try:
            respuesta.dicho = self.transcribe(respuesta).strip()
        except Exception as e:      # noqa: BLE001 — un turno que no se entiende no cierra la conversación
            respuesta.error = f"{type(e).__name__}: {e}"[:200]
        if not respuesta.dicho:
            respuesta.vacia = True

    @staticmethod
    def recibe(respuesta: Respuesta, orden: dict) -> None:
        if orden.get("tipo") == "di" and isinstance(orden.get("texto"), str):
            respuesta.texto += orden["texto"]
            respuesta.palabras.suma(orden["texto"])
        elif orden.get("tipo") == "dicho" and not respuesta.escrita:
            respuesta.escrita = True
            respuesta.palabras.fin()


class SesionHablada:
    frame_samples = MUESTRAS_TRAMA
    texto_por_delante = True

    def __init__(self, cerebro, altavoz, *, sistema: str, voz: str = VOZ):
        self.cerebro, self.altavoz, self.voz = cerebro, altavoz, voz
        self.con_asistente = isinstance(cerebro, CerebroAsistente)
        self.numero = 0                                    # el turno en curso: la app lo devuelve con cada texto
        self.aparcada: Respuesta | None = None             # la que esperaba al Asistente cuando se oyó algo más
        self.proximas: collections.deque[Respuesta] = collections.deque()   # lo que se dirá al acabar la de ahora
        self.mensajes: list[dict] = [{"role": "system", "content": sistema}]
        self.gasto = [len(sistema) / 3]                   # tokens estimados de cada mensaje
        self.transcrito: list[str] = []                   # lo que dijo la persona en cada turno del historial
        self.a_micro, self.detector = Remuestreo(HZ_PROTOCOLO, HZ_MICRO), DetectorVoz()
        self.micro = np.zeros(0, np.float32)
        self.recibidas = 0
        self.previo: collections.deque = collections.deque(maxlen=math.ceil(PREVIO_S / BLOQUE_S))
        self.turno: list[np.ndarray] = []
        self.hablando_s = self.callada_s = 0.0
        self.respuesta: Respuesta | None = None
        self.confirmada = False
        self.error: str | None = None
        self.cortada: str | None = None                    # lo que llegó a oírse de la respuesta que se acaba de cortar
        self.terminadas: set[int] = set()                  # partes de este turno que ya no se siguen diciendo
        self.sigue = False                                 # el turno añade algo al anterior, que aún no tenía respuesta
        self.cerrada = False
        self.interrumpiendo = False                        # lo que se está diciendo ha parado al Asistente
        self.preguntado = False                            # en este turno se ha pedido permiso para algo

    @property
    def hablan(self) -> bool:
        """Alguien está hablando, o acaba de hacerlo y aún no se sabe qué ha dicho."""
        return bool(self.turno) or self.aparcada is not None

    # --- lo que usa el servicio ------------------------------------------------------------------------------------

    def start(self) -> TramaSherry:
        return TramaSherry(np.zeros(MUESTRAS_TRAMA, np.float32), "")

    def feed(self, audio) -> None:
        self.recibidas += len(audio)
        self.micro = np.concatenate((self.micro, self.a_micro(audio)))
        while len(self.micro) >= BLOQUE:
            bloque, self.micro = self.micro[:BLOQUE], self.micro[BLOQUE:]
            self._escucha(bloque)

    @property
    def frames_ready(self) -> bool:
        return self.recibidas >= MUESTRAS_TRAMA

    def step(self) -> TramaSherry:
        self.recibidas -= MUESTRAS_TRAMA
        return self._trama()

    def adelanta(self) -> TramaSherry | None:
        """Lo que no puede esperar a la próxima trama del micrófono, hasta 133 ms: lo que se acaba de oír y el principio de una
        respuesta. Lo oído va sin audio; esa primera trama va de más, y la app absorbe el adelanto en el siguiente silencio."""
        r = self.respuesta
        if r is None or not self.confirmada or r.vacia:
            return None
        if r.dicho and not r.contado:
            return self._trama(con_audio=False)
        if not r.oidas and r.audio and (r.hablada or r.muestras >= MUESTRAS_TRAMA):
            return self._trama()
        return None

    def _trama(self, con_audio: bool = True) -> TramaSherry:
        trama = np.zeros(MUESTRAS_TRAMA, np.float32)
        corta, self.cortada = self.cortada, None
        r = self.respuesta
        if r is None or not self.confirmada:
            return TramaSherry(trama, "", corta=corta)
        if r.vacia:                                        # un ruido: se sigue con lo que hubiera
            self.respuesta, self.aparcada = self.aparcada, None
            self.confirmada = self.respuesta is not None
            return TramaSherry(trama, "", corta=corta)
        oido = "" if r.contado or not r.dicho else r.dicho
        if oido:
            r.contado = True
            self._numera(not self.sigue)
            self.sigue = False
            if self.aparcada is not None:                  # se ha pedido otra cosa: lo anterior ya no se dice
                self.aparcada.cancela()
                self.aparcada = None
                self._olvida_proximas()
        if not con_audio:
            return TramaSherry(trama[:0], "", oido=oido, corta=corta, sin_contexto=r.sin_contexto)
        puestas = 0
        while r.audio and puestas < MUESTRAS_TRAMA:
            trozo = r.audio.popleft()
            caben = min(len(trozo), MUESTRAS_TRAMA - puestas)
            trama[puestas:puestas + caben] = trozo[:caben]
            if caben < len(trozo):
                r.audio.appendleft(trozo[caben:])
            puestas += caben
        r.oidas += puestas
        texto = ""
        if puestas:                                        # el texto va por delante del audio, para que el filtro lo vea antes
            adelantado = r.palabras.entregado
            texto, r.anunciado = adelantado[r.anunciado:], max(r.anunciado, len(adelantado))
        # Si la voz se para antes de tenerlo todo escrito, acaba ahí: lo que falte de esa parte ya no se dice.
        acaba = r.entera if r.hablada and not r.audio else None
        if acaba is not None:
            self.terminadas.add(r.parte or 0)
            self._cierra()
            if self.proximas:
                self.respuesta, self.confirmada = self.proximas.popleft(), True
        return TramaSherry(trama, texto, oido=oido, corta=corta, acaba=acaba, parte=r.parte or 0, sin_contexto=r.sin_contexto)

    def close(self) -> None:
        self.cerrada = True                                # antes que nada: lo retenido no se suelta porque se deje de hablar
        self._calla()

    def _calla(self) -> None:
        self.turno = []
        self._olvida()
        self._olvida_proximas()
        if self.aparcada is not None:
            self.aparcada.cancela()
            self.aparcada = None

    def _numera(self, otro: bool = True) -> None:
        if otro:
            self.numero += 1
            self.terminadas.clear()
            self.preguntado = False

    def recibe(self, orden: dict) -> None:
        """Lo que manda la app: el texto del Asistente (`di`, `dicho`) o que se calle (`calla`). `parte` distingue las cosas que
        se dicen en un turno, como una respuesta y la pregunta que la sigue. El texto de un turno que ya no es el de ahora, o
        de una parte que ya acabó, llega tarde y no se dice."""
        if not self.con_asistente or orden.get("turno") != self.numero:
            return
        if orden.get("tipo") == "calla":
            self._calla()
            return
        parte = orden.get("parte", 0)
        if orden.get("tipo") not in ("di", "dicho") or type(parte) is not int or parte in self.terminadas:
            return
        self.preguntado = self.preguntado or orden.get("pregunta") is True
        r = self.aparcada or (self.respuesta if self.confirmada else None)
        if r is None:
            if orden.get("tipo") != "di" or self.turno:
                return
            # Habla sin que le acaben de preguntar: el resultado de una tarea o una confirmación que hace falta.
            r = self.respuesta = Respuesta(self.altavoz.voz.ids)
            self.confirmada = r.contado = True
        elif r.parte not in (None, parte):                 # aparte: una pregunta se dice, y acaba, por su cuenta
            if not r.escrita:                              # la app pasa a otra cosa sin cerrar esta: no llegará más
                self.cerebro.recibe(r, {"tipo": "dicho"})
            if not any(p.parte == parte for p in self.proximas):
                self.proximas.append(Respuesta(self.altavoz.voz.ids))
                self.proximas[-1].contado, self.proximas[-1].parte = True, parte
            r = next(p for p in self.proximas if p.parte == parte)
        r.parte = parte
        if r.escrita:
            return
        if not r.empezada:                                 # hasta aquí el hilo de la voz queda libre para transcribir
            r.empezada = True
            self.altavoz.habla(r, self.voz)
        self.cerebro.recibe(r, orden)

    # --- turnos ----------------------------------------------------------------------------------------------------

    def _escucha(self, bloque: np.ndarray) -> None:
        voz = self.detector(bloque)
        sonando = self.respuesta is not None and self.confirmada
        if voz:
            self.hablando_s, self.callada_s = self.hablando_s + BLOQUE_S, 0.0
        else:
            self.callada_s += BLOQUE_S
        if not self.turno:
            self.previo.append(bloque)
            if voz and self.hablando_s >= (INTERRUMPE_S if sonando else VOZ_MINIMA_S):
                self.turno = [*(self._interrumpe() if sonando else ()), *self.previo]
                self.previo.clear()
            elif not voz and self.callada_s >= 3 * BLOQUE_S:
                self.hablando_s = 0.0
            return
        self.turno.append(bloque)
        if voz:
            self._olvida()                                 # era una pausa, no el final
            if sum(map(len, self.turno)) < MAX_TURNO_S * HZ_MICRO:
                return
            self.callada_s = PAUSA_PENSANDO_S              # demasiado largo: se contesta ya
        if self.respuesta is None and self.callada_s >= PAUSA_PROVISIONAL_S - 1e-6:
            self._prepara()
        if (r := self.respuesta) is None:
            return
        # Con el Asistente nada empieza hasta saber qué se ha dicho: esperar a saberlo no retrasa, y si sigue hablando es la misma frase.
        sin_saber = self.con_asistente and not r.dicho and not r.vacia
        if self.callada_s >= (PAUSA_PENSANDO_S if sin_saber or a_medias(r.dicho) else PAUSA_FIN_S) - 1e-6:
            self.confirmada, self.turno, self.hablando_s, self.interrumpiendo = True, [], 0.0, False

    def _prepara(self) -> None:
        r = self.respuesta = Respuesta(self.altavoz.voz.ids)
        r.clip, r.tras_pregunta, r.interrumpe = np.concatenate(self.turno), self.preguntado, self.interrumpiendo
        self.confirmada, mensajes = False, []
        if not self.con_asistente:
            self.pregunta = mensaje_hablado(r.clip)
            self.gasto_pregunta = len(r.clip) / HZ_MICRO * TOKENS_POR_SEGUNDO + 8
            mensajes = self.mensajes + [self.pregunta]
        threading.Thread(target=self.cerebro.escribe, args=(mensajes, r), daemon=True).start()
        if not self.con_asistente:                         # con el Asistente, la voz espera a que haya algo que decir
            self.altavoz.habla(r, self.voz)

    def _interrumpe(self) -> list[np.ndarray]:
        """Alguien habla con una respuesta en marcha. Si está sonando, se corta. Si no, con Sherry la persona seguía con lo suyo y
        se devuelve lo que llevaba dicho; con el Asistente, la respuesta se aparca hasta saber si alguien habló de verdad: también
        si ya dijo «un momento» y está con ello, porque una tos no puede dejar una acción a medias."""
        r = self.respuesta
        self.interrumpiendo = True
        if r.oidas and (r.audio or not self.con_asistente):
            r.cancela()
            self.cortada = r.oido()
            self._numera()
            self._cierra()
            self._olvida_proximas()
            return []
        if self.con_asistente:
            self.aparcada, self.respuesta, self.confirmada = self.aparcada or r, None, False
            return []
        self.sigue = r.contado
        self._olvida()
        return [r.clip]

    def _olvida_proximas(self) -> None:
        for r in self.proximas:
            r.cancela()
        self.proximas.clear()

    def _olvida(self) -> None:
        if self.respuesta is not None:
            self.respuesta.cancela()
        self.respuesta, self.confirmada = None, False

    def _cierra(self) -> None:
        """Pasa al historial la pregunta y lo que se oyó de la respuesta, y olvida lo más antiguo si no cabe."""
        r, dicho = self.respuesta, self.respuesta.oido()
        self.error = r.error or self.error
        self.respuesta, self.confirmada = None, False
        if self.con_asistente:                             # su historial lo lleva la app
            return
        # Con la misma cita que se escribió, el turno siguiente encuentra en la caché todo lo anterior.
        self.mensajes += [self.pregunta, {"role": "assistant", "content": dicho or "…",
                                          "reasoning_content": f"{CerebroSherry.CITA}{r.dicho}»"}]
        self.transcrito += [r.dicho]
        self.gasto += [self.gasto_pregunta, (len(dicho) + len(r.dicho)) / 3 + 16]
        while sum(self.gasto) > CONTEXTO_TOKENS and len(self.mensajes) > 3:
            del self.mensajes[1:3], self.gasto[1:3], self.transcrito[0]
        con_audio = [i for i, m in enumerate(self.mensajes) if isinstance(m["content"], list)]
        if len(con_audio) > TURNOS_CON_AUDIO:              # la mitad de una vez: cada cambio obliga a releer desde ahí
            for i in con_audio[:len(con_audio) // 2]:
                self.mensajes[i] = {"role": "user", "content": self.transcrito[(i - 1) // 2]}


# --- el servidor de Qwen4 ---------------------------------------------------------------------------------------------

def orden_servidor(conf: dict, puerto: int) -> list[str]:
    """La orden de llama-server: el Qwen4 instalado, el oído y el ajuste de Sherry."""
    return [conf["servidor"], "-m", conf["qwen4"], "--mmproj", conf["oido"], "--lora", conf["ajuste"],
            # La tabla n-gram de Qwen4 mira qué token hay en cada posición: en las del audio, el suyo.
            "--override-kv", "qwen4exp.ple.image_token_id=int:248076",
            "--jinja", "--chat-template-file", conf["plantilla"], "-ngl", "99",
            # Con el Asistente, dos huecos que comparten sitio: uno para su conversación y otro para citar un turno sin tocarla.
            *(("-c", str(CONTEXTO + 8192), "-np", "2", "--kv-unified") if conf.get("puerto_modelo") else ("-c", "32768", "-np", "1")),
            # Qwen4 trae su propio borrador: escribe antes sin cambiar lo que escribe.
            "--spec-type", "draft-mtp", "--host", "127.0.0.1", "--port", str(puerto), "--no-webui", "--offline"]


@contextlib.contextmanager
def servidor(conf: dict, clave: str, puerto: int):
    """Arranca llama-server y lo para al salir, también si a este proceso lo matan (`servidor_ligado`). Nunca hay dos: con otro en
    uso, falla. La clave va por el entorno: en la orden la vería cualquier programa. El motor es el oficial; su `libmtmd` se
    sustituye por la de Brida, que entiende el oído de Sherry. Si el vigilante muere antes de tiempo, o el servidor falla, este
    proceso para lo que quede y acaba: sin servidor no hay conversación, y sin vigilante nadie lo pararía."""
    ligado = [sys.executable, "-I", "-B", os.path.join(os.path.dirname(os.path.abspath(__file__)), "servidor_ligado.py")]
    hijo = subprocess.Popen([*ligado, conf["cerrojo_servidor"], *orden_servidor(conf, puerto)], stdin=subprocess.PIPE,
                            stdout=subprocess.DEVNULL,
                            env={**os.environ, "LLAMA_API_KEY": clave, "DYLD_LIBRARY_PATH": conf["biblioteca"]})
    cerrando = threading.Event()

    def recoge() -> None:
        subprocess.run([*ligado, "--recoge", conf["cerrojo_servidor"], conf["servidor"]], stdin=subprocess.DEVNULL, check=False)

    def vigila() -> None:
        hijo.wait()
        if not cerrando.is_set():
            recoge()
            os.kill(os.getpid(), signal.SIGTERM)
    try:
        url, limite = f"http://127.0.0.1:{puerto}", time.monotonic() + 240
        while True:
            if hijo.poll() is not None:
                raise RuntimeError(f"llama-server acabó con {hijo.returncode} al cargar")
            with contextlib.suppress(OSError):
                with urllib.request.urlopen(url + "/health", timeout=2) as r:
                    if r.status == 200:
                        break
            if time.monotonic() > limite:
                raise RuntimeError("llama-server no llegó a estar listo")
            time.sleep(0.2)
        threading.Thread(target=vigila, daemon=True).start()
        yield url
    finally:
        cerrando.set()
        hijo.stdin.close()                                  # es la señal: el vigilante para el servidor y sale
        if hijo.wait() < 0:                                 # lo han matado: no le ha dado tiempo
            recoge()


def _transcriptor(altavoz: Altavoz, ruta: str, idioma: str, nombres: list[str]):
    """Carga el modelo de dictado en el hilo de MLX y da la función que transcribe un turno."""
    from mlx_audio.stt.utils import load_model
    modelo = altavoz.haz(lambda: load_model(ruta))
    if str(getattr(getattr(modelo, "config", None), "model_type", "")).startswith("cohere"):
        # Pide el código del idioma, no admite nombres y «clean» quita muletillas: es una conversación, no un acta.
        opciones, nombres = {"language": idioma, "transcript_mode": "clean", "verbose": False}, []
    else:
        opciones = {"language": {"es": "Spanish", "en": "English", "zh": "Chinese"}.get(idioma), "verbose": False}
    if nombres:
        opciones["hotwords"] = nombres                     # modelos y programas: lo que un dictado general no espera oír
    altavoz.haz(lambda: modelo.generate(np.zeros(HZ_MICRO, np.float32), **opciones))
    return lambda respuesta: str(getattr(altavoz.haz(lambda: modelo.generate(respuesta.clip, **opciones)), "text", ""))


def _con_asistente(conf: dict, url: str, clave: str, altavoz: Altavoz, voz: str):
    """Sherry oye y es el modelo del Asistente: él conversa y usa sus herramientas con ella (`sherry_modelo`)."""
    # Sin darle los nombres que puede oír: medido, los pone donde no se han dicho («apaga Haru» → «apaga ComfyUI»).
    sherry = CerebroSherry(url, clave)
    aparte = {"role": "system", "content": "Transcribe literalmente lo que oyes."}   # decirle el idioma no mejora nada, medido
    modelo = ModeloHablado(url, clave, conf["clave_modelo"], puerto=conf["puerto_modelo"])

    def transcribe(respuesta: Respuesta) -> str:
        turno = mensaje_hablado(respuesta.clip)
        suelto = [aparte, turno]
        # El modelo que ha pedido permiso no puede ser quien diga, con esa conversación delante, que se lo han dado: ahí cita a ciegas.
        respuesta.sin_contexto = respuesta.tras_pregunta
        pedido = {"messages": suelto, "id_slot": HUECO_CITA} if respuesta.tras_pregunta else modelo.para_citar(turno, suelto)
        dicho = sherry.cita(pedido.pop("messages"), respuesta, **pedido)
        if dicho:
            modelo.recuerda(dicho, turno["content"], interrumpe=respuesta.interrumpe)
        return dicho
    try:
        sherry.cita([aparte, mensaje_hablado(np.zeros(HZ_MICRO // 2, np.float32))], Respuesta(altavoz.voz.ids), id_slot=1)

        def nueva() -> SesionHablada:
            sesion = SesionHablada(CerebroAsistente(transcribe), altavoz, sistema="", voz=voz)
            modelo.atiende(sesion)
            return sesion
        yield nueva
    finally:
        modelo.cerrar()


@contextlib.contextmanager
def abrir(conf: dict):
    """Carga lo que haga falta según quién contesta y da la fábrica de sesiones."""
    from .sherry_voz import Voz
    idioma = conf.get("idioma") if conf.get("idioma") in INSTRUCCIONES else "es"
    voz = conf.get("voz") or VOZ

    def abrir_altavoz():
        return Altavoz(lambda: Voz(conf["modelo"], bits=int(conf.get("bits") or 8)))

    if conf.get("dictado"):
        altavoz = abrir_altavoz()
        cerebro = CerebroAsistente(_transcriptor(altavoz, conf["dictado"], idioma, conf.get("nombres") or []))
        yield lambda: SesionHablada(cerebro, altavoz, sistema="", voz=voz)
        return
    clave = secrets.token_urlsafe(32)
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        puerto = s.getsockname()[1]
    with servidor(conf, clave, puerto) as url:
        altavoz = abrir_altavoz()
        if conf.get("puerto_modelo"):
            yield from _con_asistente(conf, url, clave, altavoz, voz)
            return
        sistema = "\n".join(p for p in (INSTRUCCIONES[idioma], conf.get("sistema")) if p)
        cerebro = CerebroSherry(url, clave)
        previa = Respuesta(altavoz.voz.ids)
        cerebro.escribe([{"role": "system", "content": sistema}, mensaje_hablado(np.zeros(HZ_MICRO // 2, np.float32))], previa)
        if previa.error:
            raise RuntimeError(previa.error)
        yield lambda: SesionHablada(cerebro, altavoz, sistema=sistema, voz=voz)
