"""Perfil de inferencia por modelo, presets y validación de rangos por motor.

Los perfiles son datos locales, sin prompts ni respuestas: solo parámetros de muestreo,
contexto, prompt de sistema y plantilla. El archivo se escribe de forma atómica con
permisos 0600 y, con `GESTOR_PRUEBA`, vive en el estado aislado (`rutas.estado`).

Un perfil guardado nunca confía en lo que viene de la interfaz: `validar` comprueba
claves conocidas, tipos, rangos del motor, longitud de texto y coherencia entre
contexto y máximo de tokens. Un campo desconocido se descarta con su motivo.
"""

from __future__ import annotations

import contextlib
import json
import os
import re
import tempfile

from . import avisos, rutas, util

ARCHIVO = "perfiles-inferencia.json"
VERSION = 1
CAMPOS = frozenset(
    {
        "temperatura",
        "top_p",
        "top_k",
        "repeticion",
        "contexto",
        "max_tokens",
        "sistema",
        "plantilla",
        "origen_plantilla",
        "origen",
        "origen_contexto",
        "motor",
        "contexto_modelo",
        "min_p",
        "semilla",
        "presencia",
        "frecuencia",
    }
)
# Tope de perfiles guardados. Un catálogo local tiene del orden de decenas de modelos;
# 200 deja margen sin permitir que un archivo hostil crezca sin límite.
MAX_PERFILES = 200

# Familias con capacidades distintas. Un motor nuevo cae en `GENERICO`, nunca en
# un perfil laxo: los rangos sedeclaran por familia, no por nombre de modelo.
_RANGOS = {
    "mlx": dict(
        temperatura=(0.0, 2.0),
        top_p=(0.01, 1.0),
        top_k=(0, 512),
        repeticion=(1.0, 2.0),
        min_p=(0.0, 1.0),
        semilla=(-1, 2_147_483_647),
        presencia=(-2.0, 2.0),
        frecuencia=(-2.0, 2.0),
        # Tope absoluto de la familia; el tope efectivo lo pone `validar` con el
        # contexto publicado por el modelo (nunca un máximo fijo de 65 536).
        contexto=(512, 1_048_576),
        max_tokens=(1, 1_048_576),
        admite_top_k=False,
        admite_repeticion=True,
        admite_min_p=True,
        admite_semilla=True,
        admite_penalizaciones=True,
    ),
    "gguf": dict(
        temperatura=(0.0, 2.0),
        top_p=(0.0, 1.0),
        top_k=(0, 256),
        repeticion=(1.0, 1.5),
        min_p=(0.0, 1.0),
        semilla=(-1, 2_147_483_647),
        presencia=(-2.0, 2.0),
        frecuencia=(-2.0, 2.0),
        contexto=(512, 1_048_576),
        max_tokens=(1, 16_384),
        admite_top_k=True,
        admite_repeticion=True,
        admite_min_p=True,
        admite_semilla=True,
        admite_penalizaciones=True,
    ),
    "servidor": dict(
        temperatura=(0.0, 2.0),
        top_p=(0.01, 1.0),
        top_k=(0, 128),
        repeticion=(1.0, 1.5),
        min_p=(0.0, 1.0),
        semilla=(-1, 2_147_483_647),
        presencia=(-2.0, 2.0),
        frecuencia=(-2.0, 2.0),
        contexto=(512, 1_048_576),
        max_tokens=(1, 8_192),
        admite_top_k=True,
        admite_repeticion=True,
        admite_min_p=True,
        admite_semilla=True,
        admite_penalizaciones=True,
    ),
    "audio": dict(
        temperatura=(0.0, 1.0),
        top_p=(0.01, 1.0),
        top_k=(0, 0),
        repeticion=(1.0, 1.2),
        min_p=(0.0, 1.0),
        semilla=(-1, 2_147_483_647),
        presencia=(-2.0, 2.0),
        frecuencia=(-2.0, 2.0),
        contexto=(512, 32_768),
        max_tokens=(1, 4_096),
        admite_top_k=False,
        admite_repeticion=False,
        admite_min_p=False,
        admite_semilla=False,
        admite_penalizaciones=False,
    ),
    "generacion": dict(
        temperatura=(0.0, 2.0),
        top_p=(0.0, 1.0),
        top_k=(0, 0),
        repeticion=(1.0, 1.5),
        min_p=(0.0, 1.0),
        semilla=(-1, 2_147_483_647),
        presencia=(-2.0, 2.0),
        frecuencia=(-2.0, 2.0),
        contexto=(512, 16_384),
        max_tokens=(1, 4_096),
        admite_top_k=False,
        admite_repeticion=False,
        admite_min_p=False,
        admite_semilla=False,
        admite_penalizaciones=False,
    ),
}
_FAMILIA = {
    "omlx": "mlx",
    "mlx-serve": "mlx",
    "mlx-vlm": "mlx",
    "rapid-mlx": "mlx",
    "atomic": "mlx",
    "vllm-mlx": "mlx",
    "strata": "mlx",
    "uzu": "uzu",
    "laya-mlx": "mlx",
    "llamacpp": "gguf",
    "llamacpp-prism": "gguf",
    "qwegn": "gguf",
    "splash": "gguf",
    "megakernel": "gguf",
    "mtplx": "servidor",
    "ollama": "servidor",
    "whisper-cpp": "audio",
    "haru-mlx": "audio",
    "llamacpp-sherry": "audio",
    "acestep": "audio",
    "yue": "audio",
    "acemusic": "audio",
    "seed-vc": "audio",
    "rvc": "audio",
    "mlx-audio": "audio",
    "egemma": "generacion",
    "comfyui": "generacion",
    "mflux": "generacion",
    "fastvideo": "generacion",
    "magnitude": "generacion",
    "idol-sdk": "servidor",
}

