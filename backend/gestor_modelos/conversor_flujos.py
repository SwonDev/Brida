"""Pasa un flujo de ComfyUI del formato de su interfaz al que ejecuta su servidor.

Es lo que hace la interfaz al pulsar «Ejecutar»: despliega los subgrafos, sigue los desvíos (Reroute), aplica los nodos
silenciados y puenteados, y pone nombre a los valores de cada control con la ficha del nodo (`nodos_comfyui`). Aquí no se
ejecuta ni se carga nada. Si un valor no encaja con su ficha, `NoConvertible`: mejor no ejecutar que ejecutar otra cosa.
"""
from __future__ import annotations

ANOTACIONES = ("Note", "MarkdownNote")
SILENCIADO, PUENTEADO = 2, 4
TRAS_LA_SEMILLA = {"fixed", "increment", "decrement", "randomize", "increment-wrap"}
COMBO_DINAMICO, GRUPO_DINAMICO = "COMFY_DYNAMICCOMBO_V3", "COMFY_DYNAMICGROUP_V3"
CON_CONTROL = {"INT", "FLOAT", "STRING", "BOOLEAN", "COMBO", COMBO_DINAMICO, GRUPO_DINAMICO, "IMAGECOMPARE", "LOAD_3D"}
VACIOS = {"INT": 0, "FLOAT": 0, "STRING": "", "BOOLEAN": False}
SOLO_PANTALLA = ("PreviewAny", "ImageCompare", "SaveGLB")   # su último valor guardado es la vista previa
ENTRADA_SUBGRAFO, MAX_PROFUNDIDAD, MAX_NODOS = -10, 8, 2000


class NoConvertible(ValueError):
    """El flujo usa algo que este conversor no sabe pasar. El mensaje es para el registro, no para la pantalla."""


class _Valor:
    """El valor fijo de un control, propio o llegado por un cable desde un subgrafo o un nodo primitivo."""

    def __init__(self, valor):
        self.valor = valor

    def para_el_servidor(self):
        """El servidor lee una lista como un cable: las que son un valor van envueltas."""
        return {"__value__": self.valor} if isinstance(self.valor, list) else self.valor


class _Ambito:
    """Un grafo desplegado: el raíz o un subgrafo dentro de la instancia que lo usa."""

    def __init__(self, grafo: dict, prefijo: str = "", padre: "_Ambito | None" = None, instancia: dict | None = None):
        self.prefijo, self.padre, self.instancia, self.grafo = prefijo, padre, instancia, grafo
        self.nodos = {n["id"]: n for n in grafo.get("nodes") or []}
        self.cables = {}
        for c in grafo.get("links") or []:
            self.cables[c["id"] if isinstance(c, dict) else c[0]] = \
                (c["origin_id"], c["origin_slot"]) if isinstance(c, dict) else (c[1], c[2])


def _compatibles(a, b) -> bool:
    if a == b or "*" in (a, b):
        return True
    return bool(set(str(a).lower().split(",")) & set(str(b).lower().split(",")))


def _controles(ficha: dict) -> list[tuple[str, list]]:
    """(nombre, especificación) de cada entrada en el orden en que la interfaz crea sus controles."""
    entradas, orden = ficha.get("input") or {}, ficha.get("input_order") or {}
    return [(n, entradas[g][n]) for g in ("required", "optional") for n in orden.get(g) or list(entradas.get(g) or {})
            if n in (entradas.get(g) or {})]


def _tipo(spec) -> tuple[str, dict]:
    tipo = spec[0] if isinstance(spec, (list, tuple)) and spec else "*"
    conf = spec[1] if len(spec) > 1 and isinstance(spec[1], dict) else {}
    return ("COMBO" if isinstance(tipo, list) else str(conf.get("widgetType") or tipo)), conf


def _tiene_control(spec) -> bool:
    tipo, conf = _tipo(spec)
    return not conf.get("forceInput") and (tipo in CON_CONTROL or "default" in conf)


