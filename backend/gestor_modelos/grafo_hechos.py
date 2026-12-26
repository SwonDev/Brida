"""Lo que Brida ya sabe de cada modelo, en forma de nodos del grafo 360: quién lo usa, qué se ha medido, qué se ha
aprendido de usarlo, qué falló y cómo se arregló, qué se ha publicado o guardado sobre él y qué mejoras le faltan.

Solo lee lo que otros módulos guardan (sin red y sin cargar modelos). Una fuente que falla se queda vacía."""
from __future__ import annotations

import os
import re
import sqlite3
import time

TIPOS = ("medida", "ajuste", "incidencia", "reparacion", "mejora", "hallazgo")
# Si no hay ninguno, la ficha lo dice. Que no conste ningún fallo no es un dato que falte.
ESPERADOS = ("medida", "ajuste", "mejora", "hallazgo")
MAX_INCIDENCIAS = 20
MAX_HALLAZGOS = 20
# Otro equipo que entra por la red: no es un harness.
NO_SON_HARNESS = {"studio"}


def _dict(valor) -> dict:
    return valor if isinstance(valor, dict) else {}


def _lista(valor) -> list:
    return valor if isinstance(valor, list) else []


def _o_vacio(funcion, vacio):
    try:
        return funcion()
    except (OSError, ValueError, KeyError, TypeError, AttributeError, sqlite3.Error):
        return vacio


def repo_de(spec: dict, modelo: str) -> str:
    """El repositorio del modelo, sin la cuantización que lleve detrás; si no se conoce, el propio identificador."""
    from . import actualizaciones

    if isinstance(spec.get("modelo_hf"), str) and spec["modelo_hf"]:
        return spec["modelo_hf"] if spec["modelo_hf"].startswith("civitai:") else spec["modelo_hf"].split(":", 1)[0]
    hf = actualizaciones._hf_de(spec, esperada=True)
    return hf[0] if hf else modelo


def repos(ident: str, spec: dict) -> set[str]:
    """Los nombres con los que otros índices conocen el modelo: su id, su repositorio y el de su autor si usa otros pesos."""
    declarado = spec.get("modelo_hf")
    oficial = spec.get("repo_oficial")
    return {ident, repo_de(spec, ident), *([oficial] if isinstance(oficial, str) and oficial else []), *([declarado] if isinstance(declarado, str) and declarado else [])}


def id_catalogo(modelo: str, catalogo: dict) -> str:
    """El id del catálogo de un modelo nombrado por su id o por su repositorio; el mismo texto si no está."""
    if modelo in catalogo:
        return modelo
    return next((k for k, s in sorted(catalogo.items()) if isinstance(s, dict) and modelo in repos(k, s)), modelo)


# ── Quién lo usa ──────────────────────────────────────────────────────────────────────────────────────────────
def _peticiones() -> dict:
    """{(instancia, modelo): {"peticiones", "ultima"}} del historial por horas, abierto en solo lectura."""
    from . import historial

    if not os.path.exists(historial.DB):
        return {}
    c = sqlite3.connect(f"file:{historial.DB}?mode=ro", uri=True, timeout=2)
    try:
        res: dict = {}
        for i, m, n, h in c.execute(
                "SELECT instancia, modelo, SUM(peticiones), hora FROM horas GROUP BY instancia, modelo, hora"):
            fila = res.setdefault((i, m), {"peticiones": 0, "ultima": ""})
            fila["peticiones"] += n
            fila["ultima"] = max(fila["ultima"], f"{historial.hora_local(h).replace('T', ' ')}:00:00")
        return res
    finally:
        c.close()


def _en_uso() -> dict:
    """{instancia: su «/health»} de los gestores que responden ahora con un modelo puesto."""
    from . import estado, procesos

    return {n: h for n, (p, _) in estado.instancias().items() if procesos.escucha(p)
            and (h := _dict(procesos.http_json(p, "/health", 0.5))) and isinstance(h.get("modelo"), str)}


