"""Cliente de Hugging Face Hub del gestor: información, clasificación, selección de archivos, descarga y verificación.

Solo biblioteca estándar. La clave (token) viaja SIEMPRE en la cabecera `Authorization: Bearer`, nunca en la URL,
en argv, en registros ni en excepciones; el manejador de redirecciones elimina la cabecera cuando la redirección
cambia de host o de esquema (HF `resolve` → CDN de Xet, Civitai → almacenamiento prefirmado).

Este módulo también aloja el pequeño cliente HTTP común (`abrir`, `RedireccionSegura`, errores) que reutiliza
`civitai.py`, para no duplicar ni la política de reintentos ni la de redirecciones.

Fuente de las API: las rutas públicas del Hub (comprobadas contra el Hub real) y la firma de `huggingface_hub
2.4.0` (`snapshot_download`).
"""
from __future__ import annotations

import email.utils
import fnmatch
import hashlib
import http.client
import importlib.util
import json
import os
import re
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

from . import hf_tareas, idioma, rutas
from gestor_modelos.almacenamiento_config import nombre_visible

HOST = "https://huggingface.co"
_HOST_PREDETERMINADO = HOST  # las pruebas parchean HOST con un servidor local: esa inyección manda
USER_AGENT = "gestor-modelos/2"
TOPE_RETRY_AFTER = 60.0     # segundos máximos que espero por un 429 (un Retry-After mayor se recorta)
REINTENTOS = 2              # reintentos por categoría (429 / 5xx / red)
INTERVALO_PROGRESO = 2.0    # cada cuánto se avisa del progreso de una descarga
SIN_AVANCE_S = 30.0         # sin recibir un byte en este tiempo: se corta el hijo y se reconecta
TOPE_ESPERA_HIJO = 600.0    # lo más que se respeta una espera anunciada por el descargador; más allá, se reconecta
REINTENTOS_ENLACE = 3       # reconexiones seguidas permitidas si la descarga se queda atascada
_dormir = time.sleep        # separado para que las pruebas no esperen de verdad
_CORTADA = "la respuesta llegó cortada: la conexión se interrumpió antes de tiempo"

RE_REPO = re.compile(r"^[A-Za-z0-9][\w.-]{0,95}/[\w.-]{1,95}$", re.ASCII)
RE_REVISION = re.compile(r"^[A-Za-z0-9][\w./-]{0,127}$", re.ASCII)
RE_SHA = re.compile(r"^[0-9a-f]{40}$")
RE_TOKEN = re.compile(r"^[A-Za-z0-9._~+/=-]{8,512}$", re.ASCII)


# --------------------------------------------------------------------------------------------------
# Errores
# --------------------------------------------------------------------------------------------------
class ErrorRemoto(RuntimeError):
    """Fallo al hablar con un servicio remoto. El mensaje está en español y nunca lleva claves ni URL con firma."""

    def __init__(self, mensaje: str, codigo: int | None = None):
        super().__init__(mensaje)
        self.codigo = codigo


class ErrorHf(ErrorRemoto):
    pass


class NoEncontrado(ErrorRemoto):
    """404: no existe lo pedido (repositorio, revisión, archivo, versión…)."""


class AccesoDenegado(ErrorRemoto):
    """401/403: falta la clave, no sirve o el recurso exige aceptar condiciones."""


class ErrorRed(ErrorRemoto):
    """No hubo respuesta del servicio (sin red, DNS, tiempo agotado): la clave no se ha evaluado."""


class RespuestaCortada(ErrorRed):
    """La conexión se cerró antes de recibir el cuerpo completo: se puede reintentar."""


class RespuestaExcesiva(ErrorRemoto):
    """Lo que publica alguien pesa más de lo que se lee de una vez: falla ese contenido, no el servicio."""


class ErrorIntegridad(RuntimeError):
    """El archivo descargado no coincide con el SHA-256 publicado."""


class Cancelado(RuntimeError):
    """La descarga se detuvo a petición del llamante; lo parcial queda para reanudar."""


# --------------------------------------------------------------------------------------------------
# Cliente HTTP común (también lo usa civitai.py)
# --------------------------------------------------------------------------------------------------
def _clave_host(url: str) -> tuple[str, str, int | None]:
    """(esquema, host, puerto) normalizados: dos URL son «el mismo host» solo si coinciden los tres."""
    u = urllib.parse.urlsplit(url)
    esquema = (u.scheme or "").lower()
    try:
        puerto = u.port
    except ValueError:
        puerto = -1
    if puerto is None:
        puerto = {"http": 80, "https": 443}.get(esquema)
    return esquema, (u.hostname or "").lower(), puerto


_CABECERAS_SENSIBLES = ("authorization", "proxy-authorization", "cookie")

# Allowlist única de hosts de pesos: el Hub y sus CDN de LFS. La usan las descargas de lista cerrada
# (`descargas._preparar_pesos_motor` → `hf.descargar`) para validar el host de la URL inicial y el de cada salto de
# redirección; el resto de descargas del Hub no cambia su política (todos los hosts públicos).
HOSTS_PESOS = ("huggingface.co", "www.huggingface.co", "*.hf.co")


# El Hub sirve los pesos por redirección a sus CDN: `us.aws.cdn.hf.co`, `cdn-lfs-us-1.hf.co`, `cas-bridge.xethub.hf.co`
# y, para los no LFS, a `/api/resolve-cache/…` del propio `huggingface.co`. Todos son `hf.co` o subdominios suyos; un
# host ajeno (`cdn-lfs.hf.co.evil.com`) no acaba en `.hf.co` y se rechaza. Esta constante es la única lista de hosts.
def host_peso_permitido(host: str, extra=()) -> bool:
    """True solo para el Hub y sus CDN de pesos (`HOSTS_PESOS`); cualquier otro host (o un sufijo que lo imite) se
    rechaza. `extra` añade hosts que el llamante autoriza expresamente (el doble de servidor de las pruebas)."""
    host = str(host or "").lower().rstrip(".")
    if host in {str(h).lower().rstrip(".") for h in (extra or ())}:
        return True
    for patron in HOSTS_PESOS:
        if patron.startswith("*."):
            if host == patron[2:] or host.endswith(patron[1:]):
                return True
        elif host == patron:
            return True
    return False


def _host_de(url: str) -> str:
    return (urllib.parse.urlsplit(url).hostname or "").lower()


def _hosts_pesos_extra() -> tuple[str, ...]:
    """Host del endpoint activo como host de pesos: el Hub oficial ya está en `HOSTS_PESOS`, un **espejo confirmado**
    del usuario (validado por `endpoint()`) también se admite, y en las pruebas el doble local ocupa su lugar."""
    return tuple(h for h in {_host_de(endpoint())} if h)


class RedireccionPesos(urllib.request.HTTPRedirectHandler):
    """Como `RedireccionSegura` pero además exige que cada salto vaya a un host de pesos de la allowlist única
    (`host_peso_permitido`): un redirect a un host ajeno aborta la descarga. Quita las cabeceras sensibles al cambiar
    de host, igual que la política general."""

    def __init__(self, extra=()):
        self.extra = tuple(extra or ())

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if (urllib.parse.urlsplit(newurl).scheme.lower() not in ("http", "https")
                or not host_peso_permitido(_host_de(newurl), self.extra)):
            raise urllib.error.HTTPError(req.full_url, code, "redirección a un host de pesos no permitido", headers, fp)
        nueva = super().redirect_request(req, fp, code, msg, headers, newurl)
        if nueva is not None and _clave_host(newurl) != _clave_host(req.full_url):
            for diccionario in (nueva.headers, nueva.unredirected_hdrs):
                for nombre in [n for n in diccionario if n.lower() in _CABECERAS_SENSIBLES]:
                    del diccionario[nombre]
        return nueva


class RedireccionSegura(urllib.request.HTTPRedirectHandler):
    """Sigue redirecciones solo a http(s) y a hosts públicos, y elimina `Authorization` (y cookies)
    si cambia el host, el puerto o el esquema: el destino (CDN, R2…) ya viene prefirmado y nunca
    debe recibir la clave. Un espejo público no puede usar un 302 para alcanzar la red interna.

    Con `validar` (allowlist cerrada) cada salto se valida contra esa política antes de abrirlo: la
    fixture del humo solo sigue redirecciones a hosts de su allowlist y rechaza el resto sin conectar.

    Los `hosts_autorizados` de `abrir` (Civitai incluido) no eximen de la comprobación: solo deciden a
    quién se envía la clave. Ningún host la salta: las pruebas que redirigen a un doble local lo
    declaran parcheando `_redirecciones_exentas`."""

    def __init__(self, validar=None):
        self.validar = validar

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if self.validar is not None:
            # Política cerrada del llamante (allowlist de la fixture): si rechaza, su excepción se propaga
            # tal cual, sin abrir el destino y sin convertirla en un error de red.
            self.validar(newurl)
        elif (urllib.parse.urlsplit(newurl).scheme.lower() not in ("http", "https")
                or not rutas.destino_publico(newurl, _redirecciones_exentas())):
            raise urllib.error.HTTPError(req.full_url, code, "redirección a un destino no permitido", headers, fp)
        nueva = super().redirect_request(req, fp, code, msg, headers, newurl)
        if nueva is not None and _clave_host(newurl) != _clave_host(req.full_url):
            for diccionario in (nueva.headers, nueva.unredirected_hdrs):
                for nombre in [n for n in diccionario if n.lower() in _CABECERAS_SENSIBLES]:
                    del diccionario[nombre]
        return nueva



def endpoint() -> str:
    """Hub oficial o espejo confirmado; nunca un host privado ni un espejo que reciba la clave sin permiso."""
    if HOST != _HOST_PREDETERMINADO:
        return HOST.rstrip("/")   # punto de inyección de las pruebas con servidor local
    valor = rutas.ajuste("hf_endpoint") or os.environ.get("HF_ENDPOINT") or HOST
    try:
        return rutas.validar_espejo(valor)
    except rutas.EspejoSinResolver as e:
        # Misma clase que antes (los llamantes capturan `ErrorHf`), pero el texto dice qué pasa.
        raise ErrorHf(f"no se pudo usar el espejo de Hugging Face: {e}") from None
    except ValueError as e:
        raise ErrorHf(f"el espejo de Hugging Face no es válido: {e}") from None


def url(ruta: str) -> str:
    """URL absoluta del Hub (oficial o espejo) para una ruta de API o de archivo."""
    return f"{endpoint()}/{ruta.lstrip('/')}"


def opciones_proxy() -> dict[str, str]:
    """Proxies de los ajustes (con la credencial del Llavero) o, si faltan, los del entorno."""
    from . import credenciales
    sal = {}
    guardadas = {e: credenciales.leer_proxy(e) or "" for e in ("http", "https")}
    for esquema, clave in (("http", "proxy_http"), ("https", "proxy_https")):
        valor = (rutas.ajuste(clave) or os.environ.get(f"{esquema}_proxy")
                 or os.environ.get(f"{esquema.upper()}_PROXY"))
        if not valor:
            continue
        guardada = guardadas[esquema]
        if guardada:
            u, g = urllib.parse.urlsplit(valor), urllib.parse.urlsplit(guardada)
            if (u.scheme, u.hostname, u.port) == (g.scheme, g.hostname, g.port):
                valor = guardada
        sal[esquema] = valor.rstrip("/")
    return sal


def ocultar_credenciales(texto: str) -> str:
    """Sustituye el `usuario:clave@` de cualquier URL por `***@` antes de mostrarlo o registrarlo."""
    return re.sub(r"(https?://)[^/@\s]+@", r"\1***@", texto, flags=re.IGNORECASE)


