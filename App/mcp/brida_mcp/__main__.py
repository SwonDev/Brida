"""Punto de entrada.

`serve` (por defecto) habla MCP por stdio con el harness. `confirmar <id> aprobar|cancelar` lo ejecuta
la app: la firma de la decisión llega por stdin, nunca como argumento. Sin firma válida de la clave
de la app no se decide nada, y cada intento rechazado queda en la auditoría.
"""

import json
import logging
import os
import sys
from functools import partial
from pathlib import Path
from typing import Mapping, Sequence

from .areas import Areas
from .auditoria import Auditoria
from .confirmaciones import ORIGEN_APP, VARIABLE_SESION, Confirmaciones, FirmaInvalida, firma_accion_valida
from .contrato import idioma_activo
from .firma import CLAVE_PUBLICA_APP
from .herramientas import abrir_enlace, construir_catalogo, validar_catalogo
from .marcas import DE_FUERA, VARIABLE_MARCAS, Marcas
from .modelos_control import ModelosControl
from .procedencia import Procedencia
from .referencias import Referencias
from .nucleo import Causa, Invocador, herramienta_privada
from .servidor import Servidor, bucle, herramientas_permitidas

DECISIONES = {"aprobar": "aprobada", "cancelar": "cancelada"}
# Clave pública de la app por entorno. Si la variable está, manda; si está mal formada, ninguna decisión
# se acepta (fallo cerrado). Sin variable, vale la clave fijada en firma.py al empaquetar.
VARIABLE_CLAVE_PUBLICA = "BRIDA_CLAVE_PUBLICA_APP"
# Estado del Asistente en la ruta final: la app lee la auditoría de aquí (LectorLocal.swift).
DIRECTORIO_ESTADO = Path(".local") / "state" / "modelos-motores"
NOMBRE_AUDITORIA = "asistente-auditoria.jsonl"
NOMBRE_VISTA = "vista.json"   # la sección y la pestaña que muestra la app


def directorio_datos(entorno: Mapping[str, str]) -> Path:
    """Donde viven las confirmaciones. Con BRIDA_ASISTENTE_DIR (solo pruebas) se redirige todo."""
    if entorno.get("BRIDA_ASISTENTE_DIR"):
        return Path(entorno["BRIDA_ASISTENTE_DIR"])
    return Path.home() / DIRECTORIO_ESTADO / "asistente"


def ruta_auditoria(entorno: Mapping[str, str]) -> Path:
    """Auditoría del Asistente: `~/.local/state/modelos-motores/asistente-auditoria.jsonl`."""
    if entorno.get("BRIDA_ASISTENTE_DIR"):
        return Path(entorno["BRIDA_ASISTENTE_DIR"]) / NOMBRE_AUDITORIA
    return Path.home() / DIRECTORIO_ESTADO / NOMBRE_AUDITORIA


def clave_publica_efectiva(entorno: Mapping[str, str], por_defecto: bytes | None) -> bytes | None:
    """Variable de entorno si existe (32 bytes en hex); mal formada, `None` (ninguna decisión)."""
    bruto = entorno.get(VARIABLE_CLAVE_PUBLICA)
    if not bruto:
        return por_defecto
    try:
        clave = bytes.fromhex(bruto.strip())
    except ValueError:
        return None
    return clave if len(clave) == 32 else None


def ruta_modelos_control(entorno: Mapping[str, str]) -> str:
    """El que indica la app o, si el servidor lo lanza otro programa, el que viaja con este paquete."""
    if entorno.get("BRIDA_MODELOS_CONTROL"):
        return entorno["BRIDA_MODELOS_CONTROL"]
    paquete = Path(__file__).resolve().parent
    en_la_app, en_el_repositorio = (raiz / "backend" / "bin" / "modelos-control"
                                    for raiz in (paquete.parent, paquete.parents[2]))
    return str(en_la_app if en_la_app.is_file() else en_el_repositorio)


