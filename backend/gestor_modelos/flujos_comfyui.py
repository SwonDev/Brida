"""Los flujos oficiales de ComfyUI dentro del Estudio: ver qué necesita cada uno, traerlo y usarlo.

Solo se ofrecen los que publica ComfyUI y ya vienen con su versión instalada (`componentes.plantillas_oficiales`); nunca
un archivo de fuera, que podría pedir nodos o modelos de cualquier sitio. Un flujo importado es una plantilla más: la
valida, encola, mide y guarda `generar` como las demás, y lo que le falta se descarga como un lote (`flujo:<id>`).

`analizar` dice si un flujo se puede usar aquí y, si no, por qué. No se instala código ni se usan nodos de pago.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import tempfile

from . import componentes, idioma, motores, rutas, util
from .conversor_flujos import NoConvertible, convertir, es_cable, necesarios

VERSION_CONTRATO = 1
FICHAS, VEREDICTOS, IMPORTADOS = "nodos-comfyui.json", "flujos-comfyui.json", "flujos-comfyui"
NODOS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "nodos_comfyui.py")
RE_FLUJO = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,119}\Z")
PREFIJO = "flujo-"
RE_ID = re.compile(PREFIJO + r"[a-z0-9-]{1,28}-[0-9a-f]{6}\Z")
RE_IMPORTADO = re.compile(r"(" + PREFIJO + r"[a-z0-9-]{1,28}-[0-9a-f]{6})@v([1-9][0-9]{0,5})\.json\Z")
RE_PESO = re.compile(r"\.(safetensors|gguf|sft|ckpt|pth?|bin|onnx)\Z", re.I)
MAX_IMAGENES = 6
IMAGENES = ("imagen", "referencia", *(f"imagen_{i}" for i in range(2, MAX_IMAGENES)))
# Nodo que guarda → tipo del resultado. Lo demás que guarda ComfyUI (modelos, latentes, conjuntos de datos) no se ejecuta.
GUARDAN = {"SaveImage": "imagen", "SaveImageAdvanced": "imagen", "SaveVideo": "video", "SaveWEBM": "video",
           "SaveAudio": "audio", "SaveAudioMP3": "audio", "SaveAudioOpus": "audio", "SaveAudioAdvanced": "audio"}
GUARDAN_3D = ("SaveGLB", "Save3DAdvanced", "SaveSplat")
MODOS = {"imagen": ("txt2img", "img2img"), "video": ("txt2vid", "img2vid"), "audio": ("txt2audio", "audio2audio")}
CARGAN = {"LoadImage": "image", "LoadAudio": "audio"}
SEMILLAS = ("seed", "noise_seed")
NOMBRES_DE_TEXTO = ("prompt", "user_prompt", "text", "text_g", "text_l", "tags", "style", "caption",
                    "high_level_description", "value", "clip_l", "clip_g", "t5xxl", "bert", "mt5xl", "llama", "qwen25_7b",
                    "string_a")
LADOS = (("positive", "+"), ("conditioning", "+"), ("cond1", "+"), ("cond2", "-"), ("negative", "-"))
# A dónde va un texto dice qué es: lo que escribe la persona entra en una instrucción mayor o se elige sin mejorar, y las
# instrucciones para el modelo de lenguaje llegan como sistema o como la plantilla en la que se sustituye.
DE_LA_PERSONA = ("StringReplace.replace", "StringConcatenate.string_b", "ComfySwitchNode.on_false")
DEL_FLUJO = ("StringReplace.string", "StringReplace.find", "StringConcatenate.string_a")


class NoSePuede(Exception):
    """Un flujo que no se puede usar aquí: el código, para la app, y los nombres que ayudan a entenderlo."""

    def __init__(self, codigo: str, *detalle: str):
        super().__init__(codigo)
        self.codigo, self.detalle = codigo, list(dict.fromkeys(detalle))[:6]


# ── Lo que trae el ComfyUI instalado ────────────────────────────────────────────────────────────────────────────
def fichas(*, ejecutar=None) -> dict:
    """Las fichas de los nodos del ComfyUI instalado, en caché por versión."""
    version = motores.version_instalada("comfyui")
    if not version:
        raise NoSePuede("sin_motor")
    ruta = rutas.estado(FICHAS)
    guardado = util.leer_json(ruta, None)
    if isinstance(guardado, dict) and guardado.get("comfyui") == version and guardado.get("nodos"):
        return guardado["nodos"]
    base = os.path.join(motores.carpeta("comfyui"), "actual")
    with tempfile.TemporaryDirectory(prefix="nodos-comfyui-") as temporal:
        salida = os.path.join(temporal, "nodos.json")
        orden = [os.path.join(base, ".venv", "bin", "python"), "-E", "-s", NODOS, os.path.join(base, "ComfyUI"),
                 temporal, salida]
        env = {"PATH": "/usr/bin:/bin", "HOME": temporal, "TMPDIR": temporal, "HF_HUB_OFFLINE": "1",
               "PYTORCH_ENABLE_MPS_FALLBACK": "1"}
        try:
            (ejecutar or (lambda o, e: subprocess.run(o, capture_output=True, timeout=300, env=e, check=False,
                                                      cwd=rutas.cwd_seguro())))(orden, env)
        except (OSError, subprocess.SubprocessError):   # su Python falta a medio actualizar, o no contesta
            raise NoSePuede("sin_nodos") from None
        nodos = util.leer_json(salida, None)
    if not isinstance(nodos, dict) or not nodos:
        raise NoSePuede("sin_nodos")
    util.guardar_json(ruta, {"comfyui": version, "nodos": nodos}, 0o600)
    return nodos


def _leer_flujo(nombre: str) -> dict:
    carpeta, _ = componentes.plantillas_oficiales()
    if not carpeta or not RE_FLUJO.match(nombre) or nombre.startswith(("api_", "index")):
        raise NoSePuede("no_existe")
    ruta = os.path.join(carpeta, nombre + ".json")
    if os.path.islink(ruta) or not os.path.isfile(ruta) or os.path.getsize(ruta) > componentes.MAX_BLUEPRINT_BYTES:
        raise NoSePuede("no_existe")
    flujo = util.leer_json(ruta, None)
    if not isinstance(flujo, dict) or not isinstance(flujo.get("nodes"), list):
        raise NoSePuede("no_existe")
    return flujo


def _indice() -> dict[str, dict]:
    """nombre → título, descripción, tipo y tamaño, en el idioma de la app; lo que publica ComfyUI."""
    carpeta, _ = componentes.plantillas_oficiales()
    res: dict[str, dict] = {}
    archivo = {"es": "index.es.json", "zh-Hans": "index.zh.json"}.get(idioma.de_la_persona(), "index.json")
    grupos = util.leer_json(os.path.join(carpeta or "", archivo), None) or \
        util.leer_json(os.path.join(carpeta or "", "index.json"), None) or []
    for g in grupos:
        for t in g.get("templates") or []:
            nombre = str(t.get("name") or "")
            if nombre and nombre not in res and RE_FLUJO.match(nombre) and not nombre.startswith("api_"):
                res[nombre] = {"flujo": nombre, "titulo": str(t.get("title") or nombre)[:160],
                               "descripcion": str(t.get("description") or "")[:600], "seccion": str(g.get("title") or "")[:60],
                               "medio": t.get("mediaType"), "usos": int(t.get("usage") or 0)}
    return res


# ── De flujo a plantilla ────────────────────────────────────────────────────────────────────────────────────────
def _entrada_de(ficha: dict, nombre: str) -> tuple[str, dict]:
    """(tipo, configuración) de una entrada fija de un nodo; vacío si es de un control dinámico."""
    entradas = ficha.get("input") or {}
    spec = (entradas.get("required") or {}).get(nombre) or (entradas.get("optional") or {}).get(nombre)
    if not isinstance(spec, list) or not spec:
        return "", {}
    return "COMBO" if isinstance(spec[0], list) else str(spec[0]), spec[1] if len(spec) > 1 and isinstance(spec[1], dict) else {}


def _salidas(grafo: dict) -> tuple[list[str], str]:
    """Los nodos que guardan el resultado y de qué tipo es. Las vistas previas no cuentan, salvo que no haya otra cosa."""
    guardan = {i: GUARDAN[n["class_type"]] for i, n in grafo.items() if n["class_type"] in GUARDAN}
    if not guardan:
        for i, n in grafo.items():
            if n["class_type"] == "PreviewImage" and "images" in n["inputs"]:
                grafo[i] = {"class_type": "SaveImage", "inputs": {"images": n["inputs"]["images"], "filename_prefix": ""}}
                guardan[i] = "imagen"
    if not guardan:
        if any(n["class_type"] in GUARDAN_3D for n in grafo.values()):
            raise NoSePuede("salida_3d")
        raise NoSePuede("sin_salida")
    tipo = next(t for t in ("video", "imagen", "audio") if t in guardan.values())
    return [i for i, t in guardan.items() if t == tipo], tipo


def _comprobar_nodos(grafo: dict, nodos: dict) -> None:
    nombres = [n["class_type"] for n in grafo.values()]
    if ajenos := sorted({c for c in nombres if c not in nodos}):
        raise NoSePuede("nodo_ajeno", *ajenos)
    if de_pago := sorted({c for c in nombres if nodos[c].get("api_node")}):
        raise NoSePuede("nube", *de_pago)
    for i, n in grafo.items():
        obligatorias = nodos[n["class_type"]].get("input", {}).get("required") or {}
        for nombre, spec in obligatorias.items():
            tipo, conf = _entrada_de(nodos[n["class_type"]], nombre)
            dinamica = tipo in ("COMFY_AUTOGROW_V3", "COMFY_DYNAMICGROUP_V3", "COMFY_DYNAMICSLOT_V3")
            if nombre not in n["inputs"] and not dinamica:
                raise NoSePuede("incompleto", n["class_type"])


def _pesos(grafo: dict, flujo: dict) -> dict[str, dict]:
    """Sustituye cada archivo de pesos por su hueco y devuelve las reglas para encontrarlo o descargarlo."""
    lista: list = []
    componentes._modelos(flujo, lista)
    oficiales = {a["nombre"]: a for m in lista if (a := componentes.archivo_de(m))}
    reglas, sin_origen = {}, []
    for n in grafo.values():
        for nombre, v in n["inputs"].items():
            if not isinstance(v, str) or not RE_PESO.search(v):
                continue
            archivo = v.replace("\\", "/").rsplit("/", 1)[-1]
            a = oficiales.get(archivo)
            if a is None:
                sin_origen.append(archivo)
                continue
            rol = next((r for r, regla in reglas.items() if regla["oficiales"] == [archivo]), None)
            if rol is None:
                rol = f"pieza_{len(reglas) + 1}"
                reglas[rol] = {"carpeta": a["carpeta"], "oficiales": [archivo]}
            n["inputs"][nombre] = f"${rol}"
    if sin_origen:
        raise NoSePuede("sin_origen", *sin_origen)
    return reglas


def _archivos_de_entrada(grafo: dict, nodos: dict, tipo: str) -> list[str]:
    """Las imágenes y audios que pone la persona, con su papel. Cualquier otro archivo del flujo no se puede dar."""
    roles, imagenes, audios = [], 0, 0
    for i in sorted(grafo, key=_orden):
        n = grafo[i]
        clase = n["class_type"]
        if clase in CARGAN and not es_cable(n["inputs"].get(CARGAN[clase])):
            if clase == "LoadAudio":
                audios += 1
                rol = "audio"
                if audios > 1:
                    raise NoSePuede("entradas", clase)
            else:
                if imagenes >= len(IMAGENES):
                    raise NoSePuede("entradas", clase)
                rol = IMAGENES[imagenes]
                imagenes += 1
            n["inputs"][CARGAN[clase]] = f"${rol}"
            roles.append(rol)
            continue
        for nombre in nodos[clase].get("input_order", {}).get("required") or []:
            t, conf = _entrada_de(nodos[clase], nombre)
            if any(conf.get(c) for c in ("image_upload", "audio_upload", "video_upload", "file_upload")) or t == "LOAD_3D" \
                    or clase.startswith(("LoadVideo", "Load3D", "LoadImageDataSet", "LoadImageSet", "RecordAudio", "LoadLatent")):
                raise NoSePuede("entrada_video" if "Video" in clase else "entradas", clase)
    if tipo == "audio" and imagenes:
        raise NoSePuede("entradas", "LoadImage")
    return roles


def _orden(ident: str) -> tuple:
    return tuple(int(p) if p.isdigit() else 0 for p in ident.split(":"))


def _ramas(grafo: dict, nodos: dict) -> dict[str, set[str]]:
    """Por qué lado de la guía llega cada nodo a un muestreador: {id: {"+", "-"}}. Un nodo que recibe las dos ramas las
    devuelve por separado: la primera salida es la positiva y la segunda, la negativa."""
    lados: dict[str, set[str]] = {}
    pendientes = []
    for i, n in grafo.items():
        if "CONDITIONING" not in (nodos[n["class_type"]].get("output") or []):
            pendientes += [(n["inputs"].get(e), lado) for e, lado in LADOS]
    vistos = set()
    while pendientes:
        cable, lado = pendientes.pop()
        if not es_cable(cable) or (*cable, lado) in vistos:
            continue
        vistos.add((*cable, lado))
        nodo, ranura = cable
        lados.setdefault(nodo, set()).add(lado)
        entradas = grafo[nodo]["inputs"]
        doble = "positive" in entradas and "negative" in entradas
        sigue = {0: "positive", 1: "negative"}.get(ranura)
        pendientes += [(v, lado) for e, v in entradas.items() if not doble or e not in ("positive", "negative") or e == sigue]
    return lados


def _consumidores(grafo: dict) -> dict[str, list[str]]:
    res: dict[str, list[str]] = {}
    for n in grafo.values():
        for e, v in n["inputs"].items():
            if es_cable(v):
                res.setdefault(v[0], []).append(f"{n['class_type']}.{e}")
    return res


def _textos(grafo: dict, nodos: dict, titulos: dict[str, str]) -> dict:
    """Decide qué textos del flujo escribe la persona: prompt, negativo y letra. Los demás (instrucciones para un modelo de
    lenguaje, expresiones) se quedan como los publica el flujo. Devuelve los del flujo, que sirven de ejemplo."""
    lados, destinos = _ramas(grafo, nodos), _consumidores(grafo)
    candidatos, ejemplos = [], {}
    for i in sorted(grafo, key=_orden):
        n = grafo[i]
        for nombre, v in n["inputs"].items():
            tipo, conf = _entrada_de(nodos[n["class_type"]], nombre)
            if tipo != "STRING" or not isinstance(v, str) or v.startswith("$"):
                continue
            van = destinos.get(i) or []
            if nombre == "lyrics" or (nombre == "value" and van and all(d.endswith(".lyrics") for d in van)):
                ejemplos.setdefault("letra", v)
                n["inputs"][nombre] = "$letra"
            elif nombre in NOMBRES_DE_TEXTO and (conf.get("multiline") or n["class_type"] == "PrimitiveString") \
                    and not (van and all(d.endswith(".system_prompt") or d.startswith("CreateList.") for d in van)):
                candidatos.append((i, nombre, v))

    def poner(hueco: str, elegido: tuple, entre: list) -> None:
        for i, nombre, v in entre:   # el mismo texto en dos codificadores, o los dos campos de uno, es un solo texto
            if (v == elegido[2] and v) or i == elegido[0]:
                grafo[i]["inputs"][nombre] = f"${hueco}"
        ejemplos[hueco] = elegido[2]

    negativos = [c for c in candidatos if lados.get(c[0]) == {"-"}]
    if negativos:
        poner("negativo", max(negativos, key=lambda c: len(c[2])), negativos)

    def puntos(c) -> tuple:
        titulo, van = titulos.get(c[0], "").lower(), destinos.get(c[0]) or []
        return (bool(c[2].strip()), not ("system" in titulo or "negativ" in titulo or "instruction" in titulo),
                sum(d in DE_LA_PERSONA for d in van) - sum(d in DEL_FLUJO for d in van),
                c[1] != "string_a", "prompt" in titulo or c[1] in ("prompt", "tags", "style"), len(c[2]))
    if libres := [c for c in candidatos if c not in negativos]:
        poner("prompt", max(libres, key=puntos), libres)
    return ejemplos


def _titulos(flujo: dict) -> dict[str, str]:
    """El título con que el flujo enseña cada nodo, por su id en el grafo ya desplegado."""
    subgrafos = {s["id"]: s for s in (flujo.get("definitions") or {}).get("subgraphs") or []}
    res: dict[str, str] = {}

    def recorrer(grafo: dict, prefijo: str, hondo: int) -> None:
        for n in grafo.get("nodes") or []:
            res[f"{prefijo}{n['id']}"] = str(n.get("title") or "")
            if n.get("type") in subgrafos and hondo < 8:
                recorrer(subgrafos[n["type"]], f"{prefijo}{n['id']}:", hondo + 1)
    recorrer(flujo, "", 0)
    return res


def _entero_en(grafo: dict, nodo: dict, nombre: str) -> tuple[dict, str, int] | None:
    """Dónde está escrito un entero: en el propio nodo o en el nodo de valor que lo alimenta."""
    v = nodo["inputs"].get(nombre)
    if es_cable(v) and grafo[v[0]]["class_type"] == "PrimitiveInt":
        nodo, nombre, v = grafo[v[0]], "value", grafo[v[0]]["inputs"].get("value")
    return (nodo, nombre, v) if isinstance(v, int) and not isinstance(v, bool) else None


def _parametros(grafo: dict, nodos: dict) -> dict:
    """La semilla y, si el flujo fija el tamaño en un solo sitio, el ancho, el alto y los fotogramas."""
    params: dict[str, dict] = {}
    for n in grafo.values():
        for nombre in SEMILLAS:
            if sitio := _entero_en(grafo, n, nombre):
                sitio[0]["inputs"][sitio[1]] = "$seed"
                params["seed"] = {"tipo": "semilla"}
    lienzos = [n for n in grafo.values() if "LATENT" in (nodos[n["class_type"]].get("output") or [])
               and all(_entero_en(grafo, n, k) for k in ("width", "height"))]
    if len(lienzos) != 1:
        return params
    ficha = nodos[lienzos[0]["class_type"]]
    for destino, nombre, tope in (("ancho", "width", 4096), ("alto", "height", 4096), ("fotogramas", "length", 1000)):
        sitio = _entero_en(grafo, lienzos[0], nombre)
        if sitio is None:
            continue
        conf, v = _entrada_de(ficha, nombre)[1], sitio[2]
        paso, minimo = int(conf.get("step") or 1), int(conf.get("min") or 1)
        if (v - minimo) % paso:
            paso = 1
        regla = {"tipo": "entero", "min": minimo if destino == "fotogramas" else max(minimo, 64),
                 "max": max(v, min(int(conf.get("max") or tope), tope)), "defecto": v}
        if paso > 1:
            regla.update({"multiplo": paso} if minimo % paso == 0 else {"rejilla": [minimo % paso, paso]})
        params[destino] = regla
        sitio[0]["inputs"][sitio[1]] = f"${destino}"
    return params


def _comprobar_valores(grafo: dict, nodos: dict) -> None:
    """Que cada opción fija exista en este ComfyUI: una lista cambia de una versión a otra."""
    from .generar import _opciones
    for n in grafo.values():
        entradas = nodos[n["class_type"]].get("input") or {}
        for nombre, v in n["inputs"].items():
            spec = (entradas.get("required") or {}).get(nombre) or (entradas.get("optional") or {}).get(nombre)
            opciones = _opciones(spec) if isinstance(v, (str, int, float)) and not isinstance(v, bool) else None
            if not opciones or (isinstance(v, str) and v.startswith("$")) or str(v) in opciones:
                continue
            if n["class_type"] == "ModelAttentionBackend":   # elige el núcleo de atención, no el resultado: el que haya aquí
                n["inputs"][nombre] = opciones[0]
                continue
            raise NoSePuede("opcion", n["class_type"])


def identificador(nombre: str) -> str:
    corto = re.sub(r"[^a-z0-9]+", "-", nombre.lower()).strip("-")[:26].strip("-")
    return f"{PREFIJO}{corto or 'oficial'}-{hashlib.sha256(nombre.encode()).hexdigest()[:6]}"


def plantilla_de(nombre: str, *, nodos: dict | None = None, flujo: dict | None = None, titulo: str | None = None) -> dict:
    """La plantilla de `generar` que hace lo mismo que el flujo. `NoSePuede` con el motivo si no la hay."""
    nodos, flujo = nodos or fichas(), flujo or _leer_flujo(nombre)
    try:
        grafo = convertir(flujo, nodos)
    except NoConvertible:
        raise NoSePuede("no_convertible") from None
    if any(isinstance(v, str) and v.startswith("$") for n in grafo.values() for v in n["inputs"].values()):
        raise NoSePuede("no_convertible")   # «$» marca los huecos de una plantilla
    salidas, tipo = _salidas(grafo)
    grafo = necesarios(grafo, salidas)
    _comprobar_nodos(grafo, nodos)
    reglas = _pesos(grafo, flujo)
    entradas = _archivos_de_entrada(grafo, nodos, tipo)
    _comprobar_valores(grafo, nodos)
    ejemplos = _textos(grafo, nodos, _titulos(flujo))
    params = _parametros(grafo, nodos)
    for i in salidas:
        grafo[i]["inputs"]["filename_prefix"] = "$prefijo"
    return {"id": identificador(nombre), "version": 1, "motor": "comfyui", "tipo": tipo,
            "modo": MODOS[tipo][1 if entradas else 0], "familias": [], "descripcion": titulo or nombre,
            "requiere_modelo": False, "requiere_prompt": "prompt" in ejemplos, "admite_negativo": "negativo" in ejemplos,
            "admite_letra": "letra" in ejemplos, "admite_loras": False, "entradas_requeridas": entradas,
            "componentes": reglas, "parametros": params, "flujo_oficial": nombre, "ejemplos": ejemplos, "grafo": grafo}


# ── Lo que la persona ha importado ──────────────────────────────────────────────────────────────────────────────
def _importados() -> dict[str, list[int]]:
    """Identificador → versiones guardadas, de la más antigua a la última."""
    carpeta, res = rutas.estado(IMPORTADOS), {}
    for nombre in os.listdir(carpeta) if os.path.isdir(carpeta) else []:
        if g := RE_IMPORTADO.match(nombre):
            res.setdefault(g.group(1), []).append(int(g.group(2)))
    return {k: sorted(v) for k, v in res.items()}


def _archivo(ident: str, version: int) -> str:
    return os.path.join(rutas.estado(IMPORTADOS), f"{ident}@v{version}.json")


def importada(ident: str, version: int) -> dict | None:
    """La plantilla de un flujo importado, con el sha256 de su archivo como las de Brida; `None` si no está."""
    if not RE_ID.match(ident) or version not in _importados().get(ident, []):
        return None
    try:
        with open(_archivo(ident, version), "rb") as f:
            crudo = f.read()
        p = json.loads(crudo)
    except (OSError, ValueError):
        return None
    if not isinstance(p, dict) or (p.get("id"), p.get("version"), p.get("motor")) != (ident, version, "comfyui"):
        return None
    return {**p, "sha256": hashlib.sha256(crudo).hexdigest()}


def _estado_importado(ident: str, plantilla: dict | None, guardadas: dict[str, list[int]]) -> dict | None:
    """La última versión importada y si hace lo mismo que el flujo que trae hoy ComfyUI."""
    if not (versiones := guardadas.get(ident)):
        return None
    guardada = importada(ident, versiones[-1]) or {}
    return {"id": ident, "version": versiones[-1], "lote": f"flujo:{ident}",
            "al_dia": plantilla is None or _sin_version(guardada) == _sin_version(plantilla)}


def ultima(ident: str) -> dict | None:
    """La última versión importada de un flujo."""
    versiones = _importados().get(ident)
    return importada(ident, versiones[-1]) if versiones else None


def importadas() -> list[dict]:
    """La última versión de cada flujo importado."""
    return [p for ident in sorted(_importados()) if (p := ultima(ident))]


def _sin_version(p: dict) -> dict:
    return {k: v for k, v in p.items() if k not in ("version", "sha256", "descripcion")}


# ── Órdenes ─────────────────────────────────────────────────────────────────────────────────────────────────────
MOTIVOS = {"sin_motor": "flujo_sin_motor", "sin_nodos": "flujo_sin_nodos", "no_existe": "flujo_no_existe",
           "no_convertible": "flujo_no_convertible", "nodo_ajeno": "flujo_nodo_ajeno", "nube": "flujo_nube",
           "sin_origen": "flujo_sin_origen", "entrada_video": "flujo_entrada_video", "entradas": "flujo_entradas",
           "salida_3d": "flujo_salida_3d", "sin_salida": "flujo_sin_salida", "opcion": "flujo_opcion",
           "incompleto": "flujo_incompleto"}


def _motivo(codigo: str, detalle: list[str]) -> dict:
    return {"codigo": codigo, "detalle": detalle, "texto": idioma.texto(MOTIVOS[codigo], detalle=", ".join(detalle))}


def _error(codigo: str, mensaje: str) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "error": {"codigo": codigo, "mensaje": mensaje}}


def _huella_del_codigo() -> str:
    aqui, h = os.path.dirname(os.path.abspath(__file__)), hashlib.sha256()
    for nombre in ("flujos_comfyui.py", "conversor_flujos.py", "componentes.py"):
        with open(os.path.join(aqui, nombre), "rb") as f:
            h.update(f.read())
    return h.hexdigest()[:16]


def _veredictos(nombres: list[str]) -> dict[str, dict]:
    """Qué se puede hacer con cada flujo oficial: {tipo, modo} o {codigo, detalle}. En caché hasta que cambie el motor, el
    paquete de flujos o esta forma de leerlos."""
    clave = [motores.version_instalada("comfyui"), componentes.plantillas_oficiales()[1], _huella_del_codigo()]
    ruta = rutas.estado(VEREDICTOS)
    guardado = util.leer_json(ruta, None)
    if isinstance(guardado, dict) and guardado.get("clave") == clave:
        return guardado["flujos"]
    nodos, flujos = fichas(), {}
    for nombre in nombres:
        try:
            p = plantilla_de(nombre, nodos=nodos)
            flujos[nombre] = {"tipo": p["tipo"], "modo": p["modo"]}
        except NoSePuede as e:
            flujos[nombre] = {"codigo": e.codigo, "detalle": e.detalle}
    util.guardar_json(ruta, {"clave": clave, "flujos": flujos}, 0o600)
    return flujos


def catalogo() -> dict:
    """`comfyui-flujos --json`: los flujos oficiales del ComfyUI instalado, con lo que se puede hacer con cada uno."""
    indice = _indice()
    try:
        veredictos = _veredictos(list(indice))
    except NoSePuede as e:
        return _error(e.codigo, idioma.texto(MOTIVOS[e.codigo], detalle=""))
    guardadas, res = _importados(), []
    for nombre, ficha in indice.items():
        v = veredictos.get(nombre) or {"codigo": "no_existe", "detalle": []}
        version = (guardadas.get(identificador(nombre)) or [None])[-1]
        res.append({**ficha, "plantilla": identificador(nombre), "tipo": v.get("tipo"), "modo": v.get("modo"),
                    "importado": version is not None,
                    "motivo": _motivo(v["codigo"], v["detalle"]) if "codigo" in v else None})
    return {"version_contrato": VERSION_CONTRATO, "comfyui": motores.version_instalada("comfyui"),
            "paquete": componentes.plantillas_oficiales()[1], "flujos": res, "error": None}


def _flujo_pedido(datos) -> str:
    if not isinstance(datos, dict) or set(datos) != {"version_contrato", "flujo"} \
            or datos["version_contrato"] != VERSION_CONTRATO or not isinstance(datos["flujo"], str):
        raise ValueError(idioma.texto("flujo_peticion"))
    return datos["flujo"]


def analizar(datos) -> dict:
    """`comfyui-flujos analizar --json-stdin` `{version_contrato, flujo}`: qué pide, qué falta por descargar y cómo se usa.
    No escribe ni descarga nada."""
    try:
        nombre = _flujo_pedido(datos)
    except ValueError as e:
        return _error("entrada", str(e))
    ficha = _indice().get(nombre) or {"flujo": nombre, "titulo": nombre, "descripcion": "", "seccion": "", "medio": None,
                                      "usos": 0}
    ident, guardadas = identificador(nombre), _importados()
    try:
        p = plantilla_de(nombre, titulo=ficha["titulo"])
    except NoSePuede as e:
        return {"version_contrato": VERSION_CONTRATO, **ficha, "tipo": None, "modo": None, "motivo": _motivo(e.codigo, e.detalle),
                "importado": _estado_importado(ident, None, guardadas), "uso": None, "piezas": [], "error": None}
    return {"version_contrato": VERSION_CONTRATO, **ficha, "tipo": p["tipo"], "modo": p["modo"], "motivo": None,
            "importado": _estado_importado(ident, p, guardadas), "uso": _uso(p), "piezas": piezas(p), "error": None}


def _uso(p: dict) -> dict:
    """Lo que hace falta para pintar su formulario: textos con el ejemplo del flujo, entradas y parámetros."""
    return {"prompt": p["ejemplos"].get("prompt"), "negativo": p["ejemplos"].get("negativo"),
            "letra": p["ejemplos"].get("letra"), "entradas": p["entradas_requeridas"], "parametros": p["parametros"]}


def piezas(p: dict) -> list[dict]:
    """Los pesos del flujo para enseñarlos: de dónde salen y cuáles están ya en el disco, los trajera quien los trajera."""
    return [{"nombre": n.get("nombre"), "carpeta": n["carpeta"], "repo": n.get("repo"), "instalada": bool(n.get("instalado"))}
            for n in necesita(p)]


def necesita(p: dict) -> list[dict]:
    from . import generar
    return componentes._por_plantillas({}, [p], generar.recursos(), None, None)["necesarios"]


def importar(datos) -> dict:
    """`comfyui-flujos importar --json-stdin`: guarda el flujo como plantilla de Brida. Si ya estaba y hace lo mismo, no
    cambia nada; si ComfyUI lo ha actualizado, guarda una versión nueva y las recetas hechas con la anterior siguen valiendo."""
    try:
        nombre = _flujo_pedido(datos)
    except ValueError as e:
        return _error("entrada", str(e))
    try:
        p = plantilla_de(nombre, titulo=(_indice().get(nombre) or {}).get("titulo"))
    except NoSePuede as e:
        return _error(e.codigo, _motivo(e.codigo, e.detalle)["texto"])
    guardadas = _importados()
    actual = _estado_importado(p["id"], p, guardadas)
    if actual is None or not actual["al_dia"]:
        p["version"] = (actual or {"version": 0})["version"] + 1
        os.makedirs(rutas.estado(IMPORTADOS), mode=0o700, exist_ok=True)
        util.guardar_json(_archivo(p["id"], p["version"]), p, 0o600)
        actual = _estado_importado(p["id"], p, _importados())
    return {"version_contrato": VERSION_CONTRATO, "flujo": nombre, "importado": actual, "error": None}


def quitar(datos) -> dict:
    """`comfyui-flujos quitar --json-stdin`: olvida un flujo importado. Los modelos y lo generado se quedan."""
    try:
        nombre = _flujo_pedido(datos)
    except ValueError as e:
        return _error("entrada", str(e))
    ident = identificador(nombre)
    for version in _importados().get(ident, []):
        os.unlink(_archivo(ident, version))
    return {"version_contrato": VERSION_CONTRATO, "flujo": nombre, "importado": None, "error": None}
