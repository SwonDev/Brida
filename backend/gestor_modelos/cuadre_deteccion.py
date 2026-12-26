"""Contrasta lo que Brida dice que hay en este Mac con lo que ve un testigo que no usa su código (`testigo.py`).

Se le piden a Brida las mismas órdenes que lee la app y se mira en los dos sentidos: lo que dice y no está, y lo que está y no
dice. Lo que el testigo no ha podido mirar no cuenta como diferencia: sería cambiar una afirmación sin pruebas por otra.

`diferencias` es pura, para probarla con discos y respuestas de mentira; `comprobar` reúne los dos lados de verdad.
"""
from __future__ import annotations

import json
import os
import time
from collections.abc import Callable, Iterator
from concurrent.futures import ThreadPoolExecutor

from . import bibliotecas, idioma, indice_instalados, rutas, testigo, util

ORDENES = ("estado-app", "motores", "modelo-ejecucion listar", "gguf-locales", "almacenamiento", "capacidad")
SI, NO = "instalado", "no_instalado"
_CON_PESOS = frozenset({"motor_habitual", "falta_motor", "falta_autorizacion", "cuarentena", "lista", "no_compatible"})
HOLGURA_GIB = 2.0
VENTANA_USO_S = 3600
CADA_S = 86_400
ARCHIVO = rutas.estado("deteccion.json")
# Lo que se corrige volviendo a leer: el índice de lo instalado, el catálogo o el disco. Lo demás se calcula en el momento.
_DEL_INDICE, _DEL_CATALOGO = "(explorador)", ("modelo_instalado", "modelo_sin_ver", "vision", "contexto_maximo")
_DEL_DISCO = ("sobra_y_se_usa", "tipo_en_almacenamiento", "sin_explicar")
# Lo que cambia de un segundo a otro (Splash suelta los pesos y los vuelve a leer): solo cuenta si sigue igual en otra lectura.
_DEL_MOMENTO = frozenset({"encendido", "memoria", "reposo_sin_decir", "memoria_al_usar", "memoria_que_queda", "version_en_marcha",
                          "version_anterior_sin_decir"})
ENTRE_LECTURAS_S = 3.0
# Tipos que no se confunden: un modelo que lee puede además ver, pero uno de voz, de búsqueda o de decisión no es de texto.
_LEEN = frozenset({"texto", "multimodal", "codigo"})
_SUENAN = frozenset({"audio", "audio_voz"})
Diferencia = dict[str, object]


def _fila(que: str, de: str, brida: object, mac: object) -> Diferencia:
    return {"que": que, "de": de, "brida": brida, "mac": mac}


def _variantes(ficha: dict) -> dict[str, dict]:
    """Cada motor con el que se puede cargar un modelo del catálogo, con lo suyo."""
    motores = ficha.get("motores")
    return motores if isinstance(motores, dict) and motores else {str(ficha.get("motor")): ficha}


def _elegida(ficha: dict) -> dict:
    return _variantes(ficha).get(str(ficha.get("motor_elegido") or ficha.get("motor"))) or ficha


# ── Modelos ──────────────────────────────────────────────────────────────────────────────────────────────────────

def _repos(visto: dict) -> dict[str, list[dict]]:
    repos: dict[str, list[dict]] = {}
    for c in (c for b in visto["bibliotecas"] for c in b["conjuntos"]):
        if repo := testigo.repo_de(c["carpeta"]):
            repos.setdefault(repo, []).append(c)
    return repos


def _resumen(conjuntos: list[dict]) -> str:
    """Muchos modelos de música, de 3D o para recortar van sueltos y sin ficha. El testigo ve sus pesos enteros, pero no que sean un
    modelo: eso es no saberlo, no que falten."""
    estado = testigo.resumir(conjuntos)
    piezas = [c["estado"] for c in conjuntos if c["papel"] == testigo.PIEZA]
    if estado != NO or len(piezas) < len(conjuntos) or not piezas:
        return estado
    return next((e for e in ("danado", "a_medias") if e in piezas), "no_se_sabe")


def _estados(visto: dict) -> dict[str, str]:
    """El estado de cada repositorio. De uno que publica más de lo que se usa cuenta lo que abre quien lo usa."""
    repos = {r: _resumen(cs) for r, cs in _repos(visto).items()}
    return {r: SI if e == "a_medias" and visto["listas"].get(r.lower()) == SI else e for r, e in repos.items()}


