"""Construir un objeto 3D por piezas con un modelo de lenguaje, revisando el resultado contra lo pedido.

El bucle es de Brida, no del modelo: compila lo que escribe, comprueba que cada pieza está cerrada, hace que corrija lo que
no compila, le enseña las vistas junto a la referencia, le pide los cambios y compara cada versión con la mejor sin decirle
cuál es cuál. Se queda siempre con la mejor, nunca con la última, y para por tope de vueltas, por tiempo, porque ya no
mejora o porque lo pide la persona.

No sabe de trabajos ni de redes: recibe el taller, una función para hablar con el modelo y otra para avisar.
"""
from __future__ import annotations

import base64
import os
import re
import time
from collections.abc import Callable
from dataclasses import dataclass, field

from . import guion_piezas
from .generar_reglas import Cancelado
from .taller_sculta import Compilado, FalloTaller, Flotante, Taller

VUELTAS, MINUTOS = 5, 8
SIN_MEJORAR = 2          # intentos seguidos que no mejoran, el segundo pensado más a fondo: se da por terminado
REPARACIONES = 2         # arreglos solo de texto antes de seguir sin las piezas que no compilan
TOPE_GUION, TOPE_JUICIO = 16000, 3000
VIVO_CADA_S = 1.5

SISTEMA = """Modelas objetos en 3D escribiendo un guion en el lenguaje Sculta-Pipe. Brida compila el guion, comprueba que cada pieza está cerrada y te enseña el resultado para que lo mejores.

Cómo trabajar:
- Piensa el objeto por piezas reales. Cada una lleva su nombre, su forma y su material, con color, metal y rugosidad. Los colores son RGB lineal de 0 a 1.
- El eje Z va hacia arriba y el objeto se apoya en z=0. El frente mira hacia -Y. Trabaja en metros, con un tamaño total de entre 1 y 5.
- Declara primero las medidas principales como variables y calcula con ellas las posiciones: así las piezas se tocan. Mete cada pieza un poco (0.01) en la que la sostiene, para que nada flote.
- Usa revolve para los cuerpos de revolución, extrude2d para los perfiles, tube([a, b], r=…) para las barras inclinadas y at=[…] o listas por comprensión para lo que se repite. Suaviza con bevel las aristas a la vista.
- at=(x, y, z) coloca el centro de la pieza, no su base. Para apoyarla, z0=: una torre de radio 0.3 y alto 2 sobre z=0.1 es cyl(0.3, 2, at=(x, y, 0), z0=0.1).
- Todo nace de pie, alrededor de Z: un cyl se tumba con axis=x o axis=y; cone, torus y revolve, con rot(0, 90, 0) hacia X o rot(90, 0, 0) hacia Y. La rueda de un vehículo que mira a -Y gira alrededor de X.
- box, cyl y cone nacen centrados en el origen, y rot gira alrededor de él. Una pieza inclinada que sale de otra (un pico, una pata, una rama) se gira desde su base con z0=0: cone(0.1, 0.05, 1, z0=0) | rot(40, 0, 0) | move(0, -0.3, 0.5) sale de ese punto y sube hacia el frente. Lo que va en su punta se hace igual, con z0=1 y el mismo rot y move.
- rot gira en grados; sin, cos y tan van en radianes: con un ángulo en grados, sin(a * pi / 180).
- El material se escribe entero en cada pieza, al final: | mat("piedra", color=(0.5, 0.5, 0.45), roughness=0.9). Si se repite, haz una función, def piedra(p) = p | mat("piedra", color=(0.5, 0.5, 0.45), roughness=0.9), y úsala así: muro = piedra(box(2, 0.2, 1, z0=0)).
- Toda pieza lleva nombre. Las que empiezan por «_» son auxiliares: sirven para cortar o juntar y no salen en el resultado. Las demás salen todas, así que no las juntes al final.
- No es Python: no hay bucles «for» ni «if» de varias líneas, ni «+=». Lo que se repite va en una lista por comprensión, dentro de union([…]). No uses inst.
- No escribas comentarios ni inventes funciones: usa solo las de esta referencia.

Referencia del lenguaje:
"""
ESCRIBE = "Escribe el guion completo en un solo bloque de código."
SOLO_CAMBIOS = ("en un solo bloque de código, escribe SOLO las sentencias que cambian o que añades, completas y con su nombre; las "
                "demás se conservan. Para quitar una pieza escribe del(\"nombre\").")


class Parada(Exception):
    """La persona se queda con lo que hay."""


class NadaQueEnsenar(RuntimeError):
    """El modelo no llegó a escribir ni una pieza que compile."""


class CambioSinHacer(RuntimeError):
    """El modelo no supo hacer el cambio: lo que hay es lo que ya había."""


