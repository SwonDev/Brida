"""Listas de bloqueo del navegador de Brida: manifiesto fijado, descarga verificada y conversión.

`catalogo_listas_bloqueo.json` es dato, no código: cada fila declara su repositorio de origen, el
commit fijado, la ruta, el blob de git, los bytes, el SHA-256, la URL HTTPS, la licencia con su
fuente y la atribución. El conversor (SafariConverterLib) también queda fijado por versión, bytes
y SHA-256. Nada se descarga ni se ejecuta sin su expediente completo: una fila incompleta no se
usa y explica la causa.

El ciclo descarga cada lista por HTTPS (la primitiva de `motores` verifica el SHA-256 y el tope de
tamaño), la convierte con el conversor fijado a JSON de WebKit y comprueba que el resultado es una
lista no vacía de reglas con `trigger` y `action`; la versión queda como candidata
(`origen.txt.candidato` y `webkit.json.candidato`) y la activa no se toca. Un fallo de red, de
hash, de tamaño o de conversión deja la última versión válida intacta y la orden es reintentable;
un hash distinto del manifiesto no lo es (exige un manifiesto nuevo). Solo la App puede compilar
con WebKit: la activación es una orden explícita del contrato App↔CLI
(`activar <id> <versión> --compilada <identificador>`), que la App emite únicamente después de
compilar la candidata con `WKContentRuleListStore` (`Navegador/ListasBloqueoNavegador.swift`) y
que el backend acepta solo para una candidata ya verificada cuyo identificador compilado
corresponda a ella; sin identificador, o si no corresponde, la orden se rechaza y no cambia
nada. La activación exige la orden explícita con el identificador de la compilación; el backend no ve
WebKit, así que el identificador se deriva de lista y versión: la compuerta protege de activaciones no
explícitas, no demuestra la compilación, y ningún camino automático emite la orden hoy. La compilación
ocurre fuera del hilo principal y
con una cuota conservadora por bloque, porque el límite de reglas de WebKit varía entre
versiones y no es un contrato estable de Apple.

El estado vive bajo la raíz de datos de Brida (`listas-bloqueo/`): por lista `origen.txt` y
`webkit.json` activos junto a sus candidatas `.candidato`, el binario del conversor y `estado.json`
con la última comprobación y la próxima (24 h con demora aleatoria, para que varias Brida no
golpeen el origen a la vez). Ninguna salida
lleva token ni URL firmada: estas listas son públicas y Brida no usa credenciales aquí; la cuenta
vinculada de Hugging Face solo se usa en la descarga de modelos con `Authorization: Bearer`.
"""
from __future__ import annotations

import contextlib
import fcntl
import functools
import json
import os
import random
import re
import shutil
import subprocess
from datetime import datetime, timedelta, timezone

from . import espacio, hf, motores, rutas, util

VERSION_CONTRATO = 1
CATALOGO = os.path.join(os.path.dirname(__file__), "catalogo_listas_bloqueo.json")
SUBCARPETA = "listas-bloqueo"
ESTADO = "estado.json"
RUTA_CONVERSOR = os.path.join("conversor", "bin")
INTERVALO_COMPROBACION_S = 24 * 3600
JITTER_MAX_S = 3600
CONVERSION_TIMEOUT_S = 120
RE_SHA256 = re.compile(r"^[0-9a-f]{64}$")
RE_SHA1 = re.compile(r"^[0-9a-f]{40}$")
RE_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
RE_RUTA = re.compile(r"^(?!.*\.\.)[A-Za-z0-9_][A-Za-z0-9._-]*(/[A-Za-z0-9_][A-Za-z0-9._-]*)*$")
TIPOS_LISTA = ("anuncios", "rastreadores")
# La misma causa no se repara igual: un hash distinto no mejora reintentando y una red caída sí.
REPARABLES = {"red", "conversion", "conversor", "ocupado", "espacio", "almacenamiento"}
NO_REINTENTABLES = {"hash-distinto", "tamano", "catalogo", "compilada"}


