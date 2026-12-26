"""Brida aplica sola lo que aprende del uso, de un cambio en un cambio y con vuelta atrás.

Solo mueve dos mandos: cuántas peticiones atiende un modelo a la vez y el tope de memoria de su motor. El contexto,
la calidad y la visión no se tocan, ni nada de lo que fijó la persona. Decide con `registro_uso`:

- se quedó sin memoria varias veces con la misma configuración: cambia el tope o atiende menos a la vez;
- otra configuración que ya se usó rinde claramente mejor: vuelve a ella;
- las peticiones esperan turno a menudo y hay memoria: atiende una más.

Cada cambio queda a prueba. Con respuestas suficientes se compara con lo de antes, solo entre peticiones parecidas (las
mismas a la vez, tamaños similares, solo o acompañado): si empeora se deshace y no se repite en un mes. Entre dos
cambios del mismo modelo pasa al menos un día. Una carga recortada para convivir no enseña nada de la configuración.

`autoajustes.json` guarda, por modelo, la configuración de la que partió (`base`) y los `cambios` vigentes. Se aplican
al arrancar solo si el modelo arrancaría con esa misma `base`: si la persona, el catálogo o el perfil cambian algo, lo
aprendido deja de valer. El reparto entre modelos que conviven va después y manda.
"""
from __future__ import annotations

import math
import os
import time
from collections.abc import Callable

from . import convivencia, hardware, idioma, memoria, registro_uso, rutas, util

VENTANA_S = 14 * 86400        # lo que se mira hacia atrás
ENTRE_CAMBIOS_S = 86400       # un cambio como mucho por modelo y día
VETO_S = 30 * 86400           # lo que se deshizo no se repite en un mes
CADA_S = 1800                 # leer el registro entero no hace falta en cada pasada del vigilante
MIN_CELDA, MIN_COMPARABLES = 5, 20
MEJORA, PEOR, PEOR_SIN_MEMORIA = 1.10, 0.95, 0.70
TTFT_PEOR, TTFT_NOTABLE_S = 1.25, 0.3
CORTES_REPETIDOS = 3
COLA_MIN, COLA_PROPORCION = 30, 0.30
MAX_RANURAS = 8
MAX_HISTORIAL = 40
RANURAS = "parallel_slots"
# Motores que reciben las peticiones simultáneas al arrancar; los de tope propio las reparten dentro de él.
CON_RANURAS = frozenset({"llamacpp", "llamacpp-prism", "qwegn", *memoria.CAMPO_TOPE})


# ── El estado ────────────────────────────────────────────────────────────────────────────────────────────────
def _ruta() -> str:
    return rutas.estado("autoajustes.json")


def _leer() -> dict:
    datos = util.leer_json(_ruta(), {})
    datos = datos if isinstance(datos, dict) else {}
    vacio = {"modelos": {}, "recargar": {}, "historial": [], "excluidos": [], "revisado": 0}
    return {k: datos[k] if isinstance(datos.get(k), type(v)) else v for k, v in vacio.items()}


def _guardar(datos: dict) -> None:
    datos["historial"] = datos["historial"][-MAX_HISTORIAL:]
    util.guardar_json(_ruta(), datos, 0o600)


def _turno() -> util.cerrojo:
    return util.cerrojo(_ruta() + ".lock")


# ── Al arrancar ──────────────────────────────────────────────────────────────────────────────────────────────
def _por_peticion(motor: str, base: dict, cambios: dict) -> bool:
    """Si al atender a más hay que pedir el contexto de cada una: si no, el motor repartiría entre ellas el que hay."""
    return (motor not in memoria.CAMPO_TOPE and RANURAS in cambios
            and int(cambios[RANURAS]) > int(base.get(RANURAS) or 1))


def _con(base: dict, cambios: dict) -> dict:
    """La configuración con la que arranca un modelo que partía de `base`."""
    extra = {"por_peticion": True} if _por_peticion(str(base.get("motor")), base, cambios) else {}
    return {**base, **cambios, **extra}


def _valores(entrada: dict) -> dict:
    return {campo: c["valor"] for campo, c in entrada["cambios"].items()}


