"""Estado de los modelos para la barra, sin procesos externos.

Lo usan el panel nativo (por eventos, con una pasada cada 15 s de red) y `modelos-control` (que importa de aquí
estas mismas funciones: no hay copia). Solo importa json, os, re y el módulo `procesos` (libproc, sysctl y
`_socket`); nada de `subprocess` ni `socket`, que costaban 5,6 y 3,9 ms de importación en cada pasada (medido).
"""
from __future__ import annotations

import json
import os
import re

from . import modalidades, nombres_modelo, procesos as _proc, registro_puertos, rutas, util

H = os.path.expanduser("~")
CATALOGO = rutas.CATALOGO   # el estado aislado usa el catálogo aislado; producción, el real


def ram_total_gib() -> int:
    return _proc.ram_total_gib()


def wired_gib() -> float | None:
    return _proc.wired_gib()


NOMBRES_HARNESS = {
    "mcode": "MiniMax Code · OpenCode", "omp": "OMP", "gentle-shell": "Gentle Shell",
    "programar": "Hermes", "dsh": "DeepSeek Harness",
}


def nombre_harness(instancia: str) -> str:
    """Cómo se llama en pantalla quien usa cada instancia; `studio` es la que atiende al segundo equipo."""
    if instancia == "studio":
        from . import equipo_remoto
        return equipo_remoto.nombre_visible()
    return NOMBRES_HARNESS.get(instancia, instancia)


def _nombre_de_catalogo(ident: str) -> str | None:
    """El `nombre` completo que declara el catálogo (proveedor/modelo y cuantización), si lo hay."""
    try:
        d = json.load(open(CATALOGO, encoding="utf-8"))
    except Exception:
        return None
    nombre = (d.get("modelos", d).get(ident) or {}).get("nombre")
    return nombre if isinstance(nombre, str) and nombre.strip() else None


def nombre_bonito(ident: str) -> str:
    # El usuario quiere ver el nombre completo con el proveedor: manda el del catálogo.
    completo = _nombre_de_catalogo(ident)
    if completo:
        return completo
    fijos = {"inkling-2-mini": "Inkling 2 Mini", "hy4-flash": "Hy4 Flash",
             "sensenova-loop-9b": "SenseNova Loop 9B", "qwen3.8-flash-next": "Qwen3.8 Flash Next"}
    if ident in fijos:
        return fijos[ident]
    return " ".join(p.upper() if re.fullmatch(r"\d+(\.\d+)?[bm]", p) else p.capitalize()
                    for p in ident.split("-"))


def nombre_dicho(ident: str) -> str:
    """Cómo se nombra el modelo en una frase: el de `nombre_bonito`, sin los datos que el catálogo le añade."""
    return nombres_modelo.visible(nombre_bonito(ident))


def nombre_visible(ident: str) -> str | None:
    """El nombre con el que la persona conoce el modelo `ident`, de chat o de imagen; None si no es uno."""
    if ident in catalogo():
        return nombre_dicho(ident)
    imagen = ((util.leer_json(rutas.CATALOGO_IMAGEN, {}) or {}).get("modelos") or {}).get(ident)
    if not isinstance(imagen, dict):
        return None
    nombre = imagen.get("nombre")
    return nombres_modelo.visible(nombre) if isinstance(nombre, str) and nombre and nombre != ident else nombre_dicho(ident)


def catalogo() -> dict:
    """Catálogo con cada servidor compartido resuelto a `puerto` y `servicio`."""
    try:
        with open(CATALOGO, encoding="utf-8") as archivo:
            d = json.load(archivo)
    except Exception:
        return {}
    modelos = d.get("modelos", d) if isinstance(d, dict) else None
    res = {}
    for k, v in registro_puertos.con_puertos_vigentes(modelos if isinstance(modelos, dict) else {}).items():
        if not isinstance(v, dict) or v.get("ambiguo"):   # una ficha a medias no deja sin los demás modelos
            continue
        v = dict(v)
        if "motores" in v:   # lo mismo con la ficha de uno de sus motores
            suyos = v["motores"]
            v["motores"] = {m: s for m, s in suyos.items() if isinstance(s, dict)} if isinstance(suyos, dict) else {}
        srv = v.get("compartido")
        srv = srv if isinstance(srv, dict) else {}
        v["puerto"], v["servicio"] = srv.get("puerto") or v.get("puerto"), srv.get("servicio") or v.get("servicio")
        v["puerto_fijo"] = srv.get("puerto_fijo") is True
        v["propio"] = bool(v.get("servicio") and v.get("puerto"))
        res[k] = v
    return res


