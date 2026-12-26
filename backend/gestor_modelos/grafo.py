"""Consulta de solo lectura del grafo 360 sobre índices propietarios."""
from __future__ import annotations

import json

from . import grafo_hechos

VERSION_CONTRATO = 1
MAX_RELACIONES = 500
TIPOS = ("variante", "archivo", "almacenamiento", "revision", "motor_compatible",
         "configuracion", "extra", "harness", "generacion")
# Lo que toda ficha enseña, aunque sea para decir que aún no se sabe.
ESPERADOS = (*TIPOS, *grafo_hechos.ESPERADOS)
# Lo que lleva a hacer algo va delante: quien lee por páginas (el Asistente) no lo pierde tras cientos de archivos.
ORDEN = ("motor_compatible", "mejora", "harness", "incidencia", "medida", "ajuste", "hallazgo", "reparacion",
         "configuracion", "almacenamiento", "extra", "generacion", "variante", "archivo", "revision")


def _nodo(g, ident, tipo, **datos):
    """Crea el nodo o completa el que ya había: el catálogo lo declara y el disco le añade su tamaño y su acción."""
    nodo = g["nodos"].setdefault(ident, {"id": ident, "tipo": tipo})
    for clave, valor in datos.items():
        nodo.setdefault(clave, valor)


def _enlace(g, desde, tipo, hacia, evidencia=None, estado="verificado", datos=None):
    if desde not in g["nodos"] or hacia not in g["nodos"]:
        return
    clave = (desde, tipo, hacia)
    relacion = g["relaciones"].setdefault(clave, {"desde": desde, "tipo": tipo, "hacia": hacia,
                                                 "estado": estado, "evidencia": evidencia})
    if datos:   # un hecho comprobado manda sobre la mera declaración
        relacion.update(evidencia=evidencia, datos=datos)


def _salida(g):
    return {"nodos": sorted(g["nodos"].values(), key=lambda n: n["id"]),
            "relaciones": sorted(g["relaciones"].values(), key=lambda e: (e["desde"], e["tipo"], e["hacia"]))}


def _desconocidas(g):
    for mid in [i for i in g["nodos"] if i.startswith("modelo:")]:
        presentes = {t for d, t, _ in g["relaciones"] if d == mid}
        for tipo in ESPERADOS:
            if tipo not in presentes:
                ident = f"desconocido:{tipo}:{mid}"
                _nodo(g, ident, "desconocido", etiqueta="Sin dato")
                _enlace(g, mid, tipo, ident, estado="desconocido")


def motores_de(spec: dict) -> list[str]:
    """`motores` del catálogo: una lista de ids o un diccionario {id: ajustes}."""
    declarados = spec.get("motores")
    return [m for m in declarados if isinstance(m, str)] if isinstance(declarados, (list, dict)) else []


