"""El `modelos-control` que encuentra la app en el Mac inventado: solo las tres listas con las que nombra los modelos."""

import json
import sys

from .mac_persona import MODELOS, QWEN


def _fila(id_: str) -> dict:
    nombre, _repo, motor, ram, _gb, contexto = MODELOS[id_]
    activo = id_ == QWEN
    return {"id": id_, "nombre": nombre, "motor": motor, "puerto": 18800, "puerto_fijo": False, "servidor_propio": True,
            "activo": activo, "trabajando": False, "ram_gib": ram if activo else None, "huella_gib": None, "usuarios": [],
            "contexto": contexto, "vision": True, "contexto_max": contexto, "carga_ajustable": False,
            "opciones_contexto": [contexto], "razonamiento": "auto", "razonamiento_forzar": False,
            "niveles_razonamiento": [["low", "Bajo"], ["high", "Alto"]], "motores": [motor], "motor_elegido": motor,
            "aceleradores": [], "motores_bloqueados": {}, "tok_s": None}


ORDENES = {
    ("estado-app", "--json"): {"wired_gib": 37.7, "ram_total_gib": 96, "modelos": [_fila(id_) for id_ in MODELOS], "sueltos": [],
                               "modelos_servicio": [], "endpoints": [], "sueltos_capturado": None, "fuente": "estado_menu"},
    ("motores", "--json"): {"motores": []},
    ("modelo-ejecucion", "listar", "--json"): {"modelos": [], "total": 0, "trabajo": None}}

if __name__ == "__main__":
    respuesta = ORDENES.get(tuple(sys.argv[1:]))
    if respuesta is None:
        sys.exit(f"el Mac inventado no tiene esa orden: {' '.join(sys.argv[1:])}")
    print(json.dumps({"version_contrato": 1, "capturado": "2026-12-24T18:00:00Z", "error": None, **respuesta}, ensure_ascii=False))
