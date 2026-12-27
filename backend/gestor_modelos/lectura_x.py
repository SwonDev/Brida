"""Leer en X por medio de Brida: buscar, un perfil, lo último de alguien o una conversación con sus respuestas.

`x-leer --json-stdin`:
  {"version_contrato": 1, "accion": "buscar", "valor": "Blood compiler", "recientes": true, "limite": 20}
  - `accion` y `valor`: `buscar` y una consulta de hasta 300 caracteres (admite los operadores de X: `from:`, `since:`…);
    `perfil` o `publicaciones` y un usuario; `hilo` y el enlace o el número de una publicación.
  - `recientes`, solo al buscar: lo último (verdadero, si no se dice) o lo más destacado.
  - `limite`: cuántas publicaciones, de 1 a 100.

El servicio no entra en X. Deja un pedido en la carpeta `lecturas`, junto a lo guardado de X, y la app lo contesta con su
navegador y la sesión de la persona, de uno en uno y hasta 60 por hora (`BuzonLecturasX.swift`). Aquí no se ven cookies ni cuenta.

Salida: `estado`, `perfil`, `publicaciones` y `mensaje`, que dice qué pasó cuando no hay nada que enseñar. `estado` es «ok»;
«vacia», si X no enseña nada, que no es un fallo; o el código de `error`: `entrada`, `no_disponible` (Brida no está abierta),
`sin_sesion`, `ocupado`, `descanso`, `estructura`, `sin_respuesta`, `no_valida` o `error`.

Lo leído lo ha escrito otra gente: sale sin caracteres invisibles ni marcas de turno, recortado y como dato.

Las cuatro lecturas son las del canal de X de Agent-Reach (MIT, https://github.com/Panniantong/Agent-Reach), sin código suyo.
"""
from __future__ import annotations

import json
import logging
import os
import re
import stat
import time
import uuid

from . import busqueda_web, categorias_x, guardados_x, novedades, relojes, rutas, texto_ajeno

_log = logging.getLogger(__name__)

VERSION_CONTRATO = 1
ACCIONES = ("buscar", "perfil", "publicaciones", "hilo")
LIMITE, LIMITE_MAXIMO, MAX_VALOR = 20, 100, 300
# Brida recoge un pedido en menos de un segundo; si sigue ahí, no está abierta. Los pedidos esperan su turno.
RECOGIDA_S, ESPERA_S, SONDEO_S, CADUCIDAD_S = 6.0, 110.0, 0.1, 180.0
MAX_BYTES, MAX_ENLACES = 8 * 1024 * 1024, 10
CAMPOS = frozenset({"version_contrato", "accion", "valor", "recientes", "limite"})
# Con cualquiera de estos, otra lectura seguida acabaría igual o le quitaría el navegador a la persona.
PARAN = frozenset({"no_disponible", "sin_sesion", "ocupado", "descanso", "estructura"})
_FALLOS = PARAN | {"sin_respuesta", "no_valida", "error"}
CERRADA = "Para leer en X, abre Brida. Lee con tu cuenta, así que tienes que haber entrado en la sección X."
SIN_CONTESTAR = "Brida no ha terminado de leer en X. Vuelve a probar dentro de un momento."
MAL = "No se pudo leer en X. Vuelve a probar."


class ErrorEntrada(ValueError):
    """La entrada no cumple el contrato. El mensaje es nuestro, nunca el texto recibido."""


def carpeta() -> str:
    """Siempre en la cuenta de este Mac: en un disco externo o de red, macOS puede no respetar de quién es cada archivo."""
    return os.path.join(rutas.ESTADO_FIRMAS, "lecturas-x")


def hay_buzon() -> bool:
    """Si esta Brida sabe leer en X: crea la carpeta al abrirse. No dice si está abierta ahora. Solo vale la que es de la persona
    y nadie más puede abrir."""
    try:
        datos = os.lstat(carpeta())
    except OSError:
        return False
    return stat.S_ISDIR(datos.st_mode) and datos.st_uid == os.getuid() and not datos.st_mode & 0o077


# ── El buzón ───────────────────────────────────────────────────────────────────────────────────────────────
def _borrar(ruta: str) -> bool:
    try:
        os.unlink(ruta)
        return True
    except FileNotFoundError:
        return False


def _limpiar(sitio: str) -> None:
    """Las respuestas que nadie recogió porque quien las pidió ya no estaba."""
    with os.scandir(sitio) as archivos:
        for archivo in archivos:
            if re.fullmatch(r"respuesta-[0-9a-f-]{36}\.json", archivo.name) and archivo.is_file(follow_symlinks=False) \
                    and not relojes.reciente(archivo.stat(follow_symlinks=False).st_mtime, CADUCIDAD_S):
                _borrar(archivo.path)