def aplicar(ident: str, spec: dict, fijados: set[str]) -> dict:
    """La spec definitiva de `ident` con lo aprendido. Aplicarlo dos veces no cambia nada."""
    entrada = _leer()["modelos"].get(ident)
    if not entrada or fijados & set(entrada["cambios"]) or convivencia.configuracion(spec) != entrada["base"]:
        return spec
    cambios = _valores(entrada)
    por_peticion = _por_peticion(str(spec.get("motor") or "llamacpp"), entrada["base"], cambios)
    return {**spec, **cambios, **({"contexto_por_peticion": True} if por_peticion else {})}


# ── Comparar ─────────────────────────────────────────────────────────────────────────────────────────────────
def _tamano(tokens) -> int:
    """El cubo de un tamaño: cada uno abarca cuatro veces más que el anterior."""
    return (max(int(tokens or 0), 0).bit_length() + 1) // 2


def _celdas(peticiones: list[dict]) -> dict[tuple, list[dict]]:
    celdas: dict[tuple, list[dict]] = {}
    for p in peticiones:
        if (p.get("completion_tokens") or 0) > 0 and (p.get("total_s") or 0) > 0 and p.get("simultaneas"):
            nuevos = int(p.get("prompt_tokens") or 0) - int(p.get("cached_tokens") or 0)
            clave = (p["simultaneas"], _tamano(nuevos), _tamano(p["completion_tokens"]), bool(p.get("con")))
            celdas.setdefault(clave, []).append(p)
    return celdas


