"""Diálogos de macOS (osascript) para las acciones del menú.

Los textos van como argumentos del guion (`on run argv`), nunca dentro del código AppleScript: un nombre de
modelo o un mensaje de error no puede inyectar órdenes. Salen en el idioma de la orden. Lo que escribe el usuario vuelve por stdout.
"""
from __future__ import annotations

import subprocess

from .idioma_frases import dicho

TITULO = "Gestor de modelos"

_TEXTO = """on run argv
  set r to display dialog (item 1 of argv) default answer (item 3 of argv) with title (item 2 of argv) ¬
    buttons {(item 5 of argv), (item 4 of argv)} default button (item 4 of argv) cancel button (item 5 of argv) with icon note
  return text returned of r
end run"""
_OCULTO = """on run argv
  set r to display dialog (item 1 of argv) default answer "" with hidden answer with title (item 2 of argv) ¬
    buttons {(item 4 of argv), (item 3 of argv)} default button (item 3 of argv) cancel button (item 4 of argv) with icon note
  return text returned of r
end run"""
# El icono va escrito en el guion: `with icon (item N of argv)` con «caution» falla con -192 («no se encuentra un
# recurso», comprobado), porque un texto se toma como nombre de recurso y no como la constante.
_CONFIRMAR = """on run argv
  display dialog (item 1 of argv) with title (item 2 of argv) buttons {(item 4 of argv), (item 3 of argv)} ¬
    default button (item 3 of argv) cancel button (item 4 of argv) with icon note
  return "si"
end run"""
_CONFIRMAR_PELIGRO = """on run argv
  display dialog (item 1 of argv) with title (item 2 of argv) buttons {(item 4 of argv), (item 3 of argv)} ¬
    default button (item 4 of argv) cancel button (item 4 of argv) with icon caution
  return "si"
end run"""
_AVISAR = """on run argv
  display dialog (item 1 of argv) with title (item 2 of argv) buttons {(item 3 of argv)} default button (item 3 of argv)
end run"""


def _osa(guion: str, *args: str) -> tuple[int, str]:
    r = subprocess.run(["/usr/bin/osascript", "-e", guion, *args], capture_output=True, text=True, timeout=900)
    return r.returncode, r.stdout.strip()


def pedir_texto(texto: str, defecto: str = "", boton: str = "Aceptar", titulo: str = TITULO) -> str | None:
    rc, out = _osa(_TEXTO, dicho(texto), dicho(titulo), defecto, dicho(boton), dicho("Cancelar"))
    return out if rc == 0 and out else None


def pedir_oculto(texto: str, titulo: str = "Vincular cuenta") -> str | None:
    rc, out = _osa(_OCULTO, dicho(texto), dicho(titulo), dicho("Vincular"), dicho("Cancelar"))
    return out if rc == 0 and out else None


def confirmar(texto: str, boton: str, titulo: str = TITULO, peligroso: bool = False) -> bool:
    """Con `peligroso`, el botón por defecto es «Cancelar» (Intro no confirma por accidente)."""
    rc, out = _osa(_CONFIRMAR_PELIGRO if peligroso else _CONFIRMAR, dicho(texto), dicho(titulo), dicho(boton), dicho("Cancelar"))
    return rc == 0 and out == "si"


def avisar(texto: str, titulo: str = TITULO) -> None:
    _osa(_AVISAR, dicho(texto), dicho(titulo), dicho("Aceptar"))


GUIONES = (_TEXTO, _OCULTO, _CONFIRMAR, _CONFIRMAR_PELIGRO, _AVISAR)   # las pruebas comprueban que compilan
