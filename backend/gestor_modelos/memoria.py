"""Memoria de cada modelo según el contexto, medida y en vivo, y `capacidad --json`.

Modelo de memoria por modelo y motor: `memoria(ctx) = base_gib + ctx · kv_kib_por_token / 1024² + pico_generacion_gib`.
- **Medido** (`estado/memoria-modelos.json`, 0600): puntos `{contexto, huella_gib, pico_gib}` de cargas reales (la
  calibración de `memoria calibrar` y cada carga del gestor). Con dos o más contextos distintos se ajusta una recta
  (base y KV por token) y el pico es el mayor exceso visto durante una generación. Solo se usa como «medido» con dos
  puntos y un pico: estimar de menos es lo peligroso.
- **Estimado** (la fórmula de la guardia de siempre, unificada): `pesos + 1,5 + 5 %·pesos` de base, la KV del catálogo
  y un pico de `máx(0,5; 3 %·pesos)`. Si la guardia ya midió el modelo una vez (`wired-medido.json`), ese punto sube
  la base para que el estimado nunca quede por debajo de lo visto.

La huella es la del PROCESO del servidor (`ri_phys_footprint`, con Metal): no la contamina lo que hagan otros modelos.
Los techos son los de la guardia (memoria cableada del sistema): 16/24 y 19,5/24 de la RAM.

El pico de generación es solo lo que el consumo observado NO explica ya `base + ctx·KV`: en motores que asignan la KV
al primer prompt, el «exceso» de una carga perezosa es la propia KV y no se suma dos veces. La guardia de generación
usa la memoria disponible real de `vm_stat` y descuenta el crecimiento de los chats cargados, no el modelo entero que
ya ocupa (ver `disponible_para_generar`).
"""
from __future__ import annotations

import contextlib
import itertools
import json
import os
import re
import time
import urllib.request
from collections.abc import Callable, Iterable

from . import cantidades, procesos, registro_puertos, rutas, util

VERSION_CONTRATO = 1
ARCHIVO = "memoria-modelos.json"
ESCALERA = (4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288, 1048576)
RESERVA_SISTEMA_GIB = 8.0
RESERVAS_PRESION_GIB = {1: 8.0, 2: 12.0, 4: 20.0}
RAM_CON_RESERVA_ENTERA_GIB = 40      # por debajo, la misma proporción: 8 GiB fijos dejarían sin nada a un Mac de 16
ANDAMIAJE_FIJO_GIB, ANDAMIAJE_PESOS = 1.5, 0.05      # los de la guardia de mcode-servidor
PICO_MIN_GIB, PICO_PESOS = 0.5, 0.03
MAX_PUNTOS = 40
MAX_COMBINACIONES = 200
MODALIDADES = ("imagen", "video", "audio_voz", "musica", "3d")


def _ruta() -> str:
    return rutas.estado(ARCHIVO)


def _leer() -> dict:
    d = util.leer_json(_ruta(), {}) or {}
    return d if isinstance(d, dict) else {}


def catalogo() -> dict:
    cat = util.leer_json(rutas.CATALOGO, {}) or {}
    cat = cat.get("modelos", cat) if isinstance(cat, dict) else {}
    return registro_puertos.con_puertos_vigentes({k: v for k, v in cat.items() if isinstance(v, dict)})


def _f(v) -> float | None:
    return float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def margen_sistema_gib(presion: int | None, ram_gib: float | None = None, perfil: str | None = None) -> float:
    """Lo que se deja sin modelos para las apps: 8 GiB en normal, 12 en aviso y 20 en crítica desde 40 GB de memoria, y su
    parte proporcional en un Mac más pequeño. El perfil de rendimiento (el activo, si no se dice otro) deja más o menos."""
    from . import perfil_rendimiento
    ram = ram_gib if ram_gib is not None else procesos.ram_total_gib() or RAM_CON_RESERVA_ENTERA_GIB
    base = RESERVAS_PRESION_GIB.get(presion, 8.0 if presion is None else 12.0)
    try:
        extra = perfil_rendimiento.RESERVA_EXTRA_GIB[perfil or perfil_rendimiento.activo()]
    except (OSError, ValueError, KeyError):   # estado ilegible: la base sigue en pie
        extra = 0.0
    return (base + extra) * min(1.0, ram / RAM_CON_RESERVA_ENTERA_GIB)


def presupuesto_gib(ram_gib: float | None = None, perfil: str | None = None) -> float:
    """Lo que caben los modelos de este Mac entre todos, en GiB. Es la única cuenta: la usan lo que se enseña, el reparto
    entre los que conviven, el contexto automático y las recomendaciones.

    Sale del techo de la memoria fijada (`hardware.techos`: el seguro para macOS o el de la gráfica, el menor), menos lo que
    el sistema ya tiene fijado sin modelos y lo que se deja a las apps con ese perfil. No depende de lo que haya abierto: lo
    que ocupan los modelos cargados, también los ajenos, se le resta aparte."""
    from . import hardware
    hw = hardware.perfil()
    ram = float(hw.get("ram_gib") or 0) if ram_gib is None else ram_gib
    reposo = float(hw.get("wired_reposo_gib") or 0)
    techo, _ = hardware.techos(ram, hardware.tope_gpu_gib(hw), reposo)
    return max(0.0, techo - reposo - margen_sistema_gib(1, ram, perfil))


def perfil_para_modelos(perfil: dict | None = None) -> dict:
    """El perfil de este Mac con el techo ya sin lo que se deja a las apps: con él, «cabe» quiere decir lo mismo en el
    catálogo, en una ficha y en el plan de descarga que en `presupuesto_gib`, y no cambia con la presión del momento."""
    from . import hardware
    perfil = dict(hardware.perfil() if perfil is None else perfil)
    techo = perfil.get("techo_wired_gib")
    if isinstance(techo, (int, float)):
        perfil["techo_wired_gib"] = max(0.0, float(techo) - margen_sistema_gib(1, perfil.get("ram_gib")))
        perfil["techo_guardia_gib"] = float(techo)   # con el que se enciende un modelo solo: por encima del otro, va justo
    return perfil


# ── Modelo de memoria ─────────────────────────────────────────────────────────────────────────────────────────
def estimado(spec: dict, medida_previa_gib: float | None = None) -> dict:
    """La estimación de siempre (la de la guardia), con el pico de generación aparte."""
    pesos = _f(spec.get("pesos_gib"))
    kv = _f(spec.get("kv_kib_por_token")) or 32.0
    if pesos is None:
        return {"fuente": "desconocido", "base_gib": None, "kv_kib_por_token": kv, "pico_generacion_gib": None,
                "puntos": 0, "calibrado": None}
    base = pesos + ANDAMIAJE_FIJO_GIB + ANDAMIAJE_PESOS * pesos
    pico = max(PICO_MIN_GIB, PICO_PESOS * pesos)
    fuente = "estimado"
    ctx = int(spec.get("contexto") or 32768)
    if medida_previa_gib and medida_previa_gib > base + ctx * kv / 1048576:
        # La guardia midió este modelo (delta de memoria cableada de una carga a su contexto): no quedar por debajo.
        base = medida_previa_gib - ctx * kv / 1048576
        fuente = "estimado con una medida previa"
    return {"fuente": fuente, "base_gib": round(base, 3), "kv_kib_por_token": kv, "pico_generacion_gib": round(pico, 3),
            "puntos": 0, "calibrado": None}


# Motores que limitan su memoria por sí mismos y el campo de la spec que fija ese límite.
CAMPO_TOPE = {"splash": "max_memoria", "omlx": "guardia_gb"}
TOPE_SIN_COMPARTIR = frozenset({"omlx"})   # cada petición ocupa su contexto dentro del tope; en Splash lo comparten
SPLASH_DEFECTO = "40G"            # lo que recibe Splash si la spec no dice nada
_TAMANO = re.compile(r"([0-9]+(?:\.[0-9]+)?)([KMG])(?:I?B)?")
_GIB_POR_UNIDAD = {"K": 1 / 1048576, "M": 1 / 1024, "G": 1.0}


