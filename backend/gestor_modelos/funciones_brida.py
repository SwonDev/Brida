"""Qué modelos usan las funciones de Brida, para qué y si está entero lo que usan de cada uno.

Hablar con el Asistente, dictar, buscar por significado o decidir con Laya cargan modelos que la persona no enciende a mano. No están en
el catálogo ni en ninguna configuración, así que sin mirar aquí parecen de nadie. Lo dice el registro de motores: la lista
cerrada de pesos de cada uno, el modelo de un servicio y las piezas que lleva dentro. Un motor que la persona ha desinstalado
ya no usa nada; uno que aún no está, o que se está reparando, sí: borrar su modelo obligaría a descargarlo otra vez.

De un repositorio se puede usar solo una parte. SherryOmni publica entero el modelo con el que piensa, y Brida usa el Qwen4 que ya
tiene la persona: lo que hay que tener es lo que nombra la lista, no todo lo publicado.
"""
from __future__ import annotations

import os
import re
from dataclasses import dataclass

from . import idioma, motores, pesos_presentes

# Papel de unos pesos → la función que los usa. Los demás se dicen por el nombre de su motor.
_POR_PAPEL = {**dict.fromkeys(("sherry-voz", "sherry-oido", "sherry-qwen4"), "asistente"),
              **dict.fromkeys(("fish-thinker", "fish-atd", "fish-voz", "haru"), "conversacion"),
              "tts": "voz", "dictado": "dictado", "parakeet": "dictado", "descripcion": "describir"}
# Otros que hacen el mismo papel si la persona ya los tiene (`voz_eleccion.FAMILIAS`). No se descargan ni se echan en falta.
_TAMBIEN_VALEN = {"dictado": ("mlx-community/qwen3-asr-1.7b-8bit", "mlx-community/voxtral-mini-4b-realtime-2602-fp16")}
_POR_MODALIDAD = {"embeddings": "busqueda"}
_DE_PESOS = re.compile(r"\.(safetensors|gguf|bin|npz|pt|pth|ckpt|onnx)\Z", re.I)


@dataclass(frozen=True)
class Uso:
    motor: str
    funcion: str                  # `asistente`, `dictado`… o `motor` si solo se sabe de qué motor es
    modalidad: str | None = None
    bloque: dict | None = None    # la lista cerrada de archivos, si la hay
    nombre: str | None = None     # el del servicio que lo lleva dentro

    def frase(self) -> str:
        if self.nombre:
            return self.nombre
        nombre = (motores.registro().get(self.motor) or {}).get("nombre") or self.motor
        return idioma.texto(f"funcion_{self.funcion}", motor=nombre)


def _de_un_motor(ident: str, spec: dict) -> list[tuple[str, Uso]]:
    propia = next(iter(spec.get("modalidades") or []), None)
    conocidos = {str(c.get("repo")).lower(): c.get("modalidad") for c in spec.get("modelos_conocidos") or [] if isinstance(c, dict)}
    salida = []
    for bloque in spec.get("pesos") or []:
        if isinstance(bloque, dict) and bloque.get("repo"):
            repo = str(bloque["repo"]).lower()
            papel = str(bloque.get("papel"))
            salida.append((repo, Uso(ident, _POR_PAPEL.get(papel, "motor"), conocidos.get(repo), bloque)))
            salida += [(otro, Uso(ident, _POR_PAPEL[papel])) for otro in _TAMBIEN_VALEN.get(papel, ())]
    if isinstance(modelo := spec.get("modelo"), dict):
        for campo in ("repo", "pesos", "pesos_bf16"):
            if isinstance(repo := modelo.get(campo), str) and repo.count("/") == 1:
                salida.append((repo.lower(), Uso(ident, _POR_MODALIDAD.get(str(propia), "motor"), propia)))
    if isinstance(piezas := spec.get("piezas"), dict):
        salida += [(str(repo).lower(), Uso(ident, "pieza", propia, nombre=piezas["de"])) for repo in piezas.get("repos") or []]
    return salida


def todos() -> dict[str, list[Uso]]:
    """{repositorio en minúsculas: quién lo usa}, de los motores que la persona no ha desinstalado."""
    res: dict[str, list[Uso]] = {}
    for ident, spec in motores.registro().items():
        if isinstance(spec, dict) and not spec.get("desinstalado"):
            for repo, uso in _de_un_motor(ident, spec):
                res.setdefault(repo, []).append(uso)
    return res