class ErrorListas(RuntimeError):
    def __init__(self, codigo: str, mensaje: str, **extra):
        super().__init__(mensaje)
        self.codigo = codigo
        self.extra = extra


class ErrorCatalogo(ErrorListas):
    def __init__(self, mensaje: str, **extra):
        super().__init__("catalogo", mensaje, **extra)


class DescargaFallida(ErrorListas):
    def __init__(self, mensaje: str, **extra):
        super().__init__("red", mensaje, **extra)


class HashDistinto(ErrorListas):
    def __init__(self, mensaje: str, **extra):
        super().__init__("hash-distinto", mensaje, **extra)


class TamanoDistinto(ErrorListas):
    def __init__(self, mensaje: str, **extra):
        super().__init__("tamano", mensaje, **extra)


class ErrorConversion(ErrorListas):
    def __init__(self, mensaje: str, **extra):
        super().__init__("conversion", mensaje, **extra)


class ErrorConversor(ErrorListas):
    def __init__(self, mensaje: str, **extra):
        super().__init__("conversor", mensaje, **extra)


class Ocupado(ErrorListas):
    def __init__(self, mensaje: str, **extra):
        super().__init__("ocupado", mensaje, **extra)


def _ok(**datos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None, **datos}


def _error(codigo: str, mensaje: str, **extra) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "error",
            "error": {"codigo": codigo, "mensaje": mensaje},
            "reparar": codigo in REPARABLES, "reintentar": codigo not in NO_REINTENTABLES, **extra}


def _tipado(funcion):
    """Convierte lo tipado en su respuesta y cualquier `OSError` en `almacenamiento`: nunca «error interno»."""

    @functools.wraps(funcion)
    def interior(*args, **kwargs):
        try:
            return funcion(*args, **kwargs)
        except ErrorListas as e:
            return _error(e.codigo, str(e), **e.extra)
        except OSError as e:
            return _error("almacenamiento", f"error de almacenamiento: {e}")

    return interior


def _texto(valor) -> str:
    return valor.strip() if isinstance(valor, str) else ""


def _catalogo(catalogo: dict | None = None, ruta: str | None = None) -> dict:
    """El manifiesto fijado, validado entero: sin expediente completo ninguna fila se usa."""
    if catalogo is None:
        try:
            with open(ruta or CATALOGO, encoding="utf-8") as f:
                catalogo = json.load(f)
        except OSError as e:
            raise ErrorCatalogo(f"el manifiesto de listas no se puede leer: {e}") from e
        except ValueError as e:
            raise ErrorCatalogo(f"el manifiesto de listas no es un JSON válido: {e}") from e
    if not isinstance(catalogo, dict):
        raise ErrorCatalogo("el manifiesto de listas no es un objeto")
    conversor = catalogo.get("conversor")
    if not isinstance(conversor, dict):
        raise ErrorCatalogo("el manifiesto de listas no trae conversor")
    fallos = [f"conversor: {d}" for d in _defectos_conversor(conversor)]
    filas = catalogo.get("listas")
    if not isinstance(filas, list) or not filas:
        raise ErrorCatalogo("el manifiesto de listas no trae ninguna lista")
    for i, fila in enumerate(filas):
        if not isinstance(fila, dict):
            fallos.append(f"lista {i}: no es un objeto")
            continue
        fallos += [f"lista «{_texto(fila.get('id')) or i}»: {d}" for d in _defectos_fila(fila)]
    if fallos:
        raise ErrorCatalogo("; ".join(fallos))
    return catalogo


