"""Novedades de lo que le interesa a la persona, según lo que ha guardado de X.

`x-descubrir ver --json-stdin` {"version_contrato": 1}: lo ya encontrado, sin salir a la red.
`x-descubrir refrescar --json-stdin` {"version_contrato": 1}: lanza una búsqueda aparte, como mucho una por hora, y contesta
  como `ver`, con `buscando`. Lo recién fijado se busca sin esperar esa hora.
`x-descubrir decidir --json-stdin`: una de estas cuatro, y contesta como `ver`:
  {"version_contrato": 1, "id": "…", "decision": "guardado|descartado|visto|ninguna"}
  {"version_contrato": 1, "vistos": ["…", "…"]}, hasta 100 a la vez: los que no están en la lista se pasan por alto y lo guardado
    o descartado sigue igual
  {"version_contrato": 1, "interes": "Blood", "accion": "fijar|silenciar|quitar"}
  {"version_contrato": 1, "activo": false}

Los intereses se calculan en este Mac (`descubrir_x_intereses`) y se buscan en fuentes públicas, a las que solo va el nombre de
cada uno (`descubrir_x_fuentes`). La recogida la hace el vigilante, con todo ocioso y cada 12 h, o la persona con `refrescar`.
Viene apagado: hasta que la persona lo enciende (`activo: true`), nada de aquí sale a la red.

Dos archivos de estado, 0600: lo encontrado (`descubrir-x.json`), que solo escribe la recogida, y lo que decide la persona
(`descubrir-x-persona.json`). Lo descartado no vuelve, y lo que ya está guardado de X no se propone. Todo lo encontrado es
texto ajeno: sale limpio, recortado y como dato.
"""
from __future__ import annotations

import datetime as _dt
import logging
import math
import os
import subprocess
import sys
import time

from . import busqueda_web, categorias_x, descubrir_x_fuentes as fuentes, descubrir_x_intereses as gustos, guardados_x, novedades, rutas, util

_log = logging.getLogger(__name__)

VERSION_CONTRATO = VERSION_ARCHIVO = 1
CACHE, CERROJO = rutas.estado("descubrir-x.json"), rutas.estado("descubrir-x.lock")
PERSONA, CERROJO_PERSONA = rutas.estado("descubrir-x-persona.json"), rutas.estado("descubrir-x-persona.lock")
VIGENCIA_S, LIMITE_DEMANDA_S, PLAZO_TOTAL_S = 12 * 3600, 3600, 130.0
INTERESES_POR_PASADA, POR_INTERES, MAX_HALLAZGOS = 12, 6, 40
# Lo que ya no devuelve ninguna fuente se sigue enseñando un tiempo.
CONSERVAR_S = 21 * 86400
MAX_FIJADOS, MAX_SILENCIADOS, MAX_DECISIONES, MAX_VISTOS, MAX_ID = 30, 200, 3000, 100, 300
DECISIONES, ACCIONES = ("guardado", "descartado", "visto", "ninguna"), ("fijar", "silenciar", "quitar")


class ErrorDescubrir(ValueError):
    """El mensaje es nuestro, nunca el texto recibido."""

    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo = codigo


# ── Estado ─────────────────────────────────────────────────────────────────────────────────────────────────
def _persona() -> dict:
    """Lo que ha decidido la persona. Si no se entiende no se da por vacío: volvería lo descartado, y se perdería al escribir."""
    datos = util.leer_json(PERSONA)
    if datos is None and not os.path.exists(PERSONA):
        datos = {"version": VERSION_ARCHIVO}
    if not isinstance(datos, dict) or datos.get("version") != VERSION_ARCHIVO:
        raise ErrorDescubrir("ilegible", "No se pudo leer lo que elegiste en las novedades para ti. Vuelve a probar.")
    decisiones = datos.get("decisiones")
    return {"version": VERSION_ARCHIVO, "activo": datos.get("activo") is True,
            "fijados": guardados_x._textos(datos.get("fijados")), "silenciados": guardados_x._textos(datos.get("silenciados")),
            "decisiones": {k: v for k, v in decisiones.items() if isinstance(v, dict)} if isinstance(decisiones, dict) else {}}


