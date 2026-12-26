"""Retención por modelo: TTL de descarga, «mantener cargado» y precarga (comparativa con otras apps).

Sin entrada para un modelo, el comportamiento es EXACTAMENTE el de siempre:
- el gestor descarga su backend 30 s después de cerrarse la última sesión (300 s para clientes sin envoltorio);
- `modelos-control reposo` apaga un servicio dedicado tras 30 min quieto.

Solo cambia algo cuando el usuario lo activa desde la app o el menú (`modelos-control retencion …`):
- `ttl_s` sustituye esos plazos para ese modelo;
- `mantener` protege al modelo de la descarga por inactividad y de la expulsión automática por falta de memoria;
  una descarga manual sigue disponible y comprueba que no haya sesiones ni peticiones en curso;
- `precarga` («HH:MM») carga el modelo a esa hora. Está desactivada por defecto y solo actúa si no hay ningún modelo
  cargado ni nadie trabajando, de modo que nunca desplaza a otro.
"""
from __future__ import annotations

import json
import math
import os
import re
import sys
import time

from . import procesos, rutas, util

RUTA = rutas._p(os.path.expanduser("~/.config/modelos-locales/retencion.json"), "retencion.json")
TTL_MIN, TTL_MAX = 30, 7 * 86400
# Plazos del gestor cuando el usuario no ha cambiado nada para ese modelo.
GRACIA_S = 30
GRACIA_SIN_ENVOLTORIO_S = 300
REPOSO_SERVICIO_MIN = 30
# Lo que un agente puede tardar entre dos peticiones sin que otro modelo le quite el sitio al suyo.
RESERVA_S = GRACIA_SIN_ENVOLTORIO_S
POR_DEFECTO = {"gracia_s": GRACIA_S, "gracia_sin_envoltorio_s": GRACIA_SIN_ENVOLTORIO_S,
               "reposo_servicio_min": REPOSO_SERVICIO_MIN}


def leer() -> dict:
    try:
        with open(RUTA, encoding="utf-8") as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def de(ident: str) -> dict:
    """Ajustes válidos de un modelo ({} si no hay: comportamiento de siempre)."""
    e = leer().get(ident) or {}
    res = {}
    if isinstance(e.get("ttl_s"), int) and TTL_MIN <= e["ttl_s"] <= TTL_MAX:
        res["ttl_s"] = e["ttl_s"]
    if e.get("mantener") is True:
        res["mantener"] = True
    if isinstance(e.get("precarga"), str) and re.fullmatch(r"([01]\d|2[0-3]):[0-5]\d", e["precarga"]):
        res["precarga"] = e["precarga"]
    return res


def _ruta_uso(ident: str, marca: str) -> str | None:
    """Un archivo del uso de `ident`: `json`, las peticiones de cada proceso, que el reposo limpia al acabar los procesos;
    `ultimo` y `remoto`, dos marcas cuya fecha es la de su última petición y la de la última que llegó de otro equipo."""
    if not re.fullmatch(r"[a-z0-9][a-z0-9._-]{0,63}", ident or "") or ".." in ident:
        return None
    return rutas._p(os.path.expanduser(f"~/.config/modelos-locales/uso/{ident}.{marca}"), f"uso/{ident}.{marca}")


def fecha_de_uso(ruta: str) -> int | None:
    """Cuándo se tocó por última vez el archivo `ruta`, si es de fiar (`_fiable`)."""
    try:
        return _fiable(int(os.path.getmtime(ruta)))
    except OSError:
        return None


def _fiable(marca: int | None) -> int | None:
    """`marca`, o None si es del futuro: se escribió con el reloj adelantado y no dice cuándo fue, solo que fue antes de
    ponerlo en hora. Creerla dejaría a ese modelo como el recién usado hasta que la hora la alcanzase."""
    return marca if marca is not None and util.reciente(marca, math.inf) else None


def _fecha(ident: str, marca: str) -> int | None:
    ruta = _ruta_uso(ident, marca)
    return fecha_de_uso(ruta) if ruta else None


def _usos(ident: str) -> dict[str, dict]:
    """La última petición de cada proceso, vivo o no, que ha pedido `ident`."""
    ruta = _ruta_uso(ident, "json")
    if ruta is None:
        return {}
    try:
        with open(ruta, encoding="utf-8") as f:
            datos = json.load(f)
    except FileNotFoundError:
        return {}   # Sin registro todavía: un modelo sin uso no es una avería.
    except (OSError, ValueError) as fallo:
        anotar_uso_danado(ident, fallo)
        return {}
    return {pid: p for pid, p in datos.items() if isinstance(p, dict) and isinstance(p.get("ts"), int)
            and not isinstance(p.get("ts"), bool) and _fiable(p["ts"]) is not None} if isinstance(datos, dict) else {}


def ultimo_uso(ident: str) -> int | None:
    """Última petición registrada por el servidor, o None si no hay medida fiable."""
    marcas = [*(uso["ts"] for uso in _usos(ident).values()), _fecha(ident, "ultimo")]
    return max((m for m in marcas if m is not None), default=None)


