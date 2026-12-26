"""Componentes de generación detectados y descargados solos.

Pieza 1, el mapa oficial: de los `blueprints/*.json` del ComfyUI instalado (versionados con él), qué archivos pide cada
flujo, en qué carpeta y de qué repo de Hugging Face. No se escribe a mano: se regenera con cada versión de ComfyUI. De
los blueprints solo se leen `name`, `url` y `directory` de sus `models[]`; nada de su grafo ni de su código. Solo valen
URL `https://huggingface.co/<org>/<repo>/resolve/<rev>/<ruta>`: la revisión se fija (commit y sha256 de cada archivo)
al planificar la descarga, con la API de HF, como cualquier plan de `plan ejecutar`.
"""
from __future__ import annotations

import glob
import json
import os
import re
import urllib.parse

from . import bibliotecas, cantidades, idioma, rutas, util
from .almacenamiento_config import nombre_visible

VERSION_CONTRATO = 1
ARCHIVO = "componentes-comfyui.json"
RE_URL = re.compile(r"https://huggingface\.co/([A-Za-z0-9][\w.-]{0,95})/([\w.-]{1,95})/resolve/([\w.-]{1,64})/"
                    r"([\w./+-]{1,300})\Z")
CARPETAS = ("checkpoints", "diffusion_models", "text_encoders", "vae", "clip_vision", "loras", "embeddings",
            "controlnet", "model_patches", "upscale_models", "latent_upscale_models", "audio_encoders",
            "frame_interpolation", "background_removal", "geometry_estimation", "optical_flow", "detection", "style_models")
PRINCIPALES = ("diffusion_models", "checkpoints")
MAX_BLUEPRINT_BYTES = 8 * 1024 * 1024


def _modelos(o, out: list) -> None:
    if isinstance(o, dict):
        if isinstance(o.get("models"), list):
            out.extend(m for m in o["models"] if isinstance(m, dict))
        for v in o.values():
            _modelos(v, out)
    elif isinstance(o, list):
        for v in o:
            _modelos(v, out)


def archivo_de(m: dict) -> dict | None:
    """Un `models[]` de blueprint como archivo con origen HF, o None si no es de fiar."""
    nombre, url, carpeta = m.get("name"), m.get("url"), m.get("directory")
    if not (isinstance(nombre, str) and isinstance(url, str) and carpeta in CARPETAS):
        return None
    url = url.split("?", 1)[0]
    g = RE_URL.fullmatch(url)
    if not g or ".." in g.group(4).split("/") or os.path.basename(g.group(4)) != nombre \
            or not nombre.lower().endswith((".safetensors", ".gguf", ".sft")):
        return None
    return {"nombre": nombre, "carpeta": carpeta, "repo": f"{g.group(1)}/{g.group(2)}",
            "ruta": urllib.parse.unquote(g.group(4)), "rama": g.group(3)}


def plantillas_oficiales(raiz_comfyui: str | None = None) -> tuple[str | None, str | None]:
    """(carpeta, versión) del paquete `comfyui-workflow-templates-json` del venv de ComfyUI: las plantillas oficiales
    de la interfaz (Qwen-Image 2.1, Krea, Flux 3, MiniMax H3 imagen…), fijadas por el requisitos.lock de esa
    versión."""
    from . import motores
    base = os.path.dirname(raiz_comfyui) if raiz_comfyui else os.path.join(motores.carpeta("comfyui"), "actual")
    for sp in sorted(glob.glob(os.path.join(base, ".venv", "lib", "python3*", "site-packages"))):
        carpeta = os.path.join(sp, "comfyui_workflow_templates_json", "templates")
        info = sorted(glob.glob(os.path.join(sp, "comfyui_workflow_templates_json-*.dist-info")))
        if os.path.isdir(carpeta) and not os.path.islink(carpeta) and info:
            version = os.path.basename(info[-1])[len("comfyui_workflow_templates_json-"):-len(".dist-info")]
            return carpeta, version
    return None, None


def mapa(raiz_comfyui: str | None = None) -> dict:
    """{version, flujos: [{flujo, fuente, principales: [archivo], componentes: [archivo]}], descartadas: n}. Fuentes:
    los blueprints de ComfyUI y las plantillas oficiales de su venv (sin las `api_*`, que son de pago en la nube)."""
    from . import motores
    raiz = raiz_comfyui or os.path.join(motores.carpeta("comfyui"), "actual", "ComfyUI")
    dir_plantillas, version_plantillas = plantillas_oficiales(raiz_comfyui)
    fuentes = [("blueprint", r) for r in sorted(glob.glob(os.path.join(raiz, "blueprints", "*.json")))]
    if dir_plantillas:
        fuentes += [("plantilla", r) for r in sorted(glob.glob(os.path.join(dir_plantillas, "*.json")))
                    if not os.path.basename(r).startswith(("api_", "index"))]
    flujos, descartadas = [], 0
    for fuente, ruta in fuentes:
        if os.path.islink(ruta) or os.path.getsize(ruta) > MAX_BLUEPRINT_BYTES:
            continue
        datos = util.leer_json(ruta, None)
        out: list = []
        _modelos(datos, out)
        archivos, vistos = [], set()
        for m in out:
            a = archivo_de(m)
            if a is None:
                descartadas += 1
                continue
            if (a["carpeta"], a["nombre"]) in vistos:
                continue
            vistos.add((a["carpeta"], a["nombre"]))
            archivos.append(a)
        if archivos:
            flujos.append({"flujo": os.path.basename(ruta)[:-5], "fuente": fuente,
                           "principales": [a for a in archivos if a["carpeta"] in PRINCIPALES],
                           "componentes": [a for a in archivos if a["carpeta"] not in PRINCIPALES]})
    version = motores.version_instalada("comfyui")
    return {"version_contrato": VERSION_CONTRATO, "comfyui": version, "plantillas_oficiales": version_plantillas,
            "carpetas": list(CARPETAS), "flujos": flujos, "descartadas": descartadas}


