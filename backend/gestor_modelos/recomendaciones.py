"""Qué modelos podría mover este Mac y cuáles proponer («estilo llmfit»).

Candidatos frescos de la API de Hugging Face (tendencia y descargas, MLX y GGUF, texto y visión), con los archivos y
tamaños exactos de cada repo. Para cada uno: formato → motor instalado que lo sirve → memoria con la MISMA fórmula que la
guardia de mcode-servidor (nunca se propone algo que la guardia rechazaría) → contexto que cabe → tok/s con la fórmula de
llmfit (ancho de banda × eficiencia / bytes activos) calibrada con las medidas de este Mac. El vigilante lo refresca cada
12 h (`quizas_recalcular`), y la persona cuando quiera; el menú solo lee el resultado. Si la red se corta a medias no se
guarda nada: la lista anterior vale más que una a la que le faltan modelos. En un Mac con poca memoria se empieza por los
modelos de su tamaño: de los listados de siempre no le cabría casi ninguno. Límite: ~60 llamadas a la API por refresco,
más hasta 24 de evaluaciones (dos por cada uno de los 12 candidatos finales como mucho); el cupo anónimo es de 500 cada 5
min.
"""
from __future__ import annotations

import contextlib
import http.client
import math
import os
import re
import subprocess
import time

from . import ajuste, cantidades, credenciales, disco, hardware, hf_tareas, lanzador_mtplx, licencias_modelos, medidas, motores, origen_modelo, rutas, util
from .almacenamiento_config import realpath_seguro
SALIDA = rutas.estado("recomendaciones.json")
CRITERIO = 5   # sube al cambiar cómo se ordena o qué cabe: una lista hecha con otro se rehace sin esperar a que envejezca
INTENTO = rutas.estado("recomendaciones-intento.json")
REINTENTO_S = 900
CACHE_RADAR_LORAS = rutas.estado("radar-loras.json")
CONSULTAS = (("mlx", "text-generation"), ("mlx", "image-text-to-text"), ("gguf", "text-generation"),
             ("gguf", "image-text-to-text"))
# En un Mac con menos de esto para un modelo, lo popular casi nunca cabe: se empieza por lo que tiene su tamaño.
MEMORIA_JUSTA_GIB = 24.0
CONSULTAS_A_MEDIDA = (("mlx", "text-generation"), ("mlx", "image-text-to-text"))
PEDIDOS_A_MEDIDA, RESULTADOS_A_MEDIDA = 12, 6
VIGENCIA_A_MEDIDA_DIAS = 365   # los más descargados de un tamaño pequeño suelen ser de hace años
MAX_EVALUADOS = 25
MAX_CANDIDATOS = 12
MAX_RESULTADOS_EVAL = 20
GIB = 1024**3
RE_REPO = re.compile(r"[A-Za-z0-9][\w.-]{0,95}/[\w.-]{1,95}", re.ASCII)
RE_DATASET = re.compile(r"[A-Za-z0-9][\w.-]{0,95}/[\w.-]{1,95}", re.ASCII)
_VARIANTES_QWEN4_MTPLX = (
    "Bare-Speed",
    "Optimized-Speed",
    "Optimized-Quality",
)
DRAFTER_QWEN4_MTPLX = "RadixArk/Qwen4-35B-A3B-Dflash2"
_PACKS_QWEN4_MTPLX = {
    repo.lower(): (repo, precision)
    for variante in _VARIANTES_QWEN4_MTPLX
    for sufijo, precision in (("", "BF16"), ("-FP16", "FP16"))
    for repo in (f"Youssofal/Qwen4-35B-A3B-MTPLX-{variante}{sufijo}",)
}


def _idioma_descripciones() -> str:
    """Usa el locale heredado por el backend y conserva español como reserva."""
    for variable in ("LC_ALL", "LC_MESSAGES", "LANG"):
        valor = os.environ.get(variable, "").strip()
        if not valor:
            continue
        codigo = valor.split("@", 1)[0].split(".", 1)[0].replace("-", "_").split("_", 1)[0].casefold()
        if codigo:
            return codigo
    return "es"


def _descripcion_pack_mtplx(repo: str) -> str:
    """Toma `descripcion.<idioma>` del registro; si falta, usa su español o un texto seguro."""
    modelos = (motores.registro().get("mtplx") or {}).get("modelos_conocidos") or []
    entrada = next((modelo for modelo in modelos
                    if isinstance(modelo, dict) and str(modelo.get("repo", "")).casefold() == repo.casefold()), None)
    descripciones = entrada.get("descripcion") if entrada else None
    if isinstance(descripciones, dict):
        idioma = _idioma_descripciones()
        texto = descripciones.get(idioma) or descripciones.get("es")
        if isinstance(texto, str) and texto.strip():
            return texto.strip()
    return "Pack oficial de Qwen4 35B-A3B para MTPLX."


def _precision_qwen4_mtplx(chip: str | None) -> str | None:
    m = re.fullmatch(r"(?:Apple )?M([1-5])(?: (?:Pro|Max|Ultra))?", (chip or "").strip(), re.I)
    if m:
        return "FP16" if int(m[1]) <= 2 else "BF16"
    return None


def _bytes_pesos_mtplx(info: dict | None) -> int | None:
    """Tamaño comprobado de todos los safetensors de un artefacto MTPLX/DFlash2."""
    if not isinstance(info, dict) or info.get("gated"):
        return None
    archivos = info.get("archivos")
    pesos = [a.get("tam") for a in archivos if isinstance(a, dict)
             and isinstance(a.get("ruta"), str) and a["ruta"].endswith(".safetensors")] \
        if isinstance(archivos, list) else []
    if not pesos or any(isinstance(tam, bool) or not isinstance(tam, int) or tam <= 0 for tam in pesos):
        return None
    return sum(pesos)


def _motivo_tope_mtplx(minimo_gib: float, presupuesto_gib: float, disponible_gib: float,
                        margen_gib: float, drafter_gib: float) -> str:
    if _idioma_descripciones() == "en":
        return (f"the MTPLX pack minimum ({cantidades.memoria(minimo_gib, "en")}) plus DFlash2 "
                f"({cantidades.memoria(drafter_gib, "en")}) exceeds the Mac budget after Brida's system reserve "
                f"({cantidades.memoria(presupuesto_gib, "en")}; {cantidades.memoria(disponible_gib, "en")} currently available, "
                f"with {cantidades.memoria(margen_gib, "en")} reserved)")
    return (f"el mínimo del pack MTPLX ({cantidades.memoria(minimo_gib)}) más DFlash2 "
            f"({cantidades.memoria(drafter_gib)}) supera el presupuesto del Mac tras la reserva del sistema de Brida "
            f"({cantidades.memoria(presupuesto_gib)}; {cantidades.memoria(disponible_gib)} disponibles ahora, "
            f"con {cantidades.memoria(margen_gib)} reservados)")


