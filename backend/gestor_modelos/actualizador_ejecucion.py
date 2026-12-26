"""Ejecución del mantenedor, humo de versión y cambio atómico de enlaces.

El adaptador del actualizador inyecta el lanzador para pruebas; este módulo contiene la ejecución
por defecto y no decide qué motor, versión o raíz se pueden actualizar.
"""
from __future__ import annotations

import os
import re
import signal
import stat
import subprocess
import tempfile

from . import rutas

ESPERA_GRUPO = 5  # espera breve entre TERM y KILL del grupo del mantenedor colgado


def _matar_grupo(proc) -> None:
    """Mata y espera al grupo entero, incluidos nietos que ignoren TERM."""
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except OSError:
        pass                                   # el grupo ya no existe: nada que matar
    try:
        proc.wait(timeout=ESPERA_GRUPO)
    except subprocess.TimeoutExpired:
        pass
    try:
        os.killpg(proc.pid, signal.SIGKILL)    # siempre: un nieto que ignora TERM sigue vivo
    except OSError:
        pass
    try:
        proc.wait(timeout=ESPERA_GRUPO)
    except subprocess.TimeoutExpired:
        pass                                   # irrecuperable: ya se señalaron TERM y KILL


def _asegurar_brida_tmp() -> None:
    """Crea `rutas.BRIDA_TMP` (0700) si falta y valida que sea un directorio propio y no escribible por otros."""
    base = os.path.abspath(rutas.BRIDA_TMP)
    os.makedirs(base, mode=0o700, exist_ok=True)
    info = os.lstat(base)
    if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid()
            or (info.st_mode & 0o022)):
        raise RuntimeError(f"BRIDA_TMP no es un directorio seguro: {base}")


def _lanzar(orden, plazo) -> dict:
    """Ejecuta el comando con plazo y salida a un log temporal bajo `BRIDA_TMP`."""
    try:
        _asegurar_brida_tmp()
        fd, ruta_salida = tempfile.mkstemp(dir=rutas.BRIDA_TMP, prefix=".mantenedor-salida-", suffix=".log")
    except (OSError, RuntimeError) as exc:
        return {"codigo": None, "salida": str(exc)}
    try:
        with os.fdopen(fd, "w") as canal:
            try:
                proc = subprocess.Popen(orden, stdout=canal, stderr=subprocess.STDOUT,
                                        start_new_session=True, stdin=subprocess.DEVNULL)
            except OSError as exc:
                return {"codigo": None, "salida": str(exc)}
            try:
                proc.wait(timeout=plazo)        # devuelve al salir el líder, no al cerrar la salida
            except subprocess.TimeoutExpired:
                _matar_grupo(proc)
                return {"codigo": None, "timeout": True, "salida": "plazo agotado"}
            codigo = proc.returncode
            try:                                # tras salir el líder: limpiar supervivientes del grupo
                os.killpg(proc.pid, signal.SIGKILL)
            except OSError:
                pass                            # el grupo ya no existe: nada que limpiar
        try:
            with open(ruta_salida, encoding="utf-8", errors="replace") as f:
                salida = f.read()
        except OSError:
            salida = ""
        return {"codigo": codigo, "salida": salida or ""}
    finally:
        try:
            os.unlink(ruta_salida)              # el fichero temporal de la tarea no queda
        except OSError:
            pass


def _ejecutar(lanzar, orden, plazo) -> dict:
    """Normaliza salidas y excepciones del lanzador de producción y de sus dobles."""
    try:
        res = lanzar(orden, plazo)
    except subprocess.TimeoutExpired:
        return {"codigo": None, "timeout": True, "salida": "plazo agotado"}
    except Exception as exc:   # noqa: BLE001 — un doble que revienta cuenta como fallo, no como ejecución
        return {"codigo": None, "salida": str(exc)}
    return res if isinstance(res, dict) else {"codigo": res, "salida": ""}


def _humo(lanzar, ruta, plazo, esperada=None) -> tuple[bool, str, str]:
    """Exige salida cero y una versión completa; distingue fallo de ejecución y de versión."""
    if not ruta:
        return False, "sin binario que humear", "entorno"
    res = _ejecutar(lanzar, [ruta, "--version"], plazo)
    salida = str(res.get("salida") or "")
    if res.get("codigo") is None:
        # plazo agotado o el binario no arrancó: fallo del entorno, no de la versión.
        motivo = f"el humo salió con código {res.get('codigo')}"
        return False, motivo + (f" ({salida.strip()})" if salida.strip() else ""), "entorno"
    if res.get("codigo") != 0:
        motivo = f"el humo salió con código {res.get('codigo')}"
        return False, motivo + (f" ({salida.strip()})" if salida.strip() else ""), "version"
    # La versión se compara como token completo: «1.1» no coincide con «1.10.0».
    if esperada is not None and not re.search(
            r"(?<![\w.])v?" + re.escape(str(esperada)) + r"(?![\w.])", salida):
        return False, f"el humo no declara la versión {esperada} (dio: {salida.strip() or 'nada'})", "version"
    return True, salida, "version"


def _enlazar_atomic(raiz, nombre, destino) -> None:
    """Cambia un enlace con `symlink` temporal y `os.replace`; el activo nunca queda a medias."""
    temporal = os.path.join(raiz, f".{nombre}.{os.getpid()}.tmp")
    if os.path.lexists(temporal):
        os.unlink(temporal)
    os.symlink(str(destino), temporal)
    try:
        os.replace(temporal, os.path.join(raiz, nombre))
    except OSError:
        try:
            os.unlink(temporal)      # el intento fallido no deja residuo ni tapa la causa
        except OSError:
            pass
        raise