def _comprobar_par(sock, host: str, exentos) -> None:
    """Cierra `sock` y lanza `OSError` si `host` es un nombre y la dirección a la que se ha conectado no
    es global.

    La comprobación de las redirecciones (`destino_publico`) resuelve el nombre una vez y la conexión
    lo vuelve a resolver: entre las dos, un DNS hostil puede cambiar la respuesta a 127.0.0.1 o 10.x
    (DNS rebinding). Aquí se mira la dirección real del par antes de enviar nada. Un literal IP no se
    vuelve a resolver (ya lo decidió quien lo admitió) y los `exentos` son los hosts que el llamante
    autoriza expresamente (dobles de las pruebas). El error es de red: lo reintenta `abrir`."""
    import ipaddress

    nombre = (host or "").lower().rstrip(".")
    try:
        ipaddress.ip_address(nombre)
        return
    except ValueError:
        pass
    if nombre in exentos:
        return
    try:
        par = ipaddress.ip_address(str(sock.getpeername()[0]).split("%", 1)[0])
        publica = par.is_global
    except (OSError, IndexError, ValueError):
        publica = False
    if not publica:
        sock.close()
        raise OSError(f"{nombre} resolvió a una dirección no pública al conectar")


def _conexion_publica(base, exentos):
    """Una clase de conexión de `http.client` que comprueba la dirección del par al conectar."""

    class _ConexionPublica(base):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, **kwargs)
            self._create_connection = self._conectar_publico

        def _conectar_publico(self, direccion, *args, **kwargs):
            sock = socket.create_connection(direccion, *args, **kwargs)
            _comprobar_par(sock, direccion[0], exentos)
            return sock

    return _ConexionPublica


def _va_por_proxy(req) -> bool:
    """¿`ProxyHandler` ha desviado esta petición? Con `_tunnel_host` (https por CONNECT) `has_proxy()`
    no lo dice, y una petición sin proxy para su esquema o incluida en `no_proxy` no cumple ninguna."""
    return bool(req._tunnel_host) or req.has_proxy()


class _HttpPublico(urllib.request.HTTPHandler):
    def __init__(self, exentos):
        super().__init__()
        self._clase = _conexion_publica(http.client.HTTPConnection, exentos)

    def http_open(self, req):
        return self.do_open(http.client.HTTPConnection if _va_por_proxy(req) else self._clase, req)


class _HttpsPublico(urllib.request.HTTPSHandler):
    def __init__(self, exentos):
        super().__init__()
        self._clase = _conexion_publica(http.client.HTTPSConnection, exentos)

    def https_open(self, req):
        return self.do_open(http.client.HTTPSConnection if _va_por_proxy(req) else self._clase, req,
                            context=self._context)


def manejadores_conexion() -> list[urllib.request.BaseHandler]:
    """Los manejadores de urllib de toda salida del gestor: el proxy configurado, si lo hay, y la
    comprobación de la dirección del par, que está siempre.

    La comprobación solo se omite en la petición que de verdad pasa por el proxy: ahí el par es el
    proxy, elegido por la persona y a menudo local. Con un proxy solo para https, o con el host en
    `no_proxy`, la conexión directa se comprueba igual."""
    exentos = _hosts_exentos()
    manejadores = [_HttpPublico(exentos), _HttpsPublico(exentos)]
    proxy = opciones_proxy()
    if proxy:
        manejadores.append(urllib.request.ProxyHandler(proxy))
    return manejadores


def _redirecciones_exentas() -> frozenset:
    """Hosts a los que una redirección puede ir sin la comprobación de host público: ninguno (ni
    siquiera el doble de `HOST`, igual que el cliente de Rust). Punto de inyección de las pruebas."""
    return frozenset()


def _hosts_exentos() -> frozenset:
    """Los nombres cuyo par no se comprueba: solo el doble de las pruebas (`HOST` parcheado). Los
    `hosts_autorizados` no cuentan: deciden quién recibe la clave, no a qué red se puede llegar."""
    return frozenset({_host_de(HOST)} if HOST != _HOST_PREDETERMINADO else ())


def _opener(hosts_pesos: bool = False, validar_redireccion=None) -> urllib.request.OpenerDirector:
    redireccion = RedireccionPesos(_hosts_pesos_extra()) if hosts_pesos else RedireccionSegura(validar_redireccion)
    return urllib.request.build_opener(redireccion, *manejadores_conexion())


def url_corta(url: str) -> str:
    """URL sin credenciales, consulta ni fragmento: es lo único que se muestra en mensajes."""
    u = urllib.parse.urlsplit(url)
    return ocultar_credenciales(urllib.parse.urlunsplit((u.scheme, u.netloc, u.path, "", "")))


def validar_token(token: str | None) -> str | None:
    """Devuelve el token o None; lanza ValueError (sin repetir el valor) si tiene un formato imposible."""
    if token is None or token == "":
        return None
    if not isinstance(token, str) or not RE_TOKEN.match(token):
        raise ValueError("la clave tiene un formato no válido (caracteres o longitud imposibles)")
    return token


def limpiar_secreto(texto: str, *secretos: str | None) -> str:
    """Sustituye los secretos por «***» y oculta el userinfo de las URL (proxy incluido)."""
    secretos = list(secretos)
    for valor in opciones_proxy().values():
        u = urllib.parse.urlsplit(valor)
        secretos.extend((u.password, u.username))
    for s in secretos:
        if s:
            texto = texto.replace(s, "***")
    return ocultar_credenciales(texto)


def _segundos_retry(cabeceras) -> float | None:
    valor = cabeceras.get("Retry-After") if cabeceras else None
    if valor:
        valor = valor.strip()
        try:
            return max(0.0, float(valor))
        except ValueError:
            try:
                fecha = email.utils.parsedate_to_datetime(valor)
                return max(0.0, fecha.timestamp() - time.time())
            except (TypeError, ValueError):
                pass
    limite = cabeceras.get("RateLimit") if cabeceras else None    # Hugging Face: «"api";r=0;t=120»
    if limite:
        m = re.search(r"\bt=(\d+)", limite)
        if m:
            return float(m.group(1))
    return None


def _mensaje_http(codigo: int, servicio: str, cuerpo: bytes, token: str | None = None) -> ErrorRemoto:
    detalle = ""
    try:
        datos = json.loads(cuerpo.decode("utf-8", "replace"))
        if isinstance(datos, dict):
            detalle = limpiar_secreto(str(datos.get("error") or datos.get("message") or ""), token)[:160]
    except ValueError:
        pass
    sufijo = f" ({detalle})" if detalle else ""
    if codigo == 401:
        return AccesoDenegado(f"{servicio} rechazó la credencial o exige una (401){sufijo}", 401)
    if codigo == 403:
        return AccesoDenegado(f"{servicio} deniega el acceso (403): puede ser un modelo restringido que exige "
                              f"aceptar sus condiciones con la cuenta vinculada{sufijo}", 403)
    if codigo == 404:
        return NoEncontrado(f"{servicio} no encuentra lo pedido (404){sufijo}", 404)
    if codigo == 429:
        return ErrorRemoto(f"{servicio} limita las peticiones (429) y sigue limitando tras reintentar", 429)
    if codigo >= 500:
        return ErrorRemoto(f"{servicio} falla por su parte ({codigo}) tras reintentar{sufijo}", codigo)
    return ErrorRemoto(f"{servicio} respondió {codigo}{sufijo}", codigo)


def abrir(url: str, *, token: str | None = None, cabeceras: dict | None = None, metodo: str = "GET",
          cuerpo: bytes | None = None, servicio: str = "Hugging Face", timeout: float = 30.0, errores_ok: tuple = (),
          hosts_autorizados=None, max_reintentos: int = REINTENTOS, validar_redireccion=None,
          solo_hosts_pesos: bool = False):
    """GET/HEAD con reintentos acotados y manejo seguro de la clave. Devuelve la respuesta abierta (hay que cerrarla).

    - 429: espera `Retry-After` (con tope `TOPE_RETRY_AFTER`) y reintenta como mucho `max_reintentos` veces.
    - 5xx y fallos de red: backoff corto (0,5 s, 1 s) y como mucho `max_reintentos` reintentos.
    - Otros 4xx: error claro sin reintentar. Los códigos de `errores_ok` se devuelven en vez de lanzarse.
    - `validar_redireccion`: si se pasa, cada salto se valida con esa política cerrada (allowlist de la
      fixture del humo) en vez de la regla genérica «host público»; un 302 fuera de ella se rechaza sin conectar.
    - `solo_hosts_pesos`: ata la petición y cada salto a la allowlist única de pesos. La clave solo va en la
    cabecera del primer salto; `RedireccionSegura` la quita si cambia el host."""
    if urllib.parse.urlsplit(url).scheme.lower() not in ("http", "https"):
        raise ValueError("solo se admiten URL http o https")
    if solo_hosts_pesos and not host_peso_permitido(_host_de(url), _hosts_pesos_extra()):
        raise ValueError(f"host de pesos no permitido: {_host_de(url) or 'sin host'}")
    token = validar_token(token)

    def nueva_peticion() -> urllib.request.Request:
        # Una por intento: `ProxyHandler` modifica la que recibe y, al repetirla, una https que ya
        # iba por túnel saldría en claro hacia el proxy.
        peticion = urllib.request.Request(url, data=cuerpo, method=metodo)
        peticion.add_header("User-Agent", USER_AGENT)
        peticion.add_header("Accept", "application/json, */*;q=0.5")
        for nombre, valor in (cabeceras or {}).items():
            peticion.add_header(nombre, valor)
        # La clave solo va al Hub oficial, al espejo confirmado, a Civitai o a los hosts
        # que autoriza el llamante; nunca a un CDN ni a un espejo no confirmado.
        if token and _destino_clave_permitido(url, hosts_autorizados):
            peticion.add_header("Authorization", f"Bearer {token}")
        return peticion

    opener = _opener(hosts_pesos=solo_hosts_pesos, validar_redireccion=validar_redireccion)
    reintentos = {"429": 0, "5xx": 0, "red": 0}
    while True:
        try:
            return opener.open(nueva_peticion(), timeout=timeout)
        except urllib.error.HTTPError as e:
            codigo = e.code
            if codigo in errores_ok:
                return e
            if codigo == 429 and reintentos["429"] < max_reintentos:
                espera = _segundos_retry(e.headers)
                reintentos["429"] += 1
                e.close()
                _dormir(min(TOPE_RETRY_AFTER, espera if espera is not None else 2.0 * reintentos["429"]))
                continue
            if 500 <= codigo < 600 and reintentos["5xx"] < max_reintentos:
                reintentos["5xx"] += 1
                e.close()
                _dormir(0.5 * reintentos["5xx"])
                continue
            try:
                cuerpo = e.read(2048)
            except (OSError, http.client.HTTPException):
                cuerpo = b""
            e.close()
            raise _mensaje_http(codigo, servicio, cuerpo, token) from None
        except (urllib.error.URLError, TimeoutError, ConnectionError, http.client.HTTPException, OSError) as e:
            if reintentos["red"] < max_reintentos:
                reintentos["red"] += 1
                _dormir(0.5 * reintentos["red"])
                continue
            motivo = limpiar_secreto(str(getattr(e, "reason", e)))
            raise ErrorRed(f"no se pudo conectar con {servicio} ({url_corta(url)}): {motivo}") from None


def leer_limitado(respuesta, max_bytes: int) -> bytes:
    """Lee la respuesta entera con tope; si la supera o llega cortada, lanza error en vez de truncar en silencio."""
    try:
        datos = respuesta.read(max_bytes + 1)
    except http.client.IncompleteRead:
        raise RespuestaCortada(_CORTADA) from None
    except TimeoutError:
        raise ErrorRed("la consulta agotó el tiempo de espera") from None
    except (ConnectionError, OSError):
        raise RespuestaCortada(_CORTADA) from None
    finally:
        respuesta.close()
    if len(datos) > max_bytes:
        raise RespuestaExcesiva(f"la respuesta supera el máximo permitido de {max_bytes} bytes")
    # Con Content-Length, si el servidor o la red cerraron antes de tiempo, `read` devuelve lo parcial sin avisar.
    if getattr(respuesta, "length", 0):
        raise RespuestaCortada(_CORTADA)
    return datos


