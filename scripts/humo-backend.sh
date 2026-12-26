#!/bin/bash
# Batería de humo de contratos del backend para Brida (solo lectura). Ejecuta las órdenes de lectura que usa la app y
# comprueba cada una:
#   código de salida 0 · JSON válido · version_contrato 1 · error null
#   y las claves que la app decodifica (DTOs en App/Sources/GestorModelosCore/Contratos).
# Excepción: benchmark-ejecutar sin confirmación → exit 1 · error.codigo «confirmacion» · ningún trabajo lanzado.
# Civitai buscar con contenido_adultos false/true y ficha 16014/28907, HF buscar con apps [llama.cpp] + libreria gguf y
# ficha Inkling-2-Mini (arbol/derivados/local), motores-descubrir --json y novedades-x --json (categoria,
# por_categoria, estado, items), y benchmark-ejecutar sin confirmación (error.codigo «confirmacion», sin lanzar
# trabajo). NO ejecuta ninguna acción: nada de cargar, descargar, planificar, cuenta vincular/desvincular,
# motor-instalar, retención con cambios, abortar, --refrescar ni prometheus archivo/http on. Uso:
# ~/AI/gestor-modelos-app/scripts/humo-backend.sh Salida: tabla OK/AVISO/FALLO con tiempo de cada orden y resumen; exit
# 1 si algo falla (los AVISO no cuentan).

set -uo pipefail

MODELOS_CONTROL="${MODELOS_CONTROL:-$(cd "$(dirname "$0")/.." && pwd)/backend/bin/modelos-control}"

if [ ! -x "$MODELOS_CONTROL" ]; then
    echo "ERROR: modelos-control no encontrado o no ejecutable: $MODELOS_CONTROL" >&2
    exit 2
fi

python3 - "$MODELOS_CONTROL" <<'PY'
import json
import subprocess
import sys
import time
import unicodedata
from pathlib import Path

MODELOS = sys.argv[1]

# -------- entorno común --------
import os
def env_con_utf8():
    e = dict(os.environ)
    e["LC_ALL"] = "C.UTF-8"
    return e

def claves(obj):
    return set(obj) if isinstance(obj, dict) else set()

def falta(nombre, datos, claves_requeridas, etiqueta=""):
    faltan = [c for c in claves_requeridas if c not in claves(datos)]
    if faltan:
        return f"faltan claves: {', '.join(faltan)}" + (f" ({etiqueta})" if etiqueta else "")
    return None

def num(x):
    return isinstance(x, (int, float)) and not isinstance(x, bool)

# -------- ejecutores --------
def ejecutar(argv, stdin_json=None):
    inicio = time.time()
    entrada = json.dumps(stdin_json) if stdin_json is not None else None
    try:
        r = subprocess.run(
            [MODELOS] + argv,
            input=entrada, text=True, capture_output=True,
            env=env_con_utf8(),
            timeout=120,
        )
        dt_ms = int((time.time() - inicio) * 1000)
        texto = r.stdout or ""
        try:
            datos = json.loads(texto) if texto.strip() else None
        except json.JSONDecodeError:
            datos = None
        return {
            "exit": r.returncode,
            "ms": dt_ms,
            "datos": datos,
            "texto": texto,
            "error": r.stderr or "",
        }
    except subprocess.TimeoutExpired as e:
        return {"exit": None, "ms": int((time.time() - inicio) * 1000),
                "datos": None, "texto": "", "error": f"timeout: {e}"}
    except Exception as e:
        return {"exit": None, "ms": int((time.time() - inicio) * 1000),
                "datos": None, "texto": "", "error": str(e)}

# Cada entrada: (nombre, argv, stdin dict o None, validador(datos) -> str o None,
#                tipo de entorno: "envelope" / "legacy", notas)
def envoltura(datos):
    if datos is None:
        return "salida no es JSON válido"
    if not isinstance(datos, dict):
        return "la salida no es un objeto JSON"
    if datos.get("version_contrato") != 1:
        return f"version_contrato distinto de 1: {datos.get('version_contrato')!r}"
    if "error" not in claves(datos):
        return "falta la clave error"
    if datos["error"] is not None:
        return f"error no nulo: {datos['error']!r}"
    return None

class Aviso(str):
    """Resultado de un validador que no es un fallo del backend sino estado local legítimo (p. ej. nada medido o vinculado)."""


def legacy(datos):
    if datos is None:
        return "salida no es JSON válido"
    if not isinstance(datos, dict):
        return "la salida no es un objeto JSON"
    return None