def instancias() -> dict[str, tuple[int, int]]:
    """`{instancia: (puerto, puerto de su motor)}`: lo que publicó cada gestor al arrancar o, si aún no hay registro, lo de fábrica."""
    try:
        reg = json.load(open(f"{H}/.config/modelos-locales/instancias.json", encoding="utf-8"))
        res = {n: (int(v["puerto"]), int(v["backend"])) for n, v in reg.items()}
        if res:
            return res
    except (OSError, ValueError, KeyError, TypeError):
        pass
    from . import puertos_gestores
    return dict(puertos_gestores.FABRICA)


PIDS_MENU = rutas.estado("menu-pids.json")


VIGILANTE_JSON = rutas.estado("vigilante.json")


def escucha_la_instancia(puerto: int) -> bool:
    """¿Quien escucha en `puerto` es la instancia que lo registró? Se compara con el PID que ella misma guardó, en un
    archivo que solo escribe esta cuenta: contestar como una instancia no basta para recibir una conversación."""
    try:
        with open(f"{H}/.config/modelos-locales/instancias.json", encoding="utf-8") as f:
            archivos = [v["pid"] for v in json.load(f).values() if int(v["puerto"]) == int(puerto)]
        with open(archivos[0], encoding="ascii") as f:
            pid = int(f.read().strip())
    except (OSError, ValueError, KeyError, TypeError, AttributeError, IndexError):
        return False
    return pid > 1 and _proc.escucha_el_proceso(int(puerto), pid) is True


def _json_local(puerto: int, ruta: str, espera: float = 2.0):
    return _proc.http_json(puerto, ruta, espera)


def _pids_de(puertos: list[int]) -> dict[int, int]:
    """PID que escucha en cada puerto. Se cachea con la marca de inicio del proceso: mientras el
    servidor sea el mismo no hace falta lsof (60 ms); si se reinicia, la marca cambia y se busca otra vez."""
    try:
        cache = json.load(open(PIDS_MENU, encoding="utf-8"))
    except (OSError, ValueError):
        cache = {}
    res, faltan = {}, []
    for p in puertos:
        c = cache.get(str(p))
        if c and _proc.inicio(c[0]) == c[1]:
            res[p] = c[0]
        else:
            faltan.append(p)
    if faltan:
        res.update(_proc.pids_en_escucha(faltan))
        nuevo = {}
        for p, pid in res.items():
            marca, c = [pid, _proc.inicio(pid)], cache.get(str(p))
            nuevo[str(p)] = c if c and c[:2] == marca else marca
        if nuevo != cache:
            _guardar_pids(nuevo)
    return res


def _guardar_pids(cache: dict) -> None:
    try:
        os.makedirs(os.path.dirname(PIDS_MENU), exist_ok=True)
        with open(PIDS_MENU + ".tmp", "w", encoding="utf-8") as f:
            json.dump(cache, f)
        os.replace(PIDS_MENU + ".tmp", PIDS_MENU)
    except OSError:
        pass


def _en_su_servidor(contestan: list[tuple[str, dict]]) -> set[str]:
    """Los modelos a los que atiende su propio servidor. Que en su puerto conteste algo no basta: puede ser otro programa que lo ha
    ocupado, y entonces el modelo no está encendido. A cada proceso se le pregunta una vez: detrás de su PID y de su marca de inicio
    quedan los modelos que ya se sabe que son suyos."""
    cache = util.leer_json(PIDS_MENU, {})
    cache = cache if isinstance(cache, dict) else {}
    suyos, nuevos = set(), False
    for ident, spec in contestan:
        guardado = cache.get(str(int(spec["puerto"])))
        guardado = guardado if isinstance(guardado, list) else None
        if guardado and ident in guardado[2:]:
            suyos.add(ident)
        elif registro_puertos.es_su_servidor(ident, spec, int(spec["puerto"]), sin_servicio=True if spec.get("modalidad") else None)[0]:
            suyos.add(ident)
            if guardado:
                guardado.append(ident)
                nuevos = True
    if nuevos:
        _guardar_pids(cache)
    return suyos


def _motores_bloqueados() -> dict:
    """{motor: motivo} de los motores del registro cuyo bloqueo sigue en pie y que la persona no decidió usar."""
    return {k: motivo for k, (_, motivo) in causas_bloqueo().items()}


