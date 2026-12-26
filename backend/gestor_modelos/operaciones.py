"""Historial unificado de operaciones. Solo lectura de lo que el backend ya registra, sin prompts ni rutas de usuario, más
un registro propio de los ajustes con su valor anterior (lo que permite deshacerlos).

`historial-operaciones --json [--tipo T] [--resultado R] [--limite N]` → {version_contrato, capturado, entradas,
fuentes, truncado, error}. Fuentes:
- los trabajos: descargas (`plan ejecutar` por plan), instalaciones de motor, generaciones, verificaciones, benchmarks,
  pruebas de modelos, recomendaciones, el Autopiloto (con la migración de runtimes), identificación y limpieza;
- `operaciones.jsonl`: los ajustes aplicados (motor, contexto, razonamiento, imponer y activar) con su valor anterior;
- `medidas.jsonl` y `pruebas.jsonl`: medidas y pruebas de humo que no vienen de un trabajo (así no se duplican);
- el registro del Autopiloto: las vueltas atrás de la migración.

`reversible` solo aparece cuando el backend tiene un verbo para deshacer y la entrada lo permite:
- un ajuste con valor anterior conocido → `ajuste <nombre> <ident> <valor anterior>` (que pide su propia confirmación);
- una migración de runtimes que llegó a cambiar la ubicación y sigue en el almacenamiento → `autopiloto revertir`.
"""
from __future__ import annotations

import datetime
import json
import os
import re
import time

from . import cantidades, idioma, rutas, sucesos, util
from .almacenamiento_config import nombre_visible

VERSION_CONTRATO = 1
REGISTRO = "operaciones.jsonl"
_GENERACIONES = ("generacion_imagen", "generacion_video", "generacion_audio_voz", "generacion_musica", "generacion_3d")
LIMITE_DEFECTO, LIMITE_MAX = 200, 1000
TIPOS = ("descarga", "instalacion_motor", "desinstalacion_motor", "actualizacion_modelo", "cambio_motor", "cambio_contexto",
         "cambio_razonamiento", "cambio_carga", "imponer", "activar", "benchmark", "prueba", "limpieza", "verificacion", "generacion",
         "autopiloto", "migracion", "identificacion", "recomendaciones", "gestion_modelo", "mejora_modelo", "version_app", "otro")
RESULTADOS = ("completado", "fallido", "cancelado", "aplazado", "en_curso", "aplicado", "revertido")
TIPO_TRABAJO = {"revertir_motor": "instalacion_motor", "revertir_actualizacion": "actualizacion_modelo",
                "ejecutar_plan": "descarga", "instalar_motor": "instalacion_motor", "generar": "generacion",
                "verificar_modelo": "verificacion", "benchmark": "benchmark", "probar_pendientes": "prueba",
                "probar_modelo": "prueba", "refrescar_recomendaciones": "recomendaciones", "autopiloto": "autopiloto",
                "identificar": "identificacion", "verificar_duplicados": "limpieza", "limpieza": "limpieza",
                "actualizar_modelo": "actualizacion_modelo", "benchmark_multimedia": "benchmark", "banco_voz": "benchmark",
                "gestion_eliminar": "gestion_modelo", "gestion_respaldar": "gestion_modelo",
                "gestion_restaurar": "gestion_modelo", "gestion_mover": "gestion_modelo", "mejora_modelo": "mejora_modelo"}
TITULOS_GESTION = {"gestion_eliminar": "Eliminación del modelo", "gestion_respaldar": "Respaldo del modelo",
                   "gestion_restaurar": "Restauración del modelo", "gestion_mover": "Traslado del modelo"}
TITULOS_TRABAJO = {
    "identificar": "Reconocer un archivo", "verificar_duplicados": "Búsqueda de duplicados", "limpieza": "Limpieza",
    "almacenamiento": "Espacio en disco", "carga_modelo": "Encendido de un modelo", "calibrar_memoria": "Medida de memoria",
    "indexar_documentos": "Preparar documentos", "indexar_artefactos": "Búsqueda en la Galería"}
TITULOS_GENERACION = {"imagen": "Generación de imagen", "video": "Generación de vídeo", "musica": "Generación de música",
                      "3d": "Generación en 3D"}
