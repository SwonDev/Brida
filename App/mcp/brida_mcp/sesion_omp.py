"""Sesión de harness con omp en modo máquina (rpc): argv, entorno y agente aislado.
Es el contrato del transporte «sesión de harness». El agente sale de un directorio propio,
sin extensiones, habilidades, reglas ni herramientas del harness: solo llegan las
herramientas de Brida por MCP. El entorno es una lista blanca y no hereda el del padre.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
from typing import Mapping

NOMBRE_SERVIDOR = "brida"
PROVEEDOR, PROVEEDOR_CON_NIVEL = "brida", "brida-nivel"
VARIABLES_PERMITIDAS = ("HOME", "LANG", "LC_ALL", "TMPDIR", "USER")
RUTA_SISTEMA = "/usr/bin:/bin:/usr/sbin:/sbin"
# Al arrancar, omp pide los catálogos de unos treinta proveedores de Internet, y ningún ajuste suyo lo apaga. La sesión solo habla
# con el servidor de modelos de este Mac: lo demás va a un proxy que no existe. El servidor de Brida no lo hereda
# (`modelos_control.entorno_limpio`).
PROXY_CORTADO = "http://127.0.0.1:9"
SIN_INTERNET = {"HTTPS_PROXY": PROXY_CORTADO, "HTTP_PROXY": PROXY_CORTADO, "ALL_PROXY": PROXY_CORTADO,
                "NO_PROXY": "127.0.0.1,localhost,::1"}
# Con el servidor compartido, `brida_mcp` colgaría del proceso común del omp de la persona y seguiría vivo tras cerrar.
# Y omp guarda para más adelante los cambios de herramientas mientras el modelo tenga leída la conversación, para no hacérsela leer otra
# vez: el modelo sabría que existen las del área que acaba de abrir, pero no qué datos llevan.
AJUSTES = {"mcp": {"shared": False}, "context": {"applyToolChangesImmediately": True}}
# Sustituye a las indicaciones de omp: son para programar y ocupan siete veces más en un contexto pequeño.
INDICACIONES = (
    "Eres el Asistente de Brida, la app que gestiona los modelos de IA de este Mac. "
    "Responde en el idioma de la persona, breve y claro. Para saber o hacer algo en Brida usa sus herramientas; "
    "no inventes datos ni digas que algo está hecho sin verlo en su resultado. "
    "Llama a los modelos por su nombre, también en las herramientas. "
    "Si hay más de uno que parar, quitar o borrar, pregunta cuál. "
    "Haz solo lo que se te pide, y cámbiale de pantalla solo si pide que le enseñes, abras o lleves a algo."
)


# Los niveles que ofrece Brida. «Desactivado» viaja como `none`: sin mandarlo, el modelo piensa lo que quiera.
ESFUERZOS = ("low", "medium", "high")


def argv_sesion(binario: str, carpeta_trabajo: str, modelo: str, *, instrucciones: str | None = None) -> list[str]:
    """Argumentos del binario real de omp. `--tools=` vacío: ninguna herramienta propia.

    `--no-tools` no sirve: también desactiva MCP, y Brida necesita su servidor cargado. `instrucciones` es el archivo
    con lo que la persona ha puesto en su conversación: en un argumento lo vería cualquier programa.
    """
    return [
        binario, "--mode", "rpc", "--no-session", "--no-title",
        "--no-extensions", "--no-skills", "--no-rules", "--no-context-files",
        "--no-lsp", "--no-pty", "--tools=",
        f"--system-prompt={INDICACIONES}",
        *([f"--append-system-prompt={instrucciones}"] if instrucciones else []),
        "--cwd", carpeta_trabajo, "--model", modelo,
    ]


def entorno_sesion(origen: Mapping[str, str], *, agente_dir: Path, carpeta_omp: Path, dir_bun: str | None) -> dict[str, str]:
    """Lista blanca del padre más el agente aislado. El PATH es fijo e incluye bun, que omp necesita.

    `carpeta_omp` hace de `~/.omp`: registros, proceso común y ajustes no se mezclan con los del omp de la persona. omp la
    lee a partir de la carpeta personal.
    """
    entorno = {clave: origen[clave] for clave in VARIABLES_PERMITIDAS if clave in origen}
    entorno["PATH"] = f"{dir_bun}:{RUTA_SISTEMA}" if dir_bun else RUTA_SISTEMA
    entorno["PI_CODING_AGENT_DIR"] = str(agente_dir)
    entorno["PI_CONFIG_DIR"] = os.path.relpath(carpeta_omp, origen.get("HOME") or Path.home())
    entorno.update(SIN_INTERNET)
    entorno["DO_NOT_TRACK"] = "1"
    # Auto QA (report_issue) envía informes de herramientas: el asistente no los emite.
    entorno["PI_AUTO_QA"] = "0"
    return entorno


def servidor_brida(python: str, carpeta_paquete: Path, entorno: Mapping[str, str]) -> dict:
    """Entrada MCP del servidor de Brida: solo su paquete, con su propio entorno."""
    return {
        "type": "stdio",
        "command": python,
        "args": ["-m", "brida_mcp"],
        "cwd": str(carpeta_paquete),
        "env": dict(entorno),
    }


def modelo_omp(ident: str, *, contexto: int = 8192, max_tokens: int = 4096, vision: bool = False,
               con_nivel: bool = False, muestreo: Mapping[str, float] | None = None) -> dict:
    """Un modelo tal como lo lee omp. Con `con_nivel` se le dice cuánto pensar."""
    compat = {"supportsDeveloperRole": False}
    if con_nivel:
        compat |= {"thinkingFormat": "openai", "supportsReasoningEffort": True, "reasoningDisableMode": "none-effort"}
    if muestreo:
        compat["extraBody"] = dict(muestreo)
    return {
        "id": ident, "name": ident, "reasoning": con_nivel,
        **({"thinking": {"mode": "effort", "efforts": list(ESFUERZOS)}} if con_nivel else {}),
        "input": ["text", "image"] if vision else ["text"],
        "contextWindow": contexto, "maxTokens": min(max_tokens, contexto // 4),
        "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
        "compat": compat,
    }


def preparar_agente(directorio: Path, *, servidor: dict, url_modelo: str, modelo: str, razona: bool = False,
                     **ficha) -> None:
    """Escribe el agente aislado: solo el servidor de Brida y un único proveedor de modelo.

    `models.yml` es JSON, que es YAML válido. El proveedor es el endpoint elegido por el usuario;
    el agente no hereda proveedores, claves ni servidores MCP del perfil global. Lleva dos nombres: por el primero vale lo
    que piense el modelo de fábrica; por el segundo, solo si `razona`, se le manda el nivel que elija la persona.
    """
    directorio.mkdir(mode=0o700, parents=True, exist_ok=True)
    (directorio / "mcp.json").write_text(
        json.dumps({"mcpServers": {NOMBRE_SERVIDOR: servidor}}, ensure_ascii=False), encoding="utf-8")
    (directorio / "config.yml").write_text(json.dumps(AJUSTES), encoding="utf-8")

    def proveedor(con_nivel: bool) -> dict:
        return {"baseUrl": url_modelo, "api": "openai-completions", "auth": "none",
                "models": [modelo_omp(modelo, con_nivel=con_nivel, **ficha)]}

    proveedores = {PROVEEDOR: proveedor(False), **({PROVEEDOR_CON_NIVEL: proveedor(True)} if razona else {})}
    (directorio / "models.yml").write_text(json.dumps({"providers": proveedores}, ensure_ascii=False), encoding="utf-8")