def _por_defecto(spec):
    """El valor con el que la interfaz crea un control, o None si no lo tiene."""
    tipo, conf = _tipo(spec)
    if "default" in conf:
        return conf["default"]
    opciones = spec[0] if isinstance(spec[0], list) else conf.get("options") or []
    if opciones and tipo in ("COMBO", COMBO_DINAMICO):
        return opciones[0].get("key") if isinstance(opciones[0], dict) else opciones[0]
    return VACIOS.get(tipo)


def _rama(spec, valor, nombre: str) -> list[tuple[str, list]]:
    """Los controles que cuelgan de la opción elegida en un combo dinámico."""
    opcion = next((o for o in _tipo(spec)[1].get("options") or [] if o.get("key") == valor), None)
    if opcion is None:
        raise NoConvertible(f"opción desconocida en {nombre}")
    return _controles({"input": opcion.get("inputs")})


def _repartir(controles, valores: list, prefijo: str = "") -> dict:
    """Consume `valores` (los de la interfaz, en orden) según los controles del nodo."""
    res = {}
    for corto, spec in controles:
        if not _tiene_control(spec):
            continue
        nombre, (tipo, conf), hay = prefijo + corto, _tipo(spec), bool(valores)
        valor = valores.pop(0) if hay else _por_defecto(spec)
        if tipo == GRUPO_DINAMICO:
            for i in range(valor if isinstance(valor, int) else 0):
                res.update(_repartir(_controles({"input": conf.get("template")}), valores, f"{nombre}.{i}."))
            continue
        if valor is not None:
            res[nombre] = valor
        if tipo == COMBO_DINAMICO:
            res.update(_repartir(_rama(spec, valor, nombre), valores, nombre + "."))
        elif conf.get("control_after_generate") or (tipo == "INT" and corto in ("seed", "noise_seed")):
            if valores and valores[0] in TRAS_LA_SEMILLA:
                valores.pop(0)
        elif any(conf.get(s) for s in ("image_upload", "audio_upload", "video_upload")):
            if valores and valores[0] in ("image", "audio", "video", "", None):   # el botón de elegir archivo
                valores.pop(0)
    return res


def _completar(controles, dados: dict, prefijo: str = "") -> dict:
    """Los valores que el flujo no guardó porque su nodo aún no tenía ese control."""
    res = {}
    for corto, spec in controles:
        nombre, tipo = prefijo + corto, _tipo(spec)[0]
        if not _tiene_control(spec) or tipo == GRUPO_DINAMICO:
            continue
        valor = dados.get(nombre, _por_defecto(spec))
        if nombre not in dados and valor is not None:
            res[nombre] = valor
        if tipo == COMBO_DINAMICO:
            res.update(_completar(_rama(spec, valor, nombre), dados, nombre + "."))
    return res


def valores_de(nodo: dict, ficha: dict) -> dict:
    """Los valores de los controles de un nodo con su nombre."""
    crudos, con_nombre, tipo = nodo.get("widgets_values"), nodo.get("widgets_values_named"), nodo.get("type")
    controles = _controles(ficha)
    if tipo == "CustomCombo" and isinstance(crudos, list):   # sus opciones las escribe quien hace el flujo
        return dict(zip(("choice", "index", *(f"option{i}" for i in range(1, len(crudos)))), crudos))
    if isinstance(crudos, dict) or isinstance(con_nombre, dict):
        dados = con_nombre if isinstance(con_nombre, dict) else crudos
        grupos = {n for n, spec in controles if _tipo(spec)[0] == GRUPO_DINAMICO}
        conocidos = {n for n, _ in controles}
        res = {k: v for k, v in dados.items() if k.split(".", 1)[0] in conocidos and k not in grupos}
        res.update(_completar(controles, res))
        return res
    valores = list(crudos or [])
    res = _repartir(controles, valores)
    if any(v not in ("", None) for v in valores) and tipo not in SOLO_PANTALLA:
        raise NoConvertible(f"{tipo}: sobran valores de sus controles")
    return res