TITULOS_AJUSTE = {"motor": "Cambio de motor", "contexto": "Cambio de contexto", "razonamiento": "Cambio de razonamiento",
                  "imponer": "Razonamiento fijo", "activar": "Activación de un modelo", "flash": "Cambio de arranque",
                  "capas": "Cambio de arranque", "puerto": "Cambio de puerto", "rango-puertos": "Cambio de puertos"}
TIPO_AJUSTE = {"motor": "cambio_motor", "contexto": "cambio_contexto", "razonamiento": "cambio_razonamiento",
               "imponer": "imponer", "activar": "activar", "flash": "cambio_carga", "capas": "cambio_carga"}
NO_PUBLICAR = {"prompt", "negativo", "letra", "texto_referencia", "instrucciones", "sistema"}   # sin prompts


def _ruta() -> str:
    return rutas.estado(REGISTRO)


# ── Registro de ajustes ───────────────────────────────────────────────────────────────────────────────────────
def valor_actual(nombre: str, ident: str) -> str | None:
    """El valor vigente de un ajuste en el catálogo efectivo, en la misma forma que el parámetro del ajuste."""
    try:
        from . import estado_sistema
        spec = (estado_sistema._catalogo() or {}).get(ident) or {}
    except Exception:   # noqa: BLE001
        return None
    if nombre == "contexto":
        v = spec.get("contexto")
        return str(int(v)) if isinstance(v, (int, float)) and not isinstance(v, bool) else None
    if nombre == "motor":
        v = spec.get("motor_elegido") or spec.get("motor")
        return str(v) if v else None
    if nombre == "razonamiento":
        return str(spec.get("razonamiento_defecto") or "auto") if spec else None
    if nombre == "imponer":
        return ("on" if spec.get("razonamiento_forzar") else "off") if spec else None
    if nombre == "flash":
        v = spec.get("flash_attn")
        return str(v) if isinstance(v, str) and v in ("on", "off", "auto") else None
    if nombre == "capas":
        v = spec.get("n_gpu_layers")
        return str(v) if isinstance(v, int) and not isinstance(v, bool) else None
    return None


def registrar_ajuste(nombre: str, valores: dict, anterior: str | None, *, actor: str = "usuario") -> None:
    """Lo llama `accion_ajuste` tras aplicar un ajuste. Solo ids y valores de ajuste: nada de rutas ni textos."""
    entrada = {"fecha": time.strftime("%F %T"), "fuente": "ajuste", "accion": nombre,
               "ident": valores.get("ident") or valores.get("repo"), "valor": {k: v for k, v in valores.items()
                                                                              if k not in ("ident", "repo")},
               "anterior": anterior, "actor": actor}
    ruta = _ruta()
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    nuevo = not os.path.exists(ruta)
    with open(ruta, "a", encoding="utf-8") as f:
        f.write(json.dumps(entrada, ensure_ascii=False) + "\n")
    if nuevo:
        os.chmod(ruta, 0o600)


def _anotar(entrada: dict) -> None:
    ruta = _ruta()
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    nuevo = not os.path.exists(ruta)
    with open(ruta, "a", encoding="utf-8") as f:
        f.write(json.dumps(entrada, ensure_ascii=False) + "\n")
    if nuevo:
        os.chmod(ruta, 0o600)


def registrar_limpieza(modo: str, borrados: list[dict], cotejo: dict) -> str:
    """Cada limpieza, con lo que movió (rutas y, en «sin uso», la entrada del catálogo quitada) para poder
    restaurarla. Registro privado (0600); el historial solo publica cifras."""
    import uuid
    operacion_id = uuid.uuid4().hex[:16]
    _anotar({"fecha": time.strftime("%F %T"), "fuente": "limpieza", "operacion_id": operacion_id, "modo": modo,
             "borrados": [{"id": b.get("id"), "tipo": b.get("tipo"), "ruta": b.get("ruta"), "bytes": b.get("bytes"),
                           "papelera": b.get("papelera"), "modelo_id": b.get("_modelo_id"),
                           "override": b.get("_override"), "acompanantes": list(b.get("acompanantes") or [])}
                          for b in borrados],
             "cotejo": cotejo})
    return operacion_id