def verificar_legacy_estado(datos):
    err = legacy(datos)
    if err: return err
    err = falta("", datos, ["wired_gib", "ram_total_gib", "modelos"])
    if err: return err
    if not num(datos.get("wired_gib")) or not num(datos.get("ram_total_gib")):
        return "wired_gib o ram_total_gib no es numérico"
    if not isinstance(datos.get("modelos"), list):
        return "modelos no es un array"
    for m in datos["modelos"]:
        if not isinstance(m, dict) or not isinstance(m.get("id"), str) or not isinstance(m.get("nombre"), str):
            return "modelo sin id/nombre"
    return None

def verificar_legacy_medidas(datos):
    err = legacy(datos)
    if err: return err
    if not datos:
        return Aviso("sin medidas registradas en esta máquina (estado local vacío, no es un fallo del backend)")
    modelos = list(datos.values())
    hoja_ok = False
    for modelo, por_motor in datos.items():
        if not isinstance(por_motor, dict) or not por_motor:
            return f"modelo {modelo} sin motores"
        for _motor, tipos in por_motor.items():
            if not isinstance(tipos, dict) or not tipos:
                return f"modelo {modelo}: motor sin tipos"
            for _tipo, hoja in tipos.items():
                if isinstance(hoja, dict) and isinstance(hoja.get("estado"), str):
                    hoja_ok = True
    if not hoja_ok:
        return "ninguna hoja con estado de texto"
    return None

def verificar_legacy_cuentas(datos):
    err = legacy(datos)
    if err: return err
    if datos == {}:
        return Aviso("ninguna cuenta vinculada en esta máquina (estado local vacío, no es un fallo del backend)")
    cuentas = [k for k in ("hf", "civitai") if k in datos]
    if not cuentas:
        return "faltan cuentas hf/civitai"
    for k in cuentas:
        c = datos.get(k)
        if c is None: continue
        if not isinstance(c, dict):
            return f"cuenta {k} no es un objeto"
        if not isinstance(c.get("vinculada"), bool):
            return f"cuenta {k} sin vinculada booleano"
    return None

def verificar_estado_app(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["capturado", "fuente", "wired_gib", "ram_total_gib", "modelos", "sueltos"])
    if err: return err
    if not num(datos.get("wired_gib")) or not num(datos.get("ram_total_gib")):
        return "wired_gib o ram_total_gib no es numérico"
    if not isinstance(datos.get("modelos"), list) or not datos["modelos"]:
        return "modelos no es un array no vacío"
    for m in datos["modelos"]:
        if not isinstance(m, dict) or not isinstance(m.get("id"), str) or not isinstance(m.get("nombre"), str):
            return "modelo sin id/nombre"
    if not isinstance(datos.get("sueltos"), list):
        return "sueltos no es un array"
    return None

def verificar_motores(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["capturado", "motores"])
    if err: return err
    if not isinstance(datos.get("motores"), list) or not datos["motores"]:
        return "motores no es un array no vacío"
    for m in datos["motores"]:
        if not isinstance(m, dict) or not isinstance(m.get("id"), str) or not isinstance(m.get("estado"), str):
            return "motor sin id/estado"
    return None

def verificar_harnesses(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["capturado", "instancias"])
    if err: return err
    if not isinstance(datos.get("instancias"), list):
        return "instancias no es un array"
    for i in datos["instancias"]:
        if not isinstance(i, dict) or not isinstance(i.get("id"), str):
            return "instancia sin id"
        if i.get("estado") not in ("activo", "inactivo", "desconocido"):
            return f"instancia {i.get('id')} con estado {i.get('estado')!r}"
    return None

def verificar_actividad(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["capturado", "eventos"])
    if err: return err
    if not isinstance(datos.get("eventos"), list):
        return "eventos no es un array"
    for e in datos["eventos"]:
        if not isinstance(e, dict) or not isinstance(e.get("id"), str) or not isinstance(e.get("fuente"), str):
            return "evento sin id/fuente"
    return None

def verificar_almacenamiento(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["estado", "carpetas", "huggingface", "modelos", "packs", "ollama", "huerfanos"])
    if err: return err
    for k in ("carpetas", "huggingface", "modelos", "packs", "ollama", "huerfanos"):
        if not isinstance(datos.get(k), list):
            return f"{k} no es un array"
    if not isinstance(datos.get("estado"), str) or not datos.get("estado"):
        return "estado no es un texto"
    return None