def _modelos(dicho: dict, visto: dict) -> Iterator[Diferencia]:
    repos = _estados(visto)
    todo_mirado = all(b["estado"] in ("mirada", "ausente") for b in visto["bibliotecas"])

    def en_el_mac(*candidatos: object) -> str:
        """El mejor estado de un modelo que puede estar en cualquiera de esos sitios: rutas o repositorios."""
        estados = {visto["rutas"].get(c) or repos.get(str(c), NO) for c in candidatos if c}
        estados |= set() if todo_mirado else {"no_se_sabe"}
        return next((e for e in (SI, "no_se_sabe", "danado", "a_medias") if e in estados), NO)

    for m in dicho["estado-app"].get("modelos_servicio") or []:
        real = en_el_mac(m.get("pesos"), m.get("repo"))
        if real == NO and m.get("activo"):
            continue   # contesta: lo tiene, aunque lo guarde donde Brida no mira
        if real != "no_se_sabe" and m.get("instalado") is not None and m["instalado"] != (real == SI):
            yield _fila("modelo_instalado", m["id"], SI if m.get("instalado") else NO, real)
    filas = {m["repo"]: m for m in dicho["modelo-ejecucion listar"].get("modelos") or []}
    for repo, m in filas.items():
        real = en_el_mac(repo)
        if m["estado"] in _CON_PESOS and real not in (SI, "no_se_sabe"):
            yield _fila("modelo_instalado", repo, SI, real)
        elif real == SI and (m["estado"] == "faltan_pesos" or m["estado"] == "pieza" and (m.get("pieza") or {}).get("papel") != "servicio"):
            yield _fila("modelo_instalado", repo, m["estado"], SI)
    # Lo que marca «Instalado» el Explorador y lo que la barra ofrece activar salen de estos dos archivos.
    for donde, suyos in (("explorador", dicho["indice"]), ("barra", dicho["detectados"])):
        for repo in suyos or []:
            if (real := en_el_mac(repo)) not in (SI, "no_se_sabe"):
                yield _fila("modelo_instalado", repo, f"{SI} ({donde})", real)
    if dicho["indice"] is not None:
        yield from (_fila("modelo_sin_ver", r, f"{NO} (explorador)", SI) for r, e in repos.items() if e == SI and r not in dicho["indice"])
    if filas:
        yield from (_fila("modelo_sin_ver", r, NO, SI) for r, e in repos.items() if e == SI and r not in filas)


def _archivos(dicho: dict, visto: dict) -> Iterator[Diferencia]:
    """Los GGUF que Brida encuentra sueltos, contra los que hay: ni uno de menos, y con su tamaño y su cuantización."""
    if not dicho["gguf-locales"] or dicho["gguf-locales"].get("truncado"):
        return
    dichos = {os.path.realpath(m["ruta"]): m for m in dicho["gguf-locales"].get("modelos") or []}
    for c in (c for b in visto["bibliotecas"] for c in b["conjuntos"] if c["archivos"][0].lower().endswith(".gguf")):
        suyos = [dichos[r] for r in c["reales"] if r in dichos]
        if not suyos and c["estado"] == SI:
            yield _fila("archivo_sin_ver", c["nombre"], NO, SI)
        elif suyos and len(suyos) == len(c["reales"]) and sum(m["bytes"] for m in suyos) != c["bytes"]:
            yield _fila("tamano", c["nombre"], sum(m["bytes"] for m in suyos), c["bytes"])
        if suyos and c["cuantizacion"] and str(suyos[0].get("cuantizacion") or "").removeprefix("UD-") != c["cuantizacion"]:
            yield _fila("cuantizacion", c["nombre"], suyos[0].get("cuantizacion"), c["cuantizacion"])


def _fichas(dicho: dict, visto: dict) -> Iterator[Diferencia]:
    """Lo que dice cada chat de sí mismo: si ve imágenes, su contexto y el programa con el que se carga."""
    for m in dicho["estado-app"].get("modelos") or []:
        ficha = _elegida(dicho["catalogo"].get(m["id"]) or {})
        pesos = visto["conjuntos"].get(ficha.get("pesos") or ficha.get("ruta")) or []
        if m.get("vision") and pesos and not any(c["vision"] for c in pesos):
            ojos = visto["rutas"].get(ficha.get("mmproj"), NO)
            if ojos not in (SI, "no_se_sabe"):
                yield _fila("vision", m["id"], True, ojos)
        tope = max((c["contexto"] for c in pesos if c["contexto"]), default=None)
        if tope and (m.get("contexto_max") or 0) > tope:
            yield _fila("contexto_maximo", m["id"], m["contexto_max"], tope)