def tamano_gib(valor) -> float | None:
    """Los GiB de un tamaño como lo lee Splash («64G», «2.5g», «900M»); None si es «auto» o no se entiende."""
    m = _TAMANO.fullmatch(str(valor).strip().upper())
    return float(m[1]) * _GIB_POR_UNIDAD[m[2]] if m else None


def tope_propio_gib(spec: dict, ram_gib: float) -> float | None:
    """El límite de memoria que el motor de `spec` se pone a sí mismo; None si no tiene o es automático."""
    motor = spec.get("motor")
    if motor == "splash":
        return tamano_gib(spec.get("max_memoria") or SPLASH_DEFECTO)
    if motor == "omlx":
        if spec.get("guardia_gb"):
            return float(int(spec["guardia_gb"]))
        return float(int(max(16, min(ram_gib * 0.75, float(spec.get("pesos_gib") or 16) * 1.5 + 76))))
    return None


def peticiones(spec: dict) -> int:
    """Cuántas peticiones atiende a la vez."""
    return max(1, int(spec.get("parallel_slots") or 1))


def spec_total(spec: dict) -> dict:
    """La spec con el contexto de todas sus peticiones, que es el que ocupa la caché KV del modelo cargado. En oMLX cada
    petición ocupa siempre el suyo."""
    contexto = int(spec.get("contexto") or 0)
    if spec.get("perfil_aplicado") or spec.get("contexto_por_peticion") or spec.get("motor") in TOPE_SIN_COMPARTIR:
        contexto *= peticiones(spec)
    return {**spec, "contexto": contexto, "perfil_aplicado": False, "contexto_por_peticion": False}


def dentro_del_tope(spec: dict) -> dict:
    """La spec con el contexto que tiene que caber dentro del tope propio de su motor: en oMLX, el de todas sus
    peticiones; en Splash basta con el de una, porque las demás comparten el tope."""
    return spec_total(spec) if spec.get("motor") in TOPE_SIN_COMPARTIR else spec


def ajustar(puntos: list[dict]) -> dict | None:
    """Recta por mínimos cuadrados de la huella tras cargar frente al contexto, y el pico de generación que la
    recta no explica (nunca por debajo de lo observado). None si no hay dos contextos distintos y un pico."""
    xs = [(int(p["contexto"]), float(p["huella_gib"])) for p in puntos
          if isinstance(p.get("contexto"), int) and _f(p.get("huella_gib")) is not None]
    picos = [float(p["pico_gib"]) for p in puntos if _f(p.get("pico_gib")) is not None]
    if len({x for x, _ in xs}) < 2 or not picos:
        return None
    n = len(xs)
    mx, my = sum(x for x, _ in xs) / n, sum(y for _, y in xs) / n
    sxx = sum((x - mx) ** 2 for x, _ in xs)
    pendiente = sum((x - mx) * (y - my) for x, y in xs) / sxx if sxx else 0.0
    pendiente = max(pendiente, 0.0)
    base = my - pendiente * mx
    # La recta no puede quedar por debajo de ningún punto medido: se sube la base lo que haga falta.
    base += max(0.0, max(y - (base + pendiente * x) for x, y in xs))
    # El pico solo es lo que el consumo observado NO explica ya la recta (base + KV al contexto). En motores que
    # asignan la KV al primer prompt, el «exceso» de una carga perezosa es la propia KV: sumarla otra vez inflaba
    # la previsión (Inkling: 126,4 GiB para un máximo real de 78,4). Nunca se queda por debajo de lo observado.
    exceso = max((float(p["huella_gib"]) + (float(p["pico_gib"]) if _f(p.get("pico_gib")) is not None else 0.0))
                 - (base + pendiente * int(p["contexto"]))
                 for p in puntos
                 if isinstance(p.get("contexto"), int) and _f(p.get("huella_gib")) is not None)
    return {"fuente": "medido", "base_gib": round(base, 3), "kv_kib_por_token": round(pendiente * 1048576, 2),
            "pico_generacion_gib": round(max(0.0, exceso), 3), "puntos": len(puntos)}


def modelo(ident: str, spec: dict | None = None, motor: str | None = None, *, datos: dict | None = None,
           previas: dict | None = None) -> dict:
    """El modelo de memoria de `ident` con su motor elegido: medido si hay datos suficientes; si no, estimado."""
    spec = spec if spec is not None else (catalogo().get(ident) or {})
    motor = motor or spec.get("motor_elegido") or spec.get("motor")
    registro = ((datos if datos is not None else _leer()).get(ident) or {}).get(str(motor)) or {}
    puntos = registro.get("puntos") or []
    medido = ajustar(puntos)
    if medido:
        return {**medido, "motor": motor, "calibrado": registro.get("actualizado"),
                "kv_tipo": spec.get("cache_type_k") or "f16"}
    if previas is None:
        previas = util.leer_json(rutas.ruta_compartida("wired-medido.json"), {}) or {}
    previa = _f(previas.get(ident)) if spec.get("medir", True) else None
    est = {**estimado(spec, previa), "motor": motor, "kv_tipo": spec.get("cache_type_k") or "f16",
           "puntos": len(puntos)}
    validos = [p for p in puntos if isinstance(p.get("contexto"), int) and _f(p.get("huella_gib")) is not None]
    if validos and est.get("base_gib") is not None:
        # Medido en un solo contexto: la KV por token sigue siendo la estimada, pero la base sube hasta lo medido y
        # el pico es solo lo que base + KV no explican (nunca menos que el estimado).
        kv = est["kv_kib_por_token"]
        base = max(est["base_gib"], max(float(p["huella_gib"]) - p["contexto"] * kv / 1048576 for p in validos))
        # Igual que en `ajustar`: el pico es solo lo que supera a base + KV al contexto; una carga perezosa no
        # convierte la KV en un segundo pico. La previsión nunca queda por debajo del mayor consumo observado.
        exceso = max((float(p["huella_gib"]) + (float(p["pico_gib"]) if _f(p.get("pico_gib")) is not None else 0.0))
                     - (base + p["contexto"] * kv / 1048576) for p in validos)
        est.update(fuente="medido en un contexto", base_gib=round(base, 3), calibrado=registro.get("actualizado"),
                   pico_generacion_gib=round(max(est["pico_generacion_gib"] or 0.0, max(0.0, exceso)), 3))
    return est


def gib(m: dict, contexto: int) -> float | None:
    if m.get("base_gib") is None:
        return None
    return round(m["base_gib"] + contexto * m["kv_kib_por_token"] / 1048576 + (m.get("pico_generacion_gib") or 0), 2)


def al_usar_gib(ident: str, spec: dict, reservado: float | None, ocupa: float) -> float | None:
    """Lo que puede llegar a ocupar al contestar un modelo encendido: lo que se le reservó al cargarlo o, si no consta, el límite de
    su motor o lo previsto con su contexto. Nunca menos de lo que ocupa ya. `None` si no se sabe."""
    if not reservado:
        reservado = tope_propio_gib(spec, procesos.ram_total_gib())
    if not reservado:
        reservado = gib(modelo(ident, spec), int(spec.get("contexto") or 32768))
    return round(max(float(reservado), ocupa), 1) if reservado else None


def en_reposo(spec: dict, ocupa: float | None, trabajando: bool) -> bool:
    """Si un modelo encendido ha soltado sus pesos hasta que alguien lo use: ocupa menos de la mitad de lo que pesan. Splash lo hace
    desde la 1.9.2 y vuelve a leerlos al contestar."""
    pesos = _f(spec.get("pesos_gib"))
    return bool(ocupa is not None and not trabajando and pesos and ocupa < pesos / 2)


def pesos_fuera_de_la_huella(spec: dict) -> float:
    """GiB de pesos que la huella del proceso NO cuenta: llama.cpp mapea el GGUF (mmap) y Metal fija esas páginas sin
    cargarlas al proceso (medido con Ternary Bonsai: 0,6 GiB de huella a 8K con 5,6 GiB de pesos). MLX y los demás
    copian los pesos a su memoria, que sí cuenta."""
    if spec.get("motor") != "llamacpp" or "--no-mmap" in (spec.get("extra_args") or []):
        return 0.0
    return float(_f(spec.get("pesos_gib")) or 0.0)


