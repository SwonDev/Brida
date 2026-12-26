"""Cola de registros de los servidores de Motores, de solo lectura.

Las rutas son las que ya escribe `mcode-servidor`: el registro de instancias
(`~/.config/modelos-locales/instancias.json`, campo `log`) y los logs de los
servicios dedicados (`rutas.LOGS_SERVICIOS/<id>.log`, StandardOutPath de sus
LaunchAgents). Un campo `log` del registro nunca elige una ruta arbitraria:
después de `realpath` debe caer dentro de las carpetas de logs conocidas.

Toda línea pasa por `redactar` antes de salir del backend: la redacción no se
delega a la interfaz, así que ni la pantalla ni el portapapeles pueden mostrar
un token, una clave o una cabecera `Authorization`.
"""

from __future__ import annotations

import json
import os
import re

from . import rutas

MAX_LINEAS = 200
MAX_BYTES = 256 * 1024
MAX_LONGITUD_LINEA = 1200
MARCA_REDACCION = "[REDACTADO]"

_NOMBRE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$")
_CAMPO_BASE = (
    r"(?:api[_-]?key|apikey|token|access[_-]?token|secret|password|clave|"
    r"contraseña|cookie|session[_-]?id|authorization)"
)
# El nombre puede llevar prefijo propio: OPENAI_API_KEY, MI_TOKEN, HF_TOKEN…
_CAMPO = rf"(?:[A-Za-z0-9]+[_-])?{_CAMPO_BASE}"

# Orden importa: el JSON se reescribe primero para no perder las comillas del
# campo. Después van las banderas con espacio, las cabeceras y, por último, los
# pares `clave:valor` sin comillas. Todo conserva el nombre y la estructura.
_RE_JSON = re.compile(rf'(?i)("{_CAMPO}"\s*:\s*")([^"\\]*(?:\\.[^"\\]*)*)(")')
_RE_FLAG = re.compile(rf'(?i)(--?{_CAMPO})(\s+|=)([^\s"\',;}}]+)')
_RE_AUTHORIZATION = re.compile(
    r'(?i)\b(authorization\s*[:=]\s*)(?:(?:bearer|basic)\s+)?([^\s"\',;}]+)'
)
_RE_CAMPO = re.compile(rf'(?i)\b({_CAMPO})\b(\s*[:=]\s*)(["\']?)([^\s"\',;}}\)]+)(\3)')
# Clave y/o valor entrecomillados: «'Authorization': 'Bearer X'», «"token": "clave con espacios"».
_RE_ENTRECOMILLADO = re.compile(
    rf"""(?i)(["']?)\b({_CAMPO})\b\1(\s*[:=]\s*)(["'])([^"'\n]*?)\4"""
)
# Esquema suelto, sin cabecera: «Bearer X» al principio o en medio de la línea.
_RE_PORTEADOR = re.compile(r'(?i)\b(bearer)\s+([^\s"\',;}]+)')
_RE_VALOR = re.compile(
    r"(?i)\b(?:sk-ant|sk|hf|gh[a-z]|github_pat|xox[baprs]|AIza)[-_][A-Za-z0-9_-]{6,}"
)
_RE_QUERY = re.compile(
    r"(?i)([?&](?:token|api[_-]?key|key|access_token|authorization)=)[^&\s]+"
)
_RE_BASICA = re.compile(r"(?i)(://)[^/@\s:]+:[^/@\s]+@")


def redactar(texto: str) -> str:
    """Oculta secretos en una línea de log. Puro, determinista e idempotente."""
    resultado = _RE_QUERY.sub(lambda m: m.group(1) + MARCA_REDACCION, texto)
    resultado = _RE_BASICA.sub(lambda m: m.group(1) + MARCA_REDACCION + "@", resultado)
    resultado = _RE_JSON.sub(
        lambda m: m.group(1) + MARCA_REDACCION + m.group(3), resultado
    )
    resultado = _RE_FLAG.sub(
        lambda m: m.group(1) + m.group(2) + MARCA_REDACCION, resultado
    )
    resultado = _RE_AUTHORIZATION.sub(lambda m: m.group(1) + MARCA_REDACCION, resultado)
    # El valor completo (incluido «Bearer») se sustituye, con espacios o sin ellos.
    resultado = _RE_ENTRECOMILLADO.sub(
        lambda m: (
            m.group(1)
            + m.group(2)
            + m.group(1)
            + m.group(3)
            + m.group(4)
            + MARCA_REDACCION
            + m.group(4)
        ),
        resultado,
    )
    resultado = _RE_CAMPO.sub(
        lambda m: m.group(1) + m.group(2) + m.group(3) + MARCA_REDACCION + m.group(5),
        resultado,
    )
    resultado = _RE_PORTEADOR.sub(
        lambda m: m.group(1) + " " + MARCA_REDACCION, resultado
    )
    return _RE_VALOR.sub(MARCA_REDACCION, resultado)