def registrar_desinstalacion(motor: str, fila: dict) -> None:
    _anotar({"fecha": time.strftime("%F %T"), "fuente": "motor_desinstalado", "motor": motor,
             "version": fila.get("version"), "bytes": fila.get("bytes"), "liberados": fila.get("liberados")})


def registrar_version_app(desenlace: str, version: str, anterior: str) -> None:
    _anotar({"fecha": time.strftime("%F %T"), "fuente": "version_app", "desenlace": desenlace, "version": version,
             "anterior": anterior})


def registrar_restauracion(operacion_id: str, ids: list[str]) -> None:
    _anotar({"fecha": time.strftime("%F %T"), "fuente": "limpieza_restaurada", "operacion_id": operacion_id,
             "restaurados": list(ids)})


# ── Lectura ───────────────────────────────────────────────────────────────────────────────────────────────────
def _jsonl(ruta: str, maximo: int = 5000) -> list[dict]:
    if not os.path.isfile(ruta):
        return []
    filas = []
    with open(ruta, encoding="utf-8", errors="replace") as f:
        for linea in f:
            try:
                d = json.loads(linea)
            except ValueError:
                continue
            if isinstance(d, dict):
                filas.append(d)
    return filas[-maximo:]


_RE_ISO_ZONA = re.compile(r"(?:Z|[+-]\d\d:?\d\d)$")


def _fecha(v) -> str | None:
    """La fecha de una entrada, en hora local: los textos antiguos, ya locales y sin zona, se quedan igual;
    los que traen zona (UTC) se pasan a la hora de este Mac."""
    if isinstance(v, (int, float)) and not isinstance(v, bool):
        return time.strftime("%F %T", time.localtime(v))
    if isinstance(v, str) and v:
        if _RE_ISO_ZONA.search(v):
            try:
                instante = datetime.datetime.fromisoformat(v[:-1] + "+00:00" if v.endswith("Z") else v)
            except ValueError:
                instante = None
            if instante is not None and instante.tzinfo is not None:
                return instante.astimezone().strftime("%F %T")
        return v.replace("T", " ").rstrip("Z")[:19]
    return None


def _entrada(**c) -> dict:
    base = {"id": None, "fecha": None, "tipo": "otro", "titulo": None, "objeto": None, "resultado": None,
            "job_id": None, "operacion_id": None, "fuente": None, "detalle": None, "reversible": None, "frase": None}
    base.update(c)
    return base


def _suceso_de_trabajo(t: dict, tipo: str, objeto: str | None) -> str:
    """La frase de un trabajo. Lo que se crea en el Estudio sin modelo declarado se nombra por su motor."""
    meta, clave, que = t.get("meta") or {}, str(t.get("tipo") or ""), objeto
    if tipo == "generacion":
        receta = meta.get("receta") or {}
        clave = f"generacion_{receta.get('tipo')}"
        if clave not in _GENERACIONES:
            clave = "generacion"
        if not objeto and receta.get("motor_id"):
            return sucesos.operacion(clave, _resultado_trabajo(t), que=sucesos.de_que("desinstalacion_motor", receta["motor_id"]))
    elif tipo == "migracion":
        clave = "migracion_ensayo" if meta.get("modo") == "ensayo" else "migracion"
    elif tipo == "mejora_modelo":
        clave = "mejora_activar" if meta.get("activar") else "mejora_quitar"
    elif clave == "carga_modelo":
        clave, que = "carga_liberar" if meta.get("accion") == "liberar" else clave, meta.get("modelo")
    elif clave == "calibrar_memoria":
        que = meta.get("modelo")
    elif clave == "revertir_motor":
        que = meta.get("motor")
    elif tipo in ("descarga", "instalacion_motor", "autopiloto", "verificacion", "benchmark", "prueba", "recomendaciones"):
        clave = tipo
    elif clave == "actualizar_modelo":
        clave = tipo
    return sucesos.operacion(clave, _resultado_trabajo(t), que=sucesos.de_que(clave, que))


def _elementos(lista: list | None) -> str:
    cuantos = len(lista or [])
    return "1 elemento" if cuantos == 1 else f"{cuantos} elementos"


def _interrumpido(t: dict, vivo) -> bool:
    """Dice que sigue en marcha, pero el proceso que lo hacía ya no existe: nadie llegó a apuntar cómo acabó."""
    return t.get("estado") in ("en_curso", "cancelando") and t.get("pid") is not None and not vivo(t)