def huella_total(ident: str, huella_gib: float, spec: dict | None = None) -> float:
    spec = spec if spec is not None else (catalogo().get(ident) or {})
    return float(huella_gib) + pesos_fuera_de_la_huella(spec)


# Motores cuya huella aún no se ha contrastado con la memoria cableada: no se anotan puntos «medidos» y la guardia usa la
# estimación por pesos y KV. Magnitude: su motor vive en procesos hijos del adaptador y no se sabe todavía si su huella
# cuenta los pesos (llama.cpp no los cuenta); la ventana `componentes` lo mide con la memoria cableada. Ollama mapea los
# pesos y su huella no los cuenta: con dos puntos, la guardia se quedaría corta justo en ellos.
MOTORES_SIN_CALIBRAR = frozenset({"magnitude", "ollama"})


def anotar(ident: str, motor: str, contexto: int, huella_gib: float, pico_gib: float | None = None,
           origen: str = "carga", version_motor: str | None = None) -> dict:
    """Añade un punto (calibración o carga real) y devuelve el modelo resultante. Bajo cerrojo: escriben la calibración
    y el gestor. Se guardan como mucho MAX_PUNTOS por modelo y motor (los más recientes)."""
    if str(motor) in MOTORES_SIN_CALIBRAR:
        return modelo(ident, motor=motor)
    with util.cerrojo(_ruta() + ".lock"):
        d = _leer()
        reg = d.setdefault(ident, {}).setdefault(str(motor), {"puntos": []})
        reg["puntos"] = (reg.get("puntos") or [])[-(MAX_PUNTOS - 1):] + [{
            "contexto": int(contexto), "huella_gib": round(float(huella_gib), 3),
            "pico_gib": round(float(pico_gib), 3) if pico_gib is not None else None,
            "origen": origen, "fecha": time.strftime("%F %T"), "version_motor": version_motor}]
        reg["actualizado"] = time.strftime("%F %T")
        util.guardar_json(_ruta(), d, 0o600)
    return modelo(ident, motor=motor)


def observar(ident: str, motor: str, contexto: int, huella_gib: float) -> None:
    """Tras una generación (lo llama el gestor, espaciado): si la huella supera la de la carga a ese contexto, el exceso
    es pico de generación. Sin carga anotada a ese contexto, este punto pasa a serlo."""
    if str(motor) in MOTORES_SIN_CALIBRAR:
        return
    with util.cerrojo(_ruta() + ".lock"):
        d = _leer()
        reg = d.setdefault(ident, {}).setdefault(str(motor), {"puntos": []})
        puntos = reg.setdefault("puntos", [])
        mismo = [p for p in puntos if p.get("contexto") == int(contexto) and _f(p.get("huella_gib")) is not None]
        if not mismo:
            puntos.append({"contexto": int(contexto), "huella_gib": round(float(huella_gib), 3), "pico_gib": None,
                           "origen": "observado", "fecha": time.strftime("%F %T"), "version_motor": None})
        else:
            ultimo = mismo[-1]
            exceso = float(huella_gib) - float(ultimo["huella_gib"])
            if exceso <= (_f(ultimo.get("pico_gib")) or 0.0) + 0.1:
                return   # nada nuevo: no se reescribe el archivo
            ultimo["pico_gib"] = round(max(exceso, 0.0), 3)
            ultimo["pico_fecha"] = time.strftime("%F %T")
        reg["puntos"] = puntos[-MAX_PUNTOS:]
        reg["actualizado"] = time.strftime("%F %T")
        util.guardar_json(_ruta(), d, 0o600)


def para_la_guardia(ident: str, spec: dict, contexto: int) -> float | None:
    """Lo que la guardia de mcode-servidor debe prever con el modelo medido (dos contextos o más y un pico), o None
    para que use su cálculo de siempre. Nunca devuelve menos de lo que ya se vio en una carga a ese contexto."""
    try:
        m = modelo(ident, spec)
    except Exception:   # noqa: BLE001
        return None
    if m.get("fuente") != "medido":
        return None
    return gib(m, int(contexto))


# ── En vivo ───────────────────────────────────────────────────────────────────────────────────────────────────
def _kv_en_uso(puerto: int | None) -> dict | None:
    """De `/slots` de un llama-server (solo campos numéricos: el texto del prompt nunca se lee ni se guarda)."""
    if not puerto:
        return None
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{int(puerto)}/slots", timeout=1.5) as r:
            ranuras = json.loads(r.read(4 * 1024 * 1024), strict=False)
    except Exception:   # noqa: BLE001 — no es llama.cpp, está parado o no expone /slots
        return None
    if not isinstance(ranuras, list):
        return None
    tokens = n_ctx = prefill = 0
    for s in ranuras:
        if not isinstance(s, dict):
            continue
        sig = s.get("next_token")
        sig = sig[0] if isinstance(sig, list) and sig else sig
        procesados = int(s.get("n_prompt_tokens_cache") or 0) + int(s.get("n_prompt_tokens_processed") or 0)
        decodificados = int((sig or {}).get("n_decoded") or 0)
        tokens += procesados + decodificados
        n_ctx = max(n_ctx, int(s.get("n_ctx") or 0))
        if s.get("is_processing") and not decodificados:   # leyendo el prompt: aún no genera
            prefill = max(prefill, procesados)
    return {"tokens": tokens, "n_ctx": n_ctx or None, "ranuras": len(ranuras), "prefill_tokens": prefill or None}


def en_vivo() -> dict:
    from . import procesos
    from .estado import estado_menu
    e = estado_menu() or {}
    total = procesos.ram_total_gib()
    wired = procesos.wired_gib()
    cat = catalogo()
    modelos = {}
    for m in e.get("modelos") or []:
        if not m.get("activo"):
            continue
        spec = cat.get(m.get("id")) or {}
        puerto = (spec.get("compartido") or {}).get("puerto") if spec.get("motor") == "llamacpp" else None
        modelos[m["id"]] = {"nombre": m.get("nombre") or m["id"], "huella_gib": m.get("huella_gib"),
                            "ocupa_gib": m.get("ram_gib") or m.get("huella_gib"), "al_usar_gib": m.get("al_usar_gib"),
                            "trabajando": bool(m.get("trabajando")), "kv_en_uso": _kv_en_uso(puerto)}
    ajenos = sum(float(_f(p.get("ram_gib")) or 0) for p in e.get("otros_programas") or [])
    # Con el modelo parado, macOS suelta los pesos que llama.cpp lee del disco y dejan de contar como fijados; al volver a
    # usarlo los necesita todos. Lo ocupado nunca es menos que lo que suman los modelos encendidos, también los de otros
    # programas, y lo que el sistema tiene fijado sin ninguno.
    if wired is not None:
        de_modelos = ajenos + sum(float(_f(m["ocupa_gib"]) or 0) for m in modelos.values())
        wired = round(max(wired, de_modelos + float(_techos()["wired_reposo_gib"] or 0) if de_modelos else 0.0), 1)
    return {"total_gib": total, "wired_gib": wired, "libre_gib": round(total - wired, 1) if wired is not None else None,
            "presion": procesos.presion_memoria(), "modelos": modelos, "ajenos_gib": round(ajenos, 1)}


def _ocupa(vivo: dict) -> float | None:
    """Lo que ocupa un modelo de `en_vivo()`, con los pesos que su huella no cuenta."""
    return vivo.get("ocupa_gib") or vivo.get("huella_gib")


PREFILL_LARGO = 16384