def proyectar_catalogo(catalogo: dict, motores: dict, desconocidas=True) -> dict:
    """Proyecta relaciones declaradas; nunca deduce compatibilidad por nombres."""
    g = {"nodos": {}, "relaciones": {}}
    for ident, spec in sorted((catalogo or {}).items()):
        if not isinstance(ident, str) or not ident or not isinstance(spec, dict):
            continue
        mid = f"modelo:{ident}"
        _nodo(g, mid, "modelo", etiqueta=spec.get("nombre_visible") or spec.get("nombre") or ident)
        compatibles = ([spec["motor"]] if isinstance(spec.get("motor"), str) else [])
        compatibles += motores_de(spec)
        for motor in compatibles:
            motor_spec = (motores or {}).get(motor) or {}
            destino = f"motor:{motor}"
            _nodo(g, destino, "motor", etiqueta=motor_spec.get("nombre") or motor)
            _enlace(g, mid, "motor_compatible", destino, "catalogo.motor" if motor == spec.get("motor") else "catalogo.motores")
        valores = {k: spec[k] for k in ("contexto", "razonamiento", "flash_attn", "n_gpu_layers", "plantilla")
                   if isinstance(spec.get(k), (str, int, float, bool))}
        if valores:
            cid = f"configuracion:{ident}"
            _nodo(g, cid, "configuracion", valores=valores)
            _enlace(g, mid, "configuracion", cid, "catalogo.configuracion")
        repo, revision = spec.get("modelo_hf"), spec.get("revision")
        if isinstance(repo, str) and repo and isinstance(revision, str) and revision:
            vid, rid = f"variante:{repo}@{revision}", f"revision:{repo}@{revision}"
            _nodo(g, vid, "variante", etiqueta=revision[:12])
            _nodo(g, rid, "revision", etiqueta=revision)
            _enlace(g, mid, "variante", vid, "catalogo.modelo_hf+revision")
            _enlace(g, mid, "revision", rid, "catalogo.revision")
            _enlace(g, vid, "revision", rid, "catalogo.revision")
            for f in spec.get("archivos", []) if isinstance(spec.get("archivos"), list) else []:
                nombre = f if isinstance(f, str) else f.get("ruta") if isinstance(f, dict) else None
                if not isinstance(nombre, str) or not nombre or nombre.startswith("/") or ".." in nombre.split("/"):
                    continue
                fid = f"archivo:{repo}@{revision}/{nombre}"
                _nodo(g, fid, "archivo", etiqueta=nombre)
                _enlace(g, mid, "archivo", fid, "catalogo.archivos")
                _enlace(g, vid, "archivo", fid, "catalogo.archivos")
        for campo, tipo in (("extras", "extra"), ("harnesses", "harness")):
            for valor in spec.get(campo, []) if isinstance(spec.get(campo), list) else []:
                if isinstance(valor, str) and valor:
                    eid = f"{tipo}:{valor}"
                    _nodo(g, eid, tipo, etiqueta=valor)
                    _enlace(g, mid, tipo, eid, f"catalogo.{campo}")
    if desconocidas:
        _desconocidas(g)
    return _salida(g)


def _id_componente(extra):
    return f"extra:{extra['repo']}/{extra.get('ruta', '')}@{extra.get('rama') or 'sin-revision'}"


def _candidatos(ident, catalogo, inventario, generaciones, componentes, repos, sidecars):
    tipo, _, valor = ident.partition(":")
    conocido = lambda m: grafo_hechos.id_catalogo(m, catalogo) in catalogo or m in repos or \
                         m.startswith("civitai:") and any(str(x.get("modelo_id")) == m.split(":")[-1]
                                                          for x in sidecars if isinstance(x, dict))
    if tipo == "desconocido":
        partes = ident.split(":", 2)
        modelo = partes[2][7:] if len(partes) == 3 and partes[2].startswith("modelo:") else ""
        return {modelo} if modelo and conocido(modelo) else set()
    if tipo == "modelo":
        return {valor} if conocido(valor) else set()
    if tipo == "variante" and valor.startswith("civitai:"):
        modelo = "civitai:" + valor.split(":")[1]
        return {modelo} if conocido(modelo) else set()
    if tipo in ("variante", "revision", "archivo"):
        repo = valor.split("@", 1)[0]
        modelos = {k for k, s in catalogo.items() if isinstance(s, dict) and repo in grafo_hechos.repos(k, s)}
        return modelos or ({repo} if conocido(repo) else set())
    if tipo == "motor":
        return {k for k, s in catalogo.items() if isinstance(s, dict) and
                (s.get("motor") == valor or valor in motores_de(s))}
    if tipo == "harness":
        return {k for k, s in catalogo.items() if isinstance(s, dict) and
                isinstance(s.get("harnesses"), list) and valor in s["harnesses"]} | \
            grafo_hechos.candidatos(ident, catalogo)
    if tipo in grafo_hechos.TIPOS:
        return grafo_hechos.candidatos(ident, catalogo)
    if tipo == "configuracion":
        return {valor} if valor in catalogo else set()
    if tipo == "almacenamiento":
        return {k for k, v in (inventario.get("modelos") or {}).items()
                if f"almacenamiento:{v.get('almacenamiento')}" == ident}
    if tipo == "generacion":
        return {e["modelo"]["id"] for e in generaciones.get("elementos", []) if isinstance(e, dict) and
                isinstance(e.get("modelo"), dict) and isinstance(e["modelo"].get("id"), str)}
    if tipo == "extra":
        repo = valor.split("@", 1)[0]
        encontrados = {k for k, s in catalogo.items() if isinstance(s, dict) and
                       (isinstance(s.get("extras"), list) and valor in s["extras"] or k == repo or
                        s.get("modelo_hf") == repo)}
        if not encontrados and conocido(repo):
            encontrados.add(repo)
        if componentes:
            encontrados.update(k for k, s in catalogo.items() if isinstance(s, dict) and s.get("modelo_hf") and
                any(any(p.get("repo") == s["modelo_hf"] for p in f.get("principales", []) if isinstance(p, dict)) and
                    any(isinstance(x, dict) and _id_componente(x) == ident for x in f.get("componentes", []))
                    for f in componentes.get("flujos", [])))
        return encontrados
    return set()