def _perfil_qwen4_mtplx(perfil: dict, disponible: float | None, wired: float | None, margen: float,
                        drafter_gib: float, minimo_mtplx_gib: float) -> tuple[dict | None, str | None]:
    """Aplica el mínimo MTPLX por pack y limita el ajuste al espacio actual del Mac."""
    if isinstance(disponible, bool) or not isinstance(disponible, (int, float)) \
            or isinstance(wired, bool) or not isinstance(wired, (int, float)) \
            or not math.isfinite(disponible) or not math.isfinite(wired) or not math.isfinite(minimo_mtplx_gib) \
            or disponible <= 0 or minimo_mtplx_gib <= 0:
        return None, "no hay una medición de memoria suficiente para calcular el mínimo MTPLX del pack"
    ram_gib = perfil.get("ram_gib")
    if isinstance(ram_gib, bool) or not isinstance(ram_gib, (int, float)) or not math.isfinite(ram_gib):
        return None, "no se conoce la RAM física para calcular el mínimo MTPLX del pack"
    presupuesto = float(ram_gib) - margen
    requerido = minimo_mtplx_gib + drafter_gib
    if requerido > presupuesto or requerido + margen > disponible:
        return None, _motivo_tope_mtplx(minimo_mtplx_gib, max(0.0, presupuesto), disponible, margen, drafter_gib)
    base = max(wired, perfil.get("wired_reposo_gib", hardware.WIRED_REPOSO_DEFECTO_GIB))
    techo = min(perfil["techo_wired_gib"], base + minimo_mtplx_gib,
                base + disponible - margen - drafter_gib)
    return ({**perfil, "techo_wired_gib": techo, "wired_reposo_gib": base,
             "_mtplx_drafter_gib": drafter_gib, "_mtplx_tope_gib": minimo_mtplx_gib}, None)


def _eval_hf(repo: str, token: str | None) -> dict:
    """`evalResults` y `baseModels` de un repo (una petición)."""
    from . import explorar
    p = explorar._Plazo(explorar.PLAZO_TOTAL_S)
    url = f"{explorar.HF_HOST}/api/models/{repo}?expand[]=evalResults&expand[]=baseModels"
    return explorar._json_url(lambda u, t, s: explorar._abrir_plazo(u, t, p, s), url, token, p, "Hugging Face") or {}


def _resultados(lista) -> list[dict]:
    """Los resultados de `.eval_results` del Hub, validados: benchmark, tarea, valor, si está verificado y su fuente."""
    sal = []
    for item in lista if isinstance(lista, list) else []:
        d = item.get("data") if isinstance(item, dict) else None
        if not isinstance(d, dict):
            continue
        ds = d.get("dataset") if isinstance(d.get("dataset"), dict) else {}
        valor = d.get("value")
        if not RE_DATASET.fullmatch(str(ds.get("id") or "")) or isinstance(valor, bool) \
                or not isinstance(valor, (int, float)) or not math.isfinite(valor):
            continue
        fuente = d.get("source") if isinstance(d.get("source"), dict) else {}
        url = fuente.get("url") if isinstance(fuente.get("url"), str) and fuente["url"].startswith("https://") \
            and len(fuente["url"]) <= 500 else None
        sal.append({"dataset": ds["id"], "tarea": str(ds.get("task_id") or "")[:80] or None, "valor": float(valor),
                    "verificado": item.get("verified") is True,
                    "fecha": d.get("date") if isinstance(d.get("date"), str) and len(d["date"]) <= 40 else None,
                    "fuente_url": url, "fuente_nombre": str(fuente.get("name") or "")[:120] or None,
                    "notas": str(d.get("notes") or "")[:200] or None})
        if len(sal) >= MAX_RESULTADOS_EVAL:
            break
    return sal


EXT_TORCH = (".bin", ".pt", ".pth", ".ckpt")
# Cómo se llaman los mismos pesos en el formato de PyTorch y lo que deja un entrenamiento.
_COPIAS_TORCH = ("pytorch_model", "diffusion_pytorch_model", "model", "consolidated", "adapter_model", "openvino_",
                 "weight.bin", "optimizer", "scheduler", "rng_state", "training_args", "global_step", "mp_rank",
                 "zero_pp", "bf16_zero_pp")


def pesos_no_estandar(archivos: list[dict], bytes_safetensors: int) -> bool:
    """Los pesos de verdad no están en `.safetensors` y la memoria y los tok/s saldrían falsos.
    - Capas `.npz` o `.npy` empaquetadas que pesan más que los safetensors (los casos reales vistos).
    - `.bin`, `.pt`, `.pth` o `.ckpt` si los safetensors no llegan al 10 % de ellos, o si los que no son una copia ni
      restos de un entrenamiento (`_COPIAS_TORCH`) pasan del 10 % de los safetensors: son capas que Brida no descarga.
      No cuenta el que tiene al lado un `.safetensors` con su mismo nombre: son los mismos pesos."""
    tamanos = [(str(a.get("ruta") or "").lower(), int(a.get("tam") or 0)) for a in archivos]
    en_safetensors = {ruta.removesuffix(".safetensors") for ruta, _ in tamanos if ruta.endswith(".safetensors")}
    numpy = sum(tam for ruta, tam in tamanos if ruta.endswith((".npz", ".npy")))
    sin_pareja = [(ruta, tam) for ruta, tam in tamanos
                  if ruta.endswith(EXT_TORCH) and ruta.rpartition(".")[0] not in en_safetensors]
    torch = sum(tam for _, tam in sin_pareja)
    aparte = sum(tam for ruta, tam in sin_pareja if not ruta.rsplit("/", 1)[-1].startswith(_COPIAS_TORCH))
    return numpy > bytes_safetensors or (torch > 0 and bytes_safetensors < 0.1 * torch) \
        or aparte > 0.1 * bytes_safetensors


def evaluaciones(repo: str, token: str | None = None, *, get=None) -> dict | None:
    """Los resultados autodeclarados del repo o, si no tiene (un repo cuantizado), los de su modelo base."""
    if not RE_REPO.fullmatch(str(repo or "")):   # va en la ruta de la URL: solo org/nombre
        return None
    get = get or _eval_hf
    d = get(repo, token) or {}
    resultados, evaluado, propio = _resultados(d.get("evalResults")), repo, True
    if not resultados:
        modelos = (d.get("baseModels") or {}).get("models") if isinstance(d.get("baseModels"), dict) else None
        base = (modelos or [{}])[0].get("id") if isinstance((modelos or [{}])[0], dict) else None
        if base and RE_REPO.fullmatch(str(base)) and base != repo:
            resultados, evaluado, propio = _resultados((get(base, token) or {}).get("evalResults")), base, False
    if not resultados:
        return None
    return {"repo": evaluado, "propio": propio, "resultados": resultados,
            "verificados": sum(1 for r in resultados if r["verificado"])}