def de(repo: str) -> list[Uso]:
    return todos().get(str(repo).lower(), [])


def frases(repo: str) -> list[str]:
    """Quién usa ese modelo, con palabras y sin repetir."""
    return list(dict.fromkeys(uso.frase() for uso in de(repo)))


def funcion(repo: str) -> str | None:
    """La función que lo usa, si es una que la persona reconoce: `asistente`, `dictado`, `describir`…"""
    return next((u.funcion for u in de(repo) if u.funcion not in ("motor", "pieza")), None)


def modalidad(repo: str) -> tuple[str | None, str | None]:
    """(la que declara la función que lo usa, la del motor del que es pieza)."""
    usos = de(repo)
    return (next((u.modalidad for u in usos if u.modalidad and u.funcion != "pieza"), None),
            next((u.modalidad for u in usos if u.modalidad and u.funcion == "pieza"), None))


def en_uso_ahora(repo: str) -> bool:
    """Si alguna función que lo usa se puede usar ya: su motor está instalado."""
    return any(motores.instalado(u.motor) for u in de(repo))


def _empezado(bloque: dict) -> bool:
    """Si hay alguno de sus archivos de pesos, aunque sea a medias. La configuración la comparten todos y no dice nada."""
    from . import bibliotecas
    copia = bibliotecas.snapshot(bloque["repo"], bloque["commit"])
    return any(os.path.lexists(os.path.join(copia, *a["ruta"].split("/"))) for a in bloque["archivos"] if _DE_PESOS.search(a["ruta"]))


def completo(repo: str) -> bool:
    """Si está entero lo que Brida usa de ese repositorio, aunque publique más. Con algo empezado y sin acabar, no. Lo que solo
    `acompana_a` otros pesos no basta."""
    bloques = [u.bloque for u in de(repo) if u.bloque]
    enteros = [b for b in bloques if pesos_presentes.del_bloque(b)]
    return any(not b.get("acompana_a") for b in enteros) and not any(_empezado(b) for b in bloques if b not in enteros)


# Repositorio → la descarga conjunta que completa la función, para ofrecer lo que falta y nada más.
_LOTES = {"asistente": "sherry-voz"}


def situacion(repo: str) -> dict | None:
    """Cómo está la función que se sirve de ese modelo, si Brida sabe completarla sola: qué motor le falta, qué más hay que
    descargar y con qué lote. `None` si nadie lo usa así."""
    from . import cantidades, lotes, sherry_conversacion
    uso = next((u for u in de(repo) if u.funcion in _LOTES and (u.bloque or {}).get("papel") != sherry_conversacion.QWEN4), None)
    if uso is None:
        return None
    lote, codigo = _LOTES[uso.funcion], idioma.resolver()
    d, entera = lotes.describir(lote), sherry_conversacion.cabe_entera()
    con_qwen4 = entera and bool(sherry_conversacion.qwen4())
    registro = motores.registro()
    faltan = [str(registro[m].get("nombre") or m) for m in (sherry_conversacion.MOTOR, *([sherry_conversacion.MOTOR_OIDO] if con_qwen4 else []))
              if not motores.instalado(m)]
    faltan += [f"{_visible(p['repo'])} ({cantidades.disco(p['bytes'], codigo)})" for p in d["faltan"] if p["repo"].lower() != repo.lower()]
    mejor = None
    if entera and not con_qwen4:
        qwen4 = next((p for p in lotes.describir(lotes.SHERRY_ENTERA)["faltan"] if p["repo"].lower() != repo.lower()), None)
        mejor = qwen4 and idioma.texto("funcion_mejor_con", modelo=_visible(qwen4["repo"]), tamano=cantidades.disco(qwen4["bytes"], codigo))
    completa = not faltan and not d["faltan"] and not d["motor_falta"]
    return {"funcion": uso.frase(), "motor_falta": d["motor_falta"], "mejor": mejor, "faltan": faltan,
            "lote": lote if not completa else lotes.SHERRY_ENTERA if mejor else None}


def _visible(repo: str) -> str:
    from . import nombres_modelo
    return nombres_modelo.visible(repo.rsplit("/", 1)[-1])