def verificar_uso(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["dias", "filas", "cache", "regresiones"])
    if err: return err
    if not num(datos.get("dias")):
        return "dias no es numérico"
    if not isinstance(datos.get("filas"), list):
        return "filas no es un array"
    for f in datos["filas"]:
        if not isinstance(f, dict) or not isinstance(f.get("modelo"), str) or not isinstance(f.get("motor"), str) \
                or not num(f.get("peticiones")):
            return f"fila sin modelo/motor/peticiones: {f!r}"
    if not isinstance(datos.get("cache"), list) or not isinstance(datos.get("regresiones"), list):
        return "cache/regresiones no es array"
    return None

def verificar_peticiones(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["peticiones"])
    if err: return err
    if not isinstance(datos.get("peticiones"), list):
        return "peticiones no es un array"
    for p in datos["peticiones"]:
        if not isinstance(p, dict) or not isinstance(p.get("id"), str):
            return "petición sin id"
        if p.get("fase") not in ("prefill", "generando", "cancelando"):
            return f"petición {p.get('id')} con fase {p.get('fase')!r}"
    return None

def verificar_retencion(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["por_defecto", "modelos"])
    if err: return err
    por_defecto = datos.get("por_defecto")
    if not isinstance(por_defecto, dict):
        return "por_defecto no es un objeto"
    err = falta("", por_defecto, ["gracia_s", "gracia_sin_envoltorio_s", "reposo_servicio_min"])
    if err: return f"por_defecto: {err}"
    for k in ("gracia_s", "gracia_sin_envoltorio_s", "reposo_servicio_min"):
        if not num(por_defecto.get(k)):
            return f"por_defecto.{k} no es numérico"
    if not isinstance(datos.get("modelos"), dict):
        return "modelos no es un objeto"
    return None

def verificar_buscar_semantico(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["modo", "resultados"])
    if err: return err
    if datos.get("modo") not in ("semantico", "texto"):
        return f"modo desconocido: {datos.get('modo')!r}"
    if not isinstance(datos.get("resultados"), list):
        return "resultados no es un array"
    for r in datos["resultados"]:
        if not isinstance(r, dict) or not isinstance(r.get("id"), str) or not isinstance(r.get("ambito"), str) \
                or not isinstance(r.get("titulo"), str):
            return "resultado sin id/ambito/titulo"
        if not num(r.get("puntuacion")):
            return f"resultado {r.get('id')} sin puntuacion numerica"
    if "aviso" in datos and datos["aviso"] is not None and not isinstance(datos["aviso"], str):
        return "aviso no es texto"
    return None

def verificar_explorar(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["capturado", "red", "lee_llavero", "estado", "items"])
    if err: return err
    if datos.get("estado") not in ("ok", "sin_resultados"):
        return f"estado de la búsqueda no esperado: {datos.get('estado')!r}"
    if not isinstance(datos.get("items"), list):
        return "items no es un array"
    for it in datos["items"]:
        if not isinstance(it, dict) or not isinstance(it.get("id"), str) or not it.get("id"):
            return "item sin id"
    return None

def verificar_prever_memoria(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["modelo", "evaluaciones"])
    if err: return err
    if datos.get("modelo") != "inkling-2-mini":
        return f"modelo distinto: {datos.get('modelo')!r}"
    if not isinstance(datos.get("evaluaciones"), list):
        return "evaluaciones no es un array"
    for e in datos["evaluaciones"]:
        if not isinstance(e, dict) or not isinstance(e.get("contexto"), int):
            return "evaluación sin contexto entero"
        if "veredicto" not in claves(e):
            return "evaluación sin clave veredicto"
    return None

# ── `explorar`, `motores`, `benchmark-ejecutar` y `motores-descubrir`
# ──────────────────────────────────────────────────────────── Contenido para adultos:
# false → ningún ítem nsfw y galería solo PG (nivel 1). true → se admiten nsfw; minor y
# por-persona-real+nsfw siguen fuera siempre (backend).
def _meta_receta(meta):
    if not isinstance(meta, dict): return False
    for c in ("prompt", "negativo", "sampler"):
        v = meta.get(c)
        if isinstance(v, str) and v.strip(): return True
    for c in ("seed", "pasos", "cfg"):
        v = meta.get(c)
        if v is not None and v != "": return True
    return False

def _galeria_ok(g, adultos, etq):
    if not isinstance(g, dict): return f"galería {etq} con elemento ilegible"
    if not isinstance(g.get("miniatura"), str) or not g["miniatura"]:
        return f"galería {etq} con muestra sin miniatura"
    if g.get("tipo") not in ("imagen", "video", None):
        return f"galería {etq} con tipo {g.get('tipo')!r}"
    if g.get("tipo") == "video" and not g.get("video"):
        return f"galería {etq}: vídeo sin vista previa"
    niv = g.get("nsfw_level")
    if niv is not None and (not isinstance(niv, int) or isinstance(niv, bool)):
        return f"galería {etq} con nsfw_level no entero: {niv!r}"
    if not adultos and niv is not None and niv != 1:
        return f"galería {etq} con nsfw_level {niv} en modo normal"
    if g.get("meta") is not None and not _meta_receta(g.get("meta")):
        return f"galería {etq} con meta sin campos con valor"
    return None

