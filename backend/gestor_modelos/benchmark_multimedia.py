"""Benchmarks por modalidad. Extensión de `benchmark-ejecutar` que NO cambia sus métricas de texto.

`benchmark-multimedia --json [--modalidad M] [--motor X] [--modelo Y] [--limite N]` (lectura):
- cada generación completada es una medida comparable; también las pruebas de embeddings y de decisión
  (`modelo-probar`) y las medidas estándar de `benchmark-multimedia ejecutar`;
- cada medida guarda sus condiciones: motor y versión, modelo (id, revisión o sha256, familia), componentes, LoRA
  con su peso, cuantización (por el nombre del archivo o del repo), resolución o duración, pasos, lote, carga (fría)
  y estado térmico;
- `clave_comparacion` es el sha256 de esas condiciones: solo se comparan medidas con la MISMA clave. `series` agrupa
  por clave, con su mediana, mínimo, máximo y número de medidas;
- las métricas de cada modalidad llevan unidad y sentido (`UNIDADES`). Lo que la fuente no mide va como null y su
  nombre en `sin_dato`: nunca se estima.

`benchmark-multimedia ejecutar --json-stdin` `{version_contrato, modalidad, modelo, repeticiones?, motor?,
motor_version?, pasos?, resolucion?, concurrencia?, confirmacion?}`: una medida estándar (semilla fija por
modalidad, `ESTANDAR`) de imagen, voz (TTS) o música. El motor y la versión instalada se eligen y se comprueban;
`pasos` y `resolucion` se aplican a la plantilla elegida y `concurrencia` encadena hasta cuatro generaciones a la
vez, cada una con su guardia de memoria. Sin `confirmacion`, prepara y devuelve la huella; con ella (y firma
`benchmark_multimedia.ejecutar`), lanza un trabajo `benchmark_multimedia`.

`benchmark-multimedia ab --json-stdin` `{version_contrato, modalidad, modelo, repeticiones?, motor?, motor_version?,
pasos?, resolucion?, confirmacion?}`: prueba A/B de MFLUX. La misma generación, con la pila estándar (A) y con
qlip-mlx (B), alternada y de una en una; cada lado queda como medida con su `aceleracion` en las condiciones. Sin
`confirmacion`, prepara y devuelve la huella; con ella (y firma `benchmark_multimedia.ejecutar`), lanza un trabajo
`benchmark_ab`. `benchmark-multimedia ab --json <job_id>` devuelve los dos lados y su comparación.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import statistics
import subprocess
import sys
import time

from . import rutas

VERSION_CONTRATO = 1
TIPO = "benchmark_multimedia"
MODALIDADES = ("imagen", "video", "musica", "audio_voz", "3d", "embeddings", "decision")
UNIDADES = {
    "segundos_por_imagen": {"unidad": "s", "mejor": "menor"}, "imagenes_por_s": {"unidad": "imágenes/s", "mejor": "mayor"},
    "segundos_por_paso": {"unidad": "s/paso", "mejor": "menor"}, "carga_s": {"unidad": "s", "mejor": "menor"},
    "total_s": {"unidad": "s", "mejor": "menor"}, "generacion_s": {"unidad": "s", "mejor": "menor"},
    "fotogramas_por_s": {"unidad": "fotogramas/s", "mejor": "mayor"},
    "segundos_por_segundo_de_video": {"unidad": "s/s", "mejor": "menor"},
    "rtf": {"unidad": "s de cálculo por s de audio", "mejor": "menor"},
    "veces_tiempo_real": {"unidad": "×", "mejor": "mayor"}, "latencia_s": {"unidad": "s", "mejor": "menor"},
    "duracion_audio_s": {"unidad": "s", "mejor": None}, "memoria_pico_gib": {"unidad": "GB", "mejor": "menor"},
    "artefacto_bytes": {"unidad": "bytes", "mejor": None}, "gaussianos": {"unidad": "gaussianos", "mejor": None},
    "elementos_por_s": {"unidad": "elementos/s", "mejor": "mayor"}, "tokens_por_s": {"unidad": "tokens/s", "mejor": "mayor"},
    "latencia_p50_ms": {"unidad": "ms", "mejor": "menor"}, "latencia_p95_ms": {"unidad": "ms", "mejor": "menor"},
    "acierto": {"unidad": "fracción", "mejor": "mayor"},
}
PRINCIPAL = {"imagen": "segundos_por_imagen", "video": "segundos_por_segundo_de_video", "musica": "rtf",
             "audio_voz": "rtf", "3d": "generacion_s", "embeddings": "elementos_por_s", "decision": "latencia_p50_ms"}
METRICAS = {
    "imagen": ("segundos_por_imagen", "imagenes_por_s", "segundos_por_paso", "carga_s", "total_s"),
    "video": ("segundos_por_segundo_de_video", "fotogramas_por_s", "segundos_por_paso", "carga_s", "total_s",
              "memoria_pico_gib"),
    "musica": ("rtf", "veces_tiempo_real", "duracion_audio_s", "latencia_s", "total_s", "memoria_pico_gib"),
    "audio_voz": ("rtf", "veces_tiempo_real", "duracion_audio_s", "latencia_s", "total_s", "memoria_pico_gib"),
    "3d": ("generacion_s", "carga_s", "total_s", "artefacto_bytes", "gaussianos", "memoria_pico_gib"),
    "embeddings": ("elementos_por_s", "tokens_por_s", "latencia_p50_ms", "latencia_p95_ms", "acierto"),
    "decision": ("latencia_p50_ms", "latencia_p95_ms", "acierto"),
}
_RE_CUANT = re.compile(r"(int8_convrot|mxfp4|mxfp8|nvfp4|fp8_e4m3fn|fp8_e5m2|fp8|bf16|fp16|fp32|int8|int4|"
                       r"q[2-8]_k(?:_[sml])?|q[2-8]_[01]|iq[1-4]_[a-z]+|q[2-8]|[2-8]bit|[2-8]-bit)", re.I)
ESTANDAR = {
    # Imagen: resolución fija por familia (la nativa) y los pasos por omisión de su plantilla; misma semilla siempre.
    "imagen": {"prompt": "a red apple on a wooden table, studio light, photography", "seed": 7},
    "audio_voz": {"prompt": "Esta es la frase de medida del gestor de modelos. Se repite siempre igual para que las "
                            "medidas se puedan comparar entre motores y versiones.", "seed": 7},
    "musica": {"prompt": "pop acústico, guitarra, voz femenina", "letra": "[verse]\nLa mañana llega despacio\n"
                                                                            "[chorus]\nCanta conmigo", "duracion": 20.0,
               "seed": 7},
    # Vídeo: texto a vídeo con la plantilla del modelo; los fotogramas y el
    # tamaño por omisión salen de sus reglas, no se inventan aquí.
    "video": {"prompt": "Un plano fijo de una manzana roja sobre una mesa de madera, luz de estudio, cine", "seed": 7},
}
RESOLUCION_FAMILIA = {"sd15": 512, "sdxl": 1024, "flux": 1024, "flux2": 1024}


def cuantizacion(*textos) -> str | None:
    for t in textos:
        m = _RE_CUANT.search(str(t or ""))
        if m:
            return m.group(1).lower().replace("-bit", "bit")
    return None


def _hardware() -> dict:
    """Chip, RAM y macOS de la máquina que mide; null si el perfil no se puede leer."""
    from . import hardware
    try:
        perfil = hardware.perfil()
    except Exception:   # noqa: BLE001
        perfil = {}
    return {clave: perfil.get(clave) for clave in ("chip", "ram_gib", "macos")}


def _num(v):
    return round(float(v), 4) if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def _div(a, b):
    a, b = _num(a), _num(b)
    return round(a / b, 4) if a is not None and b else None


def _metricas_generacion(modalidad: str, m: dict, salidas: list) -> dict:
    total, carga, gen = m.get("duracion_s"), m.get("carga_s"), m.get("generacion_s")
    if modalidad == "imagen":
        res = {"segundos_por_imagen": m.get("segundos_por_imagen"), "imagenes_por_s": m.get("imagenes_por_s"),
               "segundos_por_paso": m.get("segundos_por_paso"), "carga_s": carga, "total_s": total}
    elif modalidad == "video":
        res = {"segundos_por_segundo_de_video": m.get("segundos_por_segundo_de_video"),
               "fotogramas_por_s": _div(m.get("fotogramas"), gen), "segundos_por_paso": m.get("segundos_por_paso"),
               "carga_s": carga, "total_s": total, "memoria_pico_gib": m.get("memoria_pico_gib")}
    elif modalidad in ("musica", "audio_voz"):
        audio = m.get("duracion_audio_s")
        base = gen if _num(gen) else None   # sin tiempo de generación (ComfyUI no lo da en audio): null, no se estima
        res = {"rtf": _div(base, audio), "veces_tiempo_real": _div(audio, base), "duracion_audio_s": audio,
               "latencia_s": round((_num(m.get("arranque_s")) or 0) + (_num(carga) or 0), 3) if _num(carga) is not None
               else None, "total_s": total, "memoria_pico_gib": m.get("memoria_pico_gib")}
    else:   # 3d
        res = {"generacion_s": gen, "carga_s": carga, "total_s": total,
               "artefacto_bytes": next((s.get("bytes") for s in salidas or [] if str(s.get("ruta", "")).endswith(".ply")),
                                       m.get("bytes")),
               "gaussianos": m.get("gaussianos"), "memoria_pico_gib": m.get("memoria_pico_gib")}
    return {k: _num(v) for k, v in res.items()}


def _clave(c: dict) -> str:
    return "sha256:" + hashlib.sha256(json.dumps(c, sort_keys=True, ensure_ascii=False).encode()).hexdigest()[:32]


def _o_nada(leer_una, *ficha):
    """La medida de una ficha, o nada si está a medias o es de un formato que ya no se lee: las demás se enseñan igual."""
    try:
        return leer_una(*ficha)
    except (AttributeError, KeyError, TypeError, ValueError):
        return None


def _desde_generacion(t: dict) -> dict | None:
    meta = t.get("meta") or {}
    r, m = meta.get("receta") or {}, meta.get("metricas") or {}
    modalidad = r.get("tipo")
    if t.get("estado") != "completado" or meta.get("aplazado") or modalidad not in METRICAS or not m:
        return None
    p = r.get("parametros") or {}
    modelo = r.get("modelo") or {}
    componentes = sorted(str((v or {}).get("id") or "") for v in (r.get("componentes") or {}).values())
    loras = sorted([str(l.get("id")), _num(l.get("peso"))] for l in r.get("loras") or [] if isinstance(l, dict))
    condiciones = {
        "modalidad": modalidad, "modo": r.get("modo"), "motor": r.get("motor_id"), "motor_version": m.get("motor_version"),
        "plantilla": (r.get("plantilla") or {}).get("id"),
        "modelo": modelo.get("id") if modelo else None,
        "revision": (modelo or {}).get("revision") or (modelo or {}).get("sha256"),
        "familia": (modelo or {}).get("familia"), "componentes": componentes, "loras": loras,
        "cuantizacion": cuantizacion((modelo or {}).get("id"), *componentes),
        "resolucion": m.get("resolucion") or (f"{p['ancho']}x{p['alto']}" if p.get("ancho") and p.get("alto") else None),
        "duracion_s": _num(p.get("duracion")) if modalidad in ("musica",) else _num(m.get("duracion_clip_s")),
        "fotogramas": m.get("fotogramas"), "pasos": p.get("pasos") or m.get("pasos"), "lote": p.get("lote"),
        "gaussianos": p.get("gaussianos"), **_hardware(),
    }
    if r.get("aceleracion"):   # La aceleración es parte de las condiciones (prueba A/B de qlip-mlx)
        condiciones["aceleracion"] = r["aceleracion"]
    metricas = _metricas_generacion(modalidad, m, meta.get("salidas"))
    termico = m.get("estado_termico")
    return {"id": f"generacion:{t.get('id')}", "fecha": str(t.get("actualizado") or "")[:19].replace("T", " "),
            "modalidad": modalidad, "origen": "benchmark" if meta.get("benchmark_multimedia") else "generacion",
            "job_id": t.get("id"), "condiciones": condiciones,
            "cache": {"modelo_en_memoria": False, "carga_s": _num(m.get("carga_s"))},
            "estado_termico": termico, "metricas": metricas,
            "sin_dato": sorted(k for k in METRICAS[modalidad] if metricas.get(k) is None),
            "clave_comparacion": _clave(condiciones)}


def _desde_prueba(d: dict, i: int) -> dict | None:
    """`modelo-probar`: embeddings y decisión, de medidas.jsonl."""
    modalidad = d.get("tipo")
    if modalidad not in ("embeddings", "decision"):
        return None
    condiciones = {"modalidad": modalidad, "modo": d.get("accion"), "motor": d.get("motor"), "modelo": d.get("modelo"),
                   "fixture": d.get("fixture_version"), "casos": d.get("casos"), "lote": d.get("batch_size"),
                   "cuantizacion": cuantizacion(d.get("modelo")), **_hardware()}
    metricas = {"elementos_por_s": _num(d.get("textos_s")), "tokens_por_s": _num(d.get("tokens_s")),
                "latencia_p50_ms": _num(d.get("latencia_p50_ms")), "latencia_p95_ms": _num(d.get("latencia_p95_ms")),
                "acierto": _num(d.get("acierto"))}
    metricas = {k: v for k, v in metricas.items() if k in METRICAS[modalidad]}
    return {"id": f"prueba:{d.get('job_id') or i}", "fecha": str(d.get("fecha") or "")[:19], "modalidad": modalidad,
            "origen": "prueba_modelo", "job_id": d.get("job_id"), "condiciones": condiciones,
            "cache": {"modelo_en_memoria": None, "carga_s": None}, "estado_termico": d.get("estado_termico"),
            "metricas": metricas, "sin_dato": sorted(k for k, v in metricas.items() if v is None),
            "clave_comparacion": _clave(condiciones)}


def _series(medidas: list[dict]) -> list[dict]:
    grupos: dict[str, list[dict]] = {}
    for m in medidas:
        grupos.setdefault(m["clave_comparacion"], []).append(m)
    res = []
    for clave, ms in grupos.items():
        principal = PRINCIPAL[ms[0]["modalidad"]]
        valores = [x["metricas"].get(principal) for x in ms if x["metricas"].get(principal) is not None]
        res.append({"clave_comparacion": clave, "modalidad": ms[0]["modalidad"], "condiciones": ms[0]["condiciones"],
                    "metrica": principal, "unidad": UNIDADES[principal]["unidad"], "mejor": UNIDADES[principal]["mejor"],
                    "n": len(ms), "n_con_dato": len(valores),
                    "mediana": round(statistics.median(valores), 4) if valores else None,
                    "minimo": min(valores) if valores else None, "maximo": max(valores) if valores else None,
                    "ultima": max(x["fecha"] for x in ms), "medidas": [x["id"] for x in ms]})
    return sorted(res, key=lambda s: s["ultima"], reverse=True)


def leer(*, modalidad=None, motor=None, modelo=None, limite: int = 500, trabajos_mod=None) -> dict:
    from . import operaciones, trabajos
    tm = trabajos_mod or trabajos
    medidas = [x for x in (_o_nada(_desde_generacion, t) for t in tm.listar() if t.get("tipo") == "generar") if x]
    medidas += [x for x in (_o_nada(_desde_prueba, d, i) for i, d in enumerate(operaciones._jsonl(rutas.estado("medidas.jsonl"))))
                if x]
    if modalidad:
        medidas = [m for m in medidas if m["modalidad"] == modalidad]
    if motor:
        medidas = [m for m in medidas if m["condiciones"].get("motor") == motor]
    if modelo:
        medidas = [m for m in medidas if m["condiciones"].get("modelo") == modelo]
    medidas.sort(key=lambda m: m["fecha"], reverse=True)
    return {"version_contrato": VERSION_CONTRATO, "capturado": time.strftime("%F %T"), "unidades": UNIDADES,
            "metricas_por_modalidad": METRICAS, "principal": PRINCIPAL, "medidas": medidas[:limite],
            "series": _series(medidas), "truncado": len(medidas) > limite, "error": None}


def desde_argv(argv: list[str], **kw) -> dict:
    filtros, i = {}, 2
    while i < len(argv):
        if argv[i] not in ("--modalidad", "--motor", "--modelo", "--limite") or i + 1 >= len(argv):
            return _error("benchmark-multimedia --json [--modalidad M] [--motor X] [--modelo Y] [--limite N]")
        filtros[argv[i][2:]] = argv[i + 1]
        i += 2
    if filtros.get("modalidad") and filtros["modalidad"] not in MODALIDADES:
        return _error(f"modalidad: una de {', '.join(MODALIDADES)}")
    try:
        limite = int(filtros.pop("limite", 500))
    except ValueError:
        return _error("limite: un entero")
    if not 1 <= limite <= 2000:
        return _error("limite: de 1 a 2000")
    return leer(limite=limite, **filtros, **kw)


def _error(mensaje: str) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "capturado": time.strftime("%F %T"), "medidas": [], "series": [],
            "error": {"codigo": "entrada", "mensaje": mensaje}}


# ── Medida estándar ───────────────────────────────────────────────────────────────────────────────────────────
CAMPOS_MEDIDA = {"version_contrato", "modalidad", "modelo", "repeticiones", "motor", "motor_version",
                 "pasos", "resolucion", "concurrencia", "confirmacion"}
_ID_MOTOR = re.compile(r"[a-z0-9][a-z0-9._-]{0,39}\Z")
_RE_RESOLUCION = re.compile(r"(\d{3,4})x(\d{3,4})\Z")


def _lados(resolucion) -> tuple[int, int] | None:
    m = _RE_RESOLUCION.fullmatch(str(resolucion or ""))
    if not m:
        return None
    ancho, alto = int(m.group(1)), int(m.group(2))
    return (ancho, alto) if 256 <= ancho <= 2048 and 256 <= alto <= 2048 else None


def _peticion(modalidad: str, recurso: dict, opciones: dict | None = None) -> dict | None:
    from . import generar
    e = ESTANDAR.get(modalidad)
    if not e:
        return None
    opciones = opciones or {}
    if recurso.get("plantillas") is None:
        # `recursos()` no trae las plantillas de cada recurso (las añade `generar-recursos`); se calculan aquí
        # con la misma regla, para que la medida estándar y la prueba A/B encuentren la plantilla real.
        recurso = {**recurso, "plantillas": [f"{p['id']}@v{p['version']}" for p in generar.plantillas().values()
                                             if generar._modelo_sirve_para(recurso, p)]}
    referencias = [k for k in (recurso.get("plantillas") or []) if not re.search(
        r"img2img|inpaint|cover|clonacion|conversion|stt|upscale", k)]
    plantillas = generar.plantillas()
    elegidas = []
    for referencia in referencias:
        pid, ver = referencia.split("@v")
        pl = plantillas.get((pid, int(ver))) or {}
        if pl.get("tipo") != modalidad or pl.get("entradas_requeridas"):
            continue   # la medida estándar no lleva entradas (una plantilla de ControlNet no se mide así)
        if opciones.get("motor") and pl.get("motor") != opciones["motor"]:
            continue
        elegidas.append((pid, int(ver), pl))
    if not elegidas:
        return None
    pid, ver, pl = sorted(elegidas, key=lambda x: (x[0], x[1]))[0]
    base = {"version_contrato": 1, "tipo": pl.get("tipo"), "modo": pl.get("modo"), "motor_id": pl.get("motor"),
            "plantilla": {"id": pid, "version": int(ver)}, "prompt": e["prompt"], "negativo": ""}
    base["modelo"] = {"id": recurso["id"], **({"sha256": recurso["sha256"]} if recurso.get("sha256") else
                                              {"revision": recurso.get("revision")})}
    validos = set((pl.get("parametros") or {}))
    params = {"seed": e["seed"]}
    if modalidad == "imagen":
        lados = _lados(opciones.get("resolucion"))
        lado = RESOLUCION_FAMILIA.get(recurso.get("familia"), 1024)
        params.update(ancho=(lados or (lado, lado))[0], alto=(lados or (lado, lado))[1])
    if modalidad == "video":
        lados = _lados(opciones.get("resolucion"))
        if lados:
            params.update(ancho=lados[0], alto=lados[1])
    if modalidad == "musica":
        base["letra"] = e["letra"]
        params["duracion"] = e["duracion"]
    if opciones.get("pasos") is not None and "pasos" in validos:
        params["pasos"] = opciones["pasos"]
    base["parametros"] = {k: v for k, v in params.items() if k in validos}
    return base


def preparar(datos) -> dict:
    from . import generar, motores
    sal = {"version_contrato": VERSION_CONTRATO, "estado": "error", "peticion": None, "repeticiones": None,
           "efectos": [], "confirmacion": None, "error": None}
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - CAMPOS_MEDIDA:
        return {**sal, "error": {"codigo": "entrada", "mensaje": "campos: version_contrato, modalidad, modelo, "
                                                                 "repeticiones?, motor?, motor_version?, pasos?, "
                                                                 "resolucion?, concurrencia?, confirmacion?"}}
    modalidad, rep = datos.get("modalidad"), datos.get("repeticiones", 2)
    if modalidad not in ESTANDAR:
        return {**sal, "error": {"codigo": "modalidad", "mensaje": "medida estándar de imagen, vídeo, audio_voz (TTS) "
                                                                   "o música; 3D e imágenes con entrada se miden con "
                                                                   "sus generaciones"}}
    if isinstance(rep, bool) or not isinstance(rep, int) or not 1 <= rep <= 5:
        return {**sal, "error": {"codigo": "entrada", "mensaje": "repeticiones: de 1 a 5"}}
    opciones = {}
    motor = datos.get("motor")
    if motor is not None:
        if not _ID_MOTOR.fullmatch(str(motor)):
            return {**sal, "error": {"codigo": "entrada", "mensaje": "motor: identificador no válido"}}
        opciones["motor"] = str(motor)
    version = datos.get("motor_version")
    if version is not None:
        if not isinstance(version, str) or not version.strip() or len(version) > 80:
            return {**sal, "error": {"codigo": "entrada", "mensaje": "motor_version: texto de hasta 80 caracteres"}}
        if not opciones.get("motor"):
            return {**sal, "error": {"codigo": "entrada", "mensaje": "motor_version requiere motor"}}
        instalada = motores.version_instalada(opciones["motor"])
        if not instalada:
            return {**sal, "error": {"codigo": "motor", "mensaje": f"{opciones['motor']} no está instalado"}}
        if instalada != version:
            return {**sal, "error": {"codigo": "motor_version", "mensaje": f"la versión instalada es {instalada}"}}
        opciones["motor_version"] = version
    pasos = datos.get("pasos")
    if pasos is not None:
        if isinstance(pasos, bool) or not isinstance(pasos, int) or not 1 <= pasos <= 200:
            return {**sal, "error": {"codigo": "entrada", "mensaje": "pasos: entero de 1 a 200"}}
        opciones["pasos"] = pasos
    resolucion = datos.get("resolucion")
    if resolucion is not None:
        if _lados(resolucion) is None:
            return {**sal, "error": {"codigo": "entrada", "mensaje": "resolucion: «ancho x alto», de 256 a 2048"}}
        opciones["resolucion"] = resolucion
    concurrencia = datos.get("concurrencia", 1)
    if isinstance(concurrencia, bool) or not isinstance(concurrencia, int) or not 1 <= concurrencia <= 4:
        return {**sal, "error": {"codigo": "entrada", "mensaje": "concurrencia: entero de 1 a 4"}}
    opciones["concurrencia"] = concurrencia
    recurso = next((r for r in generar.recursos() if r.get("id") == datos.get("modelo")), None)
    peticion = _peticion(modalidad, recurso, opciones) if recurso else None
    if not peticion or peticion.get("tipo") != modalidad:
        return {**sal, "error": {"codigo": "modelo", "mensaje": "ese modelo no está instalado o no tiene una plantilla "
                                                                "de medida para esa modalidad y motor"}}
    try:
        generar.validar(peticion)
    except Exception as e:   # noqa: BLE001
        return {**sal, "error": {"codigo": "peticion", "mensaje": str(e)[:200]}}
    # `efectos` describe la generación que se lanza: si la plantilla elegida no
    # admite un parámetro pedido, se rechaza aquí y no se anuncia algo distinto
    # de lo que se aplicará después.
    aplicados = peticion.get("parametros") or {}
    if opciones.get("pasos") is not None and aplicados.get("pasos") != opciones["pasos"]:
        return {**sal, "error": {"codigo": "pasos", "mensaje": "pasos: la plantilla de ese modelo no los admite"}}
    if opciones.get("resolucion"):
        lados = _lados(opciones["resolucion"])
        if (aplicados.get("ancho"), aplicados.get("alto")) != lados:
            return {**sal, "error": {"codigo": "resolucion",
                                     "mensaje": "resolucion: la plantilla de ese modelo no la admite"}}
    h = "sha256:" + hashlib.sha256(json.dumps({"peticion": peticion, "repeticiones": rep, "opciones": opciones},
                                              sort_keys=True, ensure_ascii=False).encode()).hexdigest()
    sello = peticion["motor_id"] + (f" {opciones['motor_version']}" if opciones.get("motor_version") else "")
    parametros = []
    if "seed" in aplicados:
        parametros.append(f"semilla {aplicados['seed']}")
    if "pasos" in aplicados:
        parametros.append(f"{aplicados['pasos']} pasos")
    if "ancho" in aplicados and "alto" in aplicados:
        parametros.append(f"resolución {aplicados['ancho']}x{aplicados['alto']}")
    detalle = f" y {', '.join(parametros)}" if parametros else ""
    return {**sal, "estado": "preparado", "peticion": peticion, "repeticiones": rep, "opciones": opciones,
            "efectos": [f"{rep} generaciones de medida con {sello}{detalle}; "
                        f"hasta {concurrencia} a la vez, cada una espera memoria libre y no desplaza a nadie",
                        "las salidas quedan en generaciones como cualquier otra generación"],
            "confirmacion": {"requerida": True, "huella": h, "confirmado": False}}


def ejecutar(datos, *, lanzar=None, trabajos_mod=None) -> dict:
    from . import firmas, trabajos
    tm = trabajos_mod or trabajos
    prep = preparar({k: v for k, v in (datos or {}).items() if k != "confirmacion"} if isinstance(datos, dict) else datos)
    if prep["estado"] != "preparado" or not isinstance(datos, dict) or "confirmacion" not in datos:
        return prep
    conf = datos["confirmacion"]
    if not isinstance(conf, dict) or conf.get("confirmado") is not True or conf.get("huella") != prep["confirmacion"]["huella"]:
        return {**prep, "estado": "error", "error": {"codigo": "confirmacion", "mensaje": "hace falta la confirmación con la huella"}}
    if error := firmas.verificar(conf, accion="benchmark_multimedia.ejecutar", huella=prep["confirmacion"]["huella"]):
        return {**prep, "estado": "error", "error": error}
    t = tm.registrar(TIPO, {"peticion": prep["peticion"], "repeticiones": prep["repeticiones"],
                            "opciones": prep.get("opciones") or {},
                            "huella": prep["confirmacion"]["huella"], "fase": "aceptado", "hijos": []})
    (lanzar or _lanzar)(t["id"])
    return {**prep, "estado": "aceptado", "job_id": t["id"]}


def _lanzar(jid: str, bandera: str = "--job") -> None:
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) else []
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    env = {**os.environ, "PATH": rutas.PATH_COMPLETO,
           "PYTHONPATH": os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p)}
    subprocess.Popen([*lanzador, *rutas.orden_python("gestor_modelos.benchmark_multimedia", bandera, jid)],
                     cwd=rutas.cwd_seguro(), env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)


def ejecutar_trabajo(jid: str, *, trabajos_mod=None, generar_mod=None, dormir=time.sleep, plazo_s: float = 3 * 3600) -> dict:
    from . import generar, procesos, trabajos
    tm, g = trabajos_mod or trabajos, generar_mod or generar
    t = tm.leer(jid) or {}
    if t.get("tipo") != TIPO or t.get("estado") != "preparado":
        return {"job_id": jid, "estado": "ignorado"}
    pgid = os.getpgid(0)
    tm.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    meta = dict(t.get("meta") or {})
    concurrencia = int((meta.get("opciones") or {}).get("concurrencia") or 1)
    pendientes = int(meta["repeticiones"])
    lanzadas = 0
    activos: list[str] = []
    inicios: dict[str, float] = {}
    try:
        while pendientes > 0 or activos:
            while pendientes > 0 and len(activos) < concurrencia:
                lanzadas += 1
                tm.actualizar(jid, meta={**meta, "fase": "ejecutando",
                                         "paso": f"medida {lanzadas} de {meta['repeticiones']}"})
                sal = (g.iniciar(meta["peticion"], benchmark=True) if _admite_benchmark(g)
                       else g.iniciar(meta["peticion"]))
                if not sal.get("job_id"):
                    raise RuntimeError(
                        f"la generación de medida no se aceptó: {(sal.get('error') or {}).get('mensaje')}")
                meta["hijos"] = meta.get("hijos", []) + [sal["job_id"]]
                activos.append(sal["job_id"])
                inicios[sal["job_id"]] = time.time()
                pendientes -= 1
            siguiente: list[str] = []
            for hijo in activos:
                e = g.estado(hijo) or {}
                if e.get("estado") not in ("completado", "fallido", "cancelado"):
                    # reloj: lo que dura algo en marcha
                    if time.time() - inicios[hijo] > plazo_s:
                        raise RuntimeError("una generación de medida superó el plazo")
                    siguiente.append(hijo)
                    continue
                if e.get("estado") != "completado":
                    raise RuntimeError(f"la generación de medida {hijo} terminó {e.get('estado')}")
                if e.get("aplazado"):
                    meta.update(fase="completado", paso="aplazado", aplazado=e["aplazado"])
                    tm.actualizar(jid, estado="completado", meta=meta)
                    return {"job_id": jid, "estado": "completado"}
            if siguiente == activos:
                dormir(5)
            activos = siguiente
        meta.update(fase="completado", paso="completado")
        tm.actualizar(jid, estado="completado", meta=meta)
        return {"job_id": jid, "estado": "completado"}
    except Exception as e:   # noqa: BLE001
        meta.update(fase="fallido", paso="fallido", error={"codigo": "ejecucion", "mensaje": str(e)[:300]
                                                            if isinstance(e, RuntimeError) else type(e).__name__})
        tm.actualizar(jid, estado="fallido", meta=meta)
        return {"job_id": jid, "estado": "fallido"}


def _admite_benchmark(g) -> bool:
    import inspect
    try:
        return "benchmark" in inspect.signature(g.iniciar).parameters
    except (TypeError, ValueError):
        return False


def estado(job_id, *, trabajos_mod=None) -> dict | None:
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") not in (TIPO, TIPO_AB):
        return None
    meta = t.get("meta") or {}
    reg = t.get("estado")
    actual = {"preparado": "aceptado", "en_curso": "ejecutando"}.get(reg, reg)
    if reg == "en_curso" and not tm.vivo(t):
        actual = "fallido"
    return {"version_contrato": VERSION_CONTRATO, "job_id": t["id"], "tipo": t.get("tipo"), "estado": actual,
            "paso": meta.get("paso"), "progreso": None, "aplazado": meta.get("aplazado"), "vista_previa": None,
            "salidas": [], "hijos": meta.get("hijos") or [], "cancelable": False, "error": meta.get("error")}


def cancelar(job_id, *, trabajos_mod=None) -> dict | None:
    e = estado(job_id, trabajos_mod=trabajos_mod)
    return None if e is None else {**e, "error": {"codigo": "no_cancelable",
                                                  "mensaje": "cancela la generación hija en curso (sus job_id en hijos)"}}


# ── Prueba A/B de MFLUX: pila estándar frente a qlip-mlx ──────────────────────────────────────────────
TIPO_AB = "benchmark_ab"
LADOS_AB = {"a": "mflux-estandar", "b": "qlip-mlx"}


def preparar_ab(datos) -> dict:
    """Prepara la prueba A/B de MFLUX: la misma generación con la pila estándar (A) y con qlip-mlx (B)."""
    from . import generar, motor_mflux
    sal = {"version_contrato": VERSION_CONTRATO, "estado": "error", "peticion": None, "repeticiones": None,
           "lados": None, "efectos": [], "confirmacion": None, "error": None}
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - CAMPOS_MEDIDA:
        return {**sal, "error": {"codigo": "entrada", "mensaje": "campos: version_contrato, modalidad, modelo, "
                                                                 "repeticiones?, motor?, motor_version?, pasos?, "
                                                                 "resolucion?, confirmacion?"}}
    if datos.get("concurrencia", 1) != 1:
        return {**sal, "error": {"codigo": "entrada",
                                 "mensaje": "la prueba A/B se mide de una en una: sin concurrencia"}}
    if datos.get("motor") not in (None, "mflux"):
        return {**sal, "error": {"codigo": "motor", "mensaje": "la prueba A/B de qlip-mlx es de MFLUX"}}
    estado = motor_mflux.qlip_estado()
    if not estado["disponible"]:
        return {**sal, "error": {"codigo": "no_disponible",
                                 "mensaje": f"qlip-mlx no está disponible: {estado['motivo']}"}}
    prep = preparar({k: v for k, v in datos.items() if k != "confirmacion"})
    if prep["estado"] != "preparado":
        return {**sal, "error": prep["error"]}
    if prep["peticion"]["motor_id"] != "mflux":
        return {**sal, "error": {"codigo": "motor", "mensaje": "la medida estándar de ese modelo no es de MFLUX"}}
    lados = {lado: {**prep["peticion"], "aceleracion": acel} for lado, acel in LADOS_AB.items()}
    for peticion in lados.values():
        try:
            generar.validar(peticion)
        except Exception as e:   # noqa: BLE001
            return {**sal, "error": {"codigo": "peticion", "mensaje": str(e)[:200]}}
    rep = prep["repeticiones"]
    h = "sha256:" + hashlib.sha256(json.dumps({"lados": lados, "repeticiones": rep}, sort_keys=True,
                                              ensure_ascii=False).encode()).hexdigest()
    return {**sal, "estado": "preparado", "peticion": prep["peticion"], "repeticiones": rep, "lados": lados,
            "efectos": [f"{rep} generaciones con la pila estándar de MFLUX y {rep} con qlip-mlx, alternadas (A, B, "
                        "A, B…) y de una en una, con la misma semilla y los mismos parámetros",
                        "las salidas quedan en generaciones como cualquier otra generación; cada lado es una medida "
                        "con su aceleración en las condiciones"],
            "confirmacion": {"requerida": True, "huella": h, "confirmado": False}}


def ejecutar_ab(datos, *, lanzar=None, trabajos_mod=None) -> dict:
    from . import firmas, trabajos
    tm = trabajos_mod or trabajos
    prep = preparar_ab({k: v for k, v in (datos or {}).items() if k != "confirmacion"} if isinstance(datos, dict) else datos)
    if prep["estado"] != "preparado" or not isinstance(datos, dict) or "confirmacion" not in datos:
        return prep
    conf = datos["confirmacion"]
    if not isinstance(conf, dict) or conf.get("confirmado") is not True or conf.get("huella") != prep["confirmacion"]["huella"]:
        return {**prep, "estado": "error", "error": {"codigo": "confirmacion", "mensaje": "hace falta la confirmación con la huella"}}
    if error := firmas.verificar(conf, accion="benchmark_multimedia.ejecutar", huella=prep["confirmacion"]["huella"]):
        return {**prep, "estado": "error", "error": error}
    t = tm.registrar(TIPO_AB, {"peticion": prep["peticion"], "lados": prep["lados"],
                               "repeticiones": prep["repeticiones"], "huella": prep["confirmacion"]["huella"],
                               "fase": "aceptado", "hijos": []})
    (lanzar or _lanzar_ab)(t["id"])
    return {**prep, "estado": "aceptado", "job_id": t["id"]}


def _lanzar_ab(jid: str) -> None:
    _lanzar(jid, "--job-ab")


def ejecutar_trabajo_ab(jid: str, *, trabajos_mod=None, generar_mod=None, dormir=time.sleep,
                        plazo_s: float = 3 * 3600) -> dict:
    """Cuerpo del trabajo A/B: alterna una generación estándar (A) y una con qlip-mlx (B), de una en una, hasta
    completar las repeticiones de cada lado. Si una se aplaza, la prueba no vale y el trabajo queda aplazado."""
    from . import generar, procesos, trabajos
    tm, g = trabajos_mod or trabajos, generar_mod or generar
    t = tm.leer(jid) or {}
    if t.get("tipo") != TIPO_AB or t.get("estado") != "preparado":
        return {"job_id": jid, "estado": "ignorado"}
    pgid = os.getpgid(0)
    tm.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    meta = dict(t.get("meta") or {})
    rep = int(meta["repeticiones"])
    try:
        for numero in range(1, rep + 1):
            for lado, aceleracion in LADOS_AB.items():
                tm.actualizar(jid, meta={**meta, "fase": "ejecutando",
                                         "paso": f"{lado.upper()} {numero} de {rep} ({aceleracion})"})
                sal = (g.iniciar(meta["lados"][lado], benchmark=True) if _admite_benchmark(g)
                       else g.iniciar(meta["lados"][lado]))
                if not sal.get("job_id"):
                    raise RuntimeError(
                        f"la generación {lado.upper()} no se aceptó: {(sal.get('error') or {}).get('mensaje')}")
                hijo = sal["job_id"]
                meta["hijos"] = meta.get("hijos", []) + [hijo]
                inicio = time.time()
                while (e := g.estado(hijo) or {}).get("estado") not in ("completado", "fallido", "cancelado"):
                    if time.time() - inicio > plazo_s:
                        raise RuntimeError(f"la generación {lado.upper()} superó el plazo")
                    dormir(5)
                if e.get("estado") != "completado":
                    raise RuntimeError(f"la generación {lado.upper()} ({aceleracion}) terminó {e.get('estado')}: "
                                       f"{(e.get('error') or {}).get('mensaje')}")
                if e.get("aplazado"):
                    meta.update(fase="completado", paso="aplazado", aplazado=e["aplazado"])
                    tm.actualizar(jid, estado="completado", meta=meta)
                    return {"job_id": jid, "estado": "completado"}
        meta.update(fase="completado", paso="completado")
        tm.actualizar(jid, estado="completado", meta=meta)
        return {"job_id": jid, "estado": "completado"}
    except Exception as e:   # noqa: BLE001
        meta.update(fase="fallido", paso="fallido", error={"codigo": "ejecucion", "mensaje": str(e)[:300]
                                                            if isinstance(e, RuntimeError) else type(e).__name__})
        tm.actualizar(jid, estado="fallido", meta=meta)
        return {"job_id": jid, "estado": "fallido"}


def leer_ab(job_id, *, trabajos_mod=None) -> dict:
    """El resultado de una prueba A/B: los dos lados (A estándar, B qlip-mlx) y su comparación.

    Solo se comparan medidas con la misma clave de comparación; cada lado lleva la suya porque la aceleración
    forma parte de las condiciones. La métrica es la principal de la modalidad y el sentido de «mejor» el de
    `UNIDADES`. Sin las dos medianas no hay comparación: se dice qué falta, no se estima.
    """
    from . import trabajos
    tm = trabajos_mod or trabajos
    base = {"version_contrato": VERSION_CONTRATO, "job_id": str(job_id), "tipo": TIPO_AB, "estado": None,
            "modalidad": None, "metrica": None, "unidad": None, "mejor": None, "lados": None, "comparacion": None,
            "aplazado": None, "hijos": [], "error": None}
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") != TIPO_AB:
        return {**base, "error": {"codigo": "no_encontrado", "mensaje": "ese trabajo no es una prueba A/B"}}
    meta = t.get("meta") or {}
    modalidad = (meta.get("peticion") or {}).get("tipo")
    metrica = PRINCIPAL.get(modalidad)
    hijos = [tm.leer(i) or {} for i in meta.get("hijos") or []]
    medidas = [x for x in (_desde_generacion(h) for h in hijos) if x]
    lados = {}
    for lado, aceleracion in LADOS_AB.items():
        ms = [m for m in medidas if m["condiciones"].get("aceleracion") == aceleracion]
        valores = [m["metricas"].get(metrica) for m in ms if m["metricas"].get(metrica) is not None]
        lados[lado] = {"aceleracion": aceleracion, "n": len(ms), "n_con_dato": len(valores),
                       "mediana": round(statistics.median(valores), 4) if valores else None,
                       "minimo": min(valores) if valores else None, "maximo": max(valores) if valores else None,
                       "clave_comparacion": ms[0]["clave_comparacion"] if ms else None,
                       "medidas": [m["id"] for m in ms]}
    registro = t.get("estado")
    estado = {"preparado": "aceptado", "en_curso": "ejecutando"}.get(registro, registro)
    if registro == "en_curso" and not tm.vivo(t):
        estado = "fallido"
    comparacion = None
    a, b = lados["a"]["mediana"], lados["b"]["mediana"]
    if estado == "completado" and not meta.get("aplazado") and a and b:
        ratio = round(b / a, 4)
        menor = UNIDADES[metrica]["mejor"] == "menor"
        comparacion = {"ratio_b_sobre_a": ratio, "diferencia": round(b - a, 4), "mejora": ratio < 1 if menor else ratio > 1,
                       "criterio": f"{UNIDADES[metrica]['unidad']} por generación; {UNIDADES[metrica]['mejor']} es mejor",
                       "aviso": None if min(lados["a"]["n"], lados["b"]["n"]) >= 3 else
                       "menos de tres medidas por lado: repite la prueba antes de decidir"}
    return {**base, "estado": estado, "modalidad": modalidad, "metrica": metrica,
            "unidad": UNIDADES[metrica]["unidad"] if metrica else None,
            "mejor": UNIDADES[metrica]["mejor"] if metrica else None, "lados": lados, "comparacion": comparacion,
            "aplazado": meta.get("aplazado"), "hijos": meta.get("hijos") or [], "error": meta.get("error")}

if __name__ == "__main__":
    import argparse
    a = argparse.ArgumentParser()
    a.add_argument("--job")
    a.add_argument("--job-ab")
    args = a.parse_args()
    if args.job_ab:
        ejecutar_trabajo_ab(args.job_ab)
    elif args.job:
        ejecutar_trabajo(args.job)
    else:
        a.error("hace falta --job o --job-ab")