def mapa_en_cache() -> dict:
    """El mapa de la versión de ComfyUI instalada (se regenera si cambió)."""
    from . import motores
    ruta = rutas.estado(ARCHIVO)
    d = util.leer_json(ruta, None)
    if isinstance(d, dict) and d.get("comfyui") == motores.version_instalada("comfyui") and d.get("flujos") \
            and d.get("plantillas_oficiales") == plantillas_oficiales()[1] and d.get("carpetas") == list(CARPETAS):
        return d
    d = mapa()
    util.guardar_json(ruta, d, 0o600)
    return d


def origenes_de(nombre: str, carpeta: str, m: dict | None = None) -> list[dict]:
    """Todos los orígenes distintos (repo y ruta) con que los flujos oficiales publican ese archivo."""
    m = m or mapa_en_cache()
    vistos = {}
    for f in m["flujos"]:
        for a in f["principales"] + f["componentes"]:
            if a["nombre"] == nombre and a["carpeta"] == carpeta:
                vistos.setdefault((a["repo"], a["ruta"], a.get("rama")), {**a, "flujo": f["flujo"]})
    return list(vistos.values())


def _origen_verificado(nombre: str, regla: dict, m: dict, detectar_fn=None, flujo: str | None = None) -> dict | None:
    """El origen de un archivo oficial. Primero el del flujo oficial del que salió la plantilla y los repos de Comfy-Org
    (otros repos publican archivos con el mismo nombre). Si la regla trae firma (`te_modelo` o `firma_forma`) y hay
    varios orígenes, el primero cuya cabecera remota coincide."""
    origenes = sorted(origenes_de(nombre, regla["carpeta"], m),
                      key=lambda o: (o.get("flujo") != flujo, not str(o.get("repo")).startswith("Comfy-Org/")))
    if len(origenes) <= 1 or not (regla.get("te_modelo") or regla.get("firma_forma")):
        return origenes[0] if origenes else None
    for o in origenes:
        try:
            cab = cabecera_remota(o["repo"], o["ruta"], o.get("rama") or "main")
            d = next(iter((detectar_fn or detectar)([cab]).values()), {}) or {}
        except Exception:   # noqa: BLE001 — sin red o repo privado: se prueba el siguiente
            continue
        if (regla.get("te_modelo") and d.get("te_modelo") == regla["te_modelo"]) or \
                (regla.get("firma_forma") and d.get("firma_forma") == regla["firma_forma"]):
            return {**o, "origen_verificado": True}
    return {**origenes[0], "origen_verificado": False}


def origen_de(nombre: str, carpeta: str, m: dict | None = None) -> dict | None:
    """De dónde se descarga un archivo oficial (repo, ruta y rama de HF), por su nombre y carpeta en el mapa."""
    m = m or mapa_en_cache()
    for f in m["flujos"]:
        for a in f["principales"] + f["componentes"]:
            if a["nombre"] == nombre and a["carpeta"] == carpeta:
                return {**a, "flujo": f["flujo"]}
    return None


def flujos_de(nombre_principal: str, m: dict | None = None) -> list[dict]:
    """Los flujos oficiales cuyo modelo principal es este archivo (por nombre exacto)."""
    m = m or mapa_en_cache()
    return [f for f in m["flujos"] if any(a["nombre"] == nombre_principal for a in f["principales"])]


DETECTOR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "detector_comfyui.py")
DETECCIONES = "detecciones-comfyui.json"