def _conectados() -> dict:
    """{harness: modelo} de los programas que Brida tiene conectados, los haya usado ya alguien o no."""
    from . import rutas, util

    conexiones = _dict(_dict(util.leer_json(rutas.HARNESSES_CONECTADOS, {})).get("conexiones"))
    return {harness: modelo for harness, c in conexiones.items()
            if isinstance(modelo := _dict(_dict(c).get("modelo")).get("idBackend"), str)}


def usos(catalogo: dict, salud: dict | None = None) -> dict:
    """{harness: {modelo del catálogo: {"en_uso", "ultima", "peticiones"}}} de quien lo ha usado o lo tiene puesto.
    `conectado` solo está en los programas que Brida configuró con ese modelo; `salud` es `_en_uso()`, si ya se leyó."""
    from . import estado_sistema

    res: dict = {}

    def uso(instancia, modelo):
        if instancia in NO_SON_HARNESS or modelo not in catalogo:
            return {}
        return res.setdefault(instancia, {}).setdefault(modelo, {"en_uso": False, "ultima": None, "peticiones": 0})

    for (instancia, modelo), datos in _o_vacio(_peticiones, {}).items():
        uso(instancia, modelo).update(datos)
    # La cola del registro trae lo que el historial aún no ha resumido.
    for instancia, d in _o_vacio(estado_sistema._ultimas_peticiones, {}).items():
        fila = uso(instancia, d.get("modelo"))
        fila["ultima"] = max(fila.get("ultima") or "", time.strftime("%F %T", time.localtime(d["ts"])))
        fila["peticiones"] = fila.get("peticiones") or 1
    for instancia, h in (_o_vacio(_en_uso, {}) if salud is None else salud).items():
        uso(instancia, h["modelo"])["en_uso"] = True
    for harness, modelo in _o_vacio(_conectados, {}).items():
        uso(harness, modelo)["conectado"] = True
    return res


def _anadir_usos(modelo, ident, todos, nodo, enlace):
    from .estado import nombre_harness

    for instancia, modelos in sorted(todos.items()):
        if uso := modelos.get(ident):
            nodo(f"harness:{instancia}", "harness", etiqueta=nombre_harness(instancia))
            evidencia = "gestor.health" if uso["en_uso"] else "peticiones" if uso["peticiones"] else "harnesses.conexiones"
            enlace(modelo, "harness", f"harness:{instancia}", evidencia, datos=uso)


# ── Con qué motores funciona ──────────────────────────────────────────────────────────────────────────────────
def _anadir_motores(modelo, ident, spec, registro, salud, nodo, enlace):
    """Cómo está cada motor del modelo: cuál se eligió y cuál responde ahora, si está instalado o Brida lo puede
    instalar, por qué no se recomienda y a cuánto va aquí. `en_uso` solo está con el modelo en marcha, y
    `causa_respaldo` si quien arrancó fue otro motor que el elegido."""
    from . import estado, grafo, instalar_motor, medidas, motores

    elegido = spec.get("motor_elegido") or spec.get("motor")
    causas = _o_vacio(estado.causas_bloqueo, {})
    velocidades = _dict(_o_vacio(medidas.representativas, {}).get(ident))
    en_marcha = {h["motor"]: h.get("motor_causa") for h in salud.values()
                 if h["modelo"] == ident and isinstance(h.get("motor"), str)}
    for motor in dict.fromkeys([*([elegido] if elegido else []), *grafo.motores_de(spec), *en_marcha]):
        real = motores.resolver(motor)
        entrada = _dict(registro.get(real))
        # Un disco que no responde no dice que falte el motor: instalarlo otra vez no lo arregla.
        instalado = motores.instalado(real) if entrada and not motores.sin_respuesta(real) else None
        codigo, bloqueo = causas.get(real) or (None, None)
        medida = _dict(_dict(velocidades.get(motor)).get("benchmark"))
        nodo(f"motor:{motor}", "motor", etiqueta=entrada.get("nombre") or motor)
        enlace(modelo, "motor_compatible", f"motor:{motor}", "catalogo.motores", datos=_sin_nulos({
            "elegido": motor == elegido, "en_uso": motor in en_marcha if en_marcha else None,
            "causa_respaldo": en_marcha.get(motor), "instalado": instalado,
            "instalable": instalar_motor.via(real, entrada) is not None if instalado is False else None,
            "bloqueo": bloqueo, "causa_bloqueo": codigo, "tok_s": medida.get("tok_s_mediana")}))


