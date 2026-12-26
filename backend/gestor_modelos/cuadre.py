"""Comprueba que Brida dice lo mismo de lo mismo en todos sus sitios.

Cada pantalla lee su propia orden. Aquí se piden a la vez las que comparten datos, con la misma orden que usa la app, y se
comparan las cifras que tienen que coincidir: la memoria para modelos, la que está en uso, qué hay encendido, cuánto ocupa,
su contexto y lo que tienen cargado otros programas. También se cruzan con una lectura propia del sistema y con lo que
cuenta la barra de menús, que mira el Mac por su cuenta.

Una diferencia solo cuenta si sale en dos lecturas seguidas: entre una orden y otra puede encenderse un modelo.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import time
from collections.abc import Callable, Iterator
from concurrent.futures import ThreadPoolExecutor
from itertools import combinations

from . import cantidades, idioma, procesos, rutas, util

ORDENES = ("estado-app", "capacidad", "perfil-rendimiento", "uso")
PLAZO_S = 60
ENTRE_LECTURAS_S = 3.0
BARRA_RECIENTE_S = 20   # la barra apunta lo que cuenta cada minuto; una lectura anterior puede ser de otro momento
DE_LA_BARRA = "memoria_de_modelos"
_DE_2001 = 978307200   # las fechas de Swift cuentan desde 2001
# Lo que puede moverse la memoria de un proceso o del Mac entero mientras contestan las órdenes.
HOLGURA_MODELO_GIB, HOLGURA_MAC_GIB = 1.5, 4.0
REDONDEO = 0.11   # dos cifras con un decimal que salen de la misma cuenta

Lecturas = dict[str, dict]
# (qué se compara, {sitio: cifra}, cuánto pueden separarse)
Cuenta = tuple[str, dict[str, object], float]


def leer(orden: str) -> dict:
    """Lo que contesta esa orden, como la lee la app; vacío si no contesta."""
    try:
        r = subprocess.run([sys.executable, rutas.orden_propia("modelos-control"), *orden.split(), "--json"], capture_output=True,
                           text=True, timeout=PLAZO_S)
        datos = json.loads(r.stdout)
    except (OSError, subprocess.SubprocessError, ValueError):
        return {}
    return datos if isinstance(datos, dict) and not datos.get("error") else {}


def lecturas(pedir: Callable[[str], dict] = leer) -> Lecturas:
    with ThreadPoolExecutor(len(ORDENES)) as hilos:
        return dict(zip(ORDENES, hilos.map(pedir, ORDENES), strict=True))


def de_la_barra(ahora: float | None = None) -> float | None:
    """Lo que la barra de menús acaba de contar que ocupan los modelos. Lo cuenta por su cuenta, sin preguntar al servicio."""
    historial = util.leer_json(os.path.expanduser("~/.config/brida/memoria-barra.json"), [])
    ultima = historial[-1] if isinstance(historial, list) and historial and isinstance(historial[-1], dict) else {}
    fecha, gib = ultima.get("fecha"), ultima.get("gib")
    if not isinstance(fecha, (int, float)) or not isinstance(gib, (int, float)):
        return None
    return gib if util.reciente(fecha + _DE_2001, BARRA_RECIENTE_S, time.time() if ahora is None else ahora) else None


def _suma(filas: list[dict] | None, campo: str) -> float | None:
    return None if filas is None else sum(float(f.get(campo) or 0) for f in filas)


def cuentas(leido: Lecturas, *, del_sistema: float | None, barra: float | None = None) -> Iterator[Cuenta]:
    """Las cifras que tienen que coincidir. `None` es un sitio que no lo sabe: no se compara, y nunca vale por un cero."""
    app, capacidad, rendimiento = (leido.get(o) or {} for o in ("estado-app", "capacidad", "perfil-rendimiento"))
    memoria, convivencia = capacidad.get("memoria") or {}, rendimiento.get("convivencia") or {}
    activo = next((p for p in rendimiento.get("perfiles") or [] if p.get("id") == rendimiento.get("activo")), {})
    yield "memoria_para_modelos", {"capacidad": memoria.get("para_modelos_gib"), "rendimiento": activo.get("presupuesto_gib"),
                                   "convivencia": convivencia.get("presupuesto_gib")}, REDONDEO
    # Con otro uso de la memoria puede quedar menos que lo que falta por repartir, pero nunca más.
    quedan, suma = memoria.get("quedan_para_modelos_gib"), convivencia.get("suma_gib")
    if quedan is not None and suma is not None and (por_repartir := convivencia["presupuesto_gib"] - suma) < quedan:
        yield "memoria_que_queda", {"capacidad": quedan, "convivencia": round(por_repartir, 1)}, HOLGURA_MODELO_GIB
    yield "memoria_del_mac", {"estado": app.get("ram_total_gib"), "capacidad": memoria.get("total_gib"),
                              "rendimiento": rendimiento.get("ram_gib")}, REDONDEO
    yield "memoria_en_uso", {"estado": app.get("memoria_usada_gib"), "capacidad": memoria.get("usada_gib"),
                             "sistema": del_sistema}, HOLGURA_MAC_GIB
    ajenos = app.get("otros_programas"), convivencia.get("otros_programas")
    yield "otros_programas", {"estado": _suma(ajenos[0], "ram_gib"), "convivencia": _suma(ajenos[1], "ram_gib")}, HOLGURA_MODELO_GIB

    de_app = {m["id"]: m for m in app.get("modelos") or [] if m.get("id")}
    de_capacidad = {m["id"]: m for m in capacidad.get("modelos") or [] if m.get("id")}
    for ident in sorted(de_app.keys() & de_capacidad.keys()):
        uno, otro = de_app[ident], de_capacidad[ident]
        yield f"encendido:{ident}", {"estado": int(bool(uno.get("activo"))), "capacidad": int(bool(otro.get("cargado")))}, 0
        yield f"memoria:{ident}", {"estado": uno.get("ram_gib"), "capacidad": otro.get("huella_gib")}, HOLGURA_MODELO_GIB
        yield f"contexto:{ident}", {"estado": uno.get("contexto"), "capacidad": otro.get("contexto_configurado")}, 0

    en_marcha = _suma([m for m in de_app.values() if m.get("activo")], "ram_gib")
    if app and all(m.get("ram_gib") is not None for m in de_app.values() if m.get("activo")):
        servicios = [m for m in app.get("modelos_servicio") or [] if m.get("activo") and m.get("id") not in de_app]
        yield DE_LA_BARRA, {"barra": barra, "estado": en_marcha + (_suma(ajenos[0], "ram_gib") or 0)
                                     + (_suma(servicios, "memoria_gib") or 0)}, HOLGURA_MODELO_GIB
    # Los modelos no pueden ocupar más que todo lo que está en uso.
    if app.get("memoria_usada_gib") is not None and en_marcha is not None:
        de_todos = en_marcha + (_suma(ajenos[0], "ram_gib") or 0)
        if de_todos > app["memoria_usada_gib"]:
            yield "modelos_y_mac", {"modelos": de_todos, "estado": app["memoria_usada_gib"]}, HOLGURA_MAC_GIB

    filas = (leido.get("uso") or {}).get("filas")
    for fila in filas or []:   # la velocidad enseñada es la que sale de sus propios tiempos
        tiempos = fila.get("tiempos") or {}
        if (tiempos.get("decode_s") or 0) > 0 and fila.get("decode_tok_s") is not None:
            propia = tiempos["decode_tokens"] / tiempos["decode_s"]
            yield (f"velocidad:{fila.get('modelo')}", {"fila": fila["decode_tok_s"], "tiempos": round(propia, 3)},
                   max(0.1, propia * 0.01))


def diferencias(leido: Lecturas, *, del_sistema: float | None = None, barra: float | None = None) -> dict[str, dict[str, object]]:
    """{qué: {sitio: cifra}} de lo que no coincide."""
    salida = {}
    for que, cifras, holgura in cuentas(leido, del_sistema=del_sistema, barra=barra):
        sabidas = {donde: v for donde, v in cifras.items() if isinstance(v, (int, float))}
        if any(abs(a - b) > holgura for a, b in combinations(sabidas.values(), 2)):
            salida[que] = sabidas
    return salida


def comprobar(pedir: Callable[[str], dict] = leer, *, previo: dict | None = None, dormir: Callable[[float], None] = time.sleep,
              sistema: Callable[[], float | None] = procesos.memoria_usada_gib,
              barra: Callable[[], float | None] = de_la_barra) -> dict:
    """El resultado, con lo que no coincide en dos lecturas seguidas. `sin_leer` dice qué órdenes no contestaron: con ellas
    no se puede afirmar que todo cuadra.

    La barra apunta una vez por minuto y puede ir por detrás de un modelo que se acaba de apagar: lo suyo solo cuenta si ya
    pasaba en la comprobación anterior (`previo`)."""
    leido = lecturas(pedir)
    distintas = diferencias(leido, del_sistema=sistema(), barra=barra())
    if distintas:
        dormir(ENTRE_LECTURAS_S)
        leido = lecturas(pedir)
        segunda = diferencias(leido, del_sistema=sistema(), barra=barra())
        distintas = {que: segunda[que] for que in distintas if que in segunda}
    por_confirmar = [que for que in distintas if que == DE_LA_BARRA]
    if por_confirmar and DE_LA_BARRA not in ((previo or {}).get("por_confirmar") or []):
        del distintas[DE_LA_BARRA]
    sin_leer = [o for o in ORDENES if not leido.get(o)]
    return {"version_contrato": 1, "capturado": int(time.time()), "error": None,
            "estado": "distinto" if distintas else "sin_leer" if sin_leer else "cuadra", "sin_leer": sin_leer,
            "por_confirmar": por_confirmar,
            "diferencias": [{"que": que, "cifras": cifras} for que, cifras in distintas.items()]}


def aviso(resultado: dict) -> str | None:
    """Lo que se le dice a la persona; `None` si no hay nada que decir."""
    from . import estado
    if resultado["estado"] != "distinto":
        return None
    primera = resultado["diferencias"][0]
    que, _, modelo = primera["que"].partition(":")
    if que == "encendido":
        return idioma.texto("cifras_encendido", modelo=estado.nombre_visible(modelo) or modelo)
    cifras = sorted({round(float(v), 1) for v in primera["cifras"].values()})
    una, otra = (cantidades.cifra(c, idioma.resolver()) for c in (cifras[0], cifras[-1]))
    dicho = idioma.texto(f"cuadre_{que}")
    if modelo:
        return idioma.texto("cifras_distintas_modelo", que=dicho, modelo=estado.nombre_visible(modelo) or modelo, una=una, otra=otra)
    return idioma.texto("cifras_distintas", que=dicho, una=una, otra=otra)
