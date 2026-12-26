#!/usr/bin/env python3
"""Prepara la colección de iconos de Brida para el paquete.

Lee `marca/iconos/coleccion.json`, comprueba que cada icono tenga sus textos en
español, inglés y chino, que todo lo que declara exista y que no sobre nada en
su carpeta, y deja en el destino el manifiesto, un PNG de 512 px por icono y,
si las trae, sus miniaturas de 32 y 16 px (`<id>-32.png` y `<id>-16.png`).
Si la marca todavía no trae colección, deja un manifiesto vacío.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import struct
import subprocess
import sys
from pathlib import Path, PurePosixPath

IDIOMAS = ("es", "en", "zh-Hans")
IGNORAR = {".DS_Store"}
MINIATURAS = {"miniatura-32": 32, "miniatura-16": 16}


class ErrorPreparacion(Exception):
    pass


def dimensiones_png(ruta: Path) -> tuple[int, int] | None:
    try:
        with ruta.open("rb") as archivo:
            cabecera = archivo.read(24)
    except OSError:
        return None
    if len(cabecera) < 24 or cabecera[:8] != b"\x89PNG\r\n\x1a\n" or cabecera[12:16] != b"IHDR":
        return None
    ancho, alto = struct.unpack(">II", cabecera[16:24])
    return ancho, alto


def texto_no_vacio(valor: object) -> bool:
    return isinstance(valor, str) and bool(valor.strip())


def id_valido(identificador: str) -> bool:
    return (bool(identificador) and identificador not in (".", "..")
            and "/" not in identificador and "\\" not in identificador
            and not any(ord(c) < 32 or ord(c) == 127 for c in identificador))


def resolver_entrada(iconos: Path, marca: Path, ident: str, campo: str, ruta: str,
                     errores: list[str]) -> Path | None:
    """Resuelve una ruta del manifiesto y comprueba que esté dentro de la carpeta del icono."""
    carpeta_icono = (iconos / ident).resolve()
    limpia = ruta.strip()
    if not limpia or limpia.startswith("/") or "\\" in limpia:
        errores.append(f"icono «{ident}»: la ruta de {campo} «{ruta}» debe ser relativa a marca/iconos/{ident}/")
        return None
    partes = PurePosixPath(limpia).parts
    if ".." in partes or "." in partes:
        errores.append(f"icono «{ident}»: la ruta de {campo} «{ruta}» no puede salir de marca/iconos/{ident}/")
        return None
    bases = (iconos, marca, marca.parent)
    candidato = None
    for base in bases:
        propuesto = base / limpia
        if propuesto.exists():
            candidato = propuesto
            break
    if candidato is None:
        errores.append(f"icono «{ident}»: falta el archivo «{limpia}» de {campo}")
        return None
    resuelto = candidato.resolve()
    try:
        relativo = resuelto.relative_to(carpeta_icono)
    except ValueError:
        errores.append(f"icono «{ident}»: el archivo de {campo} «{limpia}» debe estar dentro de marca/iconos/{ident}/")
        return None
    if not relativo.parts:
        errores.append(f"icono «{ident}»: la ruta de {campo} «{ruta}» no señala un archivo")
        return None
    return resuelto


def validar_manifiesto(iconos: Path, marca: Path, datos: object) -> tuple[list[dict], dict[str, list[Path]]]:
    if not isinstance(datos, list):
        raise ErrorPreparacion("coleccion.json: la raíz debe ser una lista de iconos")
    errores: list[str] = []
    vistos: set[str] = set()
    iconos_validos: list[dict] = []
    for indice, entrada in enumerate(datos):
        if not isinstance(entrada, dict):
            errores.append(f"coleccion.json: la entrada {indice + 1} no es un objeto")
            continue
        ident = entrada.get("id")
        if not texto_no_vacio(ident) or not id_valido(ident.strip()):
            errores.append(f"coleccion.json: la entrada {indice + 1} no tiene un id válido")
            continue
        ident = ident.strip()
        if ident in vistos:
            errores.append(f"coleccion.json: el id «{ident}» está repetido")
            continue
        vistos.add(ident)
        if not texto_no_vacio(entrada.get("familia")):
            errores.append(f"icono «{ident}»: falta el campo «familia»")
        for campo_texto in ("nombre", "descripcion"):
            valor = entrada.get(campo_texto)
            if not isinstance(valor, dict):
                errores.append(f"icono «{ident}»: falta el campo «{campo_texto}» en los tres idiomas")
                continue
            for idioma in IDIOMAS:
                if not texto_no_vacio(valor.get(idioma)):
                    errores.append(f"icono «{ident}»: falta «{campo_texto}» en {idioma}")
        if not texto_no_vacio(entrada.get("arte")):
            errores.append(f"icono «{ident}»: falta el campo «arte»")
        for opcional in MINIATURAS:
            if opcional in entrada and entrada[opcional] is not None and not texto_no_vacio(entrada[opcional]):
                errores.append(f"icono «{ident}»: el campo «{opcional}» debe ser una ruta no vacía")
        iconos_validos.append(entrada)

    if errores:
        raise ErrorPreparacion("\n".join(errores))

    esperados: dict[str, list[Path]] = {}
    for entrada in iconos_validos:
        ident = entrada["id"].strip()
        carpeta = iconos / ident
        if not carpeta.is_dir():
            errores.append(f"icono «{ident}»: falta la carpeta marca/iconos/{ident}/")
            esperados[ident] = []
            continue
        rutas: list[Path] = []
        for campo in ("arte", *MINIATURAS):
            valor = entrada.get(campo)
            if not texto_no_vacio(valor):
                continue
            resuelta = resolver_entrada(iconos, marca, ident, campo, valor, errores)
            if resuelta is None:
                continue
            rutas.append(resuelta)
            lado = MINIATURAS.get(campo)
            if lado and dimensiones_png(resuelta) != (lado, lado):
                errores.append(f"icono «{ident}»: {campo} debe ser un PNG de {lado} × {lado}")
        esperados[ident] = rutas

    if errores:
        raise ErrorPreparacion("\n".join(errores))

    # Nada que no esté declarado: ni archivos sueltos ni carpetas de iconos que no aparecen.
    en_manifiesto = {entrada["id"].strip() for entrada in iconos_validos}
    for entrada in sorted(iconos.iterdir(), key=lambda p: p.name):
        nombre = entrada.name
        if nombre == "coleccion.json" or nombre in IGNORAR:
            continue
        if entrada.is_dir() and nombre in en_manifiesto:
            continue
        errores.append(f"sobra «marca/iconos/{nombre}»: no está declarado en coleccion.json")

    for entrada in iconos_validos:
        ident = entrada["id"].strip()
        carpeta = (iconos / ident).resolve()
        declaradas = {ruta for ruta in esperados.get(ident, [])}
        declaradas_rel: set[str] = set()
        directorios_rel: set[str] = set()
        for ruta in declaradas:
            rel = ruta.relative_to(carpeta).as_posix()
            declaradas_rel.add(rel)
            if ruta.is_dir():
                directorios_rel.add(rel)
        for raiz, dirs, archivos in os.walk(carpeta):
            dirs[:] = sorted(d for d in dirs if d not in IGNORAR)
            archivos = sorted(a for a in archivos if a not in IGNORAR)
            base = Path(raiz).relative_to(carpeta)
            for nombre in dirs + archivos:
                rel = (base / nombre).as_posix()
                if rel in declaradas_rel or any(rel == d or rel.startswith(d + "/") for d in directorios_rel):
                    continue
                errores.append(f"sobra «marca/iconos/{ident}/{rel}»: no está declarado en coleccion.json")

    if errores:
        raise ErrorPreparacion("\n".join(errores))
    return iconos_validos, esperados


def preparar_icono(origen: Path, destino: Path, ident: str) -> None:
    if origen.suffix.lower() == ".png" and dimensiones_png(origen) == (512, 512):
        shutil.copyfile(origen, destino)
    else:
        sips = "/usr/bin/sips"
        if not Path(sips).is_file():
            raise ErrorPreparacion(f"icono «{ident}»: no se encontró sips para preparar «{origen}»")
        resultado = subprocess.run(
            [sips, "-s", "format", "png", "-z", "512", "512", str(origen), "--out", str(destino)],
            capture_output=True, text=True)
        if resultado.returncode != 0:
            detalle = (resultado.stderr or resultado.stdout).strip()
            raise ErrorPreparacion(f"icono «{ident}»: no se pudo preparar un PNG de 512 px de «{origen}»: {detalle}")
    medidas = dimensiones_png(destino)
    if medidas != (512, 512):
        raise ErrorPreparacion(f"icono «{ident}»: el PNG preparado mide {medidas}, no 512 × 512")


def limpiar(destino: Path) -> None:
    if destino.is_dir() and not destino.is_symlink():
        shutil.rmtree(destino)
    elif destino.exists() or destino.is_symlink():
        destino.unlink()
    destino.mkdir(parents=True, exist_ok=True)


def preparar(marca: Path, destino: Path) -> int:
    marca = marca.resolve()
    iconos = marca / "iconos"
    try:
        if not iconos.exists():
            limpiar(destino)
            (destino / "coleccion.json").write_text("[]\n", encoding="utf-8")
            print("Iconos de la colección: la marca no trae colección; se empaqueta vacía.")
            return 0
        if not iconos.is_dir():
            raise ErrorPreparacion(f"«{iconos}» existe pero no es una carpeta")
        manifiesto = iconos / "coleccion.json"
        if not manifiesto.is_file():
            raise ErrorPreparacion(f"falta el manifiesto de la colección: «{manifiesto}»")
        try:
            datos = json.loads(manifiesto.read_text(encoding="utf-8"))
        except json.JSONDecodeError as error:
            raise ErrorPreparacion(
                f"coleccion.json no es un JSON válido (línea {error.lineno}, columna {error.colno}): {error.msg}") from error
        entradas, esperados = validar_manifiesto(iconos, marca, datos)
        limpiar(destino)
        try:
            for entrada in entradas:
                ident = entrada["id"].strip()
                origen = resolver_entrada(iconos, marca, ident, "arte", entrada["arte"], [])
                if origen is None or origen not in esperados[ident]:
                    raise ErrorPreparacion(f"icono «{ident}»: no se pudo resolver su arte")
                preparar_icono(origen, destino / f"{ident}.png", ident)
                for campo, lado in MINIATURAS.items():
                    if texto_no_vacio(entrada.get(campo)):
                        miniatura = resolver_entrada(iconos, marca, ident, campo, entrada[campo], [])
                        shutil.copyfile(miniatura, destino / f"{ident}-{lado}.png")
            shutil.copyfile(manifiesto, destino / "coleccion.json")
        except (ErrorPreparacion, OSError):
            shutil.rmtree(destino, ignore_errors=True)
            raise
        print(f"Iconos de la colección: {len(entradas)} icono(s) preparados en {destino}.")
        return 0
    except (ErrorPreparacion, OSError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


def main() -> int:
    analizador = argparse.ArgumentParser(description="Prepara la colección de iconos de Brida para el paquete.")
    ordenes = analizador.add_subparsers(dest="orden", required=True)
    preparar_orden = ordenes.add_parser("preparar", help="Valida el manifiesto y deja los PNG en el destino.")
    preparar_orden.add_argument("--marca", required=True, help="Carpeta marca del repositorio.")
    preparar_orden.add_argument("--destino", required=True, help="Carpeta de recursos del paquete.")
    argumentos = analizador.parse_args()
    return preparar(Path(argumentos.marca), Path(argumentos.destino))


if __name__ == "__main__":
    sys.exit(main())