def _trabajos_a_contar(todos: list[dict], vivo) -> list[dict]:
    """Los trabajos, con los interrumpidos ya cerrados. Uno interrumpido no se cuenta si después otro igual acabó bien: lo que
    acabó ocupa el sitio de lo que estaba en marcha."""
    acabados: dict[tuple, float] = {}
    for t in todos:
        if t.get("estado") == "completado":
            clave = _que_hace(t)
            acabados[clave] = max(acabados.get(clave, 0.0), float(t.get("actualizado") or 0))
    res = []
    for t in todos:
        if not _interrumpido(t, vivo):
            res.append(t)
        elif acabados.get(_que_hace(t), 0.0) < float(t.get("actualizado") or 0):
            res.append({**t, "estado": "cancelado"})
    return res


def _que_hace(t: dict) -> tuple:
    """Dos trabajos con lo mismo aquí hacen lo mismo sobre lo mismo."""
    meta = t.get("meta") or {}
    datos = {c: meta.get(c) for c in ("motor", "modelo", "modelo_id", "id_modelo", "objetivo", "datos", "archivos", "receta", "accion")}
    return t.get("tipo"), json.dumps(datos, sort_keys=True, default=str)


def _resultado_trabajo(t: dict) -> str:
    meta = t.get("meta") or {}
    e = t.get("estado")
    if e == "completado" and meta.get("aplazado"):
        return "aplazado"
    return {"preparado": "en_curso", "en_curso": "en_curso", "cancelando": "en_curso"}.get(e, e or "otro")


def _descargas_por_id() -> dict:
    try:
        datos = util.leer_json(rutas.estado("descargas.json"), []) or []
        return {d.get("id"): d for d in datos if isinstance(d, dict)}
    except Exception:   # noqa: BLE001
        return {}