class _Conversor:
    def __init__(self, flujo: dict, fichas: dict):
        self.fichas = fichas
        self.subgrafos = {s["id"]: s for s in (flujo.get("definitions") or {}).get("subgraphs") or []}
        self.raiz = _Ambito(flujo)
        self.hijos: dict[str, _Ambito] = {}
        self.salida: dict[str, dict] = {}

    def hijo(self, ambito: _Ambito, nodo: dict) -> _Ambito:
        clave = f"{ambito.prefijo}{nodo['id']}:"
        if clave not in self.hijos:
            if clave.count(":") > MAX_PROFUNDIDAD:
                raise NoConvertible("subgrafos demasiado anidados")
            self.hijos[clave] = _Ambito(self.subgrafos[nodo["type"]], clave, ambito, nodo)
        return self.hijos[clave]

    def cable(self, ambito: _Ambito, ident, visto: int = 0):
        """De dónde sale un cable: `[id, salida]`, un `_Valor` o None si no llega nada."""
        if ident is None or ident not in ambito.cables:
            return None
        if visto > MAX_NODOS:
            raise NoConvertible("cables en círculo")
        origen, ranura = ambito.cables[ident]
        if origen == ENTRADA_SUBGRAFO:
            return self.entrada_subgrafo(ambito, ranura, visto)
        nodo = ambito.nodos.get(origen)
        if nodo is None or nodo.get("mode") == SILENCIADO:
            return None
        if nodo.get("mode") == PUENTEADO:
            i = self.puente(nodo, ranura)
            return None if i is None else self.cable(ambito, nodo["inputs"][i].get("link"), visto + 1)
        if nodo["type"] == "Reroute":
            return self.cable(ambito, (nodo.get("inputs") or [{}])[0].get("link"), visto + 1)
        if nodo["type"] == "PrimitiveNode":
            valores = nodo.get("widgets_values") or []
            return _Valor(valores[0]) if valores else None
        if nodo["type"] in self.subgrafos:
            dentro = self.hijo(ambito, nodo)
            enlaces = dentro.grafo["outputs"][ranura].get("linkIds") or []
            return self.cable(dentro, enlaces[0], visto + 1) if enlaces else None
        return [f"{ambito.prefijo}{origen}", ranura]

    @staticmethod
    def puente(nodo: dict, ranura: int) -> int | None:
        entradas, tipo = nodo.get("inputs") or [], (nodo.get("outputs") or [])[ranura].get("type")
        if ranura < len(entradas) and _compatibles(entradas[ranura].get("type"), tipo):
            return ranura
        iguales = [i for i, e in enumerate(entradas) if e.get("type") == tipo]
        return next(iter(iguales or [i for i, e in enumerate(entradas) if _compatibles(e.get("type"), tipo)]), None)

    def entrada_subgrafo(self, ambito: _Ambito, ranura: int, visto: int):
        declarada = ambito.grafo["inputs"][ranura]
        fuera = next((e for e in ambito.instancia.get("inputs") or [] if e.get("name") == declarada["name"]), None)
        if fuera is not None and fuera.get("link") is not None:
            return self.cable(ambito.padre, fuera["link"], visto + 1)
        valores = self.valores_instancia(ambito)
        if declarada["name"] in valores:
            return _Valor(valores[declarada["name"]])
        return self.valor_interior(ambito, declarada)

    def valores_instancia(self, ambito: _Ambito) -> dict:
        """Lo que la instancia de un subgrafo fija en sus controles. Sin valores propios mandan los de dentro."""
        con_nombre, crudos = ambito.instancia.get("widgets_values_named"), ambito.instancia.get("widgets_values")
        if isinstance(con_nombre, dict):
            return con_nombre
        if not crudos:
            return {}
        controles = [e for e in ambito.grafo.get("inputs") or [] if self.es_control(ambito, e)]
        if len(controles) != len(crudos):
            raise NoConvertible(f"subgrafo «{ambito.grafo.get('name')}»: {len(crudos)} valores para {len(controles)} controles")
        return {e["name"]: v for e, v in zip(controles, crudos)}

    @staticmethod
    def conectadas(ambito: _Ambito, entrada: dict):
        """(nodo, entrada) de dentro del subgrafo que reciben una entrada suya."""
        for n in ambito.nodos.values():
            for e in n.get("inputs") or []:
                if e.get("link") is not None and e["link"] in (entrada.get("linkIds") or []):
                    yield n, e

    def es_control(self, ambito: _Ambito, entrada: dict) -> bool:
        return any(e.get("widget") for _, e in self.conectadas(ambito, entrada))

    def valor_interior(self, ambito: _Ambito, entrada: dict) -> _Valor | None:
        """Una entrada sin valor propio muestra el del primer control que gobierna, y ese llega a todo lo conectado."""
        for n, e in self.conectadas(ambito, entrada):
            if not e.get("widget"):
                continue
            if n.get("type") in self.subgrafos:
                dentro = self.hijo(ambito, n)
                declarada = next((d for d in dentro.grafo.get("inputs") or [] if d["name"] == e["name"]), None)
                propios = self.valores_instancia(dentro)
                if e["name"] in propios:
                    return _Valor(propios[e["name"]])
                return self.valor_interior(dentro, declarada) if declarada else None
            valores = valores_de(n, self.fichas[n["type"]]) if n.get("type") in self.fichas else {}
            return _Valor(valores[e["name"]]) if e["name"] in valores else None
        return None

    def emitir(self, ambito: _Ambito) -> None:
        for n in ambito.nodos.values():
            tipo = n.get("type")
            if n.get("mode") in (SILENCIADO, PUENTEADO) or tipo in ANOTACIONES or tipo in ("Reroute", "PrimitiveNode"):
                continue
            if tipo in self.subgrafos:
                self.emitir(self.hijo(ambito, n))
                continue
            entradas = {k: _Valor(v) for k, v in valores_de(n, self.fichas[tipo]).items()} if tipo in self.fichas else {}
            for e in n.get("inputs") or []:
                if e.get("link") is None:
                    continue
                origen = self.cable(ambito, e["link"])
                if origen is not None:
                    entradas[e["name"]] = origen
            self.salida[f"{ambito.prefijo}{n['id']}"] = {"class_type": tipo, "inputs": entradas}
            if len(self.salida) > MAX_NODOS:
                raise NoConvertible("demasiados nodos")


