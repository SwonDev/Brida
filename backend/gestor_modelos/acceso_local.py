"""Quién puede hablar con los servidores HTTP de Brida: solo programas de este Mac.

Escuchar en 127.0.0.1 no basta, porque una web abierta en el navegador también llega ahí. Lo que la distingue de un programa
son las cabeceras que el navegador pone y la web no puede cambiar:

- `Host`: tiene que ser una dirección de este Mac, con cualquier puerto (un túnel llega con otro). Así no sirve de nada que
  una web apunte su propio nombre a 127.0.0.1.
- `Origin`: vale que falte (los programas no lo mandan), que sea de este Mac o que lleve el esquema propio de una app.
- `Sec-Fetch-Site`: descubre lo que una web pide sin `Origin`, como una imagen.
- `Content-Type`: los tipos que un navegador envía sin pedir permiso antes no valen en un envío.

Lo usan el gestor, la API local y los puentes de los motores. La puerta a la red local (`red_local`), que la persona abre
y siempre pide una clave, atiende además a los equipos de su red (`EnLaRed`). Su gemelo en Rust es `acceso_local.rs`.
"""
from __future__ import annotations

import ipaddress
import json
import re
import time
from dataclasses import dataclass
from email.message import Message

from . import idioma

_AQUI = r"(?:127(?:\.[0-9]{1,3}){3}|localhost|\[::1\])(?::[0-9]{1,5})?"
_HOST = re.compile(_AQUI, re.I)
_ORIGEN_LOCAL = re.compile(rf"https?://{_AQUI}", re.I)
_ORIGEN_APP = re.compile(r"([a-z][a-z0-9+.-]*)://[^\s/?#@]*", re.I)
# Los esquemas que puede llevar una web o un archivo descargado; cualquier otro lo registra una app instalada.
_ESQUEMAS_WEB = frozenset({"http", "https", "ws", "wss", "ftp", "file", "filesystem", "blob", "data", "about", "javascript"})
_CON_CUERPO = frozenset({"POST", "PUT", "PATCH"})
_CON_FORMULARIO = ("/audio/transcriptions", "/audio/translations", "/images/edits", "/images/variations")
# Lo que se lee de una petición rechazada para que el programa llegue a ver el motivo: cerrar con datos sin leer lo borra.
MAX_DESCARTE = 1 << 20
# Lo que se espera a que siga llegando el cuerpo rechazado: sin esto, un cliente que no acaba ocupa su hilo. Con su largo
# por delante se sabe cuándo acaba y se deja tiempo a quien envía despacio; sin él, solo acaba al dejar de llegar datos.
# El primero es además el tope de todo el descarte: enviar de byte en byte no lo alarga.
PLAZO_DESCARTE_S = 5.0
PLAZO_DESCARTE_SIN_LARGO_S = 0.05