def _defectos_conversor(conv: dict) -> list[str]:
    fallos = []
    if not RE_ID.match(_texto(conv.get("id"))):
        fallos.append("id no válido")
    for campo in ("nombre", "version", "licencia", "licencia_fuente", "atribucion", "safari_version"):
        if not _texto(conv.get(campo)):
            fallos.append(f"falta {campo}")
    if not _texto(conv.get("licencia_fuente")).startswith("https://"):
        fallos.append("la fuente de la licencia no es HTTPS")
    if not _texto(conv.get("url")).startswith("https://"):
        fallos.append("la URL del conversor no es HTTPS")
    if not isinstance(conv.get("bytes"), int) or isinstance(conv.get("bytes"), bool) or conv["bytes"] <= 0:
        fallos.append("bytes no válidos")
    if not RE_SHA256.match(_texto(conv.get("sha256"))):
        fallos.append("SHA-256 no válido")
    if not isinstance(conv.get("max_json_bytes"), int) or isinstance(conv.get("max_json_bytes"), bool) \
            or conv["max_json_bytes"] <= 0:
        fallos.append("tope de JSON no válido")
    return fallos


def _defectos_fila(fila: dict) -> list[str]:
    fallos = []
    ident = _texto(fila.get("id"))
    if not RE_ID.match(ident):
        fallos.append("id no válido")
    if not _texto(fila.get("nombre")):
        fallos.append("falta nombre")
    if fila.get("tipo") not in TIPOS_LISTA:
        fallos.append("tipo no es anuncios ni rastreadores")
    repo, commit, ruta, blob = (_texto(fila.get(c)) for c in ("repo", "commit", "ruta", "blob"))
    if "/" not in repo:
        fallos.append("repo no válido")
    if not RE_SHA1.match(commit):
        fallos.append("commit no fijado (40 hex)")
    if not RE_RUTA.match(ruta):
        fallos.append("ruta no es relativa segura")
    if not RE_SHA1.match(blob):
        fallos.append("blob de git no fijado")
    esperada = f"https://raw.githubusercontent.com/{repo}/{commit}/{ruta}"
    if _texto(fila.get("url")) != esperada:
        fallos.append("la URL no corresponde al repo, commit y ruta fijados")
    if not isinstance(fila.get("bytes"), int) or isinstance(fila.get("bytes"), bool) or fila["bytes"] <= 0:
        fallos.append("bytes no válidos")
    if not RE_SHA256.match(_texto(fila.get("sha256"))):
        fallos.append("SHA-256 no válido")
    for campo in ("licencia", "licencia_fuente", "atribucion"):
        if not _texto(fila.get(campo)):
            fallos.append(f"falta {campo}")
    if not _texto(fila.get("licencia_fuente")).startswith("https://"):
        fallos.append("la fuente de la licencia no es HTTPS")
    return fallos


def _raiz(raiz: str | None) -> str:
    base = raiz or rutas.raiz_datos()
    if not base:
        raise ErrorListas("espacio", "no hay raíz de datos disponible: el volumen de datos de Brida "
                                     "no está montado ni configurado")
    return os.path.abspath(base)


def _base(raiz: str | None) -> str:
    return os.path.join(_raiz(raiz), SUBCARPETA)


def _descargar_verificado(url: str, destino: str, bytes_esperados: int, sha256: str) -> None:
    """Descarga con la primitiva de motores y clasifica sus fallos: hash, tope y red."""
    try:
        motores._descargar(url, destino, sha256, bytes_esperados)
    except motores.HuellaDistinta as e:
        raise HashDistinto(str(e)) from e
    except motores.DescargaExcedida as e:
        raise TamanoDistinto(str(e)) from e
    except motores.SinMotor as e:
        raise DescargaFallida(f"la descarga no se completó: {e}") from e
    except OSError as e:
        raise DescargaFallida(f"la descarga no se completó: {e}") from e


def _descargar_defecto(url: str, destino: str, bytes_esperados: int, sha256: str) -> None:
    """Descarga por defecto: exige https y verifica el SHA-256 y el tope de tamaño."""
    if not url.startswith("https://"):
        raise DescargaFallida("la descarga debe ser https")
    _descargar_verificado(url, destino, bytes_esperados, sha256)


