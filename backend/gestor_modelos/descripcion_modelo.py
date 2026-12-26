"""Descripción local de un modelo basada en fragmentos verificables de su ficha."""
from __future__ import annotations

import json
import os

from . import descripcion_local, idioma, mejora_prompt_cache as _cache, texto_ajeno
from . import rutas
from .almacenamiento_config import nombre_visible

VERSION_CONTRATO = 1
VERSION_PLANTILLA = 2
# Misma cota que `_saneo_card` de explorar.py (2 MiB): la Swift envía el README completo y cada campo se recorta
# después en `_fuentes`; rechazar antes de recortar hacía fallar siempre las fichas grandes.
MAX_ENTRADA = 2 * 1024 * 1024
MAX_AFIRMACIONES = 5
# Inkling razona ~1500 tokens antes de contestar: con menos presupuesto la respuesta sale cortada y se pierde.
MAX_TOKENS_RESPUESTA = 6144
NOMBRE_CACHE = "descripciones-modelos.sqlite"
# Campos que se copian de la ficha tal cual (no los genera el modelo): no entran en la clave y se superponen al acierto.
CAMPOS_DIRECTOS = ("arquitectura", "licencia", "memoria")


def _ruta_cache() -> str:
    """Caché de descripciones en la carpeta de cachés del proyecto, dentro del volumen de modelos.

    Una caché no es estado: `rutas.estado()` sigue la raíz «estado» de `raices.json` (que hoy puede fijar el HOME
    del disco interno) y ahí no se escribe nada. La raíz sale de `rutas.NVME` —el volumen elegido— con la misma
    convención que el resto de cachés del proyecto (`imagenes_similares.raiz_cache`). En modo prueba vive en el
    sandbox, que ya está dentro del volumen.
    """
    if rutas.PRUEBA:
        return os.path.join(rutas.PRUEBA, "cache", NOMBRE_CACHE)
    return os.path.join(rutas.NVME, "cache", NOMBRE_CACHE)


def _destino_en_volumen(ruta: str) -> bool:
    """La caché solo se abre dentro de la biblioteca elegida, que puede estar en el disco interno."""
    return bool(rutas.PRUEBA) or rutas.dentro_nvme(ruta)  # el sandbox de pruebas ya está validado


def _cache_descripciones():
    return _cache.CacheMejoras(ruta=_ruta_cache())


def _texto(valor, limite: int) -> str | None:
    if not isinstance(valor, str):
        return None
    valor = " ".join(valor.split())
    return valor[:limite] if valor else None


def _fuentes(tarjeta: dict) -> dict[str, str]:
    campos = {
        "descripcion": ("descripcion", "descripcion_civitai", "model_card_markdown", "model_card"),
        "arquitectura": ("arquitectura", "gguf_architecture", "architecture", "library_name", "libreria"),
        "uso": ("uso_real", "uso", "tarea", "pipeline_tag", "modalidad"),
        "fortalezas": ("fortalezas", "puntos_fuertes"),
        "limites": ("limites", "limitaciones"),
    }
    resultado = {}
    for destino, claves in campos.items():
        for clave in claves:
            valor = _texto(tarjeta.get(clave), 24000)
            if valor:
                resultado[destino] = valor
                break
    return resultado


def _directo(tarjeta: dict, *claves: str, limite: int = 300) -> str | None:
    for clave in claves:
        valor = _texto(tarjeta.get(clave), limite)
        if valor:
            return valor
    return None


def _sobre(estado: str, *, ident: str | None = None, descripcion: dict | None = None,
           mensaje: str | None = None, cache_acierto: bool = False, local: dict | None = None) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "operacion": "describir_modelo", "estado": estado,
            "id": ident, "descripcion": descripcion or {"resumen": None, "uso": None,
            "puntos_fuertes": [], "limites": [], "arquitectura": None, "licencia": None, "memoria": None},
            "bases": (local or {}).get("bases", []), "piezas": (local or {}).get("piezas", []),
            "mensaje": mensaje, "cache": {"acierto": cache_acierto}, "error": None}