# ── Qué se ha medido y aprendido ──────────────────────────────────────────────────────────────────────────────
def _anadir_medidas(modelo, ident, spec, nombre_motor, nodo, enlace):
    from . import autoajuste, medidas, memoria

    por_motor = _dict(_o_vacio(medidas.representativas, {}).get(ident))
    for motor, tipos in por_motor.items():
        for tipo, fila in _dict(tipos).items():
            mid = f"medida:{tipo}:{motor}:{ident}"
            nodo(mid, "medida", etiqueta=nombre_motor(motor), datos=_sin_nulos({
                "prueba": tipo, "fecha": fila.get("fecha"), "contexto": fila.get("contexto"),
                "tok_s": fila.get("tok_s_mediana"),
                "ttft_s": fila.get("ttft_visible_mediana_s") or fila.get("ttft_frio_s")}))
            enlace(modelo, "medida", mid, "medidas.representativas")
    calibraciones = _dict(_o_vacio(memoria._leer, {}).get(ident))
    for motor in calibraciones:
        aprendido = _o_vacio(lambda: memoria.modelo(ident, spec, motor), {})
        if not str(aprendido.get("fuente") or "").startswith("medido"):
            continue
        aid = f"ajuste:{motor}:{ident}"
        nodo(aid, "ajuste", etiqueta=nombre_motor(motor), datos=_sin_nulos({
            "fecha": aprendido.get("calibrado"), "base_gib": aprendido.get("base_gib"),
            "kv_kib_por_token": aprendido.get("kv_kib_por_token"), "pico_gib": aprendido.get("pico_generacion_gib"),
            "puntos": aprendido.get("puntos")}))
        enlace(modelo, "ajuste", aid, "memoria.modelo")
    for cambio in _lista(_dict(_o_vacio(autoajuste.informe, {})).get("modelos")):
        if cambio.get("id") != ident:
            continue
        aid = f"ajuste:uso-{cambio['campo']}:{ident}"
        nodo(aid, "ajuste", etiqueta=cambio["motivo"], datos=_sin_nulos({
            "fecha": _fecha(cambio.get("desde")), "motivo": cambio["motivo"], "medida": cambio.get("medida")}))
        enlace(modelo, "ajuste", aid, "autoajuste.informe")


def _sin_nulos(datos: dict) -> dict:
    return {k: v for k, v in datos.items() if v is not None}


def _fecha(marca) -> str | None:
    if isinstance(marca, bool) or not isinstance(marca, (int, float)):
        return None
    return time.strftime("%F %T", time.localtime(marca))