def _traer(fila: dict, destino: str, descargar) -> None:
    """Descarga la lista del manifiesto y exige sus bytes y su SHA-256 exactos."""
    os.makedirs(os.path.dirname(destino), exist_ok=True)
    descargar(fila["url"], destino, fila["bytes"], fila["sha256"])
    if os.path.getsize(destino) != fila["bytes"] or hf.sha256_archivo(destino) != fila["sha256"]:
        raise HashDistinto("el tamaño o la huella no coinciden tras la descarga", lista=fila["id"])


def _asegurar_conversor(base: str, conversor: dict, descargar) -> tuple[str, bool]:
    """El conversor fijado ya verificado; si falta o fue alterado, se descarga con su SHA-256."""
    destino = os.path.join(base, RUTA_CONVERSOR)
    if os.path.exists(destino):
        if hf.sha256_archivo(destino) == conversor["sha256"]:
            return destino, False
        # Alterado o corrupto: no se ejecuta nunca; se retira y lo sustituye la descarga fijada.
        os.unlink(destino)
    staging = destino + ".descarga"
    try:
        os.makedirs(os.path.dirname(destino), exist_ok=True)
        descargar(conversor["url"], staging, conversor["bytes"], conversor["sha256"])
        if os.path.getsize(staging) != conversor["bytes"] or hf.sha256_archivo(staging) != conversor["sha256"]:
            raise HashDistinto("el conversor descargado no coincide con el manifiesto",
                               conversor=conversor["id"])
        os.replace(staging, destino)
        os.chmod(destino, 0o755)
        return destino, True
    finally:
        if os.path.exists(staging):
            os.unlink(staging)


def _acotar(salida: bytes, limite: int = 200) -> str:
    texto = " ".join(salida.decode("utf-8", "replace").split())
    return texto[:limite] + ("…" if len(texto) > limite else "")


def _convertir(binario: str, origen: str, destino: str, conversor: dict, lista: str) -> None:
    argv = [binario, "convert",
            "--safari-version", conversor["safari_version"],
            "--max-json-size-bytes", str(conversor["max_json_bytes"]),
            "--input-path", origen, "--safari-rules-json-path", destino]
    try:
        proc = subprocess.run(argv, capture_output=True, timeout=CONVERSION_TIMEOUT_S)
    except subprocess.TimeoutExpired as e:
        raise ErrorConversion(f"la conversión tardó más de {CONVERSION_TIMEOUT_S} s; se descarta el intento",
                              lista=lista) from e
    except OSError as e:
        raise ErrorConversor(f"el conversor no se pudo ejecutar: {e}", conversor=conversor["id"]) from e
    if proc.returncode != 0:
        raise ErrorConversion(f"el conversor falló (código {proc.returncode}): {_acotar(proc.stderr)}",
                              lista=lista)
    if not os.path.exists(destino):
        raise ErrorConversion("el conversor no escribió la lista WebKit", lista=lista)


def _leer_json(ruta: str) -> dict | list:
    try:
        with open(ruta, encoding="utf-8") as f:
            return json.load(f)
    except OSError as e:
        raise ErrorConversion(f"la lista convertida no se puede leer: {e}") from e
    except ValueError as e:
        raise ErrorConversion(f"la lista convertida no es un JSON válido: {e}") from e


def _validar_webkit(ruta: str, lista: str) -> int:
    """El resultado de la conversión debe ser una lista no vacía de reglas con trigger y action."""
    datos = _leer_json(ruta)
    if not isinstance(datos, list) or not datos:
        raise ErrorConversion("la lista WebKit convertida no es una lista no vacía de reglas", lista=lista)
    for regla in datos:
        if not isinstance(regla, dict) or "trigger" not in regla or "action" not in regla:
            raise ErrorConversion("la lista WebKit convertida trae una regla sin trigger o action", lista=lista)
    return len(datos)