# Con qué muestreo empieza un modelo del que no consta lo que recomienda su autor (`del_autor`). Los de imagen y voz no
# publican un muestreo de tokens comparable: valores neutros.
_DEFECTOS = {
    "mlx": dict(temperatura=0.2, top_p=0.9, top_k=0, repeticion=1.05),
    "gguf": dict(temperatura=0.2, top_p=0.9, top_k=40, repeticion=1.05),
    "servidor": dict(temperatura=0.2, top_p=0.9, top_k=20, repeticion=1.05),
    "audio": dict(temperatura=0.0, top_p=1.0, top_k=0, repeticion=1.0),
    "generacion": dict(temperatura=0.7, top_p=1.0, top_k=0, repeticion=1.0),
}
# uzu admite temperatura, top_p, top_k y semilla; ignora repetición, min_p y penalizaciones.
_RANGOS["uzu"] = {**_RANGOS["mlx"], "admite_top_k": True, "admite_repeticion": False, "admite_min_p": False,
                  "admite_penalizaciones": False}
_DEFECTOS["uzu"] = dict(temperatura=0.2, top_p=0.9, top_k=0, repeticion=1.0)
# Valores neutros de los campos nuevos: no cambian el muestreo salvo que la persona los edite.
_NEUTROS = dict(min_p=0.0, semilla=-1, presencia=0.0, frecuencia=0.0)
_PRESETS = (
    ("equilibrado", "Valores estándar, útiles para casi todo."),
    ("preciso", "Respuestas cortas y deterministas."),
    ("creativo", "Más variedad sin perder coherencia."),
    ("codigo", "Respuestas más estables y contexto amplio para código."),
)
_CAMBIOS_PRESET = {
    "equilibrado": dict(temperatura=0.2, top_p=0.9, top_k=40, repeticion=1.05),
    "preciso": dict(temperatura=0.0, top_p=1.0, top_k=0, repeticion=1.0),
    "creativo": dict(temperatura=0.85, top_p=0.95, top_k=60, repeticion=1.02),
    "codigo": dict(temperatura=0.1, top_p=0.9, top_k=20, repeticion=1.05),
}
_ORIGENES = frozenset({"recomendado", "medido", "manual"}) | {
    f"preset:{nombre}" for nombre, _ in _PRESETS
}
_CONTROL = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")


