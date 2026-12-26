"""Guardia de LaunchAgents. Solo lee.

Motivo: no se prueba un sandbox creando en ~/Library/LaunchAgents un agente con etiqueta única por cada ejecución
(`com.gestor-modelos.brida-sandbox-<uuid>`, `…sandbox-smoke`) y programa `/usr/bin/env -i … sandbox-exec …`. macOS
(Background Task Management) da de alta cada etiqueta nueva como elemento de segundo plano y avisa: «env puede
ejecutarse en segundo plano», decenas de veces.

Reglas que comprueba (en cada pasada del vigilante):
- ningún plist arranca con `/usr/bin/env` (se usa el binario directo; macOS nombra el aviso por el ejecutable);
- ningún agente nuestro (`PREFIJOS_NUESTROS`) tiene una etiqueta temporal (sufijo
  aleatorio largo): para probar un sandbox, `sandbox-exec` directo desde el proceso, nunca un LaunchAgent por ejecución.
"""
from __future__ import annotations

import os
import plistlib
import re

from . import identidad, rutas

AGENTES = os.path.expanduser("~/Library/LaunchAgents")
PREFIJOS_NUESTROS = tuple(f"{e}." for e in (rutas.ETIQUETA, rutas.ETIQUETA_HEREDADA, "com.gestor-modelos",
                                            *identidad.anteriores("etiquetas_ajenas")) if e)
RE_TEMPORAL = re.compile(r"[-._][0-9a-f]{16,}$")


def revisar(directorio: str = AGENTES) -> list[dict]:
    """Lista de problemas `{plist, label, motivo, nuestro}`; vacía si todo está bien."""
    problemas = []
    try:
        nombres = sorted(os.listdir(directorio))
    except OSError:
        return problemas
    for f in nombres:
        if not f.endswith(".plist"):
            continue
        try:
            with open(os.path.join(directorio, f), "rb") as fh:
                d = plistlib.load(fh)
        except Exception:   # noqa: BLE001 — un plist ilegible no es asunto de esta guardia
            continue
        label = str(d.get("Label") or f[:-6])
        args = d.get("ProgramArguments") or []
        programa = d.get("Program") or (args[0] if args else None)
        nuestro = label.startswith(PREFIJOS_NUESTROS)
        if programa in ("/usr/bin/env", "env"):
            problemas.append({"plist": f, "label": label, "nuestro": nuestro,
                              "motivo": "arranca con /usr/bin/env: macOS avisa de «env» en segundo plano en cada alta"})
        if nuestro and RE_TEMPORAL.search(label):
            problemas.append({"plist": f, "label": label, "nuestro": nuestro,
                              "motivo": "etiqueta temporal: cada etiqueta nueva es otro aviso de segundo plano de macOS"})
    return problemas


def texto(problemas: list[dict]) -> str:
    return "; ".join(f"{p['label']}: {p['motivo']}" for p in problemas[:5]) + (
        f" (y {len(problemas) - 5} más)" if len(problemas) > 5 else "")