def _leer_estado(base: str) -> dict:
    ruta = os.path.join(base, ESTADO)
    if not os.path.exists(ruta):
        return {}
    datos = util.leer_json(ruta, None)
    return datos if isinstance(datos, dict) else {}


def _ahora(ahora: datetime | None) -> datetime:
    return ahora or datetime.now(timezone.utc)


def _iso(momento: datetime) -> str:
    return momento.astimezone(timezone.utc).isoformat(timespec="seconds")


def _version(fila: dict) -> str:
    return f"{fila['commit'][:12]}@{fila['sha256'][:12]}"


def _identificador_compilado(lista: str, version: str, compilada: str | None) -> bool:
    """¿El identificador pedido corresponde a la lista y versión de la candidata?

    La App compila cada versión con identificadores derivados de la lista y de su versión
    (`brida-listas-<lista>-<versión>` más el sufijo de bloque `-bloque<N>` que se da a
    `WKContentRuleListStore`; mismo esquema que `identificadorBase` en
    `Navegador/ListasBloqueoNavegador.swift`). El backend no ve WebKit, así que comprueba que
    el identificador pertenezca a la candidata verificada; cualquier otro se rechaza.
    """
    if not isinstance(compilada, str) or not compilada:
        return False
    segura = re.sub(r"[^A-Za-z0-9._-]", "-", version)
    prefijo = re.escape(f"brida-listas-{lista}-{segura}")
    return re.fullmatch(prefijo + r"(-bloque[0-9]+)?", compilada) is not None


@contextlib.contextmanager
def _bloqueo(base: str):
    """Un solo ciclo a la vez: dos actualizaciones se excluyen con `flock` sin esperas."""
    os.makedirs(base, exist_ok=True)
    with open(os.path.join(base, "ciclo.lock"), "a") as f:
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as e:
            raise Ocupado("ya hay otra actualización de listas en curso; espera a que termine") from e
        yield


def _actualizar_lista(base: str, fila: dict, binario: str, conversor: dict, descargar, momento: datetime) -> dict:
    """Descarga, verifica y convierte una lista y deja su versión como candidata.

    El staging solo se retira cuando todo ha valido; al validarse se convierte en candidata
    (`origen.txt.candidato` y `webkit.json.candidato`). Los ficheros activos (`origen.txt` y
    `webkit.json`) no se tocan: activarlos es la orden explícita `activar`, que solo la App emite
    después de compilar la candidata con WKContentRuleListStore.
    """
    carpeta = os.path.join(base, fila["id"])
    os.makedirs(carpeta, exist_ok=True)
    origen, webkit = os.path.join(carpeta, "origen.txt"), os.path.join(carpeta, "webkit.json")
    origen_staging, webkit_staging = origen + ".descarga", webkit + ".descarga"
    try:
        _traer(fila, origen_staging, descargar)
        _convertir(binario, origen_staging, webkit_staging, conversor, fila["id"])
        reglas = _validar_webkit(webkit_staging, fila["id"])
        os.replace(origen_staging, origen + ".candidato")
        os.replace(webkit_staging, webkit + ".candidato")
        return {"version": _version(fila), "reglas": reglas, "fecha": _iso(momento)}
    finally:
        for ruta in (origen_staging, webkit_staging):
            if os.path.exists(ruta):
                os.unlink(ruta)