def _anadir_dinamico(g, ident, spec, archivos, generaciones, almacenamiento, mapa):
    from . import bibliotecas

    mid = f"modelo:{ident}"
    repo = grafo_hechos.repo_de(spec, ident)
    ubicacion = (almacenamiento.get("modelos") or {}).get(ident)
    sid = ubicacion.get("almacenamiento") if isinstance(ubicacion, dict) else None
    if sid:
        sid = f"almacenamiento:{sid}"
        nombres = {a.get("id"): a.get("nombre") for a in almacenamiento.get("almacenamientos") or []}
        _nodo(g, sid, "almacenamiento", etiqueta=nombres.get(ubicacion["almacenamiento"]) or ubicacion["almacenamiento"])
        _enlace(g, mid, "almacenamiento", sid, "inventario_almacenamientos.recoger")
    carpetas: dict = {}
    for archivo in archivos:
        rev, nombre = archivo.get("revision"), archivo.get("nombre")
        if not isinstance(rev, str) or not rev or not isinstance(nombre, str) or not nombre:
            continue
        vid, rid = f"variante:{repo}@{rev}", f"revision:{repo}@{rev}"
        fid = f"archivo:{repo}@{rev}/{nombre}"
        _nodo(g, vid, "variante", etiqueta=rev[:12]); _nodo(g, rid, "revision", etiqueta=rev)
        if rev not in carpetas:
            carpetas[rev] = bibliotecas.snapshot(repo, rev)
        carpeta = carpetas[rev]
        mostrar = {"accion": {"tipo": "mostrar_archivo", "ruta": f"{carpeta}/{nombre}"}} if carpeta else {}
        _nodo(g, fid, "archivo", etiqueta=nombre, bytes=archivo.get("bytes"), rol=archivo.get("rol"), **mostrar)
        for d, t, h in ((mid, "variante", vid), (mid, "revision", rid), (vid, "revision", rid),
                        (mid, "archivo", fid), (vid, "archivo", fid)):
            _enlace(g, d, t, h, "artefactos.locales_hf")
        if archivo.get("rol") != "principal":
            eid = f"extra:{repo}@{rev}/{nombre}"
            _nodo(g, eid, "extra", etiqueta=nombre, rol=archivo.get("rol"), **mostrar)
            _enlace(g, mid, "extra", eid, "artefactos.clasificar_archivo")
            _enlace(g, eid, "archivo", fid, "artefactos.locales_hf")
        if sid:
            _enlace(g, fid, "almacenamiento", sid, "inventario_almacenamientos.recoger")
    salida = generaciones.listar({"version_contrato": 1, "modelo": ident, "limite": 200,
                                  "incluir_sin_salida": True})
    for job in salida.get("elementos", []) if isinstance(salida, dict) else []:
        jid = job.get("job_id") if isinstance(job, dict) else None
        if not isinstance(jid, str) or not jid:
            continue
        gid = f"generacion:{jid}"
        creada = str(job.get("creada") or "").replace("T", " ")[:19]
        _nodo(g, gid, "generacion", etiqueta=job.get("tipo") or "Generación", **({"datos": {"fecha": creada}} if creada else {}))
        _enlace(g, mid, "generacion", gid, "generaciones.listar")
    for flujo in mapa.get("flujos", []) if isinstance(mapa, dict) else []:
        if any(p.get("repo") == repo for p in flujo.get("principales", []) if isinstance(p, dict)):
            for extra in flujo.get("componentes", []):
                if isinstance(extra, dict) and isinstance(extra.get("repo"), str):
                    eid = _id_componente(extra)
                    _nodo(g, eid, "extra", etiqueta=extra.get("nombre") or extra["repo"],
                          accion={"tipo": "ficha_hf", "repo": extra["repo"]})
                    _enlace(g, mid, "extra", eid, f"componentes.mapa:{flujo.get('flujo', '')}")