def verificar_cv_buscar(adultos):
    def v(datos):
        err = envoltura(datos)
        if err: return err
        err = falta("", datos, ["capturado", "red", "lee_llavero", "estado", "items"])
        if err: return err
        if datos.get("estado") not in ("ok", "sin_resultados"):
            return f"estado de la búsqueda no esperado: {datos.get('estado')!r}"
        if not isinstance(datos.get("items"), list) or not datos["items"]:
            return "items no es un array no vacío"
        for it in datos["items"]:
            etq = str(it.get("id")) if isinstance(it, dict) else "?"
            if not isinstance(it, dict) or not isinstance(it.get("id"), str) or not it["id"]:
                return "item sin id"
            # En modo normal no sale ítem marcado nsfw (el backend los excluye)
            if not adultos and it.get("nsfw") is True:
                return f"item {etq} con nsfw=true en modo normal"
            for i, g in enumerate(it.get("galeria") or []):
                err = _galeria_ok(g, adultos, f"item {etq} galería[{i}]")
                if err: return err
            for ver in (it.get("versiones") or []):
                if not isinstance(ver, dict): return f"item {etq}: versión con elemento ilegible"
                if not (ver.get("id") or ver.get("nombre")): return f"item {etq}: versión sin id ni nombre"
        return None
    return v

def verificar_cv_ficha(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["capturado", "red", "lee_llavero", "estado", "items"])
    if err: return err
    if datos.get("estado") != "ok":
        return f"estado de la ficha distinto de ok: {datos.get('estado')!r}"
    if not isinstance(datos.get("items"), list) or len(datos["items"]) != 1:
        return "ficha sin exactamente un item"
    it = datos["items"][0]
    if not isinstance(it, dict) or not isinstance(it.get("id"), str) or not it["id"]:
        return "ficha con item sin id"
    galeria = it.get("galeria") or []
    if not galeria:
        return "ficha sin galería"
    for g in galeria:
        err = _galeria_ok(g, False, "ficha galería")
        if err: return err
    meta_ok = any(_meta_receta(g.get("meta")) for g in galeria)
    if not meta_ok:
        return "ficha sin meta de receta en ninguna muestra"
    versiones = it.get("versiones") or []
    if not versiones:
        return "ficha sin versiones"
    for ver in versiones:
        if not isinstance(ver, dict): return "ficha: versión con elemento ilegible"
        if not (ver.get("id") or ver.get("nombre")): return "ficha: versión sin id ni nombre"
        for f in (ver.get("archivos") or []):
            if not isinstance(f, dict): return "ficha: archivo de versión con elemento ilegible"
            if not isinstance(f.get("nombre"), str) or not f["nombre"]: return "ficha: archivo de versión sin nombre"
    archivos = it.get("archivos") or []
    if not archivos:
        return "ficha sin archivos con rol"
    for f in archivos:
        if not isinstance(f, dict): return "ficha: archivo con elemento ilegible"
        if f.get("rol") not in ("principal", "draft", "mmproj", "auxiliar"):
            return f"ficha: archivo sin rol conocido: {f.get('rol')!r}"
        if not isinstance(f.get("nombre"), str) or not f["nombre"]: return "ficha: archivo sin nombre"
    return None

def verificar_hf_buscar_apps(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["capturado", "red", "lee_llavero", "estado", "items"])
    if err: return err
    if datos.get("estado") not in ("ok", "sin_resultados"):
        return f"estado de la búsqueda no esperado: {datos.get('estado')!r}"
    if not isinstance(datos.get("items"), list) or not datos["items"]:
        return "items no es un array no vacío"
    for it in datos["items"]:
        if not isinstance(it, dict) or not isinstance(it.get("id"), str) or not it["id"]:
            return "item sin id"
        if it.get("autor") is not None and not isinstance(it.get("autor"), str):
            return "item sin autor texto"
        if it.get("libreria") is not None and not isinstance(it.get("libreria"), str):
            return "item sin libreria texto"
        if it.get("creado") is not None and not isinstance(it.get("creado"), str):
            return "item con creado no texto"
    return None