class ServidorDesconocido(ValueError):
    """El nombre o la ruta no son un registro de log conocido; nunca se lee."""


def _registro_instancias() -> dict:
    try:
        with open(rutas.INSTANCIAS, encoding="utf-8") as fh:
            datos = json.load(fh)
        return datos if isinstance(datos, dict) else {}
    except (OSError, ValueError):
        return {}


def _raices_conocidas(servicios: str) -> tuple[str, ...]:
    """Carpetas de logs que escribe el gestor: mcode y servicios dedicados."""
    casa = os.path.realpath(getattr(rutas, "H_CANONICO", os.path.expanduser("~")))
    candidatas = (
        os.path.join(casa, ".minimax"),
        os.path.join(casa, ".omp"),
        os.path.join(casa, ".gentle-shell"),
        os.path.join(casa, ".config", "modelos-locales"),
        rutas.LOGS_SERVICIOS,
        servicios,
    )
    return tuple(os.path.realpath(c) for c in candidatas if c)


def _dentro(ruta: str, raices: tuple[str, ...]) -> bool:
    if not ruta.endswith(".log"):
        return False
    for raiz in raices:
        try:
            if os.path.commonpath((ruta, raiz)) == raiz:
                return True
        except ValueError:
            continue
    return False


def resolver(
    servidor: str,
    *,
    instancias: dict | None = None,
    servicios: str | None = None,
    raices: tuple[str, ...] | None = None,
) -> tuple[str, str]:
    """Devuelve `(ruta, origen)`. Solo rutas de log conocidas, tras `realpath`."""
    if (
        not isinstance(servidor, str)
        or not _NOMBRE.fullmatch(servidor)
        or ".." in servidor
    ):
        raise ServidorDesconocido("nombre de servidor no válido")
    reg = _registro_instancias() if instancias is None else instancias
    datos = reg.get(servidor) if isinstance(reg, dict) else None
    base = os.path.realpath(servicios or rutas.LOGS_SERVICIOS)
    permitidas = (
        _raices_conocidas(base)
        if raices is None
        else tuple(os.path.realpath(r) for r in raices)
    )
    if isinstance(datos, dict) and datos.get("log"):
        ruta = os.path.realpath(str(datos["log"]))
        if _dentro(ruta, permitidas):
            return ruta, "instancia"
    candidata = os.path.realpath(os.path.join(base, f"{servidor}.log"))
    if _dentro(candidata, permitidas) and os.path.dirname(candidata) == base:
        if os.path.isfile(candidata):
            return candidata, "servicio"
    raise ServidorDesconocido(f"no hay registro de «{servidor}» en este equipo")


def leer(
    servidor: str,
    lineas: int = 80,
    *,
    instancias: dict | None = None,
    servicios: str | None = None,
    raices: tuple[str, ...] | None = None,
) -> dict:
    """Últimas `lineas` del log, con tope de tamaño y redacción obligatoria."""
    if not isinstance(lineas, int) or isinstance(lineas, bool) or lineas < 1:
        raise ValueError("el número de líneas debe ser positivo")
    lineas = min(
        lineas, MAX_LINEAS
    )  # tope duro del contrato, también para llamadores internos
    ruta, origen = resolver(
        servidor, instancias=instancias, servicios=servicios, raices=raices
    )
    comun = {
        "version_contrato": 1,
        "servidor": servidor,
        "ruta": ruta,
        "origen": origen,
        "lineas_solicitadas": lineas,
        "limite_bytes": MAX_BYTES,
        "redaccion": {"aplicada": True, "marca": MARCA_REDACCION},
    }
    try:
        tamano = os.path.getsize(ruta)
        with open(ruta, "rb") as fh:
            fh.seek(max(0, tamano - MAX_BYTES))
            datos = fh.read()
    except OSError:
        return {
            **comun,
            "estado": "vacio",
            "lineas": [],
            "lineas_devueltas": 0,
            "bytes_leidos": 0,
            "por_tamano": False,
            "lineas_omitidas": 0,
            "truncado": False,
            "error": None,
        }

    por_tamano = tamano > MAX_BYTES
    texto = datos.decode("utf-8", errors="replace")
    encontradas = texto.splitlines()
    if por_tamano and encontradas:
        encontradas = encontradas[1:]  # el primer trozo puede estar a medias

    omitidas = max(0, len(encontradas) - lineas)
    visibles = []
    for linea in encontradas[-lineas:]:
        if len(linea) > MAX_LONGITUD_LINEA:
            linea = linea[:MAX_LONGITUD_LINEA] + " … [recortado]"
        visibles.append(redactar(linea))
    return {
        **comun,
        "estado": "ok",
        "lineas": visibles,
        "lineas_devueltas": len(visibles),
        "bytes_leidos": len(datos),
        "por_tamano": por_tamano,
        "lineas_omitidas": omitidas,
        "truncado": por_tamano or omitidas > 0,
        "error": None,
    }