@dataclass
class Version:
    numero: int
    archivo: str                      # el nombre base de sus archivos, relativo a la carpeta del trabajo
    compilado: Compilado
    segundos: float = 0.0
    cambios: list[str] = field(default_factory=list)
    gana: bool = False


@dataclass
class Construccion:
    mejor: Version
    versiones: list[Version]
    motivo: str                       # vueltas, tiempo, no_mejora, conforme, parada o fallo
    vueltas: int
    segundos: float


def _imagen(ruta: str) -> dict:
    tipo = {".jpg": "jpeg", ".jpeg": "jpeg", ".webp": "webp"}.get(os.path.splitext(ruta)[1].lower(), "png")
    with open(ruta, "rb") as f:
        return {"type": "image_url", "image_url": {"url": f"data:image/{tipo};base64,{base64.b64encode(f.read()).decode()}"}}


def _texto(t: str) -> dict:
    return {"type": "text", "text": t}


def _flotan(f: Flotante) -> str:
    que = f"- De {f.piezas[0]}, {f.trozos[0]} de sus {f.trozos[1]} trozos flotan en el aire" if f.trozos \
        else f"- Flotan en el aire: {', '.join(f.piezas[:8])}"
    if not any(f.mover):
        return f"{que}. Quedan junto a {f.cercana} sin llegar a tocarla: colócalos encima o pegados a lo que los sostiene"
    return (f"{que}. Lo más cercano que los puede sostener es {f.cercana}: llegan a tocarla si los mueves "
            f"({', '.join(f'{x:g}' for x in f.mover)}), o si alargas hasta ellos lo que debería sujetarlos")


def _medidas(c: Compilado) -> str:
    """El objeto contado con números, para un modelo que no ve imágenes."""
    def punto(v):
        return "(" + ", ".join(f"{x:.2f}" for x in v) + ")"
    return "\n".join(f"- {n}: de {punto(p['bbox_min'])} a {punto(p['bbox_max'])}" for n, p in list(c.piezas.items())[:120])