def verificar_hf_ficha(datos):
    err = envoltura(datos)
    if err: return err
    err = falta("", datos, ["capturado", "red", "lee_llavero", "estado", "items"])
    if err: return err
    if datos.get("estado") != "ok":
        return f"estado de la ficha distinto de ok: {datos.get('estado')!r}"
    if not isinstance(datos.get("items"), list) or len(datos["items"]) != 1:
        return "ficha sin exactamente un item"
    it = datos["items"][0]
    if not isinstance(it, dict) or not isinstance(it.get("id"), str) or not it["id"]:
        return "ficha con item sin id"
    arbol = it.get("arbol") or []
    if not arbol:
        return "ficha sin arbol"
    for e in arbol:
        if not isinstance(e, dict) or not isinstance(e.get("ruta"), str) or not e["ruta"]:
            return "arbol con entrada ilegible"
        if e.get("tipo") not in ("file", "directory"):
            return f"arbol con tipo desconocido: {e.get('tipo')!r}"
        if e.get("bytes") is not None and not isinstance(e.get("bytes"), int):
            return "arbol con bytes no entero"
    if it.get("arbol_completo") is not None and not isinstance(it.get("arbol_completo"), bool):
        return "arbol_completo no es booleano"
    derivados = it.get("derivados") or []
    if not isinstance(derivados, list):
        return "derivados no es un array"
    for d in derivados:
        if not isinstance(d, dict) or not isinstance(d.get("repo"), str) or not d["repo"]:
            return "derivado con repo ilegible"
        if d.get("relacion") not in (None, "quantized", "finetune", "adapter", "merge"):
            return f"derivado con relacion desconocida: {d.get('relacion')!r}"
    local = it.get("local")
    if local is not None:
        if not isinstance(local, dict): return "local no es un objeto"
        if local.get("rol") not in ("principal", "draft", "auxiliar", "modelo"):
            return f"local con rol desconocido: {local.get('rol')!r}"
        if not isinstance(local.get("utilizable"), bool):
            return "local sin utilizable booleano"
    return None

def verificar_motores_descubrir(datos):
    err = envoltura(datos)
    if err: return err
    if datos.get("estado") not in ("ok", "error"):
        return f"estado no esperado: {datos.get('estado')!r}"
    err = falta("", datos, ["fuentes", "novedades", "por_categoria", "desde_cache"])
    if err: return err
    if not isinstance(datos.get("fuentes"), list):
        return "fuentes no es un array"
    if not isinstance(datos.get("novedades"), list):
        return "novedades no es un array"
    if not isinstance(datos.get("desde_cache"), bool):
        return "desde_cache no es booleano"
    por_cat = datos.get("por_categoria")
    if not isinstance(por_cat, dict):
        return "por_categoria no es un objeto"
    for k in ("motor_texto", "motor_imagen", "motor_audio", "motor_video", "cliente", "otro"):
        if k not in por_cat or not isinstance(por_cat[k], int) or isinstance(por_cat[k], bool):
            return f"por_categoria.{k} ausente o no entero"
    total = sum(por_cat.values())
    if total != len(datos["novedades"]):
        return f"por_categoria suma {total} pero hay {len(datos['novedades'])} novedades"
    for n in datos["novedades"]:
        if not isinstance(n, dict): return "novedad ilegible"
        if n.get("categoria") not in ("motor_texto", "motor_imagen", "motor_audio", "motor_video", "cliente", "otro"):
            return f"novedad con categoria desconocida: {n.get('categoria')!r}"
        if n.get("categoria_motivo") is not None and not isinstance(n.get("categoria_motivo"), str):
            return "novedad con categoria_motivo no texto"
    return None

def verificar_novedades_x(datos):
    err = envoltura(datos)
    if err: return err
    if not isinstance(datos.get("estado"), str) or not datos["estado"]:
        return "estado no es texto"
    err = falta("", datos, ["canal", "items", "errores", "recogiendo"])
    if err: return err
    if not isinstance(datos.get("canal"), dict):
        return "canal no es un objeto"
    if not isinstance(datos.get("items"), list):
        return "items no es un array"
    if not isinstance(datos.get("errores"), list):
        return "errores no es un array"
    if not isinstance(datos.get("recogiendo"), bool):
        return "recogiendo no es booleano"
    items = datos["items"]
    for it in items:
        if not isinstance(it, dict): return "item ilegible"
        if it.get("tipo") not in ("modelo", "motor", None): return f"item con tipo desconocido: {it.get('tipo')!r}"
        if it.get("enlace") is not None and not isinstance(it.get("enlace"), str): return "item con enlace ilegible"
    return None

