"""Si un modelo publicado cabe en este Mac y cuánto ocupa la versión que Brida descargaría.

Es la única respuesta a esa pregunta antes de tener el modelo: la leen las filas de los exploradores, la ficha, el plan
de descarga y lo recomendado. La versión se elige con la misma cuenta que la juzga, así que nunca se propone una que no
cabe habiendo otra que sí. La memoria sale de la fórmula de cada uso: la de los chats (`ajuste.evaluar`) o la que reserva
el Estudio (`generar`). Se compara con lo que el Mac puede dar a un modelo, no con lo que haya libre en este momento: el
veredicto no cambia de un minuto a otro.
"""
from __future__ import annotations

import time

GIB = 1024**3
# Un archivo suelto de imagen o de vídeo se usa con su codificador de texto y su VAE, que no van en él. Es lo que pesan
# los mayores de las plantillas del Estudio: por debajo de esa holgura no se promete que quepa.
PIEZAS_APARTE_GIB = 12.0
# KiB por token que se suponen a un GGUF que no publica su configuración (lo mide la prueba real al dar de alta).
KV_GGUF_CONSERVADOR = 32
CONTEXTO_SUPUESTO = 32768   # el de un modelo que no publica el suyo
FORMATOS_SIN_MOTOR = ("imagen-diffusers", "desconocido", "onnx", "tflite", "mlxfn")
# Tipos de Civitai y carpetas de ComfyUI que son un modelo por sí solos; los demás se suman a uno.
TIPOS_CIVITAI = ("Checkpoint", "LLM", "VisionLanguage", "UNet", "DiffusionModel")
CARPETAS_MODELO = ("checkpoints", "diffusion_models", "unet")
EXT_PESOS = (".safetensors", ".gguf", ".qwp")
SIN_DESCARGA_ENTERA = ("pesos_aparte", "varios_modelos", "sin_archivos")   # lo que bajaría no se podría usar
CADUCIDAD_S = 7 * 86400
# Un modelo popular cambia varias veces al día, casi siempre su texto. Lo que se comprobó hace menos de un día vale igual:
# la ficha y el plan de descarga lo miran otra vez.
VALE_AUNQUE_CAMBIE_S = 86400
MAX_GUARDADOS = 3000
REGLAS = 7   # súbelo al cambiar cómo se elige la versión o se calcula la memoria: lo guardado deja de valer
SIN_USO_DIRECTO = ("sin_motor", "sin_archivos", "pesos_aparte")   # tal cual no sirve, pero otra versión puede servir
PASAJERAS = ("limite", "cuenta", "sin_respuesta")   # no son un veredicto: no se guardan


def _resultado(razon: str, *, cabe: bool | None = None, bytes_: int | None = None, memoria: float | None = None,
               tope: float | None = None) -> dict:
    return {"cabe": cabe, "bytes": bytes_ or None, "memoria_gib": None if memoria is None else round(memoria, 1),
            "tope_gib": None if tope is None else round(tope, 1), "razon": razon}


def sin_respuesta(razon: str) -> dict:
    """No se pudo preguntar (`limite`, `cuenta` o `sin_respuesta`): no se sabe, y se puede volver a intentar."""
    return _resultado(razon)


def tope_gib(perfil: dict) -> float | None:
    """Lo que este Mac puede dar a un modelo con todo lo demás apagado, según el perfil que dé quien pregunta: Brida pasa
    `memoria.perfil_para_modelos()`, el mismo tope que enseña en Rendimiento."""
    from . import hardware
    base = perfil.get("wired_reposo_gib", hardware.WIRED_REPOSO_DEFECTO_GIB)
    techo = perfil.get("techo_wired_gib")
    return max(0.0, techo - base) if isinstance(techo, (int, float)) else None


# ── La cuenta de los chats ────────────────────────────────────────────────────────────────────────────────────

def evaluador(perfil: dict, calibra: dict | None = None, evaluar=None, **mas):
    """`ajuste.evaluar` con el Mac ya puesto: `evaluar(config, pesos_gib, contexto, motor, **kv)`."""
    from . import ajuste
    evaluar = evaluar or ajuste.evaluar
    return lambda config, pesos_gib, contexto, motor, **kv: evaluar(config, pesos_gib, contexto, motor, perfil,
                                                                    calibra, **mas, **kv)