def _leer_entera(abrir_con, max_bytes: int, max_reintentos: int = REINTENTOS) -> bytes:
    """El cuerpo entero de `abrir_con(reintentos)`, pidiéndolo otra vez si llega cortado. Tras el primer corte, abrir la
    conexión ya no tiene reintentos propios: los dos topes no se multiplican."""
    intentos = max(0, int(max_reintentos))
    cortes = 0
    while True:
        try:
            return leer_limitado(abrir_con(0 if cortes else max_reintentos), max_bytes)
        except RespuestaCortada:
            if cortes >= intentos:
                raise
            cortes += 1
            _dormir(0.5 * cortes)


def json_get(url: str, token: str | None = None, servicio: str = "Hugging Face", max_bytes: int = 64 * 1024 * 1024,
             hosts_autorizados=None, *, timeout: float = 30.0, max_reintentos: int = REINTENTOS):
    """GET de una API JSON (con los reintentos y la política de claves de `abrir`)."""
    datos = _leer_entera(
        lambda reintentos: abrir(url, token=token, servicio=servicio, hosts_autorizados=hosts_autorizados,
                                 timeout=timeout, max_reintentos=reintentos), max_bytes, max_reintentos)
    try:
        return json.loads(datos.decode("utf-8"))
    except ValueError as e:
        raise ErrorRemoto(f"{servicio} devolvió algo que no es JSON ({url_corta(url)})") from e


def _json(url: str, token: str | None, max_bytes: int = 64 * 1024 * 1024, *, timeout: float = 30.0,
          max_reintentos: int = REINTENTOS):
    return json_get(url, token, "Hugging Face", max_bytes, timeout=timeout, max_reintentos=max_reintentos)


# --------------------------------------------------------------------------------------------------
# Entrada del usuario
# --------------------------------------------------------------------------------------------------
_HOSTS_HF = {"huggingface.co", "www.huggingface.co", "hf.co"}
_HOSTS_CIVITAI = {"civitai.com", "www.civitai.com"}
_PAGINAS_HF = {"tree", "blob", "resolve", "raw", "commit"}


def _destino_clave_permitido(destino: str, hosts_autorizados=None) -> bool:
    """Solo el Hub oficial, el espejo confirmado, Civitai y los hosts autorizados reciben la clave."""
    host = (urllib.parse.urlsplit(destino).hostname or "").lower()
    # `HOST` parcheado es el doble de servidor de las pruebas: ocupa el lugar del Hub.
    if HOST != _HOST_PREDETERMINADO and host == (urllib.parse.urlsplit(HOST).hostname or "").lower():
        return True
    permitidos = set(_HOSTS_HF) | set(_HOSTS_CIVITAI)
    for hosts in hosts_autorizados or ():
        if isinstance(hosts, str):
            permitidos.add(hosts.lower())
    try:
        if rutas.ajuste("espejo_confiable"):
            permitidos.add((urllib.parse.urlsplit(endpoint()).hostname or "").lower())
    except (ValueError, ErrorHf):
        pass
    return host in permitidos


def _validar_repo(repo: str) -> str:
    if (not isinstance(repo, str) or not RE_REPO.match(repo) or ".." in repo or "--" in repo
            or repo.split("/")[1].startswith(".")):
        raise ValueError("el repositorio debe tener la forma «organización/nombre» con caracteres válidos")
    return repo


def _validar_revision(revision: str | None) -> str | None:
    if revision is None:
        return None
    if not isinstance(revision, str) or not RE_REVISION.match(revision) or ".." in revision:
        raise ValueError("la revisión (rama, etiqueta o commit) no es válida")
    return revision


def _validar_ruta(ruta: str | None) -> str | None:
    if ruta is None:
        return None
    if (not isinstance(ruta, str) or not ruta or ruta.startswith("/") or "\\" in ruta
            or any(ord(c) < 32 or ord(c) == 127 for c in ruta) or ".." in ruta.split("/") or "" in ruta.split("/")):
        raise ValueError("la ruta del archivo no es válida")
    return ruta


def _entero(texto: str | None, que: str) -> int | None:
    if texto is None:
        return None
    if not re.fullmatch(r"\d{1,12}", texto):
        raise ValueError(f"el identificador de {que} debe ser un número")
    return int(texto)


def parsear_entrada(texto: str) -> dict:
    """Entiende `org/repo`, URL de Hugging Face (`/tree/<rev>`, `/blob/<rev>/<archivo>`, `hf.co/…`) y de Civitai
    (`/models/<id>?modelVersionId=<v>`, `/api/download/models/<v>`, `civitai:<v>`).

    Devuelve `{"origen": "hf", "repo", "revision", "archivo"}` o `{"origen": "civitai", "modelo", "version"}`;
    `ValueError` (en español) si no lo entiende."""
    if not isinstance(texto, str):
        raise ValueError("la entrada debe ser texto")
    t = texto.strip()
    if not t or any(c.isspace() or ord(c) < 32 or ord(c) == 127 for c in t):
        raise ValueError("la entrada está vacía o contiene espacios o caracteres de control")
    m = re.fullmatch(r"civitai:(\d{1,12})", t, re.I)
    if m:
        return {"origen": "civitai", "modelo": None, "version": int(m.group(1))}
    if re.match(r"^[A-Za-z][A-Za-z0-9+.-]*://", t):
        url = t
    elif re.match(r"^(www\.)?(huggingface\.co|hf\.co|civitai\.com)(/|$)", t, re.I):
        url = "https://" + t
    else:
        return {"origen": "hf", "repo": _validar_repo(t), "revision": None, "archivo": None}
    u = urllib.parse.urlsplit(url)
    if u.scheme.lower() not in ("http", "https"):
        raise ValueError("solo se admiten enlaces http o https")
    host = (u.hostname or "").lower()
    segs = [urllib.parse.unquote(s) for s in u.path.split("/") if s != ""]
    if host in _HOSTS_HF:
        return _parsear_hf(segs)
    if host in _HOSTS_CIVITAI:
        return _parsear_civitai(segs, urllib.parse.parse_qs(u.query))
    raise ValueError("solo entiendo enlaces de huggingface.co, hf.co y civitai.com")


def _parsear_hf(segs: list[str]) -> dict:
    if len(segs) < 2:
        raise ValueError("falta el repositorio: usa «organización/nombre»")
    if segs[0] in ("datasets", "spaces", "api", "docs", "blog", "collections", "papers"):
        raise ValueError("solo se admiten repositorios de modelos")
    repo = _validar_repo(f"{segs[0]}/{segs[1]}")
    revision = archivo = None
    resto = segs[2:]
    if resto:
        if resto[0] not in _PAGINAS_HF:
            raise ValueError(f"no entiendo la página «{resto[0]}» del repositorio")
        if len(resto) < 2:
            raise ValueError(f"falta la revisión después de «{resto[0]}»")
        revision = _validar_revision(resto[1])
        if resto[0] in ("blob", "resolve", "raw") and len(resto) > 2:
            archivo = _validar_ruta("/".join(resto[2:]))
    return {"origen": "hf", "repo": repo, "revision": revision, "archivo": archivo}


def _parsear_civitai(segs: list[str], consulta: dict) -> dict:
    modelo = version = None
    if len(segs) >= 2 and segs[0] == "models":
        modelo = _entero(segs[1], "el modelo")
        version = _entero((consulta.get("modelVersionId") or [None])[0], "la versión")
    elif len(segs) == 4 and segs[:3] == ["api", "download", "models"]:
        version = _entero(segs[3], "la versión")
    elif len(segs) == 4 and segs[:3] == ["api", "v1", "model-versions"]:
        version = _entero(segs[3], "la versión")
    elif len(segs) == 4 and segs[:3] == ["api", "v1", "models"]:
        modelo = _entero(segs[3], "el modelo")
    else:
        raise ValueError("no entiendo ese enlace de Civitai (usa /models/<id> o /api/download/models/<versión>)")
    return {"origen": "civitai", "modelo": modelo, "version": version}


# --------------------------------------------------------------------------------------------------
# API del Hub
# --------------------------------------------------------------------------------------------------
def _licencia_con_fuente(datos: dict) -> tuple[str | None, str | None]:
    """La licencia publicada y de qué campo salió: `cardData.license`, `cardData.license_name` o `tags.license`."""
    tarjeta = datos.get("cardData") or {}
    lic = tarjeta.get("license")
    if isinstance(lic, list):
        lic = ", ".join(str(x) for x in lic)
    # Hugging Face deja «other» en las licencias propias y pone su nombre real en license_name.
    nombre = tarjeta.get("license_name")
    if (not lic or str(lic).strip().lower() == "other") and isinstance(nombre, str) and nombre.strip():
        return nombre.strip(), "cardData.license_name"
    if not lic:
        for t in datos.get("tags") or []:
            if t.startswith("license:"):
                return t.split(":", 1)[1], "tags.license"
        return None, None
    return str(lic), "cardData.license"


def _licencia(datos: dict) -> str | None:
    return _licencia_con_fuente(datos)[0]


def _plantilla_chat(datos: dict, gguf: dict | None) -> str | None:
    cfg = datos.get("config") or {}
    plantilla = cfg.get("chat_template_jinja")
    if not plantilla:
        plantilla = (cfg.get("tokenizer_config") or {}).get("chat_template")
    if isinstance(plantilla, list):                  # varias plantillas con nombre: la «default» o la primera
        elegida = next((p for p in plantilla if isinstance(p, dict) and p.get("name") == "default"), None)
        elegida = elegida or (plantilla[0] if plantilla and isinstance(plantilla[0], dict) else None)
        plantilla = elegida.get("template") if elegida else None
    if not plantilla and gguf:
        plantilla = gguf.get("chat_template")
    return plantilla if isinstance(plantilla, str) and plantilla else None


CARPETAS_COMFY = ("checkpoints", "diffusion_models", "unet", "text_encoders", "clip", "vae", "loras", "upscale_models",
                  "embeddings", "controlnet", "clip_vision", "audio_encoders", "model_patches", "latent_upscale_models",
                  "frame_interpolation", "background_removal", "geometry_estimation", "optical_flow", "detection", "style_models")


def claves_safetensors_remotas(repo: str, sha: str, ruta: str, token: str | None = None, abrir=None) -> list[str]:
    """Nombres de los tensores de un .safetensors del Hub leyendo SOLO su cabecera (dos peticiones con Range; nunca
    el archivo). Sirve para saber si un archivo suelto es una LoRA. Lista vacía si no se puede."""
    import json as _json
    import struct
    import urllib.request
    _validar_repo(repo)
    _validar_ruta(ruta)
    if not re.fullmatch(r"[0-9a-f]{40}", str(sha or "")) or not ruta.lower().endswith(".safetensors"):
        return []
    destino = f"{endpoint()}/{repo}/resolve/{sha}/{urllib.parse.quote(ruta)}"

    def rango(a, b):
        cab = {"Range": f"bytes={a}-{b}", "User-Agent": "gestor-modelos-local"}
        if token and _destino_clave_permitido(destino):
            cab["Authorization"] = f"Bearer {token}"
        with (abrir or _abrir_sin_reenviar_token)(urllib.request.Request(destino, headers=cab), timeout=30) as r:
            return r.read(b - a + 1)
    try:
        largo = struct.unpack("<Q", rango(0, 7))[0]
        if not 0 < largo <= 16 * 1024 * 1024:
            return []
        return [k for k in _json.loads(rango(8, 7 + largo)) if k != "__metadata__"]
    except Exception:   # noqa: BLE001
        return []


