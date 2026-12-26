"""Inventario, salud y propiedad de servicios externos.

Clasifica cada servicio como sano, presente, ausente o inaccesible y dice qué cabría hacer; la
reparación real (lanzador y espera tras arrancar) queda fuera de este módulo. La sonda es http solo
a loopback, sin proxy ni redirecciones, con tope de tiempo total; toda lectura de rutas va en un
hilo con plazo, así que una raíz de red colgada es inaccesible y nunca ausente; la propiedad se
prueba con un agente launchd de Brida o con el ejecutable bajo sus raíces, jamás con un campo.
"""

from __future__ import annotations

import errno
import http.client
import os
import plistlib
import socket
import threading
import time
import urllib.parse
from . import motores, rutas
from .almacenamiento_config import FALTA, INACCESIBLE, estado_ruta

SONDA, RUTA, SERVICIO, TOTAL, LANZAR, MAX_BYTES = 2.0, 2.0, 5.0, 12.0, 10.0, 4096
LOOPBACK = frozenset({"127.0.0.1", "localhost", "::1"})
TRANSPORTE = {
    getattr(errno, n)
    for n in (
        "EIO",
        "ETIMEDOUT",
        "EHOSTDOWN",
        "EHOSTUNREACH",
        "ENETDOWN",
        "ENETUNREACH",
        "ENETRESET",
        "ENOTCONN",
        "ECONNRESET",
        "ECONNABORTED",
        "ESTALE",
        "ENXIO",
    )
    if hasattr(errno, n)
}
COLGADOS: dict = {}  # clave → hilo que agotó su plazo: no se lanza otro igual en la pasada siguiente


def con_plazo(funcion, plazo: float, *args, clave=None):
    """`(terminó, valor, error)` con `plazo` segundos EN TOTAL: un syscall colgado solo lo corta un plazo."""
    clave = clave or (getattr(funcion, "__name__", "?"), args[0] if args and isinstance(args[0], str) else "")
    previo = COLGADOS.get(clave)
    if previo is not None and previo.is_alive():
        return False, None, None  # el hilo anterior sigue colgado: no se añade otro
    COLGADOS.pop(clave, None)
    caja: list = []

    def correr() -> None:
        try:
            caja.append((funcion(*args), None))
        except Exception as error:  # noqa: BLE001 — se informa al que llama; nunca se da por sano
            caja.append((None, error))

    hilo = threading.Thread(target=correr, daemon=True)
    hilo.start()
    hilo.join(max(plazo, 0.0))
    if hilo.is_alive():
        COLGADOS[clave] = hilo
        return False, None, None
    return (True, *caja[0]) if caja else (False, None, None)


def _fallo(error: Exception) -> str:
    """El transporte caído es inaccesible; cualquier otro fallo es que no responde."""
    if isinstance(error, (PermissionError, socket.timeout, TimeoutError)):
        return "inaccesible"
    return "inaccesible" if getattr(error, "errno", None) in TRANSPORTE else "sin_respuesta"


def _http(url: str, plazo: float) -> str:
    """GET http a loopback, sin proxy ni redirecciones; `sano` solo con 2xx (4xx/5xx no es salud)."""
    partes = urllib.parse.urlsplit(url)
    if partes.scheme != "http" or (partes.hostname or "").lower() not in LOOPBACK:
        return "sin_respuesta"  # fuera de loopback o esquema no http: no se sondea
    destino = (partes.path or "/") + ("?" + partes.query if partes.query else "")
    conexion = http.client.HTTPConnection(partes.hostname, partes.port or 80, timeout=plazo)
    try:
        conexion.request("GET", destino, headers={"Connection": "close"})
        respuesta = conexion.getresponse()
        respuesta.read(MAX_BYTES)  # tope de bytes: un cuerpo enorme no se descarga entero
        return "sano" if 200 <= respuesta.status < 300 else "sin_respuesta"
    except http.client.HTTPException:
        return "sin_respuesta"
    except (OSError, socket.timeout, TimeoutError) as error:
        return _fallo(error)
    finally:
        conexion.close()


def _unix(ruta: str, plazo: float) -> str:
    """Conecta de verdad: existir no es estar sano (socket huérfano o ausente → sin respuesta)."""
    cliente = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    cliente.settimeout(plazo)
    try:
        cliente.connect(ruta)
        return "sano"
    except (OSError, socket.timeout, TimeoutError) as error:
        return _fallo(error)
    finally:
        cliente.close()


def sonda_http(url: str, timeout: float = SONDA) -> str:
    """`sano`, `sin_respuesta` o `inaccesible`, con tope de tiempo total."""
    termino, valor, _ = con_plazo(_http, timeout, url, timeout)
    return valor if termino and valor else "inaccesible"


def conectar_socket(ruta: str, plazo: float = RUTA) -> str:
    termino, valor, _ = con_plazo(_unix, plazo, ruta, plazo)
    return valor if termino and valor else "inaccesible"


