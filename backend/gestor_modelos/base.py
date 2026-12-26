"""Manifiesto declarativo y lectura de dependencias de Brida; instalarlas es cosa de `base_instalacion`."""

from __future__ import annotations

import importlib.metadata
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

from . import cantidades, rutas

MANIFIESTO = Path(__file__).with_name("base_dependencias.json")
NIVELES = {"arranque", "base", "al_usarlo"}
CAMPOS = {"id", "nivel", "origen", "version_minima", "version_fijada", "sha256",
          "licencia", "bytes", "humo", "opcional", "instalable_propia", "resolutor",
          "sin_fijacion_motivo", "actualizacion"}
_VERSION = re.compile(r"(?<!\d)(v?\d+(?:\.\d+){1,3}(?:[-+.]?[A-Za-z][0-9A-Za-z.-]{0,20})?)")
_DIRECTORIOS_USUARIO = ("/opt/homebrew/bin", "/usr/local/bin")


def _aviso_ffmpeg(estado_version: str, version: str) -> str:
    nombre = f"FFmpeg {version}"
    if estado_version == "vulnerable_sin_corrección":
        return (f"{nombre} tiene un aviso de seguridad. No hay una versión corregida disponible; "
                "Brida lo actualizará automáticamente en cuanto exista.")
    if estado_version == "vulnerable":
        return (f"{nombre} tiene un aviso de seguridad. Hay una versión corregida disponible; "
                "Brida lo está actualizando automáticamente.")
    raise ValueError(f"estado de seguridad de FFmpeg no compatible: {estado_version}")


AVISO_FFMPEG_SIN_CORRECCION = _aviso_ffmpeg("vulnerable_sin_corrección", "9.1")
AVISO_FFMPEG_SIN_COMPROBAR = (
    "No se pudo comprobar si FFmpeg tiene avisos de seguridad; "
    "Brida mantiene esta versión como sin comprobar"
)
_DOMINIOS_OFICIALES = frozenset({
    "api.github.com", "api.osv.dev", "ffmpeg.org", "git-scm.com", "pypi.org",
    "registry.npmjs.org", "www.python.org"})
_CACHE_CONSULTAS: dict[tuple[str, ...], tuple[float, dict]] = {}
_CACHE_CONSULTAS_LOCK = threading.Lock()


class ManifiestoInvalido(ValueError):
    """El manifiesto no cumple el contrato o deja una dependencia sin declarar."""