def _mediana(valores: list[float]) -> float:
    return sorted(valores)[len(valores) // 2]


def comparar(antes: list[dict], despues: list[dict]) -> dict | None:
    """Cuánto rinde `despues` frente a `antes`, o None si no hay bastantes peticiones parecidas a los dos lados.

    El rendimiento son los tokens de la respuesta entre todo lo que tardó, espera incluida: si solo contara la
    generación, atender a menos parecería siempre mejor. `razon` y `ttft` son medias ponderadas por celda."""
    a, d = _celdas(antes), _celdas(despues)
    pesos = {c: min(len(a[c]), len(d[c])) for c in a.keys() & d.keys() if min(len(a[c]), len(d[c])) >= MIN_CELDA}
    n = sum(pesos.values())
    if n < MIN_COMPARABLES:
        return None

    def media(f: Callable[[tuple], float]) -> float:
        return math.exp(sum(peso * math.log(f(c)) for c, peso in pesos.items()) / n)

    def ritmo(lado: dict, c: tuple) -> float:
        return _mediana([p["completion_tokens"] / p["total_s"] for p in lado[c]])

    def primer_token(lado: dict, c: tuple) -> float | None:
        valores = [p["ttft_s"] for p in lado[c] if p.get("ttft_s")]
        return _mediana(valores) if valores else None

    def espera(c: tuple) -> float:
        t0, t1 = primer_token(a, c), primer_token(d, c)
        return t1 / t0 if t0 and t1 and abs(t1 - t0) >= TTFT_NOTABLE_S else 1.0
    antes_tok_s = media(lambda c: ritmo(a, c))
    despues_tok_s = media(lambda c: ritmo(d, c))
    return {"n": n, "antes": round(antes_tok_s, 1), "despues": round(despues_tok_s, 1),
            "razon": despues_tok_s / antes_tok_s, "ttft": media(espera)}


def _suyas(lineas: list[dict], ident: str, configuracion: dict, desde: float, hasta: float = math.inf) -> list[dict]:
    return [e for e in lineas if e.get("modelo") == ident and e.get("configuracion") == configuracion
            and not e.get("ajustada") and desde <= e["ts"] < hasta]


def _falta_sitio(corte: dict) -> bool:
    """Si lo que falló es que esa configuración pide demasiado. Que la guardia la rechace con otros modelos cargados
    no dice nada de ella: de eso se ocupa el reparto."""
    return (corte.get("tipo") == registro_uso.SIN_MEMORIA
            or (corte.get("tipo") == registro_uso.CARGA_RECHAZADA and not corte.get("con")))


# ── Decidir ──────────────────────────────────────────────────────────────────────────────────────────────────
def _tope(motor: str, gib: int):
    return f"{gib}G" if memoria.CAMPO_TOPE[motor] == "max_memoria" else gib


def decidir(ident: str, base: dict, vigentes: dict, *, fijados: set[str], vetados: list[tuple], peticiones: list[dict],
            cortes: list[dict], desde: float, ram_gib: float, presupuesto: float, libre: float,
            prevision: Callable[[dict], float | None]) -> dict | None:
    """El cambio que toca en `ident`, o None: `{campo, valor, antes, despues, clave, valores}`.

    `vigentes` son los cambios que ya tiene, `libre` lo que dejan los demás modelos cargados y `prevision` lo que
    ocuparía una configuración con una sola petición o con todas (`memoria.spec_total`)."""
    actual = _con(base, vigentes)
    motor = str(actual.get("motor"))
    campo_tope = memoria.CAMPO_TOPE.get(motor)
    tope = memoria.tope_propio_gib(actual, ram_gib) if campo_tope and actual.get(campo_tope) else None
    ranuras = actual.get(RANURAS) if motor in CON_RANURAS else None
    mueve_tope = tope is not None and campo_tope not in fijados
    mueve_ranuras = isinstance(ranuras, int) and RANURAS not in fijados

    def total(configuracion: dict) -> float | None:
        return prevision(memoria.spec_total({**configuracion,
                                             "contexto_por_peticion": configuracion.get("por_peticion")}))

    def caben_dentro(configuracion: dict) -> bool:
        """Si sus peticiones a contexto completo caben en el tope de su motor. En Splash lo comparten: una más no
        pide más."""
        if motor not in memoria.TOPE_SIN_COMPARTIR:
            return True
        previsto, limite = total(configuracion), memoria.tope_propio_gib(configuracion, ram_gib)
        return previsto is not None and limite is not None and previsto <= limite

    def propuesta(campo: str, valor, despues, antes, clave: str, **valores) -> dict | None:
        if (campo, valor) in vetados:
            return None
        return {"campo": campo, "valor": valor, "antes": str(antes), "despues": str(despues), "clave": clave,
                "valores": {k: str(v) for k, v in valores.items()}}

    # Se quedó sin memoria varias veces así.
    sin_sitio = [c for c in _suyas(cortes, ident, actual, desde) if _falta_sitio(c)]
    if len(sin_sitio) >= CORTES_REPETIDOS:
        if mueve_tope:
            cableada = [float(c["wired_gib"]) for c in sin_sitio if c.get("wired_gib")]
            lleno = not cableada or _mediana(cableada) >= 0.9 * presupuesto
            minimo = prevision(memoria.dentro_del_tope(actual))
            nuevo = tope
            while True:
                # Con el equipo lleno, el motor tiene que pedir menos; con sitio de sobra, lo que sobraba era el tope.
                nuevo = math.floor(nuevo * 0.85) if lleno else min(math.floor(nuevo * 1.15), math.floor(libre))
                if (lleno and (minimo is None or nuevo < max(minimo, 1))) or (not lleno and nuevo <= tope):
                    break
                clave = "autoajuste_menos_tope" if lleno else "autoajuste_mas_tope"
                if p := propuesta(campo_tope, _tope(motor, nuevo), nuevo, f"{tope:g}", clave, n=len(sin_sitio)):
                    return p
                if not lleno:
                    break
        elif mueve_ranuras and campo_tope is None and actual.get("por_peticion"):
            for menos in range(ranuras - 1, 0, -1):
                if p := propuesta(RANURAS, menos, menos, ranuras, "autoajuste_menos_ranuras", n=len(sin_sitio)):
                    return p
        return None

    # Otra configuración que ya se usó y que solo se diferencia en uno de los dos mandos.
    propias = _suyas(peticiones, ident, actual, desde)
    mejores = []
    probadas = {repr(sorted(c.items())): c for p in peticiones if p.get("modelo") == ident
                and isinstance(c := p.get("configuracion"), dict)}
    for otra in probadas.values():
        distintos = {k for k in otra.keys() | actual.keys() if otra.get(k) != actual.get(k)}
        distintos -= {"por_peticion"} if RANURAS in distintos and campo_tope is None else set()
        campo = next(iter(distintos)) if len(distintos) == 1 else None
        if not ((campo == campo_tope and mueve_tope) or (campo == RANURAS and mueve_ranuras)) or not otra.get(campo):
            continue
        if otra != _con(base, {**vigentes, campo: otra[campo]}) or _suyas(cortes, ident, otra, desde):
            continue
        otro_tope = memoria.tope_propio_gib(otra, ram_gib)
        ocupa = otro_tope if campo_tope else total(otra)
        medida = comparar(propias, _suyas(peticiones, ident, otra, desde))
        if campo == RANURAS and otra[campo] > ranuras and not caben_dentro(otra):
            continue
        if ocupa is None or ocupa > libre or medida is None or medida["razon"] < MEJORA or medida["ttft"] > TTFT_PEOR:
            continue
        antes, despues = (ranuras, otra[campo]) if campo == RANURAS else (f"{tope:g}", f"{otro_tope:g}")
        clave = "autoajuste_medida_ranuras" if campo == RANURAS else "autoajuste_medida_tope"
        if p := propuesta(campo, otra[campo], despues, antes, clave, n=medida["n"],
                          antes_tok_s=f"{medida['antes']:g}", despues_tok_s=f"{medida['despues']:g}"):
            mejores.append((medida["razon"], p))
    if mejores:
        return max(mejores, key=lambda m: m[0])[1]

    # Esperan turno a menudo y cabe una más sin recortar el contexto de nadie.
    if mueve_ranuras and ranuras < MAX_RANURAS and len(propias) >= COLA_MIN:
        en_cola = sum(1 for p in propias if int(p.get("simultaneas") or 1) > ranuras) / len(propias)
        if en_cola >= COLA_PROPORCION:
            una_mas = _con(base, {**vigentes, RANURAS: ranuras + 1})
            if campo_tope:
                cabe = caben_dentro(una_mas)
            else:
                previsto = total(una_mas)
                cabe = (ranuras == 1 or bool(actual.get("por_peticion"))) and previsto is not None and previsto <= libre
            if cabe:
                return propuesta(RANURAS, ranuras + 1, ranuras + 1, ranuras, "autoajuste_cola",
                                 cola=round(en_cola * 100), n=len(propias))
    return None


def juzgar(ident: str, entrada: dict, campo: str, peticiones: list[dict], cortes: list[dict]) -> dict | None:
    """Cómo le va al cambio a prueba: `{"resultado": "confirmado"|"revertido", "medida"}`, o None si aún no se sabe."""
    cambio = entrada["cambios"][campo]
    ahora = _con(entrada["base"], _valores(entrada))
    sin_el = {k: v for k, v in _valores(entrada).items() if k != campo}
    if cambio.get("previo"):
        sin_el[campo] = cambio["previo"]["valor"]
    desde = cambio["desde"]
    por_memoria = cambio["clave"] in ("autoajuste_menos_tope", "autoajuste_mas_tope", "autoajuste_menos_ranuras")
    nuevos = _suyas(cortes, ident, ahora, desde)
    sin_sitio = sum(_falta_sitio(c) for c in nuevos)
    rotos = sum(c.get("tipo") in (registro_uso.ARRANQUE_FALLIDO, registro_uso.CAIDA) for c in nuevos)
    if rotos or sin_sitio >= (2 if por_memoria else 1):
        return {"resultado": "revertido", "medida": {"cortes": sin_sitio + rotos}}
    medida = comparar(_suyas(peticiones, ident, _con(entrada["base"], sin_el), desde - VENTANA_S, desde),
                      _suyas(peticiones, ident, ahora, desde))
    if medida is None:
        return None
    # A cambio de no quedarse sin memoria se acepta ir algo más despacio.
    peor = medida["razon"] < (PEOR_SIN_MEMORIA if por_memoria else PEOR)
    peor = peor or (not por_memoria and medida["ttft"] > TTFT_PEOR)
    return {"resultado": "revertido" if peor else "confirmado",
            "medida": {"n": medida["n"], "antes": medida["antes"], "despues": medida["despues"]}}


# ── La pasada ────────────────────────────────────────────────────────────────────────────────────────────────
def _archivar(datos: dict, ident: str, campo: str, resultado: str, ahora: float, medida: dict | None = None) -> None:
    """Quita el cambio de `campo` y lo deja en el historial."""
    entrada = datos["modelos"][ident]
    cambio = entrada["cambios"].pop(campo)
    datos["historial"].append({
        "id": ident, "motor": entrada["base"].get("motor"), "campo": campo, "resultado": resultado,
        **{k: cambio[k] for k in ("valor", "antes", "despues", "clave", "valores", "desde")},
        "medida": medida or cambio.get("medida"), "hasta": int(ahora)})
    if resultado == "revertido" and cambio.get("previo"):
        entrada["cambios"][campo] = cambio["previo"]
    if not entrada["cambios"]:
        del datos["modelos"][ident]


def _vetados(datos: dict, ident: str, motor, ahora: float) -> list[tuple]:
    return [(h["campo"], h["valor"]) for h in datos["historial"]
            if h["id"] == ident and h["motor"] == motor and h["resultado"] in ("revertido", "deshecho")
            # reloj: un ajuste que se deshizo sigue vetado
            and ahora - h["hasta"] < VETO_S]


def _ultimo_cambio(datos: dict, ident: str) -> float:
    fechas = [c["desde"] for c in (datos["modelos"].get(ident) or {"cambios": {}})["cambios"].values()]
    return max(fechas + [h["hasta"] for h in datos["historial"] if h["id"] == ident], default=0)


def _prevision(ident: str, spec: dict) -> Callable[[dict], float | None]:
    def prever(configuracion: dict) -> float | None:
        completa = {**spec, **configuracion}
        modelo = memoria.modelo(ident, completa, configuracion.get("motor"))
        return memoria.gib(modelo, int(configuracion.get("contexto") or 0))
    return prever


def _revisar_modelo(datos: dict, ident: str, carga: dict, peticiones: list[dict], cortes: list[dict], ahora: float,
                    *, spec: dict, ram_gib: float, presupuesto: float, libre: float) -> dict | None:
    configuracion = carga.get("configuracion")
    if not isinstance(configuracion, dict) or carga.get("cambio") or ident in datos["excluidos"]:
        return None
    entrada = datos["modelos"].get(ident)
    if entrada:
        campo = next((c for c, v in entrada["cambios"].items() if v["estado"] == "probando"), None)
        if carga["desde"] > _ultimo_cambio(datos, ident) and configuracion != _con(entrada["base"], _valores(entrada)):
            for c in list(entrada["cambios"]):   # arrancó con otra base: la persona, el catálogo o el perfil cambiaron
                _archivar(datos, ident, c, "caducado", ahora)
            return {"id": ident, "resultado": "caducado"}
        if campo:
            juicio = juzgar(ident, entrada, campo, peticiones, cortes)
            if juicio is None:
                return None
            if juicio["resultado"] == "confirmado":
                entrada["cambios"][campo].update(estado="confirmado", medida=juicio["medida"])
            else:
                _archivar(datos, ident, campo, "revertido", ahora, juicio["medida"])
                datos["recargar"][ident] = int(ahora)
            return {"id": ident, "campo": campo, "resultado": juicio["resultado"]}
    if util.reciente(_ultimo_cambio(datos, ident), ENTRE_CAMBIOS_S, ahora) or ident in datos["recargar"]:
        return None   # muy pronto, o el último cambio aún no se ha cargado
    base = entrada["base"] if entrada else configuracion
    vigentes = _valores(entrada) if entrada else {}
    cambio = decidir(ident, base, vigentes, fijados=set(carga.get("fijados") or ()),
                     vetados=_vetados(datos, ident, base.get("motor"), ahora), peticiones=peticiones, cortes=cortes,
                     desde=ahora - VENTANA_S, ram_gib=ram_gib, presupuesto=presupuesto, libre=libre,
                     prevision=_prevision(ident, spec))
    if cambio is None:
        return None
    entrada = datos["modelos"].setdefault(ident, {"base": base, "cambios": {}})
    previo = entrada["cambios"].get(cambio["campo"])
    entrada["cambios"][cambio["campo"]] = {
        **cambio, "estado": "probando", "desde": int(ahora), "medida": None,
        "previo": {**previo, "previo": None} if previo else None}
    datos["recargar"][ident] = int(ahora)
    return {"id": ident, "campo": cambio["campo"], "resultado": "probando", "despues": cambio["despues"]}


def revisar(*, ahora: float | None = None) -> list[dict]:
    """Una pasada: juzga lo que está a prueba y, si toca, cambia algo. Devuelve lo que ha hecho."""
    ahora = time.time() if ahora is None else ahora
    if util.reciente(_leer()["revisado"], CADA_S, ahora):
        return []
    with _turno():
        datos = _leer()
        cargas = convivencia.ultimas()
        datos["recargar"] = {i: t for i, t in datos["recargar"].items()
                             if i in cargas and cargas[i].get("desde", 0) <= t}
        hechos = []
        if cargas:
            desde = ahora - 2 * VENTANA_S
            peticiones, cortes = registro_uso.peticiones(desde), registro_uso.cortes(desde)
            ram = float((hardware.perfil() or {}).get("ram_gib") or 0.0)
            presupuesto = memoria.presupuesto_gib(ram)
            ocupa = {i: float(e.get("gib") or 0) for i, e in convivencia.vivas().items()}
            de_otros = sum(o["gib"] for o in convivencia.otros_ocupantes())
            catalogo = memoria.catalogo()
            for ident, carga in sorted(cargas.items()):
                if ident in catalogo and ram > 0:
                    hecho = _revisar_modelo(datos, ident, carga, peticiones, cortes, ahora, spec=catalogo[ident],
                                            ram_gib=ram, presupuesto=presupuesto,
                                            libre=presupuesto - de_otros
                                            - sum(g for i, g in ocupa.items() if i != ident))
                    if hecho:
                        hechos.append(hecho)
        datos["revisado"] = int(ahora)
        _guardar(datos)
    return hechos


def por_recargar() -> list[str]:
    """Los modelos cargados con una configuración que ya no es la suya: se recargan cuando nadie los usa."""
    cargas = convivencia.vivas()
    return sorted(i for i, t in _leer()["recargar"].items() if i in cargas and cargas[i].get("desde", 0) <= t)


# ── Lo que ve y decide la persona ────────────────────────────────────────────────────────────────────────────
def _quitar(datos: dict, ident: str) -> bool:
    entrada = datos["modelos"].get(ident)
    if not entrada:
        return False
    ahora = time.time()
    for campo in list(entrada["cambios"]):
        _archivar(datos, ident, campo, "deshecho", ahora)
    datos["recargar"][ident] = int(ahora)
    return True


def deshacer(ident: str) -> None:
    """Vuelve a la configuración de la que partió. Lo deshecho no se repite en un mes."""
    with _turno():
        datos = _leer()
        if not _quitar(datos, ident):
            raise ValueError(f"no hay ningún ajuste automático que deshacer en {ident}")
        _guardar(datos)


def excluir(ident: str, excluido: bool = True) -> None:
    """Con `excluido`, deja el modelo como estaba y no vuelve a ajustarlo; sin él, puede volver a hacerlo."""
    if ident not in memoria.catalogo():
        raise ValueError(f"modelo desconocido: {ident}")
    with _turno():
        datos = _leer()
        if excluido:
            _quitar(datos, ident)
        datos["excluidos"] = sorted({*datos["excluidos"], ident} if excluido else {*datos["excluidos"]} - {ident})
        _guardar(datos)


def _textos(cambio: dict) -> dict:
    medida = cambio.get("medida")
    if not medida:
        texto = None
    elif "cortes" in medida:
        texto = idioma.texto("autoajuste_cortes", n=str(medida["cortes"]))
    else:
        texto = idioma.texto("autoajuste_medida", **{k: f"{v:g}" for k, v in medida.items()})
    return {"campo": cambio["campo"], "antes": cambio["antes"], "despues": cambio["despues"], "desde": cambio["desde"],
            "motivo": idioma.texto(cambio["clave"], antes=cambio["antes"], despues=cambio["despues"],
                                   **cambio["valores"]), "medida": texto}


def informe() -> dict:
    """Qué ajustó Brida, cuándo, por qué y con qué medida; lo que deshizo y los modelos que no ajusta."""
    datos = _leer()
    return {"modelos": [{"id": i, **_textos(c), "estado": c["estado"]}
                        for i, e in sorted(datos["modelos"].items()) for _, c in sorted(e["cambios"].items())],
            "historial": [{"id": h["id"], **_textos(h), "resultado": h["resultado"], "hasta": h["hasta"]}
                          for h in reversed(datos["historial"][-10:])],
            "excluidos": datos["excluidos"]}