# ── Qué se ha publicado o guardado sobre él ───────────────────────────────────────────────────────────────────
def _hallazgos() -> list[dict]:
    """Lo que la persona guardó de X y las novedades que Brida recogió, lo último primero: `{enlace, autor, fecha,
    texto, guardado, repos}`. Son textos ajenos: solo se enseñan."""
    from . import novedades, rutas, util

    por_enlace = {}
    archivo = rutas.guardados_x()
    for e in _lista(_dict(util.leer_json(archivo, {}) if archivo else {}).get("elementos")):
        raiz = _dict(_dict(e).get("raiz"))
        publicaciones = [raiz, *(_dict(r) for r in _lista(_dict(e).get("respuestas")))]
        if not isinstance(enlace := raiz.get("urlCanonica"), str):
            continue
        enlaces = " ".join(str(_dict(x).get("url") or "") for p in publicaciones for x in _lista(p.get("enlaces")))
        entidades = [_dict(x).get("canonicalId") for x in _lista(_dict(_dict(e).get("marcador")).get("entidades"))]
        por_enlace[enlace] = {
            "enlace": enlace, "autor": raiz.get("usuario"), "guardado": True, "repos": {*entidades, enlaces},
            "fecha": _fecha(raiz.get("fecha") or _dict(e.get("procedencia")).get("capturadaEn")),
            "texto": " ".join(str(p.get("texto") or "") for p in publicaciones)}
    for item in _lista(_dict(util.leer_json(novedades.CACHE_X, {})).get("items")):
        if not isinstance(item, dict) or not isinstance(enlace := item.get("enlace"), str) or enlace in por_enlace:
            continue
        destino = _dict(novedades._con_destino(item).get("destino"))
        por_enlace[enlace] = {
            "enlace": enlace, "autor": item.get("autor"), "guardado": False, "repos": {destino.get("identificador")},
            "fecha": item["fecha"].replace("T", " ")[:19] if isinstance(item.get("fecha"), str) else None,
            "texto": str(item.get("resumen") or "")}
    return sorted(por_enlace.values(), key=lambda h: h["fecha"] or "", reverse=True)


def _nombres_publicos(ident: str, spec: dict) -> set[str]:
    """Los repositorios de los que sale el modelo: el suyo y el original, si su ficha está guardada."""
    from . import busqueda_semantica

    propios = {r.split(":", 1)[0] for r in repos(ident, spec) if "/" in r}
    fichas = _o_vacio(busqueda_semantica._fichas_hf_cache, {})
    bases = {_dict(fichas.get(r)).get("base_model") for r in propios}
    return propios | {b for b in bases if isinstance(b, str) and "/" in b}


def _habla_de(hallazgo: dict, publicos: set[str]) -> bool:
    """Si enlaza uno de esos repositorios o escribe su nombre entero. Un nombre sin número («llama») no distingue nada."""
    texto = " ".join([hallazgo["texto"], *(r for r in hallazgo["repos"] if isinstance(r, str))])
    nombres = publicos | {n for r in publicos if re.search(r"\d", n := r.rsplit("/", 1)[-1]) and len(n) >= 6}
    return any(re.search(rf"(?<![\w.-]){re.escape(n)}(?![\w-])", texto, re.I) for n in nombres)


def _anadir_hallazgos(modelo, ident, spec, hallazgos, nodo, enlace, pedido):
    """Los últimos y, aunque sea más antiguo, aquel por el que se pregunta: su ficha tiene que llegar al modelo."""
    from . import novedades, util

    publicos = _nombres_publicos(ident, spec)
    suyos = [h for h in hallazgos if _habla_de(h, publicos)]
    suyos = suyos[:MAX_HALLAZGOS] + [h for h in suyos[MAX_HALLAZGOS:] if f"hallazgo:{h['enlace']}" == pedido]
    for h in suyos:
        hid = f"hallazgo:{h['enlace']}"
        nodo(hid, "hallazgo", etiqueta=f"@{h['autor']}" if h["autor"] else None, datos=_sin_nulos({
            "fecha": h["fecha"], "texto": h["texto"][:280] or None, "guardado": h["guardado"]}),
            accion={"tipo": "abrir_enlace", "url": h["enlace"]})
        enlace(modelo, "hallazgo", hid, "x.guardados" if h["guardado"] else "novedades.x")
    if not suyos and (recogido := _dict(_o_vacio(lambda: util.leer_json(novedades.CACHE_X, {}), {})).get("ts")):
        _ninguno(modelo, "hallazgo", recogido, nodo, enlace)


def _ninguno(modelo, tipo, comprobado, nodo, enlace):
    """Se ha mirado y no hay: no es lo mismo que no saberlo."""
    nid = f"ninguno:{tipo}:{modelo}"
    nodo(nid, "ninguno", datos=_sin_nulos({"fecha": _fecha(comprobado)}))
    enlace(modelo, tipo, nid, estado="ninguno")