def reserva_chats(vivo: dict | None = None, *, datos: dict | None = None) -> dict:
    """Lo que la guardia de GENERACIÓN debe dejar a los chats cargados (Inkling se quedó sin memoria en un prefill de
    ~120K con ComfyUI cargado). Un chat cargado puede crecer hasta su contexto (KV y activaciones del prefill): se
    reserva lo que le falta según `capacidad` (`gib` a su contexto menos lo que ocupa ahora, con los pesos
    mapeados). Además, un prefill largo en curso (llama.cpp, por `/slots`) aplaza la generación. Solo se reserva
    para modelos CARGADOS: un chat apagado no aparta memoria.

    `ocupa_gib` es la huella real leída; si no se puede leer, se usan al menos sus pesos (la base medida/estimada),
    que es lo que evita reservar el modelo entero como si no estuviera cargado. Si `modelo()` falla o no da base,
    se cae a la estimación conservadora desde los pesos (`estimado`) y el motivo se registra en el detalle; solo si
    el modelo no tiene pesos ni medida puede quedar en 0, y siempre con el motivo registrado.
    {reserva_gib, prefill_largo: id|None, detalle: [{id, nombre, ocupa_gib, previsto_gib, crecimiento_gib,
    contexto, trabajando, prefill_tokens, motivo}]}"""
    vivo = vivo if vivo is not None else en_vivo()
    cat = catalogo()
    total, detalle, prefill = 0.0, [], None
    for ident, info in (vivo.get("modelos") or {}).items():
        spec = cat.get(ident) or {}
        motivo = None
        m = None
        try:
            m = modelo(ident, spec, datos=datos) if datos is not None else modelo(ident, spec)
        except Exception as e:   # noqa: BLE001 — fallo cerrado: reserva conservadora + motivo
            m = None
            motivo = f"el modelo de memoria falló ({type(e).__name__}); reserva conservadora desde los pesos"
        if not m or m.get("base_gib") is None:
            base_est = estimado(spec)
            m = base_est
            if base_est.get("base_gib") is not None:
                motivo = motivo or "sin modelo de memoria: reserva conservadora desde los pesos"
            else:
                motivo = motivo or "sin pesos ni medida: no se puede reservar de los pesos; queda a 0 y se registra el motivo"
        huella = info.get("huella_gib")
        if huella:
            # Los pesos que mapean Ollama y Magnitude no están en el catálogo: vienen medidos en `ocupa_gib`.
            actual = max(float(huella) + pesos_fuera_de_la_huella(spec), _f(info.get("ocupa_gib")) or 0.0)
        else:
            actual = float(m.get("base_gib") or 0.0)
        kv = info.get("kv_en_uso") or {}
        ctx = int(kv.get("n_ctx") or spec.get("contexto") or 0)
        previsto = gib(m, ctx) if ctx and m.get("base_gib") is not None else None
        crecimiento = max(0.0, previsto - actual) if previsto is not None else 0.0
        # Todo chat cargado puede recibir un prompt largo en cualquier momento (el worker de Inkling empezó su
        # prefill de 120K con la generación ya en marcha): se reserva lo que le falta para su contexto, trabaje o no.
        total += crecimiento
        if (kv.get("prefill_tokens") or 0) >= PREFILL_LARGO:
            prefill = prefill or ident
        detalle.append({"id": ident, "nombre": info.get("nombre") or spec.get("nombre") or ident,
                        "ocupa_gib": round(actual, 1), "previsto_gib": previsto,
                        "crecimiento_gib": round(crecimiento, 1), "contexto": ctx or None,
                        "trabajando": bool(info.get("trabajando")),
                        "prefill_tokens": kv.get("prefill_tokens"),
                        "motivo": motivo})
    return {"reserva_gib": round(total, 1), "prefill_largo": prefill, "detalle": detalle}


def disponible_para_generar(vivo: dict | None = None, *, medido: dict | None = None,
                            datos: dict | None = None) -> dict:
    """La memoria que la guardia puede dar a una generación, con lo que hay y quién lo ocupa.

    `disponible_gib` es la lectura real de `vm_stat` (libre + inactiva + especulativa + purgable) y `techo_wired_gib`
    el techo de siempre (`total − cableada`); se toma el menor para no admitir lo que no cabe de verdad. Se descuentan
    el margen del sistema según la presión y la reserva de los chats cargados (solo su crecimiento, nunca dos veces).
    `libre_gib` es lo que queda para la generación; None si no hay ninguna medida.
    """
    vivo = vivo if vivo is not None else en_vivo()
    reserva = reserva_chats(vivo, datos=datos)
    medido = medido if medido is not None else procesos.memoria_disponible()
    disponible = (medido or {}).get("disponible_gib")
    total, wired = _f(vivo.get("total_gib")), _f(vivo.get("wired_gib"))
    techo_wired = (total - wired) if total is not None and wired is not None else None
    candidatos = [x for x in (disponible, techo_wired) if x is not None]
    bruto = min(candidatos) if candidatos else None
    margen = margen_sistema_gib(vivo.get("presion"))
    libre = None if bruto is None else round(bruto - margen - reserva["reserva_gib"], 1)
    return {"disponible_gib": disponible, "techo_wired_gib": techo_wired, "bruto_gib": bruto,
            "margen_gib": margen, "reserva_chats_gib": reserva["reserva_gib"], "libre_gib": libre,
            "prefill_largo": reserva["prefill_largo"], "chats": reserva["detalle"],
            "presion": vivo.get("presion"), "total_gib": total, "wired_gib": wired}


def mensaje_falta_memoria(estado: dict, necesita_gib: float) -> str:
    """Texto para el usuario: cuánto hace falta, cuánto hay, qué se reserva y qué ocupa cada chat cargado."""
    partes = [f"hacen falta {cantidades.memoria(necesita_gib)}"]
    bruto = estado.get("bruto_gib")
    if bruto is None:
        bruto = estado.get("disponible_gib")
    if bruto is not None:
        texto = f"hay {cantidades.memoria(bruto)} que el sistema puede entregar"
        disponible = estado.get("disponible_gib")
        if disponible is not None and abs(float(disponible) - float(bruto)) > 0.05:
            texto += f" (vm_stat mide {cantidades.cifra(disponible)} libres o reutilizables)"
        partes.append(texto)
    detalle = []
    for chat in estado.get("chats") or []:
        nombre = chat.get("nombre") or chat.get("id") or "un chat"
        ocupa = chat.get("ocupa_gib")
        crece = float(chat.get("crecimiento_gib") or 0.0)
        if crece >= 0.1:
            linea = f"«{nombre}» ocupa {cantidades.memoria(ocupa)} y puede crecer {cantidades.memoria(crece)} hasta su contexto"
        else:
            linea = f"«{nombre}» ocupa {cantidades.memoria(ocupa)} y no necesita crecer"
        motivo = chat.get("motivo")
        if motivo:
            linea += f" ({motivo})"
        detalle.append(linea)
    if float(estado.get("reserva_chats_gib") or 0.0) > 0.0:
        texto = (f"se reservan {cantidades.memoria(estado['reserva_chats_gib'])} para que los chats cargados "
                 "lleguen a su contexto")
        if detalle:
            texto += " (" + "; ".join(detalle) + ")"
        partes.append(texto)
    elif detalle:
        partes.append("los chats cargados no reservan más memoria (" + "; ".join(detalle) + ")")
    partes.append(f"se dejan {cantidades.memoria(estado.get('margen_gib'))} al sistema")
    partes.append(f"quedan {cantidades.memoria(max(float(estado.get('libre_gib') or 0.0), 0.0))} para generar")
    return ", ".join(partes)


# ── Capacidad ─────────────────────────────────────────────────────────────────────────────────────────────────
def _techos() -> dict:
    from . import hardware
    p = hardware.perfil()
    return {"techo_gib": p.get("techo_wired_gib"), "techo_actual_gib": p.get("techo_wired_actual_gib"),
            "wired_reposo_gib": p.get("wired_reposo_gib")}