class Constructor:
    def __init__(self, taller: Taller, hablar: Callable[..., str], *, encargo: str, referencias=(), ve: bool = True,
                 idioma: str = "español", vueltas: int = VUELTAS, minutos: float = MINUTOS, cambio: str = "", partida: str = "",
                 avisar: Callable[..., None] = lambda *_, **__: None, reloj=time.monotonic):
        self.taller, self.hablar, self.avisar, self.reloj = taller, hablar, avisar, reloj
        self.encargo, self.cambio, self.partida = encargo.strip(), cambio.strip(), partida.strip()
        self.referencias, self.ve = list(referencias) if ve else [], ve
        self.idioma, self.vueltas, self.minutos = idioma, vueltas, minutos
        self.inicio = reloj()
        self.versiones: list[Version] = []
        self.mejor: Version | None = None
        self.vuelta = 0      # las de revisión que lleva: no es el número de versión, que cuenta también la de partida
        self._vivo = 0.0

    # ── Lo que se le dice al modelo ─────────────────────────────────────────────────────────────────────────────
    def _pedido(self) -> list[dict]:
        partes = [_texto("Encargo: " + (self.encargo or "construye el objeto principal de la imagen, entero y solo él."))]
        if self.referencias:
            varias = len(self.referencias) > 1
            partes += [_texto(("Imágenes de referencia, todas del mismo objeto" if varias else "Imagen de referencia")
                              + ". Copia sus proporciones, sus colores y sus detalles. El fondo no se construye, salvo que el encargo lo "
                              "pida: ni la pared, ni el suelo, ni lo que rodea al objeto.")]
            partes += [_imagen(r) for r in self.referencias]
        if self.cambio:
            partes += [_texto("La persona ya tenía el objeto construido y ha pedido este cambio, que manda sobre lo anterior: " + self.cambio)]
        return partes

    def _estado(self, v: Version) -> list[dict]:
        partes = [_texto(f"Guion actual:\n```\n{v.compilado.guion}\n```")]
        if self.ve:
            partes += [_texto("Así se ve ahora (F de frente, R desde la derecha, T desde arriba, ISO en perspectiva):"),
                       _imagen(self._ruta(v, ".png"))]
        else:
            partes += [_texto("Dónde está cada pieza, de una esquina a la opuesta:\n" + _medidas(v.compilado))]
        problemas = [f"- No compila y falta en el resultado: {s}\n  Error: {e}" for s, e in v.compilado.raices]
        problemas += [_flotan(f) for f in v.compilado.flotan[:6]]
        problemas += [f"- {a}" for a in v.compilado.avisos[:5]]
        if problemas:
            partes += [_texto("Problemas que ha encontrado Brida:\n" + "\n".join(problemas))]
        return partes

    def _ruta(self, v: Version, extension: str) -> str:
        return os.path.join(self.taller.carpeta, v.archivo + extension)

    def _pedir(self, partes: list[dict], fase: str, *, vivo: bool = False, sobre: str = "", esfuerzo: str = "low") -> str:
        self.avisar("fase", fase=fase, vuelta=self.vuelta)

        def al_texto(texto: str) -> None:
            if self.reloj() - self._vivo < VIVO_CADA_S:
                return
            parcial = guion_piezas.de_respuesta(texto, a_medias=True)
            if parcial:
                self._ensenar(guion_piezas.unir(sobre, parcial) if sobre else parcial)
        return self.hablar([{"role": "system", "content": self.sistema}, {"role": "user", "content": partes}],
                           esfuerzo=esfuerzo, tope=TOPE_GUION, al_texto=al_texto if vivo else None)

    def _ensenar(self, guion: str) -> None:
        """Lo que lleva escrito, compilado al vuelo para que la persona lo vea crecer. Si algo falla, solo se deja de ver."""
        try:
            c = self.taller.compilar(guion, "vivo", vistas=False)
        except FalloTaller:
            c = None
        if c and c.sirve and self.taller.miniatura("vivo", c.piezas, "vivo-siguiente.png"):
            os.replace(os.path.join(self.taller.carpeta, "vivo-siguiente.png"), os.path.join(self.taller.carpeta, "vivo.png"))
            self.avisar("vivo", imagen="vivo.png", piezas=len(c.piezas))
        self._vivo = self.reloj()

    # ── Una versión ─────────────────────────────────────────────────────────────────────────────────────────────
    def _version(self, guion: str, respuesta: str = "") -> Version:
        """Compila el guion y, si algo no compila, le pide al modelo que arregle solo eso."""
        n = len(self.versiones)
        archivo = f"version-{n:02d}"
        self.avisar("fase", fase="compilando", vuelta=self.vuelta)
        c = self.taller.compilar(guion, archivo)
        for _ in range(REPARACIONES):
            if not c.apartadas or self._sin_tiempo():
                break
            fallos = "\n".join(f"{s}\nError: {e}\n" for s, e in c.raices[:8])
            arreglo = guion_piezas.de_respuesta(self._pedir(   # el error ya dice qué pasa: pensarlo mucho agota el tope sin contestar
                [_texto(f"Guion:\n```\n{c.completo}\n```\nEstas sentencias no compilan:\n{fallos}\nCorrige la causa y, {SOLO_CAMBIOS} "
                        "No expliques nada.")], "corrigiendo", esfuerzo="none"))
            if not arreglo:
                break
            otro = self.taller.compilar(guion_piezas.unir(c.completo, arreglo), archivo)
            if (len(otro.apartadas), -len(otro.piezas)) >= (len(c.apartadas), -len(c.piezas)):
                self.taller.compilar(c.completo, archivo)   # el arreglo no arregla: vuelven los archivos de antes
                break
            c = otro
        v = Version(n, archivo, c, round(self.reloj() - self.inicio, 1), guion_piezas.explicacion(respuesta))
        self.versiones.append(v)
        return v

    def _elegir(self, v: Version) -> None:
        self.mejor, v.gana = v, True

    def _publicar(self, v: Version) -> None:
        if v.compilado.sirve:
            self.taller.miniatura(v.archivo, v.compilado.piezas)
        self.avisar("version", version=v, mejor=self.mejor)

    def _sin_tiempo(self) -> bool:
        return self.reloj() - self.inicio >= self.minutos * 60

    def _supera(self, v: Version) -> bool:
        """¿Es mejor que la mejor? El modelo las compara dos veces, con el orden cambiado, sin saber cuál es la nueva."""
        m = self.mejor
        if m is None or not v.compilado.sirve:
            return v.compilado.sirve
        nueva, vieja = v.compilado, m.compilado
        limpieza = (len(vieja.apartadas) + len(vieja.sueltas)) - (len(nueva.apartadas) + len(nueva.sueltas))
        if not self.ve:   # sin ojos no hay a quién preguntar: vale si no pierde piezas ni estropea nada
            return limpieza >= 0 and len(nueva.piezas) >= len(vieja.piezas)
        self.avisar("fase", fase="comparando", vuelta=self.vuelta)
        votos = 0
        for a, b, letra in ((m, v, "B"), (v, m, "A")):
            r = self.hablar([{"role": "user", "content": [
                *self._pedido(), _texto("Resultado A:"), _imagen(self._ruta(a, ".png")), _texto("Resultado B:"), _imagen(self._ruta(b, ".png")),
                _texto("¿Cuál se parece más a lo pedido y está más completo y mejor hecho? Responde solo con la letra A o B.")]}],
                esfuerzo="none", tope=TOPE_JUICIO, al_texto=None)
            dicho = re.findall(r"\b([AB])\b", re.sub(r"(?s)\A.*</think>", "", r))
            votos += 0 if not dicho else 1 if dicho[-1] == letra else -1
        return votos > 0 or votos == 0 and limpieza > 0

    # ── El bucle ────────────────────────────────────────────────────────────────────────────────────────────────
    def construir(self) -> Construccion:
        self.sistema = SISTEMA + self.taller.referencia()
        try:
            motivo = self._bucle()
        except Parada:
            motivo = "parada"
        except Cancelado:
            raise
        except RuntimeError:   # se apagó el modelo o falló el programa: lo que ya estaba hecho se queda
            if self.mejor is None or self.partida and self.mejor.numero == 0:
                raise
            motivo = "fallo"
        if self.mejor is None:
            raise NadaQueEnsenar(motivo)
        if self.partida and self.mejor.numero == 0:
            raise CambioSinHacer(motivo)
        return Construccion(self.mejor, self.versiones, motivo, self.vuelta, round(self.reloj() - self.inicio, 1))

    def _bucle(self) -> str:
        if self.partida:
            v = self._version(self.partida)
            if v.compilado.sirve:
                self._elegir(v)
            self._publicar(v)
            pedido = [*self._pedido(), *self._estado(v),
                      _texto(f"Haz el cambio que pide la persona y conserva todo lo demás. {SOLO_CAMBIOS[0].upper()}{SOLO_CAMBIOS[1:]}")]
            r = self._pedir(pedido, "escribiendo", vivo=True, sobre=v.compilado.guion)
            if not guion_piezas.de_respuesta(r) and not self._sin_tiempo():
                r = self._pedir(pedido, "escribiendo", vivo=True, sobre=v.compilado.guion, esfuerzo="none")
            if not guion_piezas.de_respuesta(r):
                return "conforme"
            antes = v.compilado.guion
            v = self._version(guion_piezas.unir(antes, guion_piezas.de_respuesta(r)), r)
            if v.compilado.sirve and v.compilado.guion == antes:   # ha escrito lo mismo que había
                self.versiones.pop()
                return "conforme"
        else:
            r = self._pedir([*self._pedido(), _texto(ESCRIBE)], "escribiendo", vivo=True)
            v = self._version(guion_piezas.de_respuesta(r))
            if not v.compilado.sirve and not self._sin_tiempo():   # suele ser que se quedó pensando hasta agotar el tope
                r = self._pedir([*self._pedido(), _texto(ESCRIBE)], "escribiendo", vivo=True, esfuerzo="none")
                v = self._version(guion_piezas.de_respuesta(r))
        if v.compilado.sirve:
            self._elegir(v)
        self._publicar(v)
        if self.mejor is None:
            return "conforme"
        peores = 0
        for _ in range(self.vueltas):
            if self._sin_tiempo():
                return "tiempo"
            if peores >= SIN_MEJORAR:
                return "no_mejora"
            self.vuelta += 1
            base = self.mejor
            descartado = [_texto("Tu intento anterior quedó peor que este y se ha descartado: prueba con otros cambios.")] if peores else []
            r = self._pedir([*self._pedido(), *self._estado(base), *descartado, _texto(
                f"Compara el resultado con {'la referencia, vista a vista' if self.referencias else 'el encargo, vista a vista' if self.ve else 'el encargo'}: "
                "proporciones, piezas que faltan, piezas que flotan, colores y detalles. Escribe hasta cinco defectos, uno por línea, del más grave al menos, "
                f"en {self.idioma}, con frases cortas y sencillas sobre lo que se ve en el objeto, para quien no sabe de 3D: sin letras de vistas, sin nombres del guion y sin hablar de código, mallas ni errores. Después, {SOLO_CAMBIOS} Si no hay nada que mejorar, no escribas código.")],
                "mirando", vivo=True, sobre=base.compilado.guion, esfuerzo="high" if peores else "low")   # si no acertó, que lo piense más
            cambios = guion_piezas.de_respuesta(r)
            if not cambios:
                if r.strip() and not base.compilado.flotan and not base.compilado.apartadas:
                    return "conforme"
                peores += 1   # se quedó pensando, o dice que está bien y Brida ha visto que no
                continue
            v = self._version(guion_piezas.unir(base.compilado.guion, cambios), r)
            if self._supera(v):
                self._elegir(v)
                peores = 0
            else:
                peores += 1
            self._publicar(v)
        return "vueltas"
