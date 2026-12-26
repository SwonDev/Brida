"""Los modelos cargados a la vez y el presupuesto de memoria que comparten.

`cargas.json` guarda con qué configuración arrancó cada modelo que sigue cargado: su tope propio de memoria
(`max_memoria` en Splash, `guardia_gb` en oMLX) puede no ser el del catálogo si se ajustó para caber junto a otros
o si el catálogo cambió después. Cada entrada va ligada al PID y a la marca de inicio de su proceso, así que caduca
sola cuando el modelo se apaga. Quien va a arrancar un modelo apunta la suya con `turno()` tomado, antes de cargar:
dos arranques simultáneos se ven entre sí aunque ninguno responda todavía.

`repartir` decide sin tocar nada. Un motor con tope propio ocupa ese tope, porque puede llegar a él, y los demás, lo
que prevé la guardia de memoria. Si la suma pasa del presupuesto del perfil, el que entra baja su tope o sus
peticiones simultáneas; el contexto, la calidad y la visión no se recortan, ni nada de lo que fijó la persona. Si ni
así cabe, espera y dice por qué. Antes quita lo que Brida añadió a la configuración del modelo si la guardia de memoria
no lo admite. Las pruebas de un modelo se apuntan aparte: ocupan memoria, pero no son su carga.
"""
from __future__ import annotations

import contextlib
import math
import os
import socket
import time
from collections.abc import Callable, Iterable

from . import cantidades, idioma, memoria, perfil_rendimiento, procesos, rutas, util

CONFIGURACION = ("contexto", "parallel_slots", "cache_type_k", "max_memoria", "guardia_gb")
AJUSTABLES = frozenset({"parallel_slots", "max_memoria", "guardia_gb"})
ESPERA_RECIENTE_S = 600   # lo que se conserva una espera sin nadie a quien esperar, para que la lea quien la pidió


# ── Lo que se puede ajustar ──────────────────────────────────────────────────────────────────────────────────
def fijados(ident: str, overrides: dict, ajustes_instancia: dict | None = None) -> set[str]:
    """Los campos que fijó la persona: en el modelo, en el motor que lo sirve o en los ajustes de la instancia.

    Los `parallel_slots` de un motor no cuentan: los escribe también el alta con lo que midió."""
    campos = set(perfil_rendimiento.valores_fijados(overrides.get(ident)))
    if (ajustes_instancia or {}).get("paralelismo"):
        campos.add("parallel_slots")
    if (ajustes_instancia or {}).get("contexto"):
        campos.add("contexto")
    return campos


# ── El reparto ───────────────────────────────────────────────────────────────────────────────────────────────
def _cifra(gib: float) -> str:
    return cantidades.cifra(gib, idioma.resolver())


def nombres(idents: Iterable[str]) -> str:
    abre, cierra = "«»" if idioma.resolver() == "es" else "“”"
    return ", ".join(f"{abre}{i}{cierra}" for i in idents)


def ocupara(spec: dict, ram_gib: float, prevision: Callable[[dict], float]) -> float:
    """Lo que llegará a ocupar `spec` con todas sus peticiones, sin pasar del tope que se pone su motor."""
    tope = memoria.tope_propio_gib(spec, ram_gib)
    gib = prevision(memoria.spec_total(spec))
    return gib if tope is None else min(gib, tope)