class _SinRedireccion(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):   # noqa: D401
        return None


def _abrir_sin_reenviar_token(req: urllib.request.Request, timeout: float = 30):
    """urllib reenvía `Authorization` al seguir una redirección, también a otro host. Aquí el token solo va a
    huggingface.co: la redirección (al CDN de HF, con URL firmada) se pide sin él, solo por https y una vez."""
    opener = urllib.request.build_opener(_SinRedireccion)
    try:
        return opener.open(req, timeout=timeout)
    except urllib.error.HTTPError as e:
        destino = e.headers.get("Location") if e.code in (301, 302, 303, 307, 308) else None
        if not destino:
            raise
        destino = urllib.parse.urljoin(req.full_url, destino)
        if urllib.parse.urlsplit(destino).scheme != "https":
            raise
        # Solo lo que hace falta: el rango y el agente. Ni el token (va a otro host) ni el `Host` que urllib añadió a
        # la primera petición (con él, el CDN de HF responde 404).
        cab = {k: v for k, v in req.header_items() if k.lower() in ("range", "user-agent")}
        if urllib.parse.urlsplit(destino).netloc == urllib.parse.urlsplit(req.full_url).netloc:
            cab = {k: v for k, v in req.header_items() if k.lower() != "host"}
        return opener.open(urllib.request.Request(destino, headers=cab), timeout=timeout)


def carpeta_comfyui(ruta: str, claves: list[str] | None = None) -> str:
    """Dónde va un archivo suelto en la estructura de ComfyUI: la carpeta con la que viene en el repo si es una de las
    de ComfyUI (Comfy-Org/MiniMax-H3: diffusion_models/, text_encoders/, vae/…); si no, `loras` cuando sus tensores lo
    son (lora_A/lora_down/…); si no, `checkpoints`."""
    primera = ruta.split("/", 1)[0]
    if "/" in ruta and primera in CARPETAS_COMFY:
        return "diffusion_models" if primera == "unet" else primera
    if any(re.search(r"(lora_(a|b|up|down)|\.lora\.|lora_unet|lora_te)", k, re.I) for k in claves or []):
        return "loras"
    return "checkpoints"


def info_modelo(repo: str, revision: str | None = None, token: str | None = None) -> dict:
    """`GET /api/models/{repo}[/revision/{rev}]?blobs=true`, reducido a lo que usa el gestor.

    Devuelve: repo, sha (commit de 40 hex), archivos [{ruta, tam, sha256, git_oid}], tags, pipeline_tag,
    library_name, gated (False | "auto" | "manual"), licencia, licencia_fuente (de qué campo salió), config (el que expone la API: architectures,
    model_type, tokenizer_config…; no trae `vision_config` ni `quantization`: ver `completar_config`),
    safetensors_total, gguf (sin chat_template), chat_template (extra: de la config o del GGUF), descargas, likes,
    modificado."""
    _validar_repo(repo)
    revision = _validar_revision(revision)
    ruta = f"/api/models/{repo}" + (f"/revision/{urllib.parse.quote(revision, safe='')}" if revision else "")
    datos = _json(url(ruta.lstrip("/") + "?blobs=true"), token)
    if not isinstance(datos, dict) or not RE_SHA.match(str(datos.get("sha", ""))):
        raise ErrorHf("Hugging Face no devolvió la versión del modelo; no se puede fijar la revisión")
    archivos = []
    for s in datos.get("siblings") or []:
        lfs = s.get("lfs") or {}
        tam = s.get("size")
        blob_id = str(s.get("blobId") or "").lower()
        if blob_id and not re.fullmatch(r"[0-9a-f]{40}", blob_id):
            raise ErrorHf(f"{s.get('rfilename', 'archivo')}: el Hub devolvió un blobId git no válido")
        archivos.append({"ruta": s["rfilename"], "tam": int(tam if tam is not None else lfs.get("size") or 0),
                         "sha256": (lfs.get("sha256") or None), "git_oid": blob_id or None})
    gguf = datos.get("gguf")
    plantilla = _plantilla_chat(datos, gguf if isinstance(gguf, dict) else None)
    if isinstance(gguf, dict):
        gguf = {k: v for k, v in gguf.items() if k != "chat_template"}
    licencia, licencia_fuente = _licencia_con_fuente(datos)
    return {
        "repo": datos.get("id") or repo,
        "sha": datos["sha"],
        "archivos": archivos,
        "tags": list(datos.get("tags") or []),
        "pipeline_tag": datos.get("pipeline_tag"),
        "library_name": datos.get("library_name"),
        "gated": datos.get("gated", False),
        "licencia": licencia,
        "licencia_fuente": licencia_fuente,
        "config": dict(datos.get("config") or {}),
        "safetensors_total": (datos.get("safetensors") or {}).get("total"),
        "gguf": gguf if isinstance(gguf, dict) else None,
        "chat_template": plantilla,
        "descargas": datos.get("downloads"),
        "likes": datos.get("likes"),
        "modificado": datos.get("lastModified"),
        "base_models": hf_tareas.modelos_base(datos),
    }


def paths_info(repo: str, revision: str, rutas: list[str], token: str | None = None, *,
               timeout: float = 30.0) -> list[dict]:
    """`POST /api/models/{repo}/paths-info/{rev}` autenticado: la referencia git (`oid`) y el tamaño de cada archivo.

    Solo se llama **después** de confirmar el acceso del token: los repos con licencia por aceptar no publican el
    contenido sin esa aceptación, pero sí sus metadatos autenticados. La petición va por TLS al host de la
    allowlist única de pesos (`solo_hosts_pesos`); sin token se falla cerrado."""
    _validar_repo(repo)
    if not RE_SHA.match(str(revision or "")):
        raise ValueError("paths-info exige la revisión fijada por su commit de 40 hexadecimales")
    if not token:
        raise AccesoDenegado("paths-info exige el token del usuario para comprobar el acceso")
    limpio = []
    for r in rutas or []:
        _validar_ruta(r)
        limpio.append(str(r))
    if not limpio:
        return []
    destino = url(f"api/models/{repo}/paths-info/{urllib.parse.quote(revision, safe='')}")
    cuerpo = json.dumps({"paths": limpio, "expand": True}).encode("utf-8")
    crudo = _leer_entera(
        lambda reintentos: abrir(destino, token=token, metodo="POST", cabeceras={"Content-Type": "application/json"},
                                 cuerpo=cuerpo, solo_hosts_pesos=True, timeout=timeout, max_reintentos=reintentos),
        8 * 1024 * 1024)
    try:
        datos = json.loads(crudo)
    except ValueError:
        raise ErrorRemoto(f"Hugging Face devolvió algo que no es JSON ({url_corta(destino)})") from None
    if not isinstance(datos, list):
        raise ErrorHf("paths-info no devolvió la lista de archivos pedida")
    salida = []
    for fila in datos:
        if not isinstance(fila, dict) or not isinstance(fila.get("path"), str):
            continue
        oid = str(fila.get("oid") or "").lower()
        if oid and not re.fullmatch(r"[0-9a-f]{40}", oid):
            raise ErrorHf(f"{fila['path']}: paths-info devolvió un oid que no es un SHA-1 git")
        tam = fila.get("size")
        salida.append({"ruta": fila["path"], "tam": int(tam) if tam is not None else None, "oid": oid or None})
    return salida


def git_oid_archivo(ruta: str, tam: int | None = None, bloque: int = 8 * 1024 * 1024) -> str:
    """SHA-1 del blob git de un archivo (`sha1("blob <tam>\\0" + contenido)`), que es el `oid` del Hub.

    Es la referencia de los archivos pequeños que no son LFS: el Hub no publica su SHA-256, pero sí su oid."""
    tam = os.path.getsize(ruta) if tam is None else int(tam)
    h = hashlib.sha1(f"blob {tam}\0".encode("ascii"))
    leidos = 0
    with open(ruta, "rb") as f:
        while datos := f.read(bloque):
            leidos += len(datos)
            h.update(datos)
    if leidos != tam:
        raise OSError(f"el archivo cambió al leerlo: {leidos} de {tam} bytes")
    return h.hexdigest()


def leer_archivo(repo: str, sha: str, ruta: str, token: str | None = None, max_bytes: int = 2_000_000) -> bytes:
    """`GET /{repo}/resolve/{sha}/{ruta}` con tope de tamaño: config.json, tokenizer_config.json, README.md…"""
    _validar_repo(repo)
    _validar_revision(sha)
    _validar_ruta(ruta)
    destino = url(f"{repo}/resolve/{urllib.parse.quote(sha, safe='')}/{urllib.parse.quote(ruta, safe='/')}")
    return _leer_entera(lambda reintentos: abrir(destino, token=token, max_reintentos=reintentos), max_bytes)


def completar_config(info: dict, token: str | None = None) -> dict:
    """Sustituye `info["config"]` por el `config.json` real del repo (con `vision_config`, `quantization`…) si
    existe; la API solo expone un resumen. Devuelve el mismo `info` modificado."""
    if any(a["ruta"] == "config.json" for a in info["archivos"]):
        try:
            real = json.loads(leer_archivo(info["repo"], info["sha"], "config.json", token).decode("utf-8"))
        except (ValueError, ErrorHf, RespuestaExcesiva):
            return info
        if isinstance(real, dict):
            info["config"] = {**info["config"], **real}
    return info


_ORDENES = {"trendingScore", "downloads", "likes", "lastModified", "createdAt"}
_EXPAND = ("downloads", "likes", "trendingScore", "safetensors", "library_name", "tags", "gated", "lastModified",
           "pipeline_tag")      # nunca `usedStorage`: la API responde 400


def listar(filtro: str, pipeline_tag: str | None, sort: str = "trendingScore", limit: int = 30,
           token: str | None = None, busqueda: str | None = None, parametros: str | None = None) -> list[dict]:
    """`GET /api/models?filter=<etiqueta>&pipeline_tag=…&sort=…` con `expand[]` mínimos.

    `filtro` es una etiqueta del Hub (`mlx`, `gguf`, `safetensors`…; vacío = sin filtro); `busqueda` (extra) es
    texto libre y `parametros`, el tamaño que se busca (`min:2B,max:3B`). Devuelve [{repo, descargas, likes, tendencia, safetensors_total, library_name, tags, gated,
    modificado, pipeline_tag}]."""
    if sort not in _ORDENES:
        raise ValueError(f"orden no admitido: {sort} (usa {', '.join(sorted(_ORDENES))})")
    limite = max(1, min(int(limit), 100))
    pares = []
    for nombre, valor in (("filter", filtro), ("pipeline_tag", pipeline_tag), ("search", busqueda),
                          ("num_parameters", parametros)):
        if valor:
            if not isinstance(valor, str) or len(valor) > 100 or any(ord(c) < 32 for c in valor):
                raise ValueError(f"valor no válido para {nombre}")
            pares.append((nombre, valor))
    pares += [("sort", sort), ("direction", "-1"), ("limit", str(limite))] + [("expand[]", e) for e in _EXPAND]
    datos = _json(url(f"/api/models?{urllib.parse.urlencode(pares)}"), token)
    if not isinstance(datos, list):
        raise ErrorHf("Hugging Face devolvió un listado con formato inesperado")
    return [{
        "repo": m.get("id"),
        "descargas": m.get("downloads"),
        "likes": m.get("likes"),
        "tendencia": m.get("trendingScore"),
        "safetensors_total": (m.get("safetensors") or {}).get("total"),
        "library_name": m.get("library_name"),
        "tags": list(m.get("tags") or []),
        "gated": m.get("gated", False),
        "modificado": m.get("lastModified"),
        "pipeline_tag": m.get("pipeline_tag"),
    } for m in datos if m.get("id")]