def _vista(datos: dict, estado_disk: dict, base: str) -> dict:
    """La vista compartida por `estado` y `actualizar`: manifiesto + estado guardado, sin credenciales."""
    conversor_manifesto = datos["conversor"]
    conversor_estado = estado_disk.get("conversor") or {}
    conversor = {"id": conversor_manifesto["id"], "nombre": conversor_manifesto.get("nombre"),
                 "version": conversor_manifesto["version"], "licencia": conversor_manifesto["licencia"],
                 "estado": conversor_estado.get("estado", "sin-datos"),
                 "fecha": conversor_estado.get("fecha"), "error": conversor_estado.get("error")}
    listas = []
    for fila in datos["listas"]:
        entrada = (estado_disk.get("listas") or {}).get(fila["id"]) or {}
        ruta_reglas = "webkit.json.candidato" if entrada.get("candidata") else "webkit.json"
        listas.append({"id": fila["id"], "nombre": fila["nombre"], "tipo": fila["tipo"],
                       "commit": fila["commit"], "sha256": fila["sha256"], "bytes": fila["bytes"],
                       "licencia": fila["licencia"], "licencia_fuente": fila["licencia_fuente"],
                       "atribucion": fila["atribucion"],
                       "estado": entrada.get("estado", "sin-datos"), "version": entrada.get("version"),
                       "reglas": entrada.get("reglas"), "identificador": entrada.get("identificador"),
                       "candidata": entrada.get("candidata"),
                       "ruta_webkit": os.path.join(base, fila["id"], ruta_reglas),
                       "fecha": entrada.get("fecha"), "error": entrada.get("error")})
    return {"conversor": conversor, "listas": listas,
            "activas": sum(1 for l in listas if l["estado"] == "activa"),
            "ultima_comprobacion": estado_disk.get("ultima_comprobacion"),
            "proxima_comprobacion": estado_disk.get("proxima_comprobacion"),
            "ultimo_error": estado_disk.get("ultimo_error")}


@_tipado
def estado(*, raiz: str | None = None, catalogo: dict | None = None,
           ruta_catalogo: str | None = None) -> dict:
    """Estado de solo lectura de las listas y del conversor; nunca descarga ni exige volumen."""
    datos = _catalogo(catalogo, ruta_catalogo)
    base = _base(raiz)
    return _ok(**_vista(datos, _leer_estado(base), base))