def _sin_lo_que_no_cabe(spec: dict, base: dict, fijados: set[str], ram_gib: float,
                        cabe: Callable[[dict], bool]) -> dict:
    """`spec` sin lo que Brida añadió a `base` y no cabe: primero las peticiones de más, de una en una; después, contexto por
    octavos de lo añadido, y al final el resto. Lo que bajó respecto a `base` y lo que fijó la persona se queda."""
    if cabe(spec):
        return spec
    suyas, propias = memoria.peticiones(spec), memoria.peticiones(base)
    if "parallel_slots" not in fijados:
        for menos in range(suyas - 1, propias - 1, -1):
            candidata = {**spec, "parallel_slots": menos}
            if cabe(candidata):
                return candidata
    contexto, de_base = (int(s.get("contexto") or 0) for s in (spec, base))
    if "contexto" not in fijados and contexto > de_base:
        minimas = suyas if "parallel_slots" in fijados else min(suyas, propias)
        for octavos in range(7, 0, -1):
            menor = (de_base + (contexto - de_base) * octavos // 8) // 1024 * 1024
            candidata = {**spec, "parallel_slots": minimas, "contexto": menor}
            if menor > de_base and cabe(candidata):
                return candidata
    campo = memoria.CAMPO_TOPE.get(str(spec.get("motor")))
    tope, tope_base = (memoria.tope_propio_gib(s, ram_gib) for s in (spec, base))
    quedan = {c for c in ("contexto", "parallel_slots", campo) if c in fijados}
    quedan |= {"parallel_slots"} if suyas < propias else set()
    quedan |= {campo} if tope is not None and tope_base is not None and tope < tope_base else set()
    vuelta = {**base, **{c: spec[c] for c in quedan if c in spec}}
    if quedan & fijados and spec.get("contexto_por_peticion"):
        vuelta["contexto_por_peticion"] = True
    return vuelta


def _recorte(ident: str, spec: dict, queda: dict) -> dict:
    """El `cambio` y el `motivo` de haber dejado `spec` en `queda`."""
    campo = next((c for c in ("parallel_slots", "contexto", "max_memoria", "guardia_gb")
                  if (spec.get(c) or None) != (queda.get(c) or None)), None)
    if campo is None:
        return {}
    antes, despues = (memoria.peticiones(s) if campo == "parallel_slots" else s.get(campo) or "auto"
                      for s in (spec, queda))
    clave = {"parallel_slots": "guardia_ranuras", "contexto": "guardia_contexto"}.get(campo, "guardia_tope")
    antes, despues = (str(v).removesuffix("G") if clave == "guardia_tope" else str(v) for v in (antes, despues))
    return {"estado": "ajustado", "cambio": {"campo": campo, "antes": antes, "despues": despues},
            "motivo": idioma.texto(clave, modelo=ident, antes=antes, despues=despues)}


def _con_menos_tope(spec: dict, campo: str, restante: float, fijados: set[str],
                    prevision: Callable[[dict], float]) -> tuple[dict, int] | None:
    """`spec` con el tope en lo que queda libre, si dentro cabe lo que tiene que caber. En oMLX cada petición ocupa lo
    suyo, así que atiende a las que quepan; las que fijó la persona no se tocan y basta con que quepa una."""
    nuevo = math.floor(restante)
    suyas = memoria.peticiones(spec)
    for n in range(suyas, 0, -1):
        candidata = {**spec, "parallel_slots": n} if n != suyas else spec
        if nuevo >= prevision(memoria.dentro_del_tope(candidata)):
            resultado = spec if "parallel_slots" in fijados else candidata
            return {**resultado, campo: f"{nuevo}G" if campo == "max_memoria" else nuevo}, nuevo
    return None


def repartir(ident: str, spec: dict, *, presupuesto: float, ocupantes: list[dict], fijados: set[str],
             ram_gib: float, prevision: Callable[[dict], float], base: dict | None = None,
             guardia: Callable[[dict], str | None] | None = None) -> dict:
    """Cómo entra `ident` junto a `ocupantes` (`{"id", "gib"}`) sin pasar de `presupuesto`.

    `estado` es «cabe», «ajustado» (con el `cambio`) o «espera». `spec` es la que hay que arrancar, `gib` lo que
    ocupará y `motivo`, el texto para la persona si se ajustó o espera. Un modelo que entra solo no se toca: si le
    falta memoria lo dice la guardia. Sin previsión (0 GiB) no se inventa nada y también decide la guardia.

    `base` es la configuración del catálogo y `guardia`, por qué no cabría en la memoria de ahora lo que una spec pide
    de más respecto a ella (None si cabe). Lo que añadió Brida se quita si no cabe; si es de la persona, espera."""
    recorte = {}
    if base is not None and guardia is not None:
        propias = memoria.peticiones(base)

        def cabe(s: dict) -> bool:
            tope = memoria.tope_propio_gib(s, ram_gib)
            dentro = (s.get("motor") not in memoria.TOPE_SIN_COMPARTIR or memoria.peticiones(s) <= propias
                      or prevision(memoria.dentro_del_tope(s)) <= (tope or 0))
            return dentro and guardia(s) is None
        queda = _sin_lo_que_no_cabe(spec, base, fijados, ram_gib, cabe)
        recorte = _recorte(ident, spec, queda)
        spec = queda
    tope = memoria.tope_propio_gib(spec, ram_gib)
    gib = tope if tope is not None else prevision(memoria.spec_total(spec))
    ocupado = sum(o["gib"] for o in ocupantes)
    entero = {"estado": "cabe", "spec": spec, "gib": round(gib, 2), "cambio": None, "motivo": None,
              "presupuesto_gib": round(presupuesto, 2), "suma_gib": round(ocupado + gib, 2),
              "con": [o["id"] for o in ocupantes], "fijados": sorted(fijados & AJUSTABLES),
              "puertos": {o["id"]: o["puerto"] for o in ocupantes if o.get("puerto")}, **recorte}
    if guardia is not None and (motivo := guardia(spec)):
        return {**entero, "estado": "espera", "cambio": None, "motivo": motivo}
    campo = memoria.CAMPO_TOPE.get(str(spec.get("motor")))
    automatico = campo is not None and tope is None
    if not ocupantes or gib <= 0 or (ocupado + gib <= presupuesto and not (automatico and campo not in fijados)):
        return entero
    restante = presupuesto - ocupado
    ajustado = None
    if campo is not None and campo not in fijados:
        if menor := _con_menos_tope(spec, campo, restante, fijados, prevision):
            ajustado = (menor[0], float(menor[1]), campo, "auto" if automatico else cantidades.cifra(gib, "en"), str(menor[1]))
    elif campo is None and "parallel_slots" not in fijados:
        slots = memoria.peticiones(spec)
        for menos in range(slots - 1, 0, -1):
            candidata = {**spec, "parallel_slots": menos}
            previsto = prevision(memoria.spec_total(candidata))
            if 0 < previsto <= restante:
                ajustado = (candidata, previsto, "parallel_slots", str(slots), str(menos))
                break
    textos = {"modelo": ident, "otros": nombres(o["id"] for o in ocupantes), "presupuesto": _cifra(presupuesto)}
    if ajustado is None:
        if automatico and ocupado + gib <= presupuesto:
            return entero
        return {**entero, "estado": "espera", "cambio": None, "motivo": idioma.texto(
            "convivencia_espera", gib=_cifra(gib), ocupado=_cifra(ocupado), **textos)}
    nueva, gib, campo, antes, despues = ajustado
    clave = "convivencia_ranuras" if campo == "parallel_slots" else (
        "convivencia_tope_auto" if antes == "auto" else "convivencia_tope")
    motivo = idioma.texto(clave, antes=antes.replace(".", ",") if idioma.resolver() == "es" else antes, despues=despues, suma=_cifra(ocupado + gib), **textos)
    if campo != "parallel_slots" and memoria.peticiones(nueva) != memoria.peticiones(spec):
        motivo += idioma.texto("convivencia_y_ranuras", antes=str(memoria.peticiones(spec)),
                               despues=str(memoria.peticiones(nueva)))
    return {**entero, "estado": "ajustado", "spec": nueva, "gib": round(gib, 2), "suma_gib": round(ocupado + gib, 2),
            "cambio": {"campo": campo, "antes": antes, "despues": despues}, "motivo": motivo}


# ── Los modelos cargados ─────────────────────────────────────────────────────────────────────────────────────
def _ruta() -> str:
    return rutas.estado("cargas.json")


def turno() -> util.cerrojo:
    """El turno para mirar quién ocupa memoria y apuntarse: se tiene mientras se decide, nunca mientras se carga."""
    return util.cerrojo(_ruta() + ".lock")


def _leer() -> dict:
    datos = util.leer_json(_ruta(), {})
    datos = datos if isinstance(datos, dict) else {}
    return {k: datos[k] if isinstance(datos.get(k), dict) else {} for k in ("cargas", "esperas")}


def _guardar(cargas: dict, esperas: dict) -> None:
    """Sin cargas ni esperas no queda archivo."""
    if cargas or esperas:
        util.guardar_json(_ruta(), {"cargas": cargas, "esperas": esperas}, 0o600)
    else:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(_ruta())


def _sigue(entrada) -> bool:
    if not isinstance(entrada, dict):
        return False
    pid, inicio = entrada.get("pid"), entrada.get("inicio")
    return isinstance(pid, int) and isinstance(inicio, int) and procesos.inicio(pid) == inicio


def en_memoria() -> dict[str, dict]:
    """Todo lo que cargó Brida y sigue en memoria, por su clave: los modelos y también sus pruebas."""
    return {i: e if isinstance(e.get("gib"), (int, float)) else {**e, "gib": 0.0}
            for i, e in _leer()["cargas"].items() if isinstance(e, dict) and _sigue(e)}


def vivas() -> dict[str, dict]:
    """Los modelos cargados que apuntó Brida, por id. Lo de un proceso que ya no está no cuenta."""
    return {i: e for i, e in en_memoria().items() if not e.get("prueba")}


def ultimas() -> dict[str, dict]:
    """La última carga que se apuntó de cada modelo, siga o no."""
    return {i: e for i, e in _leer()["cargas"].items() if isinstance(e, dict) and not e.get("prueba")}


def ultima(ident: str) -> dict | None:
    return ultimas().get(ident)


def configuracion(spec: dict) -> dict:
    """Lo que cambia el rendimiento de un modelo cargado: con qué contexto, peticiones, caché KV y tope arrancó.
    `por_peticion` dice que el contexto es el de cada petición; si no, lo comparten."""
    por_peticion = bool(spec.get("perfil_aplicado") or spec.get("contexto_por_peticion"))
    return {"motor": spec.get("motor") or "llamacpp",
            **{c: spec[c] for c in CONFIGURACION if spec.get(c) is not None},
            **({"por_peticion": True} if por_peticion else {})}


def clave(ident: str, spec: dict, puerto: int | None) -> str:
    """Con qué nombre se apunta: el del modelo o, si es una prueba (`en_prueba`), uno propio para no pisar su carga."""
    return f"{ident}:{puerto}" if spec.get("en_prueba") else ident


def _escucha(puerto) -> bool:
    try:
        with socket.create_connection(("127.0.0.1", int(puerto)), timeout=0.3):
            return True
    except (OSError, ValueError, TypeError, OverflowError):
        return False


def _espera_vigente(espera, cargas: dict) -> bool:
    """Si sigue cargado alguno de los modelos por los que espera: los que apuntó Brida o los que solo escuchan."""
    if not isinstance(espera, dict):
        return False
    puertos = espera.get("puertos")
    return (any(i in cargas for i in espera.get("con") or ())
            or (isinstance(puertos, dict) and any(_escucha(p) for p in puertos.values())))


def _sin_viejas(esperas: dict, cargas: dict) -> dict:
    ahora = time.time()
    return {i: e for i, e in esperas.items() if isinstance(e, dict)
            and (util.reciente(e.get("desde"), ESPERA_RECIENTE_S, ahora) or _espera_vigente(e, cargas))}


def apuntar(ident: str, reparto: dict, *, pid: int, puerto: int | None = None) -> None:
    """Guarda la carga de `ident` y retira su espera anterior. Si no cabe, solo retira lo que hubiera de él: aún puede
    haber sitio al apagar otros, y quien lo pide no debe leer una espera que no es definitiva (`esperar`). Con
    `turno()` tomado."""
    datos = _leer()
    nombre = clave(ident, reparto["spec"], puerto)
    cargas = {i: e for i, e in datos["cargas"].items() if i != nombre and _sigue(e)}
    if reparto["estado"] != "espera":
        cargas[nombre] = {"pid": pid, "inicio": procesos.inicio(pid), "puerto": puerto, "desde": int(time.time()),
                          "gib": reparto["gib"], "configuracion": configuracion(reparto["spec"]),
                          "cambio": reparto["cambio"], "motivo": reparto["motivo"], "con": reparto["con"],
                          "fijados": reparto["fijados"], **({"prueba": ident} if nombre != ident else {}),
                          **({"con_mas": True} if reparto.get("con_mas") else {})}
    _guardar(cargas, _sin_viejas({i: e for i, e in datos["esperas"].items() if i != nombre}, cargas))


def esperar(ident: str, motivo: str, reparto: dict | None = None, *, ocupado: bool = False) -> None:
    """Publica que `ident` no se carga y por qué, cuando ya no queda nada que apagar para hacerle sitio. `ocupado`, si es
    porque otro modelo está respondiendo."""
    with turno():
        datos = _leer()
        cargas = {i: e for i, e in datos["cargas"].items() if _sigue(e)}
        esperas = _sin_viejas({i: e for i, e in datos["esperas"].items() if i != ident}, cargas)
        reparto = reparto or {}
        ahora = time.time()
        esperas[ident] = {"motivo": motivo, "con": reparto.get("con") or [], "desde": int(ahora), "hora": round(ahora, 3),
                          "pid": os.getpid(),
                          "puertos": reparto.get("puertos") or {}, **({"ocupado": True} if ocupado else {})}
        _guardar(cargas, esperas)


def traspasar(ident: str, pid: int) -> None:
    """La carga de `ident` (su `clave`) la apuntó el gestor antes de lanzar el motor: desde ahora responde por ella el proceso del motor."""
    with turno():
        datos = _leer()
        if ident in datos["cargas"]:
            datos["cargas"][ident].update(pid=pid, inicio=procesos.inicio(pid))
            _guardar(**datos)


def soltar(ident: str, pid: int) -> None:
    """Retira la carga de `ident` (su `clave`) si la apuntó `pid`: el arranque no llegó a ocupar memoria."""
    with turno():
        datos = _leer()
        if (datos["cargas"].get(ident) or {}).get("pid") == pid:
            del datos["cargas"][ident]
            _guardar(**datos)


def _espera_desde(ident: str, desde: float) -> dict:
    """La espera de `ident` si se publicó de `desde` en adelante. Se compara con la hora exacta: quien repite la petición
    nada más leer el motivo no debe encontrarse el de antes."""
    espera = _leer()["esperas"].get(ident)
    if isinstance(espera, dict) and isinstance(espera.get("hora"), int | float) and espera["hora"] >= round(desde, 3):
        return espera
    return {}


def espera_desde(ident: str, desde: float) -> str | None:
    """El motivo por el que `ident` no llegó a cargar, si es de `desde` en adelante."""
    return _espera_desde(ident, desde).get("motivo")


def quien_no_cargo(ident: str) -> int | None:
    """El proceso que publicó la última espera de `ident`: después de publicarla sale."""
    pid = (_leer()["esperas"].get(ident) or {}).get("pid")
    return pid if isinstance(pid, int) else None


# ── Lo que se está encendiendo ───────────────────────────────────────────────────────────────────────────────
def _ruta_cargando() -> str:
    return rutas.estado("cargando.json")


@contextlib.contextmanager
def cargando(ident: str, queda: float):
    """Mientras dura, dice que este proceso enciende `ident`, para quien espera el turno de cargar, y hasta cuándo puede
    esperar a que otro modelo acabe de responder. Con el turno de cargar tomado."""
    util.guardar_json(_ruta_cargando(), {"modelo": ident, "pid": os.getpid(), "inicio": procesos.inicio(os.getpid()),
                                         "hasta": round(time.time() + queda, 3)}, 0o600)
    try:
        yield
    finally:
        with contextlib.suppress(OSError):
            os.unlink(_ruta_cargando())


def _cargando() -> dict:
    datos = util.leer_json(_ruta_cargando(), {})
    return datos if _sigue(datos) and isinstance(datos.get("modelo"), str) else {}


def que_se_carga() -> str | None:
    """El modelo que se está encendiendo ahora en este Mac, si se sabe."""
    return _cargando().get("modelo")


def queda_para(ident: str, defecto: float) -> float:
    """Los segundos que `ident` puede esperar aún a que otro acabe: los que le dejó quien lo pidió o, si no lo pidió
    nadie, `defecto`."""
    datos = _cargando()
    if datos.get("modelo") != ident or not isinstance(datos.get("hasta"), int | float):
        return defecto
    return min(defecto, max(0.0, datos["hasta"] - time.time()))


def ocupado_desde(ident: str, desde: float) -> bool:
    """Si `ident` no llegó a cargar, de `desde` en adelante, porque otro modelo estaba respondiendo."""
    return _espera_desde(ident, desde).get("ocupado") is True


def otros_ocupantes() -> list[dict]:
    """Los programas con un modelo dentro que no son modelos de Brida, para el reparto: cuentan, pero no se apagan."""
    from . import programas_ajenos
    return [{"id": nombre_de_otro(p), "gib": p["ram_gib"], "ajeno": True, **({"puerto": p["puertos"][0]} if p["puertos"] else {})}
            for p in programas_ajenos.ahora()]


def nombre_de_otro(programa: dict) -> str:
    """Cómo se le llama en un motivo: «llama-server (Qwen4.gguf), abierto fuera de Brida»."""
    nombre = f"{programa['programa']} ({programa['modelo']})" if programa.get("modelo") else programa["programa"]
    return nombre if programa["de_brida"] else idioma.texto("programa_ajeno", programa=nombre)


def informe(ram_gib: float) -> dict:
    """Lo que tienen reservado juntos los modelos cargados frente al presupuesto del perfil activo, quién espera y qué otros
    programas ocupan sitio con un modelo. Los motivos se guardan con los identificadores y se enseñan con el nombre de cada
    modelo.

    `gib` y `suma_gib` son la reserva con la que se cargó cada uno, lo que puede llegar a ocupar. Lo que ocupan ahora mismo se
    mide aparte (`estado.estado_menu`)."""
    from . import estado, motivos_encendido, programas_ajenos
    datos = _leer()

    def motivo(entrada: dict) -> str | None:
        texto = entrada.get("motivo")
        return motivos_encendido.con_nombres(texto, estado.nombre_visible) if isinstance(texto, str) else texto

    todas = {i: e for i, e in sorted(datos["cargas"].items()) if _sigue(e)}
    cargas = {i: e for i, e in todas.items() if not e.get("prueba")}
    presupuesto = memoria.presupuesto_gib(ram_gib)
    otros = programas_ajenos.ahora()
    suma = sum(float(e.get("gib") or 0) for e in cargas.values()) + sum(p["ram_gib"] for p in otros)
    return {"presupuesto_gib": round(presupuesto, 1), "suma_gib": round(suma, 1), "cabe": suma <= presupuesto,
            "modelos": [{"id": i, "gib": round(float(e.get("gib") or 0), 1),
                         "configuracion": e.get("configuracion") or {}, "cambio": e.get("cambio"),
                         "motivo": motivo(e)} for i, e in cargas.items()],
            "otros_programas": otros,
            "esperas": [{"id": i, "motivo": motivo(e), "desde": e.get("desde")}
                        for i, e in sorted(datos["esperas"].items()) if i not in cargas and _espera_vigente(e, todas)]}