def whoami(token: str, *, timeout: float = 30.0, max_reintentos: int = REINTENTOS) -> dict:
    """Valida una clave con `/api/whoami-v2`: `{"usuario": nombre}`; `ValueError` si el Hub la rechaza (401).
    `timeout` y `max_reintentos` acotan la petición (`cuenta comprobar` hace un único intento corto)."""
    if validar_token(token) is None:
        raise ValueError("falta la clave de Hugging Face")
    try:
        datos = _json(url("/api/whoami-v2"), token, 1_000_000, timeout=timeout, max_reintentos=max_reintentos)
    except AccesoDenegado as e:
        if e.codigo == 401:
            raise ValueError("la clave de Hugging Face no es válida o ha caducado") from None
        raise
    nombre = datos.get("name") if isinstance(datos, dict) else None
    if not nombre:
        raise ErrorHf("Hugging Face no devolvió el nombre de usuario de esa clave")
    salida = {"usuario": nombre}
    # Alcance que informa el Hub (rol del token); aditivo: solo aparece si el Hub lo envía.
    auth = datos.get("auth")
    acceso = auth.get("accessToken") if isinstance(auth, dict) else None
    rol = acceso.get("role") if isinstance(acceso, dict) else None
    if isinstance(rol, str) and rol:
        salida["alcance"] = rol
    return salida


# --------------------------------------------------------------------------------------------------
# Clasificación
# --------------------------------------------------------------------------------------------------
_ARQ_CHAT = re.compile(r"(ForCausalLM|ForConditionalGeneration)$")
_FORMATOS_PASIVOS = {".onnx": "onnx", ".tflite": "tflite", ".mlxfn": "mlxfn"}
_MIN_IMAGEN_ARCHIVO = 500 * 1024 * 1024


def _arquitecturas(info: dict) -> list[str]:
    arqs = (info.get("config") or {}).get("architectures") or []
    return [a for a in arqs if isinstance(a, str)]


_TAGS_EMBEDDINGS = {"sentence-transformers", "text-embeddings-inference", "embeddings", "embedding"}


def _es_reranker(info: dict) -> bool:
    """El recurso puntúa pares (reranker), no devuelve un vector por texto: lo excluye del plan de embeddings."""
    tarea = hf_tareas.clasificar(info)
    return tarea["subtipo"] == "reranker"


def _motivo_otro(info: dict) -> str:
    """Motivo explícito y concreto para un recurso que ningún motor planifica (nada genérico)."""
    tarea = hf_tareas.clasificar(info)
    if tarea["subtipo"] == "reranker":
        return "reordenador (reranker); ningún motor lo planifica"
    if tarea["familia"] == "audio":
        biblioteca = str(info.get("library_name") or "")
        return (f"tarea de audio reconocida en {biblioteca}; solo se planifican modelos para mlx-audio"
                if biblioteca else "tarea de audio reconocida; solo se planifican modelos para mlx-audio")
    if not tarea["tarea"]:
        return "sin pipeline_tag; el recurso se conserva como «otro»"
    if tarea["tarea"] not in hf_tareas.TAREAS_HF:
        return f"tarea {tarea['tarea']} no catalogada; se conserva como «otro» para descargarla y administrarla"
    if tarea["familia"] == "other":
        return f"tarea {tarea['tarea']} reconocida, pero ningún motor la planifica"
    if tarea["familia"] == "vector":
        return "convierte imágenes a SVG; Brida todavía no ejecuta este formato"
    return "recurso que ningún motor planifica"


def _tipo(info: dict, formato: str) -> str:
    # Estos paquetes fijan el uso del recurso aunque la API publique una tarea contradictoria.
    if formato in {"imagen-diffusers", "imagen-archivo", "imagen-mflux"}:
        return "imagen"
    if formato == "audio-mlx":
        return "audio"
    if formato == "embeddings-mlx":
        return "otro" if _es_reranker(info) else "embeddings"
    tarea = hf_tareas.clasificar(info)
    familia = tarea["familia"]
    if not tarea["tarea"]:
        if tarea["modalidad"] == "3d":
            return "otro"
        return "chat" if familia == "chat" or formato in {"gguf", "mirai", "mlx", "mtplx", "qwegn", "hf-safetensors"} else "otro"
    return {"other": "otro", "image": "imagen", "video": "video", "audio": "otro",
            "embeddings": "otro" if _es_reranker(info) else "embeddings", "vector": "otro", "chat": "chat"}.get(familia, "otro")


def clasificar(info: dict) -> dict:
    """Formato (cómo viene empaquetado), visión y tipo de uso de un modelo, con el motivo en español."""
    rutas_ = [a["ruta"] for a in info["archivos"]]
    bajas = [r.lower() for r in rutas_]
    base = {r.rsplit("/", 1)[-1] for r in rutas_}
    tags = {t.lower() for t in info.get("tags") or []}
    cfg = info.get("config") or {}
    biblioteca = (info.get("library_name") or "").lower()
    pt = info.get("pipeline_tag")
    tarea = hf_tareas.clasificar(info)
    formato, motivo = "desconocido", "no coincide con ningún formato conocido"

    def grandes_safetensors() -> list[dict]:
        return [a for a in info["archivos"] if "/" not in a["ruta"] and a["ruta"].lower().endswith(".safetensors")
                and a["tam"] >= _MIN_IMAGEN_ARCHIVO]

    tipo_previo = _tipo(info, "desconocido")
    # Solo Phonon antepone audio-mlx a una cuantización GGUF; las demás familias conservan la prioridad de main.
    tipo_audio = str(cfg.get("model_type") or "")
    phonon_mlx_prioritario = tipo_audio == "gradium_phonon_tts" or "phonon" in tags
    if phonon_mlx_prioritario:
        formato, motivo = "audio-mlx", "modelo Phonon en MLX (para mlx-audio)"
    elif any(r.endswith(".gguf") for r in bajas):
        formato, motivo = "gguf", "contiene archivos .gguf"
    elif (pasivo := next((nombre for extension, nombre in _FORMATOS_PASIVOS.items()
                          if any(r.endswith(extension) for r in bajas)), None)) and "model_index.json" not in rutas_:
        formato, motivo = pasivo, f"formato {pasivo.upper()} reconocido; la ejecución local todavía no está disponible"
    elif "MTPLX_PACK_MANIFEST.json" in base or "mtplx-pack.json" in base or "mtplx_runtime.json" in base \
            or biblioteca == "mtplx" or "mtplx" in tags:
        formato, motivo = "mtplx", "es un paquete MTPLX (manifiesto o biblioteca mtplx)"
    elif "model.qwp" in base:
        formato, motivo = "qwegn", "contiene model.qwp (formato Qwegn)"
    elif biblioteca == "uzu":
        formato, motivo = "mirai", "checkpoint de Mirai (biblioteca uzu)"
    elif biblioteca == "mflux" or "mflux" in tags:
        # Pesos guardados por MFLUX (transformer/, vae/, text_encoder*/): imagen para MFLUX, no MLX de chat ni un
        # checkpoint de ComfyUI.
        formato, motivo = "imagen-mflux", "biblioteca o etiqueta mflux (pesos de MFLUX por componentes)"
    elif biblioteca == "mlx-audio" or "mlx-audio" in tags or (
            ("mlx" in tags or biblioteca == "mlx")
            and (tarea["familia"] == "audio" or "istftnet" in cfg)):
        # Voz (Qwen3-TTS, Kokoro, Phonon, Voxtral, Whisper) y música (MiniMax Music 3) en MLX: para mlx-audio,
        # no un MLX de chat.
        formato, motivo = "audio-mlx", "modelo de voz o música en MLX (para mlx-audio)"
    elif (biblioteca == "sentence-transformers" or tags & _TAGS_EMBEDDINGS or tarea["familia"] == "embeddings") \
            and not _es_reranker(info):
        # Embeddings (EmbeddingGemma 2) en MLX: para egemma, no un MLX de chat.
        formato, motivo = "embeddings-mlx", "modelo de búsqueda por significado (para egemma)"
    elif "mlx" in tags or biblioteca == "mlx" or cfg.get("quantization"):
        formato, motivo = "mlx", "etiqueta mlx o configuración de cuantización MLX"
    elif "model_index.json" in rutas_:
        formato, motivo = "imagen-diffusers", "tiene model_index.json (pipeline diffusers)"
    elif (tarea["familia"] == "image" and len(grandes_safetensors()) == 1
          and not any(_ARQ_CHAT.search(a) for a in _arquitecturas(info))):
        formato, motivo = "imagen-archivo", "imagen con un único .safetensors grande y sin configuración de chat"
    elif any(r.endswith(".safetensors") for r in bajas) and info.get("config"):
        formato, motivo = "hf-safetensors", "archivo SafeTensors con configuración de modelo"
    elif tipo_previo != "otro" and any(_ARQ_CHAT.search(a) for a in _arquitecturas(info)) \
            and any(r.endswith(".safetensors") for r in bajas):
        formato, motivo = "hf-safetensors", f"safetensors con arquitectura {_arquitecturas(info)[0]}"
    tipo = _tipo(info, formato)
    if tipo == "otro" and formato in ("hf-safetensors", "desconocido"):
        motivo += f"; {_motivo_otro(info)}"
    vision = bool("vision_config" in cfg or (pt in {"image-text-to-text", "image-to-text"}
                                               and tarea["familia"] != "vector")
                  or (formato == "gguf" and any("mmproj" in r for r in bajas)))
    return {"formato": formato, "vision": vision, "tipo": tipo, "motivo": motivo,
            "catalogada": bool(tarea["tarea"]) and tarea["tarea"] in hf_tareas.TAREAS_HF}


# formatos que publican un modelo entero (no una colección de componentes sueltos).
FORMATOS_MODELO = ("gguf", "mlx", "audio-mlx", "embeddings-mlx", "mtplx", "qwegn", "hf-safetensors")
# Partes divididas de un modelo safetensors (`base-0000N-of-0000M.safetensors`), como las de GGUF.
_RE_PARTE_ST = re.compile(r"^(?P<base>.+)-\d{5}-of-\d{5}\.safetensors$", re.I)


def es_repo_modelo_completo(info: dict, clas: dict) -> bool:
    """Si el repositorio publica un modelo entero (MLX, transformers, GGUF…) y no una colección de componentes
    sueltos: su formato es un formato de modelo, o publica partes divididas (`base-0000N-of-0000M.safetensors`).
    Un modelo entero se descarga completo (todas sus partes más su config, tokenizador y metadatos) y se clasifica
    por su formato real; un archivo suelto de él no es un componente de ComfyUI."""
    if (clas.get("formato") or "") in FORMATOS_MODELO:
        return True
    return any(_RE_PARTE_ST.match(a.get("ruta") or "") for a in info.get("archivos") or [])


def es_repo_componentes(info: dict) -> bool:
    """Si el repositorio es una colección de componentes de ComfyUI: todos sus pesos (.safetensors/.gguf) viven en
    carpetas de ComfyUI (`diffusion_models/`, `text_encoders/`, `vae/`, `loras`…). Descargarlo por nombre bajaría
    el repo entero (todas las cuantizaciones y variantes); la unidad correcta es cada componente, planificado solo
    con su carpeta."""
    pesos = [a.get("ruta") or "" for a in info.get("archivos") or []
             if (a.get("ruta") or "").lower().endswith((".safetensors", ".gguf"))]
    if not pesos:
        return False
    return all(r.split("/", 1)[0] in CARPETAS_COMFY for r in pesos)