def leer() -> dict:
    """El último refresco. Una ficha a la que le falta lo que la define se salta; las demás se siguen recomendando."""
    datos = util.leer_json(SALIDA, {})
    return {**datos, **{lista: [ficha for c in datos[lista] if (ficha := _con_su_forma(c))]
                        for lista in ("candidatos", "versiones_de_lo_instalado") if isinstance(datos.get(lista), list)}}


def _numeros(ficha: dict, campos: tuple[str, ...]) -> dict:
    """La ficha con esos campos a nulo si no son números."""
    return {**ficha, **{c: None for c in campos if c in ficha and not _es_numero(ficha[c])}}


def _es_numero(valor) -> bool:
    return isinstance(valor, (int, float)) and not isinstance(valor, bool)


def _con_su_forma(c) -> dict | None:
    """Un candidato con sus partes opcionales comprobadas, o nada si no dice de qué modelo es o con qué nota entró."""
    if not isinstance(c, dict) or not isinstance(c.get("repo"), str) or not _es_numero(c.get("puntuacion", 0)) \
            or c.get("nivel", ajuste.NIVELES[0]) not in ajuste.NIVELES:
        return None
    c = _numeros(c, ("contexto", "tok_s", "tok_s_ref", "profundidad_ref"))
    a, t, ev = c.get("a_32k"), c.get("tendencia_hf"), c.get("evaluaciones")
    if a and not (isinstance(a, dict) and all(
            _es_numero(a.get(k)) for k in ("contexto", *(("memoria_gib", "margen_gib") if a.get("cabe") else ())))):
        c["a_32k"] = None
    if t is not None:
        c["tendencia_hf"] = _numeros(t, ("trending_score", "likes")) if isinstance(t, dict) else None
    if ev is not None:
        lista = ev.get("resultados") if isinstance(ev, dict) and isinstance(ev.get("repo"), str) else None
        buenos = [r for r in lista if isinstance(r, dict) and isinstance(r.get("dataset"), str) and _es_numero(r.get("valor"))] \
            if isinstance(lista, list) else []
        c["evaluaciones"] = {**ev, "resultados": buenos} if lista is not None else None
    return c


def repo_de_cache(texto) -> str | None:
    """`org/nombre` de una ruta de la caché de Hugging Face (`models--org--nombre`)."""
    m = re.search(r"models--([^/]+?)--([^/]+)", str(texto or ""))
    return f"{m.group(1)}/{m.group(2)}" if m else None


def _peso_de(carpeta: str) -> str | None:
    """El primer archivo de pesos de una carpeta, resuelto: un montaje hecho de enlaces delata así su origen."""
    try:
        nombres = sorted(os.listdir(carpeta))
    except OSError:
        return None
    peso = next((n for n in nombres if n.endswith((".gguf", ".safetensors")) and not n.startswith("mmproj")), None)
    return realpath_seguro(os.path.join(carpeta, peso)) if peso else None


def repo_de(spec: dict) -> str | None:
    """El repositorio de Hugging Face del que salen los pesos principales de una ficha del catálogo.

    Manda lo declarado (`repo`, `origen_descarga`, `modelo_hf`); si no hay nada, lo dice la ruta de los pesos o el
    archivo al que apunta. El borrador y el proyector no cuentan: suelen venir de otro repositorio.
    """
    origen = spec.get("origen_descarga")
    for valor in (spec.get("repo"), origen.get("repo") if isinstance(origen, dict) else None):
        if isinstance(valor, str) and RE_REPO.fullmatch(valor):
            return valor
    motores_ = spec.get("motores")
    motores_ = motores_ if isinstance(motores_, dict) else {}
    elegido = spec.get("motor_elegido")
    orden = sorted(motores_, key=lambda m: (m != elegido, m))
    subs = [spec, *(motores_[m] for m in orden if isinstance(motores_[m], dict))]
    for sub in subs:
        valor = sub.get("modelo_hf")
        if isinstance(valor, str) and RE_REPO.fullmatch(valor.split(":", 1)[0]):
            return valor.split(":", 1)[0]
    locales = [sub[clave] for sub in subs for clave in ("ruta", "modelo_dir", "pesos")
               if isinstance(sub.get(clave), str) and sub[clave].startswith(("/", "~/"))]
    for ruta in locales:
        if repo := repo_de_cache(ruta):
            return repo
    for ruta in locales:
        real = realpath_seguro(os.path.expanduser(ruta))
        if real and (repo := repo_de_cache(real) or repo_de_cache(_peso_de(real))):
            return repo
    return None


def instalados() -> set[str]:
    """Repos que ya están en el catálogo (por su origen o por la ruta de la caché de HF)."""
    res = set()
    cat = util.leer_json(rutas.CATALOGO, {}) or {}
    for spec in cat.get("modelos", cat).values():
        o = spec.get("origen_descarga") or {}
        if o.get("repo"):
            res.add(o["repo"].lower())
        for sub in [spec, *(spec.get("motores") or {}).values()]:
            for clave in ("ruta", "pesos"):
                if repo := repo_de_cache(sub.get(clave)):
                    res.add(repo.lower())
    return res


_SUFIJOS = re.compile(r"(-(mlx|gguf|mtp|mtplx|\d+(\.\d+)?bit|bf16|fp16|fp8|q\d\w*|iq\d\w*|oq\d\w*|awq|gptq|optimized|"
                      r"quality|instruct|it|chat|preview|uncensored|abliterated|[\d.]+bpw|ud|dwq|\d+bpw))+$")


def familia(nombre: str) -> str:
    """«mlx-community/Inkling-2-Mini-oQ4e-mtp» → «inkling-2-mini»: para reconocer otra versión de lo instalado."""
    n = re.sub(r"[^a-z0-9.]+", "-", nombre.split("/")[-1].lower()).strip("-")
    anterior = None
    while anterior != n:
        anterior, n = n, _SUFIJOS.sub("", n)
    return n


def _peso_util(c: dict) -> float:
    """Lo que pesa un modelo, que es lo que mejor dice cuánto sabe: los parámetros que declara uno cuantizado engañan, y no todos
    guardan lo mismo en cada uno. Sin cuantizar ocupa el doble que a 8 bits y contesta casi igual: cuenta la mitad."""
    pesa, parametros = c.get("bytes") or 0, c.get("parametros") or 0
    sin_cuantizar = parametros > 0 and 1.9 <= pesa / parametros <= 2.1
    return max(pesa / 2 if sin_cuantizar else pesa, 1e9)


def _puntuar(c: dict, maximos: dict) -> float:
    """45 % lo capaz que es, medido contra lo más grande que cabe aquí; 25 % si contesta deprisa; 20 % cuánta gente lo usa y 10 % si
    entiende imágenes. Lo que la persona haya usado no cuenta."""
    calidad = math.log10(_peso_util(c) / 1e9) / math.log10(max(maximos["peso"] / 1e9, 2))
    velocidad = min(c.get("tok_s") or 0, 100) / 100
    popular = math.log10(1 + (c.get("descargas") or 0)) / math.log10(1 + max(maximos["descargas"], 10))
    return round(0.45 * calidad + 0.25 * velocidad + 0.2 * popular + 0.1 * (1 if c.get("vision") else 0), 4)


