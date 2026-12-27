"""Avisos de seguridad del entorno resuelto (OSV + PyPI), compartidos por el instalador de motores y por la
revisión periódica de versiones (`scripts/stack-al-dia.py`): una sola implementación para ambos."""
from __future__ import annotations

import json
import os
import re
import time
import urllib.request
from pathlib import Path
from typing import Any

from . import idioma

USER_AGENT = "stack-checker/1.0"
TIMEOUT_S = 20
MAX_BYTES = 8_000_000
_PYPI = "https://pypi.org/pypi/{}/json"
_VERSION = re.compile(r"(?<!\d)v?(\d+(?:\.\d+){1,3})(?![\w.-])")
_RE_LOCK = re.compile(r"^([A-Za-z0-9][A-Za-z0-9._-]*)==([0-9][0-9.]*)(?:\s|$)", re.MULTILINE)
_RE_REQ = re.compile(r"^([A-Za-z0-9][A-Za-z0-9._-]*)")


def version_key(texto: str | None) -> tuple[int, ...] | None:
    """Extrae una versión estable numérica para comparar sin depender de un paquete externo."""
    if not texto:
        return None
    match = _VERSION.search(str(texto))
    if not match:
        return None
    partes = [int(parte) for parte in match.group(1).split(".")]
    return tuple((partes + [0, 0, 0, 0])[:4])


def _peticion(url: str, *, cuerpo: dict[str, Any] | None = None) -> Any:
    datos = None if cuerpo is None else json.dumps(cuerpo).encode("utf-8")
    headers = {"User-Agent": USER_AGENT, "Accept": "application/json"}
    if datos is not None:
        headers["Content-Type"] = "application/json"
    request = urllib.request.Request(url, data=datos, headers=headers)
    with urllib.request.urlopen(request, timeout=TIMEOUT_S) as respuesta:
        bruto = respuesta.read(MAX_BYTES + 1)
    if len(bruto) > MAX_BYTES:
        raise ValueError("la respuesta oficial supera el límite de tamaño")
    return json.loads(bruto.decode("utf-8"))


def avisos_osv(paquetes: list[dict[str, str]]) -> dict[str, list[dict[str, str]]]:
    """Consulta OSV en lote; cada resultado conserva el identificador y el origen del aviso."""
    if not paquetes:
        return {}
    consultas = []
    for paquete in paquetes:
        consulta: dict[str, Any] = {
            "package": {"name": paquete["paquete"], "ecosystem": paquete["ecosistema"]}
        }
        consulta["commit" if paquete["ecosistema"] == "GIT" else "version"] = paquete["version"]
        consultas.append(consulta)
    url = "https://api.osv.dev/v1/querybatch"
    dato = _peticion(url, cuerpo={"queries": consultas})
    resultados = dato.get("results") if isinstance(dato, dict) else None
    if not isinstance(resultados, list) or len(resultados) != len(paquetes):
        raise ValueError("OSV devolvió una respuesta incompleta")
    salida: dict[str, list[dict[str, str]]] = {}
    for paquete, resultado in zip(paquetes, resultados, strict=True):
        hallazgos = []
        for aviso in resultado.get("vulns", []) if isinstance(resultado, dict) else []:
            ident = aviso.get("id")
            if isinstance(ident, str):
                hallazgos.append({"id": ident, "fuente": "OSV"})
        salida[paquete["clave"]] = hallazgos
    return salida


def resolver_lock(texto: str) -> list[tuple[str, str]]:
    """Pares (paquete, versión) del lock con hashes que produce `uv pip compile`."""
    return _RE_LOCK.findall(texto)


_RE_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$")
_GRAVEDAD_OSV = {
    "critical": "critical",
    "high": "high",
    "moderate": "moderate",
    "medium": "moderate",
    "low": "low",
}
_GRAVEDAD_TEXTO = {
    "critical": "aviso_motor_gravedad_critica",
    "high": "aviso_motor_gravedad_alta",
    "moderate": "aviso_motor_gravedad_moderada",
    "low": "aviso_motor_gravedad_baja",
}
_RESUMEN_MAX = 320
_PROFUNDIDAD_SITE_PACKAGES = 5
_CARPETAS_ENTORNO = frozenset({"lib", "lib64", "venv", ".venv"})