# --------------------------------------------------------------------------------------------------
# Selección de archivos
# --------------------------------------------------------------------------------------------------
PERMITIDOS = ["*.safetensors", "*.json", "*.jinja", "tokenizer.model", "*/tokenizer.model", "*.tiktoken", "*.txt",
              "README.md", "MTPLX_PACK_MANIFEST.json", "mtplx_runtime.json", "model.qwp", "assets/*"]
PROHIBIDOS = ["*.bin", "*.pt", "*.pth", "*.ckpt", "*.pkl", "*.pickle", "*.py", "*.onnx", "*.onnx_data", "*.h5",
              "*.msgpack"]
_EXCLUIR_GGUF = ("imatrix", "draft", "dspark", "dflash", "ngram")   # «ngram» cubre también «engram»
# El cabezal que acelera al modelo se publica a su lado (`mtp-Modelo-Q8_0.gguf`, `mtp/…`, `Modelo-MTP.gguf`): pesa unos GB
# y, tomado por una cuantización, ganaba al modelo. Solo al empezar o al acabar el nombre: un modelo puede llevar «MTP»
# dentro del suyo.
_RE_CABEZAL_GGUF = re.compile(r"(?:^|/)mtp[-_./]|[-_.]mtp\.gguf$")
# Un adaptador (LoRA) en GGUF no es un modelo: elegido como «cuantización» salía a ~38.903 tok/s con 8 MB de pesos
# (AtomicChat/Ternary-Bonsai-2.5-27B-Uncensored-GGUF). Como palabra, para no casar «Flora» o «Explora».
_RE_ADAPTADOR_GGUF = re.compile(r"(?<![a-z])(lora|adapter)(?![a-z])")
_ORDEN_GGUF = ["Q8_0", "Q6_K", "Q5_K_M", "Q4_K_M", "IQ4_XS", "Q3_K_M"]
_BPW = {
    "F32": 32.0, "BF16": 16.0, "F16": 16.0, "Q8_1": 9.0, "Q8_0": 8.5, "Q6_K": 6.56, "Q5_1": 6.0, "Q5_K_M": 5.69,
    "Q5_K": 5.6, "Q5_K_S": 5.54, "Q5_0": 5.5, "Q4_1": 5.0, "Q4_K_M": 4.85, "Q4_K": 4.8, "Q4_K_S": 4.58,
    "Q4_0": 4.5, "IQ4_NL": 4.5, "NVFP4": 4.5, "IQ4_XS": 4.25, "MXFP4": 4.25, "MXFP4_MOE": 4.25, "Q3_K_L": 4.0,
    "Q3_K_M": 3.89, "Q3_K": 3.9, "IQ3_M": 3.66, "Q3_K_S": 3.5, "IQ3_S": 3.44, "IQ3_XS": 3.3, "IQ3_XXS": 3.06,
    "Q2_K": 2.96, "IQ2_M": 2.7, "IQ2_S": 2.5, "IQ2_XS": 2.31, "IQ2_XXS": 2.06, "IQ1_M": 1.75, "IQ1_S": 1.56,
}
_BPW_OBJETIVO = _BPW["Q4_K_M"]
_RE_CUANT = re.compile(r"(?<![A-Za-z0-9])((?:UD-)?(?:IQ[1-4]_[A-Z0-9]+|Q[2-8]_(?:K(?:_[A-Z]+)?|[01](?:_[48]_[48])?)|"
                       r"MXFP4(?:_MOE)?|NVFP4|BF16|F16|F32))(?![A-Za-z0-9])", re.I)
_RE_PARTE = re.compile(r"^(?P<base>.+)-(?P<n>\d{5})-of-(?P<m>\d{5})\.gguf$", re.I)
_FAMILIA_XL = {"Q8_K_XL": "Q8_0", "Q6_K_XL": "Q6_K", "Q5_K_XL": "Q5_K_M", "Q4_K_XL": "Q4_K_M",
               "Q3_K_XL": "Q3_K_M", "Q2_K_XL": "Q2_K",
               # E2E: los reempaquetados para ARM pesan como Q4_0 (mismos bits por peso).
               "Q4_0_4_4": "Q4_0", "Q4_0_4_8": "Q4_0", "Q4_0_8_8": "Q4_0"}


def _cuantizacion(ruta: str) -> str | None:
    """Cuantización de un GGUF: del nombre del archivo y, si no, de las carpetas (p. ej. `Q4_K_M/modelo-0001…`)."""
    for trozo in (ruta.rsplit("/", 1)[-1], ruta.rsplit("/", 1)[0] if "/" in ruta else ""):
        encontrados = _RE_CUANT.findall(trozo)
        if encontrados:
            return encontrados[-1].upper()
    return None


def _familia(cuant: str | None) -> tuple[str | None, bool]:
    """(familia comparable, es UD-). `UD-Q4_K_XL` → («Q4_K_M», True)."""
    if cuant is None:
        return None, False
    ud = cuant.startswith("UD-")
    c = cuant[3:] if ud else cuant
    return _FAMILIA_XL.get(c, c), ud


def _patron_literal(ruta: str) -> str:
    """Escapa los metacaracteres de fnmatch para que el patrón nombre exactamente ese archivo."""
    return "".join(f"[{c}]" if c in "*?[" else c for c in ruta)


def _coincide(ruta: str, patrones: list[str]) -> bool:
    return any(fnmatch.fnmatchcase(ruta, p) for p in patrones)


def es_pieza_gguf(ruta: str) -> bool:
    """Si un GGUF acompaña a un modelo sin serlo: su visión, su borrador, su memoria Engram o una LoRA."""
    bajo = ruta.lower()
    return "mmproj" in bajo or any(x in bajo for x in _EXCLUIR_GGUF) \
        or bool(_RE_CABEZAL_GGUF.search(bajo) or _RE_ADAPTADOR_GGUF.search(bajo))


def _grupos_gguf(archivos: list[dict]) -> list[dict]:
    grupos: dict[tuple[str, str], dict] = {}
    for a in archivos:
        ruta = a["ruta"]
        if not ruta.lower().endswith(".gguf") or es_pieza_gguf(ruta):
            continue
        carpeta, _, nombre = ruta.rpartition("/")
        m = _RE_PARTE.match(nombre)
        clave = (carpeta, m.group("base") if m else nombre[:-5])
        g = grupos.setdefault(clave, {"partes": {}, "total": int(m.group("m")) if m else 1, "ref": ruta})
        g["partes"][int(m.group("n")) if m else 1] = a
        if m and int(m.group("m")) != g["total"]:
            g["total"] = -1                                    # partes incoherentes: se descarta
    completos = []
    for g in grupos.values():
        if g["total"] > 0 and sorted(g["partes"]) == list(range(1, g["total"] + 1)):
            partes = [g["partes"][i] for i in sorted(g["partes"])]
            cuant = _cuantizacion(g["ref"])
            familia, ud = _familia(cuant)
            completos.append({"partes": partes, "bytes": sum(p["tam"] for p in partes), "cuant": cuant,
                              "familia": familia, "ud": ud})
    return completos


def _bpw(familia: str | None) -> float:
    """Bits por peso aproximados; una cuantización desconocida cuenta como 16 (sin cuantizar)."""
    return _BPW.get(familia, 16.0) if familia else 16.0


def _clave_preferencia(g: dict) -> tuple:
    f = g["familia"]
    if f in _ORDEN_GGUF:
        return (0, _ORDEN_GGUF.index(f), g["ud"], g["bytes"])
    return (1, round(abs(_bpw(f) - _BPW_OBJETIVO), 3), -_bpw(f), g["ud"], g["bytes"])


def _elegir_mmproj(archivos: list[dict], carpeta_pesos: str) -> dict | None:
    candidatos = [a for a in archivos if a["ruta"].lower().endswith(".gguf") and "mmproj" in a["ruta"].lower()]
    if not candidatos:
        return None
    preferencia = ["F16", "BF16", "Q8_0", "F32"]

    def clave(a: dict):
        c = _cuantizacion(a["ruta"].rsplit("/", 1)[-1])
        misma_carpeta = a["ruta"].rpartition("/")[0] == carpeta_pesos
        return (not misma_carpeta, preferencia.index(c) if c in preferencia else 9, a["tam"])
    return min(candidatos, key=clave)


class NoCabe(ValueError):
    """Ninguna cuantización del repositorio cumple la comprobación de memoria o espacio."""


def _versiones_gguf(archivos: list[dict]) -> list[dict]:
    """Las cuantizaciones completas, cada una con su `mmproj` y los bytes de los dos."""
    grupos = _grupos_gguf(archivos)
    if not grupos:
        raise ValueError("el repositorio no tiene ningún GGUF completo utilizable (sin imatrix, draft ni dspark)")
    for g in grupos:
        g["mmproj"] = _elegir_mmproj(archivos, g["partes"][0]["ruta"].rpartition("/")[0])
        g["total_bytes"] = g["bytes"] + (g["mmproj"]["tam"] if g["mmproj"] else 0)
    return grupos


def _plan_gguf(archivos: list[dict], grupo: dict) -> dict:
    mmproj = grupo["mmproj"]["ruta"] if grupo["mmproj"] else None
    exactos = [p["ruta"] for p in grupo["partes"]] + ([mmproj] if mmproj else [])
    comunes = [p for p in PERMITIDOS if p != "*.safetensors"]
    elegidos = [a["ruta"] for a in archivos if a["ruta"] in exactos
                or (_coincide(a["ruta"], comunes) and not _coincide(a["ruta"], PROHIBIDOS))]
    tamanos = {a["ruta"]: a["tam"] for a in archivos}
    return {"patrones": [_patron_literal(r) for r in exactos] + comunes, "archivos": elegidos,
            "bytes": sum(tamanos[r] for r in elegidos), "gguf": grupo["partes"][0]["ruta"], "mmproj": mmproj,
            "cuantizacion": grupo["cuant"]}


def son_modelos_distintos(info: dict, *, por_nombre: bool) -> bool:
    """Si los GGUF del repositorio no son versiones de un mismo modelo: la misma cuantización sale con el doble de tamaño,
    o más, según el archivo. Con `por_nombre` basta con que se repita: en imagen y vídeo suelen ser mitades que se usan
    juntas (`HighNoise` y `LowNoise`)."""
    por_cuantizacion: dict[str, list[int]] = {}
    for g in _grupos_gguf(info["archivos"]):
        if g["cuant"] and g["bytes"] > 0:
            por_cuantizacion.setdefault(g["cuant"], []).append(g["bytes"])
    return any(len(b) > 1 and (por_nombre or max(b) > 2 * min(b)) for b in por_cuantizacion.values())


def planes_gguf(info: dict) -> list[dict]:
    """Lo que se descargaría con cada cuantización del repositorio, de la preferida a la que menos."""
    archivos = info["archivos"]
    return [_plan_gguf(archivos, g) for g in sorted(_versiones_gguf(archivos), key=_clave_preferencia)]