# ── Quién usa cada cosa y qué es ─────────────────────────────────────────────────────────────────────────────────

def _quien_lo_usa(dicho: dict, visto: dict) -> dict[str, str]:
    """{repositorio en minúsculas: quién lo usa}: lo que carga cada motor que no se ha desinstalado y lo que un programa tiene abierto."""
    usan = {repo: f"motor {motores[0]}" for repo, motores in dicho["usan"].items()}
    de_archivo = {real: repo for repo, cs in _repos(visto).items() for c in cs for real in c["reales"]}
    for ruta, programas in (visto["abiertos"] or {}).items():
        if repo := de_archivo.get(ruta) or testigo.repo_de(os.path.dirname(ruta)):
            usan[repo.lower()] = ", ".join(programas)
    return usan


def _sobrantes(dicho: dict, visto: dict) -> Iterator[Diferencia]:
    """Lo que Brida da por sobrante o propone borrar, contra lo que alguien usa. Un archivo suelto abierto también cuenta."""
    if not (lectura := dicho["almacenamiento"]):
        return
    usan, propuestos = _quien_lo_usa(dicho, visto), (lectura.get("propuesta_limpieza") or {}).get("elementos") or []
    abiertos = visto["abiertos"] or {}
    huerfanos = [h["ruta"] for h in lectura.get("huggingface") or [] if h.get("huerfano")]
    huerfanos += [e["ruta"] for e in propuestos if str(e.get("tipo")).startswith("huerfano")]
    for ruta in dict.fromkeys(huerfanos):
        nombre = os.path.basename(ruta)
        repo = nombre.removeprefix("models--").replace("--", "/", 1) if nombre.startswith("models--") else nombre
        if quien := usan.get(repo.lower()):
            yield _fila("sobra_y_se_usa", repo, "sobra", quien)
    for ruta in (r for e in propuestos for r in (e["ruta"], *(e.get("partes") or ()))):
        if programas := abiertos.get(os.path.realpath(ruta)):
            yield _fila("sobra_y_se_usa", os.path.basename(ruta), "limpiar", ", ".join(programas))


def _tipos(dicho: dict, visto: dict) -> Iterator[Diferencia]:
    """De qué tipo dice Brida que es cada modelo. «No se sabe» solo vale si ni sus archivos, ni quien lo usa, ni el modelo al que
    acompaña lo dicen; y entonces tiene que decir qué es."""
    repos = _repos(visto)
    inventario = {m["repo"]: m for m in dicho["modelo-ejecucion listar"].get("modelos") or []}
    almacen = {h["repo"]: h for h in (dicho["almacenamiento"] or {}).get("huggingface") or [] if h.get("repo") in repos}

    def real(repo: str) -> str | None:
        propio = next((c["tipo"] for c in repos[repo] if c["papel"] == testigo.MODELO and c["tipo"]), None)
        usado = any(u.get("modelo") in dicho["catalogo"] for u in (almacen.get(repo) or {}).get("usado_por") or [])
        return dicho["usan"].get(repo.lower(), [None, None])[1] or propio or ("texto" if usado else None)

    for repo in repos:
        dichos = {que: ficha[repo].get("modalidad") for que, ficha in (("tipo_en_almacenamiento", almacen), ("tipo_en_inventario", inventario))
                  if repo in ficha}
        es = real(repo)
        for que, tipo in dichos.items():
            if es and (tipo is None or tipo != es and not any({tipo, es} <= iguales for iguales in (_LEEN, _SUENAN))):
                yield _fila(que, repo, tipo, es)
        if len(tipos := {t for t in dichos.values() if t}) == 2 and not tipos <= _SUENAN:
            yield _fila("tipo_distinto", repo, *sorted(tipos))
        if repo in almacen and not almacen[repo].get("modalidad") and not almacen[repo].get("que_es") and not es:
            yield _fila("sin_explicar", repo, None, "sin_tipo")


# ── Motores ──────────────────────────────────────────────────────────────────────────────────────────────────────