def _normalizar_paquete(nombre: str) -> str:
    return re.sub(r"[-_.]+", "-", nombre).lower()


def _resumen_osv(detalle: dict) -> str | None:
    for campo in ("summary", "details"):
        valor = detalle.get(campo)
        if isinstance(valor, str):
            texto = " ".join(valor.split())
            if texto:
                if len(texto) > _RESUMEN_MAX:
                    texto = texto[: _RESUMEN_MAX - 1].rstrip() + "…"
                return texto
    return None


def _corregidos_osv(detalle: dict, normalizado: str) -> list[str] | None:
    affected = detalle.get("affected")
    if not isinstance(affected, list):
        return None
    fijadas: list[str] = []
    for entrada in affected:
        if not isinstance(entrada, dict):
            continue
        paquete = entrada.get("package") if isinstance(entrada.get("package"), dict) else {}
        nombre = paquete.get("name")
        if not isinstance(nombre, str) or _normalizar_paquete(nombre) != normalizado:
            continue
        rangos = entrada.get("ranges")
        for rango in rangos if isinstance(rangos, list) else []:
            if not isinstance(rango, dict):
                continue
            eventos = rango.get("events")
            for evento in eventos if isinstance(eventos, list) else []:
                if isinstance(evento, dict) and isinstance(evento.get("fixed"), str) and evento["fixed"]:
                    fijadas.append(evento["fixed"])
    return list(dict.fromkeys(fijadas))


def _campos_de_vuln(detalle: dict, normalizado: str) -> dict[str, Any]:
    aliases = detalle.get("aliases")
    cve = None
    if isinstance(aliases, list):
        cve = next((valor for valor in aliases
                    if isinstance(valor, str) and valor.startswith("CVE-")), None)
    specific = detalle.get("database_specific")
    severidad = specific.get("severity") if isinstance(specific, dict) else None
    gravedad = _GRAVEDAD_OSV.get(severidad.strip().lower()) if isinstance(severidad, str) else None
    return {
        "cve": cve,
        "gravedad": gravedad,
        "corregidos": _corregidos_osv(detalle, normalizado),
        "resumen": _resumen_osv(detalle),
    }


def _ficha_aviso(nombre: str, version: str, ident: str, cache: dict | None = None) -> dict[str, Any]:
    normalizado = _normalizar_paquete(nombre)
    clave = (ident, normalizado)
    if cache is not None and clave in cache:
        datos = cache[clave]
    else:
        datos = {"cve": None, "gravedad": None, "corregidos": None, "resumen": None}
        if _RE_ID.fullmatch(ident):
            try:
                detalle = _peticion(f"https://api.osv.dev/v1/vulns/{ident}")
            except (OSError, ValueError):
                detalle = None
            if isinstance(detalle, dict):
                datos = _campos_de_vuln(detalle, normalizado)
        if cache is not None:
            cache[clave] = datos
    return {"paquete": nombre, "version": version, "id": ident, **datos}


def _ids_osv(pares: list[tuple[str, str]]) -> list[tuple[str, str, list[str]]]:
    """Una sola consulta OSV en lote: los avisos publicados de cada par (paquete, versión)."""
    if not pares:
        return []
    paquetes = [{"clave": nombre, "paquete": nombre, "ecosistema": "PyPI", "version": version}
                for nombre, version in pares]
    hallazgos = avisos_osv(paquetes)
    grupos: list[tuple[str, str, list[str]]] = []
    for nombre, version in pares:
        avisos = [aviso["id"] for aviso in hallazgos.get(nombre, [])
                  if isinstance(aviso, dict) and isinstance(aviso.get("id"), str)]
        if avisos:
            grupos.append((nombre, version, avisos))
    return grupos


def _legado(grupos: list[tuple[str, str, list[str]]]) -> list[str]:
    return [f"{nombre}=={version}: {','.join(avisos)}" for nombre, version, avisos in grupos]


def avisos_lock(texto: str) -> list[str]:
    """Avisos OSV de las versiones del lock; una consulta incompleta nunca da verde."""
    return _legado(_ids_osv(resolver_lock(texto)))


