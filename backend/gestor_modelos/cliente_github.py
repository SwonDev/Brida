"""Cliente único de la API de GitHub: todas las llamadas a `api.github.com` de Brida pasan por aquí.

- GET con caché en disco por URL (cuerpo + ETag + fecha) bajo el estado de Brida; peticiones condicionales
  (los 304 no gastan cupo) y estado compartido de límite (`X-RateLimit-Remaining`/`Reset`): agotado, ninguna
  llamada sale hasta el reinicio y se responde desde caché con su antigüedad.
- Token opcional: la ruta autenticada es la sesión de `gh` (5000 consultas/hora en vez de 60); Brida no lee el
  token de `~/.config` ni de `gh` a mano. Sin gh, todo funciona igual en anónimo.
- Vías sin API cuando bastan: etiquetas y commits con `git ls-remote` y la última release por la redirección
  de `https://github.com/<repo>/releases/latest`. La API solo para lo que no se puede obtener así (assets y
  digests de una release).

El estado de límite es de GitHub: un límite agotado no bloquea PyPI ni otro anfitrión.
"""

from __future__ import annotations

import datetime as _dt
import email.utils
import http.client
import json
import os
import re
import subprocess
import time
import urllib.error
import urllib.request

from . import rutas, util

API_GITHUB = "https://api.github.com/"
AGENTE = "cliente-http"
PLAZO = 30
MAX_CUERPO = 4 * 1024 * 1024
VIGENCIA_BUSQUEDA_S = 35 * 86400
UA_API = "Mozilla/5.0 (compatible; RuntimeMetadata/1.0)"  # genérico: ni el proyecto ni datos del usuario

# Ruta de la API (repos/<org>/<repo>/…, con una consulta sencilla): nunca empieza por «-» (no es una opción de gh).
RE_RUTA_API = re.compile(r"[A-Za-z0-9._~][A-Za-z0-9._~/\-]*(\?[A-Za-z0-9._~=&\-]*)?\Z")
ETIQUETA_SEGURA = re.compile(r"[A-Za-z0-9._-]{1,128}\Z")
_CORTADA = "la respuesta llegó cortada: la conexión se interrumpió antes de tiempo"
_NO_JSON = "la respuesta no es JSON: ¿la red pide iniciar sesión o llegó cortada?"


class ErrorRespuesta(RuntimeError):
    """La respuesta de GitHub no llegó entera o no era JSON: portal de red o corte a mitad."""


class LimiteAgotado(RuntimeError):
    """El cupo anónimo está agotado hasta la hora real de reinicio (la dice el mensaje, en el idioma de la app)."""

    def __init__(self, reinicia: float):
        self.reinicia = float(reinicia)
        hora = time.strftime("%H:%M", time.localtime(self.reinicia))
        super().__init__(f"GitHub limita las consultas hasta las {hora}; se reintentará entonces")


def es_pasajero(error: BaseException) -> bool:
    """¿Es la conexión o el límite de consultas, y no lo que se pide? Entonces no dice nada de la versión: se repite."""
    if isinstance(error, urllib.error.HTTPError):   # también es un `URLError`
        return error.code in (403, 429) or error.code >= 500
    return isinstance(error, (LimiteAgotado, ErrorRespuesta, urllib.error.URLError, TimeoutError, ConnectionError,
                              http.client.HTTPException))


# ── estado en disco ──────────────────────────────────────────────────────────────────────────────


def _raiz(nombre: str) -> str:
    return rutas.estado(f"github-api-{nombre}.json")


def _leer(nombre: str) -> dict:
    try:
        with open(_raiz(nombre), encoding="utf-8") as f:
            datos = json.load(f)
        return datos if isinstance(datos, dict) else {}
    except (OSError, ValueError):
        return {}


def _escribir(nombre: str, datos: dict) -> None:
    ruta = _raiz(nombre)
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    tmp = f"{ruta}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(datos, f, ensure_ascii=False)
    os.replace(tmp, ruta)


def _anotar_limite(restante: int, reinicia: float, espera: float, ahora: float) -> None:
    _escribir("limite", {"restante": int(restante), "reinicia": float(reinicia),
                         "espera": max(0.0, float(espera)), "anotado": float(ahora)})


def _espera_servidor(cabeceras, reinicia: float, ahora: float) -> float:
    """Segundos hasta el reinicio según la cabecera Date del servidor, sin fiarse del reloj del Mac."""
    fecha = cabeceras.get("Date") if cabeceras else None
    if fecha:
        try:
            servidor = email.utils.parsedate_to_datetime(str(fecha))
            if servidor.tzinfo is None:
                servidor = servidor.replace(tzinfo=_dt.timezone.utc)
            return max(0.0, float(reinicia) - servidor.timestamp())
        except (TypeError, ValueError, OverflowError, IndexError):
            pass
    return max(0.0, float(reinicia) - ahora)