def elegir_archivos(info: dict, formato: str, cabe=None, preferido: str | None = None) -> dict:
    """Patrones y archivos a descargar (lista blanca; nunca pickle ni código del repo).

    En GGUF elige UNA cuantización (con todas sus partes `-0000N-of-0000M`) y el `mmproj` si existe: preferencia
    Q8_0 > Q6_K > Q5_K_M > Q4_K_M > IQ4_XS > Q3_K_M (las `UD-*` cuentan como su equivalente y van después de la
    estándar); con `cabe(bytes) -> bool` toma la mejor que lo cumpla (los bytes incluyen el mmproj); sin `cabe`, Q4_K_M
    o la más cercana. Excluye las piezas que lo acompañan (`es_pieza_gguf`). Si ninguna cabe lanza `NoCabe` (subclase de ValueError).

    Devuelve {patrones, archivos, bytes, gguf, mmproj, cuantizacion}."""
    archivos = info["archivos"]
    if formato == "gguf":
        grupos = _versiones_gguf(archivos)
        if preferido:
            # Una cuantización pedida expresamente (la app o el gestor nombran su archivo, o una de sus partes) se
            # respeta, con todas sus partes y su mmproj; antes se ignoraba y se elegía otra (se bajó IQ3_S, 84,5 GB,
            # en vez de Q2_0). La memoria no la decide aquí: la guardia de carga sigue mandando.
            elegido = next((g for g in grupos if preferido in {p["ruta"] for p in g["partes"]}), None)
            if elegido is None:
                raise ValueError("ese archivo no es una cuantización GGUF completa de este repositorio")
        elif cabe is None:
            # Sin límite de memoria: Q4_K_M o, si falta, la más cercana en bits por peso (en empate, la de más calidad).
            elegido = min(grupos, key=lambda g: (abs(_bpw(g["familia"]) - _BPW_OBJETIVO), -_bpw(g["familia"]), g["ud"]))
        else:
            elegido = next((g for g in sorted(grupos, key=_clave_preferencia) if cabe(g["total_bytes"])), None)
            if elegido is None:
                raise NoCabe("ninguna cuantización de este GGUF cabe en la memoria o el espacio disponible")
        return _plan_gguf(archivos, elegido)
    seleccion = [a["ruta"] for a in archivos
                 if _coincide(a["ruta"], PERMITIDOS) and not _coincide(a["ruta"], PROHIBIDOS)]
    tamanos = {a["ruta"]: a["tam"] for a in archivos}
    return {"patrones": list(PERMITIDOS), "archivos": seleccion,
            "bytes": sum(tamanos[r] for r in seleccion), "gguf": None, "mmproj": None, "cuantizacion": None}


# --------------------------------------------------------------------------------------------------
# Descarga y verificación
# --------------------------------------------------------------------------------------------------
def _carpeta_repo(cache_dir: str, repo: str) -> str:
    return os.path.join(cache_dir, "models--" + repo.replace("/", "--"))


def _artefactos_descarga_cerrada(cache_dir: str, repo: str, sha: str, exactos: list[dict]) -> tuple[str, ...]:
    """Devuelve solo las rutas que puede crear una descarga cerrada, tras validarlas antes de usarlas."""
    carpeta = _carpeta_repo(cache_dir, repo)
    rutas_artefactos = []
    for archivo in exactos:
        if not isinstance(archivo, dict):
            raise ValueError("cada archivo exacto debe ser un objeto")
        ruta = archivo.get("ruta")
        if _validar_ruta(ruta) is None:
            raise ValueError("la ruta del archivo no es válida")
        if any(archivo.get(campo) is not None and not isinstance(archivo[campo], str)
               for campo in ("sha256", "git_oid")):
            raise ValueError("la referencia del archivo debe ser texto")
        sha256 = (archivo.get("sha256") or "").lower() or None
        git_oid = (archivo.get("git_oid") or "").lower() or None
        if bool(sha256) == bool(git_oid):
            raise ValueError("hace falta exactamente una referencia del archivo: sha256 o git_oid")
        referencia = sha256 or git_oid
        patron = r"[0-9a-f]{64}" if sha256 else r"[0-9a-f]{40}"
        if not re.fullmatch(patron, referencia):
            raise ValueError("la referencia del archivo no es válida")
        tam = archivo.get("tam")
        if not isinstance(tam, int) or isinstance(tam, bool) or tam <= 0:
            raise ValueError("el tamaño del archivo debe ser positivo")
        blob = os.path.join(carpeta, "blobs", referencia)
        enlace = os.path.join(carpeta, "snapshots", sha, *ruta.split("/"))
        rutas_artefactos.extend((blob, blob + ".parcial", blob + ".parcial.json", enlace))
    return tuple(dict.fromkeys(rutas_artefactos))


def _estado_previo_descarga_cerrada(cache_dir: str, artefactos: tuple[str, ...]) -> tuple[dict[str, bool], dict[str, bool]]:
    previos = {ruta: os.path.lexists(ruta) for ruta in artefactos}
    directorios = {}
    for ruta in (*artefactos, cache_dir):
        actual = os.path.dirname(ruta) if ruta != cache_dir else ruta
        while actual and actual not in directorios:
            directorios[actual] = os.path.lexists(actual)
            if actual == cache_dir:
                break
            actual = os.path.dirname(actual)
    return previos, directorios


def _registrar_creados(artefactos: tuple[str, ...], previos: dict[str, bool], creados: set[str]) -> None:
    creados.update(ruta for ruta in artefactos if not previos[ruta] and os.path.lexists(ruta))


def _revertir_descarga_cerrada(creados: set[str], directorios_previos: dict[str, bool]) -> None:
    """Retira solo artefactos ausentes antes de este intento y directorios nuevos que queden vacíos."""
    for ruta in sorted(creados, key=lambda p: p.count(os.sep), reverse=True):
        try:
            if os.path.lexists(ruta) and not os.path.isdir(ruta):
                os.unlink(ruta)
        except OSError:
            pass
    for carpeta, existia in sorted(directorios_previos.items(), key=lambda p: p[0].count(os.sep), reverse=True):
        if existia:
            continue
        try:
            os.rmdir(carpeta)
        except OSError:
            pass


def bytes_descargados(cache_dir: str, repo: str) -> int:
    """Suma el tamaño de `models--org--repo/blobs` (archivos completos e `.incomplete`): el progreso de la descarga.

    Recorre también las subcarpetas. Como `descargar` desactiva el almacén de blobs compartido de hf-xet
    (`HF_HUB_DISABLE_SHARED_BLOBS=1`), todo lo nuevo cae en su propia carpeta; lo que el repo ya tenía en el almacén
    común también cuenta, y lo que hay allí de otros no. Sin verificar: cómo crecen los parciales de una descarga Xet grande."""
    total = 0
    pendientes = [os.path.join(_carpeta_repo(cache_dir, repo), "blobs")]
    while pendientes:
        try:
            with os.scandir(pendientes.pop()) as it:
                for e in it:
                    try:
                        if e.is_dir(follow_symlinks=False):
                            pendientes.append(e.path)
                        elif e.is_file(follow_symlinks=False) and not e.name.endswith((".parcial", ".parcial.json")):
                            # Los `.parcial` de rangos.py ocupan su tamaño final desde el principio (huecos):
                            # su avance se suma aparte, por los trozos hechos.
                            total += e.stat(follow_symlinks=False).st_size
                        elif e.is_symlink():
                            total += e.stat().st_size
                    except OSError:
                        pass
        except OSError:
            pass
    from . import rangos
    return total + rangos.bytes_hechos(os.path.join(_carpeta_repo(cache_dir, repo), "blobs"))


def _entorno_hijo(cache_dir: str) -> dict:
    """Entorno mínimo del descargador: sin `HF_TOKEN`, sin telemetría y con todas las cachés en la raíz de datos."""
    base = os.path.dirname(cache_dir.rstrip("/"))
    env = {
        "PATH": rutas.PATH_COMPLETO,
        "HOME": os.path.expanduser("~"),
        "LANG": os.environ.get("LANG", "es_ES.UTF-8"),
        "HF_HUB_DISABLE_TELEMETRY": "1",
        "HF_HUB_DISABLE_UPDATE_CHECK": "1",
        "HF_HUB_DISABLE_PROGRESS_BARS": "1",
        "HF_HUB_DISABLE_IMPLICIT_TOKEN": "1",
        "HF_HUB_DISABLE_SHARED_BLOBS": "1",     # los blobs de cada repo en su carpeta: el progreso se mide ahí
        # Xet queda para los archivos pequeños (los grandes van por rangos reanudables: ver rangos.py) y sin
        # telemetría.
        "HF_XET_TELEMETRY_ENABLED": "false",
        "HF_HUB_CACHE": cache_dir,
        "HF_HOME": base,
        "HF_XET_CACHE": os.path.join(base, "xet"),
        "HF_ASSETS_CACHE": os.path.join(base, "assets"),
        "HF_ENDPOINT": endpoint(),
    }
    for k in ("SSL_CERT_FILE", "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY",
              "https_proxy", "http_proxy", "all_proxy", "no_proxy"):
        if k in os.environ:
            env[k] = os.environ[k]
    # Los ajustes de la persona prevalecen; la credencial viaja en la URL del proxy,
    # nunca en un registro ni en un mensaje de error.
    for esquema, valor in opciones_proxy().items():
        env[f"{esquema.upper()}_PROXY"] = valor
        env[f"{esquema}_proxy"] = valor
    return env


def _bajo_nvme(ruta: str) -> bool:
    # Las mismas raíces que el resto del backend (rutas.dentro_nvme): en producción solo el volumen real; en modo prueba,
    # además, el scratch dedicado de la biblioteca (nunca el sandbox ni el disco del Mac).
    return rutas.dentro_nvme(ruta)


def _python_hf() -> str:
    """Python con huggingface_hub: este mismo, que en la app lo trae. Desde el repositorio puede faltar y entonces vale el
    de la herramienta uv del HOME en uso o de la casa real (con HOME aislado sigue instalada allí; solo se lee)."""
    if importlib.util.find_spec("huggingface_hub"):
        return sys.executable
    propio = rutas.PYTHON_HF
    if os.path.exists(propio):
        return propio
    canonico = os.path.join(rutas.H_CANONICO, ".local/share/uv/tools/huggingface-hub/bin/python")
    return canonico if os.path.exists(canonico) else propio