def _consultar_avisos(
    pares: list[tuple[str, str]], cache: dict | None = None,
) -> tuple[list[str], list[dict[str, Any]]]:
    """Una sola consulta OSV en lote para todos los paquetes y, por cada aviso, su ficha para la persona."""
    grupos = _ids_osv(pares)
    detalle = [_ficha_aviso(nombre, version, ident, cache)
               for nombre, version, avisos in grupos for ident in avisos]
    return _legado(grupos), detalle


def avisos_detallados_lock(texto: str) -> list[dict[str, Any]]:
    """Fichas de los avisos OSV del lock: gravedad, resumen, CVE y versiones corregidas publicadas."""
    return _consultar_avisos(resolver_lock(texto))[1]


def detalles_de_avisos(avisos: list[str], cache: dict | None = None) -> list[dict[str, Any]]:
    """Fichas de los avisos ya listados (`paquete==versión: ID…`) sin repetir la consulta en lote."""
    fichas: list[dict[str, Any]] = []
    for aviso in avisos:
        if not isinstance(aviso, str):
            continue
        paquete, separador, ids = aviso.partition(": ")
        nombre, igual, version = paquete.partition("==")
        if not separador or not igual or not nombre or not version:
            continue
        for ident in (parte.strip() for parte in ids.split(",") if parte.strip()):
            fichas.append(_ficha_aviso(nombre, version, ident, cache))
    return fichas


def _tiene_dist_info(ruta: str) -> bool:
    try:
        with os.scandir(ruta) as entradas:
            return any(entrada.name.endswith(".dist-info") and entrada.is_dir() for entrada in entradas)
    except OSError:
        return False


def _sitios_site_packages(actual: str) -> list[str]:
    """`site-packages` con paquetes bajo `actual`, en las formas habituales (venv, python empaquetado, entorno propio)."""
    sitios: list[str] = []

    def recorrer(carpeta: str, profundidad: int) -> None:
        try:
            with os.scandir(carpeta) as entradas:
                hijos = sorted((hijo for hijo in entradas if hijo.is_dir(follow_symlinks=False)),
                               key=lambda hijo: hijo.name)
        except OSError:
            return
        for hijo in hijos:
            nombre = hijo.name
            if nombre == "site-packages":
                if _tiene_dist_info(hijo.path):
                    sitios.append(hijo.path)
                continue
            if profundidad + 1 >= _PROFUNDIDAD_SITE_PACKAGES:
                continue
            if profundidad == 0 or nombre in _CARPETAS_ENTORNO or nombre.startswith("python"):
                recorrer(hijo.path, profundidad + 1)

    recorrer(actual, 0)
    return sitios


def _version_dist_info(nombre_carpeta: str) -> tuple[str, str] | None:
    base = nombre_carpeta[: -len(".dist-info")]
    nombre, guion, version = base.rpartition("-")
    if not guion or not nombre or not re.fullmatch(r"[0-9][0-9A-Za-z.+!_-]*", version):
        return None
    return nombre, version


def _paquetes_site_packages(sitios: list[str]) -> list[tuple[str, str]]:
    paquetes: dict[str, tuple[str, str]] = {}
    for sitio in sitios:
        try:
            with os.scandir(sitio) as entradas:
                carpetas = sorted((entrada for entrada in entradas
                                   if entrada.name.endswith(".dist-info") and entrada.is_dir()),
                                  key=lambda entrada: entrada.name)
        except OSError:
            continue
        for carpeta in carpetas:
            nombre = version = None
            try:
                with open(os.path.join(carpeta.path, "METADATA"), encoding="utf-8", errors="replace") as archivo:
                    for linea in archivo:
                        if not linea.strip():
                            break
                        if linea.startswith("Name:") and nombre is None:
                            nombre = linea.split(":", 1)[1].strip()
                        elif linea.startswith("Version:") and version is None:
                            version = linea.split(":", 1)[1].strip()
            except OSError:
                pass
            de_carpeta = _version_dist_info(carpeta.name)
            nombre = nombre or (de_carpeta[0] if de_carpeta else None)
            version = version or (de_carpeta[1] if de_carpeta else None)
            if not nombre or not version:
                continue
            clave = _normalizar_paquete(nombre)
            if clave and clave not in paquetes:
                paquetes[clave] = (clave, version)
    return list(paquetes.values())