# ── Qué falló y cómo se arregló ───────────────────────────────────────────────────────────────────────────────
def _es_reparacion(e: dict) -> bool:
    return e.get("resultado") == "revertido" or e.get("titulo") == "Restauración del modelo" and \
        e.get("resultado") == "completado"


def _repite(e: dict, fallo: dict) -> bool:
    """La misma operación que falló. `gestion_modelo` reúne eliminar, respaldar, restaurar y mover: ahí decide el
    título, porque un respaldo no arregla un traslado."""
    return e.get("tipo") == fallo.get("tipo") and (
        e.get("tipo") != "gestion_modelo" or e.get("titulo") == fallo.get("titulo"))


def _anadir_historial(modelo, nombres, entradas, actualizable, nodo, enlace):
    """Fallos y reparaciones del modelo. Un fallo queda resuelto por la primera vez posterior que esa misma operación
    termina bien, o por la primera restauración o vuelta atrás posterior. Una actualización fallida solo se puede
    repetir (`accion`) si sigue habiendo una versión que Brida pueda aplicar. Una mejora que no pasó su prueba no es un
    fallo del modelo, que se queda como estaba."""
    propias = sorted((e for e in entradas if e.get("objeto") in nombres and e.get("fecha") and e.get("id")),
                     key=lambda e: e["fecha"])
    fallos = [e for e in propias if e.get("resultado") == "fallido" and e.get("tipo") != "mejora_modelo"][-MAX_INCIDENCIAS:]

    def anotar(tipo, e, **mas):
        nid = f"{tipo}:{e['id']}"
        repetir = actualizable and mas.get("resuelta") is False and e.get("tipo") == "actualizacion_modelo"
        nodo(nid, tipo, etiqueta=e.get("titulo"), datos=_sin_nulos(
            {"operacion": e.get("tipo"), "fecha": e["fecha"], "detalle": e.get("detalle"), **mas}),
            **({"accion": {"tipo": "actualizar"}} if repetir else {}))
        enlace(modelo, tipo, nid, "operaciones.historial")
        return nid

    for e in [e for e in propias if _es_reparacion(e)][-MAX_INCIDENCIAS:]:
        anotar("reparacion", e)
    for fallo in fallos:
        arreglo = next((e for e in propias if e["fecha"] > fallo["fecha"] and (
            _es_reparacion(e) or _repite(e, fallo) and e.get("resultado") == "completado")), None)
        fid = anotar("incidencia", fallo, resuelta=arreglo is not None)
        if arreglo:
            enlace(fid, "reparacion", anotar("reparacion", arreglo), "operaciones.historial")


def _historial() -> list[dict]:
    from . import operaciones

    return _lista(operaciones.historial(limite=operaciones.LIMITE_MAX).get("entradas"))