def reservas_generacion(contrato: dict | None = None) -> dict:
    """Lo que habría que dejar libre para generar, por tipo: la `necesidad_bytes` de la receta con el modelo instalado
    más grande que admite alguna plantilla de ese tipo (y sus componentes más grandes). Sin modelo instalado, null."""
    from . import generar
    sal = {m: None for m in MODALIDADES}
    try:
        c = contrato if contrato is not None else generar.recursos_contrato()
    except Exception:   # noqa: BLE001
        return sal
    plantillas = {f"{p['id']}@v{p['version']}": p for p in c.get("plantillas") or []}
    recursos = c.get("recursos") or []
    for clave, p in plantillas.items():
        tipo = p.get("tipo")
        if tipo not in sal:
            continue
        modelos = [r for r in recursos if clave in (r.get("plantillas") or []) and r.get("carpeta") != "loras"
                   and isinstance(r.get("bytes"), int)]
        if p.get("requiere_modelo", True) and not modelos:
            continue
        mayor = max(modelos, key=lambda r: r["bytes"]) if modelos else None
        comps = {}
        for rol in (p.get("componentes") or {}):
            candidatos = [r for r in recursos if {"plantilla": clave, "componente": rol} in (r.get("componente_de") or [])
                          and isinstance(r.get("bytes"), int)]
            if candidatos:
                mejor = max(candidatos, key=lambda r: r["bytes"])
                comps[rol] = {"id": mejor["id"], "familia": mejor.get("familia"), "bytes": mejor["bytes"]}
        # La necesidad se calcula por familia de memoria, así que la receta lleva el id y la familia del modelo y los
        # parámetros por defecto de la plantilla (el tamaño del vídeo cambia mucho la cuenta).
        parametros = {k: v["defecto"] for k, v in (p.get("parametros") or {}).items()
                      if isinstance(v, dict) and isinstance(v.get("defecto"), int)}
        receta = {"tipo": tipo, "motor_id": p.get("motor"), "modo": p.get("modo"), "parametros": parametros,
                  "modelo": ({"id": mayor["id"], "familia": mayor.get("familia"), "bytes": mayor["bytes"]}
                             if mayor else {}),
                  "componentes": comps, "loras": []}
        try:
            n = round(generar.necesidad_bytes(receta) / 1024 ** 3, 1)
        except Exception:   # noqa: BLE001
            continue
        if sal[tipo] is None or n > sal[tipo]:
            sal[tipo] = n
    return sal


def _maximo(m: dict, tope_ctx: int, disponible: float | None) -> int | None:
    if disponible is None or m.get("base_gib") is None:
        return None
    mejor = None
    for c in ESCALERA:
        if c > tope_ctx:
            break
        if gib(m, c) <= disponible:
            mejor = c
    return mejor


def _combinaciones(filas: list[dict], disponible: float, reserva: float) -> list[dict]:
    """Conjuntos de 2 y 3 modelos que caben a la vez bajo `disponible − reserva`: se baja primero, por la escalera,
    el contexto del que más memoria pide."""
    candidatos = [f for f in filas if f["_m"].get("base_gib") is not None]
    sal = []
    for k in (2, 3):
        for grupo in itertools.combinations(candidatos, k):
            ctx = {f["id"]: f["contexto_configurado"] for f in grupo}
            while True:
                total = sum(gib(f["_m"], ctx[f["id"]]) for f in grupo)
                if total <= disponible - reserva:
                    sal.append({"modelos": [{"id": f["id"], "contexto": ctx[f["id"]],
                                             "gib": gib(f["_m"], ctx[f["id"]])} for f in grupo],
                                "total_gib": round(total, 1)})
                    break
                mayor = max(grupo, key=lambda f: gib(f["_m"], ctx[f["id"]]))
                menores = [c for c in ESCALERA if c < ctx[mayor["id"]]]
                if not menores:
                    break
                ctx[mayor["id"]] = menores[-1]
    sal.sort(key=lambda c: (-sum(x["contexto"] for x in c["modelos"]), c["total_gib"]))
    return sal[:MAX_COMBINACIONES]


def los_menos_posibles(candidatos: list, basta: Callable[[list], bool]) -> list | None:
    """Los menos `candidatos` con los que `basta`, en su orden de preferencia; None si no basta ni con todos."""
    elegidos: list = []
    for candidato in candidatos:
        if basta(elegidos):
            break
        elegidos.append(candidato)
    if not basta(elegidos):
        return None
    for candidato in list(elegidos):   # uno grande puede bastar solo
        otros = [e for e in elegidos if e is not candidato]
        if basta(otros):
            elegidos = otros
    return elegidos


class Hueco:
    """Lo que queda ahora para un modelo más, con la misma cuenta que lo enciende: lo que tienen reservado los que cargó
    Brida (`convivencia`), lo que ocupan los demás y los programas ajenos, y la memoria fijada de verdad."""

    def __init__(self, vivo: dict, techos: dict) -> None:
        from . import convivencia
        self.ocupan = {i: float(_f(_ocupa(m)) or 0) for i, m in vivo["modelos"].items()}
        # Uno en reposo ha soltado sus pesos y los volverá a pedir: cuenta lo que ocupará, conste o no su carga.
        al_usar = {i: max(self.ocupan[i], float(_f(m.get("al_usar_gib")) or 0)) for i, m in vivo["modelos"].items()}
        self.reservan = {**al_usar, **{i: float(_f(e.get("gib")) or 0) for i, e in convivencia.en_memoria().items()}}
        self.ajenos, self.wired = float(vivo.get("ajenos_gib") or 0), vivo["wired_gib"]
        margen = margen_sistema_gib(vivo.get("presion"))
        self.techo_seguro = max(0.0, float(techos["techo_gib"] or 0) - margen)
        # Sin otro modelo no hay reparto y decide la guardia, que no aparta nada para las apps salvo con presión.
        self.de_apps = min(margen, margen_sistema_gib(1))
        self.en_reposo = self.techo_seguro - (techos["wired_reposo_gib"] or 0) if techos["techo_gib"] else None

    def queda(self, sin: Iterable[str] = ()) -> float | None:
        """Lo que puede ocupar un modelo más si se quitan los de `sin`; `None` si no se puede medir. Nunca más que con el Mac
        en reposo: con un modelo parado, lo ocupado puede ser solo suyo."""
        if self.wired is None or self.en_reposo is None:
            return None
        fuera = set(sin)
        fijada = self.wired - sum(g for i, g in self.ocupan.items() if i in fuera)
        repartida = self.ajenos + sum(g for i, g in self.reservan.items() if i not in fuera)
        return min(self.techo_seguro - fijada, self.en_reposo - repartida, self.en_reposo)

    def entra(self, pide: tuple[float, float] | None, sin: Iterable[str] = ()) -> bool | None:
        """Si Brida enciende ahora un modelo que pide eso (`al_encender_gib`) quitando los de `sin`; `None` si no se sabe."""
        queda = self.queda(sin)
        if pide is None or queda is None:
            return None
        entero, minimo = pide
        solo = not self.ajenos and not (self.reservan.keys() - set(sin))
        return entero <= queda + self.de_apps if solo else minimo <= queda


def al_encender_gib(ident: str, spec: dict, m: dict, *, ram_gib: float, fijados: set[str],
                    previas: dict) -> tuple[float, float] | None:
    """Con cuánto enciende Brida `ident` con su contexto: (con todas sus peticiones, lo menos con lo que lo deja entrar junto
    a otros, que es con una si se pueden bajar). Es lo que prevé la guardia, sin el pico al contestar, o el límite de memoria
    de su motor si está fijado; uno sin fijar baja hasta lo que tiene que caber dentro. `m` es su `modelo`."""
    tope = tope_propio_gib(spec, ram_gib)
    if tope is not None and CAMPO_TOPE.get(spec.get("motor")) in fijados:
        return tope, tope
    if m.get("base_gib") is None or (entero := _previsto_gib(ident, spec, m, tope, previas)) is None:
        return None
    if tope is None and "parallel_slots" in fijados:   # el reparto no las toca
        return entero, entero
    return entero, _previsto_gib(ident, {**spec, "parallel_slots": 1}, m, tope, previas) or entero