def _paquetes_instalados(actual: str) -> list[tuple[str, str]] | None:
    """Los paquetes Python del entorno instalado: el lock del registro o, si no lo hay, sus `dist-info`."""
    ruta_lock = os.path.join(actual, "requisitos.lock")
    if os.path.isfile(ruta_lock):
        try:
            with open(ruta_lock, encoding="utf-8") as archivo:
                return resolver_lock(archivo.read())
        except (OSError, UnicodeDecodeError):
            return None
    sitios = _sitios_site_packages(actual)
    if not sitios:
        return None
    return _paquetes_site_packages(sitios)


def lock_instalado(actual: str) -> str:
    """Los paquetes del entorno instalado en `actual`, escritos como un lock; vacío si no hay ninguno que leer."""
    return "".join(f"{nombre}=={version}\n" for nombre, version in _paquetes_instalados(actual) or [])


def textos_avisos(
    ficha: dict | None, *, ident: str, nombre: str | None = None, codigo: str | None = None,
) -> list[str]:
    """Lo que se enseña en la ficha del motor: por cada aviso, el riesgo, qué hace Brida y qué hay que hacer."""
    if not isinstance(ficha, dict):
        return []
    codigo = codigo or idioma.de_la_orden()
    motor = nombre or ident
    detalle = ficha.get("avisos_detalle")
    if isinstance(detalle, list) and detalle and all(_aviso_valido(aviso) for aviso in detalle):
        return [_texto_de_aviso(aviso, ident=ident, motor=motor, codigo=codigo) for aviso in detalle]
    crudos = ficha.get("avisos")
    if isinstance(crudos, list):
        return [aviso for aviso in crudos if isinstance(aviso, str) and aviso]
    return []


def _aviso_valido(aviso: Any) -> bool:
    return isinstance(aviso, dict) and all(
        isinstance(aviso.get(campo), str) and aviso.get(campo) for campo in ("paquete", "version", "id"))


def _texto_de_aviso(aviso: dict[str, Any], *, ident: str, motor: str, codigo: str) -> str:
    paquete = aviso["paquete"]
    version = aviso["version"]
    id_aviso = aviso["id"]
    cve = aviso.get("cve")
    referencia = cve if isinstance(cve, str) and cve else id_aviso
    gravedad_dato = aviso.get("gravedad")
    clave_gravedad = _GRAVEDAD_TEXTO.get(
        gravedad_dato.strip().lower() if isinstance(gravedad_dato, str) else "",
        "aviso_motor_gravedad_desconocida",
    )
    gravedad = idioma.texto(clave_gravedad, codigo=codigo)
    resumen_dato = aviso.get("resumen")
    resumen = " ".join(resumen_dato.split()) if isinstance(resumen_dato, str) else ""
    if resumen:
        riesgo = idioma.texto("aviso_motor_riesgo", codigo=codigo, gravedad=gravedad, resumen=resumen)
    else:
        riesgo = idioma.texto("aviso_motor_riesgo_sin_resumen", codigo=codigo, gravedad=gravedad)
    if ident == "splash":
        brida = idioma.texto("aviso_motor_brida_splash", codigo=codigo, motor=motor)
    else:
        corregidos_dato = aviso.get("corregidos")
        if isinstance(corregidos_dato, list):
            corregidos = list(dict.fromkeys(
                valor for valor in corregidos_dato if isinstance(valor, str) and valor))
            if corregidos:
                brida = idioma.texto("aviso_motor_brida_con_correccion", codigo=codigo,
                                     motor=motor, corregidos=", ".join(corregidos))
            else:
                brida = idioma.texto("aviso_motor_brida_sin_correccion", codigo=codigo, motor=motor)
        else:
            brida = idioma.texto("aviso_motor_brida_correccion_desconocida", codigo=codigo, motor=motor)
    accion = idioma.texto("aviso_motor_accion", codigo=codigo)
    return "\n".join((f"{paquete} {version} · {referencia}", riesgo, brida, accion))