def _del_mejor_al_peor(cands: list[dict], tengo: dict[str, str]) -> tuple[list[dict], list[dict]]:
    """Los candidatos con su puntuación, repartidos como en `_repartir`."""
    maximos = {"peso": max(map(_peso_util, cands)), "descargas": max((c["descargas"] or 0) for c in cands)}
    for c in cands:
        c["puntuacion"] = _puntuar(c, maximos)
    return _repartir(cands, tengo)


def _repartir(cands: list[dict], tengo: dict[str, str]) -> tuple[list[dict], list[dict]]:
    """(lo que se propone, otras versiones de lo que ya hay en este Mac): no se recomienda un modelo que ya se tiene. En las dos,
    primero los que contestan a una velocidad cómoda, luego los usables y los lentos; dentro, por su puntuación. Las versiones
    dicen en `instalado` de qué modelo de este Mac lo son."""
    nuevos, versiones = [], []
    for c in sorted(cands, key=lambda c: (ajuste.NIVELES.index(c["nivel"]), -c["puntuacion"])):
        suyo = origen_modelo.ya_esta(c["repo"], c.get("origen") or c["repo"], tengo)
        if suyo:
            versiones.append({**c, "instalado": suyo})
        else:
            nuevos.append({k: v for k, v in c.items() if k != "instalado"})
    return nuevos, versiones


def radar_loras(bases: list[str], *, explorar_fn=None) -> dict:
    """Busca LoRAs en Civitai solo para las bases instaladas; el llamante decide cuándo refrescar."""
    bases_validas = sorted({base.strip()[:80] for base in bases if isinstance(base, str)
                            and base.strip() and not any(ord(c) < 32 for c in base)})
    if not bases_validas:
        return {"estado": "sin_bases", "bases_instaladas": [], "items": [], "capturado": time.strftime("%F %H:%M")}
    filtros = {"version_contrato": 1, "proveedor": "civitai", "operacion": "buscar", "limite": 12,
               "filtros_civitai": {"types": ["LORA"], "base_models": bases_validas,
                                   "sort": "Most Downloaded", "period": "Week"}}
    try:
        if explorar_fn is None:
            from . import explorar
            explorar_fn = explorar.explorar
        respuesta = explorar_fn(filtros)
    except Exception as error:  # noqa: BLE001 — un proveedor caído no invalida recomendaciones HF
        return {"estado": "no_disponible", "error": type(error).__name__,
                "bases_instaladas": bases_validas, "items": [], "capturado": time.strftime("%F %H:%M")}
    if not isinstance(respuesta, dict):
        respuesta = {}
    admitidas = {base.casefold() for base in bases_validas}
    items = []
    for item in respuesta.get("items", []) if isinstance(respuesta.get("items"), list) else []:
        if not isinstance(item, dict):
            continue
        ident, version = str(item.get("id") or ""), item.get("revision")
        if not re.fullmatch(r"\d{1,20}", ident, re.ASCII):
            continue
        if version is not None and not re.fullmatch(r"\d{1,20}", str(version), re.ASCII):
            version = None
        bases_item = [str(base)[:80] for base in item.get("base_models", [])
                      if isinstance(base, str) and base.casefold() in admitidas]
        if not bases_item:
            continue
        permisos = item.get("permisos_civitai")
        if not isinstance(permisos, dict):
            permisos = None
        descargas = item.get("descargas")
        if isinstance(descargas, bool) or not isinstance(descargas, int) or descargas < 0:
            descargas = None
        bytes_total = item.get("bytes_total")
        if isinstance(bytes_total, bool) or not isinstance(bytes_total, int) or bytes_total < 0:
            bytes_total = None
        nombre = str(item.get("nombre") or f"LoRA {ident}")[:160]
        modalidad = item.get("modalidad") if isinstance(item.get("modalidad"), str) else None
        items.append({"id": ident, "nombre": nombre, "revision": str(version) if version else None,
                      "base_models": list(dict.fromkeys(bases_item)), "modalidad": modalidad,
                      "bytes_total": bytes_total, "descargas": descargas,
                      "actualizado": item.get("actualizado") if isinstance(item.get("actualizado"), str) else None,
                      "permisos_civitai": permisos})
    estado = "ok" if items else ("sin_resultados" if respuesta.get("estado") in {"ok", "sin_resultados"}
                                  else str(respuesta.get("estado") or "no_disponible"))
    return {"estado": estado, "bases_instaladas": bases_validas, "items": items[:12],
            "capturado": time.strftime("%F %H:%M")}


def bases_lora_instaladas(*, sidecars=None) -> list[str]:
    """Bases declaradas en las fichas locales de Civitai; la lectura se usa durante el refresco manual."""
    if sidecars is None:
        from . import indice_instalados
        sidecars = indice_instalados.leer()
    bases = {str(item.get("baseModel")).strip() for item in sidecars if isinstance(item, dict)
             and isinstance(item.get("baseModel"), str) and item.get("baseModel").strip()}
    return sorted(bases, key=str.casefold)


def leer_radar_loras_cache() -> dict | None:
    """Lee la última consulta manual del radar, sin descubrir ni consultar proveedores."""
    radar = util.leer_json(CACHE_RADAR_LORAS, None)
    return radar if isinstance(radar, dict) and isinstance(radar.get("estado"), str) else None


def actualizar_radar_loras() -> dict:
    """Consulta el radar tras una petición manual confirmada y conserva el resultado aparte."""
    try:
        radar = radar_loras(bases_lora_instaladas())
    except Exception as error:  # noqa: BLE001 — el radar no invalida el cálculo principal
        radar = {"estado": "no_disponible", "error": type(error).__name__, "bases_instaladas": [],
                 "items": [], "capturado": time.strftime("%F %H:%M")}
    util.guardar_json(CACHE_RADAR_LORAS, radar)
    return radar


def _total_efectivo(info: dict, config: dict):
    """El total de parámetros de Hugging Face, salvo que el config lo supere claramente (pesos empaquetados)."""
    from . import modelo_metadatos
    return modelo_metadatos.parametros_del_config(info, config) or info.get("safetensors_total")


def _cuenta_gguf(info: dict, config: dict, ctx_modelo: int, motor: str, perfil: dict, calibra: dict | None):
    """`cuenta(bytes)` de una cuantización: la de `encaje`, que es la que juzga lo que se descarga."""
    from . import encaje
    evaluar = encaje.evaluador(perfil, calibra, total_params=_total_efectivo(info, config))
    return lambda b: encaje.cuenta_chat(config, {"context_length": ctx_modelo}, b / GIB, motor, evaluar)