def _ficha(modelo: str, catalogo: dict) -> dict:
    ficha = catalogo.get(grafo_hechos.id_catalogo(modelo, catalogo))
    return ficha if isinstance(ficha, dict) else {}


def con_los_de_cada_motor(catalogo: dict, registro: dict) -> dict:
    """El catálogo y los modelos que trae un motor consigo (búsqueda, voz, decisiones), que no están en él. Su ficha se abre
    igual desde el Inventario."""
    propios: dict = {}
    for ident, spec in sorted(registro.items()):
        if not isinstance(spec, dict):
            continue
        modelo = spec.get("modelo") if spec.get("gestion") == "servicio" else None
        if isinstance(modelo, dict):
            suyos = [{**modelo, "repo": modelo.get("pesos") or modelo.get("repo"), "oficial": modelo.get("repo")}]
        else:
            pesos = {p.get("repo") for p in spec.get("pesos") or [] if isinstance(p, dict)}
            suyos = [m for m in spec.get("modelos_conocidos") or [] if isinstance(m, dict) and m.get("repo") in pesos]
        for m in suyos:
            fila = propios.setdefault(m["id"], {"nombre": m.get("nombre") or m["id"], "motor": ident, "motores": {},
                                                "modelo_hf": m.get("repo"), "repo_oficial": m.get("oficial")})
            fila["motores"][ident] = {}
    return {**propios, **catalogo}


def fuentes_actuales(identificador: str) -> dict:
    """Reconstruye la vista con los propietarios en cada consulta; no conserva caché."""
    from . import artefactos, componentes, estado_sistema, generaciones, indice_instalados, inventario_almacenamientos, motores
    registro = motores.registro() or {}
    catalogo = con_los_de_cada_motor(estado_sistema._catalogo() or {}, registro)
    tipo, _, valor = identificador.partition(":")
    repo = valor.split("@", 1)[0] if tipo in ("variante", "revision", "archivo") else None
    if tipo == "extra" and valor.split("@", 1)[0].count("/") == 1:
        repo = valor.split("@", 1)[0]
    elif tipo == "modelo":
        repo = valor
    archivos = {repo: artefactos.locales_hf(repo)} if repo and not repo.startswith("civitai:") else {}
    sidecars = indice_instalados.leer() if tipo in ("modelo", "variante") and "civitai:" in valor else []
    repos = {r for r, items in archivos.items() if items}
    inv = inventario_almacenamientos.recoger(catalogo) if tipo == "almacenamiento" else {}
    trabajo = generaciones.listar({"version_contrato": 1, "job_id": identificador[11:], "limite": 1,
                                   "incluir_sin_salida": True}) if identificador.startswith("generacion:") else {}
    mapa = componentes.mapa() if tipo == "extra" else {}
    modelos = _candidatos(identificador, catalogo, inv, trabajo, mapa, repos, sidecars)
    if modelos and any(not m.startswith("civitai:") for m in modelos) and not inv:
        inv = inventario_almacenamientos.recoger(catalogo)
    if modelos and not mapa:
        mapa = componentes.mapa()
    catalogo_corto = {m: _ficha(m, catalogo) for m in modelos}
    base = proyectar_catalogo(catalogo_corto, registro, desconocidas=False)
    g = {"nodos": {n["id"]: n for n in base["nodos"]},
         "relaciones": {(e["desde"], e["tipo"], e["hacia"]): e for e in base["relaciones"]}}
    if identificador.startswith("motor:") and identificador.split(":", 1)[1] in registro:
        _nodo(g, identificador, "motor", etiqueta=registro[identificador[6:]].get("nombre") or identificador[6:])
    for mid in modelos:
        _nodo(g, f"modelo:{mid}", "modelo", etiqueta=mid)
        ficha = catalogo_corto[mid]
        hf = grafo_hechos.repo_de(ficha, mid)
        locales = archivos.get(hf)
        if locales is None and not hf.startswith("civitai:"):
            locales = artefactos.locales_hf(hf)
        _anadir_dinamico(g, mid, ficha, locales or [], generaciones, inv, mapa)
    grafo_hechos.anadir(modelos, catalogo, registro, lambda *a, **d: _nodo(g, *a, **d), lambda *a, **d: _enlace(g, *a, **d),
                        identificador)
    for ficha in sidecars:
        if not isinstance(ficha, dict) or not isinstance(ficha.get("modelo_id"), int):
            continue
        m = f"modelo:civitai:{ficha['modelo_id']}"
        if m != identificador and f"civitai:{ficha['modelo_id']}" not in modelos:
            continue
        v = f"variante:civitai:{ficha['modelo_id']}:{ficha.get('version_id') or 'sin-version'}"
        _nodo(g, m, "modelo", etiqueta=str(ficha["modelo_id"]))
        _nodo(g, v, "variante", etiqueta=str(ficha.get("version_id") or "Sin revisión"))
        _enlace(g, m, "variante", v, "indice_instalados.sidecars")
    _desconocidas(g)
    return _salida(g)