def usado_o_encendido(ident: str, carga: dict | None) -> int:
    """Cuándo se usó `ident` por última vez o, si es después, cuándo se encendió, según su `carga` (`convivencia`): el
    que tenga menos es el que menos falta hace. 0 si no se sabe."""
    return max(ultimo_uso(ident) or 0, _fiable((carga or {}).get("desde")) or 0)


def es_el_mismo(pid: int, uso) -> bool:
    """Si el proceso `pid` es el que apuntó ese `uso`: tras reiniciar el Mac, su número puede ser de otro. Los registros
    de una versión anterior no lo dicen, y se dan por buenos."""
    inicio = uso.get("inicio") if isinstance(uso, dict) else None
    return inicio is None or procesos.inicio(pid) == inicio


def _clientes(ident: str) -> dict[str, int]:
    """La última petición de cada programa abierto que usa `ident` y la del otro equipo, que llega por un túnel."""
    clientes = {pid: uso["ts"] for pid, uso in _usos(ident).items()
                if pid.isdecimal() and procesos.vivo(int(pid)) and es_el_mismo(int(pid), uso)}
    remoto = _fecha(ident, "remoto")
    return clientes if remoto is None else {**clientes, "remoto": remoto}


def reservado(ident: str, entrante: str) -> bool:
    """Si un agente está usando `ident` aunque ahora no espere respuesta: entre dos peticiones ejecuta sus herramientas.

    Cuenta quien lo pidió hace poco y sigue abierto. Quien después pidió `entrante` cambió de modelo y ya no lo
    retiene; una sesión que lleva rato sin pedir nada, tampoco."""
    despues = _clientes(entrante)
    return any(util.reciente(ts, RESERVA_S) and ts > despues.get(quien, 0) for quien, ts in _clientes(ident).items())


def anotar_uso_danado(ident: str, fallo: Exception) -> None:
    """Anota por qué el registro de uso no se pudo leer: el motivo queda visible en el log y la
    medida se trata como desconocida, nunca como cero ni como medida válida."""
    linea = (f"[{time.strftime('%F %T')}] «{ident}»: su registro de uso no se pudo leer "
             f"({type(fallo).__name__}: {fallo}); se trata como sin medida")
    try:
        ruta = rutas.estado("retencion.log")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        # Una sola línea por modelo: si su registro dañado ya se anotó, no se repite.
        try:
            with open(ruta, encoding="utf-8") as f:
                ya_anotado = any(f"«{ident}»" in previa for previa in f)
        except FileNotFoundError:
            ya_anotado = False
        if ya_anotado:
            return
        with open(ruta, "a", encoding="utf-8") as f:
            f.write(linea + "\n")
    except OSError as aviso:
        # El aviso no puede tumbar la guardia: si el log no se puede escribir, se dice y se sigue.
        print(f"retención: no pude anotar el registro de uso dañado de «{ident}»: {aviso}", file=sys.stderr)


def efectivo(ident: str) -> dict:
    """Fila del contrato `uso`: lo que se aplicará a ese modelo y de dónde sale.

    `ttl_s`/`precarga` quedan en `None` cuando no hay cambio del usuario, para no
    confundir el plazo por defecto (30 s con envoltorio, 300 s sin él) con un
    ajuste propio del modelo. `mantener` siempre es booleano.
    """
    e = de(ident)
    return {"ttl_s": e.get("ttl_s"), "mantener": bool(e.get("mantener")),
            "precarga": e.get("precarga"), "origen": "usuario" if e else "defecto"}


def listado(ids) -> dict:
    """Retención de todos los modelos que el gestor conoce, en el orden recibido."""
    return {str(ident): efectivo(str(ident)) for ident in ids}


def cambiar(ident: str, ttl_s: int | None | str = "igual", mantener: bool | None = None,
            precarga: str | None | bool = "igual") -> dict:
    """Cambia los ajustes de un modelo. `ttl_s=None` o `precarga=None` los quitan; «igual», sin tocar."""
    if not re.fullmatch(r"[a-z0-9][a-z0-9._-]{0,63}", ident or "") or ".." in ident:
        raise ValueError("id de modelo no válido")
    d = leer()
    e = dict(d.get(ident) or {})
    if ttl_s != "igual":
        if ttl_s is None:
            e.pop("ttl_s", None)
        elif not isinstance(ttl_s, int) or not TTL_MIN <= ttl_s <= TTL_MAX:
            raise ValueError(f"el TTL va de {TTL_MIN} s a {TTL_MAX // 86400} días")
        else:
            e["ttl_s"] = ttl_s
    if mantener is not None:
        if mantener:
            e["mantener"] = True
        else:
            e.pop("mantener", None)
    if precarga != "igual":
        if precarga in (None, False):
            e.pop("precarga", None)
        elif not isinstance(precarga, str) or not re.fullmatch(r"([01]\d|2[0-3]):[0-5]\d", precarga):
            raise ValueError("la precarga va con la hora en formato HH:MM")
        else:
            e["precarga"] = precarga
    if e:
        d[ident] = e
    else:
        d.pop(ident, None)
    os.makedirs(os.path.dirname(RUTA), exist_ok=True)
    tmp = RUTA + ".tmp"
    with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as f:
        json.dump(d, f, ensure_ascii=False, indent=1)
    os.replace(tmp, RUTA)
    return de(ident)