def elegir_gguf(info: dict, config: dict, ctx_modelo: int, motor: str, perfil: dict,
                calibra: dict | None) -> tuple[dict, str]:
    """La cuantización GGUF de más calidad que llega al objetivo (OBJETIVO_TOK_S a la profundidad de referencia) y, si
    ninguna llega, la de más calidad que cabe. Magnitude prefiere la más pequeña de su tier; aquí manda la calidad,
    siempre que quede contexto para trabajar (`ajuste.comodo`): con menos, solo si no hay otra. Devuelve (plan, "objetivo"
    | "cabe"); lanza hf.NoCabe si no cabe ninguna."""
    from . import hf

    cuenta = _cuenta_gguf(info, config, ctx_modelo, motor, perfil, calibra)

    def cabe(b):
        return bool(cuenta(b)["cabe"])

    def comoda(b):
        return ajuste.comodo(cuenta(b), ctx_modelo)

    def rapida(b):
        ev = cuenta(b)
        return ajuste.comodo(ev, ctx_modelo) and ajuste.nivel(ev.get("tok_s_ref")) == "objetivo"
    for prueba, politica in ((rapida, "objetivo"), (comoda, "cabe")):
        with contextlib.suppress(hf.NoCabe):
            return hf.elegir_archivos(info, "gguf", prueba), politica
    return hf.elegir_archivos(info, "gguf", cabe), "cabe"


def alternativa_menor(info: dict, plan: dict, config: dict, ctx_modelo: int, motor: str, perfil: dict,
                      calibra: dict | None) -> dict | None:
    """La cuantización GGUF más pequeña que cabe, con su velocidad, si no es la elegida. `{cuantizacion, bytes,
    tok_s_ref, nivel, carga_s}` o None."""
    from . import hf
    cuenta = _cuenta_gguf(info, config, ctx_modelo, motor, perfil, calibra)
    grupos = [g for g in hf._grupos_gguf(info.get("archivos") or [])
              if g["cuant"] != plan.get("cuantizacion") and cuenta(g["bytes"])["cabe"]]
    if not grupos:
        return None
    g = min(grupos, key=lambda x: x["bytes"])
    if g["bytes"] >= (plan.get("bytes") or 0):
        return None
    ev = cuenta(g["bytes"])
    return {"cuantizacion": g["cuant"], "bytes": g["bytes"], "tok_s_ref": ev.get("tok_s_ref"),
            "nivel": ajuste.nivel(ev.get("tok_s_ref")), "carga_s": disco.carga_s(g["bytes"])}


def comparar_cuantizaciones(info: dict, plan: dict, config: dict, ctx_modelo: int, motor: str,
                            perfil: dict, calibra: dict | None, disco_medido: dict | None = None) -> list[dict]:
    """Compara las variantes GGUF del Hub con sus tamaños y estimaciones antes de descargar."""
    from . import hf
    sal = []
    cuenta = _cuenta_gguf(info, config, ctx_modelo, motor, perfil, calibra)
    seleccion = set(plan.get("archivos") or [])
    for grupo in sorted(hf._grupos_gguf(info.get("archivos") or []), key=hf._clave_preferencia):
        mmproj = hf._elegir_mmproj(info.get("archivos") or [], grupo["partes"][0]["ruta"].rpartition("/")[0])
        bytes_total = grupo["bytes"] + (int(mmproj["tam"]) if mmproj else 0)
        ev = cuenta(bytes_total)
        sal.append({"cuantizacion": grupo["cuant"], "bytes": bytes_total,
                    "partes": [p["ruta"] for p in grupo["partes"]],
                    "contexto": ev.get("contexto"), "memoria_gib": round(ev["memoria_gib"], 1),
                    "tok_s_ref": ev.get("tok_s_ref"), "nivel": ajuste.nivel(ev.get("tok_s_ref")),
                    "cabe": bool(ev.get("cabe")), "carga_s": disco.carga_s(bytes_total, disco_medido),
                    "seleccionada": any(p["ruta"] in seleccion for p in grupo["partes"])} )
    return sal


def payload_error_comparacion(e: Exception) -> dict:
    """Payload del estado de error de la comparación ciega: lo usa `calcular()` cuando
    la parte ciega falla, y las semillas de capturas, para que el mensaje tenga una sola fuente."""
    return {"version": 1, "perfiles": {},
            "error": "La comparación ciega no está disponible: " + str(e)[:120]}


def parametros_a_medida(perfil: dict) -> str | None:
    """El tamaño que se busca en un Mac con poca memoria (`min:2B,max:3B`), o None si le caben los de los listados.
    Con cuatro bits y 32K de contexto, un modelo pide alrededor de un GiB por cada mil millones de parámetros."""
    techo = perfil.get("techo_wired_gib")
    base = perfil.get("wired_reposo_gib", hardware.WIRED_REPOSO_DEFECTO_GIB)
    if isinstance(techo, bool) or not isinstance(techo, (int, float)) or techo - base >= MEMORIA_JUSTA_GIB:
        return None
    mayor = max(1, int(techo - base))
    return f"min:{(mayor + 1) // 2}B,max:{mayor}B"


