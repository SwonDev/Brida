"""Banco de creación: mide en este Mac los modelos del Estudio que no tienen otro banco, con los pesos ya instalados.

Cada caso encola generaciones reales por el mismo camino que la app (`generar.iniciar`): una detrás de otra, con la puerta
de memoria, el turno del motor y sus comprobaciones. No descarga ni acepta nada: si falta algo, la fila dice qué.

    ./python-control -m gestor_modelos.creacion_banco acompanamiento
    ./python-control -m gestor_modelos.creacion_banco 3d --imagen silla.png --imagen zapato.png
"""
from __future__ import annotations

import argparse
import array
import json
import math
import os
import secrets
import shutil
import sys
import time
import wave
import zlib

from . import componentes, flujos_comfyui, generar, rutas

SONDEO_S = 1.0
SEMILLA = 20261222
MUESTREO = 48_000


def _con_modelo(peticion: dict) -> dict:
    """Añade el modelo instalado que usa la plantilla, si la plantilla no trae el suyo."""
    p = generar.plantilla_guardada(peticion["plantilla"]["id"], peticion["plantilla"]["version"])
    if not p or not p.get("requiere_modelo", True):
        return peticion
    r = next((x for x in generar.recursos() if generar._modelo_sirve_para(x, p)), None)
    if r is None:
        raise LookupError(f"falta el modelo de {p['id']}: descárgalo desde el Estudio")
    return {**peticion, "modelo": {"id": r["id"], "sha256": r.get("sha256") or generar._sha_cacheado(componentes.ruta_real_de(r))}}


def correr(peticion: dict, *, dormir=time.sleep) -> dict:
    """Una generación de principio a fin: `segundos` cuenta también la espera por memoria y la carga del modelo."""
    inicio = time.monotonic()
    try:
        r = generar.iniciar({"version_contrato": 1, "origen": "operador", **_con_modelo(peticion)})
    except LookupError as e:
        r = {"estado": "error", "error": {"codigo": "recurso", "mensaje": str(e)}}
    while r and r["estado"] not in (*generar.ESTADOS_TERMINALES, "error"):
        dormir(SONDEO_S)
        r = generar.estado(r["job_id"])
    r = r or {"estado": "error", "error": {"codigo": "trabajo", "mensaje": "el trabajo desapareció del registro"}}
    return {"estado": r["estado"], "segundos": round(time.monotonic() - inicio, 1), "metricas": r.get("metricas"),
            "salidas": [s["ruta"] for s in r.get("salidas") or []], "bytes": sum(s.get("bytes") or 0 for s in r.get("salidas") or []), "error": r.get("error") or r.get("aplazado")}