@_tipado
def actualizar(*, raiz: str | None = None, catalogo: dict | None = None, ruta_catalogo: str | None = None,
               descargar=None, ahora: datetime | None = None, aleatorio=None) -> dict:
    """Descarga, verifica y convierte cada lista del manifiesto y deja su versión como candidata.

    Cada lista se procesa de forma independiente; un fallo deja su última versión intacta, se
    registra con su causa y la respuesta también lleva el estado de todas las listas. El ciclo
    termina guardando `estado.json` con la última comprobación
    y la próxima (24 h más una demora aleatoria de hasta `JITTER_MAX_S`), que es el dato que usa
    el disparo periódico. La operación es idempotente: repetirla sobre el mismo manifiesto
    verifica el mismo contenido y deja la misma candidata.
    Nada se activa aquí: solo la App compila con WebKit y, si compila, activa la candidata con la
    orden explícita `activar` (contrato App↔CLI), que exige el identificador de la lista
    compilada; ninguna orden activa sin él.
    """
    datos = _catalogo(catalogo, ruta_catalogo)
    base = _base(raiz)
    momento = _ahora(ahora)
    descargar = descargar or _descargar_defecto
    aleatorio = aleatorio or (lambda: random.random() * JITTER_MAX_S)
    conversor = datos["conversor"]
    with _bloqueo(base):
        estado_previo = _leer_estado(base)
        estados_listas = {k: dict(v) for k, v in (estado_previo.get("listas") or {}).items()}
        conversor_estado = dict(estado_previo.get("conversor") or {})
        fallo: ErrorListas | None = None
        binario = None
        # Espacio para el conversor (si hay que descargarlo) y dos copias de cada lista.
        pendientes = conversor["bytes"] + 2 * sum(f["bytes"] for f in datos["listas"])
        try:
            espacio.comprobar(base, pendientes)
        except (OSError, RuntimeError, ValueError) as e:
            raise ErrorListas("espacio", str(e)) from e
        try:
            binario, _nuevo = _asegurar_conversor(base, conversor, descargar)
            conversor_estado = {"id": conversor["id"], "version": conversor["version"],
                                "sha256": conversor["sha256"], "estado": "activo", "fecha": _iso(momento)}
        except ErrorListas as e:
            fallo = e
            conversor_estado = {**conversor_estado, "id": conversor["id"], "version": conversor["version"],
                                "estado": "fallido", "fecha": _iso(momento),
                                "error": {"codigo": e.codigo, "mensaje": str(e)}}
        if binario is not None:
            for fila in datos["listas"]:
                try:
                    candidata = _actualizar_lista(base, fila, binario, conversor, descargar, momento)
                    previa = estados_listas.get(fila["id"]) or {}
                    version_activa = previa.get("version")
                    # La versión queda candidata; la activa no se toca: activarla es la orden
                    # explícita `activar`, que la App emite solo tras compilar con WebKit.
                    estados_listas[fila["id"]] = {
                        "estado": "activa" if version_activa else "candidata",
                        "version": version_activa,
                        "reglas": previa.get("reglas"),
                        "candidata": {"version": candidata["version"], "reglas": candidata["reglas"],
                                      "fecha": candidata["fecha"]},
                        "fecha": candidata["fecha"],
                        "error": None,
                    }
                except ErrorListas as e:
                    # estado, version y candidata se conservan: la última versión válida sigue intacta.
                    entrada = dict(estados_listas.get(fila["id"]) or {})
                    entrada["fecha"] = _iso(momento)
                    entrada["error"] = {"codigo": e.codigo, "mensaje": str(e)}
                    estados_listas[fila["id"]] = entrada
                    if fallo is None:
                        fallo = e
        nuevo = {"version_contrato": VERSION_CONTRATO, "conversor": conversor_estado, "listas": estados_listas,
                 "ultima_comprobacion": _iso(momento),
                 "proxima_comprobacion": _iso(momento + timedelta(
                     seconds=INTERVALO_COMPROBACION_S + aleatorio())),
                 "ultimo_error": ({"codigo": fallo.codigo, "mensaje": str(fallo),
                                   "lista": fallo.extra.get("lista")} if fallo else None)}
        _guardar_estado(base, nuevo)
        vista = _vista(datos, nuevo, base)
        if fallo is not None:
            # La respuesta de fallo también lleva el estado: qué listas siguen activas y cuál falló.
            respuesta = _error(fallo.codigo, str(fallo), **fallo.extra)
            respuesta.update(vista)
            return respuesta
        return _ok(**vista)


