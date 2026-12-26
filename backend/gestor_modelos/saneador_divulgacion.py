"""Política de divulgación del Asistente reparador: qué sale hacia un proveedor remoto.

La barrera es una lista positiva: solo se divulgan los campos previstos aquí y el resto se omite
(fallo cerrado). Los textos se redactan delegando en el único punto de verdad del backend
(`privacidad.sanear_texto`; DEC-SANEADOR) y aquí se sustituyen además los identificadores de la
propia máquina (usuario y hostname), que ningún patrón estructural conoce. Este módulo es
política, no un redactor nuevo: no define patrones propios. Nunca salen la conversación, el
entorno, credenciales, rutas personales, ni el `nombre` del adjunto ni la `referencia` de la
evidencia. Fallo cerrado en dos niveles: campo fuera de la lista y valor no clasifiable no salen;
tampoco todo texto que tras redactar sigue disparando `privacidad.detectar_datos_privados`.
"""
from __future__ import annotations

import getpass
import socket

from . import privacidad

VERSION_CONTRATO = 1

# Lista positiva: campos que pueden salir a un proveedor remoto. Los contenedores se recorren; los
# hoja, se redactan. `nombre` del adjunto y `referencia` de la evidencia (pueden llevar datos del
# equipo) y `version_contrato` (metadato interno) quedan fuera: todo campo no previsto se omite.
DIVULGABLES = frozenset({
    # contenedores estructurales (se recorren)
    "adjuntos", "evidencias", "hallazgos", "capacidad",
    # campos hoja divulgables (su texto se redacta)
    "id", "estado", "origen", "tipo", "fuente", "codigo",
    "bytes", "contexto", "local", "modalidades",
    "resumen", "modelo", "creado", "capturado",
})

# Tipos escalares seguros (no texto libre): se conservan tal cual.
_ESCALARES = (bool, int, float)


_OMITIR = object()   # centinela: el campo no sale del payload


def _identificadores_maquina() -> tuple[str, ...]:
    """Los identificadores propios de esta máquina (usuario y hostname): nunca salen de Brida."""
    identificadores = []
    try:
        usuario = getpass.getuser()
        if usuario:
            identificadores.append(usuario)
    except (OSError, ValueError):
        pass
    try:
        anfitrion = socket.gethostname()
        if anfitrion:
            identificadores.append(anfitrion)
    except (OSError, ValueError):
        pass
    return tuple(identificadores)


def sanear_texto(texto: str) -> str:
    """Redacta secretos y datos del equipo de un texto, delegando en el punto de verdad único."""
    limpio = privacidad.sanear_texto(str(texto))
    for identificador in _identificadores_maquina():
        limpio = limpio.replace(identificador, "<privado>")
    return limpio


def _recorrer(valor, ruta: str, retirar, omitidos: list, retirados: list):
    """Recorre el payload aplicando la lista positiva, la redacción y el fallo cerrado. Lo que no
    se puede clasificar, o lo que tras redactar sigue disparando la detección, se omite y se
    reporta; nunca se propaga sin sanear."""
    if isinstance(valor, dict):
        salida = {}
        for clave, hijo in valor.items():
            etiqueta = f"{ruta}.{clave}" if ruta else str(clave)
            if str(clave) in retirar:
                retirados.append(etiqueta)
                continue
            if str(clave) not in DIVULGABLES:
                omitidos.append(etiqueta)
                continue
            nuevo = _recorrer(hijo, etiqueta, retirar, omitidos, retirados)
            if nuevo is not _OMITIR:
                salida[clave] = nuevo
        return salida
    if isinstance(valor, list):
        salida = []
        for hijo in valor:
            nuevo = _recorrer(hijo, f"{ruta}[]", retirar, omitidos, retirados)
            if nuevo is not _OMITIR:
                salida.append(nuevo)
        return salida
    if isinstance(valor, str):
        limpio = sanear_texto(valor)
        if privacidad.detectar_datos_privados(limpio):
            omitidos.append(ruta or "?")   # falla cerrado: no se verifica limpio, no sale
            return _OMITIR
        return limpio
    if valor is None or isinstance(valor, _ESCALARES):
        return valor
    omitidos.append(ruta or "?")
    return _OMITIR


def _prevista(valor, nivel: int = 0) -> str:
    """Renderizado legible del payload saneado: exactamente lo que saldría al proveedor."""
    sangria = "  " * nivel
    if isinstance(valor, dict):
        partes = []
        for clave, hijo in valor.items():
            if isinstance(hijo, (dict, list)):
                partes.append(f"{sangria}{clave}:")
                partes.append(_prevista(hijo, nivel + 1))
            else:
                partes.append(f"{sangria}{clave}={hijo}")
        return "\n".join(partes)
    if isinstance(valor, list):
        partes = []
        for hijo in valor:
            if isinstance(hijo, (dict, list)):
                partes.append(f"{sangria}-")
                partes.append(_prevista(hijo, nivel + 1))
            else:
                partes.append(f"{sangria}- {hijo}")
        return "\n".join(partes)
    return f"{sangria}{valor}"


def saneador(datos, *, retirar=frozenset()) -> dict:
    """Sanea un payload del caso para su divulgación hacia un proveedor remoto.

    Devuelve `{version_contrato, datos, preview, omitidos, retirados, error}`. `retirar` es el
    conjunto de nombres de campo que la persona retira antes de enviar. Fallo cerrado: todo campo
    fuera de la lista positiva, todo valor no clasifiable y todo texto que tras redactar sigue
    disparando la detección se omite y se reporta. Puro: no toca estado, red ni archivos.
    """
    omitidos: list = []
    retirados: list = []
    limpio = _recorrer(datos, "", retirar, omitidos, retirados)
    return {
        "version_contrato": VERSION_CONTRATO,
        "datos": limpio,
        "preview": _prevista(limpio),
        "omitidos": omitidos,
        "retirados": retirados,
        "error": None,
    }