def causas_bloqueo() -> dict:
    """{motor: (código, motivo)}: `fabricante`, `sintomas`, `sin_probar` o `sin_respuesta`. El código es para quien lo
    explica en el idioma de la persona."""
    from . import motores
    from .almacenamiento_config import inaccesible
    try:
        reg = motores.registro()
    except (OSError, ValueError):
        return {}
    # Una raíz en un almacenamiento que no responde no se toca (se quedaría colgado): el motor no se puede usar.
    sin_acceso = {k for k, v in reg.items() if isinstance(v, dict)
                  and inaccesible(motores.ruta_registro(v.get("raiz") or f"~/AI/runtimes/{k}") + "/actual",
                                  seguir_final=False)}
    res = {k: ("fabricante", f"bloqueado hasta {(v.get('bloqueo') or {}).get('issue', 'una corrección del fabricante')}")
           for k, v in reg.items() if isinstance(v, dict) and v.get("bloqueo") and k not in sin_acceso
           and motores.bloqueo_vigente(k, v) and not motores.activa_autorizada(k)}
    # Bloqueo dinámico: el lanzador de un motor experimental deja `.sintomas.json` en su raíz si ve síntomas de
    # watchdog/IOGPU, o si el Mac se reinició con el motor en marcha. Sin enlace «actual» todavía: instalado pero
    # sin la prueba real (que solo se hace con nada cargado).
    for k, v in reg.items():
        if not (isinstance(v, dict) and v.get("raiz")):
            continue
        raiz = motores.ruta_registro(v["raiz"])
        if k in sin_acceso:
            continue
        if os.path.exists(f"{raiz}/.sintomas.json"):
            res[k] = ("sintomas", "bloqueado por síntomas de watchdog/IOGPU (decide el usuario)")
        elif not os.path.islink(f"{raiz}/actual"):
            res[k] = ("sin_probar", "sin probar todavía")
    for k in sin_acceso:
        res[k] = ("sin_respuesta", "no disponible: su almacenamiento no responde")
    return res


def _pesos_mapeados_gib(pids: list[int], motor: str | None) -> float | None:
    """GiB de los pesos que mapean esos servidores, cada archivo una vez; `None` si alguno no se pudo leer."""
    pesos: dict[str, int] = {}
    for pid in pids:
        suyos = _proc.pesos_mapeados(pid, motor)
        if suyos is None:
            return None
        for ruta, tamano in suyos.items():
            pesos.setdefault(ruta, tamano)
    return sum(pesos.values()) / 1024**3


def _entero(valor) -> int | None:
    return valor if isinstance(valor, int) and not isinstance(valor, bool) and valor > 0 else None


def _en_marcha(carga: dict | None, activo: bool) -> dict:
    """Con qué contexto arrancó el modelo que está en marcha y desde cuándo, según lo que apuntó su carga, y con qué versión de
    su motor: la instalada puede ser ya otra."""
    carga = carga if activo and carga else {}
    configuracion, pid = carga.get("configuracion"), _entero(carga.get("pid"))
    return {"contexto_cargado": _entero(configuracion.get("contexto")) if isinstance(configuracion, dict) else None,
            "cargado_desde": _entero(carga.get("desde")), "version_motor": _proc.version_en_marcha(pid) if pid else None}