# ── Qué puede mejorar ─────────────────────────────────────────────────────────────────────────────────────────
def _anadir_mejoras(modelo, ident, spec, cache, comprobacion, nodo, enlace):
    """Piezas que el modelo aún no usa y las que se activaron desde Brida, con lo que cambió su velocidad. Las del
    repositorio las anotó la última comprobación de actualizaciones: sin una reciente y que saliera bien no se dice que
    no le falte nada, sino por qué no se sabe."""
    from . import actualizaciones, catalogo_magnitude, mejoras_modelo

    halladas = []

    def mejora(clase, evidencia, accion, **datos):
        if not datos.get("aplicada"):   # con lo activado no queda nada por hacer
            halladas.append(clase)
        nid = f"mejora:{clase}:{ident}"
        nodo(nid, "mejora", etiqueta=datos.get("archivo"), datos=_sin_nulos({"clase": clase, **datos}), accion=accion)
        enlace(modelo, "mejora", nid, evidencia)

    estado, fila = comprobacion
    hf = actualizaciones._hf_de(spec, esperada=True)
    publicadas = {p.get("clase"): p for p in _lista(_dict(_dict(cache.get("local")).get(ident)).get("mejoras"))}
    admite = mejoras_modelo.motor_de(spec) in mejoras_modelo.MOTORES
    for clase in mejoras_modelo.CAMPOS:
        cambiar = {"tipo": "cambiar_mejora", "clase": clase}
        if puesta := _o_vacio(lambda: mejoras_modelo.activada(ident, spec, clase), None):
            mejora(clase, "mejoras.activadas", {**cambiar, "activar": False}, archivo=os.path.basename(puesta["ruta"]),
                   aplicada=True, antes_tok_s=puesta.get("antes_tok_s"), ahora_tok_s=puesta.get("ahora_tok_s"),
                   fecha=_fecha(puesta.get("medido")))
        elif mejoras_modelo.la_usa(spec, clase):
            continue
        elif _o_vacio(lambda: mejoras_modelo.en_espera(ident, clase), False):
            mejora(clase, "mejoras.en_espera", {**cambiar, "activar": False}, en_espera=True)
        elif ruta := _o_vacio(lambda: mejoras_modelo.en_disco(ident, spec, clase), None):
            mejora(clase, "mejoras.en_disco",
                   {**cambiar, "activar": True} if admite else {"tipo": "mostrar_archivo", "ruta": ruta},
                   archivo=os.path.basename(ruta), en_disco=True, otro_motor=None if admite else True)
        elif hf and (pieza := publicadas.get(clase)):
            mejora(clase, "actualizaciones.comprobar",
                   {**cambiar, "activar": True} if admite else {"tipo": "ficha_hf", "repo": hf[0]},
                   archivo=pieza.get("archivo"), bytes=pieza.get("bytes"), en_disco=False,
                   otro_motor=None if admite else True)
    if estado == "actualizacion":
        mejora("actualizacion", "actualizaciones.comprobar", {"tipo": "actualizar"} if _aplicable(comprobacion)
               else {"tipo": "ficha_hf", "repo": repo_de(spec, ident)}, fecha=_texto(fila["disponible"].get("fecha")))
    if hf:
        for a in _o_vacio(lambda: catalogo_magnitude.aceleradores_repo(hf[0]), []):
            if a.get("estado") == "omitido":
                mejora(f"acelerador-{a['motor']}", "catalogo_magnitude.aceleradores",
                       {"tipo": "ficha_motor", "motor": a["motor"]}, archivo=a.get("tipo"))
    if estado not in ("al_dia", "actualizacion"):
        nid = f"desconocido:mejora:{modelo}"
        accion = {"tipo": "buscar_origen"} if estado == "sin_origen" else \
            {"tipo": "ficha_hf", "repo": hf[0]} if estado == "ausente" and hf else {"tipo": "comprobar"}
        nodo(nid, "desconocido", etiqueta="Sin dato", accion=accion, datos=_sin_nulos({
            "motivo": estado, "fecha": _fecha(cache.get("ts") or None) if fila else None}))
        enlace(modelo, "mejora", nid, "actualizaciones.comprobar", estado="desconocido")
    elif not halladas:
        _ninguno(modelo, "mejora", cache.get("ts"), nodo, enlace)