def _misma(una: str, otra: str) -> bool:
    """`v0.3.75-31776940` y `0.3.75` son la misma versión; `1.9.1` y `1.9.12`, no."""
    a, b = (v.lower().removeprefix("prism-").lstrip("v") for v in (una, otra))
    corta, larga = sorted((a, b), key=len)
    return larga == corta or larga.startswith(corta) and not larga[len(corta)].isalnum() and larga[len(corta)] != "."


def _motores(dicho: dict, visto: dict) -> Iterator[Diferencia]:
    for m in dicho["motores"].get("motores") or []:
        real, version = visto["motores"].get(m["id"]), m.get("version_instalada")
        if real is None:
            continue
        if version and real["arranca"] is False:
            yield _fila("motor_no_arranca", m["id"], version, None)
        elif version and real["dice"] and not _misma(version, real["dice"]):
            yield _fila("motor_version", m["id"], version, real["dice"])
        elif not version and real["arranca"] is not False and (real["arranca"] or real["dice"]) and m.get("situacion") == NO:
            yield _fila("motor_sin_ver", m["id"], NO, real["dice"] or SI)


# ── Lo que está encendido ────────────────────────────────────────────────────────────────────────────────────────

def _version_de(programas: list[str], raiz: str) -> str | None:
    """La versión del motor que está corriendo, por la carpeta desde la que se abrió."""
    for p in programas:
        if p.startswith(raiz + os.sep):
            partes = p[len(raiz) + 1:].split(os.sep)
            if len(partes) > 2 and any(x.isdigit() for x in partes[1]):
                return partes[1]
    return None


def _de_otro(motor: str | None, real: dict, dicho: dict, visto: dict) -> bool:
    """Si lo que atiende en el puerto no es el motor del modelo: ninguno de sus programas sale de la carpeta de motores, y el de ese
    motor sí tendría que salir de ahí."""
    raiz = dicho["raiz_motores"] + os.sep
    return motor in visto["compilados"] and not any(p.startswith(raiz) for p in real["programas"])


def _encendidos(dicho: dict, visto: dict) -> Iterator[Diferencia]:
    if not visto["puertos"]:
        return
    for m in dicho["estado-app"].get("modelos") or []:
        if not m.get("puerto") or str(m["puerto"]) not in visto["puertos"]:
            continue
        real = visto["puertos"][str(m["puerto"])]
        if real and _de_otro(m.get("motor"), real, dicho, visto):
            real = None
        if real and real.get("responde") is False:
            real = None
        if bool(m.get("activo")) != (real is not None):
            yield _fila("encendido", m["id"], bool(m.get("activo")), real is not None)
        if not m.get("activo") or not real:
            continue
        pesos = sum(c["bytes"] for c in visto["conjuntos"].get(_elegida(dicho["catalogo"].get(m["id"]) or {}).get("pesos")) or [])
        if real["bytes"] and m.get("ram_gib") is not None:   # los pesos que se leen del disco según hacen falta cuentan o no
            minimo, maximo = real["bytes"] / 1024 ** 3 - HOLGURA_GIB, (real["bytes"] + pesos) / 1024 ** 3 + HOLGURA_GIB
            if not minimo <= m["ram_gib"] <= maximo:
                yield _fila("memoria", m["id"], m["ram_gib"], round(real["bytes"] / 1024 ** 3, 1))
        yield from _reposo(m, _elegida(dicho["catalogo"].get(m["id"]) or {}), real, pesos)
        corre = _version_de(real["programas"], dicho["raiz_motores"])
        if corre and m.get("version_motor") and not _misma(corre, m["version_motor"]):
            yield _fila("version_en_marcha", m["id"], m["version_motor"], corre)
        motor = next((x for x in dicho["motores"].get("motores") or [] if x["id"] == m.get("motor")), {})
        activa, avisa = motor.get("version_instalada"), {x["modelo"]: x["version"] for x in motor.get("siguen_con") or []}
        if corre and activa and not _misma(corre, activa) and not _misma(corre, avisa.get(m["id"], "")):
            yield _fila("version_anterior_sin_decir", m["id"], activa, corre)