def cuenta_chat(config: dict, gguf: dict | None, pesos_gib: float, motor: str, evaluar) -> dict:
    """Memoria, contexto y velocidad de un chat, con su configuración. `gguf` son los metadatos del Hub si lo es, o None:
    a uno que no publica su configuración, o la publica a medias, se le supone `KV_GGUF_CONSERVADOR`. `evaluar` es el de
    `evaluador`. Con datos que no bastan, `cabe` es None."""
    contexto = (gguf or {}).get("context_length")
    contexto = contexto if isinstance(contexto, int) and contexto > 0 else None
    cuenta: dict = {}
    if config:
        try:
            cuenta = evaluar(config, pesos_gib, contexto or _contexto(config), motor)
        except (ValueError, TypeError, AttributeError, KeyError, ArithmeticError):
            cuenta = {"motivo": "la configuración publicada no se entiende"}
    if gguf is not None and not _con_kv(cuenta):
        cuenta = evaluar(None, pesos_gib, contexto or CONTEXTO_SUPUESTO, motor, kv_kib=KV_GGUF_CONSERVADOR)
        if _con_kv(cuenta):
            cuenta = {**cuenta, "kv_fuente": f"cota de {KV_GGUF_CONSERVADOR} KB/token (GGUF sin configuración "
                                             "completa; se mide al dar de alta)"}
    return cuenta if _con_kv(cuenta) else {**cuenta, "cabe": None}


def _contexto(config: dict) -> int:
    from . import ajuste
    for bloque in (config.get("text_config") or {}, config):
        for clave in ajuste.CLAVES_CONTEXTO:
            if isinstance(bloque.get(clave), (str, list, dict)):
                raise ValueError(f"{clave} no es un número")
    return ajuste.contexto_del_config(config, CONTEXTO_SUPUESTO)


def _contexto_de(info: dict) -> int | None:
    """El contexto que publica el repositorio, en los metadatos del GGUF o en su configuración; `None` si no lo dice."""
    publicado = (info.get("gguf") or {}).get("context_length")
    try:
        return publicado if isinstance(publicado, int) and publicado > 0 else _contexto(info.get("config") or {})
    except (ValueError, TypeError, AttributeError):
        return None


def _con_kv(cuenta: dict) -> bool:
    return cuenta.get("cabe") is not None and not str(cuenta.get("kv_fuente") or "").startswith("sin datos")


# ── El juicio de cada uso ─────────────────────────────────────────────────────────────────────────────────────

def _segun_memoria(bytes_: int, memoria: float, tope: float | None, aparte: float = 0.0) -> dict:
    if tope is None:
        return _resultado("sin_medida", bytes_=bytes_, memoria=memoria)
    cabe = False if memoria > tope else True if memoria + aparte <= tope else None
    return _resultado({True: "cabe", False: "no_cabe", None: "justo"}[cabe], cabe=cabe, bytes_=bytes_,
                      memoria=memoria, tope=tope)


def _al_generar(tipo: str, bytes_: int, nombre: str, motor: str, tope: float | None) -> dict:
    from . import generar
    if tipo == "3d":   # lo que pide no depende de sus pesos, sino del programa que lo ejecuta
        return _resultado("sin_medida", bytes_=bytes_)
    memoria = generar.necesidad_bytes(
        {"tipo": tipo, "motor_id": motor, "modelo": {"id": nombre, "bytes": bytes_}}) / GIB
    return _segun_memoria(bytes_, memoria, tope, PIEZAS_APARTE_GIB if motor == "comfyui" else 0.0)


def _al_conversar(bytes_: int, cuenta: dict, perfil: dict) -> dict:
    if cuenta["cabe"] is None:
        return _resultado("sin_medida", bytes_=bytes_)
    tope, memoria = tope_gib(perfil), cuenta.get("memoria_gib")
    if not cuenta["cabe"] and None not in (tope, memoria) \
            and tope < memoria <= (tope_gib({**perfil, "techo_wired_gib": perfil.get("techo_guardia_gib")}) or 0):
        # Brida lo enciende si es el único, a costa de lo que se deja a las apps.
        return _resultado("justo", bytes_=bytes_, memoria=memoria, tope=tope)
    return _resultado("cabe" if cuenta["cabe"] else "no_cabe", cabe=bool(cuenta["cabe"]), bytes_=bytes_,
                      memoria=cuenta.get("memoria_gib"), tope=tope)


