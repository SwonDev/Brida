"""La sesión de Fish Realtime1-Mini con la forma de la de Haru: `start`, `feed`, `frames_ready` y `step`.

Corre dentro de `haru_servicio_ejecutor`, con el Python de mlx-audio. `FishSession` trae los turnos, el pensamiento y la
síntesis; aquí se adapta a un WebSocket donde el micrófono marca el paso: por cada trama de entrada sale otra de la misma
duración, con voz o con silencio. Entre una y otra se avanza lo que quepa del trabajo pendiente.

- Entrada: 24 kHz del protocolo a los 16 kHz que escuchan el Thinker y el ATD.
- Salida: la frecuencia nativa de S2 Pro (44,1 kHz) a los 24 kHz del protocolo.
- El texto de cada frase sale con su primera trama, así que el filtro de contenido lo ve antes que el audio.
"""
from __future__ import annotations

import collections
import contextlib
import math
import os
import time

import numpy as np

HZ_PROTOCOLO = 24000
HZ_MICRO = 16000
MUESTRAS_TRAMA = 3200
TRAMA_S = MUESTRAS_TRAMA / HZ_PROTOCOLO
COLCHON_S = 0.2           # voz preparada antes de empezar a sonar: la app añade el suyo
PARTE_DE_TRABAJO = 0.7    # del tiempo de una trama; el resto queda para recibir y enviar
SEMILLA = 0

Trama = collections.namedtuple("Trama", "audio text done", defaults=(False,))