def verificar_benchmark(datos):
    # Sin confirmación, error.codigo «confirmacion» y ningún trabajo lanzado.
    if datos is None: return "salida no es JSON válido"
    if not isinstance(datos, dict): return "la salida no es un objeto JSON"
    if datos.get("version_contrato") != 1:
        return f"version_contrato distinto de 1: {datos.get('version_contrato')!r}"
    if datos.get("job_id") is not None:
        return "job_id poblado sin confirmación"
    if datos.get("estado") == "aceptado":
        return "estado «aceptado» sin confirmación"
    e = datos.get("error")
    if not isinstance(e, dict) or e.get("codigo") != "confirmacion":
        return f"error.codigo esperado «confirmacion», habido: {e!r}"
    return None

# -------- entrada de cada orden (exactamente como la invoca la app) --------
ENTRADA_HF = {
    "version_contrato": 1, "proveedor": "hf", "operacion": "buscar",
    "consulta": "qwen", "cursor": None, "limite": 5,
    "referencia": {"repo": None, "revision": None, "ruta": None, "modelo_id": None,
                   "version_id": None, "file_id": None, "sha256": None},
    "filtros_hf": {"sort": "likes", "direction": -1},
    "filtros_civitai": {},
}
ENTRADA_CIVITAI = {
    "version_contrato": 1, "proveedor": "civitai", "operacion": "buscar",
    "consulta": "", "cursor": None, "limite": 5,
    "referencia": {"repo": None, "revision": None, "ruta": None, "modelo_id": None,
                   "version_id": None, "file_id": None, "sha256": None},
    "filtros_hf": {},
    "filtros_civitai": {},
}
ENTRADA_SEMANTICO = {
    "version_contrato": 1, "consulta": "inkling",
    "ambitos": ["catalogo", "inventario", "recomendaciones"], "limite": 5,
}
ENTRADA_PREVER = {
    "version_contrato": 1, "modelo": "inkling-2-mini",
    "motor": None, "contextos": [4096, 131072],
}

# `explorar`, `motores`, `benchmark-ejecutar` y `motores-descubrir` (solo
# lectura; sin --refrescar).
ENTRADA_CIVITAI_ADULTOS_FALSO = {
    "version_contrato": 1, "proveedor": "civitai", "operacion": "buscar",
    "consulta": "anime", "cursor": None, "limite": 5,
    "referencia": {"repo": None, "revision": None, "ruta": None, "modelo_id": None,
                   "version_id": None, "file_id": None, "sha256": None},
    "filtros_hf": {},
    "filtros_civitai": {"contenido_adultos": False},
}
ENTRADA_CIVITAI_ADULTOS_VERDADERO = {
    "version_contrato": 1, "proveedor": "civitai", "operacion": "buscar",
    "consulta": "anime", "cursor": None, "limite": 5,
    "referencia": {"repo": None, "revision": None, "ruta": None, "modelo_id": None,
                   "version_id": None, "file_id": None, "sha256": None},
    "filtros_hf": {},
    "filtros_civitai": {"contenido_adultos": True},
}
ENTRADA_CIVITAI_FICHA = {
    "version_contrato": 1, "proveedor": "civitai", "operacion": "ficha",
    "consulta": "", "cursor": None, "limite": 1,
    "referencia": {"repo": None, "revision": None, "ruta": None, "modelo_id": 16014,
                   "version_id": 28907, "file_id": None, "sha256": None},
    "filtros_hf": {},
    "filtros_civitai": {},
}
ENTRADA_HF_APPS = {
    "version_contrato": 1, "proveedor": "hf", "operacion": "buscar",
    "consulta": "qwen", "cursor": None, "limite": 5,
    "referencia": {"repo": None, "revision": None, "ruta": None, "modelo_id": None,
                   "version_id": None, "file_id": None, "sha256": None},
    "filtros_hf": {"libreria": "gguf", "apps": ["llama.cpp"]},
    "filtros_civitai": {},
}
ENTRADA_HF_FICHA_INKLING = {
    "version_contrato": 1, "proveedor": "hf", "operacion": "ficha",
    "consulta": "", "cursor": None, "limite": 1,
    "referencia": {"repo": "Youssofal/Inkling-2-Mini-MTPLX-Optimized-Quality", "revision": None,
                   "ruta": None, "modelo_id": None, "version_id": None, "file_id": None, "sha256": None},
    "filtros_hf": {},
    "filtros_civitai": {},
}
ENTRADA_BENCHMARK = {
    "version_contrato": 1, "modelo_id": "inkling-2-mini", "motor": "mtplx", "medidas": ["memoria"],
}