def detectar(rutas_archivos: list[str], *, ejecutar=None) -> dict[str, dict]:
    """ruta → {clase, modo (checkpoint|diffusion_model), trae_vae, trae_codificador, error}, con la detección de
    ComfyUI sobre la cabecera. En caché por (realpath, tamaño, fecha): solo se pregunta a ComfyUI lo nuevo."""
    import subprocess
    from . import motores
    cache = util.leer_json(rutas.estado(DETECCIONES), {}) or {}
    sal, pendientes = {}, []
    for r in rutas_archivos:
        real = os.path.realpath(r)
        try:
            st = os.stat(real)
        except OSError:
            sal[r] = {"clase": None, "error": "no existe"}
            continue
        clave = f"{real}|{st.st_size}|{int(st.st_mtime)}"
        if clave in cache:
            sal[r] = cache[clave]
        elif r.lower().endswith((".safetensors", ".sft")):
            pendientes.append((r, real, clave))
        else:
            sal[r] = {"clase": None, "error": "solo safetensors"}
    if pendientes:
        base = os.path.join(motores.carpeta("comfyui"), "actual")
        python = os.path.join(base, ".venv", "bin", "python")
        orden = [python, "-I", "-E", "-s", DETECTOR, os.path.join(base, "ComfyUI"), *[p[1] for p in pendientes]]
        env = {"PATH": "/usr/bin:/bin", "HOME": rutas.estado("detector-home"), "TMPDIR": "/private/tmp",
               "HF_HUB_OFFLINE": "1", "PYTORCH_ENABLE_MPS_FALLBACK": "1", "CUDA_VISIBLE_DEVICES": ""}
        os.makedirs(env["HOME"], mode=0o700, exist_ok=True)
        salida = (ejecutar or (lambda o, e: subprocess.run(o, capture_output=True, text=True, timeout=300, env=e,
                                                           cwd=rutas.cwd_seguro()).stdout))(orden, env)
        por_ruta = {}
        for linea in (salida or "").splitlines():
            try:
                d = json.loads(linea)
            except ValueError:
                continue
            if isinstance(d, dict) and d.get("ruta"):
                por_ruta[d.pop("ruta")] = d
        for r, real, clave in pendientes:
            d = por_ruta.get(real) or {"clase": None, "error": "el detector no respondió"}
            sal[r] = d
            if not d.get("error") or d.get("clase"):
                cache[clave] = d
        util.guardar_json(rutas.estado(DETECCIONES), cache, 0o600)
    return sal


def deteccion_en_cache(ruta: str) -> dict | None:
    """La detección ya hecha de un archivo (sin arrancar ComfyUI), o None."""
    try:
        real = os.path.realpath(ruta)
        st = os.stat(real)
    except OSError:
        return None
    return (util.leer_json(rutas.estado(DETECCIONES), {}) or {}).get(f"{real}|{st.st_size}|{int(st.st_mtime)}")


MAX_CABECERA_REMOTA = 32 * 1024 * 1024