def _cache() -> dict:
    datos = util.leer_json(CACHE, {}) or {}
    return datos if datos.get("version") == VERSION_ARCHIVO else {}


def _guardados() -> tuple[list[dict], list[dict], gustos.Guardado]:
    """(publicaciones, categorías, lo que ya tiene)."""
    try:
        elementos, descartados = guardados_x.leer_con_descartados()
        return elementos, guardados_x._categorias(), gustos.lo_guardado(elementos, descartados)
    except categorias_x.ErrorCategorias as error:
        raise ErrorDescubrir("ilegible", str(error)) from error
    except (OSError, ValueError, RecursionError) as error:
        raise ErrorDescubrir("ilegible", guardados_x.ILEGIBLE) from error


def _intereses(persona: dict, elementos: list[dict], categorias: list[dict], ahora: float, *, para_buscar: bool = False) -> list[gustos.Interes]:
    return gustos.calcular(elementos, categorias, fijados=persona["fijados"], silenciados=persona["silenciados"], ahora=ahora,
                           para_buscar=para_buscar)


def _en_marcha() -> bool:
    if not os.path.exists(CERROJO):
        return False
    with util.cerrojo(CERROJO, no_bloqueante=True, plazo_s=0.05) as cerrojo:
        return not cerrojo.adquirido


# ── Ver ────────────────────────────────────────────────────────────────────────────────────────────────────
def _respuesta(error: ErrorDescubrir | None = None, **campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "error" if error else "ok",
            "error": {"codigo": error.codigo, "mensaje": str(error)} if error else None, "activo": False, "actualizado": None,
            "buscando": False, "aviso": None, "proximo_permitido": None, "intereses": [], "silenciados": [], "hallazgos": [],
            "sin_respuesta": [], **campos}


def _ya_lo_tiene(hallazgo: dict, guardado: gustos.Guardado) -> bool:
    sitio, _, resto = str(hallazgo["id"]).partition(":")
    direccion = categorias_x.direccion(str(hallazgo.get("enlace") or ""))
    return sitio == "x" and resto in guardado.identificadores or direccion in guardado.direcciones


def _visibles(cache: dict, persona: dict, intereses: list[gustos.Interes], guardado: gustos.Guardado) -> list[dict]:
    decisiones = persona["decisiones"]
    callados = {gustos.clave(s) for s in persona["silenciados"]}
    fuera = {d.get("enlace") for d in decisiones.values() if d.get("decision") == "descartado"} - {None}
    vigentes = {i.clave for i in intereses}
    apartados = [{**d["hallazgo"], "decision": "guardado"} for d in decisiones.values()
                 if d.get("decision") == "guardado" and isinstance(d.get("hallazgo"), dict)]
    ids = {h.get("id") for h in apartados}
    propuestos = []
    for h in guardados_x._lista(cache.get("hallazgos")):
        clave = gustos.clave(str(h.get("interes") or ""))
        if h.get("id") in ids or h.get("enlace") in fuera or _decision(decisiones, h) == "descartado" \
                or clave in callados or clave not in vigentes or _ya_lo_tiene(h, guardado):
            continue
        propuestos.append({**h, "decision": None})
    campos = ("id", "clase", "titulo", "descripcion", "enlace", "fuente", "fecha", "datos", "interes")
    return [{**{campo: h.get(campo) for campo in campos}, "nuevo": str(h.get("id")) not in decisiones, "decision": h["decision"]}
            for h in [*propuestos, *apartados]]


def _decision(decisiones: dict, hallazgo: dict) -> str | None:
    return (decisiones.get(str(hallazgo.get("id"))) or {}).get("decision")


