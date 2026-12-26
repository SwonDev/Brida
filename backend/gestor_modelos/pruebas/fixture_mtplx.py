"""Confinamiento de fixtures MTPLX a la carpeta temporal de una prueba.

El fixture sirve para detectar deriva en los archivos que Brida inspecciona. No es una
instalación del runtime y nunca se busca ni se enlaza un runtime externo.
"""
from __future__ import annotations

import os
import shutil
import stat
from pathlib import Path


def _dentro(candidata: Path, raiz: Path) -> bool:
    try:
        return os.path.commonpath((str(candidata), str(raiz))) == str(raiz)
    except ValueError:
        return False


def _componentes_sin_enlaces(raiz: Path, relativa: Path) -> str | None:
    actual = raiz
    for componente in relativa.parts:
        if componente in ("", "."):
            continue
        actual = actual / componente
        try:
            modo = actual.lstat().st_mode
        except FileNotFoundError:
            return f"la ruta del fixture no existe dentro de GESTOR_PRUEBA: {actual.name}"
        except OSError as error:
            return f"no se pudo inspeccionar el fixture dentro de GESTOR_PRUEBA ({type(error).__name__})"
        if stat.S_ISLNK(modo):
            return "el fixture contiene un enlace simbólico y se omiten las guardas MTPLX"
    return None


def resolver_en_gestor_prueba(
    configurada: str | os.PathLike[str] | None,
    gestor_prueba: str | os.PathLike[str] | None,
) -> tuple[str | None, str | None]:
    """Devuelve la raíz solo si la ruta absoluta y su resolve quedan dentro del sandbox.

    La contención léxica se comprueba antes de resolve(): una ruta externa se rechaza sin
    consultar sus componentes, lo que evita incluso lecturas accidentales del HOME real.
    También se rechazan enlaces simbólicos en la ruta candidata para impedir escapes.
    """
    if not configurada:
        return None, "no hay MTPLX_RUNTIME_READONLY_ROOT configurado"
    if not gestor_prueba:
        return None, "GESTOR_PRUEBA no está definido; no se consultan rutas canónicas"

    ruta_texto = os.fspath(configurada)
    sandbox_texto = os.fspath(gestor_prueba)
    if not os.path.isabs(ruta_texto) or not os.path.isabs(sandbox_texto):
        return None, "las rutas del fixture deben ser absolutas"

    # abspath normaliza '..' sin seguir enlaces ni consultar el destino.
    sandbox_lexico = Path(os.path.abspath(sandbox_texto))
    candidata_lexica = Path(os.path.abspath(ruta_texto))
    if not _dentro(candidata_lexica, sandbox_lexico):
        return None, "MTPLX_RUNTIME_READONLY_ROOT queda fuera de GESTOR_PRUEBA"

    try:
        sandbox_real = sandbox_lexico.resolve(strict=True)
    except OSError as error:
        return None, f"no se pudo resolver GESTOR_PRUEBA ({type(error).__name__})"

    relativa = Path(os.path.relpath(candidata_lexica, sandbox_lexico))
    motivo = _componentes_sin_enlaces(sandbox_real, relativa)
    if motivo:
        return None, motivo

    try:
        candidata_real = candidata_lexica.resolve(strict=True)
    except OSError as error:
        return None, f"no se pudo resolver el fixture confinado ({type(error).__name__})"
    if not _dentro(candidata_real, sandbox_real):
        return None, "el resolve() de MTPLX_RUNTIME_READONLY_ROOT sale de GESTOR_PRUEBA"
    if not candidata_real.is_dir():
        return None, "MTPLX_RUNTIME_READONLY_ROOT no es una carpeta"
    return str(candidata_real), None


def copiar_arbol_sin_enlaces(
    origen: str | os.PathLike[str], destino: str | os.PathLike[str], gestor_prueba: str | os.PathLike[str]
) -> None:
    """Copia un fixture versionado y rechaza cualquier enlace simbólico de origen."""
    fuente = Path(origen)
    destino_texto = os.fspath(destino)
    sandbox_texto = os.fspath(gestor_prueba)
    if not os.path.isabs(destino_texto) or not os.path.isabs(sandbox_texto):
        raise ValueError("el destino del fixture debe usar rutas absolutas")
    sandbox_lexico = Path(os.path.abspath(sandbox_texto))
    destino_path = Path(os.path.abspath(destino_texto))
    if not _dentro(destino_path, sandbox_lexico):
        raise ValueError("el destino del fixture queda fuera de GESTOR_PRUEBA")
    sandbox_real = sandbox_lexico.resolve(strict=True)
    relativa = Path(os.path.relpath(destino_path, sandbox_lexico))
    motivo = _componentes_sin_enlaces(sandbox_real, relativa.parent)
    if motivo:
        raise ValueError(motivo)
    if not fuente.is_dir() or fuente.is_symlink():
        raise ValueError("el origen del fixture MTPLX no es una carpeta segura")
    for carpeta, directorios, archivos in os.walk(fuente, topdown=True, followlinks=False):
        raiz = Path(carpeta)
        for nombre in (*directorios, *archivos):
            entrada = raiz / nombre
            if entrada.is_symlink():
                raise ValueError("el fixture MTPLX de origen contiene un enlace simbólico")
    if destino_path.exists() or destino_path.is_symlink():
        raise FileExistsError("el destino del fixture MTPLX ya existe")
    shutil.copytree(fuente, destino_path, symlinks=False, copy_function=shutil.copy2)
    raiz, motivo = resolver_en_gestor_prueba(destino_path, sandbox_lexico)
    if not raiz:
        shutil.rmtree(destino_path, ignore_errors=True)
        raise ValueError(motivo or "el destino del fixture no quedó confinado")