DEPS = {"sonda": sonda_http, "ruta": estado_ruta, "socket": conectar_socket, "agentes": None, "raices": None}


def _ruta(valor) -> str | None:
    return motores.ruta_registro(valor) if valor else None


def _servicio(spec: dict) -> dict:
    valor = spec.get("servicio")
    return valor if isinstance(valor, dict) else {}


def _dentro(ruta: str, raiz: str) -> bool:
    ruta, base = os.path.abspath(ruta), os.path.abspath(raiz)
    return ruta == base or ruta.startswith(base + os.sep)


def _con_estado(ruta: str, deps: dict) -> str:
    """Estado de una ruta con plazo: si el hilo no termina, es inaccesible y nunca falta."""
    termino, valor, error = con_plazo(deps["ruta"], RUTA, ruta)
    return valor[0] if termino and error is None and valor else INACCESIBLE


def _artefacto(spec: dict, deps: dict) -> str | None:
    declaradas = [r for r in (_ruta(spec.get("binario")), _ruta(spec.get("principal"))) if r]
    if not declaradas:
        return None
    vistos = [_con_estado(r, deps) for r in declaradas]
    if INACCESIBLE in vistos:
        return "inaccesible"
    return "ausente" if all(v == FALTA for v in vistos) else "presente"


def _salud(spec: dict, deps: dict) -> str:
    base = str(_servicio(spec).get("url") or "").rstrip("/")
    if base:
        salud = str(_servicio(spec).get("salud") or "/health")
        if "://" in salud or salud.startswith("//"):
            salud = "/health"  # una salud absoluta no puede cambiar de anfitrión
        return deps["sonda"](base + "/" + salud.lstrip("/"), SONDA)
    declarado = _servicio(spec).get("socket")
    if not declarado:
        return "sin_señal"
    ruta = os.path.expanduser(str(declarado))
    estado = _con_estado(ruta, deps)
    if estado == INACCESIBLE:
        return "inaccesible"
    return deps["socket"](ruta) if estado != FALTA else "sin_respuesta"


def _credencial_ok(spec: dict) -> bool:
    requisito = spec.get("credencial")
    if not requisito:
        return True
    if isinstance(requisito, dict):
        requisito = requisito.get("variable") or requisito.get("env")
    return bool(isinstance(requisito, str) and requisito and os.environ.get(requisito))


def _programa(plist: str) -> str | None:
    """Ejecutable que lanza un plist de launchd (`Program` o el primero de `ProgramArguments`)."""
    try:
        with open(plist, "rb") as fichero:
            datos = plistlib.load(fichero)
    except (OSError, ValueError, plistlib.InvalidFileException):
        return None
    argumentos = datos.get("ProgramArguments") or []
    programa = datos.get("Program") or (argumentos[0] if argumentos and isinstance(argumentos[0], str) else None)
    return os.path.abspath(os.path.expanduser(programa)) if isinstance(programa, str) else None


def propiedad(spec: dict, deps: dict | None = None) -> tuple[str, str]:
    """`("brida"|"externo", motivo)` con prueba estructural; un `propio: true` no acredita nada."""
    deps = {**DEPS, **(deps or {})}
    raices = (rutas.RUNTIMES_DEDICADOS, rutas.PRUEBA) if deps["raices"] is None else deps["raices"]
    ejecutable = _ruta(spec.get("binario")) or _ruta(spec.get("principal"))
    etiqueta = spec.get("etiqueta")
    if isinstance(etiqueta, str) and etiqueta:
        plist = os.path.join(deps["agentes"] or rutas.AGENTES, etiqueta + ".plist")
        programa = _programa(plist) if os.path.isfile(plist) else None
        if programa and ejecutable and programa == os.path.abspath(ejecutable):
            return "brida", f"su agente launchd ({etiqueta}) lanza ese ejecutable"
    if ejecutable and any(raiz and _dentro(ejecutable, str(raiz)) for raiz in raices):
        return "brida", "su ejecutable vive bajo una raíz de instalación de Brida"
    return "externo", "sin agente de Brida ni ejecutable bajo sus raíces"


def _clasificar(artefacto: str | None, salud: str) -> tuple[str, str]:
    if artefacto == "inaccesible" or salud == "inaccesible":
        return "inaccesible", "su raíz o su salud no responden; no se da por ausente"
    if salud == "sano":
        return "sano", "responde a su comprobación de salud"
    if artefacto == "ausente":  # Sin artefacto no hay servicio, responda o no
        return "ausente", "no se encuentra su artefacto y su salud no lo acredita"
    return "presente", (
        "su identidad existe pero no responde ahora"
        if artefacto
        else "no responde ahora y no hay artefacto que verificar"
    )