def ver(*, ahora: float | None = None) -> dict:
    momento = time.time() if ahora is None else ahora
    persona = _persona()
    elementos, categorias, guardado = _guardados()
    return _vista(persona, _cache(), _intereses(persona, elementos, categorias, momento), guardado)


def _vista(persona: dict, cache: dict, intereses: list[gustos.Interes], guardado: gustos.Guardado) -> dict:
    return _respuesta(
        activo=persona["activo"], actualizado=novedades._iso(float(cache["ts"])) if cache.get("ts") else None, buscando=_en_marcha(),
        intereses=[{"nombre": i.nombre, "peso": i.peso, "fijado": i.fijado} for i in intereses], silenciados=persona["silenciados"],
        hallazgos=_visibles(cache, persona, intereses, guardado), sin_respuesta=guardados_x._textos(cache.get("sin_respuesta")))


# ── Decidir ────────────────────────────────────────────────────────────────────────────────────────────────
def _sin(nombres: list[str], nombre: str) -> list[str]:
    return [n for n in nombres if gustos.clave(n) != gustos.clave(nombre)]


def _decidir_hallazgo(persona: dict, ident: object, decision: object, ahora: float) -> None:
    if not isinstance(ident, str) or len(ident) > MAX_ID or decision not in DECISIONES:
        raise ErrorDescubrir("entrada", f"«decision» debe ser una de estas: {', '.join(DECISIONES)}")
    decisiones = persona["decisiones"]
    hallazgo = next((h for h in guardados_x._lista(_cache().get("hallazgos")) if h.get("id") == ident), None) \
        or (decisiones.get(ident) or {}).get("hallazgo")
    if hallazgo is None and ident not in decisiones:
        raise ErrorDescubrir("entrada", "Esa novedad ya no está en la lista.")
    previa = decisiones.pop(ident, {})
    if decision == "ninguna":
        return
    decisiones[ident] = {"decision": decision, "ts": ahora, "enlace": (hallazgo or previa).get("enlace"),
                         **({"hallazgo": hallazgo} if decision == "guardado" and hallazgo else {})}
    _olvidar(decisiones)


def _olvidar(decisiones: dict) -> None:
    """Cada decisión se añade al final, así que las más antiguas son las primeras que se olvidan."""
    olvidables = [k for k, d in decisiones.items() if d.get("decision") == "visto"] + [
        k for k, d in decisiones.items() if d.get("decision") == "descartado"]
    for sobra in olvidables[:max(0, len(decisiones) - MAX_DECISIONES)]:
        del decisiones[sobra]


def _dar_por_vistos(persona: dict, idents: object, ahora: float) -> None:
    if not isinstance(idents, list) or len(idents) > MAX_VISTOS or not all(isinstance(i, str) and len(i) <= MAX_ID for i in idents):
        raise ErrorDescubrir("entrada", f"«vistos» debe ser una lista de hasta {MAX_VISTOS} novedades")
    decisiones, enlaces = persona["decisiones"], {h.get("id"): h.get("enlace") for h in guardados_x._lista(_cache().get("hallazgos"))}
    for ident in idents:
        if ident in enlaces and ident not in decisiones:
            decisiones[ident] = {"decision": "visto", "ts": ahora, "enlace": enlaces[ident]}
    _olvidar(decisiones)


def _decidir_interes(persona: dict, crudo: object, accion: object) -> None:
    nombre = gustos.nombre_valido(crudo) if isinstance(crudo, str) and len(crudo) <= 200 else None
    if nombre is None or accion not in ACCIONES:
        raise ErrorDescubrir("entrada", f"Se espera el nombre de un interés, de 2 a {gustos.MAX_NOMBRE} letras, y fijar, silenciar o quitar.")
    persona["fijados"], persona["silenciados"] = _sin(persona["fijados"], nombre), _sin(persona["silenciados"], nombre)
    destino, maximo = {"fijar": ("fijados", MAX_FIJADOS), "silenciar": ("silenciados", MAX_SILENCIADOS)}.get(str(accion), ("", 0))
    if destino:
        if len(persona[destino]) >= maximo:
            raise ErrorDescubrir("entrada", f"Ya hay {maximo}. Quita alguno para añadir otro.")
        persona[destino].append(nombre)