def _tamanos(archivos: list[dict]) -> dict[str, int]:
    return {a["ruta"]: a.get("tam") or 0 for a in archivos}


def _de_pesos(clase: dict, modalidad: str | None, plan: dict, tamanos: dict, info: dict, perfil: dict,
              evaluar) -> tuple[dict, dict]:
    """(encaje, cuenta de chat o {}) de los archivos de `plan`. `info` es el repositorio, con todos sus archivos."""
    from . import ajuste, recomendaciones
    formato, tipo, tope = clase["formato"], clase["tipo"], tope_gib(perfil)
    pesos = {r: tamanos.get(r) or 0 for r in plan["archivos"] if r.lower().endswith(EXT_PESOS)}
    if not pesos:
        return _resultado("sin_archivos"), {}
    if min(pesos.values()) <= 0:   # contarlo como cero prometería una memoria que no es
        return _resultado("sin_medida"), {}
    de_pesos, total = sum(pesos.values()), plan["bytes"]
    if tipo in ("chat", "embeddings", "audio") and formato != "gguf" \
            and recomendaciones.pesos_no_estandar(info["archivos"], de_pesos):
        return _resultado("pesos_aparte"), {}
    if tipo in ("imagen", "video", "audio"):
        uso = tipo if tipo != "audio" else "musica" if modalidad == "musica" else "audio_voz"
        motor = "comfyui" if formato in ("gguf", "imagen-archivo") or tipo == "video" else \
            "mlx-audio" if tipo == "audio" else "mflux"
        return {**_al_generar(uso, de_pesos, max(pesos, key=pesos.get), motor, tope), "bytes": total}, {}
    if tipo == "embeddings":
        return _segun_memoria(total, ajuste.memoria_gib(de_pesos / GIB, 0, 0), tope), {}
    if tipo != "chat":
        return _resultado("sin_motor", bytes_=total), {}
    es_gguf = formato == "gguf"
    cuenta = cuenta_chat(info.get("config") or {}, (info.get("gguf") or {}) if es_gguf else None, de_pesos / GIB,
                         "llamacpp" if es_gguf else "mlx", evaluar)
    return _al_conversar(total, cuenta, perfil), cuenta


def por_version(info: dict, clase: dict, modalidad: str | None, perfil: dict,
                evaluar) -> list[tuple[dict, dict, dict]]:
    """[(archivos, encaje, cuenta de chat o {})] de cada cuantización de un GGUF, de la preferida a la que menos."""
    from . import hf
    tamanos = _tamanos(info["archivos"])
    return [(plan, *_de_pesos(clase, modalidad, plan, tamanos, info, perfil, evaluar)) for plan in hf.planes_gguf(info)]


def _varios_modelos(clase: dict, archivos: list[dict]) -> bool:
    from . import hf
    return clase["formato"] == "gguf" and hf.son_modelos_distintos(
        {"archivos": archivos}, por_nombre=clase["tipo"] in ("imagen", "video"))


def elegir(info: dict, clase: dict, modalidad: str | None, perfil: dict, evaluar,
           preferido: str | None = None) -> tuple[dict, dict, dict]:
    """(archivos que descarga Brida, encaje, cuenta de chat o {}). De un GGUF con varias versiones, la mejor que cabe; si
    ninguna es segura, la mejor que cabría justa; si no cabe ninguna, la más pequeña. `preferido` pide una concreta; sin él, de varios modelos distintos no se
    elige ninguno.
    Lanza ValueError si el repositorio no trae ninguna completa."""
    from . import ajuste, hf
    if clase["formato"] != "gguf" or preferido:
        plan = hf.elegir_archivos(info, clase["formato"], preferido=preferido)
        return plan, *_de_pesos(clase, modalidad, plan, _tamanos(info["archivos"]), info, perfil, evaluar)
    versiones = por_version(info, clase, modalidad, perfil, evaluar)
    if _varios_modelos(clase, info["archivos"]):
        return versiones[0][0], _resultado("varios_modelos"), {}
    con_tamano = [v for v in versiones if v[1]["bytes"]]
    if comoda := next((v for v in con_tamano if v[1]["cabe"] and ajuste.comodo(v[2], _contexto_de(info))), None):
        return comoda
    for cabe in (True, None):
        mejor = next((v for v in con_tamano if v[1]["cabe"] is cabe), None)
        if mejor:
            return mejor
    return min(con_tamano or versiones, key=lambda v: v[0]["bytes"])