def consultar(datos: dict, *, fuentes: dict | None = None) -> dict:
    """Devuelve relaciones salientes y entrantes de un identificador estable; con `solo_conocidas`, sin las que
    solo dicen que falta el dato (las que explican por qué falta se quedan). `sin_dato` nombra siempre las que aún no
    se saben."""
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO or set(datos) - {"version_contrato", "id", "limite", "cursor", "solo_conocidas"}:
        return _error(f"se requiere version_contrato {VERSION_CONTRATO}, id y campos admitidos")
    ident = datos.get("id")
    if not isinstance(ident, str) or not ident.strip() or len(ident) > 1024:
        return _error("id no válido")
    limite, cursor = datos.get("limite", 200), datos.get("cursor", 0)
    if isinstance(limite, bool) or not isinstance(limite, int) or not 1 <= limite <= MAX_RELACIONES or \
            isinstance(cursor, bool) or not isinstance(cursor, int) or cursor < 0:
        return _error(f"limite debe estar entre 1 y {MAX_RELACIONES}, y cursor debe ser no negativo")
    g = fuentes if fuentes is not None else fuentes_actuales(ident)
    if not isinstance(g, dict) or not isinstance(g.get("nodos"), list) or not isinstance(g.get("relaciones"), list):
        return _error("las fuentes de relaciones no devolvieron un grafo", "fuente")
    nodos = {n["id"]: n for n in g["nodos"] if isinstance(n, dict) and isinstance(n.get("id"), str)}
    if ident not in nodos:
        return _error("no hay una entidad con ese identificador", "no_encontrado")
    relaciones, sin_dato = [], set()
    for e in g["relaciones"]:
        if not isinstance(e, dict):
            continue
        if e.get("estado") == "desconocido" and e.get("desde") == ident:
            sin_dato.add(e["tipo"])
        if datos.get("solo_conocidas") is True and e.get("estado") == "desconocido" \
                and not (nodos.get(e.get("hacia")) or {}).get("datos"):
            continue
        d, h = e.get("desde"), e.get("hacia")
        if d == ident and h in nodos:
            otro, sentido = h, "saliente"
        elif h == ident and d in nodos:
            otro, sentido = d, "entrante"
        else:
            continue
        relaciones.append({"tipo": e["tipo"], "sentido": sentido, "nodo": nodos[otro],
                           "estado": e["estado"], "evidencia": e.get("evidencia"), "habilita_descarga": False,
                           **({"datos": e["datos"]} if e.get("datos") else {})})
    puesto = {tipo: n for n, tipo in enumerate(ORDEN)}
    relaciones.sort(key=lambda r: (puesto.get(r["tipo"], len(ORDEN)), r["tipo"], r["sentido"], r["nodo"]["id"]))
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None, "id": ident, "nodo": nodos[ident],
            "relaciones": relaciones[cursor:cursor + limite], "sin_dato": sorted(sin_dato),
            "siguiente_cursor": cursor + limite if cursor + limite < len(relaciones) else None}


def _error(mensaje: str, codigo: str = "entrada") -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "error", "error": {"codigo": codigo, "mensaje": mensaje}}