class PresetDesconocido(ValueError):
    """Un nombre de preset que no está en la lista cerrada."""


def familia(motor: str | None) -> str:
    return _FAMILIA.get(motor or "", "servidor")


def limites(motor: str | None) -> dict:
    return dict(_RANGOS[familia(motor)])


def presets() -> list[dict]:
    return [{"nombre": nombre, "detalle": detalle} for nombre, detalle in _PRESETS]


def defectos(spec: dict, motor: str | None = None) -> dict:
    """Los valores de partida de Brida para ese motor, con el contexto medido si el backend lo publica."""
    motor = motor or spec.get("motor") or "omlx"
    fam = familia(motor)
    medido = spec.get("contexto_medido")
    contexto = (
        medido if isinstance(medido, int) and medido > 0 else spec.get("contexto")
    )
    if not isinstance(contexto, int) or contexto <= 0:
        contexto = 32_768
    lim = limites(motor)
    contexto = max(lim["contexto"][0], min(lim["contexto"][1], contexto))
    # Lo que publica su autor manda: es con lo que arranca el motor, así que la pantalla, el chat y los programas coinciden.
    autor = del_autor(spec)
    valores = {**_DEFECTOS[fam], **_NEUTROS, **({"repeticion": 1.0, **autor} if autor else {})}
    valores.update(
        {
            "contexto": contexto,
            # El máximo de tokens no supera la mitad de la ventana ni 4K: deja sitio al historial.
            "max_tokens": max(
                1, min(lim["max_tokens"][1], max(1, contexto // 2), 4096)
            ),
            "sistema": "",
            "plantilla": "",
            "origen_plantilla": "motor",
            "origen": "recomendado",
            "origen_contexto": "medido"
            if isinstance(medido, int) and medido > 0
            else "recomendado",
            "motor": motor,
            "contexto_modelo": contexto,
        }
    )
    if not lim["admite_top_k"]:
        valores["top_k"] = 0
    if not lim["admite_repeticion"]:
        valores["repeticion"] = 1.0
    return valores


_DEL_AUTOR = {"temperature": "temperatura", "top_p": "top_p", "top_k": "top_k", "min_p": "min_p",
              "repetition_penalty": "repeticion"}


def del_autor(spec: dict) -> dict | None:
    """El muestreo que publica el autor del modelo (`generation_config.json` o su ficha), leído al darlo de alta; `None` si
    no consta. Es del modelo, no del motor: si solo lo guarda la ficha de otro de sus motores, vale igual."""
    fichas = [spec, *(m for m in (spec.get("motores") or {}).values() if isinstance(m, dict))]
    muestreo = next((f["sampling"] for f in fichas if isinstance(f.get("sampling"), dict) and f["sampling"]), None)
    if muestreo is None:
        return None
    return {nuestro: muestreo[suyo] for suyo, nuestro in _DEL_AUTOR.items()
            if isinstance(muestreo.get(suyo), (int, float)) and not isinstance(muestreo[suyo], bool)} or None


_FUENTES_MUESTREO = ("generation_config", "gguf", "ficha")


def del_autor_fuente(spec: dict) -> str | None:
    """De dónde salió el muestreo del autor: `generation_config`, `gguf` o `ficha`; `None` si no lo hay. Un catálogo
    anterior a estas claves guardaba la frase de la ficha o nada (siempre era `generation_config.json`)."""
    fichas = [spec, *(m for m in (spec.get("motores") or {}).values() if isinstance(m, dict))]
    for ficha in fichas:
        if not (isinstance(ficha.get("sampling"), dict) and ficha["sampling"]):
            continue
        fuente = ficha.get("sampling_fuente")
        if fuente in _FUENTES_MUESTREO:
            return fuente
        return "ficha" if isinstance(fuente, str) and "ficha" in fuente.lower() else "generation_config"
    return None


def _error(codigo: str, campo: str, mensaje: str) -> dict:
    return {"codigo": codigo, "campo": campo, "mensaje": mensaje}


def validar(
    perfil: dict, motor: str | None, contexto_modelo: int | None = None
) -> tuple[dict | None, dict | None]:
    """Devuelve `(perfil_normalizado, None)` o `(None, error)`; nunca lanza."""
    if not isinstance(perfil, dict):
        return None, _error("forma", "perfil", "El perfil no es un objeto.")
    desconocidos = sorted(set(perfil) - CAMPOS)
    if desconocidos:
        return None, _error(
            "campo_desconocido",
            desconocidos[0],
            f"El campo «{desconocidos[0]}» no pertenece a un perfil de Brida.",
        )
    lim = limites(motor)
    resultado = dict(perfil)
    for campo, (minimo, maximo) in (
        ("temperatura", lim["temperatura"]),
        ("top_p", lim["top_p"]),
        ("top_k", lim["top_k"]),
        ("repeticion", lim["repeticion"]),
        ("min_p", lim["min_p"]),
        ("semilla", lim["semilla"]),
        ("presencia", lim["presencia"]),
        ("frecuencia", lim["frecuencia"]),
        ("contexto", lim["contexto"]),
        ("max_tokens", lim["max_tokens"]),
    ):
        valor = resultado.get(campo)
        if isinstance(valor, bool) or not isinstance(valor, (int, float)):
            return None, _error("tipo", campo, f"«{campo}» debe ser un número.")
        if isinstance(valor, float) and (
            valor != valor or valor in (float("inf"), float("-inf"))
        ):
            return None, _error("rango", campo, f"«{campo}» debe ser finito.")
        if not minimo <= valor <= maximo:
            return None, _error(
                "rango",
                campo,
                f"«{campo}» debe estar entre {minimo} y {maximo} para este motor.",
            )
        if campo in ("top_k", "semilla", "contexto", "max_tokens"):
            resultado[campo] = int(valor)
    if not lim["admite_top_k"] and resultado["top_k"] != 0:
        return None, _error(
            "no_admitido", "top_k", "Este motor no admite top-k; déjalo en 0."
        )
    if not lim["admite_repeticion"] and resultado["repeticion"] != 1.0:
        return None, _error(
            "no_admitido",
            "repeticion",
            "Este motor no admite penalización de repetición.",
        )
    for campo, admitido, neutro in (
        ("min_p", lim["admite_min_p"], _NEUTROS["min_p"]),
        ("semilla", lim["admite_semilla"], _NEUTROS["semilla"]),
        ("presencia", lim["admite_penalizaciones"], _NEUTROS["presencia"]),
        ("frecuencia", lim["admite_penalizaciones"], _NEUTROS["frecuencia"]),
    ):
        if not admitido and resultado[campo] != neutro:
            return None, _error(
                "no_admitido", campo, f"Este motor no admite «{campo}»."
            )
    tope = min(lim["contexto"][1], contexto_modelo or lim["contexto"][1])
    if resultado["contexto"] > tope:
        return None, _error(
            "rango",
            "contexto",
            f"El modelo admite como mucho {tope} tokens de contexto.",
        )
    if resultado["max_tokens"] > resultado["contexto"]:
        return None, _error(
            "rango", "max_tokens", "El máximo de tokens no puede superar el contexto."
        )
    for campo, maximo in (("sistema", 8000), ("plantilla", 16_000)):
        texto = resultado.get(campo, "")
        if not isinstance(texto, str):
            return None, _error("tipo", campo, f"«{campo}» debe ser texto.")
        if len(texto) > maximo:
            return None, _error(
                "longitud", campo, f"«{campo}» supera {maximo} caracteres."
            )
        if _CONTROL.search(texto):
            return None, _error(
                "caracter", campo, f"«{campo}» contiene caracteres de control."
            )
    if resultado.get("origen_plantilla", "motor") not in (
        "motor",
        "tokenizer",
        "gguf",
        "usuario",
    ):
        return None, _error(
            "forma", "origen_plantilla", "Origen de plantilla desconocido."
        )
    if resultado.get("origen", "manual") not in _ORIGENES:
        return None, _error("forma", "origen", "Origen del perfil desconocido.")
    if resultado.get("origen_contexto", "recomendado") not in ("medido", "recomendado"):
        return None, _error(
            "forma", "origen_contexto", "Origen del contexto desconocido."
        )
    resultado.setdefault("origen_plantilla", "motor")
    resultado.setdefault("origen", "manual")
    resultado["motor"] = motor
    resultado["contexto_modelo"] = tope
    return resultado, None


def aplicar_preset(perfil: dict, nombre: str) -> dict:
    if nombre not in _CAMBIOS_PRESET:
        raise PresetDesconocido(f"Preajuste desconocido: {nombre}")
    resultado = dict(perfil)
    for campo, valor in _CAMBIOS_PRESET[nombre].items():
        if campo == "top_k" and not limites(perfil.get("motor"))["admite_top_k"]:
            continue
        resultado[campo] = valor
    resultado["origen"] = f"preset:{nombre}"
    return resultado


def _leer_documento() -> dict:
    """El documento de perfiles. Si está dañado se guarda aparte, se dice y se empieza otro. Si es de otra versión de
    Brida va vacío y con `otra_version`: se queda en su sitio, por si se vuelve a ella, hasta que haya que escribir. Si el
    disco no deja leerlo ni apartarlo, va vacío y con `error`, y entonces no se escribe encima."""
    vacio = {"version_contrato": VERSION, "perfiles": {}, "activo": None}
    ruta = rutas.estado(ARCHIVO)
    try:
        documento = _leer_archivo(ruta)
        if documento is None:
            documento = _apartar(ruta) or vacio
    except FileNotFoundError:
        return vacio
    except OSError as exc:
        return {**vacio, "error": f"No se pudo leer el archivo de perfiles: {type(exc).__name__}"}
    if _de_otra_version(documento):
        return {**vacio, "error": "Los perfiles los guardó otra versión de Brida y esta no los entiende. Si guardas uno, se empieza un archivo nuevo y el anterior queda aparte.", "otra_version": True}
    return documento


def _leer_archivo(ruta: str) -> dict | None:
    """El documento tal cual, o `None` si está dañado."""
    try:
        with open(ruta, "r", encoding="utf-8") as fh:
            datos = json.load(fh)
    except (ValueError, RecursionError):
        return None
    if not isinstance(datos, dict) or "version_contrato" not in datos:
        return None
    return datos if _de_otra_version(datos) or isinstance(datos.get("perfiles") or {}, dict) else None


def _de_otra_version(documento: dict) -> bool:
    return documento.get("version_contrato") != VERSION


def _apartar(ruta: str, *, otra_version: bool = False) -> dict | None:
    """Guarda aparte el archivo si, releído con el cerrojo, sigue dañado (o es de otra versión, si se pide). Si otro
    proceso ya lo ha arreglado, devuelve lo que hay."""
    with util.cerrojo(ruta + ".lock"):
        documento = _leer_archivo(ruta)
        if documento is not None and not (otra_version and _de_otra_version(documento)):
            return documento
        avisos.apartar_danado(ruta, "perfiles_apartados")
    return None


def leer() -> dict:
    """Lee y valida TODOS los perfiles: uno corrupto se descarta sin afectar a los demás."""
    documento = _leer_documento()
    crudos = documento.get("perfiles")
    if not isinstance(crudos, dict):
        crudos = {}
    buenos, descartados = {}, []
    for ident, perfil in crudos.items():
        if not isinstance(ident, str) or not re.fullmatch(
            r"[A-Za-z0-9_./:@-]{1,200}", ident
        ):
            descartados.append(str(ident))
            continue
        valido, error = validar(
            perfil,
            perfil.get("motor") if isinstance(perfil, dict) else None,
            perfil.get("contexto_modelo") if isinstance(perfil, dict) else None,
        )
        if error:
            descartados.append(ident)
            continue
        buenos[ident] = valido
    activo = documento.get("activo")
    if activo not in buenos:
        activo = None
    resultado = {"version_contrato": VERSION, "perfiles": buenos, "activo": activo}
    if descartados:
        resultado["descartados"] = descartados
    if documento.get("error"):
        resultado["error"] = documento["error"]
    if documento.get("otra_version"):
        resultado["otra_version"] = True
    return resultado


def _escribir(documento: dict) -> None:
    directorio = rutas.ESTADO
    os.makedirs(directorio, exist_ok=True)
    ruta = rutas.estado(ARCHIVO)
    fd, temporal = tempfile.mkstemp(prefix=".perfiles-", dir=directorio)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            os.chmod(temporal, 0o600)
            json.dump(documento, fh, ensure_ascii=False, indent=2, sort_keys=True)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(temporal, ruta)
        os.chmod(ruta, 0o600)
    finally:
        if os.path.exists(temporal):
            os.unlink(temporal)


def _escribir_seguro(documento: dict, previo: dict) -> dict | None:
    """Escritura atómica con error acotado: nunca filtra rutas ni deja el archivo a medias. Si lo que hay (`previo`) es de
    otra versión, antes se guarda aparte."""
    try:
        if previo.get("otra_version"):
            with contextlib.suppress(FileNotFoundError):
                _apartar(rutas.estado(ARCHIVO), otra_version=True)
        _escribir(documento)
    except OSError:
        return _error(
            "escritura", "archivo", "No se pudo guardar el archivo de perfiles."
        )
    return None


def _error_archivo(documento: dict) -> dict | None:
    """El error que impide escribir: con el disco sin dejar leer el archivo, guardar borraría lo que tuviera."""
    if not documento.get("error") or documento.get("otra_version"):
        return None
    return _error("lectura", "archivo", documento["error"])


def guardar(ident: str, perfil: dict) -> tuple[dict | None, dict | None]:
    """Guarda un perfil de un modelo del catálogo.

    `motor` y `contexto_modelo` se derivan del catálogo local: la interfaz nunca
    puede fijarlos, porque son los que describen al modelo instalado.
    """
    if not isinstance(ident, str) or not re.fullmatch(
        r"[A-Za-z0-9_./:@-]{1,200}", ident
    ):
        return None, _error("ident", "id", "Identificador de modelo no válido.")
    from . import estado as _estado

    spec = _estado.catalogo().get(ident)
    if not isinstance(spec, dict):
        return None, _error("modelo", "id", "Ese modelo no está en el catálogo local.")
    motor = spec.get("motor") or "omlx"
    base = defectos(spec, motor)
    documento = _leer_documento()
    fallo = _error_archivo(documento)
    if fallo:
        return None, fallo
    crudos = documento.get("perfiles")
    perfiles = dict(crudos) if isinstance(crudos, dict) else {}
    if ident not in perfiles and len(perfiles) >= MAX_PERFILES:
        return None, _error(
            "limite", "id", f"El gestor ya tiene {MAX_PERFILES} perfiles guardados."
        )
    # Se descartan las claves que antes fiaban del cliente: solo el catálogo manda.
    entregado = (
        {k: v for k, v in perfil.items() if k not in ("motor", "contexto_modelo")}
        if isinstance(perfil, dict)
        else perfil
    )
    valido, error = validar(entregado, motor, base["contexto_modelo"])
    if error:
        return None, error
    perfiles[ident] = valido
    error = _escribir_seguro(
        {
            "version_contrato": VERSION,
            "perfiles": perfiles,
            "activo": documento.get("activo")
            if documento.get("activo") in perfiles
            else None,
        },
        documento,
    )
    if error:
        return None, error
    return valido, None


def activar(ident: str) -> tuple[bool, dict | None]:
    documento = _leer_documento()
    fallo = _error_archivo(documento)
    if fallo:
        return False, fallo
    perfiles = documento.get("perfiles") or {}
    if ident not in perfiles:
        return False, _error(
            "no_encontrado", "id", "Ese modelo no tiene un perfil guardado."
        )
    error = _escribir_seguro(
        {"version_contrato": VERSION, "perfiles": perfiles, "activo": ident}, documento
    )
    if error:
        return False, error
    return True, None


def restablecer(ident: str) -> dict | None:
    """Quita el perfil guardado y, si era el activo, deja el estado sin activo."""
    documento = _leer_documento()
    fallo = _error_archivo(documento)
    if fallo:
        return fallo
    perfiles = dict(documento.get("perfiles") or {})
    perfiles.pop(ident, None)
    return _escribir_seguro(
        {
            "version_contrato": VERSION,
            "perfiles": perfiles,
            "activo": None
            if documento.get("activo") == ident
            else documento.get("activo"),
        },
        documento,
    )


def listado(modelos: dict | None = None) -> dict:
    """Contrato de lectura para la app: perfiles efectivos, presets y límites usados. `error` es que el disco no deja
    leerlos; con los de otra versión de Brida se puede trabajar, y van en `aviso`. `sin_modelo` son los guardados de
    modelos que ya no están: siguen siendo de la persona, y una copia de seguridad tiene que llevarlos."""
    estado = leer()
    otra_version = estado.get("otra_version")
    perfiles, motores = [], {}
    for ident, spec in (modelos or {}).items():
        if not isinstance(spec, dict):
            continue
        motor = spec.get("motor") or "omlx"
        base = defectos(spec, motor)
        guardado = estado["perfiles"].get(ident)
        efectivo = {**base, **guardado} if guardado else base
        valido, error = validar(efectivo, motor, base["contexto_modelo"])
        if error:
            valido, _ = validar(base, motor, base["contexto_modelo"])
        motores[motor] = limites(motor)
        perfiles.append(
            {
                "id": ident,
                "nombre": spec.get("nombre") or ident,
                "motor": motor,
                "modalidad": spec.get("modalidad") or "texto",
                "perfil": valido,
                "autor": del_autor(spec),
                "autor_fuente": del_autor_fuente(spec),
                "personalizado": guardado is not None,
                "activo": estado["activo"] == ident,
            }
        )
    perfiles.sort(key=lambda fila: fila["nombre"].lower())
    respuesta = {
        "version_contrato": VERSION,
        "error": None if otra_version else estado.get("error"),
        "perfiles": perfiles,
        "presets": presets(),
        "limites": motores,
    }
    if estado.get("descartados"):
        respuesta["descartados"] = estado["descartados"]
    sin_modelo = [{"id": ident, "perfil": perfil} for ident, perfil in sorted(estado["perfiles"].items())
                  if not isinstance((modelos or {}).get(ident), dict)]
    if sin_modelo:
        respuesta["sin_modelo"] = sin_modelo
    if otra_version:
        respuesta["aviso"] = _error("otra_version", "archivo", estado["error"])
    return respuesta


def parametros_para(ident: str, spec: dict) -> dict:
    """Perfil efectivo que consumen el chat y los harnesses, sin metadatos de persistencia."""
    estado = leer()
    motor = spec.get("motor") or "omlx"
    base = defectos(spec, motor)
    guardado = estado["perfiles"].get(ident)
    efectivo = {**base, **guardado} if guardado else base
    valido, error = validar(efectivo, motor, base["contexto_modelo"])
    if error:
        valido = base
    lim = limites(motor)
    parametros = {
        "modelo": ident,
        "motor": motor,
        "temperatura": valido["temperatura"],
        "top_p": valido["top_p"],
        "contexto": valido["contexto"],
        "max_tokens": valido["max_tokens"],
        "sistema": valido["sistema"],
        "plantilla": valido["plantilla"],
        "origen_plantilla": valido["origen_plantilla"],
        "origen": valido["origen"],
        "activo": estado["activo"] == ident,
    }
    if lim["admite_top_k"]:
        parametros["top_k"] = valido["top_k"]
    if lim["admite_repeticion"]:
        parametros["repeticion"] = valido["repeticion"]
    if lim["admite_min_p"]:
        parametros["min_p"] = valido["min_p"]
    if lim["admite_semilla"]:
        parametros["semilla"] = valido["semilla"]
    if lim["admite_penalizaciones"]:
        parametros["presencia"] = valido["presencia"]
        parametros["frecuencia"] = valido["frecuencia"]
    return parametros