def _reposo(m: dict, ficha: dict, real: dict, pesos: int) -> Iterator[Diferencia]:
    """Un modelo que ha soltado sus pesos ocupa muy poco, y es verdad; callar que al contestar los vuelve a pedir, no."""
    declarados = ficha.get("pesos_gib")
    de_verdad = min(p for p in (pesos / 1024 ** 3 or None, declarados, float("inf")) if p)
    ocupa = m.get("ram_gib")
    if not real["bytes"] or ocupa is None or m.get("trabajando") or max(ocupa, real["bytes"] / 1024 ** 3) >= de_verdad / 2:
        return
    if not m.get("en_reposo"):
        yield _fila("reposo_sin_decir", m["id"], ocupa, round(de_verdad, 1))
    if (m.get("al_usar_gib") or 0) < min(de_verdad, declarados or de_verdad):
        yield _fila("memoria_al_usar", m["id"], m.get("al_usar_gib"), round(de_verdad, 1))


def _hueco(dicho: dict, visto: dict) -> Iterator[Diferencia]:
    """Lo que Brida dice que queda para otro modelo, contra lo que ocuparán los encendidos cuando contesten."""
    memoria = (dicho["capacidad"] or {}).get("memoria") or {}
    quedan, total = memoria.get("quedan_para_modelos_gib"), memoria.get("para_modelos_gib")
    encendidos = [m for m in dicho["estado-app"].get("modelos") or [] if m.get("activo")]
    if quedan is None or total is None or not encendidos:
        return
    ocuparan = sum(m.get("al_usar_gib") or m.get("ram_gib") or 0 for m in encendidos)
    if quedan > max(0.0, total - ocuparan) + HOLGURA_GIB:
        yield _fila("memoria_que_queda", encendidos[0]["id"], quedan, round(max(0.0, total - ocuparan), 1))