def _desde_trabajo(t: dict, descargas: dict) -> dict:
    meta = t.get("meta") or {}
    tipo = TIPO_TRABAJO.get(t.get("tipo"), "otro")
    objeto, titulo, detalle, reversible = None, None, None, None
    detalle_estructurado = None
    if tipo == "descarga":
        d = descargas.get(t.get("id")) or {}
        objeto = (d.get("resumen") or {}).get("que") or next((a.get("nombre") for a in meta.get("archivos") or []
                                                              if isinstance(a, dict)), None)
        total = sum(int(a.get("bytes_total") or 0) for a in meta.get("archivos") or [] if isinstance(a, dict))
        titulo = "Descarga"
        detalle = cantidades.disco(total) if total else None
    elif tipo == "instalacion_motor" and t.get("tipo") == "revertir_motor":
        objeto = f"{meta.get('motor') or ''} {meta.get('de') or ''} → {meta.get('a') or ''}".strip()
        titulo = "Vuelta a la versión anterior del motor"
        detalle = str((meta.get("prueba") or {}).get("detalle") or "")[:200] or None
    elif tipo == "instalacion_motor":
        objeto = f"{meta.get('motor') or ''} {meta.get('version') or ''}".strip() or None
        titulo = "Instalación de motor"
        detalle = str((meta.get("prueba") or {}).get("detalle") or "")[:200] or None
        reversible = _reversible_motor(t)
    elif tipo == "actualizacion_modelo":
        objeto = meta.get("modelo_id")
        titulo = "Vuelta a la revisión anterior" if t.get("tipo") == "revertir_actualizacion" else "Actualización de modelo"
        if t.get("tipo") == "actualizar_modelo":
            reversible = _reversible_actualizacion(t)
    elif tipo == "mejora_modelo":
        objeto = meta.get("modelo_id")
        titulo = "Activar una mejora" if meta.get("activar") else "Quitar una mejora"
        detalle = meta.get("archivo")
    elif tipo == "generacion":
        r = meta.get("receta") or {}
        objeto = (r.get("modelo") or {}).get("id")
        titulo = TITULOS_GENERACION.get(r.get("tipo"), "Generación de audio")
        if meta.get("efimero"):   # Efímera hasta «Guardar»
            titulo += " (guardada)" if meta.get("guardada") else " (descartada)" if meta.get("descartada") else " (efímera)"
        m = meta.get("metricas") or {}
        detalle = ", ".join(x for x in (r.get("motor_id"), (r.get("plantilla") or {}).get("id"),
                                        f"{m.get('duracion_s')} s" if m.get("duracion_s") else None,
                                        f"{len(meta.get('salidas') or [])} salidas") if x)
        detalle_estructurado = {"motor": r.get("motor_id"),
                                "modelo": objeto,
                                "duracion_s": m.get("duracion_s"),
                                "salidas": len(meta.get("salidas") or []),
                                "estado": t.get("estado")}
    elif tipo == "autopiloto":
        objetivo = meta.get("objetivo") or {}
        objeto = objetivo.get("id")
        if objetivo.get("tipo") == "migracion":
            tipo = "migracion"
            titulo = "Ensayo de la migración de runtimes" if meta.get("modo") == "ensayo" else "Migración de runtimes"
            reversible = _reversible_migracion(t)
        else:
            titulo = "Autopiloto"
    elif tipo == "verificacion":
        objeto = (meta.get("datos") or {}).get("modelo_id")
        titulo = "Verificación de modelo"
    elif tipo == "benchmark":
        objeto = (meta.get("datos") or {}).get("modelo_id") or (meta.get("benchmark") or {}).get("modelo")
        titulo = "Benchmark"
    elif tipo == "prueba":
        objeto = (meta.get("datos") or {}).get("modelo_id") or (meta.get("prueba") or {}).get("modelo_id")
        titulo = "Prueba de modelos"
    elif tipo == "recomendaciones":
        titulo = "Recomendaciones"
    elif tipo == "gestion_modelo":   # Eliminar, respaldar, restaurar y mover (solo cifras, sin rutas)
        objeto = meta.get("id_modelo")
        titulo = TITULOS_GESTION.get(t.get("tipo"), "Gestión del modelo")
        bytes_ = meta.get("bytes_liberados") if t.get("tipo") == "gestion_eliminar" else meta.get("bytes_total")
        adonde = {"papelera": "a la papelera", "definitivo": "borrado del todo"}.get(meta.get("modo"))
        detalle = " · ".join(x for x in (adonde, cantidades.disco(bytes_) if isinstance(bytes_, int) else None) if x) or None
    else:
        titulo = TITULOS_TRABAJO.get(t.get("tipo"), "Tarea de Brida")
    error = meta.get("error") or {}
    if isinstance(error, dict) and error.get("mensaje"):
        detalle = (f"{detalle} · " if detalle else "") + str(error["mensaje"])[:200]
    if meta.get("aplazado"):
        detalle = (f"{detalle} · " if detalle else "") + "aplazado: " + str((meta.get("aplazado") or {}).get("motivo") or "")[:160]
    return _entrada(id=f"trabajo:{t.get('id')}", fecha=_fecha(t.get("actualizado") or t.get("creado")), tipo=tipo,
                    titulo=titulo, objeto=objeto, resultado=_resultado_trabajo(t), job_id=t.get("id"),
                    fuente="trabajo", detalle=detalle, reversible=reversible,
                    operacion_id=meta.get("operacion_id"), frase=_suceso_de_trabajo(t, tipo, objeto),
                    **({"detalle_estructurado": detalle_estructurado} if detalle_estructurado else {}))


def _reversible_motor(t: dict) -> dict | None:
    """La instalación que dejó la versión ACTIVA se puede deshacer si `motor instalar`
    conserva la anterior."""
    meta = t.get("meta") or {}
    if t.get("estado") != "completado" or not meta.get("motor"):
        return None
    from . import reversibles
    prep = reversibles.motor_preparar(meta["motor"])
    if prep["estado"] != "preparado" or prep["de"] != meta.get("version"):
        return None
    return {"verbo": "motor-revertir", "requiere_confirmacion": True,
            "entrada": {"version_contrato": 1, "motor": meta["motor"]},
            "descripcion": f"vuelve a {prep['a']} (la versión anterior, tras su prueba)"}


def _reversible_actualizacion(t: dict) -> dict | None:
    meta = t.get("meta") or {}
    if t.get("estado") != "completado" or not meta.get("modelo_id"):
        return None
    from . import reversibles
    prep = reversibles.actualizacion_preparar(meta["modelo_id"])
    if prep["estado"] != "preparado":
        return None
    return {"verbo": "actualizar-modelo revertir", "requiere_confirmacion": True,
            "entrada": {"version_contrato": 1, "modelo_id": meta["modelo_id"]},
            "descripcion": f"vuelve a la revisión {str(prep['a'])[:12]} (tras su prueba con el mismo motor)"}