def construir_invocador(entorno: Mapping[str, str], clave_publica: bytes | None) -> Invocador:
    directorio = directorio_datos(entorno)
    binario_abrir = entorno.get("BRIDA_ABRIR", "/usr/bin/open")
    marcas, procedencia = Marcas(entorno.get(VARIABLE_MARCAS)), Procedencia(directorio)
    modelos_control = ModelosControl(
        ruta_modelos_control(entorno),
        al_leer=lambda crudo: marcas.poner(DE_FUERA) if procedencia.reconoce(crudo) else None)
    catalogo = validar_catalogo(modelos_control.catalogo_operaciones())
    # Las herramientas de la persona llegan por el entorno que la app da a este servidor en mcp.json.
    areas = Areas({operacion["id"]: operacion["area"] for operacion in catalogo["operaciones"]},
                  herramientas_permitidas(entorno, [operacion["id"] for operacion in catalogo["operaciones"]]))
    herramientas = construir_catalogo(modelos_control, lambda url: abrir_enlace(binario_abrir, url), catalogo,
                                      areas=areas, vista=directorio / NOMBRE_VISTA)
    return Invocador(
        herramientas,
        Confirmaciones(directorio / "confirmaciones", clave_publica, sesion=entorno.get(VARIABLE_SESION, "")),
        Auditoria(ruta_auditoria(entorno)),
        areas=areas,
        marcas=marcas,
        procedencia=procedencia,
        referencias=Referencias(catalogo["referencias"], partial(modelos_control.filas, catalogo)),
    )


def leer_firmas(texto: str) -> tuple[bytes, dict | None]:
    """La firma de la decisión en hexadecimal y, en otra línea, la de la acción del backend en JSON."""
    decision, _, accion = texto.strip().partition("\n")
    firma_accion = json.loads(accion) if accion.strip() else None
    if firma_accion is not None and not firma_accion_valida(firma_accion):
        raise ValueError("la firma de la acción no tiene la forma esperada")
    return bytes.fromhex(decision.strip()), firma_accion


def decidir(entorno: Mapping[str, str], argumentos: list[str], clave_publica: bytes | None,
            firma_texto: str) -> int:
    if len(argumentos) != 2 or argumentos[1] not in DECISIONES:
        print("uso: python3 -m brida_mcp confirmar <id> aprobar|cancelar (firma por stdin)", file=sys.stderr)
        return 2
    if clave_publica is None:
        print("sin clave pública de la app: ninguna decisión se acepta", file=sys.stderr)
        return 1
    cid, orden = argumentos
    decision = DECISIONES[orden]
    directorio = directorio_datos(entorno)
    confirmaciones = Confirmaciones(directorio / "confirmaciones", clave_publica)
    auditoria = Auditoria(ruta_auditoria(entorno))
    pendiente = confirmaciones.pendiente(cid)
    if pendiente is None:
        print("no hay ninguna acción pendiente con ese identificador", file=sys.stderr)
        return 1
    try:
        firma, firma_accion = leer_firmas(firma_texto)
        if decision == "aprobada":
            confirmaciones.aprobar(cid, firma, firma_accion)
        else:
            confirmaciones.cancelar(cid, firma)
    except (ValueError, FirmaInvalida):
        auditoria.registrar(herramienta=pendiente.get("herramienta"), nivel=pendiente.get("nivel"),
                            argumentos={}, estado="denegada", causa=Causa.VETO.value,
                            detalle="decisión sin firma válida de la app", confirmacion_id=cid)
        print("firma no válida", file=sys.stderr)
        return 1
    except KeyError:
        print("la acción pendiente caducó", file=sys.stderr)
        return 1
    nombre = pendiente.get("herramienta")
    # Misma regla que `nucleo._auditar`: la decisión no deja en la auditoría lo que escribió la persona. Los
    # argumentos del pendiente ya vienen sin sus textos libres.
    de_interfaz = herramienta_privada(nombre)
    privada = de_interfaz or pendiente.get("privada") is True
    auditoria.registrar(herramienta=nombre, nivel=pendiente.get("nivel"),
                        argumentos={} if de_interfaz else pendiente.get("argumentos") or {},
                        estado=decision, detalle=None if privada else pendiente.get("impacto"),
                        confirmado_por=ORIGEN_APP, confirmacion_id=cid)
    print(decision)
    return 0


def main(argumentos: Sequence[str] | None = None, clave_publica: bytes | None = CLAVE_PUBLICA_APP,
         entorno: Mapping[str, str] | None = None) -> int:
    args = list(sys.argv[1:] if argumentos is None else argumentos)
    entorno = os.environ if entorno is None else entorno
    clave_publica = clave_publica_efectiva(entorno, clave_publica)
    if args[:1] == ["confirmar"]:
        return decidir(entorno, args[1:], clave_publica, sys.stdin.read())
    if args in ([], ["serve"]):
        logging.basicConfig(level=logging.WARNING, stream=sys.stderr)
        bucle(Servidor(construir_invocador(entorno, clave_publica), idioma_activo(entorno)), sys.stdin, sys.stdout)
        return 0
    print("uso: python3 -m brida_mcp [serve | confirmar <id> aprobar|cancelar]", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
