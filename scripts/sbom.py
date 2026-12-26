#!/usr/bin/env python3.12
"""Genera el inventario CycloneDX del repositorio con Syft."""

from __future__ import annotations

import argparse
import csv
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path


DEPENDENCIAS_CI_A = (
    Path("scripts/ci-suministro-a.sh"),
    Path("backend/rust/brida-suministro/Cargo.toml"),
    Path("datos/suministro/NOTICE.runtimes.json"),
)
ENTRADAS_SBOM = (Path("pyproject.toml"), Path("uv.lock"), Path("App/Package.resolved"))
VERSION_SYFT_MINIMA = (1, 58, 0)
VERSION_SYFT_MAXIMA_MAYOR = 1
CARPETAS_EXCLUIDAS = (
    "builds",
    "tmp",
    "almacen-bases",
    ".commandcode",
    ".impeccable",
    ".git",
    "node_modules",
    "__pycache__",
    ".venv",
    ".build",
)
PERFIL_SIN_RED = "(version 1)(deny network-outbound)(deny network-inbound)(allow default)"


class ErrorSBOM(Exception):
    """Error controlado que se presenta al operador en español."""


def argumentos(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Genera SBOM CycloneDX y avisos de licencia.")
    parser.add_argument(
        "--raiz",
        type=Path,
        default=Path(__file__).resolve().parents[1],
        help="raíz del repositorio que se va a inventariar",
    )
    parser.add_argument("--salida", type=Path, help="ruta del archivo CycloneDX JSON")
    return parser.parse_args(argv)


def comprobar_dependencia_ci_a(raiz: Path) -> None:
    ausentes = [ruta.as_posix() for ruta in DEPENDENCIAS_CI_A if not (raiz / ruta).is_file()]
    if ausentes:
        detalle = ", ".join(ausentes)
        raise ErrorSBOM(
            "falta la dependencia CI-SUMINISTRO-A (formato/NOTICE/verificación): " + detalle
        )


def validar_destino(raiz: Path, salida: Path | None) -> Path:
    destino_solicitado = salida or Path("builds/sbom/sbom.json")
    if "$HOME" in str(destino_solicitado) or "${HOME}" in str(destino_solicitado):
        raise ErrorSBOM("--salida no admite variables HOME literales.")
    candidato = destino_solicitado if destino_solicitado.is_absolute() else raiz / destino_solicitado
    destino = candidato.resolve(strict=False)
    if not destino.is_relative_to(raiz):
        raise ErrorSBOM("--salida debe estar dentro del repositorio o de su tmp local.")
    relativo = destino.relative_to(raiz)
    if not relativo.parts or relativo.parts[0] not in {"builds", "tmp"}:
        raise ErrorSBOM("--salida solo puede escribir en builds/ o tmp/.")
    if candidato.is_symlink():
        raise ErrorSBOM("--salida no puede ser un enlace simbólico.")
    if destino.suffix.lower() != ".json":
        raise ErrorSBOM("--salida debe terminar en .json para generar el CycloneDX.")
    return destino


def rutas_salida(destino_json: Path) -> tuple[Path, Path, Path]:
    return (
        destino_json,
        destino_json.with_name(f"{destino_json.stem}-resumen.txt"),
        destino_json.with_name(f"{destino_json.stem}-licencias.tsv"),
    )


def validar_rutas_salida(raiz: Path, destinos: tuple[Path, ...]) -> None:
    for destino in destinos:
        if not destino.resolve(strict=False).is_relative_to(raiz):
            raise ErrorSBOM("las salidas deben quedar dentro del repositorio o de su tmp local.")
        if destino.is_symlink():
            raise ErrorSBOM("las salidas no pueden ser enlaces simbólicos.")
        if destino.exists() and not destino.is_file():
            raise ErrorSBOM("cada salida existente debe ser un archivo regular.")


def comprobar_entradas(raiz: Path) -> None:
    ausentes = [ruta.as_posix() for ruta in ENTRADAS_SBOM if not (raiz / ruta).is_file()]
    if ausentes:
        raise ErrorSBOM("faltan entradas para el SBOM del repositorio: " + ", ".join(ausentes))


def configuracion_syft() -> str:
    exclusiones = [f"**/{carpeta}/**" for carpeta in CARPETAS_EXCLUIDAS]
    lineas = [
        "check-for-app-update: false",
        "enrich: []",
        "exclude:",
        *(f"  - {json.dumps(glob)}" for glob in exclusiones),
        "cache:",
        '  dir: ""',
        "",
    ]
    return "\n".join(lineas)


def entorno_syft(syft: Path, home: Path, temporales: Path, xdg: Path) -> dict[str, str]:
    return {
        "PATH": os.pathsep.join((str(syft.parent), "/usr/bin", "/bin", "/usr/sbin", "/sbin")),
        "HOME": str(home),
        "TMPDIR": str(temporales),
        "XDG_CONFIG_HOME": str(xdg),
        "SYFT_CHECK_FOR_APP_UPDATE": "false",
        "PYTHONDONTWRITEBYTECODE": "1",
        "LANG": "C.UTF-8",
    }


def ejecutar_sin_red(comando: list[str], entorno: dict[str, str], cwd: Path,
                     tarea: str, limite: int) -> str:
    sandbox = shutil.which("sandbox-exec", path=entorno["PATH"])
    if sandbox is None:
        raise ErrorSBOM("no está disponible sandbox-exec; se cancela la ejecución sin red.")
    try:
        proceso = subprocess.run(
            [sandbox, "-p", PERFIL_SIN_RED, *comando], cwd=cwd, env=entorno,
            capture_output=True, text=True, timeout=limite, check=False,
        )
    except subprocess.TimeoutExpired as error:
        raise ErrorSBOM(f"{tarea} superó el límite de {limite} segundos.") from error
    except OSError as error:
        raise ErrorSBOM(f"no se pudo ejecutar {tarea}.") from error
    if proceso.returncode:
        raise ErrorSBOM(f"{tarea} terminó con código {proceso.returncode}.")
    return proceso.stdout


def ejecutar_verificador_ci_a(raiz: Path, entorno_base: dict[str, str], cwd: Path) -> None:
    toolchain = Path(os.environ.get("HOME", "")) / "AI" / "runtimes" / "rust"
    cargo_home = os.environ.get("CARGO_HOME", str(toolchain / "cargo"))
    rustup_home = os.environ.get("RUSTUP_HOME", str(toolchain / "rustup"))
    entorno = {
        **entorno_base,
        "PATH": os.pathsep.join((str(Path(cargo_home) / "bin"), entorno_base["PATH"])),
        "CARGO_HOME": cargo_home,
        "RUSTUP_HOME": rustup_home,
        "CARGO_NET_OFFLINE": "true",
        "CARGO_TARGET_DIR": str(cwd / "cargo-target"),
        "CARGO_BUILD_JOBS": "2",
        "CARGO_TERM_COLOR": "never",
    }
    wrapper = raiz / "scripts" / "ci-suministro-a.sh"
    ejecutar_sin_red(
        ["/bin/sh", str(wrapper), "verificar", "--root", str(raiz)],
        entorno,
        cwd,
        "el verificador de CI-SUMINISTRO-A",
        1200,
    )


def comprobar_version_syft(texto: str) -> str:
    coincidencia = re.search(r"(?mi)^Version:\s*v?([0-9]+\.[0-9]+\.[0-9]+)\s*$", texto)
    encontrada = coincidencia.group(1) if coincidencia else "desconocida"
    version = tuple(int(parte) for parte in coincidencia.group(1).split(".")) if coincidencia else None
    if (
        version is None
        or version[0] != VERSION_SYFT_MAXIMA_MAYOR
        or version < VERSION_SYFT_MINIMA
    ):
        raise ErrorSBOM(
            "se requiere Syft >= 1.58.0 y < 2.0.0; "
            f"versión encontrada: {encontrada}."
        )
    return encontrada


def contiene_ruta_usuario(valor: object, home: str) -> bool:
    if isinstance(valor, dict):
        return any(
            contiene_ruta_usuario(clave, home) or contiene_ruta_usuario(contenido, home)
            for clave, contenido in valor.items()
        )
    if isinstance(valor, list):
        return any(contiene_ruta_usuario(contenido, home) for contenido in valor)
    if not isinstance(valor, str):
        return False
    texto = valor.casefold()
    home_expandido = home.casefold().rstrip("/")
    return (
        "/users/" in texto
        or "\\users\\" in texto
        or "$home" in texto
        or "${home}" in texto
        or "~/" in texto
        or (bool(home_expandido) and home_expandido in texto)
    )


def extraer_licencias(componente: dict[str, object]) -> list[str]:
    resultado: list[str] = []
    licencias = componente.get("licenses")
    if isinstance(licencias, list):
        for entrada in licencias:
            if not isinstance(entrada, dict):
                continue
            expresion = entrada.get("expression")
            if isinstance(expresion, str) and expresion:
                resultado.append(expresion)
                continue
            licencia = entrada.get("license")
            if isinstance(licencia, dict):
                identificador = licencia.get("id") or licencia.get("name")
                if isinstance(identificador, str) and identificador:
                    resultado.append(identificador)
    return resultado


def licencia_desconocida(licencias: list[str]) -> bool:
    if not licencias:
        return True
    marcadores = ("noassertion", "licenseref-desconocida", "unknown", "unspecified", "unlicensed")
    return any(any(marcador in licencia.casefold() for marcador in marcadores) for licencia in licencias)


def crear_resumen(componentes: list[dict[str, object]], version_syft: str) -> str:
    sin_dictamen = [
        componente
        for componente in componentes
        if licencia_desconocida(extraer_licencias(componente))
    ]
    lineas = [
        "SBOM del repositorio Brida",
        "Formato: CycloneDX 1.5",
        f"Syft utilizado: {version_syft}",
        f"Componentes inventariados: {len(componentes)}",
        f"Componentes que requieren revisión de licencia: {len(sin_dictamen)}",
        "",
        "Las licencias ausentes y NOASSERTION no son licencias declaradas ni acreditan permiso de uso.",
        "Los avisos son informativos y no constituyen dictamen legal.",
        "La NOTICE canónica de runtimes pertenece a CI-SUMINISTRO-A: datos/suministro/NOTICE.runtimes.json.",
    ]
    if sin_dictamen:
        lineas.extend(("", "Avisos:"))
        for componente in sin_dictamen:
            nombre = componente.get("name") or "(componente sin nombre)"
            version = componente.get("version") or "versión no identificada"
            licencias = extraer_licencias(componente)
            detalle = ", ".join(licencias) if licencias else "licencia ausente"
            lineas.append(f"- {nombre} ({version}): {detalle}; revisar manualmente.")
    return "\n".join(lineas) + "\n"


def crear_tsv(componentes: list[dict[str, object]]) -> str:
    flujo = io.StringIO(newline="")
    escritor = csv.writer(flujo, delimiter="\t", lineterminator="\n")
    escritor.writerow(("componente", "versión", "purl", "licencia", "aviso"))
    ordenados = sorted(
        componentes,
        key=lambda c: (str(c.get("name", "")).casefold(), str(c.get("version", "")), str(c.get("purl", ""))),
    )
    for componente in ordenados:
        licencias = extraer_licencias(componente)
        desconocida = licencia_desconocida(licencias)
        aviso = (
            "NOASSERTION o licencia ausente: requiere revisión; sin dictamen legal"
            if desconocida
            else ""
        )
        escritor.writerow(
            (
                componente.get("name", ""),
                componente.get("version", ""),
                componente.get("purl", ""),
                "; ".join(licencias) if licencias else "Sin licencia declarada",
                aviso,
            )
        )
    return flujo.getvalue()


def sincronizar_directorio(directorio: Path) -> None:
    descriptor = os.open(directorio, os.O_RDONLY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def confirmar_salidas(salidas: dict[Path, str]) -> None:
    destinos = list(salidas)
    directorio = destinos[0].parent
    directorio.mkdir(parents=True, exist_ok=True)
    etapas: dict[Path, Path] = {}
    respaldos: dict[Path, Path | None] = {}
    conservar_respaldos = False
    identificador = uuid.uuid4().hex
    try:
        for destino, contenido in salidas.items():
            descriptor, temporal = tempfile.mkstemp(
                prefix=f".{destino.name}.{identificador}.", suffix=".tmp", dir=directorio
            )
            etapa = Path(temporal)
            etapas[destino] = etapa
            with os.fdopen(descriptor, "wb") as archivo:
                archivo.write(contenido.encode("utf-8"))
                archivo.flush()
                os.fsync(archivo.fileno())
            etapa.chmod(0o644)
        for destino in destinos:
            respaldo: Path | None = None
            if destino.exists():
                respaldo = directorio / f".{destino.name}.{identificador}.bak"
                try:
                    os.link(destino, respaldo)
                except OSError:
                    shutil.copyfile(destino, respaldo)
                    with respaldo.open("rb") as archivo:
                        os.fsync(archivo.fileno())
            respaldos[destino] = respaldo
        publicados: list[Path] = []
        try:
            for destino in destinos:
                os.replace(etapas[destino], destino)
                publicados.append(destino)
            sincronizar_directorio(directorio)
        except OSError as error:
            fallo_restaure = False
            for destino in reversed(publicados):
                respaldo = respaldos[destino]
                try:
                    if respaldo is None:
                        destino.unlink(missing_ok=True)
                    else:
                        os.replace(respaldo, destino)
                except OSError:
                    fallo_restaure = True
            try:
                sincronizar_directorio(directorio)
            except OSError:
                fallo_restaure = True
            if fallo_restaure:
                conservar_respaldos = True
                disponibles = [str(ruta) for ruta in respaldos.values() if ruta and ruta.exists()]
                mensaje = "falló la publicación y no se pudieron restaurar todas las salidas"
                if disponibles:
                    mensaje += "; respaldos conservados: " + ", ".join(disponibles)
                raise ErrorSBOM(mensaje + ".") from error
            raise ErrorSBOM("falló la publicación; se restauraron las salidas anteriores.") from error
    except ErrorSBOM:
        raise
    except OSError as error:
        raise ErrorSBOM("no se pudieron escribir las salidas del SBOM.") from error
    finally:
        for etapa in etapas.values():
            etapa.unlink(missing_ok=True)
        if not conservar_respaldos:
            for respaldo in respaldos.values():
                if respaldo is not None:
                    respaldo.unlink(missing_ok=True)


def generar(raiz: Path, destino: Path) -> None:
    comprobar_entradas(raiz)
    destinos = rutas_salida(destino)
    validar_rutas_salida(raiz, destinos)
    syft_encontrado = shutil.which("syft")
    if syft_encontrado is None:
        raise ErrorSBOM(
            "Syft no está instalado; se requiere Syft >= 1.58.0 y < 2.0.0. "
            "No se instala automáticamente."
        )
    syft = Path(syft_encontrado).resolve()

    scratch = (raiz / "tmp" / "sbom").resolve(strict=False)
    if not scratch.is_relative_to(raiz):
        raise ErrorSBOM("el tmp de trabajo debe estar dentro del repositorio.")
    scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="generacion-", dir=scratch) as directorio_temporal:
        trabajo = Path(directorio_temporal)
        home = trabajo / "home"
        temporales = trabajo / "tmp"
        xdg = trabajo / "xdg"
        for carpeta in (home, temporales, xdg):
            carpeta.mkdir()
        configuracion = trabajo / "syft.yaml"
        configuracion.write_text(configuracion_syft(), encoding="utf-8")
        entorno = entorno_syft(syft, home, temporales, xdg)
        base = [str(syft), "-c", str(configuracion)]
        version = ejecutar_sin_red([*base, "version"], entorno, trabajo, "Syft version", 60)
        version_usada = comprobar_version_syft(version)
        ejecutar_verificador_ci_a(raiz, entorno, trabajo)
        salida_temporal = trabajo / "sbom.json"
        ejecutar_sin_red(
            [
                *base, "scan", f"dir:{raiz}", "--base-path", str(raiz), "--source-name", "Brida",
                "-o", f"cyclonedx-json@1.5={salida_temporal}",
            ],
            entorno,
            trabajo,
            "Syft scan",
            600,
        )
        try:
            bom = json.loads(salida_temporal.read_text(encoding="utf-8"))
        except (OSError, UnicodeError, json.JSONDecodeError) as error:
            raise ErrorSBOM("Syft no generó un CycloneDX JSON legible.") from error
        if not isinstance(bom, dict) or bom.get("bomFormat") != "CycloneDX" or bom.get("specVersion") != "1.5":
            raise ErrorSBOM("Syft generó un documento distinto de CycloneDX 1.5.")
        componentes = bom.get("components", [])
        if not isinstance(componentes, list) or not all(isinstance(item, dict) for item in componentes):
            raise ErrorSBOM("el CycloneDX contiene una lista de componentes inválida.")
        if contiene_ruta_usuario(bom, str(home)):
            raise ErrorSBOM("se rechazó el SBOM porque contiene una ruta de usuario.")
        json_final = json.dumps(bom, ensure_ascii=False, indent=2) + "\n"
        resumen = crear_resumen(componentes, version_usada)
        tsv = crear_tsv(componentes)
        if any(contiene_ruta_usuario(texto, str(home)) for texto in (json_final, resumen, tsv)):
            raise ErrorSBOM("se rechazaron las salidas porque contienen una ruta de usuario.")
        validar_rutas_salida(raiz, destinos)
        confirmar_salidas(dict(zip(destinos, (json_final, resumen, tsv), strict=True)))


def main(argv: list[str] | None = None) -> int:
    opciones = argumentos(argv)
    raiz = opciones.raiz.expanduser().resolve()
    if not raiz.is_dir():
        print("Error: --raiz debe ser un directorio existente.", file=sys.stderr)
        return 2
    try:
        comprobar_dependencia_ci_a(raiz)
        destino = validar_destino(raiz, opciones.salida)
        generar(raiz, destino)
    except ErrorSBOM as error:
        print(f"Error: {error}", file=sys.stderr)
        return 2
    print(f"SBOM CycloneDX 1.5: {destino.name}")
    print(f"Resumen y avisos: {destino.stem}-resumen.txt / {destino.stem}-licencias.tsv")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