def _de_motor(ident: str | None, modalidad: str | None, bytes_: int, perfil: dict) -> dict:
    """Los pesos de una lista cerrada: salvo en la voz de mlx-audio, lo que usan lo decide su motor y no sus archivos."""
    if ident == "mlx-audio" and bytes_:
        return _al_generar("musica" if modalidad == "musica" else "audio_voz", bytes_, "", ident, tope_gib(perfil))
    return _resultado("sin_medida", bytes_=bytes_)


def de_hf(info: dict, perfil: dict, evaluar) -> tuple[dict | None, dict, dict]:
    """(archivos que descarga Brida o None, encaje, cuenta de chat o {}) de un repositorio con sus archivos, su
    configuración y la tarea de su modelo base ya leídos."""
    from . import descargas, hf, motores
    if catalogo := descargas._bloque_pesos_catalogo(str(info.get("repo") or "")):
        ident, bloque = catalogo
        modalidad = ((motores.registro().get(ident) or {}).get("modalidades") or [None])[0]
        return None, _de_motor(ident, modalidad, sum(int(a.get("bytes") or 0) for a in bloque["archivos"]), perfil), {}
    if hf.es_repo_componentes(info):
        return None, _resultado("piezas_sueltas"), {}
    clase = hf.clasificar(info)
    if clase["formato"] in FORMATOS_SIN_MOTOR:
        return None, _resultado("sin_motor"), {}
    modalidad = descargas._modalidad_preparada(info, clase)
    if clase["formato"] == "embeddings-mlx":   # cada servicio de búsqueda carga su modelo; los demás no se pueden usar
        try:
            descargas._veredicto_embeddings(clase, info, {"repo": info["repo"]}, modalidad)
        except descargas.SinMotorModalidad:
            return None, _resultado("sin_motor"), {}
    try:
        return elegir(info, clase, modalidad, perfil, evaluar)
    except (ValueError, KeyError, TypeError):   # p. ej. un GGUF con la segunda parte en otra carpeta
        return None, _resultado("sin_motor" if clase["formato"] == "gguf" else "sin_archivos"), {}


def del_plan(preparado: dict, perfil: dict, evaluar) -> tuple[dict, dict]:
    """(encaje, cuenta de chat o {}) de lo que va a bajar un plan (`descargas.preparar`), con las reglas de su lista."""
    if preparado.get("origen") == "civitai":
        return _de_archivo_civitai(preparado["archivo"], preparado.get("tipo"), preparado.get("modalidad"), perfil,
                                   evaluar)
    clase, bytes_ = preparado["clasificacion"], preparado.get("bytes") or 0
    if clase.get("formato") == "componente-comfyui":
        archivo = preparado["plan"]["archivos"][0]
        if clase.get("carpeta_comfyui") not in CARPETAS_MODELO:
            return _resultado("complemento", bytes_=bytes_), {}
        if not bytes_:
            return _resultado("sin_medida"), {}
        return _al_generar(preparado["modalidad"], bytes_, archivo, "comfyui", tope_gib(perfil)), {}
    if clase.get("formato") == "pesos-motor":
        return _de_motor(clase.get("motor"), preparado.get("modalidad"), bytes_, perfil), {}
    todos = preparado.get("archivos_repo") or []
    repositorio = {**preparado, "archivos": todos or preparado["archivos_info"]}
    if not preparado.get("archivo_pedido") and _varios_modelos(clase, todos):
        return _resultado("varios_modelos"), {}
    return _de_pesos(clase, preparado.get("modalidad"), preparado["plan"], _tamanos(preparado["archivos_info"]),
                     repositorio, perfil, evaluar)


