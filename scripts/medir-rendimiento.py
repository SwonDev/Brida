#!/usr/bin/env python3
"""Mide con modelos reales lo que las pruebas comprueban con datos inventados. Usa modelos ya instalados; no descarga.

  medir-rendimiento.py motores <modelo> <motor> [<motor>…]
      Mide la velocidad del modelo con cada motor, lo apunta como prueba de ese motor y dice cuál serviría el modelo.
      Necesita que nadie esté usando los modelos. La duración depende del modelo y del motor.

  medir-rendimiento.py convivencia <modelo>@<puerto> <modelo>@<puerto> [--margen <GiB>]
      Pide una respuesta corta a cada modelo por su puerto, uno tras otro y sin parar el anterior, y compara la memoria
      que ocupa cada uno con la que calculó Brida. Empieza con esos modelos parados: se mide lo que añade cada carga.
      Sale con 1 si la suma pasa del presupuesto, si el cálculo se queda corto en más del margen (4 GiB si no se
      indica), si un modelo no responde sin que Brida diga que espera sitio o si al final alguno ya no está cargado:
      entonces no convivieron. Cada puerto debe ser de un gestor o servicio distinto.

La salida es JSON. No guarda las respuestas de los modelos.
"""
from __future__ import annotations

import argparse
import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "backend"))
from gestor_modelos import medidas, perfil_rendimiento, procesos  # noqa: E402

PETICION = "Cuenta del 1 al 40, un número por línea."


def motores(modelo: str, nombres: list[str]) -> tuple[dict, bool]:
    velocidad = {}
    for motor in nombres:
        try:
            filas = medidas.medir(modelo, motor, largo=False)
            velocidad[motor] = next((f["tok_s_mediana"] for f in filas if f.get("tok_s_mediana")), None)
        except medidas.Aplazada as motivo:
            return {"modelo": modelo, "tok_s": velocidad, "aplazada": str(motivo)}, False
    ficha = perfil_rendimiento.informe()["motores"].get(modelo)
    return {"modelo": modelo, "tok_s": velocidad, "ficha": ficha}, all(velocidad.values())


def _memoria_gib() -> float:
    if (gib := procesos.wired_gib()) is None:
        raise SystemExit("macOS no ha dicho cuánta memoria está en uso; no se puede medir.")
    return gib


def convivencia(parejas: list[tuple[str, int]], margen_gib: float) -> tuple[dict, bool]:
    filas = []
    anterior = inicio = _memoria_gib()
    for modelo, puerto in parejas:
        try:
            tok_s, fallo = medidas.peticion(puerto, modelo, PETICION, 200).get("tok_s"), None
        except Exception as error:  # noqa: BLE001 — una carga rechazada también es un resultado
            tok_s, fallo = None, type(error).__name__
        ahora = _memoria_gib()
        filas.append({"modelo": modelo, "tok_s": tok_s, "fallo": fallo, "memoria_medida_gib": round(ahora - anterior, 1)})
        anterior = ahora
    calculo = perfil_rendimiento.informe()["convivencia"]
    medida = round(anterior - inicio, 1)
    previstas = {m["id"]: m["gib"] for m in calculo["modelos"]}
    prevista = sum(previstas.get(modelo, 0) for modelo, _ in parejas)
    esperan = {e["id"] for e in calculo["esperas"]}
    descargados = [modelo for modelo, _ in parejas if modelo not in previstas and modelo not in esperan]
    correcto = (not descargados and calculo["cabe"] and medida <= prevista + margen_gib
                and all(f["fallo"] is None or f["modelo"] in esperan for f in filas))
    return {"modelos": filas, "medida_gib": medida, "prevista_gib": round(prevista, 1), "descargados": descargados,
            "calculo": calculo}, correcto


def _pareja(texto: str) -> tuple[str, int]:
    modelo, _, puerto = texto.rpartition("@")
    if not modelo or not puerto.isdigit():
        raise argparse.ArgumentTypeError(f"«{texto}» no tiene la forma modelo@puerto")
    return modelo, int(puerto)


def main(argumentos: list[str] | None = None) -> int:
    lector = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ordenes = lector.add_subparsers(dest="orden", required=True)
    orden = ordenes.add_parser("motores")
    orden.add_argument("modelo")
    orden.add_argument("motor", nargs="+")
    orden = ordenes.add_parser("convivencia")
    orden.add_argument("pareja", nargs="+", type=_pareja)
    orden.add_argument("--margen", type=float, default=4.0)
    a = lector.parse_args(argumentos)
    datos, correcto = motores(a.modelo, a.motor) if a.orden == "motores" else convivencia(a.pareja, a.margen)
    print(json.dumps(datos, ensure_ascii=False, indent=2))
    return 0 if correcto else 1


if __name__ == "__main__":
    sys.exit(main())