def _comprobacion(ident: str, spec: dict, cache: dict) -> tuple[str, dict]:
    """Cómo quedó la última comprobación para la copia que hay ahora, con su fila: `al_dia` y `actualizacion` son las
    únicas que dicen algo. Las demás son el motivo por el que no se sabe: un estado de `actualizaciones.ESTADOS`,
    `nunca` (no consta), `otra_version` (se comprobó otra copia) o `caducada` (hace más de un día)."""
    from . import actualizaciones, util

    fila = next((dict(m) for m in _lista(cache.get("modelos")) if isinstance(m, dict) and m.get("id") == ident), None)
    if not fila:
        return "nunca", {}
    disponible, local = _dict(fila.get("disponible")), _dict(cache.get("local")).get(ident)
    if instalada := actualizaciones._hf_de(spec, esperada=True):
        repo, revision, carpeta = instalada
        if fila.get("estado") == "actualizacion" and revision == disponible.get("revision"):
            # Se instaló después de comprobar: lo último que se vio publicado es lo que hay.
            fila.update(estado="al_dia", instalado={"repo": repo, "revision": revision})
            local = {"carpeta": carpeta}
        elif _dict(fila.get("instalado")).get("revision") != revision:
            return "otra_version", fila
    actualizaciones._revisar_local(fila, local)
    estado = fila.get("estado")
    if estado not in actualizaciones.ESTADOS or estado == "actualizacion" and not disponible:
        return "error", fila
    if estado == "al_dia":
        ts = cache.get("ts")
        if not isinstance(ts, (int, float)) or isinstance(ts, bool) or not util.reciente(ts, actualizaciones.VIGENCIA_S):
            return "caducada", fila
    return estado, fila


def _aplicable(comprobacion: tuple[str, dict]) -> bool:
    """Hay una versión nueva y Brida la puede poner en su sitio."""
    return comprobacion[0] == "actualizacion" and comprobacion[1].get("aplicable") is not False


def _texto(valor) -> str | None:
    return valor if isinstance(valor, str) and valor else None


# ── Entradas del grafo ────────────────────────────────────────────────────────────────────────────────────────
def candidatos(ident: str, catalogo: dict) -> set[str]:
    """Los modelos del catálogo a los que lleva un nodo de este módulo."""
    tipo, _, valor = ident.partition(":")
    if tipo == "harness":
        return set(usos(catalogo).get(valor) or {})
    if tipo in ("medida", "ajuste", "mejora"):
        modelo = valor.split(":", {"medida": 2}.get(tipo, 1))[-1]
        return {modelo} & set(catalogo)
    if tipo in ("incidencia", "reparacion"):
        objeto = next((e.get("objeto") for e in _o_vacio(_historial, []) if e.get("id") == valor), None)
        return {id_catalogo(objeto, catalogo)} & set(catalogo) if objeto else set()
    if tipo == "hallazgo":
        suyo = [h for h in _o_vacio(_hallazgos, []) if h["enlace"] == valor]
        return {m for m, s in catalogo.items() if isinstance(s, dict) and suyo
                and _habla_de(suyo[0], _nombres_publicos(m, s))}
    return set()


def anadir(modelos: set[str], catalogo: dict, motores: dict, nodo, enlace, pedido: str = "") -> None:
    """Añade a cada `modelo:<nombre>` lo que se sabe de él, con el nombre con el que se preguntó. `pedido` es el nodo
    por el que se pregunta."""
    conocidos = {m: i for m in modelos if (i := id_catalogo(m, catalogo)) in catalogo}
    if not conocidos:
        return
    from . import actualizaciones, util

    salud = _o_vacio(_en_uso, {})
    todos, entradas, hallazgos = usos(catalogo, salud), _o_vacio(_historial, []), _o_vacio(_hallazgos, [])
    cache = _dict(_o_vacio(lambda: util.leer_json(actualizaciones.CACHE, {}), {}))
    nombre_motor = lambda m: _dict(motores.get(m)).get("nombre") or m   # noqa: E731
    for m, ident in sorted(conocidos.items()):
        spec, nid = _dict(catalogo[ident]), f"modelo:{m}"
        comprobacion = _comprobacion(ident, spec, cache)
        _anadir_motores(nid, ident, spec, motores, salud, nodo, enlace)
        _anadir_usos(nid, ident, todos, nodo, enlace)
        _anadir_medidas(nid, ident, spec, nombre_motor, nodo, enlace)
        _anadir_historial(nid, repos(ident, spec), entradas, _aplicable(comprobacion), nodo, enlace)
        _anadir_hallazgos(nid, ident, spec, hallazgos, nodo, enlace, pedido)
        _anadir_mejoras(nid, ident, spec, cache, comprobacion, nodo, enlace)
