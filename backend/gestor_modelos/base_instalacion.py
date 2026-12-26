"""Instala las herramientas que Brida usa y que un Mac recién estrenado no trae.

La versión, el origen y la suma de cada una están fijados en `base_dependencias.json`. Se guardan en los runtimes de Brida,
donde las encuentra `base.ejecutable`; una copia del usuario nunca se cambia. Las herramientas de Apple las instala macOS.
Tern y OMP van aparte: se instala lo último que publican, en su sitio de siempre, y después se actualizan solos.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import urllib.error
import zipfile

from . import base, cua_driver, motores, pieza_publicada, programa_omp, rutas, terminal_tern, util
from .pieza_publicada import ErrorPieza

HERRAMIENTAS_APPLE = "herramientas-apple"
# Lo que se instala junto: FFmpeg sin ffprobe no basta para leer la duración de un vídeo.
PIEZAS = {"ffmpeg": ("ffmpeg", "ffprobe"), "bun": ("bun",)}
PUBLICADAS = {"tern": terminal_tern, "omp": programa_omp}
_HUMO_S = 60   # macOS revisa un ejecutable nuevo la primera vez que se abre


def _componentes(pieza: str) -> list[dict]:
    if pieza not in PIEZAS:
        raise ValueError(f"«{pieza}» no es una herramienta que instale Brida")
    filas = {f["id"]: f for f in base.cargar_manifiesto()["componentes"]}
    return [filas[ident] for ident in PIEZAS[pieza]]


def _presente(componente: dict) -> dict | None:
    """La copia que se usaría, sin preguntar a la red por avisos ni versiones."""
    return base._resolver(componente, path=None, casa=None, ejecutar=subprocess.run,
                          consultar=lambda *_: {"ultima": None, "avisos": None})


def _publicada(pieza: str) -> dict:
    return next(f for f in base.cargar_manifiesto()["componentes"] if f["id"] == pieza)


def estado() -> dict:
    piezas = []
    for pieza in PIEZAS:
        componentes = _componentes(pieza)
        halladas = [_presente(c) for c in componentes]
        piezas.append({"id": pieza, "instalada": all(halladas), "version": (halladas[0] or {}).get("version"),
                       "bytes": sum(c["bytes"] for c in componentes), "licencia": componentes[0]["licencia"]})
    piezas.append({"id": HERRAMIENTAS_APPLE, "instalada": rutas.herramientas_desarrollo(), "version": None,
                   "bytes": None, "licencia": None})
    for pieza, modulo in PUBLICADAS.items():
        fila = _publicada(pieza)
        piezas.append({"id": pieza, **modulo.estado(), "bytes": fila["bytes"],
                       "ocupa": modulo.VECES_INSTALADO * fila["bytes"], "licencia": fila["licencia"],
                       "bajados": pieza_publicada.bajados(pieza)})
    return {"version_contrato": 1, "estado": "ok", "error": None, "piezas": piezas}


def _instalar_componente(pieza: str, componente: dict) -> None:
    ident, version = componente["id"], componente["version_fijada"]
    carpeta = os.path.join(rutas.RUNTIMES, ident)
    destino = os.path.join(carpeta, version)
    etapa = f"{destino}.incoming"
    contenido = os.path.join(etapa, "contenido")
    shutil.rmtree(etapa, ignore_errors=True)
    os.makedirs(contenido)
    try:
        archivo = os.path.join(etapa, "descarga.zip")
        motores._descargar(componente["origen"], archivo, componente["sha256"], componente["bytes"])
        motores._extraer_zip(archivo, contenido)
        hallados = [os.path.join(c, ident) for c, _, archivos in os.walk(contenido) if ident in archivos]
        if len(hallados) != 1:
            raise ErrorPieza("no_valida", pieza)
        binario = os.path.join(etapa, ident)
        os.replace(hallados[0], binario)
        os.chmod(binario, 0o755)
        os.unlink(archivo)
        shutil.rmtree(contenido)
        sana, hallada, _ = base._humo(binario, componente["humo"]["argumentos"], plazo_s=_HUMO_S)
        if not sana or hallada is None or not base._misma_version(hallada, version) or not cua_driver.firma_valida(binario):
            raise ErrorPieza("no_valida", pieza)
        shutil.rmtree(destino, ignore_errors=True)
        os.rename(etapa, destino)
        motores.apuntar_actual(carpeta, version)
    finally:
        shutil.rmtree(etapa, ignore_errors=True)


def _abrir_instalador_apple() -> dict:
    if rutas.herramientas_desarrollo():
        return {"resultado": "ya_estaba"}
    try:
        r = subprocess.run(["/usr/bin/xcode-select", "--install"], capture_output=True, timeout=20)
    except (OSError, subprocess.SubprocessError) as e:
        raise ErrorPieza("apple", HERRAMIENTAS_APPLE) from e
    if r.returncode:
        raise ErrorPieza("apple", HERRAMIENTAS_APPLE)
    return {"resultado": "instalador_abierto"}


def _instalar_publicada(pieza: str) -> str:
    try:
        with util.candado(f"pieza-{pieza}"):
            return PUBLICADAS[pieza].instalar(_publicada(pieza))
    except OSError as e:
        raise ErrorPieza("sin_guardar", pieza) from e


def instalar(pieza: str) -> dict:
    """Instala `pieza` si la copia de Brida falta o es anterior a la fijada."""
    if pieza == HERRAMIENTAS_APPLE:
        return {"version_contrato": 1, "estado": "ok", "error": None, "pieza": pieza, **_abrir_instalador_apple()}
    if pieza in PUBLICADAS:
        return {"version_contrato": 1, "estado": "ok", "error": None, "pieza": pieza,
                "resultado": _instalar_publicada(pieza)}
    componentes = _componentes(pieza)
    if not motores.destino_instalable(rutas.RUNTIMES):
        raise ErrorPieza("destino", pieza)
    resultado = "ya_estaba"
    try:
        os.makedirs(rutas.RUNTIMES, exist_ok=True)
        with util.candado(f"pieza-{pieza}"):
            for componente in componentes:
                if _al_dia(componente):
                    continue
                _instalar_componente(pieza, componente)
                resultado = "instalada"
    except (motores.SinMotor, zipfile.BadZipFile) as e:
        raise ErrorPieza("no_valida", pieza) from e
    except (urllib.error.URLError, TimeoutError) as e:
        raise ErrorPieza("red", pieza) from e
    except OSError as e:
        raise ErrorPieza("destino", pieza) from e
    return {"version_contrato": 1, "estado": "ok", "error": None, "pieza": pieza, "resultado": resultado}


def _al_dia(componente: dict) -> bool:
    """¿Está la copia de Brida, funciona y no es anterior a la fijada?"""
    propia = os.path.join(rutas.RUNTIMES, componente["id"], "actual", componente["id"])
    if not os.path.isfile(propia):
        return False
    sana, version, _ = base._humo(propia, componente["humo"]["argumentos"], plazo_s=_HUMO_S)
    return sana and base._version_suficiente(version, componente["version_fijada"])


def asegurar(ident: str) -> str:
    """La ruta de la herramienta; si no hay ninguna que se pueda usar, instala la de Brida."""
    ruta = base.ejecutable(ident)
    if ruta:
        return ruta
    pieza = next(p for p, componentes in PIEZAS.items() if ident in componentes)
    instalar(pieza)
    ruta = base.ejecutable(ident)
    if not ruta:
        raise ErrorPieza("no_valida", pieza)
    return ruta


def despachar(argv: list[str]) -> dict:
    """`base piezas --json`, `base instalar <pieza> --json` y `base preparar omp --json`."""
    match argv[1:]:
        case ["piezas", "--json"]:
            return estado()
        case ["instalar" | "preparar" as orden, pieza, "--json"] if orden == "instalar" or pieza == programa_omp.PIEZA:
            try:
                if orden == "instalar":
                    return instalar(pieza)
                return {"version_contrato": 1, "estado": "ok", "error": None, "pieza": pieza, **programa_omp.preparar()}
            except ErrorPieza as e:
                return {"version_contrato": 1, "estado": "error", "pieza": pieza,
                        "error": {"codigo": e.codigo, "mensaje": str(e)}}
    raise ValueError("base admite estado|piezas|instalar <pieza>|preparar omp --json")