def _reversible_migracion(t: dict) -> dict | None:
    meta = t.get("meta") or {}
    if meta.get("modo") != "migrar" or not meta.get("origenes_conservados") or t.get("estado") != "completado":
        return None
    from . import motores
    if not all(motores.en_nvme(i) for i in meta["origenes_conservados"]):
        return None
    return {"verbo": "autopiloto revertir", "requiere_confirmacion": True,
            "entrada": {"version_contrato": 1, "job_id": t.get("id"),
                        "confirmacion": {"confirmado": False, "huella": meta.get("huella")}},
            "descripcion": f"la ubicación vuelve a ~/AI/runtimes y la copia en {nombre_visible('frase')} se conserva como .revertido"}


def _desde_ajuste(d: dict, i: int, vigentes: dict) -> dict:
    nombre = d.get("accion")
    ident = d.get("ident")
    valor = ", ".join(f"{v}" for v in (d.get("valor") or {}).values())
    anterior = d.get("anterior")
    reversible = None
    # Solo la última de cada (ajuste, modelo) se puede deshacer, y solo si sigue vigente el valor que puso.
    if anterior and nombre in ("motor", "contexto", "razonamiento", "imponer", "flash", "capas") and vigentes.get((nombre, ident)) == i:
        reversible = {"verbo": "ajuste", "requiere_confirmacion": True, "argumentos": [nombre, ident, anterior],
                      "descripcion": f"vuelve al valor anterior: {anterior}"}
    return _entrada(id=f"ajuste:{i}", fecha=_fecha(d.get("fecha")), tipo=TIPO_AJUSTE.get(nombre, "otro"),
                    titulo=TITULOS_AJUSTE.get(nombre, "Ajuste"), objeto=ident, resultado="aplicado", fuente="ajuste",
                    frase=sucesos.operacion(TIPO_AJUSTE.get(nombre, "otro"), "aplicado", que=sucesos.de_que("ajuste", ident)),
                    detalle=f"{anterior or '?'} → {valor}" if valor else None, reversible=reversible)


def _frase_de_modelo(tipo: str, modelo: str | None, bien: bool) -> str:
    return sucesos.operacion(tipo, "completado" if bien else "fallido", que=sucesos.de_que(tipo, modelo))


def _desde_medida(d: dict, i: int) -> dict:
    return _entrada(id=f"medida:{i}", fecha=_fecha(d.get("fecha")), tipo="benchmark", titulo="Medida de velocidad",
                    frase=_frase_de_modelo("benchmark", d.get("modelo"), d.get("estado") in ("ok", None)),
                    objeto=d.get("modelo"), resultado="completado" if d.get("estado") in ("ok", None) else "fallido",
                    fuente="medidas", detalle=", ".join(str(x) for x in (d.get("motor"), d.get("contexto") and
                                                                          f"contexto {d.get('contexto')}") if x) or None)


def _desde_prueba(d: dict, i: int) -> dict:
    return _entrada(id=f"prueba:{i}", fecha=_fecha(d.get("fecha")), tipo="prueba",
                    frase=_frase_de_modelo("prueba", d.get("modelo"), d.get("estado") == "ok"),
                    titulo="Prueba de humo" if d.get("tipo") == "humo" else "Prueba de modelo",
                    objeto=d.get("modelo"), resultado="completado" if d.get("estado") == "ok" else "fallido",
                    fuente="pruebas", detalle=str(d.get("detalle") or "")[:200] or None)