def _agotado(ahora: float) -> dict | None:
    """El estado de límite agotado, o None si no lo está (o ya se reinició).

    La espera la dijo el servidor y se cuenta desde que se anotó, las dos marcas con la hora de este Mac: un reloj
    atrasado o adelantado no la alarga ni la acorta, y el reposo y un reinicio cuentan como tiempo pasado."""
    estado = _leer("limite")
    if int(estado.get("restante", 1)) != 0:
        return None
    try:
        espera, anotado = float(estado["espera"]), float(estado["anotado"])
    except (KeyError, TypeError, ValueError):
        return estado if ahora < float(estado.get("reinicia", 0.0)) else None
    return estado if util.reciente(anotado, espera, ahora) else None


# ── GET con caché y límite compartido ────────────────────────────────────────────────────────────


def _directa(url: str, abrir=None, plazo: int = PLAZO, etag: str | None = None):
    """GET sin caché. Devuelve `(datos, cabeceras)`; un 304 devuelve `(None, cabeceras)`."""
    cabeceras = {"Accept": "application/vnd.github+json", "User-Agent": UA_API}
    if etag:
        cabeceras["If-None-Match"] = etag
    peticion = urllib.request.Request(url, headers=cabeceras)
    try:
        with (abrir or urllib.request.urlopen)(peticion, timeout=plazo) as r:
            try:
                datos = r.read(MAX_CUERPO)
            except http.client.IncompleteRead:
                raise ErrorRespuesta(_CORTADA) from None
            except TimeoutError:
                raise ErrorRespuesta("la consulta agotó el tiempo de espera") from None
            except (ConnectionError, OSError):
                raise ErrorRespuesta(_CORTADA) from None
            if getattr(r, "length", 0):
                raise ErrorRespuesta(_CORTADA)
            try:
                return json.loads(datos), r.headers
            except ValueError:
                raise ErrorRespuesta(_NO_JSON) from None
    except urllib.error.HTTPError as e:
        if e.code == 304:
            return None, e.headers
        raise


