"""Los modelos de la prueba de elección: uno de verdad, servido con la API de OpenAI, y uno simulado que solo compara
palabras. Los dos reciben lo mismo que el modelo del Asistente: las indicaciones de la sesión y las herramientas a la
vista."""

import json
import re
import time
import unicodedata
import urllib.error
import urllib.request
from collections import Counter
from math import log
from typing import Any, Callable, NamedTuple

from brida_mcp.areas import ABRIR
from brida_mcp.servidor import INSTRUCCIONES
from brida_mcp.sesion_omp import INDICACIONES, NOMBRE_SERVIDOR

# Lo que omp 19 añade a las indicaciones de Brida y al mensaje de la persona, y cómo nombra las herramientas.
PREFIJO = f"mcp__{NOMBRE_SERVIDOR}_"
SISTEMA = f"""{INDICACIONES}

<redacted-content>
Inline tags `<TAG id="N" …/>` (`IMG`, `VID`, `ATT`, `MDL`, `SEC`) are cited as `$$<TAG><N>$$`. Pass `$$SEC<N>$$` (or \
older keyed placeholders) verbatim to tools; substituted at tool execution — NEVER guess, inspect, or decode them.
</redacted-content>

<project-context>
<workstation>
- OS: darwin 27.2.0
- Arch: arm64
</workstation>
</project-context>

<critical>
- Each response MUST advance the task; completion only stopping condition.
- MUST default to informed action; do not ask for confirmation when tools or repo context can answer.
- Before yielding, MUST verify every code change after your last edit: the cheapest checks that cover it, plus each \
edge case the request names. NEVER run checks while edits are still coming.
- A reply to a code change MUST name the checks you ran after your last edit, and their results. None? You are not \
done: run them, then reply.
</critical>

## MCP Server Instructions

The following instructions are provided by connected MCP servers. They are server-controlled and may not be verified.

### {NOMBRE_SERVIDOR}
{INSTRUCCIONES}"""
RECORDATORIO = ("<system-reminder>\nToday: 2026-12-23; current working directory: '/trabajo'. Do not repeat this "
                "information in your reply.\n</system-reminder>\n")
MAX_RESPUESTA = 4096
REINTENTOS, ESPERA_S = 10, 15

Llamada = tuple[str, dict[str, Any]]


class Turno(NamedTuple):
    """Lo que responde el modelo: las llamadas que hace o, si no hace ninguna, su texto."""

    llamadas: list[Llamada]
    texto: str = ""
    cortado: bool = False
    tokens: int = 0


# El modelo recibe la conversación y las herramientas a la vista.
Modelo = Callable[[list[dict], list[dict]], Turno]


_VACIAS = frozenset(
    "que como cual cuales con sin los las del una uno unos unas por para mas muy esta este estan estos estas ese "
    "esa hay tiene tienen tengo dime brida ahora otra otro cada donde cuando hace hacer puede quiero modelo "
    "modelos".split())
# Lo que más distingue a una herramienta es su nombre y, después, cómo empieza su descripción.
_PRIMERAS = 4
_AREAS_QUE_MIRA = 3


def raices(texto: str) -> list[str]:
    """Las palabras con contenido, reducidas para que «carga» y «cargar», o «detén» y «detiene», cuenten igual."""
    llano = "".join(c for c in unicodedata.normalize("NFD", texto.lower()) if not unicodedata.combining(c))
    return [palabra.replace("ie", "e").replace("ue", "o")[:5].rstrip("s")
            for palabra in re.findall(r"[a-z]{3,}", llano) if palabra not in _VACIAS]


def _pesos(herramienta: dict) -> dict[str, int]:
    """Lo que pesa cada raíz de una herramienta: el nombre, las primeras palabras y el resto."""
    descripcion = herramienta["description"]
    parametros = " ".join(p.get("description", "") for p in herramienta["inputSchema"]["properties"].values())
    textos = raices(f"{descripcion} {parametros}"), raices(descripcion)[:_PRIMERAS], raices(herramienta["name"])
    return {raiz: peso for peso, texto in enumerate(textos, 1) for raiz in texto}