def decidir(entrada: dict, *, ahora: float | None = None) -> dict:
    momento = time.time() if ahora is None else ahora
    campos = set(entrada) - {"version_contrato"}
    with util.cerrojo(CERROJO_PERSONA, no_seguir=True, plazo_s=2.0) as turno:
        if not turno.adquirido:
            raise ErrorDescubrir("ocupado", "Hay otro cambio en marcha. Vuelve a probar.")
        persona = _persona()
        if campos == {"id", "decision"}:
            _decidir_hallazgo(persona, entrada["id"], entrada["decision"], momento)
        elif campos == {"vistos"}:
            _dar_por_vistos(persona, entrada["vistos"], momento)
        elif campos == {"interes", "accion"}:
            _decidir_interes(persona, entrada["interes"], entrada["accion"])
        elif campos == {"activo"} and isinstance(entrada["activo"], bool):
            persona["activo"] = entrada["activo"]
        else:
            raise ErrorDescubrir("entrada", "se espera id y decision, vistos, interes y accion, o activo")
        util.guardar_json(PERSONA, persona, modo=0o600)
    return ver(ahora=momento)


# ── Recoger ────────────────────────────────────────────────────────────────────────────────────────────────
def _por_buscar(cache: dict, intereses: list[gustos.Interes], ahora: float) -> tuple[list[gustos.Interes], bool]:
    """(lo que se puede buscar ya, si es una pasada entera). Dentro de la hora, solo lo fijado que nunca se ha buscado."""
    if not util.reciente(cache.get("ultimo_intento"), LIMITE_DEMANDA_S, ahora):
        return intereses[:INTERESES_POR_PASADA], True
    buscados = set(guardados_x._textos(cache.get("buscados")))
    return [i for i in intereses if i.fijado and i.clave not in buscados][:INTERESES_POR_PASADA], False


def _puntos(h: fuentes.Hallado, ahora: float) -> float:
    """Para ordenar: que interese, que se parezca, que guste a otros y que sea nuevo."""
    popularidad = min(1.0, math.log10(1 + h.popular * (10 if h.clase == "noticia" else 0.1 if h.clase == "modelo" else 1)) / 4)
    dias = max(0.0, ahora - (_segundos(h.fecha) or 0.0)) / 86400
    return round((0.3 + 0.7 * h.interes.peso) * (0.4 * h.parecido + 0.3 * popularidad + 0.3 * 0.5 ** (dias / 30)), 4)


def _segundos(fecha: str | None) -> float | None:
    try:
        momento = _dt.datetime.fromisoformat(fecha) if fecha else None
    except ValueError:
        return None
    return (momento if momento.tzinfo else momento.replace(tzinfo=_dt.timezone.utc)).timestamp() if momento else None


def recoger(*, ahora: float | None = None) -> dict:
    """Una pasada por las fuentes. Una que falla no borra lo que ya había dado; lo dice `sin_respuesta`."""
    momento = time.time() if ahora is None else ahora
    try:
        return _recoger(momento)
    except Exception as error:
        # Sin apuntarlo, el vigilante lo repetiría en cada vuelta.
        _log.warning("descubrir: la búsqueda no se completó: %s", type(error).__name__)
        util.guardar_json(CACHE, {**_cache(), "version": VERSION_ARCHIVO, "ultimo_intento": momento}, modo=0o600)
        raise