def estado_menu() -> dict:
    """Lo mismo que `estado()` para el menú de la barra, sin lanzar procesos en la pasada normal: solo
    pregunta a los puertos que escuchan, la memoria sale de libproc y los PID de una caché validada.
    Los procesos sueltos los aporta el vigilante (como mucho de hace un minuto); «Cerrar este
    proceso» los vuelve a comprobar antes de actuar (`cerrar_suelto`)."""
    cat, inst = catalogo(), instancias()
    candidatos = {p for p, _ in inst.values()} | {b for _, b in inst.values()} | \
        {int(s["puerto"]) for s in cat.values() if s.get("propio")}
    vivos = {p for p in candidatos if _proc.escucha(p)}
    salud = {n: _json_local(p, "/health") for n, (p, _) in inst.items() if p in vivos}
    activos_propios = {int(s["puerto"]): _json_local(int(s["puerto"]), modalidades.ruta_salud(s.get("motor"))) is not None
                       for s in cat.values() if s.get("propio") and int(s["puerto"]) in vivos}
    necesarios = [p for p, ok in activos_propios.items() if ok] + \
        [inst[n][1] for n, h in salud.items() if h and h.get("modelo") and inst[n][1] in vivos]
    pids = _pids_de(sorted(set(necesarios))) if necesarios else {}
    en_su_servidor = _en_su_servidor([(i, s) for i, s in cat.items() if s.get("propio") and activos_propios.get(int(s["puerto"]))])
    modelos = []
    from . import medidas
    medidas_rep = medidas.representativas()   # benchmarks de verdad; las pruebas de humo no cuentan
    bloqueados = _motores_bloqueados()
    from . import catalogo_magnitude, convivencia, memoria
    cargas = convivencia.vivas()
    for ident, spec in sorted(cat.items(), key=lambda kv: kv[0]):
        usuarios = [nombre_harness(n) for n, h in salud.items() if h and h.get("modelo") == ident]
        # Chats a su servidor dedicado, que no cambian el modelo de ninguna instancia.
        dedicado = any(util.en_vuelo_dedicado(h, ident) for h in salud.values())
        if spec.get("propio"):
            puerto = int(spec["puerto"])
            activo = ident in en_su_servidor
            pid = pids.get(puerto) if activo else None
            ram = _proc.huella_motor_gib(pid, spec.get("motor")) if pid else None
            suyos = [pid]
            slots = _json_local(puerto, "/slots") if activo else None
            ocupado_ = isinstance(slots, list) and any(isinstance(s, dict) and s.get("is_processing") for s in slots)
            trabajando = activo and (ocupado_ or dedicado or any(h and h.get("modelo") == ident and h.get("en_vuelo")
                                                                 for h in salud.values()))
        else:
            medidas_ram, suyos, trabajando = [], [], False
            for n, h in salud.items():
                if h and h.get("modelo") == ident:
                    pid = pids.get(inst[n][1])
                    suyos.append(pid)
                    medidas_ram.append(_proc.huella_motor_gib(pid, spec.get("motor")) if pid else None)
                    trabajando = trabajando or bool(h.get("en_vuelo"))
            trabajando = trabajando or dedicado
            activo = bool(usuarios)
            # Una instancia sin medir deja el modelo sin dato: contarla como 0 daría menos memoria de la real.
            ram = sum(medidas_ram) if medidas_ram and None not in medidas_ram else None
        huella = ram or None
        mapeados = _pesos_mapeados_gib(suyos, spec.get("motor")) if huella else None
        ocupa = None if mapeados is None else round(memoria.huella_total(ident, huella, spec) + mapeados, 1)
        modelos.append({"id": ident, "nombre": nombre_bonito(ident), "motor": spec.get("motor"),
                        "puerto": spec.get("puerto"), "puerto_fijo": spec.get("puerto_fijo") is True,
                        "servidor_propio": spec.get("propio"), "activo": activo,
                        "trabajando": trabajando,
                        # `ram_gib` es lo que ocupa el modelo: la huella de sus procesos más los pesos que llama.cpp
                        # mapea sin que la huella los cuente, una vez aunque lo sirvan varias instancias. En Ollama y
                        # Magnitude esos pesos se miden, porque el catálogo no dice si los mapean.
                        "ram_gib": ocupa,
                        "huella_gib": huella,
                        # Aditivos: si ha soltado sus pesos hasta que se use, y lo que puede llegar a ocupar al contestar.
                        "en_reposo": activo and memoria.en_reposo(spec, ocupa, trabajando),
                        "al_usar_gib": None if ocupa is None else memoria.al_usar_gib(
                            ident, spec, memoria._f((cargas.get(ident) or {}).get("gib")), ocupa),
                        "usuarios": usuarios,
                        "contexto": spec.get("contexto"), "vision": bool(spec.get("vision")),
                        # El máximo que admite el modelo y, si está en marcha, con cuánto arrancó y desde cuándo: puede
                        # no ser lo que pide el catálogo. null = no lo cargó Brida o no se apuntó.
                        "contexto_max": _entero(spec.get("contexto_max")), **_en_marcha(cargas.get(ident), activo),
                        # Aditivo: ajustes de carga de llama.cpp. null = el lanzador usa su valor de siempre (Flash
                        # Attention sin bandera, todas las capas en la GPU). carga_ajustable dice si el motor del
                        # modelo los lee.
                        "flash_attn": spec.get("flash_attn") if spec.get("flash_attn") in ("on", "off", "auto") else None,
                        "n_gpu_layers": spec.get("n_gpu_layers") if isinstance(spec.get("n_gpu_layers"), int)
                        and not isinstance(spec.get("n_gpu_layers"), bool) else None,
                        "carga_ajustable": spec.get("motor") == "llamacpp",
                        "opciones_contexto": opciones_contexto({**spec, "id": ident}),
                        "razonamiento": spec.get("razonamiento_defecto") or "auto",
                        "razonamiento_forzar": bool(spec.get("razonamiento_forzar")),
                        "niveles_razonamiento": niveles_razonamiento(spec),
                        "motores": sorted(spec.get("motores") or {}),
                        "motor_elegido": spec.get("motor_elegido"),
                        "aceleradores": catalogo_magnitude.aceleradores(
                            ident, spec.get("motor_elegido") or spec.get("motor")),
                        # Motores que el modelo tiene pero que no se pueden elegir todavía (p. ej. Splash hasta que se
                        # corrija su #735): la app y el menú los enseñan deshabilitados. Campo añadido.
                        "motores_bloqueados": {k: v for k, v in bloqueados.items() if k in (spec.get("motores") or {})},
                        # Solo para el menú (gestor v2): la mediana del último benchmark de este modelo con su
                        # motor elegido; si no hay, el tok/s medido en el alta.
                        "tok_s": (((medidas_rep.get(ident) or {}).get(spec.get("motor_elegido") or spec.get("motor"))
                                   or {}).get("benchmark") or {}).get("tok_s_mediana") or spec.get("tok_s_medido")})
    try:
        vig = json.load(open(VIGILANTE_JSON, encoding="utf-8"))
    except (OSError, ValueError):
        vig = {}
    sueltos = [{k: s[k] for k in ("pid", "ram_gib", "orden", "puertos")} for s in vig.get("sueltos") or []
               if _proc.inicio(s["pid"]) is not None and _proc.inicio(s["pid"]) == s.get("inicio")]
    from . import programas_ajenos
    # `sueltos` son los que Brida puede cerrar; `otros_programas`, todo lo que ocupa sitio con un modelo y no sale arriba.
    return {"wired_gib": wired_gib(), "memoria_usada_gib": _proc.memoria_usada_gib(), "ram_total_gib": ram_total_gib(),
            "presion": _proc.presion_memoria(), "modelos": modelos, "sueltos": sueltos,
            "otros_programas": programas_ajenos.ahora()}


