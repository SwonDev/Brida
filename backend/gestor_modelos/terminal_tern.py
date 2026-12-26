"""Tern, el terminal donde Brida abre los programas: encontrarlo, instalarlo y dejarlo listo la primera vez.

- El que ya tenga la persona, esté donde esté, se usa y no se toca: ni sus ajustes, ni su versión, ni su OMP.
- El que instala Brida se configura una vez, antes de abrirlo. Después se actualiza solo y Brida no compite con él.
- Si la persona lo quita, Brida no lo vuelve a poner por su cuenta.
- Nunca se inicia sesión ni se acepta nada en nombre de la persona.
"""
from __future__ import annotations

import contextlib
import os
import plistlib
import shutil
import subprocess
import zipfile

from . import idioma, motores, pieza_publicada, rutas, util
from .pieza_publicada import ErrorPieza

PIEZA = "tern"
APP = "Tern.app"
IDENTIFICADOR = "so.stencil.tern"
EQUIPO = "VTLHGQC72S"
ARCHIVO = "Tern-{version}-macos-arm64.zip"
VECES_INSTALADO = 3   # lo que ocupa ya puesto, en veces lo que se descarga: 397 MB por un zip de 141
# La invitación a crear una cuenta y la guía de permisos de macOS: opcionales, y Tern las abre una vez por encima de lo que se
# acaba de abrir. Con estas marcas, las mismas que deja él, quedan en sus ajustes para cuando la persona quiera.
PRESENTACIONES = ("welcomed", "permissions-offered")
AJUSTES = os.path.join(rutas.H, "Library/Application Support/Tern")
# Junto a las tareas paradas a propósito, que están siempre en el Mac: habla de una app de este Mac, no de la biblioteca.
_REGISTRO = os.path.join(os.path.dirname(rutas.PARADAS_DELIBERADAS), "tern.json")


# ── Dónde está ──────────────────────────────────────────────────────────────────────────────────────────────

def carpetas_apps() -> list[str]:
    """Con la carpeta personal de una prueba, solo la suya: `/Applications` es la del Mac."""
    propia = os.path.join(rutas.H, "Applications")
    return [propia] if rutas.home_ajeno() else ["/Applications", propia]


def _info(app: str) -> dict:
    try:
        with open(os.path.join(app, "Contents/Info.plist"), "rb") as archivo:
            datos = plistlib.load(archivo)
    except (OSError, ValueError, plistlib.InvalidFileException):
        return {}
    return datos if isinstance(datos, dict) else {}


def _en_otra_carpeta() -> list[str]:
    if rutas.home_ajeno():
        return []
    try:
        salida = subprocess.run(["/usr/bin/mdfind", f"kMDItemCFBundleIdentifier == '{IDENTIFICADOR}'"],
                                capture_output=True, text=True, timeout=10).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    return [ruta for ruta in salida.splitlines() if ruta.endswith(".app") and "/.Trash" not in ruta]


def localizar() -> str | None:
    """En Aplicaciones la puso la persona. En cualquier otra carpeta vale solo si la firma su autor: una `Tern.app` puede venir
    dentro de algo descargado, y el nombre y el identificador los elige quien la hace."""
    habituales = [os.path.join(carpeta, APP) for carpeta in carpetas_apps()]
    hallada = next((app for app in habituales if _info(app).get("CFBundleIdentifier") == IDENTIFICADOR), None)
    return hallada or next((app for app in _en_otra_carpeta() if pieza_publicada.firmada(app, IDENTIFICADOR, EQUIPO)), None)


# ── Lo que Brida recuerda ───────────────────────────────────────────────────────────────────────────────────

def _registro() -> dict:
    datos = util.leer_json(_REGISTRO, {})
    return datos if isinstance(datos, dict) else {}


def _anotar(**campos) -> None:
    antes = _registro()
    if (ahora := {"version_contrato": 1, **antes, **campos}) != antes:
        util.guardar_json(_REGISTRO, ahora)


def lo_configuro_brida() -> bool:
    """¿El Tern de este Mac es el que instaló y dejó listo Brida?"""
    registro = _registro()
    return registro.get("configurado") is True and registro.get("puesto") is not None \
        and registro["puesto"] == localizar()


def estado() -> dict:
    """`retirada`: aquí hubo un Tern y ya no está, así que solo vuelve si la persona lo pide. Por eso se anota al verlo."""
    app = localizar()
    if app:
        with contextlib.suppress(OSError):
            _anotar(visto=True)
    return {"instalada": app is not None, "version": _info(app).get("CFBundleShortVersionString") if app else None,
            "ruta": app, "retirada": app is None and _registro().get("visto") is True}


# ── Instalarlo ──────────────────────────────────────────────────────────────────────────────────────────────

def _destino() -> str:
    """`/Applications` si se puede escribir sin pedir permiso de administrador y, si no, la de la persona."""
    return next((c for c in carpetas_apps()[:-1] if rutas.sonda_escritura(c) == rutas.SI), carpetas_apps()[-1])


def _configurar() -> bool:
    """Los primeros ajustes de Tern. Si ya tiene carpeta, la persona lo usó antes y no se escribe nada."""
    os.makedirs(os.path.dirname(AJUSTES), exist_ok=True)
    try:
        os.mkdir(AJUSTES, 0o700)
    except FileExistsError:
        return False
    util.guardar_json(os.path.join(AJUSTES, "settings.json"), {
        "language": idioma.de_la_persona(), "agent_command": "omp", "auto_update": True, "crash_reports": False})
    for marca in PRESENTACIONES:
        with open(os.path.join(AJUSTES, marca), "w", encoding="utf-8"):
            pass
    return True


def instalar(fila: dict) -> str:
    """Devuelve `ya_estaba` o `instalada`."""
    if localizar():
        _anotar(visto=True)
        return "ya_estaba"
    carpeta = _destino()
    os.makedirs(carpeta, exist_ok=True)
    publicacion = pieza_publicada.ultima(fila, ARCHIVO)
    # Se prepara junto a su sitio para que entre de una vez, ya comprobado.
    etapa = os.path.join(carpeta, ".brida-tern")
    shutil.rmtree(etapa, ignore_errors=True)
    try:
        archivo = pieza_publicada.descargar(PIEZA, publicacion, ocupa=(1 + VECES_INSTALADO) * publicacion.bytes)
        os.mkdir(etapa, 0o700)
        try:
            motores._extraer_zip(archivo, etapa)
        except (motores.SinMotor, zipfile.BadZipFile) as error:
            raise ErrorPieza("no_valida", PIEZA) from error
        nueva = os.path.join(etapa, APP)
        if _info(nueva).get("CFBundleShortVersionString") != publicacion.version \
                or not pieza_publicada.firmada(nueva, IDENTIFICADOR, EQUIPO):
            raise ErrorPieza("no_valida", PIEZA)
        configurado = _configurar()
        puesto = os.path.join(carpeta, APP)
        try:
            os.rename(nueva, puesto)
        except OSError:
            if configurado:
                shutil.rmtree(AJUSTES, ignore_errors=True)
            raise
        _anotar(visto=True, puesto=puesto, configurado=configurado)
    finally:
        shutil.rmtree(etapa, ignore_errors=True)
        pieza_publicada.limpiar(PIEZA)
    return "instalada"