def _normalizar_entrada(entrada) -> tuple[str, str, dict, dict] | None:
    version = entrada.get("version_contrato", VERSION_CONTRATO) if isinstance(entrada, dict) else None
    if not isinstance(entrada, dict) or isinstance(version, bool) or version != VERSION_CONTRATO:
        return None
    if entrada.get("operacion") != "describir_modelo":
        return None
    ident = _texto(entrada.get("id"), 256)
    nombre = _texto(entrada.get("nombre"), 256)
    tarjeta = entrada.get("tarjeta")
    if not ident or not nombre or not isinstance(tarjeta, dict):
        return None
    try:
        if len(json.dumps(tarjeta, ensure_ascii=False).encode("utf-8")) > MAX_ENTRADA:
            return None
    except (TypeError, ValueError):
        return None
    fuentes = _fuentes(tarjeta)
    directo = {
        "arquitectura": _directo(tarjeta, "arquitectura", "gguf_architecture", "architecture"),
        "licencia": _directo(tarjeta, "licencia", "license", "licencia_hf", limite=160),
        "memoria": _directo(tarjeta, "memoria", "requisitos_memoria", "memory_requirement", limite=300),
    }
    return ident, nombre, fuentes, directo


def _validar_respuesta(datos: dict, fuentes: dict[str, str]) -> dict | None:
    if not isinstance(datos, dict):
        return None
    todas = tuple(fuentes.values())

    def afirmacion(valor):
        if not isinstance(valor, dict):
            return None
        texto = _texto(valor.get("texto"), 600)
        evidencia = _texto(valor.get("evidencia"), 1000)
        if not texto or not evidencia or not any(evidencia in fuente for fuente in todas):
            return None
        return {"texto": texto, "evidencia": evidencia}

    def lista(valor):
        # Una afirmación sin evidencia literal se descarta sola; las verificables se conservan (máximo 5).
        if not isinstance(valor, list):
            return []
        return [a for a in (afirmacion(x) for x in valor) if a][:MAX_AFIRMACIONES]

    resumen = afirmacion(datos.get("resumen"))
    uso = afirmacion(datos.get("uso"))
    fortalezas_ok = lista(datos.get("puntos_fuertes"))
    limites_ok = lista(datos.get("limites"))
    if not (resumen or uso or fortalezas_ok or limites_ok):
        return None
    return {"resumen": resumen["texto"] if resumen else None,
            "uso": uso["texto"] if uso else None,
            "puntos_fuertes": [x["texto"] for x in fortalezas_ok],
            "limites": [x["texto"] for x in limites_ok],
            "evidencias": [x["evidencia"] for x in [resumen, uso, *fortalezas_ok, *limites_ok] if x],
            "licencia": None, "memoria": None, "arquitectura": None}


def _pregunta(nombre: str, fuentes: dict[str, str], codigo: str | None = None) -> str:
    datos = texto_ajeno.sin_marcas_de_turno(json.dumps(fuentes, ensure_ascii=False, sort_keys=True))
    nombre_json = texto_ajeno.sin_marcas_de_turno(json.dumps(nombre, ensure_ascii=False))
    return idioma.texto("descripcion_modelo_prompt", codigo=codigo, nombre=nombre_json, datos=datos)


