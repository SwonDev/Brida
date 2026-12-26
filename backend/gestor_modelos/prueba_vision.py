"""¿Ve de verdad las imágenes un motor con un modelo? Se comprueba con dibujos de color, figura y número conocidos.

Que un motor admita imágenes en la petición no dice nada: puede ignorarlas y contestar igual. Aquí se le hacen 24
preguntas y se cuentan los aciertos; responder siempre lo mismo no pasa de un tercio. El resultado vale para una
versión del motor y unos pesos: con otra versión vuelve a ser «sin dato» hasta repetir la prueba.

Solo lo consulta quien elige un motor por su cuenta. La elección de la persona se respeta y se le avisa.
"""
from __future__ import annotations

import base64
import json
import os
import re
import time
import unicodedata
import urllib.error
import urllib.request
import zlib

from . import evidencia_motores, idioma, motores, plantillas, rutas, util

APTO, NO_APTO, SIN_DATO = "apto", "no_apto", "sin_dato"
ACIERTOS_MINIMOS = 20
INTENTOS = 3   # pruebas que no terminan antes de esperar a otra versión
LADO = 336
TOKENS = 512   # de sobra para una palabra aunque el modelo razone un poco antes
PLAZO_S = 180   # por pregunta
PLAZO_TOTAL_S = 900
RESULTADOS = rutas.estado("vision-motores.json")
CAMPOS_PESOS = ("ruta", "pesos", "mmproj")

COLORES = {"rojo": (220, 30, 30), "verde": (20, 150, 60), "azul": (30, 70, 220), "amarillo": (250, 205, 20)}
# (color, figura, número de figuras)
ESCENAS = (("rojo", "circulo", 3), ("verde", "cuadrado", 1), ("azul", "triangulo", 4), ("amarillo", "circulo", 2),
           ("rojo", "cuadrado", 4), ("verde", "triangulo", 2), ("azul", "circulo", 1), ("amarillo", "cuadrado", 3))
PREGUNTAS = (
    "¿De qué color son las figuras? Responde solo con una palabra: rojo, verde, azul o amarillo.",
    "¿Qué figura aparece? Responde solo con una palabra: círculo, cuadrado o triángulo.",
    "¿Cuántas figuras hay? Responde solo con un número.",
)
SINONIMOS = {
    "red": "rojo", "roja": "rojo", "rojas": "rojo", "rojos": "rojo", "green": "verde", "verdes": "verde",
    "blue": "azul", "azules": "azul", "yellow": "amarillo", "amarilla": "amarillo", "amarillas": "amarillo",
    "amarillos": "amarillo", "circle": "circulo", "circles": "circulo", "circulos": "circulo", "square": "cuadrado",
    "squares": "cuadrado", "cuadrados": "cuadrado", "triangle": "triangulo", "triangles": "triangulo",
    "triangulos": "triangulo", "uno": "1", "one": "1", "dos": "2", "two": "2", "tres": "3", "three": "3",
    "cuatro": "4", "four": "4",
}
VOCABULARIOS = (frozenset(COLORES), frozenset(e[1] for e in ESCENAS), None)


def _dentro(figura: str, dx: int, dy: int, radio: int) -> bool:
    if figura == "circulo":
        return dx * dx + dy * dy <= radio * radio
    if figura == "cuadrado":
        return max(abs(dx), abs(dy)) <= radio
    return -radio <= dy <= radio and 2 * abs(dx) <= dy + radio


