"""Elección del modelo que mejora y traduce prompts.

Reglas de `elegir(operacion=…)`, de más a menos preferido:
1. Un modelo de la lista ya cargado y OCIOSO (`carga.servido`, sin peticiones en curso). Si está respondiendo al chat,
   no se encola ni se le quita la petición: la operación devuelve `ocupado`.
2. Un modelo de la lista instalado con pesos en disco que la guardia de memoria deja cargar, del más capaz al menos
   capaz. La app lo carga por el flujo firmado de `modelo`; este módulo nunca carga ni desaloja.
3. Plan de `planificar`: solo si no hay ningún modelo instalado que sirva para la operación. Descarga UNA vez, tras
   confirmación, el modelo con licencia abierta (Apache-2.0), revisión fijada y menos de 2 GiB. Para «mejorar» es
   siempre el 1,7B.

Capacidad: «mejorar» exige un modelo capaz (`CAPACES_MEJORAR`). Los 0,5B solo sirven para «traducir_ingles» y solo
cuando no hay otro. La lista es explícita: no se decide por el tamaño del nombre ni por la etiqueta de visión.
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import signal
import threading
import time

from . import cantidades, rutas, util
from .almacenamiento_config import raiz_modelos_troncal

VERSION_PLAN = 1
ARCHIVO_ESTADO = "prompt-modelo.json"
TAM_MAX_B2_GIB = 2.0
RAM_MIN_B2_MEJORAR_GIB = 16

# Modelos que sirven para prompts, con su rango (mayor = más capaz). Lista cerrada a propósito.
RANGO = {"qwen3.8-flash-next": 55, "ternary-bonsai-2.5-27b": 54, "hy4-flash": 50, "sensenova-loop-9b": 45, "inkling-2-mini": 40,
         "qwen3.5-0.8b": 30, "qwen3-1.7b-4bit": 25, "qwen2.5-0.5b-instruct-4bit": 20, "qwen2.5-0.5b-instruct": 10}
SOLO_TRADUCIR = frozenset({"qwen2.5-0.5b-instruct-4bit", "qwen2.5-0.5b-instruct"})

# Plan de `planificar`: licencia abierta, revisión (commit) fijada y comprobada en Hugging
# Face.
B2_CANDIDATOS = (
    {"ident": "qwen3-1.7b-4bit", "repo": "mlx-community/Qwen3-1.7B-4bit",
     "revision": "3b1b1768f8f8cf8351c712464f906e86c2b8269e", "tam_gib": 0.92, "licencia": "Apache-2.0",
     "ram_min_gib": RAM_MIN_B2_MEJORAR_GIB},
    {"ident": "qwen2.5-0.5b-instruct-4bit", "repo": "mlx-community/Qwen2.5-0.5B-Instruct-4bit",
     "revision": "a5339a4131f135d0fdc6a5c8b5bbed2753bbe0f3", "tam_gib": 0.27, "licencia": "Apache-2.0",
     "ram_min_gib": 0},
)
PATRONES_B2 = ["config.json", "model.safetensors", "model-*.safetensors", "model.safetensors.index.json", "tokenizer.json",
               "tokenizer_config.json", "vocab.json", "merges.txt", "added_tokens.json", "special_tokens_map.json"]


def raiz_ai() -> str | None:
    """Raíz de modelos vigente. Se lee al usarla, no al importar: un cambio de troncal no deja una constante
    obsoleta (los motores en marcha sí siguen con el disco anterior hasta reiniciarse)."""
    raiz = raiz_modelos_troncal()
    return str(raiz) if raiz else None


def cache_por_omision() -> str:
    """Caché de Hugging Face dentro de la raíz de modelos vigente; sin ella, una ruta que nadie puede crear."""
    raiz = raiz_ai()
    return str(Path(raiz) / "huggingface" / "hub") if raiz else "/dev/null/huggingface/hub"


def permitidos(operacion: str) -> list[str]:
    if operacion not in {"mejorar", "traducir_ingles", "diagnosticar"}:
        return []
    ids = [i for i in RANGO if operacion == "traducir_ingles" or i not in SOLO_TRADUCIR]
    return sorted(ids, key=lambda i: -RANGO[i])


def leer_estado(ruta: str | None = None) -> dict:
    d = util.leer_json(ruta or rutas.estado(ARCHIVO_ESTADO), {}) or {}
    return d if isinstance(d, dict) else {}


def guardar_estado(datos: dict, ruta: str | None = None) -> None:
    util.guardar_json(ruta or rutas.estado(ARCHIVO_ESTADO), datos, modo=0o600)


def _pesos_en_disco(spec: dict) -> bool:
    """Si los pesos que carga su motor están enteros en este Mac."""
    from . import actualizaciones
    return actualizaciones.pesos_en_disco(spec) == "correcto"


def _pesos_gib(spec: dict) -> float | None:
    v = spec.get("pesos_gib")
    return float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def _cabe(spec: dict, libre_gib: float | None) -> tuple[bool, str]:
    """La guardia de memoria: el peso más el andamiaje y el pico de generación deben caber en lo libre."""
    from . import memoria

    if libre_gib is None:
        return False, "no hay una medida de memoria disponible"
    est = memoria.estimado(spec)
    base = est.get("base_gib")
    if base is None:
        return False, "el catálogo no informa del tamaño del modelo"
    necesita = round(base + (est.get("pico_generacion_gib") or 0), 2)
    if libre_gib >= necesita:
        return True, f"cabe: necesita {cantidades.memoria(necesita)} y hay {cantidades.memoria(libre_gib)} libres"
    return False, f"no cabe: necesita {cantidades.memoria(necesita)} y hay {cantidades.memoria(libre_gib)} libres"


def elegir(*, operacion: str, catalogo: dict, vivos: list[dict], libre_gib: float | None,
           ram_gib: float, preferido: str | None = None, excluir=()) -> dict:
    """Decide el modelo sin cargar ni descargar nada. `vivos`: [{ident, puerto, en_vuelo}] de los servicios sanos."""
    orden = [i for i in permitidos(operacion) if i not in set(excluir)]
    alternativas = [i for i in orden if i != preferido]
    sin_modelo = {"origen": None, "ident": None, "puerto": None, "gib": None, "ocupado": False,
                  "requiere_carga": False, "accion_sugerida": None, "plan_descarga": None}
    ocupados = []
    motivos = []

    def instalado(ident):
        spec = (catalogo or {}).get(ident)
        if not isinstance(spec, dict) or not _pesos_en_disco(spec):
            return None
        cabe, motivo = _cabe(spec, libre_gib)
        if cabe:
            return {**sin_modelo, "origen": "instalado", "ident": ident, "gib": _pesos_gib(spec),
                    "motivo": motivo, "requiere_carga": True,
                    "accion_sugerida": {"accion": "cargar", "ident": ident}}
        motivos.append(f"{ident}: {motivo}")
        return None

    # La elección expresa del usuario prevalece sobre el ranking cuando sirve.
    if preferido in orden:
        for vivo in vivos or []:
            if vivo.get("ident") != preferido:
                continue
            if int(vivo.get("en_vuelo") or 0) > 0:
                ocupados.append(preferido)
                break
            return {**sin_modelo, "origen": "cargado", "ident": preferido, "puerto": vivo.get("puerto"),
                    "gib": _pesos_gib((catalogo or {}).get(preferido) or {}),
                    "motivo": "es el modelo elegido y ya está cargado y ocioso"}
        if preferido not in ocupados:
            elegido = instalado(preferido)
            if elegido:
                return elegido

    # 1. Cargado y ocioso, en el orden recomendado del catálogo.
    for ident in alternativas:
        for v in vivos or []:
            if v.get("ident") != ident:
                continue
            if int(v.get("en_vuelo") or 0) > 0:
                ocupados.append(ident)
                continue
            return {**sin_modelo, "origen": "cargado", "ident": ident, "puerto": v.get("puerto"),
                    "gib": _pesos_gib((catalogo or {}).get(ident) or {}),
                    "motivo": "ya está cargado y ocioso: no cuesta memoria extra"}
    # 2. Instalado que la guardia deja cargar (del más capaz al menos capaz).
    for ident in alternativas:
        if ident in ocupados:
            continue
        elegido = instalado(ident)
        if elegido:
            return elegido
    if ocupados:
        return {**sin_modelo, "ocupado": True,
                "motivo": f"el modelo está respondiendo al chat: {', '.join(ocupados)}"}
    if motivos:
        return {**sin_modelo, "motivo": "ningún modelo instalado cabe ahora (" + "; ".join(motivos) + ")"}
    # 3. Plan de `planificar`: ninguno instalado sirve para la operación.
    plan = plan_b2(ram_gib, operacion)
    if plan is None:
        return {**sin_modelo, "motivo": "no hay ningún modelo capaz instalado y la RAM no alcanza para descargar uno"}
    return {**sin_modelo, "motivo": "no hay ningún modelo instalado que sirva para esta operación",
            "plan_descarga": plan}


def plan_b2(ram_gib: float, operacion: str = "mejorar") -> dict | None:
    """El modelo que se descargaría con esta RAM y operación. La huella liga la confirmación a este plan exacto."""
    if operacion == "traducir_ingles":
        elegido = next((c for c in B2_CANDIDATOS if ram_gib >= c["ram_min_gib"]), B2_CANDIDATOS[-1])
    else:
        elegido = next((c for c in B2_CANDIDATOS if c["ident"] == "qwen3-1.7b-4bit"), None)
        if elegido is None or ram_gib < elegido["ram_min_gib"]:
            return None
    base = {"ident": elegido["ident"], "repo": elegido["repo"], "revision": elegido["revision"],
            "tam_gib": elegido["tam_gib"], "licencia": elegido["licencia"],
            "destino": "la caché de Hugging Face del disco de modelos",
            "patrones": PATRONES_B2, "version_plan": VERSION_PLAN}
    base["huella"] = hashlib.sha256(json.dumps(base, sort_keys=True).encode("utf-8")).hexdigest()
    return base


def confirmado_para(plan: dict, estado: dict) -> bool:
    """¿Ya confirmó el usuario ESTE plan y su descarga terminó bien? La confirmación se guarda solo tras una descarga
    correcta, así que un fallo obliga a confirmar de nuevo."""
    c = (estado or {}).get("confirmacion_descarga") or {}
    return c.get("huella") == plan.get("huella")


def _alta_real(plan: dict, snapshot: str, al_progreso=None) -> dict:
    """El alta del modelo con el flujo de descargas: mismos argumentos que `descargas._procesar` (formato MLX)."""
    from . import alta
    origen = {"fuente": "prompt-b2", "repo": plan["repo"], "commit": plan["revision"],
              "fecha": time.strftime("%F %T")}
    res = alta.dar_de_alta(plan["repo"], plan["revision"], snapshot, "mlx", {}, False, origen,
                           ident=plan["ident"],
                           al_progreso=(lambda *_: al_progreso("configurando") if al_progreso else None))
    return {"estado": "ok" if res.get("estado") == "ok" else "fallo", "detalle": res.get("detalle", ""),
            "ident": res.get("ident")}


def _dentro_de(raiz: str, ruta: str, *, estricto: bool = True) -> bool:
    """Contención después de resolver `..` y todos los enlaces simbólicos."""
    real_raiz = os.path.realpath(raiz)
    real_ruta = os.path.realpath(ruta)
    try:
        return os.path.commonpath((real_raiz, real_ruta)) == real_raiz and (not estricto or real_ruta != real_raiz)
    except ValueError:  # volúmenes o unidades distintos
        return False


def _descargar_real(plan: dict, cache: str, al_progreso=None) -> dict:
    """Usa el descargador real del gestor: su intérprete aislado ya incluye huggingface_hub."""
    from . import hf, rangos

    cancelacion = threading.Event()
    anterior = signal.getsignal(signal.SIGTERM)

    def terminar(_senal, _marco):
        cancelacion.set()

    signal.signal(signal.SIGTERM, terminar)
    try:
        def progreso(bytes_descargados, total):
            if al_progreso:
                al_progreso("descargando", bytes=bytes_descargados, total=total)
            return cancelacion.is_set()

        ruta = hf.descargar(plan["repo"], plan["revision"], plan["patrones"], cache_dir=cache,
                            al_progreso=progreso, total=round(plan["tam_gib"] * 1024**3), pausa=cancelacion)
        if cancelacion.is_set() or ruta == rangos.PAUSADO:
            return {"ok": False, "cancelado": True, "error": "descarga cancelada"}
        return {"ok": True, "ruta": ruta}
    except hf.Cancelado:
        return {"ok": False, "cancelado": True, "error": "descarga cancelada"}
    except Exception as exc:  # noqa: BLE001 — errores de transporte, sin propagarlos como rutas o secretos
        return {"ok": False, "error": type(exc).__name__}
    finally:
        signal.signal(signal.SIGTERM, anterior)


def descargar_b2(plan: dict, *, confirmado: bool, descargar=None, dar_alta=None,
                 cache_dir: str | None = None, ruta_estado: str | None = None, al_progreso=None) -> dict:
    """Descarga única del plan de `planificar` y su alta. Sin confirmación no hace nada. Devuelve
    estado y alta."""
    raiz = raiz_modelos_troncal()
    if raiz is None:
        # Sigue siendo `sin-nvme`: es el código del contrato que ya leen la app y `mejora_prompt`.
        return {"estado": "error", "error": {"codigo": "sin-nvme",
                                             "mensaje": rutas.descarga_sin_almacen()}}
    raiz_ai = str(raiz)
    cache = cache_dir or os.environ.get("HF_HUB_CACHE") or str(raiz / "huggingface" / "hub")
    # La caché elegida en `raices.json` vale entera; de la carpeta de modelos, solo una subcarpeta.
    if not (_dentro_de(raiz_ai, cache) or _dentro_de(rutas.HF_HUB, cache, estricto=False)):
        return {"estado": "error", "error": {"codigo": "destino",
                                             "mensaje": "la descarga solo va a la carpeta de modelos de Brida o a la caché elegida"}}
    if not confirmado:
        return {"estado": "requiere_confirmacion", "plan_descarga": plan}
    if al_progreso:
        al_progreso("descargando", bytes=0, total=round(plan["tam_gib"] * 1024**3))
    res = (descargar({"repo": plan["repo"], "revision": plan["revision"], "patrones": plan["patrones"],
                      "cache_dir": cache}) if descargar else _descargar_real(plan, cache, al_progreso))
    if res.get("cancelado"):
        return {"estado": "error", "error": {"codigo": "cancelado", "mensaje": "descarga cancelada"}}
    if not res.get("ok"):
        return {"estado": "error", "error": {"codigo": "descarga",
                                             "mensaje": res.get("error") or "descarga fallida"}}
    snapshot = res["ruta"]
    if not _dentro_de(cache, snapshot):
        return {"estado": "error", "error": {"codigo": "destino",
                                             "mensaje": "el descargador devolvió una ruta fuera de la caché"}}
    if al_progreso:
        al_progreso("configurando")
    try:
        alta = (dar_alta(plan, snapshot) if dar_alta else _alta_real(plan, snapshot, al_progreso))
    except Exception:  # noqa: BLE001 — un fallo del alta no invalida los pesos ya descargados
        return {"estado": "descargado-sin-alta", "ident": plan["ident"],
                "alta": {"estado": "error", "mensaje": "no se pudo dar de alta; puede reintentarse"}}
    ok = alta.get("estado") == "ok"
    if ok:
        estado = leer_estado(ruta_estado)
        estado["confirmacion_descarga"] = {"huella": plan["huella"], "fecha": time.strftime("%F %T")}
        guardar_estado(estado, ruta_estado)
    return {"estado": "descargado" if ok else "descargado-sin-alta", "ident": plan["ident"], "alta": alta}


def vivos_locales(catalogo: dict | None = None) -> list[dict]:
    """Modelos de la lista que contestan ahora, con el puerto donde lo hacen y sus peticiones en curso."""
    from . import carga
    if catalogo is None:
        from . import estado as _estado
        catalogo = _estado.catalogo()
    instancias, salida = None, []
    for ident in RANGO:
        if spec := (catalogo or {}).get(ident):
            instancias = carga.salud_instancias() if instancias is None else instancias
            ahora = carga.servido(ident, spec, instancias)
            if ahora["cargado"]:
                salida.append({"ident": ident, "puerto": ahora["puerto"], "en_vuelo": ahora["en_vuelo"]})
    return salida


def esta_ocioso(ident: str, catalogo: dict) -> bool:
    """Revalidación justo antes de enviar: sigue cargado y no responde a nadie."""
    from . import carga
    ahora = carga.servido(ident, catalogo.get(ident) or {})
    return ahora["cargado"] and not ahora["en_vuelo"]


def libre_gib_actual() -> float | None:
    """Memoria que la guardia da a una generación ahora (None si no hay medida)."""
    from . import memoria
    try:
        return memoria.disponible_para_generar().get("libre_gib")
    except Exception:  # noqa: BLE001 — sin medida no hay veredicto; la guardia decide al cargar
        return None