def operar(entrada, *, consultar=None, cache=None, ruta_bloqueo: str | None = None) -> dict:
    codigo_idioma = idioma.de_la_persona()
    local = None
    if isinstance(entrada, dict) and isinstance(entrada.get("tarjeta"), dict):
        local = descripcion_local.reunir(entrada.get("id"), entrada["tarjeta"])
        entrada = {**entrada, "tarjeta": local["tarjeta"]}
    normalizada = _normalizar_entrada(entrada)
    ident = entrada.get("id") if isinstance(entrada, dict) and isinstance(entrada.get("id"), str) else None
    if normalizada is None:
        return _sobre("error", ident=ident,
                      mensaje=idioma.texto("descripcion_sin_formato", codigo=codigo_idioma))
    ident, nombre, fuentes, directo = normalizada
    base = {"resumen": None, "uso": None, "puntos_fuertes": [], "limites": [],
            "evidencias": [], "arquitectura": directo["arquitectura"],
            "licencia": directo["licencia"], "memoria": directo["memoria"]}
    # Lo que se sabe por su modalidad vale siempre: es la respuesta mientras la ficha no dé otra mejor.
    base.update(descripcion_local.describir(local["modalidades"], codigo_idioma))

    def sin_generar() -> dict:
        conocida = base["resumen"] is not None
        return _sobre("local" if conocida else "sin_datos", ident=ident, descripcion=base, local=local,
                      mensaje=idioma.texto("descripcion_local" if conocida else "descripcion_sin_datos",
                                           codigo=codigo_idioma))

    if not set(fuentes) - {"arquitectura"}:
        return sin_generar()
    try:
        rutas.exigir_nvme()
    except Exception:
        return _sobre("error", ident=ident, descripcion=base, local=local,
                      mensaje=idioma.texto("descripcion_volumen_no_disponible", codigo=codigo_idioma,
                                           nombre=nombre_visible("inicio")))
    ruta_cache = _ruta_cache()
    if not _destino_en_volumen(ruta_cache):
        return _sobre("error", ident=ident, descripcion=base, local=local,
                      mensaje=idioma.texto("descripcion_cache_destino", codigo=codigo_idioma))
    cache = cache or _cache_descripciones()
    # La clave une solo lo que cambia el texto generado. La memoria medida cambia sin que cambie la tarjeta: si
    # entrara en la clave, la misma ficha se volvería a generar cada vez que el modelo carga o se descarga.
    clave = _cache.clave({"operacion": "descripcion_modelo", "version": VERSION_PLANTILLA,
                          "idioma": codigo_idioma, "id": ident, "nombre": nombre, "fuentes": fuentes})
    try:
        previo = cache.leer(clave)
    except Exception:
        previo = None
    if isinstance(previo, dict) and isinstance(previo.get("descripcion"), dict):
        # Los campos copiados de la ficha de ahora se superponen al texto guardado: el acierto sigue siendo válido.
        guardada = dict(previo["descripcion"])
        guardada.update({campo: directo[campo] for campo in CAMPOS_DIRECTOS})
        return _sobre("en_cache", ident=ident, descripcion=guardada, local=local,
                      mensaje=previo.get("mensaje"), cache_acierto=True)
    if consultar is None:
        from . import agente
        consultar = agente.consultar
    pregunta = _pregunta(nombre, fuentes, codigo=codigo_idioma)
    validador = lambda datos: _validar_respuesta(datos, fuentes)
    from . import mejora_prompt
    with mejora_prompt._bloqueo_proceso(ruta_bloqueo) as libre:
        if not libre:
            return _sobre("ocupado", ident=ident, descripcion=base, local=local,
                          mensaje=idioma.texto("descripcion_ocupado", codigo=codigo_idioma))
        try:
            generado = consultar("descripcion_modelo", pregunta, validador,
                                 max_tokens=MAX_TOKENS_RESPUESTA, esfuerzo="low")
        except Exception:
            generado = None
    if not isinstance(generado, dict):
        # Un fallo (modelo ocupado, respuesta cortada o rechazada) no se guarda: la próxima consulta reintenta.
        return sin_generar()
    base.update({k: generado[k] for k in ("puntos_fuertes", "limites", "evidencias")})
    base.update({k: generado[k] or base[k] for k in ("resumen", "uso")})
    resultado = _sobre("ok", ident=ident, descripcion=base, local=local)
    try:
        cache.guardar(clave, {"descripcion": resultado["descripcion"], "mensaje": resultado["mensaje"]})
    except Exception:
        pass
    return resultado