def revisar_instalaciones(registro: dict, carpeta_motor, ruta_instalados: str, *, ahora_s: int | None = None) -> int:
    """Actualiza como máximo una vez al día los avisos de los entornos Python instalados (registro y Splash); un
    fallo de red conserva lo anotado y no reinicia la fecha."""
    from . import util

    if not isinstance(registro, dict):
        return 0
    try:
        with open(ruta_instalados, encoding="utf-8") as archivo:
            instalados = json.load(archivo)
    except FileNotFoundError:
        instalados = {}
    except (OSError, ValueError):
        return 0
    if not isinstance(instalados, dict):
        return 0
    ahora = int(time.time()) if ahora_s is None else int(ahora_s)
    cache: dict = {}
    cambios = 0
    for ident, motor in registro.items():
        if not isinstance(motor, dict) or motor.get("gestion") not in ("registro", "actualizador"):
            continue
        actual = os.path.join(carpeta_motor(ident), "actual")
        if not os.path.isdir(actual):
            continue
        existente = instalados.get(ident)
        if existente is not None and not isinstance(existente, dict):
            continue
        ficha = dict(existente) if isinstance(existente, dict) else {}
        anterior = ficha.get("avisos_revision_s")
        if isinstance(anterior, (int, float)) and not isinstance(anterior, bool) and util.reciente(anterior, 86400, ahora):
            continue
        paquetes = _paquetes_instalados(actual)
        if paquetes is None:
            continue
        try:
            avisos, detalle = _consultar_avisos(paquetes, cache)
        except (OSError, ValueError, UnicodeDecodeError):
            continue
        ficha["avisos"] = avisos
        ficha["avisos_detalle"] = detalle
        ficha["avisos_revision_s"] = ahora
        instalados[ident] = ficha
        cambios += 1
    if cambios:
        util.guardar_json(ruta_instalados, instalados)
    return cambios


def paquetes_con_aviso(texto: str) -> list[str]:
    """Los paquetes del lock con algún aviso; ninguno si no se puede consultar."""
    try:
        return sorted({aviso.partition("==")[0] for aviso in avisos_lock(texto)})
    except (OSError, ValueError):
        return []


