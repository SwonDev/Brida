"""Arnés del E2E Swift ↔ Python de la firma v2.

Lo arranca `App/scripts/pruebas-e2e-firma-mcp.sh`: deja un JSON con el endpoint del modelo simulado,
el directorio del paquete MCP, el entorno del servidor, los dobles de `open` y `modelos-control`, la
ruta de la auditoría y una semilla de firma de prueba. Después atiende el simulador hasta que el
script lo termina.

Nada toca datos reales: todo vive bajo el directorio que recibe en `--base` (que el script crea en
`$BRIDA_TMP`), y la clave privada solo existe en este proceso y en el JSON mientras dura la prueba.
"""

import argparse
import json
import os
import signal
import stat
import sys
import time
from pathlib import Path

RAIZ_PAQUETE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(RAIZ_PAQUETE))

from pruebas.ayudas import catalogo_backend, con_operaciones, doble_modelos_control  # noqa: E402
from pruebas.firma_prueba import nuevo_par  # noqa: E402
from pruebas.simulador_openai import SimuladorOpenAI  # noqa: E402
from pruebas.test_dos_fases import operacion  # noqa: E402
from pruebas.test_sesion_omp import guion_asistente  # noqa: E402


def _doble_abrir(base: Path, registro: Path) -> Path:
    """Ejecutable que hace de `open`: anota la ruta brida:// que recibiría."""
    ruta = base / "open"
    ruta.write_text(
        f"#!{sys.executable}\nimport json, sys\n"
        f"open({str(registro)!r}, 'a').write(json.dumps(sys.argv[1:]) + '\\n')\n",
        encoding="utf-8")
    ruta.chmod(ruta.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return ruta


def main() -> int:
    analizador = argparse.ArgumentParser(description=__doc__)
    analizador.add_argument("--base", required=True, help="directorio desechable del arnés")
    analizador.add_argument("--salida", required=True, help="ruta del JSON que lee la prueba Swift")
    argumentos = analizador.parse_args()

    base = Path(argumentos.base).resolve()
    salida = Path(argumentos.salida).resolve()
    datos = base / "asistente"
    hogar = base / "hogar"
    for carpeta in (base, datos, hogar):
        carpeta.mkdir(parents=True, exist_ok=True)

    registro_abrir = base / "registro-abrir.jsonl"
    registro_mc = base / "registro-mc.jsonl"
    abrir = _doble_abrir(base, registro_abrir)
    modelos_control = doble_modelos_control(base, catalogo=con_operaciones(catalogo_backend(), operacion()))
    secreto, publica = nuevo_par()

    simulador = SimuladorOpenAI(guion_asistente, modelo="brida-sim")
    simulador.__enter__()
    arnes = {
        "endpoint": simulador.url_base,
        "recursos": str(RAIZ_PAQUETE),
        "entorno_servidor": {
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": str(hogar),
            "PYTHONDONTWRITEBYTECODE": "1",
            "BRIDA_ASISTENTE_DIR": str(datos),
            "BRIDA_MODELOS_CONTROL": str(modelos_control),
            "BRIDA_ABRIR": str(abrir),
            "BRIDA_DOBLE_REGISTRO": str(registro_mc),
        },
        "registro_abrir": str(registro_abrir),
        "registro_mc": str(registro_mc),
        "auditoria": str(datos / "asistente-auditoria.jsonl"),
        "semilla_hex": secreto.hex(),
        "publica_hex": publica.hex(),
    }
    temporal = salida.with_suffix(".tmp")
    temporal.write_text(json.dumps(arnes, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(temporal, salida)
    print(f"arnés listo: {salida}", flush=True)

    parar = {"valor": False}
    signal.signal(signal.SIGTERM, lambda *_a: parar.update(valor=True))
    signal.signal(signal.SIGINT, lambda *_a: parar.update(valor=True))
    while not parar["valor"]:
        time.sleep(0.2)
    simulador.__exit__(None, None, None)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