def dibujar(color: str, figura: str, numero: int) -> bytes:
    """Un PNG con `numero` figuras iguales sobre fondo blanco, una por cuadrante."""
    mitad, radio = LADO // 2, LADO // 7
    centros = [(mitad // 2 + mitad * (i % 2), mitad // 2 + mitad * (i // 2)) for i in range(numero)]
    tinta, blanco = bytes(COLORES[color]), b"\xff\xff\xff"
    filas = b"".join(
        b"\0" + b"".join(tinta if any(_dentro(figura, x - cx, y - cy, radio) for cx, cy in centros) else blanco
                         for x in range(LADO))
        for y in range(LADO))

    def trozo(tipo: bytes, datos: bytes) -> bytes:
        return len(datos).to_bytes(4, "big") + tipo + datos + zlib.crc32(tipo + datos).to_bytes(4, "big")

    lado = LADO.to_bytes(4, "big")
    return (b"\x89PNG\r\n\x1a\n" + trozo(b"IHDR", lado + lado + b"\x08\x02\0\0\0")
            + trozo(b"IDAT", zlib.compress(filas, 9)) + trozo(b"IEND", b""))


def acierta(respuesta: str, esperada: str, vocabulario: frozenset | None) -> bool:
    """La respuesta nombra lo esperado y nada más de su clase: «rojo no, azul» no acierta ni el rojo ni el azul."""
    texto = "".join(c for c in unicodedata.normalize("NFD", respuesta.casefold()) if not unicodedata.combining(c))
    palabras = [SINONIMOS.get(p, p) for p in re.findall(r"[a-z]+|\d+", texto)]
    if {"no", "not"} & set(palabras):
        return False
    dichas = {p for p in palabras if (p.isdigit() if vocabulario is None else p in vocabulario)}
    return dichas == {esperada}


def _pregunta(url: str, cuerpo: dict, contenido, abrir, plazo_s: float) -> tuple[str, bool]:
    """Lo contestado y si es definitivo. Lo que se razona antes no cuenta: hay plantillas que abren «<think>» en la
    propia pregunta, así que vale lo que sigue al último cierre. Una respuesta cortada, o que solo trae razonamiento,
    no es definitiva."""
    peticion = urllib.request.Request(
        url, json.dumps({**cuerpo, "messages": [{"role": "user", "content": contenido}]}).encode(),
        {"Content-Type": "application/json"})
    with abrir(peticion, timeout=plazo_s) as r:
        datos = json.loads(r.read() or b"null")
    opcion = (datos.get("choices") or [{}])[0]
    mensaje = opcion.get("message") or {}
    pensado, _, dicho = (mensaje.get("content") or "").rpartition("</think>")
    dicho, abierto, resto = dicho.partition("<think>")
    if dicho.strip():
        return dicho, opcion.get("finish_reason") != "length"
    pensado = pensado or abierto + resto or mensaje.get("reasoning_content") or mensaje.get("reasoning") or ""
    return pensado, not pensado and opcion.get("finish_reason") != "length"


def medir(url: str, modelo: str, spec: dict, abrir=urllib.request.urlopen, reloj=time.monotonic, *,
          escenas=ESCENAS, plazo_s: float = PLAZO_TOTAL_S) -> dict:
    """Las 24 preguntas contra un servidor ya listo, en `plazo_s` como mucho. Con menos `escenas` hay que
    acertarlas todas. Que rechace la imagen es un fallo contado; que deje de contestar, que tampoco acepte la pregunta sin imagen o que no llegue a terminar sus respuestas
    no dice si ve: queda sin dato."""
    aciertos, dudosas, total, inicio = 0, 0, len(escenas) * len(PREGUNTAS), reloj()
    fallos, texto_comprobado = [], False
    cuerpo = {"model": modelo, "temperature": 0, "max_tokens": TOKENS,
              **plantillas.sin_razonar(spec.get("razonamiento_plantilla"))}
    for color, figura, numero in escenas:
        uri = "data:image/png;base64," + base64.b64encode(dibujar(color, figura, numero)).decode()
        for pregunta, esperada, vocabulario in zip(PREGUNTAS, (color, figura, str(numero)), VOCABULARIOS):
            quedan = plazo_s - (reloj() - inicio)
            if quedan <= 0:
                return {"estado": SIN_DATO, "motivo": f"no terminó en {plazo_s:.0f} s"}
            plazo = min(PLAZO_S, quedan)
            contenido = [{"type": "text", "text": pregunta}, {"type": "image_url", "image_url": {"url": uri}}]
            try:
                try:
                    respuesta, definitiva = _pregunta(url, cuerpo, contenido, abrir, plazo)
                except urllib.error.HTTPError as error:
                    error.close()
                    if not texto_comprobado:
                        _pregunta(url, cuerpo, pregunta, abrir, plazo)
                        texto_comprobado = True
                    respuesta, definitiva = f"HTTP {error.code}", True
            except (OSError, ValueError, AttributeError, IndexError) as error:
                return {"estado": SIN_DATO, "motivo": type(error).__name__}
            if acierta(respuesta, esperada, vocabulario):
                aciertos += 1
                continue
            dudosas += not definitiva
            if len(fallos) < 3:
                fallos.append(f"{esperada}: {respuesta.strip()[:60]}")
    minimo = min(ACIERTOS_MINIMOS, total)
    estado = APTO if aciertos >= minimo else SIN_DATO if aciertos + dudosas >= minimo else NO_APTO
    return {"estado": estado, "aciertos": aciertos, "total": total,
            "s": round(reloj() - inicio, 1), **({"fallos": fallos} if fallos else {})}


def aprobada(resultado) -> bool:
    return isinstance(resultado, dict) and resultado.get("estado") == APTO


def motivo(motor: str, resultado) -> str:
    """Por qué no se elige solo este motor (o qué se avisa si lo elige la persona)."""
    nombre = (motores.registro().get(motor) or {}).get("nombre") or motor
    if isinstance(resultado, dict) and resultado.get("estado") == NO_APTO:
        return idioma.texto("vision.no_apto", motor=nombre, aciertos=resultado.get("aciertos"),
                            total=resultado.get("total"))
    return idioma.texto("vision.sin_dato", motor=nombre)


# ── resultados guardados: motor → versión → modelo ──────────────────────────────────────────────────────────


def version_de(motor: str, spec: dict | None = None) -> str | None:
    """La versión que arranca `spec` con `motor`: la de la carpeta de su binario, la instalada o, si el motor no lleva
    versiones, la huella de su ejecutable. None si no se puede saber."""
    spec = spec or {}
    ruta = os.path.expanduser(str(spec.get("binario_forzado") or spec.get("binario") or ""))
    try:
        partes = os.path.relpath(ruta, motores.carpeta(motor)).split(os.sep) if ruta else [".."]
        if partes[0] not in ("..", ".", "actual"):
            return partes[0].removesuffix(".incoming")
        instalada = motores.version_instalada(motor)
    except (OSError, motores.SinMotor):
        return None
    if instalada:
        return os.path.basename(instalada)
    anotada = ((util.leer_json(rutas.estado("estado.json"), {}) or {}).get(motor) or {}).get("instalada")
    if anotada:
        return str(anotada)
    try:
        ficha = os.stat(ruta)
    except OSError:
        return None
    return f"binario-{ficha.st_size}-{int(ficha.st_mtime)}"


def propios(spec: dict, motor: str) -> dict:
    """Lo que la ficha guarda de `motor`. Fuera de `motores` está lo del motor elegido, que cambia con la elección y no
    dice nada de los demás. Una ficha de un solo motor no lo separa."""
    propia = (spec.get("motores") or {}).get(motor)
    return propia if isinstance(propia, dict) else spec


def de_motor(spec: dict, motor: str) -> dict:
    return {**spec, **propios(spec, motor)}


def _pesos(spec: dict, motor: str) -> str:
    propia = propios(spec, motor)
    return "|".join(("motor", *(str(propia.get(c) or "") for c in CAMPOS_PESOS)))


def anotar(ident: str, motor: str, spec: dict, resultado: dict) -> None:
    """Guarda el resultado para la versión y los pesos con los que la ficha `spec` usa `motor`."""
    version = version_de(motor, propios(spec, motor))
    if not version:
        return
    pesos = _pesos(spec, motor)
    os.makedirs(os.path.dirname(RESULTADOS), exist_ok=True)
    with util.cerrojo(RESULTADOS + ".lock"):
        datos = util.leer_json(RESULTADOS, {})
        datos = datos if isinstance(datos, dict) else {}
        modelos = datos.setdefault(motor, {}).setdefault(version, {})
        previa = modelos.get(ident) or {}
        fila = {**resultado, "pesos": pesos, "fecha": time.time()}
        if resultado.get("estado") == SIN_DATO:
            if previa.get("pesos") == pesos and previa.get("estado") in (APTO, NO_APTO):
                return   # una prueba a medias no borra una entera
            fila["intentos"] = 1 + (int(previa.get("intentos") or 0) if previa.get("pesos") == pesos else 0)
        modelos[ident] = fila
        util.guardar_json(RESULTADOS, datos)


def acreditar(ident: str, spec: dict, motor: str, resultado: dict, antes: dict | None) -> None:
    """Apunta el veredicto en la evidencia de ese programa y esos pesos exactos. `antes`: su identidad al empezar.
    Quien acierta también ha demostrado que genera texto."""
    if resultado.get("estado") in (APTO, NO_APTO):
        evidencia_motores.anotar(ident, spec, motor, evidencia_motores.VISION, aprobada(resultado), antes=antes)
    if aprobada(resultado):
        evidencia_motores.anotar(ident, spec, motor, evidencia_motores.TEXTO, True, antes=antes)


def resultado(ident: str, spec: dict, motor: str) -> dict:
    """Lo que consta de `motor` con `ident`, en la versión y los pesos que usa ahora."""
    fila = util.leer_json(RESULTADOS, {})
    for clave in (motor, version_de(motor, propios(spec, motor)), ident):
        fila = fila.get(clave) if isinstance(fila, dict) else None
    if not isinstance(fila, dict) or fila.get("pesos") != _pesos(spec, motor):
        return {"estado": SIN_DATO}
    return fila


def elegible(ident: str, spec: dict, motor: str) -> bool:
    """¿Puede elegirse solo este motor para el modelo? Los modelos sin visión no la necesitan."""
    return not spec.get("vision") or aprobada(resultado(ident, spec, motor))


def orden(ident: str, spec: dict, motor: str, tok_s: float | None = None) -> tuple:
    """Clave para ordenar los motores de un modelo, el preferido primero: los que han demostrado ver las imágenes, los
    que no constan y los que no las ven. Dentro de cada grupo, el más rápido. Sin `tok_s` vale la velocidad de la ficha."""
    grupo = (APTO, SIN_DATO, NO_APTO).index(resultado(ident, spec, motor)["estado"]) if spec.get("vision") else 0
    velocidad = tok_s if tok_s is not None else propios(spec, motor).get("tok_s_medido")
    return grupo, -float(velocidad or 0), motor


def pendiente(ident: str, spec: dict, motor: str) -> bool:
    """¿Falta su prueba y se puede hacer? Tras varias que no terminan se espera a otra versión."""
    if not spec.get("vision") or not version_de(motor, propios(spec, motor)):
        return False
    fila = resultado(ident, spec, motor)
    return fila.get("estado") == SIN_DATO and int(fila.get("intentos") or 0) < INTENTOS