# (nombre, argv, stdin, validador, sobre, nota)
CASOS = [
    ("estado",                 ["estado"],                     None,           verificar_legacy_estado,  "legacy", "formato de menú, sin sobre de contrato"),
    ("estado-app --json",      ["estado-app", "--json"],       None,           verificar_estado_app,    "envelope", "B1"),
    ("medidas --json",         ["medidas", "--json"],          None,           verificar_legacy_medidas, "legacy", "sin sobre; mapa modelo→motor→tipo"),
    ("motores --json",        ["motores", "--json"],           None,           verificar_motores,       "envelope", "B6"),
    ("harnesses --json",       ["harnesses", "--json"],        None,           verificar_harnesses,     "envelope", "B6"),
    ("actividad --json",       ["actividad", "--json"],        None,           verificar_actividad,     "envelope", "B6"),
    ("cuentas",                 ["cuentas"],                    None,           verificar_legacy_cuentas, "legacy", "sin sobre; hf/civitai sin claves"),
    ("almacenamiento --json", ["almacenamiento", "--json"],    None,           verificar_almacenamiento, "envelope", "solo lectura"),
    ("uso --json",             ["uso", "--json"],              None,           verificar_uso,           "envelope", "B12"),
    ("peticiones",             ["peticiones"],                 None,           verificar_peticiones,    "envelope", "B12"),
    ("retencion --json",       ["retencion", "--json"],        None,           verificar_retencion,     "envelope", "solo lectura"),
    ("buscar-semantico --json-stdin", ["buscar-semantico", "--json-stdin"], ENTRADA_SEMANTICO, verificar_buscar_semantico, "envelope", "B11"),
    ("explorar (HF)",          ["explorar", "--json-stdin"],   ENTRADA_HF,      verificar_explorar,      "envelope", "búsqueda pequeña qwen/5"),
    ("explorar (Civitai)",     ["explorar", "--json-stdin"],   ENTRADA_CIVITAI, verificar_explorar,      "envelope", "búsqueda pequeña, sin consulta (el backend exige cursor para Civitai con texto)"),
    ("prever-memoria --json-stdin", ["prever-memoria", "--json-stdin"], ENTRADA_PREVER, verificar_prever_memoria, "envelope", "inkling-2-mini"),
    # `explorar`, `motores`, `benchmark-ejecutar` y `motores-descubrir` (`explorar`
    # civitai-HF, `motores-descubrir` novedades, `benchmark-ejecutar` benchmark sin
    # confirmación)
    ("explorar (Civitai buscar, adultos=false)", ["explorar", "--json-stdin"], ENTRADA_CIVITAI_ADULTOS_FALSO, verificar_cv_buscar(False), "envelope", "B13: sin adultos, sin ítem nsfw ni muestras PG-13"),
    ("explorar (Civitai buscar, adultos=true)",  ["explorar", "--json-stdin"], ENTRADA_CIVITAI_ADULTOS_VERDADERO, verificar_cv_buscar(True),  "envelope", "B13: admitido nsfw; minor y poi+nsfw siguen fuera"),
    ("explorar (Civitai ficha 16014/28907)", ["explorar", "--json-stdin"], ENTRADA_CIVITAI_FICHA, verificar_cv_ficha, "envelope", "B13: galería con meta, versiones, archivos con rol"),
    ("explorar (HF apps llama.cpp + libreria gguf)", ["explorar", "--json-stdin"], ENTRADA_HF_APPS, verificar_hf_buscar_apps, "envelope", "B14: autor/libreria/creado por ítem"),
    ("explorar (HF ficha Inkling-2-Mini)", ["explorar", "--json-stdin"], ENTRADA_HF_FICHA_INKLING, verificar_hf_ficha, "envelope", "B14: arbol, derivados, local"),
    ("motores-descubrir --json", ["motores-descubrir", "--json"], None, verificar_motores_descubrir, "envelope", "B17: categoria, por_categoria, desde_cache"),
    ("novedades-x --json", ["novedades-x", "--json"], None, verificar_novedades_x, "envelope", "B17: estado, items, canal, recogiendo"),
    ("benchmark-ejecutar (sin confirmación)", ["benchmark-ejecutar", "--json-stdin"], ENTRADA_BENCHMARK, verificar_benchmark, "envelope", "B16: error.codigo «confirmacion», sin trabajo", {"exit": 1, "codigo": "confirmacion"}),
]

# El humo no lanza ningún trabajo; se registra el dir de trabajos antes/después del caso benchmark.
TRABAJOS_DIR = os.path.expanduser("~/.local/state/modelos-motores/trabajos")