def _previsto_gib(ident: str, spec: dict, m: dict, tope: float | None, previas: dict) -> float | None:
    entera = spec_total(spec) if tope is None else dentro_del_tope(spec)
    contexto = int(entera.get("contexto") or 32768)
    if m["fuente"] == "medido":
        pide = gib(m, contexto)
    elif not (pide := _f(previas.get(ident)) if spec.get("medir", True) else None):
        est = estimado(entera)
        if est["base_gib"] is None:
            return None
        pide = est["base_gib"] + contexto * est["kv_kib_por_token"] / 1048576
    return round(pide if tope is None else min(pide, tope), 2)


def que_apagar(ident: str, ocupan: dict[str, float | None], basta: Callable[[list], bool]) -> list[str]:
    """Qué modelos encendidos hay que apagar para que quepa otro: los menos posibles, empezando por los que hace más que nadie usa.
    `basta` dice si cabe apagando unos. Vacío si ni así cabe. Los que la persona mantiene encendidos y los de un puerto
    protegido no se tocan."""
    from . import convivencia, modalidades, retencion
    fichas, cargas = catalogo(), convivencia.en_memoria()

    def se_puede(otro: str) -> bool:
        puerto = (fichas.get(otro) or {}).get("puerto")
        return otro != ident and bool(ocupan[otro]) and not retencion.de(otro).get("mantener") \
            and bool(modalidades.sin_protegidos([(otro, None, puerto)]))
    orden = sorted(filter(se_puede, ocupan), key=lambda otro: (retencion.usado_o_encendido(otro, cargas.get(otro)), otro))
    return los_menos_posibles(orden, basta) or []


def liberan(ocupan: dict[str, float | None], falta_gib: float) -> Callable[[list], bool]:
    """Para `que_apagar`: basta con los que sumen lo que falta."""
    return lambda elegidos: sum(ocupan[e] or 0 for e in elegidos) >= falta_gib


def capacidad(datos=None) -> dict:
    """`capacidad --json` (o `--json-stdin` con `{version_contrato, reserva?}`): qué cabe, a qué contexto y con quién."""
    reserva_pedida = None
    if isinstance(datos, dict):
        if datos.get("version_contrato") != VERSION_CONTRATO or set(datos) - {"version_contrato", "reserva"} \
                or datos.get("reserva") not in (None, *MODALIDADES):
            return {"version_contrato": VERSION_CONTRATO, "error": {"codigo": "entrada",
                                                                    "mensaje": f"reserva: una de {list(MODALIDADES)}"}}
        reserva_pedida = datos.get("reserva")
    vivo = en_vivo()
    t = _techos()
    margen_sistema = margen_sistema_gib(vivo.get("presion"))
    techo_seguro = max(0.0, float(t["techo_gib"] or 0) - margen_sistema)
    reservas = reservas_generacion()
    cat = catalogo()
    datos_medidos = _leer()
    previas = util.leer_json(rutas.ruta_compartida("wired-medido.json"), {}) or {}
    wired = vivo["wired_gib"]
    from . import convivencia
    hueco, ram = Hueco(vivo, t), float(vivo["total_gib"] or 0)
    overrides = util.leer_json(rutas.OVERRIDES, {}) or {}
    filas = []
    for ident, spec in sorted(cat.items()):
        if spec.get("motor") == "externo":
            continue
        m = modelo(ident, spec, datos=datos_medidos, previas=previas)
        cargado = ident in vivo["modelos"]
        huella = (vivo["modelos"].get(ident) or {}).get("huella_gib")
        tope = int(spec.get("contexto_max") or spec.get("contexto") or 32768)
        configurado = int(spec.get("contexto") or 32768)
        # Si está cargado se sustituiría: lo suyo no cuenta.
        disp_reposo, disp_ahora = hueco.en_reposo, hueco.queda([ident])
        pide = al_encender_gib(ident, spec, m, ram_gib=ram, fijados=convivencia.fijados(ident, overrides), previas=previas)
        necesita = gib(m, configurado)
        if necesita is not None and pide is not None:   # con todas sus peticiones o con el límite de su motor puede ser más
            necesita = max(necesita, pide[0])
        if necesita is not None and (limite := tope_propio_gib(spec, ram)):   # y nunca más que el límite que se pone su motor
            necesita = min(necesita, limite)
        cabe = hueco.entra(pide, [ident])
        apagar = que_apagar(ident, hueco.ocupan, lambda otros, pide=pide, ident=ident: hueco.entra(pide, [ident, *otros])) \
            if cabe is False else []
        maximo_ahora, maximo_reposo = _maximo(m, tope, disp_ahora), _maximo(m, tope, disp_reposo)
        if cabe:   # el que ya tiene cabe, aunque al contestar pueda pasar un poco de lo que se deja a los modelos
            maximo_ahora, maximo_reposo = max(maximo_ahora or 0, configurado), max(maximo_reposo or 0, configurado)
        filas.append({
            "id": ident, "motor": m.get("motor"), "cargado": cargado, "huella_gib": huella,
            "kv_en_uso": (vivo["modelos"].get(ident) or {}).get("kv_en_uso"),
            "modelo_memoria": {k: m.get(k) for k in ("fuente", "base_gib", "kv_kib_por_token", "pico_generacion_gib",
                                                     "kv_tipo", "puntos", "calibrado")},
            "contexto_configurado": configurado, "contexto_maximo_modelo": tope,
            "memoria_a_contexto": {str(c): gib(m, c) for c in ESCALERA if c <= tope},
            "necesita_gib": necesita, "cabe_ahora": cabe,
            # Aditivo: los modelos encendidos que habría que apagar para que quepa; vacío si cabe o si ni así.
            "apagar": apagar,
            "contexto_max_ahora": maximo_ahora,
            "contexto_max_absoluto": maximo_reposo,
            "motivo": None if cabe else ("sin datos de memoria" if necesita is None else
                                         f"necesita {cantidades.memoria(necesita)} y quedan {cantidades.cifra(disp_ahora)} bajo el techo"
                                         if disp_ahora is not None else "no se puede leer la memoria cableada"),
            "_m": m})
    disponible = (techo_seguro - (t["wired_reposo_gib"] or 0)) if t["techo_gib"] else 0
    combinaciones = {"sin_reserva": _combinaciones(filas, disponible, 0.0)}
    for modalidad in ([reserva_pedida] if reserva_pedida else ["imagen"]):
        if reservas.get(modalidad):
            combinaciones[f"reserva_{modalidad}"] = _combinaciones(filas, disponible, reservas[modalidad])
    for f in filas:
        del f["_m"]
    return {"version_contrato": VERSION_CONTRATO, "capturado": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            # Aditivo: lo que la guardia de generación deja a los chats cargados (crecer hasta su contexto).
            "reserva_chats": reserva_chats(vivo, datos=datos_medidos),
            "memoria": {"total_gib": vivo["total_gib"], "wired_gib": wired, "libre_gib": vivo["libre_gib"],
                        # Aditivo: la memoria en uso del Mac; `wired_gib` es solo la parte que no se puede mover.
                        "usada_gib": procesos.memoria_usada_gib(),
                        "presion": vivo["presion"], "techo_gib": t["techo_gib"], "techo_actual_gib": t["techo_actual_gib"],
                        "wired_reposo_gib": t["wired_reposo_gib"],
                        # Aditivo: lo que caben los modelos entre todos, la cifra que se enseña en toda la app.
                        "para_modelos_gib": round(presupuesto_gib(), 1),
                        "quedan_para_modelos_gib": None if (queda := hueco.queda()) is None else round(queda, 1),
                        "reservas": {"sistema_gib": margen_sistema, "sistema_base_gib": RESERVA_SISTEMA_GIB,
                                     "generacion": reservas}},
            "margen_memoria": {"presion": vivo["presion"], "sistema_gib": margen_sistema,
                               "techo_seguro_gib": round(techo_seguro, 1)},
            "modelos": filas, "combinaciones": combinaciones,
            "notas": "memoria(ctx) = base + ctx·KV/token + pico de generación; «medido» con dos puntos o más y pico",
            "red": {"usa": False}, "lee_llavero": False, "error": None}