def _recoger(ruta: str) -> bytes | None:
    """La respuesta, si ya está. Solo un archivo normal: un enlace no se sigue."""
    try:
        descriptor = os.open(ruta, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
    except FileNotFoundError:
        return None
    with os.fdopen(descriptor, "rb") as archivo:
        if not stat.S_ISREG(os.fstat(descriptor).st_mode):
            raise ValueError("respuesta")
        crudo = archivo.read(MAX_BYTES + 1)
    if len(crudo) > MAX_BYTES:
        raise ValueError("respuesta")
    return crudo


def _pedir(sitio: str, pedido: dict, espera_s: float) -> dict:
    """Lo que contesta Brida, tal cual. `no_disponible` si no lo recoge y `sin_respuesta` si no acaba a tiempo."""
    ident = str(uuid.uuid4())
    ida, vuelta = (os.path.join(sitio, f"{prefijo}-{ident}.json") for prefijo in ("pedido", "respuesta"))
    _limpiar(sitio)
    categorias_x.publicar(ida, pedido)
    empieza = time.monotonic()   # con el pedido ya a la vista: un disco lento no es Brida cerrada
    recogido = False
    try:
        while True:
            crudo = _recoger(vuelta)
            if crudo is not None:
                datos = json.loads(crudo)
                if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO or datos.get("id") != ident:
                    raise ValueError("respuesta")
                return datos
            pasado = time.monotonic() - empieza
            recogido = recogido or not os.path.lexists(ida)
            # Si al retirarlo ya no está, Brida lo ha cogido justo ahora.
            if not recogido and pasado >= RECOGIDA_S and _borrar(ida):
                return {"estado": "no_disponible", "mensaje": CERRADA}
            if pasado >= espera_s:
                return {"estado": "sin_respuesta", "mensaje": SIN_CONTESTAR}
            time.sleep(SONDEO_S)
    finally:
        _borrar(ida)
        _borrar(vuelta)


# ── Lo leído ───────────────────────────────────────────────────────────────────────────────────────────────
def _texto(valor: object, maximo: int) -> str | None:
    limpio = guardados_x._limpio(valor[:8 * maximo], maximo) if isinstance(valor, str) else None
    return texto_ajeno.sin_marcas_de_turno(limpio) if limpio else None


def _cifra(valor: object) -> int | None:
    return valor if isinstance(valor, int) and not isinstance(valor, bool) and valor >= 0 else None


def _enlaces(valor: object) -> list[str]:
    limpios = (busqueda_web._enlace(x) for x in guardados_x._textos(valor)[:MAX_ENLACES] if len(x) <= 1000)
    return [x for x in limpios if x]


def _usuario(valor: object) -> str | None:
    return valor.lstrip("@") if isinstance(valor, str) and novedades.RE_AUTOR.fullmatch(valor.lstrip("@")) else None


def _publicacion(cruda: dict) -> dict | None:
    enlace = cruda.get("enlace")
    numero = re.search(r"/status/(\d{1,25})$", enlace) if isinstance(enlace, str) and novedades.RE_ENLACE_X.fullmatch(enlace) else None
    if numero is None:
        return None
    cita = guardados_x._dict(cruda.get("cita"))
    citada = cita.get("url_canonica")
    return {
        "id": numero[1], "enlace": enlace, "autor": _usuario(cruda.get("autor")), "texto": _texto(cruda.get("texto"), guardados_x.MAX_TEXTO),
        "fecha": novedades._fecha(cruda.get("fecha")), **{c: _cifra(cruda.get(c)) for c in ("respuestas", "reposts", "me_gusta", "vistas")},
        "medios": _enlaces(cruda.get("medios")), "enlaces": _enlaces(cruda.get("enlaces")),
        "cita": {"usuario": _usuario(cita.get("usuario")), "enlace": citada, "texto": _texto(cita.get("texto"), 280)}
        if isinstance(citada, str) and novedades.RE_ENLACE_X.fullmatch(citada) else None}


def _perfil(crudo: object) -> dict | None:
    datos = guardados_x._dict(crudo)
    usuario = _usuario(datos.get("usuario"))
    if usuario is None:
        return None
    return {"usuario": usuario, **{campo: _texto(datos.get(campo), maximo) for campo, maximo in (
        ("nombre", 100), ("biografia", 1000), ("lugar", 100), ("alta", 100), ("siguiendo", 20), ("seguidores", 20))},
        **{campo: next(iter(_enlaces([datos.get(campo)])), None) for campo in ("enlace", "foto")}}


def leer(accion: str, valor: str, *, recientes: bool = True, limite: int = LIMITE, espera_s: float | None = None) -> dict:
    """`estado`, `mensaje`, `perfil` y `publicaciones`. Nunca lanza: lo que falla lo dice `estado`."""
    nada = {"perfil": None, "publicaciones": []}
    sitio = carpeta()
    if sitio is None or not hay_buzon():
        return {"estado": "no_disponible", "mensaje": CERRADA, **nada}
    try:
        crudo = _pedir(sitio, {"version_contrato": VERSION_CONTRATO, "accion": accion, "valor": valor, "recientes": recientes,
                               "limite": limite}, ESPERA_S if espera_s is None else espera_s)
    except (OSError, ValueError, RecursionError) as fallo:
        _log.warning("lectura de X: %s", type(fallo).__name__)
        return {"estado": "error", "mensaje": MAL, **nada}
    estado = crudo.get("estado")
    if estado not in ("ok", "vacia"):
        return {"estado": estado if estado in _FALLOS else "error", "mensaje": _texto(crudo.get("mensaje"), 300) or MAL, **nada}
    publicaciones = [p for p in map(_publicacion, guardados_x._lista(crudo.get("publicaciones"))) if p]
    return {"estado": estado, "mensaje": _texto(crudo.get("mensaje"), 300), "perfil": _perfil(crudo.get("perfil")),
            "publicaciones": publicaciones[:limite]}


# ── La orden ───────────────────────────────────────────────────────────────────────────────────────────────
def _valor(accion: str, crudo: object) -> str:
    """Lo que va a la app, que lo vuelve a comprobar antes de abrir ninguna dirección."""
    if not isinstance(crudo, str) or len(crudo) > MAX_VALOR:
        raise ErrorEntrada(f"«valor» debe ser un texto de hasta {MAX_VALOR} caracteres")
    limpio = " ".join(novedades.sin_controles(crudo).split())
    if accion == "buscar" and limpio:
        return limpio
    sitio = r"(?:https?://(?:www\.|mobile\.)?(?:x|twitter)\.com/)"
    if accion in ("perfil", "publicaciones"):
        usuario = re.fullmatch(rf"(?:{sitio}|@)?([A-Za-z0-9_]{{1,15}})/?", limpio, re.IGNORECASE)
        if usuario:
            return usuario[1]
        raise ErrorEntrada("«valor» debe ser un usuario de X, como @ejemplo")
    numero = re.fullmatch(rf"(?:{sitio}[A-Za-z0-9_]{{1,15}}(?:/web)?/status/)?(\d{{1,25}})(?:[/?#].*)?", limpio, re.IGNORECASE)
    if accion == "hilo" and numero:
        return numero[1]
    raise ErrorEntrada("«valor» debe ser el enlace de una publicación de X" if accion == "hilo" else "Escribe qué quieres buscar.")


def validar(entrada: object) -> dict:
    if not isinstance(entrada, dict) or entrada.get("version_contrato") != VERSION_CONTRATO:
        raise ErrorEntrada("versión de contrato no admitida")
    if set(entrada) - CAMPOS:
        raise ErrorEntrada("la entrada tiene campos desconocidos")
    if entrada.get("accion") not in ACCIONES:
        raise ErrorEntrada(f"«accion» debe ser una de estas: {', '.join(ACCIONES)}")
    recientes, limite = entrada.get("recientes"), entrada.get("limite")
    if not isinstance(recientes, (bool, type(None))):
        raise ErrorEntrada("«recientes» debe ser verdadero o falso")
    if limite is not None and (isinstance(limite, bool) or not isinstance(limite, int) or not 1 <= limite <= LIMITE_MAXIMO):
        raise ErrorEntrada(f"«limite» debe ser un entero de 1 a {LIMITE_MAXIMO}")
    return {"accion": entrada["accion"], "valor": _valor(entrada["accion"], entrada.get("valor")),
            "recientes": recientes is not False, "limite": limite or LIMITE}


def despachar(argv: list[str], entrada: object) -> dict:
    if argv != ["--json-stdin"]:
        return _respuesta({"estado": "orden", "mensaje": "uso: x-leer --json-stdin"})
    try:
        return _respuesta(leer(**validar(entrada)))
    except ErrorEntrada as error:
        return _respuesta({"estado": "entrada", "mensaje": str(error)})


def _respuesta(leido: dict) -> dict:
    estado, mensaje = leido["estado"], leido["mensaje"]
    return {"version_contrato": VERSION_CONTRATO, "estado": estado,
            "error": None if estado in ("ok", "vacia") else {"codigo": estado, "mensaje": mensaje},
            "mensaje": mensaje, "perfil": leido.get("perfil"), "publicaciones": leido.get("publicaciones", [])}