TAMANOS = (131072, 262144, 524288, 1048576)


def opciones_contexto(spec: dict) -> list[int]:
    """Tamaños que el modelo admite y que caben. Con el mismo modelo de memoria que `capacidad` (medido o estimado, con
    andamiaje y pico de generación) y el techo de la guardia sobre la máquina en reposo. Si `capacidad` no responde, la
    cuenta de antes (pesos + KV ≤ 78 % de la RAM)."""
    try:
        from . import memoria
        return memoria.opciones_contexto(spec, TAMANOS)
    except Exception:   # noqa: BLE001
        maximo = spec.get("contexto_max") or spec.get("contexto") or 0
        kv, pesos = spec.get("kv_kib_por_token") or 0, spec.get("pesos_gib") or 0
        tope = ram_total_gib() * 0.78
        return [t for t in TAMANOS if t <= maximo and pesos + kv * t / 1048576 <= tope]


ETIQUETAS_RAZONAMIENTO = {"off": "Sin razonar", "minimal": "Mínimo", "low": "Bajo", "medium": "Medio",
                          "high": "Alto", "xhigh": "Máximo"}


def niveles_razonamiento(spec: dict) -> list[tuple[str, str]]:
    """Niveles reales del modelo (valores distintos de su plantilla), como (clave, etiqueta)."""
    mapa = (spec.get("razonamiento_plantilla") or {}).get("mapa") or {}
    vistos, res = [], []
    for clave in ("off", "minimal", "low", "medium", "high", "xhigh"):
        if clave not in mapa or mapa[clave] in vistos:
            continue
        valor = mapa[clave]
        # La clave que da nombre al nivel: la que coincide con el valor (Hy4: «high»), si existe.
        nombre = str(valor) if str(valor) in ETIQUETAS_RAZONAMIENTO and mapa.get(str(valor)) == valor else clave
        etiqueta = "Activado" if valor is True else ETIQUETAS_RAZONAMIENTO.get(nombre, nombre)
        if valor == "none":   # Inkling: «Thinking effort level: 0», piensa poco pero no se apaga
            etiqueta = "Esfuerzo 0 (piensa lo mínimo)"
        vistos.append(valor)
        res.append((nombre, etiqueta))
    return res