def historial(*, tipo: str | None = None, resultado: str | None = None, limite: int = LIMITE_DEFECTO,
              trabajos_mod=None) -> dict:
    from . import trabajos
    tm = trabajos_mod or trabajos
    entradas, fuentes = [], {}

    def fuente(nombre, funcion):
        try:
            nuevas = funcion()
            fuentes[nombre] = {"entradas": len(nuevas), "error": None}
            entradas.extend(nuevas)
        except Exception as e:   # noqa: BLE001
            fuentes[nombre] = {"entradas": 0, "error": type(e).__name__}

    descargas = _descargas_por_id()
    vivo = getattr(tm, "vivo", trabajos.vivo)
    fuente("trabajos", lambda: [_desde_trabajo(t, descargas) for t in _trabajos_a_contar(tm.listar(), vivo)])

    def ajustes():
        filas = [d for d in _jsonl(_ruta()) if d.get("fuente") == "ajuste"]
        vigentes = {}
        for i, d in enumerate(filas):
            clave = (d.get("accion"), d.get("ident"))
            if valor_actual(*clave) == next(iter((d.get("valor") or {}).values()), None):
                vigentes[clave] = i
            elif clave in vigentes:
                del vigentes[clave]
        return [_desde_ajuste(d, i, vigentes) for i, d in enumerate(filas)]
    fuente("ajustes", ajustes)
    def limpiezas():
        from . import reversibles
        filas = _jsonl(_ruta())
        restauradas = {d.get("operacion_id"): d.get("fecha") for d in filas if d.get("fuente") == "limpieza_restaurada"}
        res = []
        for d in filas:
            if d.get("fuente") != "limpieza":
                continue
            c = d.get("cotejo") or {}
            prep = reversibles.limpieza_preparar(d.get("operacion_id"))
            res.append(_entrada(
                id=f"limpieza:{d.get('operacion_id')}", fecha=_fecha(d.get("fecha")), tipo="limpieza",
                titulo="Limpieza (a la papelera)" if d.get("modo") == "papelera" else "Limpieza (definitiva)",
                objeto=_elementos(d.get("borrados")),
                frase=sucesos.limpieza(d.get("modo") == "papelera", c.get("procesado"), algo=bool(d.get("borrados"))),
                resultado="completado", fuente="limpieza",
                detalle=f"anunciado {cantidades.disco(c.get('anunciado'))}, liberado "
                        f"{cantidades.disco(c.get('liberado_real'))}, en la papelera "
                        f"{cantidades.disco(c.get('pendiente_de_vaciar'))}"
                        + (f"; restaurada el {restauradas[d.get('operacion_id')]}" if d.get("operacion_id") in restauradas else ""),
                reversible={"verbo": "limpieza restaurar", "requiere_confirmacion": True,
                            "entrada": {"version_contrato": 1, "operacion_id": d.get("operacion_id")},
                            "descripcion": f"devuelve {_elementos(prep.get('elementos'))} de la papelera"}
                if prep["estado"] == "preparado" else None))
        return res
    fuente("limpiezas", limpiezas)

    def desinstalaciones():
        from . import motores
        registro = motores.registro()
        return [_entrada(id=f"motor_desinstalado:{i}", fecha=_fecha(d.get("fecha")), tipo="desinstalacion_motor",
                         titulo=idioma.texto("motor_desinstalado_titulo"),
                         objeto=(registro.get(d.get("motor")) or {}).get("nombre") or d.get("motor"),
                         resultado="completado", fuente="motor_desinstalado",
                         frase=sucesos.operacion("desinstalacion_motor", "completado",
                                                 que=sucesos.de_que("desinstalacion_motor", d.get("motor"))),
                         detalle=None if d.get("liberados") is None else idioma.texto(
                             "motor_desinstalado_liberado", tamano=cantidades.disco(d["liberados"], idioma.resolver())))
                for i, d in enumerate(_jsonl(_ruta())) if d.get("fuente") == "motor_desinstalado"]
    fuente("desinstalaciones", desinstalaciones)

    def versiones_app():
        return [_entrada(id=f"version_app:{i}", fecha=_fecha(d.get("fecha")), tipo="version_app", titulo="Brida",
                         objeto=f"Brida {d.get('version')}", fuente="version_app",
                         resultado="completado" if d.get("desenlace") == "instalada" else "revertido",
                         frase=sucesos.version_app(d.get("desenlace"), d.get("version"), d.get("anterior")))
                for i, d in enumerate(_jsonl(_ruta())) if d.get("fuente") == "version_app"]
    fuente("versiones_app", versiones_app)

    def generaciones_borradas():   # Galería de generaciones (a la papelera y su restauración)
        from . import generaciones
        return generaciones.historial()
    fuente("generaciones", generaciones_borradas)
    fuente("medidas", lambda: [_desde_medida(d, i) for i, d in enumerate(_jsonl(rutas.estado("medidas.jsonl")))
                               if not d.get("job_id")])
    fuente("pruebas", lambda: [_desde_prueba(d, i) for i, d in enumerate(_jsonl(rutas.estado("pruebas.jsonl")))
                               if not d.get("job_id")])

    def vueltas_atras():
        from . import autopiloto
        return [_entrada(id=f"autopiloto:{i}", fecha=_fecha(d.get("fin")), tipo="migracion",
                         titulo="Vuelta atrás de la migración de runtimes", objeto=(d.get("objetivo") or {}).get("id"),
                         resultado="revertido", fuente="autopiloto", frase=sucesos.operacion("migracion", "revertido"),
                         detalle=", ".join(f"{k}: {v}" for k, v in (d.get("motores") or {}).items())[:200] or None)
                for i, d in enumerate(_jsonl(autopiloto._dir("registro.jsonl"))) if d.get("resultado") == "revertido"]
    fuente("autopiloto", vueltas_atras)

    def operador():   # clave de operador: cada firma aceptada, registro y revocación, con su firmante
        titulos = {"firma_aceptada": "Firma de operador", "registrada": "Clave de operador registrada",
                   "revocada": "Clave de operador revocada"}
        res = []
        for i, d in enumerate(_jsonl(_ruta())):
            if d.get("fuente") != "firma_operador":
                continue
            res.append({**_entrada(id=f"operador:{i}", fecha=_fecha(d.get("fecha")), tipo="otro",
                                   titulo=titulos.get(d.get("evento"), "Clave de operador"),
                                   objeto=d.get("accion") or d.get("huella_clave"), resultado="aplicado",
                                   fuente="operador",
                                   frase=sucesos.clave_de_mantenimiento(d["evento"]) if d.get("evento") in ("registrada", "revocada")
                                   else sucesos.autorizacion(d.get("accion")),
                                   detalle=("firmada por el operador" if d.get("evento") == "firma_aceptada" else
                                            f"revocada por {d.get('por')}" if d.get("por") else
                                            "con la firma de Brida" if d.get("con_firma_de_brida") else
                                            "primer registro")),
                        "firmante": "operador"})
        return res
    fuente("operador", operador)
    if tipo:
        entradas = [e for e in entradas if e["tipo"] == tipo]
    if resultado:
        entradas = [e for e in entradas if e["resultado"] == resultado]
    entradas.sort(key=lambda e: e["fecha"] or "", reverse=True)
    for e in entradas:   # por si una fuente nueva colara un texto de petición
        for k in list(e):
            if k in NO_PUBLICAR:
                del e[k]
    return {"version_contrato": VERSION_CONTRATO, "capturado": time.strftime("%F %T"), "entradas": entradas[:limite],
            "fuentes": fuentes, "truncado": len(entradas) > limite, "error": None}