def _recoger(momento: float) -> dict:
    persona, previa = _persona(), _cache()
    if not persona["activo"]:
        return previa
    elementos, categorias, guardado = _guardados()
    todos = _intereses(persona, elementos, categorias, momento, para_buscar=True)
    buscar, entera = _por_buscar(previa, todos, momento)
    salidas = busqueda_web._a_la_vez([lambda f=f: f(buscar, momento) for _, f in fuentes.FUENTES], PLAZO_TOTAL_S) if buscar else []
    sin_respuesta, hallados = [], []
    for (nombre, _), salida in zip(fuentes.FUENTES, salidas):
        dados, fallo = salida if isinstance(salida, tuple) else ([], True)
        hallados += dados
        if fallo:
            sin_respuesta.append(nombre)
    nuevos = _sin_repetir(fuentes.elegir(hallados), todos, momento)
    antes = {h.get("id"): h for h in guardados_x._lista(previa.get("hallazgos"))}
    lista = [{**h, "visto_en": (antes.get(h["id"]) or h)["visto_en"]} for h in nuevos]
    vigentes, dados_ahora = {i.clave for i in todos}, {h["id"] for h in nuevos} | {h["enlace"] for h in nuevos}
    lista += [h for h in antes.values() if h.get("id") not in dados_ahora and h.get("enlace") not in dados_ahora
              and gustos.clave(str(h.get("interes") or "")) in vigentes and util.reciente(h.get("visto_en"), CONSERVAR_S, momento)]
    claves = [i.clave for i in buscar]
    datos = {"version": VERSION_ARCHIVO, "ts": momento if entera or not previa.get("ts") else previa["ts"],
             "ultimo_intento": momento if entera else previa.get("ultimo_intento"),
             "buscados": claves if entera else [*guardados_x._textos(previa.get("buscados")), *claves],
             "sin_respuesta": sin_respuesta, "hallazgos": _los_mejores([h for h in lista if not _ya_lo_tiene(h, guardado)], persona)}
    util.guardar_json(CACHE, datos, modo=0o600)
    return datos


def _sin_repetir(hallados: list[fuentes.Hallado], intereses: list[gustos.Interes], ahora: float) -> list[dict]:
    """Cada cosa una vez, con el interés que nombra. Una noticia que solo enlaza un repositorio ya hallado sobra."""
    unicos: dict[str, dict] = {}
    orden = {"repositorio": 0, "modelo": 1, "articulo": 2, "noticia": 3, "publicacion": 4}
    for h in sorted(hallados, key=lambda h: (orden[h.clase], -_puntos(h, ahora))):
        if h.del_dueno:
            h.interes = next((i for i in intereses if not i.dueno and fuentes._nombra(i, h.texto)), h.interes)
        direccion = categorias_x.direccion(h.enlace)
        if direccion not in unicos:
            unicos[direccion] = {
                "id": h.id, "clase": h.clase, "titulo": h.titulo, "descripcion": h.descripcion, "enlace": h.enlace, "fuente": h.fuente,
                "fecha": h.fecha, "datos": {k: v for k, v in h.datos.items() if v not in (None, "")}, "interes": h.interes.nombre,
                "puntos": _puntos(h, ahora), "visto_en": ahora}
    return list(unicos.values())


def _los_mejores(hallazgos: list[dict], persona: dict) -> list[dict]:
    """Pocos y repartidos. Lo descartado no ocupa el sitio de otro."""
    decisiones, por_interes, salida = persona["decisiones"], {}, []
    for h in sorted(hallazgos, key=lambda h: h.get("puntos") or 0.0, reverse=True):
        clave = gustos.clave(str(h.get("interes") or ""))
        if _decision(decisiones, h) in ("descartado", "guardado") or por_interes.get(clave, 0) >= POR_INTERES:
            continue
        por_interes[clave] = por_interes.get(clave, 0) + 1
        salida.append(h)
    return salida[:MAX_HALLAZGOS]