def estado_servicio(ident: str, spec: dict, deps: dict | None = None) -> dict:
    """Estado y límite de reparación de un servicio, con la propiedad comprobada estructuralmente."""
    deps = {**DEPS, **(deps or {})}
    estado, motivo = _clasificar(_artefacto(spec, deps), _salud(spec, deps))
    propietario, prueba = propiedad(spec, deps)
    puede = (
        propietario == "brida"
        and estado in ("ausente", "presente")
        and isinstance(spec.get("receta"), dict)
        and _credencial_ok(spec)
    )
    if propietario != "brida":
        arranque = _servicio(spec).get("arranque")
        instruccion = "Servicio externo: no lo gestiona Brida. " + (
            str(arranque) if arranque else "Ábrelo o instálalo con su propio mantenedor."
        )
    elif estado == "inaccesible":
        instruccion = "Brida lo posee, pero su raíz no responde: no se repara hasta que vuelva."
    else:
        instruccion = None if puede else "Brida lo posee pero no puede repararlo: falta receta o credencial."
    servicio = _servicio(spec)
    identidad = (
        _ruta(spec.get("principal"))
        or _ruta(spec.get("binario"))
        or servicio.get("url")
        or servicio.get("socket")
        or servicio.get("mcp")
    )
    return {
        "id": ident,
        "estado": estado,
        "motivo": motivo,
        "propietario": propietario,
        "propiedad": prueba,
        "puede_reparar": puede,
        "instruccion": instruccion,
        "identidad": (
            "~" + identidad[len(rutas.H) :] if isinstance(identidad, str) and _dentro(identidad, rutas.H) else identidad
        ),
    }


def plan_reparacion(estado: dict, spec: dict) -> dict:
    """Decisión: `ninguna`, `esperar` (inaccesible), `reparar` (propio con receta) o `instruccion`."""
    if estado["estado"] == "sano":
        return {"accion": "ninguna", "motivo": "el servicio ya está sano"}
    if estado["estado"] == "inaccesible":  # Nunca se repara sobre algo inaccesible
        return {"accion": "esperar", "motivo": "su raíz no responde: no se repara lo inaccesible"}
    if estado.get("puede_reparar"):
        return {"accion": "reparar", "motivo": "Brida lo posee y declara receta"}
    return {"accion": "instruccion", "motivo": estado.get("instruccion") or "no hay reparación segura"}


def reparar(ident: str, spec: dict, *, lanzar=None, deps: dict | None = None) -> dict:
    """Decisión de reparación; sin `lanzar` no ejecuta nada. La reparación real queda fuera de la unidad."""
    estado = estado_servicio(ident, spec, deps)
    plan = plan_reparacion(estado, spec)
    if plan["accion"] != "reparar" or lanzar is None:
        return {**plan, "ejecutado": False, "estado": estado["estado"]}
    termino, _, error = con_plazo(lanzar, LANZAR, ident, spec.get("receta") or {}, clave=("lanzar", ident))
    if not termino or error is not None:
        motivo = (
            "el lanzador no terminó dentro del plazo" if not termino else f"la receta falló: {type(error).__name__}"
        )
        return {
            "accion": "reparar",
            "ejecutado": True,
            "resultado": "fallo",
            "motivo": motivo,
            "estado": estado["estado"],
        }
    despues = estado_servicio(ident, spec, deps)
    return {
        "accion": "reparar",
        "ejecutado": True,
        "resultado": "reparado" if despues["estado"] == "sano" else "reparacion_fallida",
        "estado": despues["estado"],
    }


def _no_evaluado(ident: str, estado: str, motivo: str) -> dict:
    return {
        "id": ident,
        "estado": estado,
        "motivo": motivo,
        "propietario": "desconocido",
        "propiedad": None,
        "puede_reparar": False,
        "instruccion": None,
        "identidad": None,
    }


def inventariar(registro: dict | None = None, deps: dict | None = None, *, plazo_total: float = TOTAL) -> dict:
    """Inventario con plazo por servicio y global; una entrada malformada no tumba las demás."""
    deps = {**DEPS, **(deps or {})}
    reg = motores.registro() if registro is None else registro
    fin, servicios = time.monotonic() + plazo_total, []
    for ident, spec in sorted(reg.items() if isinstance(reg, dict) else ()):
        if not isinstance(spec, dict) or spec.get("gestion") != "servicio":
            continue
        restante = min(SERVICIO, fin - time.monotonic())
        if restante <= 0:
            servicios.append(_no_evaluado(ident, "desconocido", "se agotó el plazo global del inventario"))
            continue
        termino, valor, error = con_plazo(estado_servicio, restante, ident, spec, deps, clave=("servicio", ident))
        servicios.append(
            valor
            if termino and isinstance(valor, dict) and error is None
            else _no_evaluado(
                ident,
                "inaccesible" if termino else "desconocido",
                "no respondió dentro del plazo" if not termino else f"entrada no evaluable: {type(error).__name__}",
            )
        )
    resumen = {
        estado: sum(1 for s in servicios if s["estado"] == estado)
        for estado in ("sano", "presente", "ausente", "inaccesible", "desconocido")
    }
    resumen["brida"] = sum(1 for s in servicios if s["propietario"] == "brida")
    return {"version": 1, "capturado": time.time(), "servicios": servicios, "resumen": resumen}