def opciones_contexto(spec: dict, tamanos=(131072, 262144, 524288, 1048576)) -> list[int]:
    """Para el menú (antes `estado.opciones_contexto`, pesos + KV ≤ 78 % de la RAM): los tamaños que el modelo
    admite y que caben, con el mismo modelo de memoria que `capacidad`, sobre la máquina en reposo."""
    with contextlib.suppress(Exception):
        t = _techos()
        disponible = t["techo_gib"] - (t["wired_reposo_gib"] or 0) \
            - margen_sistema_gib(procesos.presion_memoria())
        m = modelo(spec.get("id") or "", spec)
        maximo = int(spec.get("contexto_max") or spec.get("contexto") or 0)
        if m.get("base_gib") is not None:
            return [c for c in tamanos if c <= maximo and gib(m, c) <= disponible]
    return []


# ── Calibración (`memoria calibrar --json-stdin`, trabajo) ───────────────────────────────────────────────
TIPO = "calibrar_memoria"
CAMPOS_CALIBRAR = {"version_contrato", "modelo", "contextos", "confirmacion"}
LLENADO_TOKENS = 4096
CARACTERES_POR_TOKEN = 2.87   # el texto de relleno de `benchmark-ejecutar`
                              # (medidas)


def _salida_cal(estado: str, **c) -> dict:
    base = {"version_contrato": VERSION_CONTRATO, "estado": estado, "tipo": TIPO, "job_id": None, "modelo": None,
            "motor": None, "contextos": [], "efectos": [], "confirmacion": None, "red": {"usa": False},
            "lee_llavero": False, "error": None}
    base.update(c)
    return base