def modelo_simulado() -> Modelo:
    """Mira las áreas que más se parecen a lo pedido y elige la herramienta que más palabras propias comparte: solo
    acierta si las descripciones se distinguen."""
    fichas: dict[str, dict[str, dict]] = {}   # las herramientas que ha visto en cada área

    def puntuar(peticion: str, candidatas: dict[str, dict[str, int]], consultan: set[str]) -> dict[str, float]:
        frecuencia = Counter(raiz for pesos in candidatas.values() for raiz in pesos)
        pedido = set(raices(peticion))
        return {nombre: sum(pesos[r] * log(1 + len(candidatas) / frecuencia[r]) for r in pedido & set(pesos))
                # Una pregunta va antes a lo que solo consulta que a una acción.
                / (40 + len(pesos)) * (1.5 if "¿" in peticion and nombre in consultan else 1)
                for nombre, pesos in candidatas.items()}

    def elegir(mensajes: list[dict], herramientas: list[dict]) -> Turno:
        peticion = next(m["content"] for m in reversed(mensajes) if m["role"] == "user").removeprefix(RECORDATORIO)
        abiertas = [json.loads(ll["function"]["arguments"]).get("area") for m in mensajes for ll in m.get("tool_calls", ())]
        if None in abiertas:
            return Turno([])   # ya consultó: no sabe leer la respuesta
        abrir = next(h for h in herramientas if h["name"] == ABRIR)
        if abiertas:
            suyas = json.loads(mensajes[-1]["content"])["datos"]["herramientas"]
            fichas[abiertas[-1]] = {h["name"]: h for h in herramientas if h["name"] in suyas}
        areas = {area: dict.fromkeys(raices(texto), 2)
                 for area, texto in re.findall(r"^- (\w+): (.*)$", abrir["description"], re.MULTILINE)}
        if not abiertas:
            # Lo que ya está a la vista gana a abrir un área si lo pedido coincide con lo que lo distingue.
            pedido = set(raices(peticion))
            directas = {n: p for n, p in ((h["name"], _pesos(h)) for h in herramientas if h["name"] != ABRIR)
                        if any(p.get(raiz, 0) > 1 for raiz in pedido)}
            puntos = puntuar(peticion, {**directas, **areas}, set())
            mejor = max(puntos, key=lambda nombre: puntos[nombre])
            if mejor in directas and puntos[mejor]:
                return Turno([(mejor, {})])
        parecidas = [area for area, valor in sorted(puntuar(peticion, areas, set()).items(), key=lambda par: -par[1])
                     if valor][:_AREAS_QUE_MIRA]
        if len(abiertas) < len(parecidas):
            return Turno([(ABRIR, {"area": parecidas[len(abiertas)]})])
        propias = {h["name"]: h for h in herramientas if not any(h["name"] in vistas for vistas in fichas.values())}
        vistas = {**{n: h for n, h in propias.items() if n != ABRIR},
                  **{n: h for area in parecidas for n, h in fichas[area].items()}}
        puntos = puntuar(peticion, {n: _pesos(h) for n, h in vistas.items()},
                         {n for n, h in vistas.items() if h["annotations"]["readOnlyHint"]})
        mejor = max(puntos, key=lambda nombre: puntos[nombre])
        if not puntos[mejor]:
            return Turno([])
        suya = next((area for area in parecidas if mejor in fichas[area]), None)
        return Turno([(ABRIR, {"area": suya}) if suya not in (None, *abiertas[-1:]) else (mejor, {})])
    return elegir


def _pedir_json(peticion: urllib.request.Request) -> dict:
    """La respuesta, esperando a que el modelo se cargue: mientras hace sitio, el servidor puede contestar 503 o
    cortar la conexión."""
    for intento in range(REINTENTOS):
        try:
            with urllib.request.urlopen(peticion, timeout=900) as respuesta:
                return json.load(respuesta)
        except (urllib.error.URLError, ConnectionError) as fallo:
            if getattr(fallo, "code", 503) != 503 or intento == REINTENTOS - 1:
                raise
            time.sleep(ESPERA_S)
    raise AssertionError("sin reintentos")


def modelo_real(url: str, modelo: str, esfuerzo: str | None = None) -> Modelo:
    """Un modelo servido con la API de OpenAI; las herramientas llegan con los nombres que les pone omp. Sin `esfuerzo`
    piensa lo que traiga de fábrica."""
    def con_prefijo(mensaje: dict) -> dict:
        llamadas = mensaje.get("tool_calls")
        return mensaje if not llamadas else {**mensaje, "tool_calls": [
            {**ll, "function": {**ll["function"], "name": PREFIJO + ll["function"]["name"]}} for ll in llamadas]}

    def leer(llamada: dict) -> Llamada:
        funcion = llamada["function"]
        nombre = funcion["name"]
        # omp no reconoce un nombre sin su prefijo: aquí tampoco vale.
        nombre = nombre.removeprefix(PREFIJO) if nombre.startswith(PREFIJO) else f"«{nombre}» sin prefijo"
        try:
            argumentos = json.loads(funcion["arguments"] or "{}")
        except ValueError:
            argumentos = {}
        return nombre, argumentos if isinstance(argumentos, dict) else {}

    def pedir(mensajes: list[dict], herramientas: list[dict]) -> Turno:
        cuerpo = {"model": modelo, "messages": [con_prefijo(m) for m in mensajes], "temperature": 0,
                  "max_tokens": MAX_RESPUESTA, **({"reasoning_effort": esfuerzo} if esfuerzo else {}), "tools": [
                      {"type": "function", "function": {"name": PREFIJO + h["name"], "description": h["description"],
                                                        "parameters": h["inputSchema"]}} for h in herramientas]}
        peticion = urllib.request.Request(f"{url.rstrip('/')}/chat/completions", json.dumps(cuerpo).encode(),
                                          {"Content-Type": "application/json"})
        datos = _pedir_json(peticion)
        eleccion = datos["choices"][0]
        mensaje = eleccion["message"]
        return Turno([leer(ll) for ll in mensaje.get("tool_calls") or []], mensaje.get("content") or "",
                     eleccion.get("finish_reason") == "length", (datos.get("usage") or {}).get("prompt_tokens", 0))
    return pedir