def _reglas() -> list[dict[str, str]]:
    """Reglas declarativas de sustitución temporal; sin versión revisada u origen esperado no rigen."""
    ruta = Path(__file__).resolve().parent / "catalogo_sustitutos.json"
    try:
        datos = json.loads(ruta.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    reglas = datos.get("sustituciones") if isinstance(datos, dict) else None
    return [
        r for r in reglas or []
        if isinstance(r, dict)
        and all(isinstance(r.get(campo), str) and r.get(campo).strip()
                for campo in ("paquete", "sustituto", "version", "origen"))
    ]


def _normalizar_origen(valor: str) -> str:
    return valor.strip().rstrip("/").lower()


def _motivo_sin_sustituto(regla: dict[str, str]) -> str | None:
    """None solo si PyPI publica la versión revisada del sustituto, sin retirar y con el origen revisado; si no,
    el motivo traducido. Nunca elige otra versión ni convierte un fallo de PyPI en una sustitución."""
    paquete = regla["paquete"]
    sustituto = regla["sustituto"].split("[", 1)[0].strip()
    version = regla["version"]
    esperado = regla["origen"]
    try:
        datos = _peticion(_PYPI.format(sustituto))
    except (OSError, ValueError) as error:
        return idioma.texto("sustituto_sin_pypi", paquete=paquete, sustituto=sustituto, error=str(error))
    try:
        releases = datos.get("releases") if isinstance(datos, dict) else None
        if not isinstance(releases, dict):
            raise ValueError("PyPI no publica versiones del paquete")
        archivos = releases.get(version)
        if not isinstance(archivos, list) or not archivos:
            return idioma.texto("sustituto_no_publicado", paquete=paquete, sustituto=sustituto, version=version)
        if not all(isinstance(archivo, dict) for archivo in archivos) or any(
                archivo.get("yanked") for archivo in archivos):
            return idioma.texto("sustituto_retirado", paquete=paquete, sustituto=sustituto, version=version)
        info = datos.get("info") if isinstance(datos.get("info"), dict) else {}
        urls = info.get("project_urls") if isinstance(info.get("project_urls"), dict) else {}
        origen = next((valor for clave, valor in urls.items()
                       if isinstance(clave, str) and clave.strip().lower() == "source" and isinstance(valor, str)), None)
        if origen is None or _normalizar_origen(origen) != _normalizar_origen(esperado):
            return idioma.texto(
                "sustituto_origen_distinto", paquete=paquete, sustituto=sustituto,
                origen=origen or "—", esperado=esperado,
            )
    except ValueError as error:
        return idioma.texto("sustituto_sin_pypi", paquete=paquete, sustituto=sustituto, error=str(error))
    return None


def sustituir(requisitos: list[str], texto: str) -> tuple[list[str] | None, list[str], list[str]]:
    """Aplica la regla declarativa sobre el entorno resuelto mientras OSV avise de la versión del lock; la
    sustitución caduca en cuanto OSV deje de avisar. El sustituto se fija siempre a la versión revisada del
    catálogo y solo si PyPI la publica sin retirar y desde el origen revisado; si no, no se sustituye y se explica
    el motivo. Devuelve los requisitos nuevos, los paquetes a excluir de la resolución y las notas; los requisitos
    son None si la regla no rige."""
    try:
        avisos = avisos_lock(texto)
    except (OSError, ValueError) as error:
        return None, [], [idioma.texto("sustituto_sin_osv", error=str(error))]
    for regla in _reglas():
        nombre = regla["paquete"]
        if not any(aviso.startswith(f"{nombre}==") for aviso in avisos):
            continue
        sustituto = regla["sustituto"]
        version = regla["version"]
        motivo = _motivo_sin_sustituto(regla)
        if motivo is not None:
            return None, [], [motivo]
        fijado = f"{sustituto}=={version}"
        notas = [idioma.texto("sustituto_aplicado", paquete=nombre, sustituto=sustituto, version=version)]
        nuevos = []
        cambiado = False
        for linea in requisitos:
            coincidencia = _RE_REQ.match(linea.strip())
            if coincidencia and coincidencia.group(1).lower() == nombre.lower():
                nuevos.append(fijado)
                cambiado = True
            else:
                nuevos.append(linea)
        if not cambiado:
            nuevos.append(fijado)
        return nuevos, [nombre], notas
    return None, [], []


def _identidades(avisos: list[str]) -> set[tuple[str, str]]:
    """Pares (paquete, aviso) sin la versión: el mismo aviso en otra versión del paquete no es un riesgo nuevo."""
    pares = set()
    for aviso in avisos:
        paquete, _, idents = aviso.partition(": ")
        nombre = re.sub(r"[-_.]+", "-", paquete.partition("==")[0]).lower()
        pares.update((nombre, ident) for ident in idents.split(","))
    return pares


def identificadores(avisos: list[str]) -> list[str]:
    """Los ids de «paquete==versión: GHSA-…,PYSEC-…», sin repetir."""
    return list(dict.fromkeys(ident for aviso in avisos for ident in aviso.partition(": ")[2].split(",") if ident))


def comprobar_lock(texto: str, *, actualizar: bool, instalado: str = "") -> tuple[bool, str, list[str]]:
    """Decisión del instalador sobre el entorno resuelto.

    Sin red o sin OSV se sigue como hasta ahora y se anota. Una actualización que añade avisos respecto al lock
    `instalado` no pasa (se conserva la instalación hasta que publiquen otra). Si todos los avisos
    los tiene ya la versión instalada, pasa: conservarla no protege y retiene los demás arreglos. Una instalación
    nueva pedida por el usuario también pasa. En los dos casos los avisos quedan anotados en su ficha. La versión
    corregida la decide la resolución con el corte vigente.

    Al retener, los avisos que devuelve son solo los que añade la versión nueva; ninguno si no se pudieron consultar los de la
    instalada, que no dice nada de la nueva y se vuelve a mirar más tarde."""
    try:
        avisos = avisos_lock(texto)
    except (OSError, ValueError) as error:
        return True, idioma.texto("avisos_sin_osv", error=str(error)), []
    if not avisos:
        return True, "", []
    if actualizar:
        try:
            previos = avisos_lock(instalado)
        except (OSError, ValueError):
            return False, idioma.texto("avisos_sin_comparar"), []
        conocidos = _identidades(previos)
        if nuevos := [aviso for aviso in avisos if not _identidades([aviso]) <= conocidos]:
            return False, idioma.texto("avisos_sin_arreglo"), nuevos
    return True, "", avisos