def convertir(flujo: dict, fichas: dict) -> dict:
    """{id: {class_type, inputs}} de un flujo en el formato de la interfaz."""
    try:
        c = _Conversor(flujo, fichas)
        c.emitir(c.raiz)
    except (KeyError, IndexError, TypeError, AttributeError) as e:
        raise NoConvertible(f"estructura inesperada ({type(e).__name__})") from None
    # Un cable a un nodo que no se emite deja al otro lado una entrada vacía, como en la interfaz.
    for nodo in c.salida.values():
        nodo["inputs"] = {k: v.para_el_servidor() if isinstance(v, _Valor) else v for k, v in nodo["inputs"].items()
                          if isinstance(v, _Valor) or v[0] in c.salida}
    return c.salida


def es_cable(v) -> bool:
    return isinstance(v, list) and len(v) == 2 and isinstance(v[0], str) and isinstance(v[1], int) and not isinstance(v[1], bool)


def necesarios(grafo: dict, salidas: list[str]) -> dict:
    """El grafo sin lo que no llega a ninguna de esas salidas."""
    vistos, pendientes = set(), list(salidas)
    while pendientes:
        n = pendientes.pop()
        if n in vistos or n not in grafo:
            continue
        vistos.add(n)
        pendientes += [v[0] for v in grafo[n]["inputs"].values() if es_cable(v)]
    return {k: v for k, v in grafo.items() if k in vistos}