def _lanzar(lanzar=None) -> bool:
    """El que lanza toma el cerrojo y se lo pasa al hijo: entre comprobar y recoger nadie más puede lanzar otra."""
    os.makedirs(os.path.dirname(CERROJO), exist_ok=True)
    with util.cerrojo(CERROJO, no_bloqueante=True, plazo_s=0.05) as cerrojo:
        if not cerrojo.adquirido:
            return False
        raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        entorno = novedades.entorno_minimo(PYTHONPATH=os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p))
        (lanzar or subprocess.Popen)(
            rutas.orden_python("gestor_modelos.descubrir_x", "--recoger", "--cerrojo-fd", str(cerrojo.descriptor)),
            start_new_session=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            cwd=rutas.cwd_seguro(), env=entorno, pass_fds=(cerrojo.descriptor,))
    return True


def refrescar(*, ahora: float | None = None, lanzar=None) -> dict:
    momento = time.time() if ahora is None else ahora
    persona, cache = _persona(), _cache()
    if not persona["activo"]:
        return {**ver(ahora=momento), "aviso": "Las novedades para ti están apagadas."}
    leido = _guardados()
    buscar, entera = _por_buscar(cache, intereses := _intereses(persona, *leido[:2], momento), momento)
    salida = _vista(persona, cache, intereses, leido[2])
    if not buscar and entera:
        return {**salida, "aviso": "Todavía no hay intereses que buscar. Guarda publicaciones de X o fija un interés."}
    if not buscar:
        return {**salida, "aviso": "Solo se puede buscar una vez por hora.",
                "proximo_permitido": novedades._iso(float(cache["ultimo_intento"]) + LIMITE_DEMANDA_S)}
    return {**salida, "buscando": True, "aviso": None if _lanzar(lanzar) else "Ya hay una búsqueda en marcha."}


def quizas_recoger(ocioso: bool, *, ahora: float | None = None, lanzar=None) -> bool:
    """Para los extras del vigilante: con todo ocioso, cada 12 h y si la persona no lo ha apagado."""
    momento = time.time() if ahora is None else ahora
    if not ocioso or util.reciente(_cache().get("ultimo_intento"), VIGENCIA_S, momento):
        return False
    archivo = rutas.guardados_x()
    try:
        persona = _persona()
    except ErrorDescubrir:   # lo dice `ver`; aquí se repetiría en cada vuelta
        return False
    if not persona["activo"] or archivo is None or not (persona["fijados"] or os.path.exists(archivo)):
        return False
    return _lanzar(lanzar)


# ── La orden ───────────────────────────────────────────────────────────────────────────────────────────────
def despachar(argv: list[str], entrada: object) -> dict:
    try:
        if len(argv) != 2 or argv[0] not in ("ver", "refrescar", "decidir") or argv[1] != "--json-stdin":
            raise ErrorDescubrir("orden", "uso: x-descubrir ver|refrescar|decidir --json-stdin")
        if not isinstance(entrada, dict) or entrada.get("version_contrato") != VERSION_CONTRATO:
            raise ErrorDescubrir("entrada", "versión de contrato no admitida")
        if argv[0] == "decidir":
            return decidir(entrada)
        if set(entrada) != {"version_contrato"}:
            raise ErrorDescubrir("entrada", "la entrada tiene campos desconocidos")
        return ver() if argv[0] == "ver" else refrescar()
    except ErrorDescubrir as error:
        fallo = error
    except OSError:
        fallo = ErrorDescubrir("ilegible", "No se pudo leer o guardar el estado de las novedades para ti. Vuelve a probar.")
    return _respuesta(fallo, activo=(util.leer_json(PERSONA, {}) or {}).get("activo") is True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--recoger"]:
        if sys.argv[2:3] == ["--cerrojo-fd"] and len(sys.argv) == 4 and sys.argv[3].isdigit():
            recoger()   # el cerrojo viene tomado por quien lanzó (descriptor heredado)
        else:
            with util.cerrojo(CERROJO, no_bloqueante=True, plazo_s=0.05) as _cerrojo:
                if _cerrojo.adquirido:
                    recoger()