def _pista(ruta: str, segundos: int = 24) -> None:
    """Arpegio de guitarra sintético y siempre igual (la menor, fa, do, sol; 100 negras por minuto)."""
    acordes = ((110.0, 220.0, 261.63, 329.63), (87.31, 174.61, 220.0, 261.63),
               (130.81, 261.63, 329.63, 392.0), (98.0, 196.0, 246.94, 293.66))
    corchea, muestras = int(MUESTREO * 0.3), array.array("h")
    for n in range(segundos * MUESTREO // corchea):
        nota = acordes[n // 8 % 4][(0, 1, 2, 3, 2, 1, 2, 3)[n % 8]]
        for i in range(corchea):
            t = i / MUESTREO
            v = sum(math.sin(2 * math.pi * nota * k * t) / k ** 1.5 for k in (1, 2, 3)) * math.exp(-5 * t) * min(1, i / 96)
            muestras.extend((int(v * 9000),) * 2)
    if sys.byteorder == "big":
        muestras.byteswap()
    with wave.open(ruta, "wb") as f:
        f.setparams((2, 2, MUESTREO, 0, "NONE", ""))
        f.writeframes(muestras.tobytes())


def _imagen(ruta: str, lado: int = 768) -> None:
    """Un bodegón plano y siempre igual: una esfera con sombra sobre una mesa, delante de un fondo liso."""
    filas, centro, radio = bytearray(), lado / 2, lado / 4
    for y in range(lado):
        filas.append(0)
        for x in range(lado):
            dx, dy = (x - centro) / radio, (y - centro) / radio
            if (d := dx * dx + dy * dy) < 1:
                luz = max(0.15, (math.sqrt(1 - d) - 0.5 * dx - 0.6 * dy) / 1.27)
                filas.extend(int(c * luz) for c in (235, 110, 60))
            elif dx * dx + (dy - 1) ** 2 * 25 < 1 and dy > 0.8:
                filas.extend((96, 84, 76))
            else:
                filas.extend((176, 158, 140) if y > lado * 0.62 else (222, 226, 230))

    def bloque(tipo: bytes, datos: bytes) -> bytes:
        return len(datos).to_bytes(4, "big") + tipo + datos + zlib.crc32(tipo + datos).to_bytes(4, "big")
    with open(ruta, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + bloque(b"IHDR", lado.to_bytes(4, "big") * 2 + bytes((8, 2, 0, 0, 0)))
                + bloque(b"IDAT", zlib.compress(bytes(filas))) + bloque(b"IEND", b""))


def _acompanamiento(carpeta: str):
    pista = os.path.join(carpeta, "pista.wav")
    _pista(pista)
    for papel in ("bass", "drums", "bass+drums"):
        yield papel, {"tipo": "musica", "modo": "acompanamiento", "motor_id": "magenta-rt",
                      "plantilla": {"id": "magenta-rt-acompanamiento", "version": 1},
                      "prompt": "tight funk groove, dry drums, warm electric bass",
                      "parametros": {"papel": papel}, "entradas": [{"rol": "audio", "ruta": pista}]}


def _ideogram(_carpeta: str):
    """Un cartel con texto y dos vueltas de edición, cada una sobre el resultado de la anterior."""
    comun = {"tipo": "imagen", "motor_id": "comfyui"}
    r = yield "texto a imagen", {
        **comun, "modo": "txt2img", "plantilla": {"id": "ideogram46-txt2img", "version": 1},
        "prompt": "Cartel de una feria del libro con el título «LEER DE NOCHE», una farola y un gato sobre una pila de libros",
        "parametros": {"seed": SEMILLA}}
    for nombre, cambio in (("primera vuelta", "Cambia el gato por un búho y conserva todo lo demás"),
                           ("segunda vuelta", "Cambia el título por «LEER AL ALBA» con la misma letra")):
        if not r["salidas"]:
            return
        r = yield nombre, {**comun, "modo": "img2img", "plantilla": {"id": "ideogram46-edicion", "version": 1},
                           "prompt": cambio, "entradas": [{"rol": "imagen", "ruta": r["salidas"][0]}],
                           "parametros": {"seed": SEMILLA}}


def _flujos(carpeta: str):
    """Los flujos oficiales de ComfyUI importados, cada uno con los textos de ejemplo y los valores que trae."""
    imagen, audio = (os.path.join(carpeta, n) for n in ("imagen.png", "pista.wav"))
    _imagen(imagen)
    _pista(audio)
    for p in flujos_comfyui.importadas():
        textos = {k: v for k, v in p["ejemplos"].items() if k in ("prompt", "negativo", "letra") and v}
        yield p["flujo_oficial"], {
            "tipo": p["tipo"], "modo": p["modo"], "motor_id": "comfyui", **textos,
            "plantilla": {"id": p["id"], "version": p["version"]},
            "entradas": [{"rol": rol, "ruta": audio if rol == "audio" else imagen} for rol in p["entradas_requeridas"]]}


def _tres_d(carpeta: str, imagenes=()):
    """Las mismas imágenes en cada motor 3D: TRELLIS.2 da una malla con textura e IDOL, un splat."""
    copias = []
    for i, origen in enumerate(imagenes):
        copias.append(os.path.join(carpeta, f"{i}{os.path.splitext(origen)[1].lower()}"))
        shutil.copyfile(origen, copias[-1])   # las entradas de una generación viven en la carpeta de generaciones
    if not copias:
        copias = [os.path.join(carpeta, "imagen.png")]
        _imagen(copias[0])
    for motor, plantilla, modo, variantes in (
            ("trellis-silicon", "trellis-malla", "img2mesh", ({"pipeline": "512"}, {"pipeline": "1024"})),
            ("idol-sdk", "idol-splat", "img2splat", ({},))):
        for parametros in variantes:
            for i, ruta in enumerate(copias):
                nombre = " · ".join([plantilla, *parametros.values(), os.path.basename(imagenes[i]) if imagenes else "bodegón"])
                yield nombre, {"tipo": "3d", "modo": modo, "motor_id": motor, "plantilla": {"id": plantilla, "version": 1},
                               "entradas": [{"rol": "imagen", "ruta": ruta}], "parametros": {**parametros, "seed": SEMILLA}}


# Caso → generador de (nombre, petición); recibe el resultado de cada petición para poder encadenar la siguiente.
CASOS = {"acompanamiento": _acompanamiento, "ideogram": _ideogram, "flujos": _flujos, "3d": _tres_d}


def medir(caso: str, *, correr=correr, imagenes=()) -> dict:
    carpeta = os.path.join(rutas.GENERACIONES, "entradas", "banco-" + secrets.token_hex(6))
    os.makedirs(carpeta, mode=0o700)
    filas = []
    try:
        pasos, resultado = CASOS[caso](carpeta, *([imagenes] if imagenes else [])), None
        while True:
            try:
                nombre, peticion = pasos.send(resultado)
            except StopIteration:
                break
            resultado = correr(peticion)
            filas.append({"nombre": nombre, **resultado})
    finally:
        shutil.rmtree(carpeta, ignore_errors=True)
    return {"caso": caso, "medido_el": time.strftime("%F %T"), "filas": filas,
            "error": None if filas else "no hay flujos importados: importa alguno desde Estudio › Flujos de ComfyUI",
            "completo": bool(filas) and all(f["estado"] == "completado" and f["salidas"] for f in filas)}


def main(argumentos: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description="Mide los modelos de creación con los pesos ya instalados; no descarga nada.")
    p.add_argument("caso", choices=tuple(CASOS))
    p.add_argument("--imagen", action="append", default=[], help="imagen propia para el caso 3d; se puede repetir")
    a = p.parse_args(argumentos)
    if a.imagen and a.caso != "3d":
        p.error("--imagen es solo para el caso 3d")
    if faltan := [i for i in a.imagen if not os.path.isfile(i)]:
        p.error(f"no existe {faltan[0]}")
    resultado = medir(a.caso, imagenes=a.imagen)
    print(json.dumps(resultado, ensure_ascii=False, indent=2))
    return 0 if resultado["completo"] else 1


if __name__ == "__main__":
    sys.exit(main())