def calcular(token: str | None = None, al_progreso=None) -> dict:
    from . import encaje, hf
    token = token if token is not None else credenciales.leer("hf")
    perfil = hardware.perfil()
    from . import memoria, procesos
    presion = procesos.presion_memoria()
    margen_memoria = memoria.margen_sistema_gib(presion)
    techo_sin_margen = perfil.get("techo_wired_gib")
    perfil = memoria.perfil_para_modelos(perfil)   # la lista dura horas: no puede salir de la presión de un momento
    calibra = ajuste.calibracion()
    ya = instalados()
    precision_mtplx = _precision_qwen4_mtplx(perfil.get("chip"))
    curados_mtplx = {clave: {"repo": repo} for clave, (repo, precision) in _PACKS_QWEN4_MTPLX.items()
                    if precision == precision_mtplx and clave not in ya}
    motor_mtplx, drafter_gib = None, None
    disponible_mtplx, wired_mtplx = None, None
    descartes, descartes_memoria = {}, {}
    if curados_mtplx:
        motor_mtplx = next((i for i, _, instalado in motores.candidatos("mtplx", "chat")
                           if i == "mtplx" and (instalado or motores.instalable(i))), None)
        if motor_mtplx is None:
            for curado in curados_mtplx.values():
                descartes[curado["repo"]] = "ningún motor MTPLX instalado o instalable"
            curados_mtplx.clear()
        else:
            disponible_mtplx = (procesos.memoria_disponible() or {}).get("disponible_gib")
            wired_mtplx = procesos.wired_gib()
            if isinstance(disponible_mtplx, (int, float)) and not isinstance(disponible_mtplx, bool) \
                    and isinstance(wired_mtplx, (int, float)) and not isinstance(wired_mtplx, bool) \
                    and disponible_mtplx > margen_memoria:
                try:
                    drafter = hf.info_modelo(DRAFTER_QWEN4_MTPLX, None, token)
                    bytes_drafter = _bytes_pesos_mtplx(drafter)
                    if bytes_drafter is not None:
                        drafter_gib = bytes_drafter / GIB
                except Exception as error:  # noqa: BLE001 — no se propone si no se puede medir el drafter automático
                    motivo_drafter = f"no se pudo verificar el tamaño de DFlash2 ({type(error).__name__})"
                else:
                    motivo_drafter = "no se conoce el tamaño completo de los pesos DFlash2"
            else:
                motivo_drafter = "no queda memoria reutilizable suficiente para el pack y DFlash2"
            if drafter_gib is None:
                for curado in curados_mtplx.values():
                    descartes[curado["repo"]] = motivo_drafter
                curados_mtplx.clear()
    listado = {}
    paginas = []
    if medida := parametros_a_medida(perfil):
        desde = time.strftime("%Y-%m-%d", time.gmtime(time.time() - VIGENCIA_A_MEDIDA_DIAS * 86400))
        for filtro, tag in CONSULTAS_A_MEDIDA:
            pagina = hf.listar(filtro, tag, "downloads", PEDIDOS_A_MEDIDA, token, parametros=medida)
            # reloj: la fecha la pone Hugging Face
            paginas.append([m for m in pagina if str(m.get("modificado") or "") >= desde][:RESULTADOS_A_MEDIDA])
    paginas.extend(hf.listar(filtro, tag, orden, n, token) for filtro, tag in CONSULTAS
                   for orden, n in (("trendingScore", 8), ("downloads", 4)))
    for m in (m for pagina in paginas for m in pagina):
        clave = m["repo"].lower() if m["repo"] else ""
        if clave and clave not in ya and not m.get("gated"):
            listado.setdefault(clave, m)
    # Los packs compatibles tienen plaza, pero comparten el límite del listado normal.
    repos = [{**listado.get(clave, {}), **curado} for clave, curado in curados_mtplx.items()]
    repos.extend(m for clave, m in listado.items() if clave not in _PACKS_QWEN4_MTPLX)
    repos = repos[:MAX_EVALUADOS]
    cands, caida = [], None
    disco_medido = disco.leer()
    for m in repos:
        repo = m["repo"]
        pack_mtplx = _PACKS_QWEN4_MTPLX.get(repo.lower())
        perfil_candidato = perfil
        tope_mtplx_gib = None
        try:
            info = hf.info_modelo(repo, None, token)
            if pack_mtplx and info.get("gated"):
                descartes[repo] = "el pack MTPLX requiere acceso en Hugging Face"
                continue
            if motivo := licencias_modelos.motivo_no_recomendado(info.get("licencia"), repo):
                descartes[repo] = motivo
                continue
            clas = hf.clasificar(info)
            if clas["tipo"] != "chat":
                descartes[repo] = f"no es de chat ({clas['motivo']})"
                continue
            if pack_mtplx and clas["formato"] != "mtplx":
                descartes[repo] = "el repositorio ya no se reconoce como pack MTPLX"
                continue
            motor = motor_mtplx if pack_mtplx else next(
                (i for i, _, ok in motores.candidatos(clas["formato"], "chat") if ok), None)
            if not motor:
                descartes[repo] = f"ningún motor instalado sirve «{clas['formato']}»"
                continue
            info = hf.completar_config(info, token)
            config = info.get("config") or {}
            gguf = info.get("gguf") or {}
            ctx_modelo = int(gguf.get("context_length") or ajuste.contexto_del_config(config))
            cabecera = None
            fuente_kv = ajuste.kv_kib_por_token(config)[1]
            if fuente_kv.startswith(ajuste.SIN_DATOS):   # sin él se propondría algo que quizá no se pueda encender
                descartes[repo] = f"no se puede calcular el KV: {fuente_kv}"
                continue
            politica, alternativa, comparacion = None, None, []
            if clas["formato"] == "gguf":
                from . import gguf_cabecera
                primero = next(iter(hf._grupos_gguf(info.get("archivos") or [])), None)
                if primero:
                    parte = primero["partes"][0]
                    cabecera = gguf_cabecera.leer(repo, info["sha"], parte["ruta"], parte.get("sha256"),
                                                   int(parte.get("tam") or 0), token)
                    if cabecera.get("contexto_maximo"):
                        ctx_modelo = int(cabecera["contexto_maximo"])
                try:
                    plan, politica = elegir_gguf(info, config, ctx_modelo, motor, perfil, calibra)
                except hf.NoCabe:
                    descartes[repo] = "ninguna cuantización cabe"
                    continue
                pesos = plan["bytes"]
                alternativa = alternativa_menor(info, plan, config, ctx_modelo, motor, perfil, calibra)
                comparacion = comparar_cuantizaciones(info, plan, config, ctx_modelo, motor, perfil, calibra,
                                                       disco_medido)
            else:
                plan = hf.elegir_archivos(info, clas["formato"])
                tamanos_pesos = [a["tam"] for a in info["archivos"] if a["ruta"].endswith(".safetensors")]
                pesos = sum(tamanos_pesos)
                if pack_mtplx and (not tamanos_pesos or any(tam <= 0 for tam in tamanos_pesos)):
                    descartes[repo] = "no se conoce el tamaño de los pesos del pack MTPLX"
                    continue
                if pesos_no_estandar(info["archivos"], pesos):
                    descartes[repo] = "parte de los pesos no es safetensors y Brida no la descarga"
                    continue
            if pack_mtplx:
                pesos_residentes = lanzador_mtplx.bytes_pesos_residentes_qwen4(info.get("archivos"))
                ram_gib = perfil.get("ram_gib")
                if isinstance(ram_gib, bool) or not isinstance(ram_gib, (int, float)) \
                        or not math.isfinite(ram_gib):
                    plan_memoria = None
                else:
                    plan_memoria = lanzador_mtplx.plan_memoria_qwen4(
                        pesos_residentes, int(round(ram_gib * GIB)))
                if plan_memoria is None:
                    descartes[repo] = "no se conoce el tamaño residente o el mínimo MTPLX del pack"
                    continue
                tope_mtplx_gib = plan_memoria["tope_bytes"] / GIB
                perfil_candidato, motivo_tope = _perfil_qwen4_mtplx(
                    perfil, disponible_mtplx, wired_mtplx, margen_memoria, drafter_gib, tope_mtplx_gib)
                if perfil_candidato is None:
                    descartes[repo] = motivo_tope or "el mínimo MTPLX del pack no cabe en este Mac"
                    continue
            total_params = _total_efectivo(info, config)
            es_gguf = clas["formato"] == "gguf"
            ev = encaje.cuenta_chat(
                config, {"context_length": ctx_modelo} if es_gguf else None, pesos / GIB, motor,
                encaje.evaluador(perfil_candidato, calibra, total_params=total_params))
            if not ev["cabe"]:
                descartes[repo] = ev["motivo"]
                if ev.get("falta"):
                    descartes_memoria[repo] = ev["falta"]
                continue
            # La memoria a 32K (o a su contexto, si es menor) y el margen que deja bajo el techo.
            ctx32 = min(32768, ctx_modelo)
            ev32 = ajuste.evaluar(config or None, pesos / GIB, ctx32, motor, perfil_candidato, calibra,
                                  total_params=total_params)
            drafter_reserva = perfil_candidato.get("_mtplx_drafter_gib", 0.0) if pack_mtplx else 0.0
            from . import modelo_metadatos
            extra_config = modelo_metadatos.extraer_config(config or {}) if config else None

            def _parametros_de(clave):
                # extraer_config publica el valor numérico o None (nunca la cadena «sin dato»).
                return extra_config.get(clave) if extra_config else None

            base = perfil_candidato.get("wired_reposo_gib", hardware.WIRED_REPOSO_DEFECTO_GIB)
            # `ev32` da la memoria al contexto que cabe, que puede ser menor: aquí es siempre a ese contexto.
            memoria32 = ajuste.memoria_gib(pesos / GIB, ev32["kv_kib"], ctx32)
            a_32k = {"contexto": ctx32, "memoria_gib": round(memoria32 + drafter_reserva, 1),
                     "margen_gib": round(float(perfil_candidato["techo_wired_gib"]) - base - memoria32, 1),
                     "cabe": bool(ev32["cabe"]) and (ev32.get("contexto") or 0) >= ctx32}
            from . import catalogo_magnitude
            curado = next((x for x in catalogo_magnitude.listar() if x["repositorio"].lower() == repo.lower()
                           and x["commit"] == info["sha"]), None)
            aviso_region = licencias_modelos.aviso_region_incierta(info.get("licencia"), repo)
            cands.append({"repo": repo, "origen": origen_modelo.de_etiquetas(repo, info.get("tags")), "formato": clas["formato"], "vision": clas["vision"], "motor": motor,
                          "bytes": plan["bytes"], "cuantizacion": pack_mtplx[1] if pack_mtplx else plan.get("cuantizacion"),
                          "gguf_cabecera": cabecera, "cuantizaciones_evaluadas": comparacion,
                          "catalogo_magnitude_id": curado["id"] if curado else None,
                          "aceleradores": catalogo_magnitude.aceleradores(curado["id"]) if curado else [],
                          "contexto": ev["contexto"],
                          "memoria_gib": round(ev["memoria_gib"] + drafter_reserva, 1),
                          "memoria_drafter_gib": round(drafter_reserva, 2) if pack_mtplx else None,
                          "tope_memoria_mtplx_gib": round(tope_mtplx_gib, 2) if tope_mtplx_gib is not None else None,
                          # El candidato solo existe si cabe (el cálculo lo descarta si no):
                          # la medición al contexto elegido se guarda explícita.
                          "cabe": bool(ev["cabe"]),
                          "tok_s": round(ev["tok_s"], 0) if ev.get("tok_s") else None,
                          # Velocidad a la profundidad de referencia, su nivel, la política que eligió la
                          # cuantización (solo GGUF) y lo que tarda en leerse del volumen medido.
                          "tok_s_ref": ev.get("tok_s_ref"), "profundidad_ref": ev.get("profundidad_ref"),
                          "nivel": ajuste.nivel(ev.get("tok_s_ref")), "politica_cuantizacion": politica,
                          "carga_s": disco.carga_s(plan["bytes"], disco_medido),
                          "alternativa_menor": alternativa,
                          "parametros": total_params or ev.get("activos"),
                          "parametros_totales": total_params or _parametros_de("parametros_totales"),
                          "parametros_activos": ev.get("activos") or _parametros_de("parametros_activos"),
                          "moe": extra_config["moe"] if extra_config else None,
                          "descargas": info.get("descargas"), "licencia": info.get("licencia"),
                          "idiomas": hf_tareas.idiomas_declarados(info.get("tags")),
                          "motivo": (f"{_descripcion_pack_mtplx(repo)} · DFlash2: {cantidades.memoria(drafter_reserva)} reservados · "
                                     f"{ev['motivo']}" if pack_mtplx else ev["motivo"]),
                          "a_32k": a_32k, "evaluaciones": None,
                          # La tendencia del listado de HF, para la señal «hf» con peso.
                          "tendencia_hf": {"trending_score": m.get("tendencia"), "likes": m.get("likes"),
                                           "modificado": m.get("modificado")},
                          **({"aviso_licencia": aviso_region} if aviso_region else {})})
        except Exception as e:   # un repo raro no tumba el cálculo entero
            if isinstance(e, hf.ErrorRed) or getattr(e, "codigo", None) == 429:
                raise   # sin red o con el cupo agotado, los que faltan no están descartados
            if isinstance(e, (OSError, http.client.HTTPException)) or (
                    isinstance(e, hf.ErrorRemoto) and not isinstance(e, hf.RespuestaExcesiva)
                    and (e.codigo is None or e.codigo >= 500)):   # un repositorio desmedido no congela la lista
                caida = e
            descartes[repo] = str(e)[:160]
    if caida is not None and (not cands or leer().get("candidatos")):
        raise caida   # Hugging Face falla: ni vacía ni a medias sustituye a la anterior; sin anterior, algo es mejor que nada
    versiones = []
    if cands:
        cands, versiones = _del_mejor_al_peor(cands, origen_modelo.lo_que_tengo())
        for c in cands[:MAX_CANDIDATOS]:   # Las evaluaciones, solo para los que se proponen
            try:
                c["evaluaciones"] = evaluaciones(c["repo"], token)
            except Exception:   # noqa: BLE001 — sin evaluaciones, el candidato sigue valiendo
                c["evaluaciones"] = None
    from . import catalogo_magnitude, catalogo_motores, novedades
    radar = leer_radar_loras_cache()
    res = {"fecha": time.strftime("%F %H:%M"), "criterio": CRITERIO, "chip": perfil.get("chip"), "ram_gib": perfil.get("ram_gib"),
           "techo_gib": techo_sin_margen, "para_modelos_gib": round(memoria.presupuesto_gib(), 1), "calibracion": calibra, "candidatos": cands[:MAX_CANDIDATOS],
           "versiones_de_lo_instalado": versiones[:MAX_CANDIDATOS],
           "catalogo_magnitude": catalogo_magnitude.listar(),
           "catalogo_motores": catalogo_motores.listar(novedades.leer_cache_motores()),
           "catalogo_version": catalogo_motores.VERSION_CATALOGO,
           "margen_memoria": {"presion": presion, "sistema_gib": margen_memoria,
                              "techo_seguro_gib": perfil.get("techo_wired_gib")},
           "evaluados": len(repos), "descartes": descartes, "descartes_memoria": descartes_memoria,
           "con_token": bool(token),
           "objetivo": {"tok_s": ajuste.OBJETIVO_TOK_S, "profundidad": ajuste.PROFUNDIDAD_REFERENCIA},
           "disco": disco_medido}
    try:
        res["recomendacion_por_perfil"] = recomendacion_por_perfil()
    except Exception as e:   # noqa: BLE001 — el catálogo o el corpus ciega fallan: el resto se calcula igual
        res["recomendacion_por_perfil"] = payload_error_comparacion(e)
    if radar is not None:
        res["radar_loras"] = radar
    # La recomendación de embeddings por modalidad viaja en la caché que lee la
    # App (vista de Recomendados, junto al bloque «Recomendado por perfil»); solo lee medidas ya
    # registradas y nunca mide ni descarga.
    res["recomendacion_embeddings"] = medidas.recomendacion_embeddings()
    util.guardar_json(SALIDA, res)
    return res