def _uso(dicho: dict, visto: dict) -> Iterator[Diferencia]:
    """Cada petición de Uso, contra la que apuntó el motor en el mismo segundo y con la misma respuesta."""
    for modelo, servidas in visto["registros"].items():
        mal, parejas, ritmos = [], 0, []
        for p in (p for p in dicho["peticiones"] if p.get("modelo") == modelo and p.get("completion_tokens")):
            segundo = int(time.strftime("%H", t := time.localtime(p["ts"]))) * 3600 + t.tm_min * 60 + t.tm_sec
            suyas = [s for s in servidas if s["salida"] == p["completion_tokens"] and s["de_cache"] == (p.get("cached_tokens") or 0)
                     and abs(s["segundo"] - segundo) <= 2]
            if len(suyas) != 1:
                continue   # dos iguales a la vez no se pueden distinguir
            parejas += 1
            if p.get("prompt_tokens") != suyas[0]["entrada"]:
                mal.append((p.get("prompt_tokens"), suyas[0]["entrada"]))
            if p["completion_tokens"] >= 64 and p.get("decode_tok_s") and suyas[0]["tok_s"]:
                ritmos.append(p["decode_tok_s"] / suyas[0]["tok_s"])
        if parejas >= 5 and len(mal) > parejas * 0.05:
            yield _fila("tokens_de_uso", modelo, sum(a or 0 for a, _ in mal), sum(b for _, b in mal))
        if len(ritmos) >= 5 and not 0.8 <= (medio := sorted(ritmos)[len(ritmos) // 2]) <= 1.25:
            yield _fila("velocidad_de_uso", modelo, round(medio, 2), 1)


def diferencias(dicho: dict, visto: dict) -> list[Diferencia]:
    """Todo lo que no cuadra, sin repetir."""
    salida: list[Diferencia] = []
    for parte in (_modelos, _archivos, _fichas, _sobrantes, _tipos, _motores, _encendidos, _hueco, _uso):
        for d in parte(dicho, visto):
            if d not in salida:
                salida.append(d)
    return salida


# ── Los dos lados, de verdad ─────────────────────────────────────────────────────────────────────────────────────

def _binarios() -> dict[str, str]:
    """El programa que abre Brida para cada motor, como lo nombra su registro."""
    from . import motores
    return {i: ruta for i, m in motores.registro().items() if isinstance(m, dict) and (ruta := motores.programa(i))}


def _declarados() -> tuple[dict[str, list], dict[str, list[dict]]]:
    """({repositorio en minúsculas: [motor que lo carga, tipo que declara]}, {repositorio: sus listas de archivos}) tal como están
    escritos en el registro de motores. Lo que la persona ha desinstalado no usa nada."""
    from . import motores
    usan: dict[str, list] = {}
    listas: dict[str, list[dict]] = {}
    for ident, m in motores.registro().items():
        if not isinstance(m, dict) or m.get("desinstalado"):
            continue
        tipos = {str(c.get("repo")).lower(): c.get("modalidad") for c in m.get("modelos_conocidos") or [] if isinstance(c, dict)}
        servicio = m["modelo"] if isinstance(m.get("modelo"), dict) else {}
        for bloque in (b for b in m.get("pesos") or [] if isinstance(b, dict) and b.get("repo")):
            repo = str(bloque["repo"]).lower()
            usan.setdefault(repo, [ident, tipos.get(repo)])
            usan[repo][1] = usan[repo][1] or tipos.get(repo)
            listas.setdefault(repo, []).append(bloque)
        for repo in (servicio.get(c) for c in ("repo", "pesos", "pesos_bf16")):
            if isinstance(repo, str) and repo.count("/") == 1:
                usan.setdefault(repo.lower(), [ident, next(iter(m.get("modalidades") or []), None)])
        for repo in (m.get("piezas") or {}).get("repos") or []:
            usan.setdefault(str(repo).lower(), [ident, None])
    return usan, listas


def _peticiones(ahora: float) -> list[dict]:
    """Las de la última hora; el registro está en orden."""
    salida = []
    try:
        with open(rutas.estado("peticiones.jsonl"), "rb") as f:
            f.seek(max(0, os.fstat(f.fileno()).st_size - (4 << 20)))
            lineas = f.read().decode("utf-8", "replace").splitlines()[1:]
    except OSError:
        return []
    for linea in lineas:
        try:
            p = json.loads(linea)
        except ValueError:
            continue
        if isinstance(p, dict) and util.reciente(p.get("ts"), VENTANA_USO_S, ahora):
            salida.append(p)
    return salida


def leer_brida(pedir: Callable[[str], dict]) -> dict:
    with ThreadPoolExecutor(2) as hilos:
        dicho = dict(zip(ORDENES, hilos.map(pedir, ORDENES), strict=True))
    # Lo mismo que ven el explorador y la barra: un índice hecho por otra versión de Brida se rehace antes de contestar.
    if indice_instalados.de_otra_regla():
        indice_instalados.recalcular()
    indice, detectados = indice_instalados.vigente(), indice_instalados.detectados()
    catalogo = util.leer_json(rutas.CATALOGO, {})
    usan, listas = _declarados()
    return {**dicho, "usan": usan, "listas": listas, "catalogo": catalogo if isinstance(catalogo, dict) else {}, "raiz_motores": os.path.realpath(rutas.RUNTIMES),
            "indice": [r for r in indice.get("repos_hf") or [] if isinstance(r, str)] if indice is not None else None,
            "detectados": [d["repo"] for d in detectados if d.get("repo")] if detectados is not None else None,
            "peticiones": _peticiones(time.time())}


def _mirar_listas(bloques: list[dict], bibliotecas: list[dict]) -> str:
    """El testigo dice si está entero lo que se usa de un repositorio: con algo empezado y a medias, no lo está."""
    estados = []
    for bloque in bloques:
        carpeta = "models--" + bloque["repo"].replace("/", "--")
        copias = [os.path.join(b["raiz"], carpeta, "snapshots", bloque["commit"]) for b in bibliotecas]
        estados.append((testigo.aparte("lista", json.dumps([copias, bloque["archivos"]])) or "no_se_sabe", bool(bloque.get("acompana_a"))))
    dichos = {e for e, _ in estados}
    return next((e for e in ("no_se_sabe", "a_medias") if e in dichos), SI if (SI, False) in estados else NO)


def mirar_mac(dicho: dict, *, raices: list[str] | None = None, binarios: dict[str, str] | None = None) -> dict:
    """Lo que ve el testigo de aquello de lo que habla Brida, y de todo lo demás que haya en las bibliotecas."""
    rutas_dichas = {f[c] for ficha in dicho["catalogo"].values() if isinstance(ficha, dict) for f in _variantes(ficha).values()
                    if isinstance(f, dict) for c in ("pesos", "ruta", "mmproj") if isinstance(f.get(c), str) and os.path.isabs(f[c])}
    rutas_dichas |= {m["pesos"] for m in dicho["estado-app"].get("modelos_servicio") or [] if str(m.get("pesos") or "").startswith(("/", "~"))}
    binarios = _binarios() if binarios is None else binarios
    puertos = sorted({m["puerto"] for m in dicho["estado-app"].get("modelos") or [] if m.get("puerto")})
    activos = [m["id"] for m in dicho["estado-app"].get("modelos") or [] if m.get("activo")]
    with ThreadPoolExecutor(2) as hilos:
        bibliotecas = testigo.mirar_modelos(testigo.bibliotecas(os.path.expanduser("~")) if raices is None else raices)
        lista = sorted(rutas_dichas)
        vistas = dict(zip(lista, hilos.map(lambda r: testigo.aparte("ruta", r) or {"estado": "no_se_sabe", "conjuntos": []}, lista),
                          strict=True))
        motores = dict(zip(binarios, hilos.map(lambda b: testigo.aparte("version", b), binarios.values()), strict=True))
        estan = {r.lower() for r in _repos({"bibliotecas": bibliotecas})}
        listas = dict(zip(dicho["listas"], hilos.map(lambda repo: _mirar_listas(dicho["listas"][repo], bibliotecas) if repo in estan else NO,
                                                     dicho["listas"]), strict=True))
        abiertos = testigo.aparte("abiertos", json.dumps([b["raiz"] for b in bibliotecas]))
        registros = {i: testigo.aparte("registro", os.path.join(rutas.LOGS_SERVICIOS, f"{i}.log")) or [] for i in activos}
    return {"bibliotecas": bibliotecas, "rutas": {r: v["estado"] for r, v in vistas.items()},
            "conjuntos": {r: v["conjuntos"] for r, v in vistas.items()}, "motores": motores, "registros": registros,
            "listas": listas, "abiertos": abiertos,
            "compilados": [i for i, b in binarios.items()
                           if os.path.realpath(b).startswith(dicho["raiz_motores"] + os.sep) and testigo.es_programa(b)],
            "puertos": testigo.aparte("puertos", ",".join(map(str, puertos))) or {} if puertos else {}}


def comprobar(pedir: Callable[[str], dict] | None = None, *, mirar: Callable[[dict], dict] = mirar_mac,
              dormir: Callable[[float], None] = time.sleep) -> dict:
    """El resultado. Lo que no se ha podido leer o mirar va en `sin_mirar`: con algo ahí no se afirma que todo cuadra."""
    from .cuadre import leer
    dicho = leer_brida(pedir or leer)
    visto = mirar(dicho)
    if mirar is mirar_mac:
        from . import motores
        motores.anotar_arranques({i: v["arranca"] for i, v in visto["motores"].items() if v and v["arranca"] is not None})
    distintas = diferencias(dicho, visto)
    if any(d["que"] in _DEL_MOMENTO for d in distintas):
        dormir(ENTRE_LECTURAS_S)
        dicho = leer_brida(pedir or leer)
        visto = mirar(dicho)
        siguen = {(d["que"], d["de"]): d for d in diferencias(dicho, visto)}
        distintas = [siguen.get((d["que"], d["de"]), d) for d in distintas if d["que"] not in _DEL_MOMENTO or (d["que"], d["de"]) in siguen]
    sin_mirar = [o for o in ORDENES if not dicho[o]] + [b["raiz"] for b in visto["bibliotecas"] if b["estado"] not in ("mirada", "ausente")]
    return {"version_contrato": 1, "capturado": int(time.time()), "estado": "distinto" if distintas else "sin_mirar" if sin_mirar else "cuadra",
            "sin_mirar": sin_mirar, "diferencias": distintas}


# ── Que se corrija solo ──────────────────────────────────────────────────────────────────────────────────────────

def firma() -> str:
    """Lo que cambia al instalar, borrar, mover o actualizar un modelo, un motor o Brida. Cuesta unas decenas de `stat`."""
    import hashlib
    mirar = [*bibliotecas.hubs(), *(b.models for b in bibliotecas.todas()), *(b.imagen for b in bibliotecas.todas()), rutas.CATALOGO, rutas.OVERRIDES,
             rutas.RUNTIMES, *(os.path.join(rutas.RUNTIMES, n, "actual") for n in rutas.scandir_nombres_acotado(rutas.RUNTIMES)[0]),
             os.path.join(os.path.dirname(__file__), "RELEASE_VERSION")]
    vistos = []
    for ruta in mirar:
        estado, info = rutas.stat_acotado(ruta, seguir=False)
        vistos.append(f"{ruta}:{info.st_ino}:{info.st_mtime_ns}" if info else f"{ruta}:{estado}")
    return hashlib.sha256("|".join(vistos).encode()).hexdigest()


def toca(ahora: float | None = None, *, vista: str | None = None) -> str | None:
    """La firma con la que hay que volver a mirar, o `None` si lo último sigue valiendo. `vista` es la de la pasada anterior:
    mientras algo siga cambiando (una descarga, una copia) se espera a que acabe."""
    ultima, actual = util.leer_json(ARCHIVO, {}) or {}, firma()
    al_dia = ultima.get("firma") == actual and util.reciente(ultima.get("capturado"), CADA_S, time.time() if ahora is None else ahora)
    return None if al_dia or vista != actual else actual


def arreglar(distintas: list[Diferencia], *, orden: Callable[[list[str]], object] | None = None) -> list[str]:
    """Vuelve a leer lo que está mal apuntado. No borra, no descarga, no enciende y no para nada."""
    import subprocess
    orden = orden or (lambda a: subprocess.run(a, capture_output=True, timeout=300, stdin=subprocess.DEVNULL))
    hecho = []
    if any(_DEL_INDICE in f"{d['brida']}" for d in distintas):
        indice_instalados.recalcular()
        hecho.append("indice")
    if any(d["que"] in _DEL_DISCO for d in distintas):
        from . import almacenamiento
        almacenamiento.guardar_cache(almacenamiento.calcular())
        hecho.append("disco")
    if any(d["que"] in _DEL_CATALOGO and _DEL_INDICE not in f"{d['brida']}" for d in distintas):
        orden([rutas.orden_propia("mcode-catalogo")])
        hecho.append("catalogo")
    return hecho


def pasada(pedir: Callable[[str], dict] | None = None, *, mirar: Callable[[dict], dict] = mirar_mac,
           corregir: Callable[[list[Diferencia]], list[str]] = arreglar) -> dict:
    """Mira, corrige lo que se pueda y vuelve a mirar. Solo cuenta lo que sigue mal en la segunda lectura: entre una respuesta y
    otra se puede encender o borrar algo. Guarda el resultado, que es lo que lee el vigilante."""
    actual = firma()
    primera = resultado = comprobar(pedir, mirar=mirar)
    arreglado: list[str] = []
    if primera["diferencias"]:
        arreglado = corregir(primera["diferencias"])
        resultado = comprobar(pedir, mirar=mirar)
        antes = {(d["que"], d["de"]) for d in primera["diferencias"]}
        resultado["diferencias"] = [d for d in resultado["diferencias"] if (d["que"], d["de"]) in antes]
        if not resultado["diferencias"]:
            resultado["estado"] = "sin_mirar" if resultado["sin_mirar"] else "cuadra"
    resultado = {**resultado, "firma": actual, "arreglado": arreglado,
                 "corregidas": [d for d in primera["diferencias"] if d not in resultado["diferencias"]]}
    util.guardar_json(ARCHIVO, resultado, 0o600)
    return resultado


def ultima() -> dict:
    """Lo que salió la última vez, o vacío si aún no se ha mirado."""
    datos = util.leer_json(ARCHIVO, {})
    return datos if isinstance(datos, dict) else {}


def aviso(resultado: dict) -> str | None:
    """Lo que se le dice a la persona de lo que no se ha podido corregir; `None` si no hay nada que decir."""
    if resultado.get("estado") != "distinto" or not resultado.get("diferencias"):
        return None
    from . import estado, motores
    d = resultado["diferencias"][0]
    que, de = str(d["que"]), str(d["de"])
    if que == "sobra_y_se_usa":
        return idioma.texto("deteccion_sobra_y_se_usa", modelo=estado.nombre_visible(de) or de.rsplit("/", 1)[-1])
    if que == "reposo_sin_decir" or que == "memoria_al_usar" or que == "memoria_que_queda":
        return idioma.texto("deteccion_memoria_al_usar", modelo=estado.nombre_visible(de) or de)
    if que.startswith("motor_"):
        nombre = (motores.registro().get(de) or {}).get("nombre") or de
        return idioma.texto("deteccion_motor_no_arranca" if que == "motor_no_arranca" else "deteccion_motor", motor=nombre)
    nombre = estado.nombre_visible(de) or de.rsplit("/", 1)[-1]
    if que in ("modelo_instalado", "modelo_sin_ver", "archivo_sin_ver"):
        return idioma.texto("deteccion_modelo_no_visto" if d["mac"] == SI else "deteccion_modelo_incompleto", modelo=nombre)
    return idioma.texto("deteccion_dato", modelo=nombre)