def de_civitai(version: dict, tipo: str | None, modalidad: str | None, perfil: dict,
               evaluar) -> tuple[dict, dict]:
    """(encaje, cuenta de chat o {}) de una versión de Civitai: el archivo que se descarga y, si es un modelo completo, su memoria."""
    from . import civitai
    try:
        archivo = civitai.elegir_archivo(version)
    except ValueError:   # sin escaneo, sin huella o con un formato que puede ejecutar código
        archivos = [f for f in version.get("files") or [] if isinstance(f, dict)]
        suyo = next((f for f in archivos if f.get("primary")), archivos[0] if len(archivos) == 1 else {})
        return _resultado("no_descargable", bytes_=round((suyo.get("sizeKB") or 0) * 1024)), {}
    return _de_archivo_civitai(archivo, tipo, modalidad, perfil, evaluar)


def _de_archivo_civitai(archivo: dict, tipo: str | None, modalidad: str | None, perfil: dict,
                        evaluar) -> tuple[dict, dict]:
    total = round(float(archivo.get("sizeKB") or 0) * 1024)
    if not total:   # el archivo está, pero no se sabe cuánto ocupa
        return _resultado("sin_medida"), {}
    if tipo not in TIPOS_CIVITAI:
        return _resultado("complemento", bytes_=total), {}
    tope = tope_gib(perfil)
    if modalidad in ("imagen", "video"):
        return _al_generar(modalidad, total, archivo.get("name") or "", "comfyui", tope), {}
    if modalidad in ("texto", "multimodal") and archivo["formato"] == "gguf":
        cuenta = cuenta_chat({}, {}, total / GIB, "llamacpp", evaluar)
        return _al_conversar(total, cuenta, perfil), cuenta
    return _resultado("sin_medida", bytes_=total), {}


# ── Lo ya comprobado ──────────────────────────────────────────────────────────────────────────────────────────

def _huella(perfil: dict) -> str:
    return f"{REGLAS}|{perfil.get('techo_wired_gib')}|{perfil.get('wired_reposo_gib')}"


def _ruta() -> str:
    from . import rutas
    return rutas.estado("encaje-hf.json")


def guardados(peticiones: list[dict], perfil: dict) -> dict[str, dict]:
    """{repo: encaje} de lo que ya se comprobó y sigue valiendo: el Mac es el mismo, y el repositorio no ha cambiado o se
    miró hace menos de un día. Uno que entonces no se podía juzgar se mira otra vez en cuanto cambia: puede que su autor
    aún lo estuviera subiendo."""
    from . import util
    datos = util.leer_json(_ruta(), {})
    salida = {}
    for p in peticiones:
        fila = datos.get(p["repo"]) if isinstance(datos, dict) and p.get("actualizado") else None
        if not isinstance(fila, dict) or fila.get("huella") != _huella(perfil) or not isinstance(fila.get("encaje"), dict) \
                or not isinstance(fila.get("fecha"), (int, float)):
            continue
        sin_cambios = fila.get("actualizado") == p["actualizado"]
        if util.reciente(fila["fecha"], CADUCIDAD_S if sin_cambios else VALE_AUNQUE_CAMBIE_S) \
                and (sin_cambios or fila["encaje"].get("cabe") is not None):
            salida[p["repo"]] = fila["encaje"]
    return salida


def guardar(nuevos: dict[str, tuple[str, dict]], perfil: dict) -> None:
    """Apunta `{repo: (actualizado, encaje)}`. Sin permiso de escritura se vuelve a comprobar la próxima vez."""
    from . import util
    if not nuevos:
        return
    try:
        with util.cerrojo(_ruta() + ".lock", plazo_s=2.0):   # la app pregunta por dos grupos a la vez
            datos = util.leer_json(_ruta(), {})
            datos = datos if isinstance(datos, dict) else {}
            for repo, (actualizado, encaje) in nuevos.items():
                datos[repo] = {"huella": _huella(perfil), "actualizado": actualizado, "fecha": time.time(), "encaje": encaje}
            if len(datos) > MAX_GUARDADOS:
                datos = dict(sorted(datos.items(), key=lambda kv: -float(kv[1].get("fecha") or 0))[:MAX_GUARDADOS])
            util.guardar_json(_ruta(), datos)
    except (OSError, ValueError, RuntimeError, AttributeError, TypeError):
        pass