class _RedireccionHTTPSDeclarada(urllib.request.HTTPRedirectHandler):
    """Valida cada destino antes de que urllib envíe una segunda petición."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        destino = urllib.parse.urlsplit(newurl)
        if destino.scheme != "https" or destino.hostname not in _DOMINIOS_OFICIALES:
            raise ValueError("la fuente redirigió fuera de los dominios oficiales declarados")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def validar_manifiesto(datos: dict) -> dict:
    if not isinstance(datos, dict) or datos.get("version_contrato") != 1:
        raise ManifiestoInvalido("el manifiesto de dependencias no tiene versión válida")
    if datos.get("niveles") != ["arranque", "base", "al_usarlo"]:
        raise ManifiestoInvalido("los niveles deben ser arranque, base y al_usarlo")
    filas = datos.get("componentes")
    if not isinstance(filas, list) or not filas:
        raise ManifiestoInvalido("el manifiesto no contiene componentes")
    vistos = set()
    for fila in filas:
        if not isinstance(fila, dict) or CAMPOS - fila.keys():
            raise ManifiestoInvalido("cada componente declara origen, versión, SHA, licencia, tamaño y humo")
        ident = fila["id"]
        if not isinstance(ident, str) or not ident or ident in vistos or fila["nivel"] not in NIVELES:
            raise ManifiestoInvalido("hay un identificador repetido o un nivel desconocido")
        vistos.add(ident)
        digest, tamano = fila["sha256"], fila["bytes"]
        if digest is not None and not re.fullmatch(r"[0-9a-f]{64}", str(digest)):
            raise ManifiestoInvalido(f"{ident}: SHA-256 no válido")
        if tamano is not None and (not isinstance(tamano, int) or tamano < 0):
            raise ManifiestoInvalido(f"{ident}: tamaño no válido")
        if not isinstance(fila["humo"], dict) or not fila["origen"] or not fila["resolutor"]:
            raise ManifiestoInvalido(f"{ident}: falta origen, humo o resolutor")
        if not isinstance(fila["instalable_propia"], bool):
            raise ManifiestoInvalido(f"{ident}: instalable_propia debe ser booleano")
        if fila["instalable_propia"] and not all((fila["version_fijada"], fila["sha256"],
                                                    fila["licencia"], fila["bytes"])):
            raise ManifiestoInvalido(f"{ident}: falta la fijación de su instalación propia")
        motivo = fila["sin_fijacion_motivo"]
        motivo_texto = motivo.strip().lower() if isinstance(motivo, str) else ""
        if not fila["licencia"] and "licencia" not in motivo_texto:
            raise ManifiestoInvalido(f"{ident}: indica la licencia o por qué no aplica")
        if not fila["version_minima"] and "versión mínima" not in motivo_texto:
            raise ManifiestoInvalido(f"{ident}: indica una versión mínima o por qué no aplica")
        if (not fila["instalable_propia"] and (digest is None or tamano is None)
                and not motivo_texto):
            raise ManifiestoInvalido(f"{ident}: explica por qué no se fija SHA-256 o tamaño")
        actualizacion = fila["actualizacion"]
        if actualizacion is not None and (not isinstance(actualizacion, dict)
                or not all(actualizacion.get(k) for k in ("tipo", "version_url", "ecosistema", "paquete"))):
            raise ManifiestoInvalido(f"{ident}: fuente de versión o avisos incompleta")
        if actualizacion and actualizacion["ecosistema"] == "GIT" and (
                not isinstance(actualizacion.get("version_tag_prefix"), str)
                or urllib.parse.urlsplit(actualizacion["paquete"]).scheme != "https"):
            raise ManifiestoInvalido(f"{ident}: fuente GIT necesita una etiqueta y repositorio HTTPS")
    if not isinstance(datos.get("ejecutables_declarados"), list):
        raise ManifiestoInvalido("el manifiesto no declara los ejecutables usados por el código")
    fuentes = datos.get("fuentes_dinamicas", {})
    if not {"motores", "servicios", "modelos"} <= fuentes.keys():
        raise ManifiestoInvalido("faltan fuentes dinámicas de motores, servicios o modelos")
    return datos


def cargar_manifiesto(ruta: str | os.PathLike | None = None) -> dict:
    try:
        datos = json.loads(Path(ruta or MANIFIESTO).read_text(encoding="utf-8"))
    except (OSError, ValueError) as fallo:
        raise ManifiestoInvalido(f"no se pudo leer el manifiesto: {fallo}") from fallo
    return validar_manifiesto(datos)


def _version(texto: str) -> str | None:
    # Hay compilaciones oficiales que añaden su web a la versión («9.1-https://…»): no es un canal de prueba.
    hallada = _VERSION.search((texto or "").replace("-https://", " https://"))
    if not hallada:
        return None
    from . import motores
    version = hallada.group(1)
    if not motores.es_version_estable(version):
        return None
    return version[1:] if version.startswith("v") else version


def _clave_version(version: str) -> tuple:
    from . import motores
    return motores._clave_version(version)


def _humo(ruta: str, argumentos: list[str], ejecutar=subprocess.run, *,
          plazo_s: float = 3) -> tuple[bool, str | None, str | None]:
    try:
        proceso = ejecutar([ruta, *argumentos], capture_output=True, text=True, timeout=plazo_s,
                           stdin=subprocess.DEVNULL,
                           env={"PATH": os.path.dirname(ruta) + ":/usr/bin:/bin",
                                "HOME": os.environ.get("HOME", "")})
    except (OSError, subprocess.SubprocessError, TypeError) as fallo:
        return False, None, type(fallo).__name__
    salida = (proceso.stdout or "") + " " + (proceso.stderr or "")
    version = _version(salida)
    if proceso.returncode or version is None:
        return False, None, "el humo no confirmó una versión"
    return True, version, None


def _version_suficiente(actual: str, minima: str | None) -> bool:
    obtenida = _version(actual)
    requerida = _version(minima or "")
    return obtenida is not None and (requerida is None or _clave_version(obtenida) >= _clave_version(requerida))


def _misma_version(a: str, b: str) -> bool:
    return _clave_version(a) == _clave_version(b)


def _probar_fila(fila: dict, ruta: str, ejecutar) -> dict:
    argumentos = fila["humo"].get("argumentos", ["--version"])
    sano, version, motivo = _humo(ruta, argumentos, ejecutar)
    minimo = None if fila.get("actualizacion") else fila["version_minima"]
    suficiente = sano and _version_suficiente(version, minimo)
    if sano and not suficiente:
        motivo = f"versión {version} inferior a {minimo}"
    try:
        tamano = os.path.getsize(ruta)
    except OSError:
        tamano = None
    return {"sano": suficiente, "version": version, "motivo": motivo, "ruta": ruta,
            "ocupacion_ejecutable_bytes": tamano}


def _buscar(comando: str, path: str | None) -> str | None:
    return shutil.which(comando, path=path)


def consultar_version_y_avisos(pieza: dict, version: str, solicitar=None) -> dict:
    """Consulta la última estable oficial y OSV; devuelve desconocido si alguna fuente falla."""
    fuente = pieza.get("actualizacion")
    if not fuente:
        return {"ultima": None, "avisos": None}
    clave = (fuente["tipo"], fuente["version_url"], fuente["ecosistema"], fuente["paquete"], version)
    cacheable = solicitar is None
    if cacheable:
        ahora = time.monotonic()
        with _CACHE_CONSULTAS_LOCK:
            entrada = _CACHE_CONSULTAS.get(clave)
            if entrada and entrada[0] > ahora:
                return {**entrada[1], "avisos": list(entrada[1]["avisos"] or [])
                        if entrada[1]["avisos"] is not None else None}
    solicitar = solicitar or _solicitar_json
    try:
        respuesta = solicitar(fuente["version_url"], None)
        if fuente["tipo"] == "pypi":
            versiones = [estable for nombre, archivos in respuesta.get("releases", {}).items()
                         if isinstance(archivos, list) and archivos
                         and any(isinstance(archivo, dict) and not archivo.get("yanked") for archivo in archivos)
                         and (estable := _version(nombre))]
            ultima = max(versiones, key=_clave_version) if versiones else _version(
                respuesta.get("info", {}).get("version", ""))
        elif fuente["tipo"] == "npm":
            ultima = _version(respuesta.get("version", ""))
        elif fuente["tipo"] == "ffmpeg":
            html = respuesta.decode("utf-8", errors="replace") if isinstance(respuesta, bytes) else str(respuesta)
            coincidencia = re.search(r"FFmpeg\s+\d+(?:\.\d+){1,2}[^<]*", html)
            ultima = _version(coincidencia.group()) if coincidencia else None
        elif fuente["tipo"] == "python":
            html = respuesta.decode("utf-8", errors="replace") if isinstance(respuesta, bytes) else str(respuesta)
            rama = _clave_version(version)
            disponibles = [v for v in re.findall(r"Python\s+(\d+\.\d+\.\d+)", html)
                           if rama and _version(v) and _clave_version(v)[:2] == rama[:2]]
            ultima = max(disponibles, key=_clave_version) if disponibles else None
        elif fuente["tipo"] == "git-scm":
            html = respuesta.decode("utf-8", errors="replace") if isinstance(respuesta, bytes) else str(respuesta)
            coincidencia = re.search(r"Latest version:\s*([0-9]+(?:\.[0-9]+){1,2})", html)
            ultima = _version(coincidencia.group(1)) if coincidencia else None
        elif fuente["tipo"] == "github-etiquetas":
            etiquetas = respuesta if isinstance(respuesta, list) else []
            versiones = [v for t in etiquetas if isinstance(t, dict) and (v := _version(t.get("name", "")))]
            ultima = max(versiones, key=_clave_version) if versiones else None
        else:
            ultima = _version(respuesta.get("tag_name", ""))
        version_osv = f"{fuente.get('version_tag_prefix', '')}{version}"
        consulta = json.dumps({"package": {"name": fuente["paquete"],
                                             "ecosystem": fuente["ecosistema"]},
                               "version": version_osv}).encode()
        respuesta_osv = solicitar("https://api.osv.dev/v1/query", consulta)
        avisos_crudos = respuesta_osv.get("vulns")
        if not isinstance(avisos_crudos, list):
            raise ValueError("OSV no devolvió una lista de avisos")
        prefijo = fuente.get("version_tag_prefix", "")
        avisos = []
        for aviso in avisos_crudos:
            corregidas = set()
            for afectada in aviso.get("affected", []):
                for rango in afectada.get("ranges", []):
                    for evento in rango.get("events", []):
                        fijada = evento.get("fixed")
                        if not isinstance(fijada, str):
                            continue
                        if prefijo and fijada.startswith(prefijo):
                            fijada = fijada[len(prefijo):]
                        version_fijada = _version(fijada)
                        if version_fijada:
                            corregidas.add(version_fijada)
            avisos.append({"id": aviso.get("id"), "resumen": aviso.get("summary", ""),
                           "versiones_corregidas": sorted(corregidas, key=_clave_version)})
        resultado = {"ultima": ultima or None,
                     "avisos": avisos}
    except (OSError, ValueError, KeyError, TypeError, AttributeError, urllib.error.URLError):
        resultado = {"ultima": None, "avisos": None}
    if cacheable:
        caducidad = time.monotonic() + (900 if resultado["ultima"] is not None and resultado["avisos"] is not None else 5)
        with _CACHE_CONSULTAS_LOCK:
            _CACHE_CONSULTAS[clave] = (caducidad, resultado)
    return resultado


def _solicitar_json(url: str, cuerpo: bytes | None) -> dict | bytes:
    partes = urllib.parse.urlsplit(url)
    if partes.scheme != "https" or partes.hostname not in _DOMINIOS_OFICIALES:
        raise ValueError("la consulta de versiones solo admite fuentes oficiales HTTPS declaradas")
    html = partes.hostname in {"ffmpeg.org", "git-scm.com", "www.python.org"}
    cabeceras = {"User-Agent": "Dependency-Health-Checker/1.0",
                 "Accept": "text/html,application/json" if html else "application/json"}
    if cuerpo is not None:
        cabeceras["Content-Type"] = "application/json"
    solicitud = urllib.request.Request(url, data=cuerpo, headers=cabeceras)
    abridor = urllib.request.build_opener(_RedireccionHTTPSDeclarada())
    with abridor.open(solicitud, timeout=2) as respuesta:
        destino = urllib.parse.urlsplit(respuesta.geturl())
        if destino.scheme != "https" or destino.hostname not in _DOMINIOS_OFICIALES:
            raise ValueError("la fuente redirigió fuera de los dominios oficiales declarados")
        datos = respuesta.read((2 << 20) + 1)
    if len(datos) > (2 << 20):
        raise ValueError(f"la respuesta de versiones supera el límite de {cantidades.disco(2 << 20)}")
    if url.startswith(("https://ffmpeg.org/", "https://git-scm.com/", "https://www.python.org/")):
        return datos
    return json.loads(datos)


def _estado_version(pieza: dict, version: str, consultar=None) -> dict:
    consultar = consultar or consultar_version_y_avisos
    resultado = consultar(pieza, version)
    ultima, avisos = resultado.get("ultima"), resultado.get("avisos")
    if ultima is None or avisos is None:
        estado_version = "versión sin comprobar"
    elif avisos:
        # La versión corregida debe cubrir cada aviso, no solo uno de ellos.
        hay_correccion = all(
            any(_clave_version(corregida) <= _clave_version(ultima)
                for corregida in aviso.get("versiones_corregidas", []))
            for aviso in avisos)
        estado_version = ("vulnerable_sin_corrección" if not hay_correccion
                          and pieza.get("id") in {"ffmpeg", "ffprobe"} else "vulnerable")
    elif (pieza.get("actualizacion") or {}).get("ecosistema") == "GIT":
        # OSV no expone si un tag GIT sin avisos está indexado. Cero resultados no
        # demuestran que la versión esté limpia; se conserva como desconocida.
        estado_version = "versión sin comprobar"
    else:
        estado_version = "al_dia" if _clave_version(version) == _clave_version(ultima) else "desactualizada"
    return {"estado_version": estado_version, "ultima_version_estable": ultima,
            "avisos_seguridad": avisos or []}


def _estado_copia_propia(pieza: dict, consultar=None) -> dict:
    version = pieza.get("version_fijada")
    if not version or not pieza.get("actualizacion"):
        return {"version": version, "estado_version": "versión sin comprobar",
                "ultima_version_estable": None, "avisos_seguridad": []}
    return {"version": version, **_estado_version(pieza, version, consultar)}


def _rutas_candidatas(comando: str, path: str | None, casa: str | os.PathLike | None) -> list[str]:
    # Lo que viaja en la app va delante: es la versión fijada y no depende de lo que haya en el Mac.
    candidatas = [rutas.herramienta_app(comando)]
    # Preguntarle la versión al `git` de un Mac sin Xcode abre el aviso de Apple que ofrece instalarlo.
    buscada = None if comando in rutas.DE_XCODE and not rutas.herramientas_desarrollo() else _buscar(comando, path)
    if buscada:
        candidatas.append(buscada)
    home = Path(casa).expanduser() if casa is not None else Path.home()
    candidatas.extend(str(Path(directorio) / comando) for directorio in
                      (home / ".local/bin", home / ".bun/bin", home / "Library/Application Support/Tern/omp/bin",
                       *_DIRECTORIOS_USUARIO))
    candidatas.append(os.path.join(rutas.RUNTIMES, comando, "actual", comando))
    return list(dict.fromkeys(candidatas))


def _resolver(pieza: dict, *, path: str | None, casa, ejecutar, consultar=None) -> dict | None:
    ultimo_vulnerable = None
    incluida_vulnerable = None
    ffmpeg_sin_correccion = None
    ffmpeg_sin_comprobar = None
    for ruta in _rutas_candidatas(pieza["id"], path, casa):
        from . import motores
        if motores._no_responde(ruta):
            continue
        if not os.path.isfile(ruta) or not os.access(ruta, os.X_OK):
            continue
        candidata = _probar_fila(pieza, ruta, ejecutar)
        if not candidata["sano"]:
            continue
        estado = _estado_version(pieza, candidata["version"], consultar)
        candidata.update(estado)
        if estado["estado_version"] == "vulnerable_sin_corrección":
            ultima = estado.get("ultima_version_estable")
            # Si no hay versión corregida, solo se permite la última estable fijada por la fuente oficial.
            if (pieza["id"] in {"ffmpeg", "ffprobe"} and ultima
                    and _clave_version(candidata["version"]) == _clave_version(ultima)):
                ffmpeg_sin_correccion = candidata
            continue
        if estado["estado_version"] == "vulnerable":
            if ruta == rutas.herramienta_app(pieza["id"]):
                incluida_vulnerable = candidata
            else:
                ultimo_vulnerable = candidata
            continue
        if (pieza["id"] in {"ffmpeg", "ffprobe"}
                and estado["estado_version"] == "versión sin comprobar"):
            previa = ffmpeg_sin_comprobar
            if (previa is None or _clave_version(candidata["version"])
                    > _clave_version(previa["version"])):
                ffmpeg_sin_comprobar = candidata
            continue
        return candidata
    return ffmpeg_sin_correccion or ffmpeg_sin_comprobar or incluida_vulnerable or ultimo_vulnerable


def ejecutable(ident: str, *, path: str | None = None,
               casa: str | os.PathLike | None = None, ejecutar=subprocess.run,
               consultar=None) -> str | None:
    """Devuelve la herramienta externa sana o indica que falta."""
    datos = cargar_manifiesto()
    pieza = next((f for f in datos["componentes"] if f["id"] == ident), None)
    if pieza is None or ident not in datos["ejecutables_declarados"]:
        raise ManifiestoInvalido(f"{ident}: ejecutable sin declarar")
    candidata = _resolver(pieza, path=path, casa=casa, ejecutar=ejecutar, consultar=consultar)
    estado_version = candidata.get("estado_version") if candidata else None
    sin_correccion_usable = (estado_version == "vulnerable_sin_corrección"
                             and ident in {"ffmpeg", "ffprobe"})
    # La copia de la app solo cambia al actualizar Brida: si no hay otra sana se sigue usando, porque sin ella no se podría
    # instalar ni actualizar ningún motor. `estado` avisa de ello.
    incluida = candidata is not None and candidata["ruta"] == rutas.herramienta_app(ident)
    return candidata["ruta"] if candidata and (estado_version != "vulnerable" or sin_correccion_usable or incluida) else None


def estado(*, manifiesto: dict | None = None, path: str | None = None,
           casa: str | os.PathLike | None = None, ejecutar=subprocess.run,
           consultar=None, incluir_registros: bool = True) -> dict:
    """Lee disponibilidad por capacidad y versión y declara qué copia propia falta instalar."""
    datos = validar_manifiesto(manifiesto) if manifiesto is not None else cargar_manifiesto()
    filas = []
    for pieza in datos["componentes"]:
        fila = {k: pieza[k] for k in CAMPOS}
        if pieza["id"] == "python-app":
            version = ".".join(map(str, sys.version_info[:3]))
            salud = _estado_version(pieza, version, consultar)
            estado_python = "presente" if _version_suficiente(version, pieza["version_minima"]) else "version_incompatible"
            if salud["estado_version"] == "vulnerable":
                estado_python = "vulnerable"
            fila.update(estado=estado_python, version=version, **salud,
                        ocupacion_ejecutable_bytes=None, ruta="runtime activo")
        elif pieza["id"] == "packaging":
            try:
                version = importlib.metadata.version("packaging")
                salud = _estado_version(pieza, version, consultar)
                estado_paquete = "presente" if _version_suficiente(version, pieza["version_minima"]) else "version_incompatible"
                if salud["estado_version"] == "vulnerable":
                    estado_paquete = "vulnerable"
                fila.update(estado=estado_paquete, version=version, **salud, ruta="runtime activo",
                            ocupacion_ejecutable_bytes=None)
            except importlib.metadata.PackageNotFoundError:
                fila.update(estado="pendiente", version=None, ruta=None, ocupacion_ejecutable_bytes=None)
        elif pieza["id"] in {"gltfkit2", "mcode-servidor"}:
            fila.update(estado="incluida_en_app", version=pieza["version_fijada"],
                        ruta=None, ocupacion_ejecutable_bytes=None)
        elif pieza["id"] == "modelos-control":
            ruta = Path(__file__).resolve().parents[1] / "bin" / "modelos-control"
            if ruta.is_file() and os.access(ruta, os.X_OK):
                fila.update(estado="presente", version=None, ruta=str(ruta), decision=None,
                            ocupacion_ejecutable_bytes=os.path.getsize(ruta))
            else:
                candidata = _resolver(pieza, path=path, casa=casa, ejecutar=ejecutar, consultar=consultar)
                if candidata:
                    fila.update(estado="reutilizada", **candidata)
                    fila["decision"] = "reutilizar_externa"
                else:
                    fila.update(estado="pendiente", decision="resolver_dependencia", version=None,
                                ruta=None, motivo="no está disponible en el paquete ni en las rutas de búsqueda",
                                ocupacion_ejecutable_bytes=None)
        elif pieza["id"] in datos["ejecutables_declarados"]:
            candidata = _resolver(pieza, path=path, casa=casa, ejecutar=ejecutar, consultar=consultar)
            if (candidata and candidata.get("estado_version") == "vulnerable_sin_corrección"
                    and pieza["id"] in {"ffmpeg", "ffprobe"}):
                aviso = _aviso_ffmpeg("vulnerable_sin_corrección", candidata["version"])
                fila.update(estado="reutilizada_con_aviso",
                            **{k: v for k, v in candidata.items() if k not in {"sano", "motivo"}},
                            decision="usar_con_aviso", aviso=aviso, motivo=aviso)
            elif (candidata and pieza["id"] in {"ffmpeg", "ffprobe"}
                  and candidata.get("estado_version") == "versión sin comprobar"):
                fila.update(estado="reutilizada_con_aviso",
                            **{k: v for k, v in candidata.items() if k not in {"sano", "motivo"}},
                            decision="usar_con_aviso", aviso=AVISO_FFMPEG_SIN_COMPROBAR,
                            motivo=AVISO_FFMPEG_SIN_COMPROBAR)
            elif candidata and candidata.get("estado_version") not in {"vulnerable", "vulnerable_sin_corrección"}:
                fila.update(estado="reutilizada", **{k: v for k, v in candidata.items() if k != "sano"})
                fila["decision"] = "reutilizar_externa"
            elif candidata and candidata.get("estado_version") in {"vulnerable", "vulnerable_sin_corrección"}:
                propia = _estado_copia_propia(pieza, consultar) if pieza["instalable_propia"] else {}
                if not propia:
                    propia = {"version": candidata["version"],
                              "estado_version": candidata["estado_version"],
                              "ultima_version_estable": candidata["ultima_version_estable"],
                              "avisos_seguridad": candidata["avisos_seguridad"]}
                propia_vulnerable = propia.get("estado_version") in {"vulnerable", "vulnerable_sin_corrección"}
                decision = "resolver_dependencia" if propia_vulnerable or not pieza["instalable_propia"] else "instalar_propia"
                estado_fila = "vulnerable" if propia_vulnerable or not pieza["instalable_propia"] else "instalacion_propia_pendiente"
                version_resuelta = propia.get("version") or candidata["version"]
                aviso = (_aviso_ffmpeg("vulnerable", version_resuelta)
                         if pieza["id"] == "ffmpeg" and estado_fila == "vulnerable" else None)
                fila.update(estado=estado_fila, decision=decision,
                            version=version_resuelta, ruta=None,
                            motivo=aviso or "la copia externa tiene avisos de seguridad conocidos",
                            **{k: v for k, v in propia.items() if k != "version"},
                            ocupacion_ejecutable_bytes=None)
                if aviso:
                    fila["aviso"] = aviso
                fila["version_externa_vulnerable"] = candidata["version"]
            else:
                propia = _estado_copia_propia(pieza, consultar) if pieza["instalable_propia"] else {}
                propia_vulnerable = propia.get("estado_version") in {
                    "vulnerable", "vulnerable_sin_corrección"}
                if propia_vulnerable:
                    estado_fila, decision = "vulnerable", "resolver_dependencia"
                else:
                    estado_fila = "instalacion_propia_pendiente" if pieza["instalable_propia"] else (
                        "opcional_ausente" if pieza["opcional"] else "pendiente")
                    decision = "instalar_propia" if pieza["instalable_propia"] else (
                        "omitir_opcional" if pieza["opcional"] else "resolver_dependencia")
                fila.update(estado=estado_fila, decision=decision, version=propia.get("version"), ruta=None,
                            motivo=("la versión fijada tiene avisos de seguridad conocidos" if propia_vulnerable
                                    else (candidata or {}).get("motivo") or "no está disponible"),
                            **{k: v for k, v in propia.items() if k != "version"},
                            ocupacion_ejecutable_bytes=None)
        else:
            fila.update(estado="declarada_dinamica", version=pieza["version_fijada"], ruta=None,
                        ocupacion_ejecutable_bytes=None)
        filas.append(fila)
    ocupacion = sum(tamano for _, tamano in {(f["sha256"], f["bytes"]) for f in filas
                                             if isinstance(f.get("bytes"), int)})
    resultado = {"version_contrato": 1, "estado": "ok", "error": None,
                 "dependencias": filas,
                 "resumen": {"componentes": len(filas), "bytes_declarados_conocidos": ocupacion,
                             "bytes_dinamicos": [r["id"] for r in filas if r["bytes"] is None],
                             "faltantes": [r["id"] for r in filas if r["estado"] in
                                            ("pendiente", "version_incompatible",
                                             "instalacion_propia_pendiente", "vulnerable")],
                             "opcionales_ausentes": [r["id"] for r in filas if r["estado"] == "opcional_ausente"]},
                 "fuentes_dinamicas": datos["fuentes_dinamicas"]}
    if incluir_registros:
        resultado["motores"] = _capturar("no se pudo leer el reconciliador", "motores_reconciliar")
        resultado["servicios"] = _capturar("no se pudo sondear el estado de servicios", "servicios_externos")
    return resultado


def estado_version(componente: str, version: str, *, manifiesto: dict | None = None,
                   consultar=None) -> dict:
    """Salud de seguridad de una versión concreta de un componente del manifiesto.

    `estado` informa la versión fijada o detectada en el runtime; esta consulta la versión
    que se indique, para que la App juzgue candidatos de instalación antes de cargarlos.
    Sin red o sin fuente declarada, la versión queda «sin comprobar» en vez de fallar.
    """
    datos = validar_manifiesto(manifiesto) if manifiesto is not None else cargar_manifiesto()
    pieza = next((p for p in datos["componentes"] if p["id"] == componente), None)
    if pieza is None:
        return {"version_contrato": 1, "estado": "error",
                "error": {"codigo": "entrada",
                          "mensaje": f"el componente «{componente}» no está en el manifiesto de base"}}
    return {"version_contrato": 1, "estado": "ok", "error": None,
            **_estado_version(pieza, version, consultar)}


def _capturar(mensaje: str, modulo: str) -> dict:
    try:
        if modulo == "motores_reconciliar":
            from . import motores_reconciliar
            return motores_reconciliar.estado()
        from . import servicios_externos
        return servicios_externos.inventariar()
    except Exception as fallo:
        return {"estado": "error", "error": f"{mensaje}: {type(fallo).__name__}"}