@_tipado
def activar(*, lista: str, version: str, compilada: str | None = None, raiz: str | None = None,
            catalogo: dict | None = None, ruta_catalogo: str | None = None) -> dict:
    """Activa la candidata de una lista: la orden explícita del contrato App↔CLI que la App emite
    solo después de compilar la candidata con WKContentRuleListStore.

    Exige el identificador de la compilación (`--compilada`): sin él, o si no corresponde a la
    candidata, la orden se rechaza y no cambia nada. El backend no ve WebKit, así que el
    identificador se deriva de lista y versión; la compuerta protege de activaciones no explícitas,
    no demuestra la compilación, y ningún camino automático emite la orden hoy. Además solo acepta
    una candidata ya verificada: registrada en
    `estado.json` con esa versión, presente en disco y con el SHA-256 de su origen intacto. Ante
    cualquier duda devuelve error y la versión activa no se toca; el fallo también lleva el estado
    de todas las listas. Al activar, el identificador queda guardado junto a la versión activa.
    """
    datos = _catalogo(catalogo, ruta_catalogo)
    if not RE_ID.match(lista):
        raise ErrorListas("entrada", f"identificador de lista no válido: «{lista}»")
    base = _base(raiz)
    with _bloqueo(base):
        estado_previo = _leer_estado(base)
        estados_listas = {k: dict(v) for k, v in (estado_previo.get("listas") or {}).items()}
        entrada = estados_listas.get(lista) or {}
        candidata = entrada.get("candidata")
        carpeta = os.path.join(base, lista)
        origen_candidato = os.path.join(carpeta, "origen.txt.candidato")
        webkit_candidato = os.path.join(carpeta, "webkit.json.candidato")
        try:
            if not isinstance(candidata, dict) or candidata.get("version") != version:
                raise ErrorListas("candidata",
                                  f"no hay candidata verificada «{version}» para «{lista}»",
                                  lista=lista, version=version)
            if not os.path.exists(origen_candidato) or not os.path.exists(webkit_candidato):
                raise ErrorListas("candidata", "la candidata en disco falta",
                                  lista=lista, version=version)
            # La candidata sigue siendo la verificada: el SHA-256 de su origen coincide con el de
            # la versión registrada (commit@sha). Si el disco cambió, no se activa nada.
            if hf.sha256_archivo(origen_candidato)[:12] != version.rsplit("@", 1)[-1]:
                raise ErrorListas("hash-distinto",
                                  "la candidata en disco no conserva el SHA-256 verificado",
                                  lista=lista, version=version)
            # La App solo activa lo que WebKit compiló: sin el identificador de la lista
            # compilada en esa versión, o si no corresponde a la candidata, no se activa nada.
            if not _identificador_compilado(lista, version, compilada):
                raise ErrorListas("compilada", "La App debe compilar la lista antes de activarla",
                                  lista=lista, version=version)
        except ErrorListas as e:
            respuesta = _error(e.codigo, str(e), **e.extra)
            respuesta.update(_vista(datos, estado_previo, base))
            return respuesta
        activo_origen = os.path.join(carpeta, "origen.txt")
        activo_webkit = os.path.join(carpeta, "webkit.json")
        respaldo = os.path.join(carpeta, "origen.txt.anterior")
        if os.path.exists(activo_origen):
            shutil.copy2(activo_origen, respaldo)
        movida = False
        try:
            os.replace(origen_candidato, activo_origen)
            movida = True
            os.replace(webkit_candidato, activo_webkit)
        except OSError:
            # Si el segundo replace falla el par queda a medias: la candidata se devuelve al disco
            # (si fue movida) y el activo vuelve del respaldo, que se retira. Si la devolución
            # también falla (doble fallo), la candidata se pierde y se pide volver a actualizar.
            perdida = False
            if movida and os.path.exists(activo_origen) and not os.path.exists(origen_candidato):
                with contextlib.suppress(OSError):
                    os.replace(activo_origen, origen_candidato)
                perdida = not os.path.exists(origen_candidato)
            if os.path.exists(respaldo):
                shutil.copy2(respaldo, activo_origen)
                with contextlib.suppress(OSError):
                    os.unlink(respaldo)
            if perdida:
                respuesta = _error("candidata-perdida",
                                   "la candidata se perdió durante la activación; vuelve a ejecutar actualizar",
                                   lista=lista, version=version)
                respuesta.update(_vista(datos, estado_previo, base))
                return respuesta
            raise
        with contextlib.suppress(OSError):
            # El respaldo solo protege una activación fallida; al activar ya no hace falta.
            if os.path.exists(respaldo):
                os.unlink(respaldo)
        # El identificador compilado queda guardado junto a la versión activa.
        entrada.update({"estado": "activa", "version": version, "reglas": candidata.get("reglas"),
                        "identificador": compilada,
                        "candidata": None, "error": None, "fecha": _iso(_ahora(None))})
        estados_listas[lista] = entrada
        nuevo = {**estado_previo, "listas": estados_listas}
        _guardar_estado(base, nuevo)
        return _ok(**_vista(datos, nuevo, base))


def _guardar_estado(base: str, estado_: dict) -> None:
    util.guardar_json(os.path.join(base, ESTADO), estado_)