class Remuestreo:
    """Cambia la frecuencia de un audio que llega a trozos, sin saltos entre ellos (filtro sinc con ventana)."""

    def __init__(self, origen: int, destino: int, vecinas: int = 16):
        comun = math.gcd(origen, destino)
        self.sube, self.baja = destino // comun, origen // comun
        corte = min(1.0, self.sube / self.baja)
        medio = math.ceil(vecinas / corte)
        self.largo = 2 * medio
        # Un filtro por cada posición posible de la muestra de salida entre dos de entrada.
        distancia = np.arange(self.largo)[None, :] - (medio - 1) - np.arange(self.sube)[:, None] / self.sube
        ventana = np.cos(np.pi * np.clip(distancia / (2 * medio), -0.5, 0.5)) ** 2
        filtros = corte * np.sinc(corte * distancia) * ventana
        self.filtros = (filtros / filtros.sum(axis=1, keepdims=True)).astype(np.float32)
        self.resto = np.zeros(self.largo - 1, np.float32)
        self.fase = 0

    def __call__(self, audio) -> np.ndarray:
        self.resto = np.concatenate((self.resto, np.asarray(audio, np.float32)))
        disponibles = len(self.resto) - self.largo + 1
        cuantas = max(0, -((self.fase - disponibles * self.sube) // self.baja))
        pasos = self.fase + np.arange(cuantas) * self.baja
        inicios, fases = pasos // self.sube, pasos % self.sube
        salida = (self.resto[inicios[:, None] + np.arange(self.largo)] * self.filtros[fases]).sum(axis=1)
        self.fase += cuantas * self.baja
        usadas = min(self.fase // self.sube, disponibles)
        self.resto, self.fase = self.resto[usadas:], self.fase - usadas * self.sube
        return salida.astype(np.float32)


class Altavoz:
    """El destino que espera `FishSession`. Una respuesta anticipada no suena hasta que se confirma el turno."""

    def __init__(self, hz: int):
        self.hz = hz
        self.reset()

    def reset(self) -> int:
        """Vacía lo pendiente y dice cuántas muestras de la respuesta llegaron a salir."""
        salieron = getattr(self, "entregadas", 0)
        self.trozos, self.pendientes = collections.deque(), 0
        self.frases = collections.deque()
        self.entregadas = 0
        self.committed = self.sealed = self.sonando = False
        return salieron

    def commit(self) -> None:
        self.committed = True

    def seal(self) -> None:
        self.sealed = True

    def enqueue(self, audio) -> None:
        muestras = np.asarray(audio, np.float32).reshape(-1)
        self.trozos.append(muestras)
        self.pendientes += len(muestras)

    def anunciar(self, frase: str) -> None:
        """La frase cuyo audio empieza donde acaba lo encolado."""
        self.frases.append((self.written, frase))

    @property
    def written(self) -> int:
        return self.entregadas + self.pendientes

    @property
    def buffered(self) -> bool:
        return self.pendientes >= 3 * self.hz // 4

    @property
    def drained(self) -> bool:
        return not self.pendientes

    def tomar(self, cuantas: int) -> tuple[np.ndarray, str]:
        """Las siguientes muestras, completadas con silencio, y el texto de las frases que empiezan en ellas."""
        trama = np.zeros(cuantas, np.float32)
        if not self.sonando:
            self.sonando = self.committed and self.pendientes > 0 \
                and (self.sealed or self.pendientes >= COLCHON_S * self.hz)
        if not self.sonando:
            return trama, ""
        puestas = 0
        while self.trozos and puestas < cuantas:
            trozo = self.trozos.popleft()
            caben = min(len(trozo), cuantas - puestas)
            trama[puestas:puestas + caben] = trozo[:caben]
            if caben < len(trozo):
                self.trozos.appendleft(trozo[caben:])
            puestas += caben
        self.pendientes -= puestas
        self.entregadas += puestas
        if puestas < cuantas:   # se quedó sin voz: vuelve a esperar el colchón en vez de sonar a trozos
            self.sonando = False
        texto = ""
        while self.frases and self.frases[0][0] < self.entregadas:
            # Cada frase llega entera: el espacio final cierra su última palabra para la comprobación de contenido.
            texto += self.frases.popleft()[1].strip() + " "
        return trama, texto


class SesionFish:
    frame_samples = MUESTRAS_TRAMA

    def __init__(self, crear, hz_voz: int, reloj=time.monotonic):
        """`crear(altavoz)` devuelve la `FishSession` de esta conversación."""
        self.altavoz, self.reloj = Altavoz(hz_voz), reloj
        self.a_micro, self.a_protocolo = Remuestreo(HZ_PROTOCOLO, HZ_MICRO), Remuestreo(hz_voz, HZ_PROTOCOLO)
        self.muestras_voz = MUESTRAS_TRAMA * hz_voz // HZ_PROTOCOLO
        self.micro, self.salida = np.zeros(0, np.float32), np.zeros(0, np.float32)
        self.recibidas, self.voz = 0, None
        self.sesion = crear(self.altavoz)

    def start(self) -> Trama:
        return Trama(np.zeros(MUESTRAS_TRAMA, np.float32), "")

    def feed(self, audio) -> None:
        self.recibidas += len(audio)
        self.micro = np.concatenate((self.micro, self.a_micro(audio)))

    @property
    def frames_ready(self) -> bool:
        return self.recibidas >= MUESTRAS_TRAMA

    def step(self) -> Trama:
        self.recibidas -= MUESTRAS_TRAMA
        limite = self.reloj() + (0.0 if self.frames_ready else TRAMA_S * PARTE_DE_TRABAJO)
        # `FishSession` escribe en la salida estándar lo que se dijo: no debe quedar en el registro del servicio.
        with open(os.devnull, "w", encoding="utf-8") as nada, contextlib.redirect_stdout(nada):
            paquete = self.sesion.atd.samples_needed
            while len(self.micro) >= paquete:
                self.sesion.feed(self.micro[:paquete])
                self.micro = self.micro[paquete:]
                paquete = self.sesion.atd.samples_needed
            while self.sesion.advance():
                self._anunciar_frase()
                if self.reloj() >= limite:
                    break
        audio, texto = self.altavoz.tomar(self.muestras_voz)
        self.salida = np.concatenate((self.salida, self.a_protocolo(audio)))
        trama, self.salida = self.salida[:MUESTRAS_TRAMA], self.salida[MUESTRAS_TRAMA:]
        return Trama(trama, texto)

    def _anunciar_frase(self) -> None:
        if self.sesion.speech is not None and self.sesion.speech is not self.voz:
            self.altavoz.anunciar(self.sesion.current_phrase)
        self.voz = self.sesion.speech

    def close(self) -> None:
        self.sesion.close()


@contextlib.contextmanager
def abrir(conf: dict):
    """Carga los tres modelos, los calienta y da la fábrica de sesiones. Todo ocurre en el mismo hilo, como pide MLX."""
    from mlx_audio.lm.generate import wired_limit
    from mlx_audio.sts.fish_realtime import DEFAULT_PROMPT, FishSession, load_components
    from mlx_audio.utils import load_audio

    pensador, turnos, voz = load_components(conf["modelo"], conf["atd"], conf["voz"], thinker_bits=int(conf["bits"]))
    referencia = load_audio(conf["referencia"], sample_rate=voz.sample_rate)
    # Las instrucciones de la persona se suman a las del modelo, que evitan cifras y marcas que no se pueden decir.
    instrucciones = "\n".join(p for p in (DEFAULT_PROMPT, conf.get("sistema")) if p)

    def crear(altavoz):
        return FishSession(pensador, turnos, voz, altavoz, system_prompt=instrucciones, ref_audio=referencia,
                           ref_text=conf["texto_referencia"], seed=SEMILLA)

    with wired_limit(pensador):
        crear(Altavoz(voz.sample_rate)).warmup()
        yield lambda: SesionFish(crear, voz.sample_rate)