def descargar(repo: str, sha: str, patrones: list[str], token: str | None = None, cache_dir: str | None = None,
              al_progreso=None, total: int | None = None, archivos: list[dict] | None = None,
              pickles: list[dict] | None = None, pausa=None, limitador=None,
              exactos: list[dict] | None = None) -> str:
    """Descarga la instantánea fijada al commit `sha` con `huggingface_hub.snapshot_download` en un proceso aparte.

    El token va solo por stdin (JSON) al hijo; el entorno del hijo no lleva `HF_TOKEN`. `al_progreso(bytes, total)`
    se llama cada `INTERVALO_PROGRESO` s con `bytes_descargados`; si devuelve True se cancela
    (se mata al hijo, lo parcial queda para reanudar y se lanza `Cancelado`). Con `pausa` puesta se paran los
    hilos sin descartar los tramos verificados y se devuelve `rangos.PAUSADO`. El token no se envía al espejo
    mientras la persona no lo haya confirmado (`espejo_confiable`). Nunca usa `local_dir`.

    Con `exactos` ([{ruta, sha256 | git_oid, tam}]) se descargan SOLO esos archivos, uno a uno por su ruta exacta,
    con su referencia (SHA-256 del contenido u `oid` git del blob) y el tamaño del catálogo comprobados sobre el
    archivo descargado antes de publicarlo, y atados a la allowlist única de pesos (`HOSTS_PESOS`): es el camino de
    las listas cerradas (el `git_oid` cubre los archivos pequeños no LFS)."""
    rutas.exigir_nvme()
    _validar_repo(repo)
    if not RE_SHA.match(sha or ""):
        raise ValueError("la descarga exige un commit fijado (40 caracteres hexadecimales)")
    if exactos is not None:
        if not isinstance(exactos, list) or not exactos:
            raise ValueError("la descarga cerrada necesita su lista de archivos con hash y tamaño")
        patrones = []
    elif (not patrones and not pickles) or not all(isinstance(p, str) and p for p in patrones):
        raise ValueError("faltan los patrones de archivos a descargar")
    token = validar_token(token)
    cache_dir = os.path.abspath(cache_dir or rutas.HF_HUB)
    if not _bajo_nvme(cache_dir):
        raise ValueError(f"la caché de descarga debe estar dentro de la biblioteca de modelos, {nombre_visible('en')}")
    registro = None
    if exactos is not None:
        artefactos = _artefactos_descarga_cerrada(cache_dir, repo, sha, exactos)
        previos, directorios_previos = _estado_previo_descarga_cerrada(cache_dir, artefactos)
        registro = (artefactos, previos, directorios_previos, set())
    python_hf = _python_hf()
    if not os.path.exists(python_hf):
        raise ErrorHf(idioma.texto("brida_falta_biblioteca", biblioteca="huggingface_hub"))
    os.makedirs(cache_dir, exist_ok=True)
    # Primero los archivos grandes, por rangos reanudables (rangos.py); después huggingface_hub, que encuentra esos
    # ya en la instantánea (revisión fijada a commit) y no los repite.
    from . import rangos
    # Un espejo no confirmado es un tercero: no recibe la clave ni siquiera en el hijo.
    hub = urllib.parse.urlsplit(endpoint()).hostname or ""
    token_hijo = token if hub in _HOSTS_HF or rutas.ajuste("espejo_confiable") else None
    avisar = (lambda: al_progreso(bytes_descargados(cache_dir, repo), total)) if al_progreso else None
    if exactos is not None:
        # Lista cerrada: cada archivo, por su ruta exacta, con su SHA-256 y tamaño del catálogo, y solo hacia los
        # hosts de pesos permitidos. Si falla cualquier archivo, se revierten los blobs, enlaces y parciales creados
        # por este intento; los que ya existían antes se conservan.
        instantanea = os.path.join(_carpeta_repo(cache_dir, repo), "snapshots", sha)
        artefactos, previos, directorios_previos, creados = registro
        try:
            for a in exactos:
                resultado = rangos.descargar_archivo(repo, sha, a["ruta"], a.get("sha256"), int(a["tam"]),
                                                     cache_dir, token, avisar, pausa=pausa, limitador=limitador,
                                                     solo_hosts_pesos=True, git_oid=a.get("git_oid"))
                _registrar_creados(artefactos, previos, creados)
                if resultado == rangos.PAUSADO:
                    return rangos.PAUSADO
            return instantanea
        except BaseException as e:
            if isinstance(e, Cancelado):
                raise
            if not rutas.inaccesible(cache_dir):   # con la raíz caída no se registran ni revierten artefactos; se deja para la pasada siguiente
                _registrar_creados(artefactos, previos, creados)
                _revertir_descarga_cerrada(creados, directorios_previos)
            raise
    for a in _grandes(repo, sha, patrones, token, archivos):
        if rangos.descargar_archivo(repo, sha, a["ruta"], a["sha256"], a["tam"], cache_dir, token, avisar,
                                     pausa=pausa, limitador=limitador) == rangos.PAUSADO:
            return rangos.PAUSADO
    # «Pickle permitido con hash»: SOLO los archivos de la lista cerrada de un motor, uno a uno, por su ruta
    # exacta y verificados con su sha256 fijado; el hijo de huggingface_hub sigue ignorando todo pickle.
    for a in pickles or []:
        if rangos.descargar_archivo(repo, sha, a["ruta"], a["sha256"], int(a["tam"]), cache_dir, token, avisar,
                                     pausa=pausa, limitador=limitador) == rangos.PAUSADO:
            return rangos.PAUSADO
    if not patrones:
        return os.path.join(_carpeta_repo(cache_dir, repo), "snapshots", sha)
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "hf_descargar.py")
    carga = json.dumps({"repo": repo, "revision": sha, "patrones": list(patrones), "token": token_hijo,
                        "cache_dir": cache_dir})
    resultado = None
    for intento in range(REINTENTOS_ENLACE):
        with tempfile.TemporaryFile() as errores:
            proc = subprocess.Popen([python_hf, "-I", script], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                    stderr=errores, env=_entorno_hijo(cache_dir), close_fds=True,
                                    start_new_session=True)
            salida: list[bytes] = []
            lector = threading.Thread(target=lambda: salida.append(proc.stdout.read()), daemon=True)
            lector.start()
            try:
                proc.stdin.write(carga.encode("utf-8"))
                proc.stdin.close()
            except OSError:
                pass                                               # el hijo murió antes de leer: se informa abajo
            pausado = atascado = False
            hechos = bytes_descargados(cache_dir, repo)
            leido = 0
            ultimo_avance = time.monotonic()
            try:
                while True:
                    try:
                        proc.wait(timeout=INTERVALO_PROGRESO)
                        break
                    except subprocess.TimeoutExpired:
                        pass
                    if pausa is not None and pausa.is_set():
                        pausado = True
                        _parar(proc)
                        break
                    if al_progreso and al_progreso(bytes_descargados(cache_dir, repo), total):
                        _parar(proc)
                        raise Cancelado("descarga cancelada; lo ya descargado queda para reanudar")
                    # Una espera que pide el servidor o la comprobación final no son un atasco: el hijo lo avisa.
                    espera, leido = _avisos_hijo(errores.fileno(), leido)
                    if espera is not None:
                        ultimo_avance = max(ultimo_avance, time.monotonic() + min(espera, TOPE_ESPERA_HIJO))
                    ahora = bytes_descargados(cache_dir, repo)
                    if ahora > hechos:
                        hechos, ultimo_avance = ahora, max(ultimo_avance, time.monotonic())
                    elif time.monotonic() - ultimo_avance >= SIN_AVANCE_S:
                        # Descarga atascada: se corta el hijo y se relanza; lo bajado queda para reanudar.
                        atascado = True
                        _parar(proc)
                        break
            finally:
                if proc.poll() is None:
                    _parar(proc)
                lector.join(timeout=5)
                proc.stdout.close()
            if pausado:
                return rangos.PAUSADO
            errores.seek(0)
            cola_error = _RE_AVISO_HIJO.sub(b"", errores.read()).decode("utf-8", "replace").strip()[-1500:]
            if atascado:
                _log(f"{repo}: descargador atascado, intento {intento + 1} de {REINTENTOS_ENLACE}: {cola_error[-800:]}", token)
                continue
        texto = b"".join(salida).decode("utf-8", "replace")
        ultima = next((l for l in reversed(texto.splitlines()) if l.strip().startswith("{")), None)
        try:
            resultado = json.loads(ultima) if ultima else None
        except ValueError:
            resultado = None
        if not isinstance(resultado, dict):
            _log(f"{repo}: el descargador terminó con código {proc.returncode}: {cola_error[-800:]}", token)
            raise ErrorHf(limpiar_secreto(f"el descargador terminó con código {proc.returncode} sin dar resultado: "
                                          f"{cola_error[-400:]}", token))
        break
    if resultado is None:
        raise ErrorRed(idioma.texto("brida_descarga_atascada"))
    if al_progreso:
        al_progreso(bytes_descargados(cache_dir, repo), total)
    if not resultado.get("ok"):
        motivo = str(resultado.get("error") or "la descarga falló")
        _log(f"{repo}: {motivo}: {cola_error[-800:]}", token)
        raise ErrorHf(limpiar_secreto(motivo, token))
    ruta = str(resultado.get("ruta") or "")
    if not ruta or not _contenido_en(ruta, cache_dir):
        raise ErrorHf("el descargador devolvió una ruta fuera de la caché; la descarta")
    return ruta


_RE_AVISO_HIJO = re.compile(rb"^\[brida\] (?:trabajando|espera (\d{1,9}))\n", re.MULTILINE)


def _avisos_hijo(fd: int, desde: int) -> tuple[float | None, int]:
    """Lee los avisos nuevos del descargador. Devuelve (segundos que pide esperar, 0 si solo dice que trabaja y `None` si no
    ha avisado; por dónde seguir leyendo). Con `pread`, que no mueve la posición en la que escribe el hijo."""
    nuevo = os.pread(fd, 1 << 20, desde)
    entero = nuevo[:nuevo.rfind(b"\n") + 1]   # una línea a medias se deja para la próxima vuelta
    if not entero:
        return None, desde + (len(nuevo) if len(nuevo) == 1 << 20 else 0)
    esperas = [float(m[1] or 0) for m in _RE_AVISO_HIJO.finditer(entero)]
    return (max(esperas) if esperas else None), desde + len(entero)


def _log(texto: str, token: str | None) -> None:
    """Anota en el registro de descargas lo que le pasó al descargador y lo último que escribió, sin la clave."""
    from . import descargas
    descargas._log(limpiar_secreto(texto, token))


def _grandes(repo: str, sha: str, patrones: list[str], token: str | None, archivos: list[dict] | None = None) -> list[dict]:
    """Archivos LFS de la descarga con tamaño ≥ rangos.UMBRAL (los que de verdad cuesta repetir). `archivos` es la
    lista de `info_modelo` si quien llama ya la tiene; si no, se pide. Si la consulta falla se devuelve [] y todo
    va por el camino de siempre (huggingface_hub), que dará el error de verdad si lo hay."""
    from . import rangos
    if archivos is None:
        try:
            archivos = info_modelo(repo, sha, token)["archivos"]
        except (ErrorRemoto, ValueError):
            return []
    return [a for a in archivos if a.get("sha256") and int(a.get("tam") or 0) >= rangos.UMBRAL
            and _coincide(a["ruta"], patrones) and not _coincide(a["ruta"], PROHIBIDOS)]


def _contenido_en(ruta: str, carpeta: str) -> bool:
    real, raiz = os.path.realpath(ruta), os.path.realpath(carpeta)
    return real.startswith(raiz + os.sep)


def _parar(proc: subprocess.Popen) -> None:
    """Detiene el grupo propio de huggingface_hub, incluidos sus hijos, y recoge el proceso principal."""
    import signal
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except (OSError, ProcessLookupError):
        proc.terminate()
    try:
        proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except (OSError, ProcessLookupError):
            proc.kill()
        proc.wait()


def sha256_archivo(ruta: str, bloque: int = 8 * 1024 * 1024) -> str:
    h = hashlib.sha256()
    with open(ruta, "rb") as f:
        while True:
            datos = f.read(bloque)
            if not datos:
                break
            h.update(datos)
    return h.hexdigest()


def verificar(cache_dir: str, repo: str, sha: str, info: dict, esperados: list[str] | None = None) -> list[str]:
    """SHA-256 de cada archivo LFS descargado de la instantánea (resolviendo el symlink al blob) frente al de `info`.
    Devuelve la lista de discrepancias (vacía = todo correcto). Con `esperados` (lo que se eligió descargar), un
    archivo que falte también es una discrepancia; sin ella, los no descargados se ignoran."""
    _validar_repo(repo)
    if not RE_SHA.match(sha or ""):
        raise ValueError("la verificación exige el commit de 40 hexadecimales")
    instantanea = os.path.join(_carpeta_repo(cache_dir, repo), "snapshots", sha)
    problemas = [f"{r}: falta en la instantánea" for r in (esperados or [])
                 if not os.path.isfile(os.path.join(instantanea, *str(r).split("/")))]
    for a in info["archivos"]:
        esperado = a.get("sha256")
        if not esperado:
            continue
        ruta = os.path.join(instantanea, *a["ruta"].split("/"))
        if not os.path.lexists(ruta):
            continue
        real = os.path.realpath(ruta)
        if not os.path.isfile(real):
            problemas.append(f"{a['ruta']}: el enlace de la instantánea no apunta a un archivo")
            continue
        try:
            obtenido = sha256_archivo(real)
        except OSError as e:
            problemas.append(f"{a['ruta']}: no se pudo leer ({e.strerror})")
            continue
        if obtenido.lower() != esperado.lower():
            problemas.append(f"{a['ruta']}: su huella ({obtenido[:12]}…) no es la publicada ({esperado[:12]}…)")
    return problemas