def cabecera_remota(repo: str, ruta: str, rama: str = "main", *, abrir=None) -> str:
    """Descarga SOLO la cabecera del safetensors (8 bytes de longitud + JSON) con peticiones Range a HF y la guarda
    como un archivo de cabecera sin datos, que el detector lee igual que uno completo. Repos públicos, sin llavero."""
    import hashlib
    import urllib.request
    if not RE_URL.fullmatch(f"https://huggingface.co/{repo}/resolve/{rama}/{ruta}"):
        raise ValueError("origen no permitido")
    carpeta = rutas.estado("cabeceras-comfyui")
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    destino = os.path.join(carpeta, hashlib.sha256(f"{repo}|{rama}|{ruta}".encode()).hexdigest()[:32] + ".safetensors")
    if os.path.isfile(destino):
        return destino
    url = f"https://huggingface.co/{repo}/resolve/{urllib.parse.quote(rama)}/{urllib.parse.quote(ruta)}"

    def trozo(desde: int, hasta: int) -> bytes:
        req = urllib.request.Request(url, headers={"Range": f"bytes={desde}-{hasta}",
                                                   "User-Agent": "gestor-modelos-local"})
        with (abrir or urllib.request.urlopen)(req, timeout=60) as r:
            return r.read(hasta - desde + 1)
    cab = trozo(0, 7)
    n = int.from_bytes(cab[:8], "little") if len(cab) == 8 else 0
    if not 0 < n <= MAX_CABECERA_REMOTA:
        raise ValueError("cabecera de tamaño imposible")
    json_cab = trozo(8, 8 + n - 1)
    if len(json_cab) != n:
        raise ValueError("cabecera incompleta")
    json.loads(json_cab)   # que sea JSON de verdad antes de guardarla
    fd = os.open(destino + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as f:
        f.write(cab[:8] + json_cab)
    os.replace(destino + ".tmp", destino)
    return destino


def clasificar_flujos(m: dict | None = None, *, cabecera=None, detectar_fn=None) -> dict:
    """nombre del modelo principal → {clase, modo, config} de cada flujo oficial, por su cabecera remota (en caché)."""
    m = m or mapa_en_cache()
    principales = {}
    for f in m["flujos"]:
        for a in f["principales"]:
            principales.setdefault(a["nombre"], a)
    rutas_cab, por_nombre = [], {}
    for nombre, a in principales.items():
        try:
            r = (cabecera or cabecera_remota)(a["repo"], a["ruta"], a.get("rama") or "main")
        except Exception:   # noqa: BLE001 — sin red o repo privado: ese flujo queda sin clase
            continue
        rutas_cab.append(r)
        por_nombre[nombre] = r
    det = (detectar_fn or detectar)(rutas_cab) if rutas_cab else {}
    return {nombre: det.get(r) or {"clase": None} for nombre, r in por_nombre.items()}


_RE_CUANT_NOMBRE = re.compile(r"[_-](?:int8|int4|fp8|fp16|bf16|fp32|nvfp4|mxfp8|w4a8|w6a8|e4m3fn|e5m2|scaled|awq|gptq|"
                              r"convrot|mixed|q[2-8](?:_[a-z0-9]+)?)(?=[_.-]|$)")


def raiz_nombre(nombre: str) -> str:
    """El nombre de un componente sin su cuantización ni extensión: `qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors` →
    `qwen3vl_32b_minimax_h3`. Distingue un ajuste (el codificador de MiniMax H3) del modelo base del mismo tipo."""
    base = os.path.basename(nombre).lower()
    base = re.sub(r"\.(safetensors|sft|gguf)$", "", base)
    return _RE_CUANT_NOMBRE.split(base, 1)[0]


def _cumple(regla: dict, r: dict, det: dict | None) -> int | None:
    """Rango de preferencia (menor = mejor) con que el recurso `r` cumple la regla de una plantilla del gestor, o None.
    Dos formas de regla:
    - antigua: `familia` (+ `contiene`), por la familia del nombre;
    - `componentes`: `oficiales` (nombres del flujo oficial, por orden de preferencia en MPS) y una equivalencia
      medida por ComfyUI: `te_modelo` (tipo de codificador de texto) o `firma_forma` (claves y formas de la red, sin
      el tipo numérico: el VAE en fp16 o en fp32). Vale cualquier cuantización del mismo componente."""
    if r.get("carpeta") != regla.get("carpeta"):
        return None
    oficiales = regla.get("oficiales")
    if not oficiales:
        if r.get("familia") == regla.get("familia") and (not regla.get("contiene")
                                                          or regla["contiene"] in (r.get("archivo") or "").lower()):
            return 0
        return None
    if r.get("archivo") in oficiales:
        return oficiales.index(r["archivo"])
    # Un codificador equivalente: el mismo tipo según ComfyUI Y la misma raíz de nombre que un oficial (el tipo solo
    # no distingue el Qwen3-VL-32B ajustado para MiniMax H3 de uno estándar). Un VAE: las mismas claves y formas.
    if det and regla.get("te_modelo") and det.get("te_modelo") == regla["te_modelo"] \
            and raiz_nombre(r.get("archivo") or "") in {raiz_nombre(o) for o in oficiales}:
        return len(oficiales)
    # Un VAE: las mismas claves y formas Y la misma raíz (el VAE de Qwen-Image y el de Wan 2.1 tienen la misma forma y
    # otros pesos).
    if det and regla.get("firma_forma") and det.get("firma_forma") == regla["firma_forma"] \
            and raiz_nombre(r.get("archivo") or "") in {raiz_nombre(o) for o in oficiales}:
        return len(oficiales)
    # Una pieza con familia propia (el modelo de ruido bajo de Wan 2.2 A14B, también uno de Civitai): por su familia.
    if regla.get("familia") and r.get("familia") == regla["familia"]:
        return len(oficiales) + 1
    return None


def ruta_real_de(recurso: dict) -> str:
    """Archivo que se lee de un recurso: el blob de la caché de HF si aún no está enlazado, o su enlace en AI/imagen. Es
    el único sitio que sabe la ruta; no volver a unir `IMAGEN` con el id por separado."""
    return recurso.get("ruta_real") or bibliotecas.imagen(recurso["id"])


def candidatos(regla: dict, inventario: list[dict], *, detectar_fn=None) -> list[tuple[int, dict]]:
    """[(rango, recurso)] de lo instalado que cumple la regla, el mejor primero. Solo se pregunta a ComfyUI (con
    caché) por los archivos de esa carpeta que no se llaman como los oficiales."""
    de_carpeta = [r for r in inventario if r.get("carpeta") == regla.get("carpeta")]
    det = {}
    if regla.get("oficiales") and (regla.get("te_modelo") or regla.get("firma_forma")):
        otros = {ruta_real_de(r): r["id"] for r in de_carpeta
                 if r.get("archivo") not in regla["oficiales"]}
        if otros:
            try:
                det = {otros[k]: v for k, v in (detectar_fn or detectar)(list(otros)).items()}
            except Exception as e:   # noqa: BLE001 — sin detección no hay equivalencias, pero nunca tumba generar
                import sys
                print(f"componentes: no pude detectar equivalencias ({type(e).__name__})", file=sys.stderr)
                det = {}
    pares = [(rg, r) for r in de_carpeta if (rg := _cumple(regla, r, det.get(r["id"]))) is not None]
    return sorted(pares, key=lambda x: (x[0], x[1]["id"]))


CARPETAS_REQUERIDAS = ("text_encoders", "vae", "clip_vision", "audio_encoders", "background_removal")
GRUPOS = "componentes-grupos"
VIDA_GRUPO_S = 15 * 60


def _instalados() -> set:
    """(carpeta, nombre) de lo que hay en las carpetas de ComfyUI (cualquier subcarpeta)."""
    sal = set()
    for carpeta in CARPETAS_REQUERIDAS + PRINCIPALES:
        for _, _, nombres in (paso for b in bibliotecas.todas() for paso in os.walk(os.path.join(b.imagen, carpeta))):
            for n in nombres:
                if n.lower().endswith((".safetensors", ".gguf", ".sft")):
                    sal.add((carpeta, n))
    return sal


def plantillas_para(recurso: dict | None) -> list[dict]:
    """Las plantillas de ComfyUI del gestor que pueden generar con este modelo (su familia y su carpeta)."""
    from . import generar
    if not recurso:
        return []
    # Misma regla que el contrato: en ComfyUI, la carpeta de la plantilla o un peso de difusión.
    return [p for _, p in sorted(generar.plantillas().items()) if generar._modelo_sirve_para(recurso, p)]


def _por_plantillas(base: dict, pls: list[dict], inventario: list[dict], m: dict | None, detectar_fn) -> dict:
    """Lo que piden las plantillas del gestor (la unión de sus reglas), con el comparador de `generar`. Del flujo oficial
    solo sale la procedencia (repo, ruta y rama de HF) de lo que falta: nunca piezas opcionales que la plantilla no usa
    (el mejorador de prompts de Qwen-Image 2.1, 8,8 GiB)."""
    reglas = {}
    for p in pls:
        for rol, regla in (p.get("componentes") or {}).items():
            reglas.setdefault(json.dumps(regla, sort_keys=True), (rol, regla, p.get("flujo_oficial")))
    necesarios, faltan = [], []
    for rol, regla, flujo in reglas.values():
        pares = candidatos(regla, inventario, detectar_fn=detectar_fn)
        if pares:
            rango, r = pares[0]
            if not any(n.get("rol") == rol and n.get("instalado") == r["id"] for n in necesarios):   # misma pieza, otra regla
                necesarios.append({"rol": rol, "carpeta": regla["carpeta"], "nombre": r.get("archivo"),
                                   "instalado": r["id"],
                                   "equivalente": bool(regla.get("oficiales")) and rango >= len(regla["oficiales"])})
            continue
        m = m or mapa_en_cache()
        origen = next((o for n in regla.get("oficiales") or []
                       if (o := _origen_verificado(n, regla, m, detectar_fn, flujo))), None)
        if origen is None and not regla.get("oficiales") and regla.get("familia"):
            origen = _origen_por_familia(regla, m)
        if origen:
            falta = {"rol": rol, **origen}
            if regla.get("revision"):   # La plantilla fija la revisión de HF; el plan la usa en vez de main
                falta["revision"] = regla["revision"]
        else:
            falta = {"rol": rol, "carpeta": regla["carpeta"], "nombre": None, "repo": None, "ruta": None,
                     "motivo": "sin origen oficial en el mapa de ComfyUI"}
        necesarios.append(falta)
        faltan.append(falta)
    # Una regla antigua (por familia) sin origen la cubre la descarga de una regla de `componentes` de su
    # misma carpeta.
    con_origen = [f for f in faltan if f.get("repo")]
    faltan = [f for f in faltan if f.get("repo") or not any(
        o["carpeta"] == f["carpeta"] for o in con_origen)]
    flujos = sorted({f["flujo"] for f in faltan if f.get("flujo")})
    return {**base, "estado": "faltan" if faltan else "completo", "plantillas": [p["id"] for p in pls],
            "flujo": flujos[0] if flujos else None, "exacto": None, "necesarios": necesarios, "faltan": faltan,
            "motivo": None}


def _origen_por_familia(regla: dict, m: dict) -> dict | None:
    """Regla antigua (por familia): el archivo oficial de su carpeta y familia (y `contiene`), int8 primero (probado en
    MPS)."""
    from . import generar
    vistos = {}
    for f in m["flujos"]:
        for a in f["componentes"]:
            if a["carpeta"] == regla["carpeta"] and generar._familia(None, a["nombre"]) == regla["familia"] \
                    and (not regla.get("contiene") or regla["contiene"] in a["nombre"].lower()):
                vistos.setdefault(a["nombre"], {**a, "flujo": f["flujo"]})
    return min(vistos.values(), key=lambda a: ("int8" not in a["nombre"], a["nombre"])) if vistos else None


def resolver(ruta: str, *, m: dict | None = None, clasif: dict | None = None, instalados: set | None = None,
             detectar_fn=None, inventario: list[dict] | None = None, plantilla: dict | None = None) -> dict:
    """Qué componentes le faltan a un modelo instalado. Si alguna plantilla del gestor puede usarlo, lo que piden sus
    reglas; si no, lo que pide el flujo oficial de su misma clase (y configuración), solo informativo."""
    det = (detectar_fn or detectar)([ruta]).get(ruta) or {}
    base = {"clase": det.get("clase"), "modo": det.get("modo"), "trae_vae": det.get("trae_vae"),
            "trae_codificador": det.get("trae_codificador"), "flujo": None, "exacto": None, "necesarios": [],
            "faltan": [], "plantillas": []}
    if not det.get("clase"):
        return {**base, "estado": "desconocido", "motivo": det.get("error") or "ComfyUI no reconoce el modelo"}
    if inventario is None and instalados is None:
        from . import generar
        inventario = generar.recursos()
    if inventario is not None:
        real = os.path.realpath(ruta)
        rec = next((r for r in inventario if r.get("motor") == "comfyui" and (
            ruta_real_de(r) == ruta or os.path.realpath(ruta_real_de(r)) == real)), None)
        pls = plantillas_para(rec)
        if plantilla is not None:   # el modo que eligió el Estudio: solo lo que pide esa plantilla
            pls = [p for p in pls if (p["id"], p["version"]) == (plantilla.get("id"), plantilla.get("version"))]
            if not pls:
                return {**base, "estado": "sin_plantilla", "motivo": "esa plantilla no genera con este modelo"}
        if pls:
            return _por_plantillas(base, pls, inventario, m, detectar_fn)
    if det.get("modo") == "checkpoint" and det.get("trae_vae") and det.get("trae_codificador"):
        return {**base, "estado": "completo", "motivo": "el checkpoint trae su VAE y su codificador"}
    m = m or mapa_en_cache()
    if clasif is None:   # sin plantilla del gestor: solo los blueprints (clasificar las 349 cabeceras es muy caro)
        clasif = clasificar_flujos({**m, "flujos": [f for f in m["flujos"] if f.get("fuente", "blueprint") == "blueprint"]})

    def de_clase(f, exacto):
        for a in f["principales"]:
            c = clasif.get(a["nombre"]) or {}
            if c.get("clase") == det["clase"] and (not exacto or (c.get("config") or {}) == (det.get("config") or {})):
                return True
        return False
    exactos = [f for f in m["flujos"] if de_clase(f, True)]
    candidatos = exactos or [f for f in m["flujos"] if de_clase(f, False)]
    if not candidatos:
        return {**base, "estado": "sin_flujo", "motivo": f"ningún flujo oficial de ComfyUI {m.get('comfyui')} usa "
                                                         f"la clase {det['clase']}"}
    candidatos.sort(key=lambda f: (not f["flujo"].startswith(("Text to", "Image to")), len(f["componentes"]), f["flujo"]))
    flujo = candidatos[0]
    necesarios = [a for a in flujo["componentes"] if a["carpeta"] in CARPETAS_REQUERIDAS
                  and not (a["carpeta"] == "vae" and det.get("trae_vae"))
                  and not (a["carpeta"] == "text_encoders" and det.get("trae_codificador"))]
    inst = _instalados() if instalados is None else instalados
    faltan = [a for a in necesarios if (a["carpeta"], a["nombre"]) not in inst]
    if faltan and instalados is None:
        faltan = _sin_equivalentes(faltan, detectar_fn)
    return {**base, "estado": "faltan" if faltan else "completo", "flujo": flujo["flujo"], "exacto": bool(exactos),
            "necesarios": necesarios, "faltan": faltan, "motivo": None}


def _sin_equivalentes(faltan: list[dict], detectar_fn=None) -> list[dict]:
    """Quita los que ya tienen una variante equivalente instalada en su carpeta: el mismo tipo de codificador de texto
    según ComfyUI, o la misma forma de red (VAE en fp16 frente a fp32). Se comparan las cabeceras (la oficial, remota)."""
    det = detectar_fn or detectar
    quedan = []
    for a in faltan:
        try:
            oficial = det([cabecera_remota(a["repo"], a["ruta"], a.get("rama") or "main")])
        except Exception:   # noqa: BLE001 — sin la cabecera oficial no se puede comparar: sigue faltando
            quedan.append(a)
            continue
        o = next(iter(oficial.values()), {}) or {}
        locales = []
        for raiz, _, nombres in (paso for b in bibliotecas.todas() for paso in os.walk(os.path.join(b.imagen, a["carpeta"]))):
            locales += [os.path.join(raiz, n) for n in nombres if n.lower().endswith((".safetensors", ".sft"))]
        equivalente = None
        for ruta, d in (det(locales).items() if locales else []):
            if a["carpeta"] == "text_encoders" and o.get("te_modelo") and d.get("te_modelo") == o["te_modelo"] \
                    and raiz_nombre(ruta) == raiz_nombre(a["nombre"]):
                equivalente = ruta
            elif a["carpeta"] != "text_encoders" and o.get("firma_forma") and d.get("firma_forma") == o["firma_forma"]:
                equivalente = ruta
            if equivalente:
                break
        if equivalente:
            a["equivalente_instalado"] = next(
                os.path.relpath(equivalente, b.imagen) for b in bibliotecas.todas()
                if equivalente.startswith(os.path.join(b.imagen, "")))
        else:
            quedan.append(a)
    return quedan


def _salida(estado: str, **c) -> dict:
    sal = {"version_contrato": VERSION_CONTRATO, "estado": estado, "modelo": None, "clase": None, "modo": None,
           "flujo": None, "exacto": None, "necesarios": [], "faltan": [], "planes": [], "bytes": 0, "grupo_id": None,
           "plantillas": [],
           "efectos": [], "confirmacion": None, "trabajos": [], "red": {"usa": False, "proveedores": []},
           "lee_llavero": False, "error": None, "motivo": None, "lote": None, "titulo": None, "condiciones": [],
           "aviso": None}
    sal.update(c)
    return sal


def componentes(datos, *, planificar=None, ejecutar=None) -> dict:
    """`generar componentes --json-stdin`:
    - `{version_contrato, modelo}` (id de `generar-recursos`): detecta, resuelve y prepara un plan de `planificar`
      por archivo que falte, agrupados con UNA huella (`grupo_id`, 15 min);
    - `{version_contrato, lote}` (`lotes`): lo mismo para algo que aún no está instalado, con sus condiciones de uso;
    - `{version_contrato, grupo_id, confirmacion: {confirmado, huella, firma?}}`: con la firma `generar.componentes`,
      ejecuta por `plan ejecutar` cada plan del grupo (cada archivo fijado por commit y sha256 del Hub y verificado)."""
    from . import ejecutar_plan, firmas
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "modelo", "plantilla", "lote", "grupo_id", "confirmacion"} \
            or ("lote" in datos and set(datos) != {"version_contrato", "lote"}):
        return _salida("error", error={"codigo": "entrada", "mensaje": "campos: version_contrato y modelo (y plantilla "
                                                                       "opcional), lote, o grupo_id con confirmacion"})
    if "lote" in datos:
        return _de_lote(datos["lote"], planificar)
    pl = datos.get("plantilla")
    if pl is not None and (not isinstance(pl, dict) or set(pl) != {"id", "version"}
                           or not isinstance(pl.get("id"), str) or not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,40}", pl["id"])
                           or isinstance(pl.get("version"), bool) or not isinstance(pl.get("version"), int)):
        return _salida("error", error={"codigo": "entrada", "mensaje": "plantilla: {id, version}"})
    if datos.get("grupo_id") is not None:
        gid = str(datos.get("grupo_id"))
        if not re.fullmatch(r"[0-9a-f]{16}", gid):
            return _salida("error", error={"codigo": "entrada", "mensaje": "grupo_id no válido"})
        ruta_g = os.path.join(rutas.estado(GRUPOS), gid + ".json")
        g = util.leer_json(ruta_g, None)
        if not isinstance(g, dict) or g.get("caduca", 0) < __import__("time").time() or g.get("usado"):
            return _salida("error", grupo_id=gid, error={"codigo": "grupo", "mensaje": "grupo inexistente, caducado o usado"})
        conf = datos.get("confirmacion")
        if not isinstance(conf, dict) or conf.get("confirmado") is not True or conf.get("huella") != g["huella"]:
            return _salida("error", grupo_id=gid, error={"codigo": "confirmacion",
                                                         "mensaje": "hace falta la confirmación con la huella del grupo"})
        if error := firmas.verificar(conf, accion="generar.componentes", huella=g["huella"]):
            return _salida("error", grupo_id=gid, error=error)
        g["usado"] = True
        util.guardar_json(ruta_g, g, 0o600)
        trabajos_, fallos = [], []
        for p in g["planes"]:
            r = (ejecutar or ejecutar_plan.ejecutar)(p["plan_id"], datos={"confirmacion": {
                "confirmado": True, "huella": p["huella"]}}, firma_verificada=True)
            (trabajos_ if r.get("job_id") else fallos).append({"plan_id": p["plan_id"], "job_id": r.get("job_id"),
                                                               "archivo": p["archivo"], "error": r.get("error")})
        return _salida("aceptado" if not fallos else ("parcial" if trabajos_ else "error"), grupo_id=gid,
                       modelo=g.get("modelo"), trabajos=trabajos_, planes=g["planes"],
                       error=None if not fallos else {"codigo": "planes", "mensaje": f"{len(fallos)} planes no arrancaron"})
    ident = datos.get("modelo")
    if not isinstance(ident, str) or not re.fullmatch(r"[\w .()/+-]{1,300}", ident) or ".." in ident.split("/"):
        return _salida("error", error={"codigo": "entrada", "mensaje": "modelo: el id de generar-recursos"})
    ruta = bibliotecas.imagen(ident)
    if not os.path.lexists(ruta):   # Un peso de la caché de HF (aún sin enlazar) se lee de su blob
        from . import generar
        ruta = next((ruta_real_de(r) for r in generar.recursos()
                     if r.get("id") == ident and r.get("motor") == "comfyui"), ruta)
    if not rutas.dentro_nvme(ruta) or not os.path.exists(ruta):
        return _salida("error", modelo=ident, error={"codigo": "modelo", "mensaje": "ese modelo no está instalado"})
    r = resolver(ruta, plantilla=pl) if pl is not None else resolver(ruta)
    sal = _salida(r["estado"] if r["estado"] != "faltan" else "preparado", modelo=ident,
                  **{k: r.get(k) for k in ("clase", "modo", "flujo", "exacto", "necesarios", "faltan", "motivo")})
    sal["plantillas"] = r.get("plantillas") or []
    if r["estado"] != "faltan":
        return sal
    if "plantillas" in r and not r["plantillas"]:
        return {**sal, "estado": "sin_plantilla", "motivo": "ninguna plantilla del gestor genera todavía con esta clase "
                                                            "de modelo: no se descarga nada que no se pueda usar"}
    if any(not a.get("repo") for a in r["faltan"]):
        return {**sal, "estado": "error", "error": {"codigo": "origen", "mensaje": "falta un componente sin origen "
                                                    "oficial en el mapa de ComfyUI"}}
    return preparar_grupo(sal, r["faltan"], {"modelo": ident, "plantilla": pl}, planificar)