def _contextos_por_omision(spec: dict, m: dict, disponible: float | None) -> list[int]:
    tope = int(spec.get("contexto_max") or spec.get("contexto") or 32768)
    maximo = _maximo(m, tope, disponible) or 0
    candidatos = sorted({c for c in (8192, maximo // 2 if maximo else 0, maximo) if c in ESCALERA and c <= tope})
    return candidatos


def preparar_calibracion(datos) -> tuple[dict | None, dict]:
    """(preparado interno, salida). Valida, decide los contextos y calcula la huella."""
    import hashlib
    if not isinstance(datos, dict) or set(datos) - CAMPOS_CALIBRAR or datos.get("version_contrato") != VERSION_CONTRATO:
        return None, _salida_cal("error", error={"codigo": "entrada",
                                                 "mensaje": "campos: version_contrato, modelo, contextos?, confirmacion?"})
    ident = datos.get("modelo")
    spec = catalogo().get(ident) if isinstance(ident, str) else None
    if not spec or spec.get("motor") == "externo":
        return None, _salida_cal("error", error={"codigo": "modelo", "mensaje": "ese modelo no está en el catálogo local"})
    vivo = en_vivo()
    if ident in vivo["modelos"]:
        # Nunca una segunda copia de un modelo cargado: se mide en vivo (huella y KV en uso) con `capacidad`.
        return None, _salida_cal("no_disponible", modelo=ident, error={
            "codigo": "cargado", "mensaje": "está cargado: su memoria se mide en vivo; se calibra cuando no lo esté"})
    t = _techos()
    disponible = (t["techo_gib"] - vivo["wired_gib"]) if vivo["wired_gib"] is not None and t["techo_gib"] else None
    m = modelo(ident, spec)
    pedidos = datos.get("contextos")
    if pedidos is None:
        contextos = _contextos_por_omision(spec, m, disponible)
    elif isinstance(pedidos, list) and 2 <= len(pedidos) <= 4 and all(c in ESCALERA for c in pedidos):
        contextos = sorted(set(pedidos))
    else:
        return None, _salida_cal("error", error={"codigo": "entrada",
                                                 "mensaje": f"contextos: de 2 a 4 valores de {list(ESCALERA)}"})
    tope = int(spec.get("contexto_max") or spec.get("contexto") or 32768)
    contextos = [c for c in contextos if c <= tope]
    if len(contextos) < 2:
        return None, _salida_cal("no_disponible", modelo=ident, error={
            "codigo": "no_cabe", "mensaje": "no caben dos contextos distintos ahora sin desplazar a nadie"})
    motor = spec.get("motor_elegido") or spec.get("motor")
    h = "sha256:" + hashlib.sha256(json.dumps({"accion": "memoria.calibrar", "modelo": ident, "motor": motor,
                                               "contextos": contextos}, sort_keys=True).encode()).hexdigest()
    mayor = gib(m, max(contextos))
    sal = _salida_cal("preparado", modelo=ident, motor=motor, contextos=contextos,
                      efectos=[f"carga {ident} temporalmente en un servidor de prueba, una vez por contexto "
                               f"({', '.join(str(c) for c in contextos)}); hasta ~"
                               + (cantidades.memoria(mayor) if mayor is not None else "?"),
                               "nunca desplaza ni corta a nadie: si un contexto no cabe, se omite",
                               "mide la huella del proceso tras cargar y su pico al generar 256 tokens con un relleno "
                               f"de hasta {LLENADO_TOKENS} tokens"],
                      confirmacion={"requerida": True, "huella": h, "confirmado": False})
    return {"modelo": ident, "motor": motor, "contextos": contextos, "spec": spec, "huella": h}, sal


def calibrar(datos, *, lanzar=None, trabajos_mod=None) -> dict:
    from . import firmas, trabajos
    tm = trabajos_mod or trabajos
    prep, sal = preparar_calibracion(datos)
    if prep is None or "confirmacion" not in datos:
        return sal
    conf = datos["confirmacion"]
    if not isinstance(conf, dict) or conf.get("confirmado") is not True or conf.get("huella") != prep["huella"]:
        return {**sal, "estado": "error", "error": {"codigo": "confirmacion",
                                                    "mensaje": "hace falta la confirmación con la huella preparada"}}
    if error := firmas.verificar(conf, accion="memoria.calibrar", huella=prep["huella"]):
        return {**sal, "estado": "error", "error": error}
    if any(t.get("tipo") == TIPO and t.get("estado") in ("preparado", "en_curso") for t in tm.listar()):
        return {**sal, "estado": "error", "error": {"codigo": "ocupado", "mensaje": "ya hay una calibración en marcha"}}
    t = tm.registrar(TIPO, {"modelo": prep["modelo"], "motor": prep["motor"], "contextos": prep["contextos"],
                            "fase": "aceptado", "paso": "en cola", "puntos": [], "omitidos": []})
    (lanzar or _lanzar)(t["id"])
    return estado(t["id"], trabajos_mod=tm)


def _lanzar(jid: str) -> None:
    import subprocess
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) else []
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    env = {**os.environ, "PATH": rutas.PATH_COMPLETO,
           "PYTHONPATH": os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p)}
    subprocess.Popen([*lanzador, *rutas.orden_python("gestor_modelos.memoria", "--job", jid)], cwd=rutas.cwd_seguro(),
                     env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)


def _huella_puerto(puerto: int, motor: str | None = None) -> float | None:
    """Huella del proceso que escucha en el puerto de prueba (el backend del servidor de prueba, con su árbol si el
    motor lo pide)."""
    from . import procesos
    pid = procesos.pids_en_escucha([puerto]).get(int(puerto))
    return procesos.huella_motor_gib(pid, motor) if pid else None


def medir_punto(spec: dict, ident: str, contexto: int, *, cancelado=lambda: False) -> dict:
    """Un servidor de prueba a `contexto`: huella tras cargar y pico al llenar y generar. Lanza RuntimeError si no
    arranca; devuelve {omitido: motivo} si no cabe sin desplazar a nadie."""
    import subprocess
    import tempfile
    import threading
    import motores_prueba as mp
    from . import medidas, procesos
    puerto = mp._puerto_libre()
    if not puerto:
        return {"contexto": contexto, "omitido": "no hay puerto de prueba libre"}
    fd, ruta = tempfile.mkstemp(prefix=f"calibrar-{ident}-", suffix=".json", dir=os.path.dirname(rutas.estado("x")))
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump({**spec, "id": ident, "contexto": int(contexto), "ventana_harness": int(contexto)}, f)
    orden = [mp.SERVIDOR, "--probar-spec", ruta, "--puerto", str(puerto)]
    if os.path.isfile(mp.ACCESO):
        orden = [mp.ACCESO, *orden]
    log = rutas.estado(f"calibrar-{ident}.log")
    wired_antes = procesos.wired_gib()
    with util.abrir_privado(log, "w") as salida:
        proc = subprocess.Popen(orden, stdout=salida, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                start_new_session=True, cwd=rutas.cwd_seguro())
    mp.marcar(proc, spec.get("motor"), ident, puerto)
    try:
        inicio = time.monotonic()
        while True:
            if proc.poll() is not None:
                if proc.returncode == 75:
                    return {"contexto": contexto, "omitido": "no cabe ahora sin desplazar a nadie"}
                raise RuntimeError(f"el servidor de prueba salió con {proc.returncode}")
            if (mp._get(f"http://127.0.0.1:{puerto}/v1/models") or {}).get("data"):
                break
            if cancelado() or time.monotonic() - inicio > int(spec.get("espera_s") or 300) + 60:
                raise RuntimeError("cancelado" if cancelado() else "el servidor de prueba no arrancó a tiempo")
            time.sleep(2)
        time.sleep(2)   # que se asiente la asignación de Metal
        huella_carga = _huella_puerto(puerto, spec.get("motor"))
        wired_carga = procesos.wired_gib()
        if huella_carga is None:
            raise RuntimeError("no se puede medir la huella del servidor de prueba")
        mapeados = pesos_fuera_de_la_huella(spec)
        maximo = {"v": huella_carga}
        parar = threading.Event()

        def muestrear():
            while not parar.is_set():
                h = _huella_puerto(puerto, spec.get("motor"))
                if h:
                    maximo["v"] = max(maximo["v"], h)
                parar.wait(0.25)
        hilo = threading.Thread(target=muestrear, daemon=True)
        hilo.start()
        tokens = min(LLENADO_TOKENS, max(512, contexto // 2 - 512))
        texto = medidas._prompt_largo(lineas=max(40, int(tokens * CARACTERES_POR_TOKEN / 75)), aguja=False)
        try:
            medidas.peticion(puerto, ident, texto, 256, temperatura=0.0, effort="low", timeout=1800)
        finally:
            parar.set()
            hilo.join(timeout=5)
        return {"contexto": contexto, "huella_gib": round(huella_carga + mapeados, 3),
                "huella_proceso_gib": round(huella_carga, 3), "pesos_mapeados_gib": round(mapeados, 3),
                "pico_gib": round(max(0.0, maximo["v"] - huella_carga), 3),
                "wired_delta_gib": round(wired_carga - wired_antes, 2) if None not in (wired_carga, wired_antes) else None}
    finally:
        mp._apagar(proc)
        mp.desmarcar(proc)
        with contextlib.suppress(OSError):
            os.unlink(ruta)


def ejecutar_trabajo(jid: str, *, trabajos_mod=None, medir=None) -> dict:
    from . import procesos, trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(jid) or {}
    if t.get("tipo") != TIPO or t.get("estado") != "preparado":
        return {"job_id": jid, "estado": "ignorado"}
    pgid = os.getpgid(0)
    tm.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    meta = dict(t.get("meta") or {})
    ident, motor = meta["modelo"], meta["motor"]
    spec = catalogo().get(ident) or {}

    def cancelado() -> bool:
        x = tm.leer(jid) or {}
        return x.get("estado") == "cancelando" or bool((x.get("meta") or {}).get("cancelacion_solicitada"))
    import motores_prueba as mp

    @mp._con_turno(2)
    def _con_turno():   # una sola prueba, medida o calibración a la vez en todo el Mac
        return _medir_todo(meta, spec, ident, motor, tm, jid, cancelado, medir)
    try:
        r = _con_turno()
        if isinstance(r, tuple):   # el turno lo tenía otra prueba o una carga real: se aplaza sin esperar
            meta.update(fase="completado", paso="aplazado", aplazado={"motivo": r[1]})
            tm.actualizar(jid, estado="completado", meta=dict(meta))
            return {"job_id": jid, "estado": "completado"}
        return r
    except Exception as e:   # noqa: BLE001
        cancel = str(e) == "cancelado"
        meta.update(fase="cancelado" if cancel else "fallido", paso="cancelado" if cancel else "fallido",
                    error={"codigo": "cancelado" if cancel else "ejecucion",
                           "mensaje": str(e)[:300] if isinstance(e, RuntimeError) else type(e).__name__})
        tm.actualizar(jid, estado="cancelado" if cancel else "fallido", meta=dict(meta))
        return {"job_id": jid, "estado": "cancelado" if cancel else "fallido"}


def _medir_todo(meta, spec, ident, motor, tm, jid, cancelado, medir) -> dict:
    from . import motores
    for i, ctx in enumerate(meta["contextos"], 1):
        if cancelado():
            raise RuntimeError("cancelado")
        meta.update(fase="midiendo", paso=f"contexto {ctx} ({i} de {len(meta['contextos'])})",
                    progreso={"hechos": i - 1, "total": len(meta["contextos"]), "unidad": "contextos"})
        tm.actualizar(jid, meta=dict(meta))
        p = (medir or medir_punto)(spec, ident, ctx, cancelado=cancelado)
        if p.get("omitido"):
            meta["omitidos"] = meta.get("omitidos", []) + [p]
            continue
        meta["puntos"] = meta.get("puntos", []) + [p]
        anotar(ident, motor, ctx, p["huella_gib"], p["pico_gib"], "calibracion",
               motores.version_instalada(motor) if motor in motores.registro() else None)
    m = modelo(ident, spec)
    meta.update(fase="completado", paso="completado", modelo_memoria=m,
                progreso={"hechos": len(meta["contextos"]), "total": len(meta["contextos"]), "unidad": "contextos"},
                aplazado=None if meta["puntos"] else {"motivo": "ningún contexto cupo sin desplazar a nadie"})
    tm.actualizar(jid, estado="completado", meta=dict(meta))
    return {"job_id": jid, "estado": "completado"}


def estado(job_id, *, trabajos_mod=None) -> dict | None:
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") != TIPO:
        return None
    meta = t.get("meta") or {}
    reg = t.get("estado")
    actual = {"preparado": "aceptado", "en_curso": "ejecutando"}.get(reg, reg)
    if reg in ("en_curso", "cancelando") and not tm.vivo(t):
        actual = "cancelado" if reg == "cancelando" else "fallido"
    return {**_salida_cal(actual, job_id=t["id"], modelo=meta.get("modelo"), motor=meta.get("motor"),
                          contextos=meta.get("contextos") or [], error=meta.get("error")),
            "paso": meta.get("paso"), "progreso": meta.get("progreso"), "cancelable": actual in ("aceptado", "ejecutando"),
            "puntos": meta.get("puntos") or [], "omitidos": meta.get("omitidos") or [],
            "modelo_memoria": meta.get("modelo_memoria"), "aplazado": meta.get("aplazado"),
            "vista_previa": None, "salidas": []}


def cancelar(job_id, *, trabajos_mod=None) -> dict | None:
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") != TIPO:
        return None
    if t.get("estado") in ("preparado", "en_curso"):
        meta = dict(t.get("meta") or {})
        meta["cancelacion_solicitada"] = True
        tm.actualizar(t["id"], estado="cancelando" if t.get("estado") == "en_curso" else "cancelado", meta=meta)
    return estado(job_id, trabajos_mod=tm)


if __name__ == "__main__":
    import argparse
    a = argparse.ArgumentParser(description="Calibración de memoria de un modelo")
    a.add_argument("--job", required=True)
    print(json.dumps(ejecutar_trabajo(a.parse_args().job), ensure_ascii=False))