_REDES_PRIVADAS = tuple(map(ipaddress.ip_network, (
    "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "127.0.0.0/8")))


def es_privada(direccion: str) -> bool:
    """¿Es una dirección IPv4 de una red local? Una pública significa que quien llama está en Internet."""
    try:
        ip = ipaddress.IPv4Address(direccion)
    except ValueError:
        return False
    return any(ip in red for red in _REDES_PRIVADAS)


@dataclass(frozen=True)
class EnLaRed:
    """Una conexión a la puerta de la red local: quién llama y los nombres con los que se puede llamar a este Mac."""

    cliente: str
    nombres: frozenset[str]

    def host_admitido(self, host: str) -> bool:
        nombre, _, puerto = host.strip().lower().partition(":")
        return nombre in self.nombres and (not puerto or puerto.isascii() and puerto.isdigit() and len(puerto) <= 5)


@dataclass(frozen=True)
class Rechazo:
    codigo: int
    mensaje: str


def host_admitido(host: str) -> bool:
    return _HOST.fullmatch(host.strip()) is not None


def origen_admitido(origen: str) -> bool:
    origen = origen.strip()
    if _ORIGEN_LOCAL.fullmatch(origen):
        return True
    app = _ORIGEN_APP.fullmatch(origen)
    return app is not None and app[1].lower() not in _ESQUEMAS_WEB


def _tipo_admitido(ruta: str, tipo: str | None, con_origen: bool) -> bool:
    tipo = (tipo or "").split(";", 1)[0].strip().lower()
    if not tipo:
        return not con_origen
    if tipo == "multipart/form-data":
        return ruta.split("?", 1)[0].rstrip("/").endswith(_CON_FORMULARIO)
    return tipo == "application/json" or tipo.startswith("application/") and tipo.endswith("+json")


def revisar(metodo: str, ruta: str, cabeceras, en_la_red: EnLaRed | None = None) -> Rechazo | None:
    """Por qué no se atiende la petición, o None si se atiende. `cabeceras` es un `email.message.Message`."""
    if en_la_red and not es_privada(en_la_red.cliente):
        return Rechazo(403, idioma.texto("acceso_red_ajena"))
    hosts = cabeceras.get_all("Host", [])
    if len(hosts) != 1 or not (host_admitido(hosts[0]) or en_la_red and en_la_red.host_admitido(hosts[0])):
        return Rechazo(403, idioma.texto("acceso_host_red" if en_la_red else "acceso_host"))
    origenes = cabeceras.get_all("Origin", [])
    if len(origenes) > 1 or not all(map(origen_admitido, origenes)):
        return Rechazo(403, idioma.texto("acceso_origen"))
    if not origenes and "cross-site" in (x.strip().lower() for x in cabeceras.get_all("Sec-Fetch-Site", [])):
        return Rechazo(403, idioma.texto("acceso_origen"))
    if metodo in _CON_CUERPO:
        tipos = cabeceras.get_all("Content-Type", [])
        if len(tipos) > 1 or not _tipo_admitido(ruta, tipos[0] if tipos else None, bool(origenes)):
            return Rechazo(415, idioma.texto("acceso_tipo"))
    return None


def cabecera_entera(cabeceras: Message, nombre: str) -> str:
    """Todos los valores de una cabecera, separados por comas; vacío si falta. Al decidir dónde acaba un cuerpo, una repetida
    cuenta entera: quedarse con la primera dejaría parte del cuerpo sin leer."""
    return ", ".join(cabeceras.get_all(nombre, [])).strip(" \t")


def descartar_cuerpo(manejador) -> None:
    """Lee y tira el cuerpo de una petición rechazada, hasta un tope, para que el cliente vea la respuesta."""
    conexion = getattr(manejador, "connection", None)
    anterior = conexion.gettimeout() if conexion is not None else None
    try:
        largo = cabecera_entera(manejador.headers, "Content-Length") or "0"
        con_largo = not cabecera_entera(manejador.headers, "Transfer-Encoding") and largo.isascii() and largo.isdigit()
        # `int` se niega a leer miles de cifras: con las veinte primeras ya se sabe si pasa del tope.
        pendiente = min(int(largo.lstrip("0")[:20] or "0"), MAX_DESCARTE) if con_largo else MAX_DESCARTE
        plazo = PLAZO_DESCARTE_S if con_largo else PLAZO_DESCARTE_SIN_LARGO_S
        limite = time.monotonic() + PLAZO_DESCARTE_S
        leer = getattr(manejador.rfile, "read1", manejador.rfile.read)
        while pendiente > 0 and (queda := limite - time.monotonic()) > 0:
            if conexion is not None:
                conexion.settimeout(min(plazo, queda))
            trozo = leer(min(pendiente, 65536))
            if not trozo:
                break
            pendiente -= len(trozo)
    except OSError:
        pass
    finally:
        if conexion is not None:
            try:
                conexion.settimeout(anterior)
            except OSError:
                pass


class SoloEsteMac:
    """Se pone delante de `BaseHTTPRequestHandler`: rechaza lo ajeno antes de que llegue a ninguna ruta, con cualquier método."""

    def parse_request(self) -> bool:
        if not super().parse_request():
            return False
        if not isinstance(self.headers, Message):
            self.headers = Message()   # HTTP/0.9: una petición sin cabeceras
        rechazo = revisar(self.command, self.path, self.headers)
        if rechazo is None:
            return True
        self.rechazar(rechazo.codigo, rechazo.mensaje)
        return False

    def rechazar(self, codigo: int, mensaje: str) -> None:
        """Contesta por qué no se atiende la petición y cierra la conexión, que tiene el cuerpo sin leer o a medias."""
        self.close_connection = True
        descartar_cuerpo(self)
        cuerpo = json.dumps({"error": {"message": mensaje}}).encode()
        self.send_response(codigo)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(cuerpo)))
        self.send_header("Connection", "close")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(cuerpo)