# Descripciones del perfil de uso en los tres idiomas de la interfaz.
DESCRIPCIONES_PERFIL = {
    "texto": {"es": "Charla y preguntas generales de texto.",
              "en": "General text chat and questions.",
              "zh": "日常文本聊天与问答。"},
    "codigo": {"es": "Programación, depuración y razonamiento de código.",
               "en": "Coding, debugging and code reasoning.",
               "zh": "编程、调试与代码推理。"},
    "vision": {"es": "Comprensión de imágenes: describirlas y responder sobre ellas.",
               "en": "Image understanding: describing images and answering about them.",
               "zh": "图像理解：描述图像并据此回答问题。"},
}


def recomendacion_por_perfil(*, medidas=None, catalogo=None) -> dict:
    """Recomendación por perfil: para cada perfil (texto, código, visión), el modelo elegido
    por la comparación ciega y su descripción en español, inglés y chino. Se apoya en las medidas ya registradas
    (representativas) y en el catálogo con revisión, cuantización y licencia; lo que no está medido queda
    «sin-dato» hasta que se mida. No descarga ni carga modelos."""
    from . import medidas as _medidas
    catalogo = catalogo if catalogo is not None else _medidas.leer_catalogo_ciega()
    por_id = {m["id"]: m for m in catalogo["modelos"]}
    comparacion = _medidas.comparar_ciega(medidas if medidas is not None else _medidas.medidas_ciega(), catalogo)
    perfiles: dict[str, dict] = {}
    for perfil in _medidas.PERFILES_CIEGA:
        sel = comparacion["perfiles"].get(perfil) or {}
        elegido = sel.get("elegido")
        m = por_id.get(elegido) or {}
        no_permitido = licencias_modelos.motivo_no_recomendado(
            m.get("licencia"), m.get("licencia_origen") or m.get("repositorio")) if elegido else None
        aviso_region = licencias_modelos.aviso_region_incierta(
            m.get("licencia"), m.get("licencia_origen") or m.get("repositorio")) if elegido else None
        if no_permitido:
            elegido = None
            estado = "no-permitido-en-region"
            motivo = no_permitido
        elif elegido and sel.get("linea_base", True):
            estado = "recomendado"
            motivo = (f"{m.get('nombre') or elegido} ({m.get('licencia') or 'licencia sin dato'}) para el perfil "
                      f"{perfil}; calidad {sel.get('calidad_pp')} pp y {sel.get('tok_s')} tok/s medidos en este Mac.")
        elif elegido:
            # Sin línea base el perfil no eligió candidato: conserva el predeterminado vigente del producto.
            estado = "sin-línea-base"
            motivo = sel.get("motivo") or f"Sin línea base para el perfil {perfil}."
        else:
            estado = "sin-dato"
            motivo = sel.get("motivo") or f"Aún no hay medidas para el perfil {perfil}."
        perfiles[perfil] = {"descripcion": DESCRIPCIONES_PERFIL.get(perfil, {}), "estado": estado, "motivo": motivo,
                            "modelo": elegido, "nombre": m.get("nombre"), "licencia": m.get("licencia"),
                            "linea_base": bool(sel.get("linea_base", True)),
                            "tok_s": sel.get("tok_s"), "calidad_pp": sel.get("calidad_pp"),
                            "pico_ram_gib": sel.get("pico_ram_gib"), "mtp": sel.get("mtp"),
                            **({"aviso_licencia": aviso_region} if aviso_region else {})}
    return {"version": 1, "perfiles": perfiles}