def _de_lote(lote, planificar=None) -> dict:
    from . import lotes
    try:
        d = lotes.describir(lote)
    except ValueError as e:
        return _salida("error", error={"codigo": "entrada", "mensaje": str(e)})
    # `motor_falta`: el motor que usa esos pesos y aún no está; lo instala la app con su propia confirmación.
    motor = d.get("motor_falta")
    sal = _salida("preparado" if d["faltan"] or motor else "completo", lote=lote, titulo=d["titulo"], necesarios=d["necesarios"],
                  faltan=d["faltan"], condiciones=d["condiciones"], **({"motor_falta": motor} if motor else {}))
    if not d["faltan"]:
        return sal
    sal = preparar_grupo(sal, d["faltan"], {"lote": lote}, planificar)
    return lotes.con_lo_del_plan(lote, sal)


def preparar_grupo(sal: dict, faltan: list[dict], objeto: dict, planificar=None) -> dict:
    """Un plan de `planificar` por pieza que falta y una sola huella para todos. Una pieza sin `ruta` es un repositorio
    entero, que el planificador solo admite si está en la lista cerrada de un motor."""
    import hashlib
    import secrets
    from . import app_api
    planes, libres = [], []
    for a in faltan:
        entrada = {"origen": "hf", "repo": a["repo"]}
        if a.get("ruta"):
            entrada.update(archivo=a["ruta"], componente_comfyui=a["carpeta"])
        if a.get("ruta") and a.get("revision"):   # Revisión fijada por la plantilla; si no, la rama main con sha verificado
            entrada["revision"] = a["revision"]
        if a.get("para_motor"):
            entrada["para_motor"] = a["para_motor"]
        p = (planificar or app_api.planificar)(entrada)
        if p.get("estado") != "listo":
            return {**sal, "estado": "error", "error": {"codigo": "plan", "mensaje": f"{a['nombre']}: "
                                                        f"{(p.get('error') or {}).get('mensaje') or p.get('estado')}"}}
        destino = p.get("destino") or {}
        planes.append({"plan_id": p["plan_id"], "huella": p["huella"], "repo": a["repo"], "archivo": a.get("ruta") or a["nombre"],
                       "carpeta": a["carpeta"], "revision": ((p.get("referencia") or {}).get("hf") or {}).get("revision"),
                       "bytes": int(destino.get("bytes_necesarios") or 0),
                       "sha256": next((x.get("sha256") for x in p.get("archivos") or [] if x.get("sha256")), None)
                       if a.get("ruta") else None, "licencia": (p.get("licencia_hf") or {}).get("id"),
                       "acceso": bool((p.get("acceso") or {}).get("gated"))})
        if isinstance(destino.get("bytes_disponibles"), int):
            libres.append(destino["bytes_disponibles"])
    total = sum(p["bytes"] for p in planes)
    if libres and min(libres) < total:   # cada plan cabe por separado, pero no todos juntos
        return {**sal, "estado": "error", "error": {"codigo": "espacio", "mensaje": idioma.texto(
            "lote_sin_espacio", total=cantidades.disco(total), libre=cantidades.disco(min(libres)))}}
    gid = secrets.token_hex(8)
    h = "sha256:" + hashlib.sha256(json.dumps({"accion": "generar.componentes", **objeto,
                                               "planes": sorted((p["plan_id"], p["huella"]) for p in planes)},
                                              sort_keys=True).encode()).hexdigest()
    os.makedirs(rutas.estado(GRUPOS), mode=0o700, exist_ok=True)
    util.guardar_json(os.path.join(rutas.estado(GRUPOS), gid + ".json"),
                      {"grupo_id": gid, "modelo": objeto.get("modelo"), "huella": h, "planes": planes,
                       "caduca": __import__("time").time() + VIDA_GRUPO_S}, 0o600)
    efectos = [f"descarga {len(planes)} componentes ({cantidades.disco(total)})"
               + f" a la caché de HF {nombre_visible('de')}, cada uno con su sha256 del Hub verificado"]
    if any(p["carpeta"] for p in planes):
        efectos.append("los enlaza en su carpeta de ComfyUI con su .hf.json (procedencia)")
    return {**sal, "planes": planes, "bytes": total, "grupo_id": gid,
            "red": {"usa": True, "proveedores": ["hf"]}, "lee_llavero": True, "efectos": efectos,
            "confirmacion": {"requerida": True, "huella": h, "confirmado": False}}


if __name__ == "__main__":
    print(json.dumps(mapa(), ensure_ascii=False, indent=1)[:4000])