def desde_argv(argv: list[str], **kw) -> dict:
    """`historial-operaciones --json [--tipo T] [--resultado R] [--limite N]`."""
    filtros, i = {}, 2
    while i < len(argv):
        clave = argv[i]
        if clave not in ("--tipo", "--resultado", "--limite") or i + 1 >= len(argv):
            return _error("historial-operaciones --json [--tipo T] [--resultado R] [--limite N]")
        filtros[clave[2:]] = argv[i + 1]
        i += 2
    if "tipo" in filtros and filtros["tipo"] not in TIPOS:
        return _error(f"tipo: uno de {', '.join(TIPOS)}")
    if "resultado" in filtros and filtros["resultado"] not in RESULTADOS:
        return _error(f"resultado: uno de {', '.join(RESULTADOS)}")
    try:
        limite = int(filtros.get("limite", LIMITE_DEFECTO))
    except ValueError:
        return _error("limite: un entero")
    if not 1 <= limite <= LIMITE_MAX:
        return _error(f"limite: de 1 a {LIMITE_MAX}")
    return historial(tipo=filtros.get("tipo"), resultado=filtros.get("resultado"), limite=limite, **kw)


def _error(mensaje: str) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "capturado": time.strftime("%F %T"), "entradas": [], "fuentes": {},
            "truncado": False, "error": {"codigo": "entrada", "mensaje": mensaje}}
