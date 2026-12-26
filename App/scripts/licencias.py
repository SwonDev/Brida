#!/usr/bin/env python3
"""Inventario de todo lo ajeno que viaja dentro de Brida.app.

Reúne los crates que enlaza el binario `brida`, los paquetes Swift, el intérprete de Python con sus
paquetes y bibliotecas, las fuentes, los iconos y los pesos incluidos. De ese inventario salen el
archivo que enseña «Acerca de», el texto de licencias, el SBOM y la puerta que impide publicar algo
sin su licencia. Lo que la puerta no sabe clasificar, falla.

    licencias.py generar --ruedas CARPETA     reescribe terceros.json (tras cambiar una dependencia)
    licencias.py comprobar                    falla si falta, sobra o es incompatible algo
    licencias.py terminal                     pone al día lo que lleva dentro el motor del terminal
    licencias.py texto DESTINO                escribe las licencias en un único archivo de texto
    licencias.py sbom DESTINO --version V     escribe el inventario CycloneDX
    licencias.py verificar-app Brida.app      contrasta el paquete ya montado con el inventario

`generar` y `comprobar` leen los crates con cargo, sin red; CARGO elige el ejecutable. Con `--crates
CARPETA`, `generar` guarda ahí los crates que un paquete de Python o un programa como uv lleva compilados
dentro, y los descarga si faltan comprobando su SHA-256.
Lo que no publica ningún gestor de paquetes se declara a mano en `App/licencias/declarados.json`.
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import re
import subprocess
import sys
import tarfile
import urllib.request
import uuid
import zipfile
from collections.abc import Callable, Iterator
from pathlib import Path

RAIZ = Path(__file__).resolve().parents[2]
TERCEROS = Path("App/Sources/GestorModelos/Resources/terceros.json")
DECLARADOS = Path("App/licencias/declarados.json")
REQUISITOS = Path("App/python/requisitos.txt")
# Lo que Brida descarga aparte, con su licencia.
MOTORES = Path("backend/gestor_modelos/motores.json")
BASE = Path("backend/gestor_modelos/base_dependencias.json")
LISTAS = Path("backend/gestor_modelos/catalogo_listas_bloqueo.json")
OBJETIVO = "aarch64-apple-darwin"
PAQUETE_RUST = "brida-puerta"
# Lo que acaba dentro de la app, compilado o copiado.
VIAJAN = ("App/Sources", "App/BarraBrida/Sources", "App/Vendor", "App/Resources", "App/mcp", "backend", "marca/barra",
          "marca/icono-final", "marca/iconos", "marca/logo")
# Además, lo que se publica como código: ahí también se busca quién dice adaptar algo ajeno.
CODIGO = ("App", "backend", "scripts", "entrega")
NO_VIAJAN = {"terminal", "Tests", "UITests", "pruebas", "tests", "casos", "app-cases", "herramientas", "target", "builds", "build",
             "dist", "capturas", "tmp", "__pycache__"}
# Tipos que escribimos nosotros. Cualquier otro necesita dueño en declarados.json.
TIPOS_PROPIOS = {".swift", ".metal", ".c", ".h", ".rs", ".py", ".sh", ".json", ".jsonl", ".toml", ".lock", ".in", ".txt",
                 ".md", ".plist", ".entitlements", ".xcstrings", ".yaml"}
TIPOS_DE_CODIGO = {".swift", ".metal", ".c", ".h", ".rs", ".py", ".sh", ".toml", ".js", ".ts", ""}
ARCHIVO_LICENCIA = re.compile(r"(licen[cs]e|copying|copyright|notice|unlicense)", re.I)
ORDEN = ("interprete", "programa", "swift", "crate", "python", "biblioteca", "modelo", "fuente", "iconos", "marcas")


class ErrorLicencias(Exception):
    """El inventario no se puede leer o no se puede completar."""


# Cómo dice un comentario que su código viene de otro sitio: un verbo de copia seguido de un nombre propio, un paquete o un
# nombre en minúsculas con punto o cifra, un enlace al código original, una revisión fijada o un aviso de autoría.
ORIGEN_AJENO = re.compile(r"""
    \b(?:port(?:ado|ada|e)?|adapta(?:do|da|dos|das|ción|ciones)?|reimplementa(?:do|da|ción)|reescri(?:to|ta|tura)
        |deriva(?:do|da|dos|das)|tomad[oa]s?|copiad[oa]s?|inspirad[oa]s?|basad[oa]s?|traducid[oa]s?|traducción
        |vendorizad[oa]|adapted|ported|derived|copied|taken|translated|inspired|based|vendored)
    (?:[ ]\w+){0,3}?[ ](?:de|del|desde|en|from|on|by|of)(?:[ ](?:el|la|los|las|the|código|concepto|proyecto)){0,2}[ ]
    [«"'`(]*(?!(?:Brida|Python|Rust|Swift|SwiftUI|macOS|Mac)\b)
    (?-i:[A-Z][\w.-]*[a-z\d]|[\w.-]+/[\w.-]+|[a-z\d]+-[a-z\d-]+
        |[a-z][a-z\d]*(?:\d|\.(?!(?:env|json|toml|ya?ml|txt|md|plist|sh)\b)[a-z])\w*)
    | \b(?:original|fuente|código|origen|source|code)\b[^\n]{0,20}?https?://(?:www\.)?
        (?:github|gitlab|codeberg|bitbucket)\.\w+/[\w.-]+/[\w.-]+
    | [\w.-]+/[\w.-]+[ ]@[0-9a-f]{7,}
    | \bcopyright[ ](?:\(c\)|©|\d{4}) | ©[ ]?\d{4} | SPDX-License-Identifier
    """, re.I | re.X)


# Licencias

def admitida(expresion: str, politica: dict) -> bool:
    """Una expresión SPDX se admite si alguna de sus alternativas lo está entera."""
    piezas = re.findall(r"\(|\)|[^\s()]+", expresion)
    posicion = 0

    def siguiente() -> str | None:
        return piezas[posicion] if posicion < len(piezas) else None

    def avanzar() -> str:
        nonlocal posicion
        if posicion >= len(piezas):
            raise ErrorLicencias(f"licencia incompleta: «{expresion}»")
        posicion += 1
        return piezas[posicion - 1]

    def simple() -> bool:
        pieza = avanzar()
        if pieza == "(":
            valor = alternativas()
            if avanzar() != ")":
                raise ErrorLicencias(f"paréntesis sin cerrar: «{expresion}»")
            return valor
        if pieza in {"AND", "OR", "WITH", ")"}:
            raise ErrorLicencias(f"licencia mal escrita: «{expresion}»")
        valor = pieza in politica["admitidas"]
        if siguiente() == "WITH":
            avanzar()
            valor = avanzar() in politica["excepciones_spdx"] and valor
        return valor

    def conjunto() -> bool:
        valor = simple()
        while siguiente() == "AND":
            avanzar()
            valor = simple() and valor
        return valor

    def alternativas() -> bool:
        valor = conjunto()
        while siguiente() == "OR":
            avanzar()
            valor = conjunto() or valor
        return valor

    resultado = alternativas()
    if siguiente() is not None:
        raise ErrorLicencias(f"licencia mal escrita: «{expresion}»")
    return resultado


# Fuentes del inventario

def leer_json(ruta: Path) -> dict:
    try:
        return json.loads(ruta.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise ErrorLicencias(f"no se puede leer {ruta}: {error}") from error


def leer_politica(raiz: Path) -> dict:
    return {**leer_json(raiz / DECLARADOS), "raiz": raiz}


def leer_texto(ruta: Path) -> str:
    try:
        return normalizar(ruta.read_text(encoding="utf-8", errors="replace"))
    except OSError as error:
        raise ErrorLicencias(f"falta el texto de licencia {ruta}: {error}") from error


def normalizar(texto: str) -> str:
    lineas = [linea.rstrip() for linea in texto.replace("\r\n", "\n").replace("\f", "\n").split("\n")]
    return "\n".join(lineas).strip("\n") + "\n"


def cargo(raiz: Path, *argumentos: str) -> str:
    orden = [os.environ.get("CARGO", "cargo"), *argumentos, "--locked", "--offline",
             "--manifest-path", str(raiz / "backend/rust/Cargo.toml")]
    try:
        return subprocess.run(orden, check=True, capture_output=True, text=True).stdout
    except (OSError, subprocess.CalledProcessError) as error:
        raise ErrorLicencias(f"cargo {argumentos[0]}: {getattr(error, 'stderr', '') or error}") from error


def crates(raiz: Path, propios: list[str]) -> list[dict]:
    """Los crates de otros autores que acaban dentro del binario `brida`, vengan del registro o de una carpeta.

    La lista sale de `cargo tree` para el paquete que se empaqueta: `cargo metadata` suma las
    características de todo el espacio de trabajo y nombraría crates que la app no lleva.
    """
    arbol = cargo(raiz, "tree", "--package", PAQUETE_RUST, "--edges", "normal", "--target", OBJETIVO,
                  "--prefix", "none", "--format", "{p}")
    enlazados = set(re.findall(r"^(\S+) v(\S+)", arbol, re.M))
    paquetes = json.loads(cargo(raiz, "metadata", "--format-version", "1", "--filter-platform", OBJETIVO))["packages"]
    resultado = []
    for paquete in paquetes:
        propio = paquete["source"] is None and paquete["name"] in propios
        if propio or (paquete["name"], paquete["version"]) not in enlazados:
            continue
        carpeta = Path(paquete["manifest_path"]).parent
        textos = [leer_texto(ruta) for ruta in sorted(carpeta.iterdir()) if ruta.is_file() and es_licencia(ruta.name)]
        resultado.append({"nombre": paquete["name"], "tipo": "crate", "version": paquete["version"],
                          "licencia": (paquete["license"] or "").replace("/", " OR "),
                          "origen": paquete["repository"] or f"https://crates.io/crates/{paquete['name']}",
                          "textos": textos})
    if not resultado:
        raise ErrorLicencias(f"cargo no encuentra dependencias de {PAQUETE_RUST}")
    return resultado


def es_licencia(nombre: str) -> bool:
    return bool(ARCHIVO_LICENCIA.search(nombre)) and Path(nombre).suffix not in {".rs", ".toml"}


def requisitos(raiz: Path) -> dict[str, tuple[str, set[str]]]:
    """Versión y huellas admitidas de cada paquete de Python fijado."""
    texto = (raiz / REQUISITOS).read_text(encoding="utf-8")
    bloques = re.findall(r"^([a-z0-9][a-z0-9._-]*)==([^\s\\;]+)(.*?)(?=^[a-z0-9]|\Z)", texto, re.M | re.S)
    return {nombre: (version, set(re.findall(r"sha256:([0-9a-f]+)", resto))) for nombre, version, resto in bloques}


def nombre_pypi(nombre: str) -> str:
    return re.sub(r"[-_.]+", "-", nombre).lower()


def rueda(ruta: Path, politica: dict, carpeta_crates: Path | None = None) -> dict:
    with zipfile.ZipFile(ruta) as archivo:
        componente = paquete_python(archivo.namelist(), archivo.read, politica)
    avisos = politica["ruedas"].get(componente["nombre"], {}).get("avisos", {})
    poner_avisos(componente.get("incluye", []), avisos, carpeta_crates, politica)
    return {**componente, "huella": hashlib.sha256(ruta.read_bytes()).hexdigest()}


def poner_avisos(piezas: list[dict], avisos: dict[str, str], carpeta_crates: Path | None, politica: dict) -> None:
    for pieza in piezas:
        if "sha256" in pieza:
            propios = [leer_texto(politica["raiz"] / avisos[pieza["nombre"]])] if pieza["nombre"] in avisos else []
            pieza["textos"] = propios or textos_de_crate(pieza, carpeta_crates)


def paquete_python(nombres: list[str], leer: Callable[[str], bytes], politica: dict) -> dict:
    """Lo que un paquete de Python dice de sí mismo, igual en su rueda que ya instalado."""
    ficha = next(n for n in nombres if n.endswith(".dist-info/METADATA"))
    info = ficha.rsplit("/", 1)[0]
    cabecera = leer(ficha).decode("utf-8").split("\n\n", 1)[0]
    campos = re.findall(r"^([A-Za-z-]+): (.*)$", cabecera, re.M)
    nombre = nombre_pypi(next(v for c, v in campos if c == "Name"))
    propio = politica["ruedas"].get(nombre, {})
    declarada = next((v for c, v in campos if c == "License-Expression"), "")
    licencia = propio.get("licencia") or declarada
    omitir = tuple(f"{info}/licenses/{parte}" for parte in propio.get("omitir_textos", ()))
    textos = [normalizar(leer(n).decode("utf-8", "replace")) for n in sorted(nombres)
              if n.startswith(f"{info}/licenses/") and not n.endswith("/") and not n.startswith(omitir or ("\0",))]
    incluye = []
    if any(n.endswith((".so", ".dylib")) for n in nombres):
        for sbom in (n for n in nombres if n.startswith(f"{info}/sboms/") and n.endswith(".json")):
            incluye += incluidos(json.loads(leer(sbom)), nombre, propio.get("ausentes", {}))
    enlaces = {c.split(",")[0].strip().lower(): c.split(",", 1)[1].strip()
               for clave, c in campos if clave == "Project-URL" and "," in c}
    origen = next((enlaces[c] for c in ("source", "source code", "repository", "homepage") if c in enlaces),
                  f"https://pypi.org/project/{nombre}/")
    # Lo que el paquete declara, tal cual: si una versión nueva cambia de licencia, un ajuste antiguo no lo tapa.
    dice = " · ".join(v for c, v in campos if c in {"License-Expression", "License"} or
                      (c == "Classifier" and v.startswith("License ::")))
    componente = {"nombre": nombre, "tipo": "python", "version": next(v for c, v in campos if c == "Version"),
                  "licencia": licencia, "origen": origen, "textos": textos, "declara": dice}
    if incluye:
        componente["incluye"] = incluye
    return componente


def descargado(direccion: str, sha256: str, carpeta: Path | None) -> Path:
    if carpeta is None:
        raise ErrorLicencias(f"falta {direccion.rsplit('/', 1)[1]}: usa --crates CARPETA")
    ruta = carpeta / direccion.rsplit("/", 1)[1]
    if not ruta.is_file():
        carpeta.mkdir(parents=True, exist_ok=True)
        peticion = urllib.request.Request(direccion, headers={"User-Agent": "licencias"})
        try:
            with urllib.request.urlopen(peticion, timeout=60) as respuesta:
                ruta.write_bytes(respuesta.read())
        except OSError as error:
            raise ErrorLicencias(f"no se puede descargar {direccion}: {error}") from error
    if hashlib.sha256(ruta.read_bytes()).hexdigest() != sha256:
        ruta.unlink()
        raise ErrorLicencias(f"{ruta.name} no tiene el SHA-256 declarado")
    return ruta


def textos_de_crate(pieza: dict, carpeta: Path | None) -> list[str]:
    """Los avisos de un crate compilado dentro de otro programa, que no los trae."""
    nombre = f"{pieza['nombre']}-{pieza['version']}"
    ruta = descargado(f"https://static.crates.io/crates/{pieza['nombre']}/{nombre}.crate", pieza["sha256"], carpeta)
    with tarfile.open(ruta) as archivo:
        return [normalizar(archivo.extractfile(m).read().decode("utf-8", "replace"))
                for m in sorted(archivo.getmembers(), key=lambda m: m.name)
                if m.isfile() and m.name.count("/") == 1 and es_licencia(m.name.split("/")[1])]


def incluidos(sbom: dict, duenno: str, ausentes: dict[str, str]) -> list[dict]:
    """Lo que un paquete nativo declara llevar compilado dentro."""
    vistos = {}
    for pieza in sbom.get("components", []):
        nombre = pieza["name"]
        if nombre in ausentes or nombre_pypi(nombre).startswith((duenno, "pil-")):
            continue
        licencias = [entrada.get("expression") or entrada["license"].get("id") or entrada["license"].get("name", "")
                     for entrada in pieza.get("licenses", [])]
        licencia = " AND ".join(f"({una})" if " OR " in una and len(licencias) > 1 else una for una in licencias)
        version = pieza.get("version") or ""
        vistos[nombre, version] = {"nombre": nombre, "tipo": "biblioteca", "version": version,
                                   "licencia": licencia.replace("/", " OR ")}
        huellas = [h["content"] for h in pieza.get("hashes", []) if h["alg"] == "SHA-256"]
        if pieza.get("purl", "").startswith("pkg:cargo/"):
            vistos[nombre, version]["tipo"] = "crate"
            # Sin huella es un crate del propio paquete, que no está publicado aparte.
            if huellas:
                vistos[nombre, version] |= {"sha256": huellas[0],
                                            "origen": f"https://crates.io/crates/{nombre}/{version}"}
    return [vistos[clave] for clave in sorted(vistos)]


def ruedas(raiz: Path, carpeta: Path, carpeta_crates: Path | None, politica: dict) -> list[dict]:
    fijados = {nombre: version for nombre, (version, _) in requisitos(raiz).items()}
    por_nombre = {nombre_pypi(ruta.name.split("-")[0]): ruta for ruta in carpeta.glob("*.whl")
                  if fijados.get(nombre_pypi(ruta.name.split("-")[0])) == ruta.name.split("-")[1]}
    faltan = sorted(set(fijados) - set(por_nombre))
    if faltan:
        raise ErrorLicencias(f"faltan ruedas en {carpeta}: {', '.join(faltan)}")
    return [rueda(por_nombre[nombre], politica, carpeta_crates) for nombre in sorted(fijados)]


def declarados(raiz: Path, politica: dict) -> list[dict]:
    resultado = []
    for declarado in politica["componentes"]:
        componente = {clave: declarado[clave] for clave in ("nombre", "tipo", "version", "licencia", "origen", "dentro_de")
                      if clave in declarado}
        if "version_de" in declarado:
            datos = leer_json(raiz / declarado["version_de"])
            if "componentes" in datos:
                datos = next(d for d in datos["componentes"] if d["id"] == declarado["nombre"])
                componente |= {"version": datos["version_fijada"], "huella": datos["sha256"]}
            else:
                componente["version"] = datos["version"]
        if "bloqueo" in declarado:
            # Lo compilado aparte: la huella de su bloqueo delata un inventario que se quedó atrás.
            carpeta = raiz / declarado["bloqueo"]
            componente |= {"version": version_de_tern(carpeta),
                           "huella": hashlib.sha256((carpeta / "Cargo.lock").read_bytes()).hexdigest()}
        if "rueda" in declarado:
            if f"-{componente['version']}-" not in declarado["rueda"]["url"]:
                raise ErrorLicencias(f"la rueda de {componente['nombre']} no es la de {componente['version']}")
            componente["rueda"] = declarado["rueda"]["sha256"]
        componente["textos"] = [leer_texto(raiz / ruta) for ruta in declarado["textos"]]
        resultado.append(componente)
    return resultado


def version_de_tern(carpeta: Path) -> str:
    hallada = re.search(r"^TERN_VERSION=(\S+)$", leer_texto(carpeta / "versiones.env"), re.M)
    if hallada is None:
        raise ErrorLicencias("backend/terminal/versiones.env no dice qué versión de Tern se usa")
    return hallada[1]


def piezas_del_terminal(raiz: Path, avisos: dict[str, str]) -> list[dict]:
    """Los crates ajenos que enlaza el terminal. Los de Tern van con su licencia; aquí, los de los demás."""
    def cargo_del_terminal(*argumentos: str) -> str:
        orden = [str(raiz / "backend/terminal/compilar.sh"), "cargo", *argumentos, "--locked"]
        try:
            return subprocess.run(orden, check=True, capture_output=True, text=True).stdout
        except (OSError, subprocess.CalledProcessError) as error:
            raise ErrorLicencias(f"terminal: {getattr(error, 'stderr', '') or error}") from error

    arbol = cargo_del_terminal("tree", "--package", "brida-terminal-motor", "--package", "brida-terminal-sesion",
                               "--edges", "normal", "--target", OBJETIVO, "--prefix", "none", "--format", "{p}")
    enlazados = set(re.findall(r"^(\S+) v(\S+)", arbol, re.M))
    paquetes = json.loads(cargo_del_terminal("metadata", "--format-version", "1", "--filter-platform", OBJETIVO))["packages"]
    piezas = []
    for paquete in sorted(paquetes, key=lambda p: (p["name"], p["version"])):
        carpeta = Path(paquete["manifest_path"]).parent
        de_tern = "/tern/lib/" in paquete["manifest_path"] or "/tern/app/" in paquete["manifest_path"]
        if de_tern or paquete["name"].startswith("brida-") or (paquete["name"], paquete["version"]) not in enlazados:
            continue
        textos = [leer_texto(ruta) for ruta in sorted(carpeta.iterdir()) if ruta.is_file() and es_licencia(ruta.name)]
        licencia = (paquete["license"] or "").replace("/", " OR ")
        piezas.append({"nombre": paquete["name"], "tipo": "crate", "version": paquete["version"], "licencia": licencia,
                       "origen": paquete["repository"] or f"https://crates.io/crates/{paquete['name']}", "textos": textos})
    # Hay quien publica el crate sin el archivo de licencia: es el de su repositorio.
    for pieza in piezas:
        if not pieza["textos"] and pieza["origen"].rstrip("/") in avisos:
            pieza["textos"] = [leer_texto(raiz / avisos[pieza["origen"].rstrip("/")])]
    return piezas


def con_piezas(componentes: list[dict], carpeta: Path | None, politica: dict) -> list[dict]:
    """Un programa que se copia ya compilado lista lo que lleva dentro en la rueda que lo publica en PyPI."""
    declaracion = {d["nombre"]: d for d in politica["componentes"] if "rueda" in d}
    for componente in componentes:
        propio = next((d for d in politica["componentes"] if d["nombre"] == componente["nombre"] and "bloqueo" in d), None)
        if propio:
            componente["incluye"] = piezas_del_terminal(politica["raiz"], propio.get("avisos", {}))
        if "rueda" in componente:
            propio = declaracion[componente["nombre"]]
            with zipfile.ZipFile(descargado(propio["rueda"]["url"], componente["rueda"], carpeta)) as archivo:
                sbom = next(n for n in archivo.namelist() if ".dist-info/sboms/" in n and n.endswith(".json"))
                componente["incluye"] = incluidos(json.loads(archivo.read(sbom)), componente["nombre"], {})
            poner_avisos(componente["incluye"], propio.get("avisos", {}), carpeta, politica)
    return componentes


def poner_terminal(raiz: Path) -> None:
    """Rehace en el inventario lo compilado aparte y deja lo demás como está, sin pedir las ruedas de Python."""
    politica = leer_politica(raiz)
    de_tern = {d["nombre"] for d in politica["componentes"] if "bloqueo" in d}
    nuevos = [c for c in declarados(raiz, politica) if c["nombre"] in de_tern or c.get("dentro_de") in de_tern]
    inventario = leer_json(raiz / TERCEROS)

    def con_textos(componente: dict) -> dict:
        entero = {**componente, "textos": [inventario["textos"][clave] for clave in componente["textos"]]}
        if "incluye" in componente:
            entero["incluye"] = [con_textos(p) if "textos" in p else p for p in componente["incluye"]]
        return entero

    quedan = [con_textos(c) for c in inventario["componentes"] if c["nombre"] not in de_tern and c.get("dentro_de") not in de_tern]
    escribir_json(raiz / TERCEROS, montar(quedan + con_piezas(nuevos, None, politica)))


def montar(componentes: list[dict]) -> dict:
    """Ordena los componentes y guarda cada texto una sola vez."""
    textos: dict[str, str] = {}

    def claves(propios: list[str]) -> list[str]:
        resultado = {hashlib.sha256(" ".join(texto.split()).encode()).hexdigest()[:16]: texto for texto in propios}
        for clave, texto in resultado.items():
            textos.setdefault(clave, texto)
        return list(resultado)

    salida = []
    for componente in sorted(componentes, key=lambda c: (ORDEN.index(c["tipo"]), c["nombre"].lower(),
                                                         c.get("version", ""), c.get("dentro_de", ""))):
        montado = {**componente, "textos": claves(componente["textos"])}
        if "incluye" in componente:
            montado["incluye"] = [{**pieza, "textos": claves(pieza["textos"])} if "textos" in pieza else pieza
                                  for pieza in componente["incluye"]]
        salida.append(montado)
    return {"componentes": salida, "textos": dict(sorted(textos.items()))}


# Comprobaciones

def identidad(componente: dict) -> tuple[str, str, str, str]:
    return (componente["tipo"], componente["nombre"], componente.get("version", ""), componente.get("dentro_de", ""))


def defectos_de_licencia(inventario: dict, politica: dict) -> list[str]:
    defectos = []
    for componente in inventario["componentes"]:
        nombre = f"{componente['nombre']} {componente.get('version', '')}".strip()
        for pieza, quien in [(componente, nombre), *((p, f"{nombre} › {p['nombre']}") for p in componente.get("incluye", []))]:
            try:
                if not pieza["licencia"]:
                    defectos.append(f"{quien}: sin licencia declarada")
                elif not admitida(pieza["licencia"], politica):
                    defectos.append(f"{quien}: licencia no admitida: {pieza['licencia']}")
            except ErrorLicencias as error:
                defectos.append(f"{quien}: {error}")
            # Lo compilado dentro que no trae huella propia va cubierto por los textos de quien lo contiene.
            if not pieza["textos"] if "textos" in pieza else "sha256" in pieza:
                defectos.append(f"{quien}: sin texto de licencia")
            defectos += [f"{quien}: falta el texto {clave}" for clave in pieza.get("textos", [])
                         if not inventario["textos"].get(clave, "").strip()]
    return defectos


def defectos_de_swift(raiz: Path, politica: dict) -> list[str]:
    conocidos = {c["nombre"].lower(): c for c in politica["componentes"] if c["tipo"] == "swift"}
    defectos = []
    for paquete in leer_json(raiz / "App/Package.resolved")["pins"]:
        declarado = conocidos.get(paquete["identity"].lower())
        version = paquete["state"].get("version") or paquete["state"]["revision"]
        if declarado is None or declarado["version"] != version:
            defectos.append(f"paquete Swift sin entrada: {paquete['identity']} {version}")
    carpetas = {c.get("carpeta") for c in conocidos.values()}
    manifiesto = (raiz / "App/Package.swift").read_text(encoding="utf-8")
    for carpeta in re.findall(r'\.package\(\s*(?:name:[^,]+,\s*)?path:\s*"([^"]+)"', manifiesto):
        if carpeta not in carpetas:
            defectos.append(f"paquete Swift local sin entrada: {carpeta}")
    return defectos


def defectos_de_descargados(raiz: Path) -> list[str]:
    """Lo que Brida descarga aparte con licencia GPL no va en el inventario, que es lo que viaja: tiene su fila en NOTICE."""
    motores = [m for m in leer_json(raiz / MOTORES).values() if isinstance(m, dict)]
    base = [c for c in leer_json(raiz / BASE)["componentes"] if c.get("instalable_propia")]
    listas = [leer_json(raiz / LISTAS)["conversor"]]
    filas = [linea for linea in leer_texto(raiz / "NOTICE").splitlines() if linea.startswith("|")]
    return [f"NOTICE no dice cómo se usa {nombre} ({programa['licencia']}), que se descarga aparte"
            for programa in motores + base + listas if "GPL" in programa.get("licencia", "")
            for nombre in [programa.get("nombre") or programa["id"]]
            if not any(re.search(rf"(?<!\w){re.escape(nombre)}(?!\w)", f, re.I) and programa["licencia"] in f for f in filas)]


def coincide(ruta: str, patron: str) -> bool:
    """Como un comodín de la terminal: `*` no cruza carpetas; `**` sí."""
    piezas = (".*" if p == "**" else "[^/]*" if p == "*" else re.escape(p) for p in re.split(r"(\*\*|\*)", patron))
    return re.fullmatch("".join(piezas), ruta) is not None


def recorrer(raiz: Path, bases: tuple[str, ...]) -> Iterator[str]:
    for base in bases:
        for carpeta, subcarpetas, archivos in os.walk(raiz / base):
            subcarpetas[:] = sorted(c for c in subcarpetas if c not in NO_VIAJAN and not c.startswith("."))
            for nombre in sorted(archivos):
                if not nombre.startswith("."):
                    yield (Path(carpeta) / nombre).relative_to(raiz).as_posix()


def es_codigo_o_datos(ruta: Path) -> bool:
    if ruta.suffix:
        return ruta.suffix.lower() in TIPOS_PROPIOS
    with ruta.open("rb") as archivo:
        return archivo.read(2) == b"#!"


def defectos_de_recursos(raiz: Path, politica: dict) -> list[str]:
    """Cada archivo que viaja es de un tipo que escribimos nosotros, es propio o tiene quien lo declare."""
    defectos = []
    usados: set[str] = set()
    for texto in recorrer(raiz, VIAJAN):
        duenno = None
        for componente in politica["componentes"]:
            for patron in componente.get("cubre", []):
                if coincide(texto, patron):
                    duenno = componente
                    usados.add(patron)
        propios = [patron for patron in politica["propios"] if coincide(texto, patron)]
        usados.update(propios)
        if duenno is None and not propios and not es_codigo_o_datos(raiz / texto):
            defectos.append(f"recurso sin entrada: {texto}")
        elif duenno and "nombrados_en" in duenno and f"`{Path(texto).name}`" not in leer_texto(raiz / duenno["nombrados_en"]):
            defectos.append(f"{texto} no figura en {duenno['nombrados_en']}")
    for nombre, patrones in [("propios", politica["propios"]),
                             *((c["nombre"], c.get("cubre", [])) for c in politica["componentes"])]:
        defectos += [f"{nombre}: no queda ningún archivo en {patron}" for patron in patrones if patron not in usados]
    textos = {ruta for componente in politica["componentes"] for ruta in componente["textos"]}
    textos |= {ruta for ajustes in [*politica["ruedas"].values(), *politica["componentes"]]
               for ruta in ajustes.get("avisos", {}).values()}
    for carpeta in ("App/python/licencias", "App/licencias/avisos"):
        defectos += [f"texto de licencia sin componente: {ruta.relative_to(raiz)}"
                     for ruta in sorted((raiz / carpeta).glob("*.txt")) if ruta.relative_to(raiz).as_posix() not in textos]
    return defectos


def comentarios(ruta: str, texto: str) -> str:
    """Los comentarios de un archivo, seguidos y en una sola línea por bloque."""
    if Path(ruta).suffix in {".swift", ".metal", ".c", ".h", ".rs", ".js", ".ts"}:
        bloques = re.findall(r"(?:^[ \t]*//.*\n?)+|(?<![:\"'/])//.*|/\*.*?\*/", texto, re.M | re.S if "/*" in texto else re.M)
    else:
        bloques = re.findall(r'(?:^[ \t]*#.*\n?)+|(?<=\s)#\s.*|(?<!r)"""(?:.|\n)*?"""', texto, re.M)
    limpios = (re.sub(r"\s+", " ", re.sub(r"^\s*(?://[/!]?|#+!?|/?\*+/?)", " ", bloque, flags=re.M)) for bloque in bloques)
    return "\n".join(limpios)


def defectos_de_origen(raiz: Path, politica: dict) -> list[str]:
    """Un archivo que dice adaptar código ajeno tiene que figurar en `adapta` de quien nombra."""
    defectos = []
    vistos: set[tuple[str, str]] = set()
    revisadas = politica.get("frases_revisadas", {})
    for ruta in recorrer(raiz, CODIGO):
        if Path(ruta).suffix.lower() not in TIPOS_DE_CODIGO or ruta.startswith("App/Vendor/"):
            continue
        texto = comentarios(ruta, (raiz / ruta).read_text(encoding="utf-8", errors="replace"))
        for hallazgo in ORIGEN_AJENO.finditer(texto):
            frase = texto[max(0, hallazgo.start() - 60):hallazgo.end() + 60].split("\n")
            frase = next(trozo for trozo in frase if hallazgo[0] in trozo)
            conocidos = {c["nombre"] for c in politica["componentes"] if ruta in c.get("adapta", [])
                         and c["nombre"].lower() in frase.lower()}
            vistos |= {(nombre, ruta) for nombre in conocidos}
            if not conocidos and not any(revisada in frase for revisada in revisadas):
                defectos.append(f"código adaptado sin entrada: {ruta}: «{frase.strip()}»")
    for componente in politica["componentes"]:
        defectos += [f"{componente['nombre']}: {ruta} ya no dice adaptarlo" for ruta in componente.get("adapta", [])
                     if (componente["nombre"], ruta) not in vistos]
    return defectos


def comprobar(raiz: Path) -> list[str]:
    politica = leer_politica(raiz)
    inventario = leer_json(raiz / TERCEROS)
    esperado = montar(declarados(raiz, politica) + crates(raiz, politica["crates_propios"]))
    tenidos = {identidad(c): c for c in inventario["componentes"]}
    compilados = {d["nombre"] for d in politica["componentes"] if "bloqueo" in d}
    defectos = []
    for componente in esperado["componentes"]:
        clave = identidad(componente)
        quien = " ".join(parte for parte in clave[:3] if parte)
        if clave not in tenidos:
            defectos.append(f"dependencia sin entrada: {quien}")
        elif ("rueda" in componente or componente["nombre"] in compilados) and not tenidos[clave].get("incluye"):
            defectos.append(f"la entrada no dice qué lleva dentro: {quien}")
        elif {c: v for c, v in tenidos[clave].items() if c != "incluye"} != componente:
            defectos.append(f"la entrada no coincide con la dependencia: {quien}")
    fijados = set()
    for nombre, (version, huellas) in requisitos(raiz).items():
        clave = ("python", nombre, version, "")
        fijados.add(clave)
        if clave in tenidos and tenidos[clave].get("huella") not in huellas:
            defectos.append(f"la entrada no sale de la rueda fijada: python {nombre} {version}")
    defectos += [f"dependencia sin entrada: python {clave[1]} {clave[2]}" for clave in sorted(fijados - set(tenidos))]
    conocidas = fijados | {identidad(c) for c in esperado["componentes"]}
    defectos += [f"entrada de algo que ya no se usa: {' '.join(p for p in clave if p)}"
                 for clave in sorted(set(tenidos) - conocidas)]
    return defectos + defectos_de_licencia(inventario, politica) + defectos_de_swift(raiz, politica) \
        + defectos_de_recursos(raiz, politica) + defectos_de_origen(raiz, politica) + defectos_de_descargados(raiz)


# Lo que hay dentro del paquete

MACH_O = {bytes.fromhex(magia) for magia in ("cffaedfe", "cefaedfe", "feedfacf", "feedface", "cafebabe", "cafebabf")}


def es_binario(ruta: Path) -> bool:
    with ruta.open("rb") as archivo:
        cabecera = archivo.read(8)
    return cabecera[:4] in MACH_O or cabecera == b"!<arch>\n"


def paquetes_instalados(carpeta: Path, inventario: dict, politica: dict) -> list[str]:
    """Cada archivo de site-packages es de un paquete del inventario, con la licencia y los textos de su entrada."""
    entradas = {c["nombre"]: c for c in inventario["componentes"] if c["tipo"] == "python"}
    defectos, con_duenno = [], set()
    for ficha in sorted(carpeta.glob("*.dist-info")):
        nombre, version = ficha.name[:-len(".dist-info")].rsplit("-", 1)
        entrada = entradas.get(nombre_pypi(nombre))
        if entrada is None or entrada.get("version") != version:
            defectos.append(f"paquete de Python sin entrada: {nombre} {version}")
        elif not (ficha / "METADATA").is_file() or not (ficha / "RECORD").is_file():
            defectos.append(f"paquete de Python sin ficha completa: {nombre} {version}")
        else:
            with (ficha / "RECORD").open(encoding="utf-8", newline="") as registro:
                archivos = [fila[0] for fila in csv.reader(registro) if fila]
            presentes = [a for a in archivos if (carpeta / a).is_file()]
            instalado = montar([paquete_python(presentes, lambda n: (carpeta / n).read_bytes(), politica)])["componentes"][0]
            esperado = {clave: valor for clave, valor in entrada.items() if clave != "huella"}
            if "incluye" in esperado:
                esperado["incluye"] = [{c: v for c, v in p.items() if c != "textos"} for p in esperado["incluye"]]
            defectos += [f"{nombre} {version} no coincide con su entrada: {clave}"
                         for clave in sorted(instalado.keys() | esperado.keys())
                         if instalado.get(clave) != esperado.get(clave)]
        # Con un paquete ya señalado, sus archivos no se repiten uno por uno.
        lista = ficha / "RECORD"
        if lista.is_file():
            with lista.open(encoding="utf-8", newline="") as registro:
                con_duenno |= {fila[0] for fila in csv.reader(registro) if fila}
    con_duenno |= set(politica["paquete"]["site_packages"])
    for ruta in sorted(r for r in carpeta.rglob("*") if r.is_file()):
        relativa = ruta.relative_to(carpeta).as_posix()
        fuente = re.sub(r"__pycache__/([^/]+?)\.[^/]+\.pyc$", r"\1.py", relativa)
        if relativa not in con_duenno and fuente not in con_duenno:
            defectos.append(f"archivo de Python sin paquete: {relativa}")
    return defectos


def archivos_del_interprete(raiz: Path) -> set[str]:
    """Los del archivo que fija interprete.json, que `preparar.sh` deja en la caché al empaquetar."""
    datos = leer_json(raiz / "App/python/interprete.json")
    cache = Path(os.environ.get("BRIDA_CACHE_EMPAQUETADO") or Path.home() / "Library/Caches/Brida/empaquetado")
    archivo = cache / f"cpython-{datos['version']}-{datos['publicacion']}-{datos['arquitectura']}.tar.gz"
    if not archivo.is_file() or hashlib.sha256(archivo.read_bytes()).hexdigest() != datos["sha256"]:
        raise ErrorLicencias(f"falta el archivo del intérprete, o no es el fijado: {archivo}. Lo descarga App/python/preparar.sh")
    with tarfile.open(archivo) as contenido:
        return {pieza.name.partition("/")[2] for pieza in contenido if not pieza.isdir()}


def es_del_interprete(ruta: str, suyos: set[str], avisos: set[str]) -> bool:
    """`ruta` cuelga de `Resources/python`. Aparte de lo descargado, `preparar.sh` deja su ajuste, los avisos y los `.pyc`."""
    compilado = re.fullmatch(r"(.*/)__pycache__/([^/]+)\.cpython-\d+\.pyc", ruta)
    return ruta in suyos or ruta == "pyvenv.cfg" or ruta in avisos \
        or compilado is not None and f"{compilado[1]}{compilado[2]}.py" in suyos


def verificar_app(app: Path, raiz: Path) -> list[str]:
    """Lo que hay de verdad dentro del paquete, sin fiarse de los bloqueos: cada archivo tiene dueño."""
    recursos = app / "Contents/Resources"
    inventario = leer_json(raiz / TERCEROS)
    politica = leer_politica(raiz)
    defectos = [f"falta {nombre} en el paquete" for nombre in
                ("LICENSE", "NOTICE", "LICENCIAS-DE-TERCEROS.txt", "sbom.cdx.json") if not (recursos / nombre).is_file()]
    sitios = sorted(recursos.glob("python/lib/python*/site-packages"))
    if not any(any(sitio.glob("*.dist-info")) for sitio in sitios):
        defectos.append("el paquete no lleva los paquetes de Python")
    for sitio in sitios:
        defectos += paquetes_instalados(sitio, inventario, politica)
    binarios = [*politica["paquete"]["ejecutables"], *(p for c in politica["componentes"] for p in c.get("binarios", []))]
    propios = [*politica["paquete"]["propios"], *(p for c in politica["componentes"] for p in c.get("en_paquete", []))]
    # Lo copiado se reconoce por su nombre: la puerta de las fuentes ya exigió dueño a cada uno.
    copiados = {Path(ruta).name for ruta in recorrer(raiz, VIAJAN)} | {"LICENSE", "NOTICE", "MANUAL.md"}
    interprete = "Contents/Resources/python/"
    # Sin la ficha del intérprete no se admite nada en su carpeta.
    suyos = archivos_del_interprete(raiz) if (raiz / "App/python/interprete.json").is_file() else set()
    avisos = {f"licencias/{texto.name}" for texto in (raiz / "App/python/licencias").glob("*.txt")}
    for ruta in sorted(app.rglob("*")):
        relativa = ruta.relative_to(app).as_posix()
        if ruta.is_symlink() or not ruta.is_file() or any(sitio in ruta.parents for sitio in sitios):
            continue
        if relativa.startswith(interprete):
            if not es_del_interprete(relativa.removeprefix(interprete), suyos, avisos):
                defectos.append(f"archivo ajeno al intérprete: {relativa}")
        elif es_binario(ruta):
            if not any(coincide(relativa, patron) for patron in binarios):
                defectos.append(f"binario sin entrada: {relativa}")
        elif ruta.name not in copiados and not any(coincide(relativa, patron) for patron in propios):
            defectos.append(f"archivo sin entrada: {relativa}")
    return defectos


# Salidas

def texto_licencias(inventario: dict) -> str:
    raya = "=" * 78
    partes = ["Licencias de terceros · Third-party licenses · 第三方许可证", "", raya]
    for componente in inventario["componentes"]:
        titulo = " ".join(p for p in (componente["nombre"], componente.get("version", "")) if p)
        if "dentro_de" in componente:
            titulo += f" ({componente['dentro_de']})"
        partes += ["", titulo, componente["licencia"], *([componente["origen"]] if "origen" in componente else [])]
        partes.append("  → " + ", ".join(componente["textos"]))
        for pieza in componente.get("incluye", []):
            partes.append(f"  {pieza['nombre']} {pieza['version']}: {pieza['licencia']}")
            partes += [f"    {pieza['origen']}"] if "origen" in pieza else []
            partes.append("    → " + ", ".join(pieza.get("textos", componente["textos"])))
    for clave, texto in inventario["textos"].items():
        partes += ["", raya, clave, raya, "", texto.rstrip("\n")]
    return "\n".join(partes) + "\n"


def purl(componente: dict) -> str:
    nombre, version = componente["nombre"], componente.get("version", "")
    sufijo = f"@{version}" if version else ""
    if componente["tipo"] == "crate":
        return f"pkg:cargo/{nombre}{sufijo}"
    if componente["tipo"] == "python":
        return f"pkg:pypi/{nombre}{sufijo}"
    repo = re.fullmatch(r"https://github\.com/([^/]+/[^/]+?)(?:\.git)?/?", componente.get("origen", ""))
    if componente["tipo"] == "swift" and repo:
        return f"pkg:swift/github.com/{repo[1]}{sufijo}"
    if repo:
        return f"pkg:github/{repo[1].lower()}{sufijo}"
    limpio = re.sub(r"[^a-z0-9.-]+", "-", nombre.lower()).strip("-")
    return f"pkg:generic/{limpio}{sufijo}"


def sbom(inventario: dict, version: str) -> dict:
    """CycloneDX 1.6 sin fecha ni azar: el mismo inventario da siempre el mismo archivo."""
    componentes = []
    for componente in inventario["componentes"]:
        referencia = purl(componente)
        if "dentro_de" in componente:
            referencia += "#" + re.sub(r"\W+", "-", componente["dentro_de"].lower())
        pieza = {"type": {"fuente": "data", "iconos": "data", "marcas": "data",
                          "modelo": "machine-learning-model"}.get(componente["tipo"], "library"),
                 "bom-ref": referencia, "name": componente["nombre"], "purl": purl(componente),
                 "licenses": [{"expression": componente["licencia"]}]}
        if componente.get("version"):
            pieza["version"] = componente["version"]
        if componente.get("incluye"):
            pieza["components"] = [{"type": "library", "name": p["nombre"], "version": p["version"],
                                    "licenses": [{"expression": p["licencia"]}]} for p in componente["incluye"]]
        componentes.append(pieza)
    cuerpo = json.dumps(componentes, sort_keys=True, ensure_ascii=False)
    return {"bomFormat": "CycloneDX", "specVersion": "1.6", "version": 1,
            "serialNumber": f"urn:uuid:{uuid.uuid5(uuid.NAMESPACE_URL, version + cuerpo)}",
            "metadata": {"component": {"type": "application", "bom-ref": "brida", "name": "Brida", "version": version,
                                       "licenses": [{"expression": "Apache-2.0"}]}},
            "components": componentes}


def escribir_json(ruta: Path, datos: dict) -> None:
    ruta.write_text(json.dumps(datos, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")


def main(argumentos: list[str] | None = None) -> int:
    analizador = argparse.ArgumentParser(description="Licencias y componentes de Brida.app.")
    analizador.add_argument("--raiz", type=Path, default=RAIZ)
    ordenes = analizador.add_subparsers(dest="orden", required=True)
    generar = ordenes.add_parser("generar")
    generar.add_argument("--ruedas", type=Path, required=True)
    generar.add_argument("--crates", type=Path)
    ordenes.add_parser("comprobar")
    ordenes.add_parser("terminal")
    ordenes.add_parser("texto").add_argument("destino", type=Path)
    orden_sbom = ordenes.add_parser("sbom")
    orden_sbom.add_argument("destino", type=Path)
    orden_sbom.add_argument("--version", required=True)
    ordenes.add_parser("verificar-app").add_argument("app", type=Path)
    opciones = analizador.parse_args(argumentos)
    raiz = opciones.raiz
    defectos: list[str] = []
    try:
        if opciones.orden == "generar":
            politica = leer_politica(raiz)
            escribir_json(raiz / TERCEROS, montar(con_piezas(declarados(raiz, politica), opciones.crates, politica)
                                                 + crates(raiz, politica["crates_propios"])
                                                 + ruedas(raiz, opciones.ruedas, opciones.crates, politica)))
        elif opciones.orden == "terminal":
            poner_terminal(raiz)
        if opciones.orden in {"generar", "terminal", "comprobar"}:
            defectos = comprobar(raiz)
        elif opciones.orden == "texto":
            opciones.destino.write_text(texto_licencias(leer_json(raiz / TERCEROS)), encoding="utf-8")
        elif opciones.orden == "sbom":
            escribir_json(opciones.destino, sbom(leer_json(raiz / TERCEROS), opciones.version))
        else:
            defectos = verificar_app(opciones.app, raiz)
    except ErrorLicencias as error:
        defectos = [str(error)]
    for defecto in defectos:
        print(f"licencias: {defecto}", file=sys.stderr)
    if defectos:
        return 1
    print("licencias: todo en orden")
    return 0


if __name__ == "__main__":
    sys.exit(main())