def _obtener_gh(url: str, gh: str):
    """La petición con la sesión de `gh` ya comprobada. Devuelve None si gh falla por cualquier causa: entonces
    va la anónima. Un 404/410/422 es una respuesta de GitHub (no existe), no un fallo de gh, y se lanza como
    tal."""
    ruta = url[len(API_GITHUB):]
    try:
        r = subprocess.run(
            [gh, "api", ruta], capture_output=True, text=True, timeout=30,
            stdin=subprocess.DEVNULL,
            env={**os.environ, "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1"},
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if r.returncode == 0:
        try:
            return json.loads(r.stdout)
        except ValueError:
            return None
    codigo = re.search(r"\(HTTP (\d{3})\)", r.stderr or "")
    if codigo and int(codigo.group(1)) in (404, 410, 422):
        raise urllib.error.HTTPError(url, int(codigo.group(1)), "GitHub (gh)", {}, None)
    return None


def obtener_gh(url: str):
    """La sesión autenticada de `gh` para la API de GitHub (5000 consultas/hora en vez de 60), o None si `gh`
    no se puede usar: sin sesión, ruta que no es una ruta de la API o cualquier fallo de gh. En ese caso la
    llamada va anónima. gh usa su propio token (llavero o su configuración): aquí no se lee, no se copia y no
    se registra."""
    gh = _gh()
    if gh and RE_RUTA_API.fullmatch(url[len(API_GITHUB):]):
        return _obtener_gh(url, gh)
    return None


def _busqueda_vieja(url: str, entrada: object, ahora: float) -> bool:
    """Una búsqueda lleva una fecha en su dirección: pasado un tiempo nadie la repite, y ocupa mucho."""
    return url.startswith(f"{API_GITHUB}search/") and not util.reciente(
        entrada.get("fecha") if isinstance(entrada, dict) else None, VIGENCIA_BUSQUEDA_S, ahora)


def obtener_con_antiguedad(url: str, *, abrir=None, plazo: int = PLAZO, ahora: float | None = None):
    """`(datos, antigüedad)`. La antigüedad son los segundos de la entrada servida de la caché, o None si los
    datos se trajeron de la red. Con el límite agotado no sale ninguna petición: se responde de la caché con su
    antigüedad, y sin caché se lanza `LimiteAgotado` con la hora real de reinicio. El estado de límite es de
    GitHub: otros anfitriones van directos."""
    ahora = time.time() if ahora is None else float(ahora)
    if not url.startswith(API_GITHUB):
        return _directa(url, abrir, plazo)[0], None
    datos = obtener_gh(url)
    if datos is not None:
        return datos, None
    limite = _agotado(ahora)
    if limite is not None:
        entrada = _leer("cache").get(url)
        if entrada:
            return entrada["cuerpo"], max(0.0, ahora - float(entrada.get("fecha", ahora)))
        raise LimiteAgotado(limite["reinicia"])
    guardada = _leer("cache").get(url) or {}
    datos, cabeceras = _directa(url, abrir, plazo, etag=guardada.get("etag"))
    if datos is None:  # 304: no gastó cupo; se sirve la caché con su antigüedad
        return guardada["cuerpo"], max(0.0, ahora - float(guardada.get("fecha", ahora)))
    reinicia = float(cabeceras.get("X-RateLimit-Reset", 0) or 0)
    _anotar_limite(int(cabeceras.get("X-RateLimit-Remaining", 1)), reinicia,
                   _espera_servidor(cabeceras, reinicia, ahora), ahora)
    _escribir("cache", {**{u: e for u, e in _leer("cache").items() if not _busqueda_vieja(u, e, ahora)},
                        url: {"etag": cabeceras.get("ETag"), "fecha": ahora, "cuerpo": datos}})
    return datos, None


def obtener(url: str, *, abrir=None, plazo: int = PLAZO, ahora: float | None = None):
    """GET con caché en disco y peticiones condicionales; `obtener_con_antiguedad` sin la antigüedad."""
    return obtener_con_antiguedad(url, abrir=abrir, plazo=plazo, ahora=ahora)[0]


def _gh() -> str | None:
    from . import base
    return base.ejecutable("gh")


# ── vías sin API ─────────────────────────────────────────────────────────────────────────────────


def _url(repo: str) -> str:
    return repo if "://" in repo else f"https://github.com/{repo}"


def ls_remote(direccion: str, patron: str | None = None, timeout: int = 30) -> dict[str, str]:
    """Etiquetas y commits del remoto con `git ls-remote` (sin API): {ref: sha}. Sin credenciales ni red de gh."""
    from . import rutas
    if not rutas.herramientas_desarrollo():
        raise RuntimeError("este Mac no tiene git")
    orden = ["git", "ls-remote", _url(direccion)]
    if patron:
        orden.append(patron)
    r = subprocess.run(
        orden, capture_output=True, text=True, timeout=timeout,
        env={"GIT_TERMINAL_PROMPT": "0", "PATH": os.environ.get("PATH", "/usr/bin:/bin")},
    )
    if r.returncode != 0:
        raise RuntimeError(f"ls-remote falló ({(r.stderr or '').strip()[:120]})")
    refs = {}
    for linea in r.stdout.splitlines():
        sha, _, ref = linea.partition("\t")
        if ref:
            refs[ref] = sha
    return refs


def sha_de_etiqueta(repo: str, etiqueta: str) -> str:
    """El commit completo de una etiqueta con `git ls-remote` (sin API). Las anotadas publican dos refs
    (`tag` y `tag^{}`): manda la pelada."""
    if not ETIQUETA_SEGURA.fullmatch(str(etiqueta or "")):
        raise ValueError(f"etiqueta no válida para una ruta: {etiqueta!r}")
    refs = ls_remote(_url(repo), f"refs/tags/{etiqueta}")
    return refs.get(f"refs/tags/{etiqueta}^{{}}") or refs.get(f"refs/tags/{etiqueta}") or ""


def ultima_etiqueta_release(repo: str, *, abrir=None, plazo: int = PLAZO) -> str | None:
    """La etiqueta de la última release por la redirección de `releases/latest` (sin API). None si el destino no es una
    etiqueta segura; un error HTTP se lanza, también el 404: es un fallo de la consulta, no «no hay motor»."""
    if not re.fullmatch(r"[A-Za-z0-9._-]+/[A-Za-z0-9._-]+", str(repo or "")):
        raise ValueError("la redirección de la release solo vale para repos de GitHub")
    peticion = urllib.request.Request(f"https://github.com/{repo}/releases/latest",
                                     headers={"User-Agent": UA_API})
    with (abrir or urllib.request.urlopen)(peticion, timeout=plazo) as r:
        final = r.geturl()
    parte = final.rsplit("/tag/", 1)[-1]
    return parte if ETIQUETA_SEGURA.fullmatch(parte or "") else None