def snapshot_trabajos():
    try:
        return sorted(os.listdir(TRABAJOS_DIR))
    except OSError:
        return None

# La entrada de cada orden se pasa exactamente igual que la app (JSON plano).
resultados = []
fallos = 0
for nombre, argv, entrada_stdin, validador, tipo, nota, *resto in CASOS:
    esperado = resto[0] if resto else None
    previo = snapshot_trabajos() if esperado else None
    salida = ejecutar(argv, entrada_stdin)
    verificacion = None
    exito = True
    aviso = False
    if salida["exit"] is None:
        verificacion = f"no se pudo ejecutar: {salida['error'][:120]}"
        exito = False
    elif esperado and salida["exit"] == esperado["exit"]:
        codigo = ((salida["datos"] or {}).get("error") or {}).get("codigo") if isinstance(salida["datos"], dict) else None
        if codigo != esperado["codigo"]:
            verificacion = f"código de salida {salida['exit']} con error.codigo «{codigo}» (esperado «{esperado['codigo']}»)"
            exito = False
        elif isinstance(salida["datos"], dict):
            err = validador(salida["datos"])
            if err:
                verificacion = err
                if isinstance(err, Aviso): aviso = True
                else: exito = False
    elif salida["exit"] != 0:
        verificacion = f"código de salida {salida['exit']}"
        exito = False
    elif not isinstance(salida["datos"], dict):
        verificacion = "salida no es JSON válido"
        exito = False
    else:
        err = validador(salida["datos"])
        if err:
            verificacion = err
            if isinstance(err, Aviso): aviso = True
            else: exito = False
    if esperado and previo is not None and snapshot_trabajos() != previo:
        verificacion = "trabajo lanzado sin confirmación"
        exito = False
    # imprimir detalles útiles en fallo
    if not exito:
        fallos += 1
    duracion = salida["ms"]
    # estado corto del error (solo código, sin secretos)
    if not exito and salida["datos"] is not None and isinstance(salida["datos"], dict):
        e = salida["datos"].get("error")
        if isinstance(e, dict) and e.get("codigo"):
            extra = f" (codigo habido: {e.get('codigo')})"
        else:
            extra = ""
    else:
        extra = ""
    estado_txt = ("AVISO" if aviso else "OK") if exito else "FALLO"
    metodo = "env" if tipo == "envelope" else "legacy"
    detalle = verificacion or ""
    resultados.append({
        "nombre": nombre,
        "estado": estado_txt,
        "metodo": metodo,
        "ms": duracion,
        "detalle": detalle + extra,
        "nota": nota,
    })

# salida
print()
print("=" * 96)
print("T65+T76 · batería de humo de contratos del backend — Brida (solo lectura)")
print(f"backend: {MODELOS}")
print(f"ordenes: {len(resultados)}")
print("=" * 96)
print(f"{'ORDEN':<36} {'TIPO':<7} {'TIEMPO':>9}  {'ESTADO':<7}  DETALLE")
print("-" * 96)
for r in resultados:
    t = f"{r['ms']/1000:6.2f}s" if r["ms"] >= 1000 else f"{r['ms']:6d} ms"
    print(f"{r['nombre']:<36} {r['metodo']:<7} {t:>9}  {r['estado']:<7}  {r['detalle']}")
print("=" * 96)
ok = sum(1 for r in resultados if r["estado"] == "OK")
avisos = sum(1 for r in resultados if r["estado"] == "AVISO")
fallas = sum(1 for r in resultados if r["estado"] == "FALLO")
total_ms = sum(r["ms"] for r in resultados)
print(f"Resultado: {ok} OK / {avisos} AVISO / {fallas} FALLO · {total_ms/1000:.1f}s de espera")
for r in resultados:
    if r["estado"] != "OK" and r["nota"]:
        print(f"   nota ({r['nombre']}): {r['nota']}")
print()
print("Reglas: exit 0 + JSON válido + version_contrato 1 + error null + claves del DTO (legacy sin sobre: keys sin sobre).")
print("Excepción: benchmark sin confirmación — exit 1 + error.codigo «confirmacion» + ningún trabajo lanzado; el resto siguen la regla anterior.")
print("AVISO = estado local legítimo (nada medido, nada vinculado): se indica el motivo y no cuenta como fallo ni cambia el veredicto.")
print("Solo órdenes de lectura; ninguna acción se ejecutó. Los fallos indicados son informativos.")
print("=" * 96)
print(f"VEREDICTO: {'OK' if fallas == 0 else 'FALLO'}")
sys.exit(0 if fallas == 0 else 1)
PY
