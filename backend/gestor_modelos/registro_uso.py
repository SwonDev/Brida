"""Con qué configuración se usa cada modelo y cómo le va: lo que Brida necesita para aprender.

Cada línea de `peticiones.jsonl` lleva la configuración con la que arrancó el modelo, cuántas peticiones atendía a la
vez, la memoria cableada al terminar y con qué otros modelos convivía. `cortes.jsonl` guarda las veces que no pudo:
se quedó sin memoria, no arrancó, la guardia lo rechazó o se cerró con error. Solo hay cifras, identificadores y
configuración, nunca texto de una conversación; los dos archivos son 0600 y tienen tope.
"""
from __future__ import annotations

import json
import os
import re
import time

from . import convivencia, procesos, rutas, util

SIN_MEMORIA, ARRANQUE_FALLIDO, CARGA_RECHAZADA, CAIDA = "sin_memoria", "arranque_fallido", "carga_rechazada", "caida"
TOPE, CONSERVA = 1024 ** 2, 512 * 1024
REPETIDO_S = 600   # un programa que insiste no son varios cortes
COLA_REGISTRO = 8192
_AGOTADA = re.compile(r"out of memory|outofmemory|insufficient memory|failed to allocate|cannot allocate memory"
                      r"|requires ~?\d+ ?mb gpu memory|only ~?\d+ ?mb available", re.I)

_ARRANQUE = re.compile(r"\n=== |\] sirviendo ")   # la cabecera de cada arranque: en el gestor y en un servicio


def _peticiones() -> str:
    return rutas.estado("peticiones.jsonl")


def _cortes() -> str:
    return rutas.estado("cortes.jsonl")


# ── Lo que se anota ──────────────────────────────────────────────────────────────────────────────────────────
def de_peticion(ident: str) -> dict:
    """Lo que el proxy añade a la línea de una petición de `ident`. Sin su carga apuntada, la configuración no se
    sabe y no se inventa."""
    vivas = convivencia.vivas()
    datos: dict = {"wired_gib": procesos.wired_gib()}
    if carga := vivas.get(ident):
        datos["configuracion"] = carga.get("configuracion")
        # La que está en marcha: la instalada puede ser ya otra, y este modelo sigue con la suya hasta que se vuelva a encender.
        if version := procesos.version_en_marcha(carga.get("pid")):
            datos["version"] = version
        if carga.get("cambio"):
            datos["ajustada"] = True
    datos["con"] = sorted(i for i in vivas if i != ident)
    return datos


def agotada(texto: str) -> bool:
    """Si un motor dice en `texto` que se quedó sin memoria."""
    return _AGOTADA.search(texto) is not None


def cola(ruta: str) -> str:
    """El final del registro de un motor, solo lo de su último arranque."""
    try:
        with open(ruta, "rb") as f:
            f.seek(max(0, os.path.getsize(ruta) - COLA_REGISTRO))
            return _ARRANQUE.split(f.read().decode("utf-8", "replace"))[-1]
    except OSError:
        return ""


def tipo_de_fallo(registro: str) -> str:
    """Por qué no arrancó un motor, según el final de su `registro`."""
    return SIN_MEMORIA if agotada(cola(registro)) else ARRANQUE_FALLIDO


def anotar_corte(ident: str, tipo: str, configuracion: dict | None, *, ahora: float | None = None) -> bool:
    """Apunta un corte de `ident`. El mismo, repetido en diez minutos, cuenta una vez."""
    ahora = time.time() if ahora is None else ahora
    ruta = _cortes()
    with util.cerrojo(ruta + ".lock"):
        previos = _lineas(ruta)
        if any(p.get("modelo") == ident and p.get("tipo") == tipo and p.get("configuracion") == configuracion
               and util.reciente(p.get("ts"), REPETIDO_S, ahora) for p in previos[-50:]):
            return False
        entrada = {"ts": int(ahora), "modelo": ident, "tipo": tipo, "configuracion": configuracion,
                   "con": sorted(i for i in convivencia.vivas() if i != ident), "wired_gib": procesos.wired_gib()}
        if os.path.exists(ruta) and os.path.getsize(ruta) > TOPE:
            with open(ruta, "rb") as f:
                f.seek(-CONSERVA, os.SEEK_END)
                resto = f.read()
            with os.fdopen(os.open(ruta + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as f:
                f.write(resto[resto.find(b"\n") + 1:])
            os.replace(ruta + ".tmp", ruta)
        util.anexar_jsonl(ruta, entrada)
    return True


# ── Lo que se lee ────────────────────────────────────────────────────────────────────────────────────────────
def _lineas(ruta: str, desde: float = 0.0) -> list[dict]:
    salida = []
    try:
        with open(ruta, encoding="utf-8", errors="replace") as f:
            for linea in f:
                try:
                    e = json.loads(linea)
                except ValueError:
                    continue
                if isinstance(e, dict) and isinstance(e.get("ts"), (int, float)) and e["ts"] >= desde:
                    salida.append(e)
    except OSError:
        return []
    return salida


def peticiones(desde: float) -> list[dict]:
    return _lineas(_peticiones(), desde)


def cortes(desde: float) -> list[dict]:
    return _lineas(_cortes(), desde)


def _mediana(valores: list):
    valores = sorted(v for v in valores if isinstance(v, (int, float)))
    return valores[len(valores) // 2] if valores else None


def agregados(peticiones: list[dict], cortes: list[dict]) -> list[dict]:
    """Una fila por modelo, motor y configuración. Las peticiones sin configuración (de antes de que se guardara, o
    de un modelo que no cargó Brida) forman su propia fila, con `configuracion` a None: se ven, pero no enseñan."""
    grupos: dict = {}

    def grupo(e: dict) -> dict:
        configuracion = e.get("configuracion") if isinstance(e.get("configuracion"), dict) else None
        motor = (configuracion or {}).get("motor") or e.get("motor")
        clave = (str(e.get("modelo")), str(motor), json.dumps(configuracion, sort_keys=True))
        return grupos.setdefault(clave, {"modelo": e.get("modelo"), "motor": motor, "configuracion": configuracion,
                                         "peticiones": [], "cortes": {}})
    for e in peticiones:
        grupo(e)["peticiones"].append(e)
    for e in cortes:
        cuenta = grupo(e)["cortes"]
        cuenta[str(e.get("tipo"))] = cuenta.get(str(e.get("tipo")), 0) + 1
    filas = []
    for g in (grupos[c] for c in sorted(grupos)):
        es = g["peticiones"]
        cableada = [e["wired_gib"] for e in es if isinstance(e.get("wired_gib"), (int, float))]
        a_la_vez = [e["simultaneas"] for e in es if isinstance(e.get("simultaneas"), int)]
        filas.append({**g, "peticiones": len(es), "simultaneas_max": max(a_la_vez, default=None),
                      "ttft_p50_s": _mediana([e.get("ttft_s") for e in es]),
                      "decode_tok_s_p50": _mediana([e.get("decode_tok_s") for e in es]),
                      "wired_pico_gib": max(cableada, default=None),
                      "con": sorted({c for e in es for c in e.get("con") or []})})
    return filas