def leer_con_senales() -> dict:
    """Compone señales, catálogo y radar desde cachés; no inicia consultas externas."""
    from . import catalogo_motores, novedades, senales
    guardado = leer()
    # Lo instalado puede haber cambiado desde que se hizo la lista.
    todos = [*(guardado.get("candidatos") or []), *(guardado.get("versiones_de_lo_instalado") or [])]
    if todos and all("puntuacion" in c and "nivel" in c for c in todos):   # las listas de antes no los traían
        nuevos, versiones = _repartir(todos, origen_modelo.lo_que_tengo())
        guardado = {**guardado, "candidatos": nuevos, "versiones_de_lo_instalado": versiones}
    resultado = senales.adjuntar(guardado)
    resultado["catalogo_motores"] = catalogo_motores.listar(novedades.leer_cache_motores())
    resultado["catalogo_version"] = catalogo_motores.VERSION_CATALOGO
    radar = leer_radar_loras_cache()
    if radar is not None:
        resultado["radar_loras"] = radar
    else:
        # Las versiones antiguas guardaban resultados de un refresco automático;
        # no se muestran como si el usuario hubiera pedido la consulta.
        resultado.pop("radar_loras", None)
    return resultado


def vieja(horas: float = 12) -> bool:
    return not os.path.exists(SALIDA) or not util.reciente(os.path.getmtime(SALIDA), horas * 3600)


def quizas_recalcular(*, ahora: float | None = None, lanzar=None) -> bool:
    """Para el vigilante: la primera lista y, desde entonces, una nueva cada 12 h, en un proceso aparte. No espera a que
    el Mac esté en reposo, porque no carga modelos. Sin red falla y se vuelve a intentar a los 15 minutos."""
    guardada = leer()
    otro_criterio = isinstance(guardada, dict) and bool(guardada) and guardada.get("criterio") != CRITERIO
    if not (otro_criterio or vieja()) or (rutas.aislado() and lanzar is None):
        return False
    ahora = ahora or time.time()
    intento = util.leer_json(INTENTO, {})
    if util.reciente((intento if isinstance(intento, dict) else {}).get("ts"), REINTENTO_S, ahora):
        return False
    util.guardar_json(INTENTO, {"ts": ahora})
    if lanzar is None:
        from . import indice_instalados
        indice_instalados.asegurar_recalculo()   # la lista aparta lo que ya hay: que lo sepa al día
    orden = [rutas.orden_propia("modelos-recomendar"), *([] if otro_criterio else ["--si-vieja"])]
    (lanzar or subprocess.Popen)(orden, start_new_session=True,
                                 stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                 cwd=rutas.cwd_seguro())
    return True
