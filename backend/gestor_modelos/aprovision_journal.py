"""Journal durable de transiciones del autoaprovisionamiento.

Se escribe bajo `util.cerrojo` con plazo; `de` se deriva dentro del cerrojo, con idempotencia por clave y la tabla
`transicion_permitida` del contrato. Leer nunca escribe: un corte final se ignora y el siguiente escritor lo aparta
a `*.corrupto-<fecha>`; la corrupción interior exige `cuarentena`. La rotación pliega estado, secuencia y claves en
`<ruta>.punto.json`, y una caché por proceso (inodo, tamaño y punto) solo lee las líneas nuevas.
"""

from __future__ import annotations

import copy
import datetime as _dt
import os
import stat
import threading
from contextlib import contextmanager, suppress

from . import util

from .aprovision_contrato import (
    ErrorContrato, crear_carpeta, dumps_json, escribir_atomico, fallo, fallo_io, leer_bytes, normalizar_estado,
    parsear_json, redactar, sincronizar, sincronizar_carpeta, transicion_permitida, validar_entero, validar_fecha,
    validar_id, validar_json_libre, validar_sha256, validar_texto,
)

VERSION_ESQUEMA, MAX_REGISTRO, MAX_REGISTROS, MAX_SEGMENTO, MAX_CLAVES, PLAZO_CERROJO = 1, 8192, 500, 1 << 20, 1000, 5.0
CLAVES_TRANSICION = ("version_esquema", "secuencia", "fecha", "elemento", "de", "a", "motivo", "datos",
                     "clave_idempotencia", "job_id", "intento", "huella")
_CACHE, _CACHE_LOCK, _SIN_DE = {}, threading.Lock(), object()

@contextmanager
def _cerrojo(ruta: str, plazo):
    plazo = PLAZO_CERROJO if plazo is None else plazo
    if isinstance(plazo, bool) or not isinstance(plazo, (int, float)) or not 0 <= plazo <= 600:
        fallo("tipo", "plazo debe ser un número de segundos entre 0 y 600", "plazo")
    crear_carpeta(os.path.dirname(os.path.abspath(ruta)))
    ruta_cerrojo = ruta + ".lock"

    def abrir():
        fd = os.open(ruta_cerrojo, os.O_RDWR | os.O_CREAT | os.O_CLOEXEC, 0o600)
        try:
            os.fchmod(fd, 0o600)
        except OSError:
            with suppress(OSError):
                os.close(fd)
            raise
        return fd

    cerrojo = util.cerrojo(ruta_cerrojo, plazo_s=plazo, abridor=abrir)
    try:
        cerrojo.__enter__()
    except util.ErrorAperturaCerrojo as error:
        fallo_io(error.causa, ruta_cerrojo)
    try:
        if not cerrojo.adquirido:
            fallo("ocupado", f"otro proceso retiene el journal más de {plazo} s", ruta)
        yield
    finally:
        cerrojo.__exit__(None, None, None)

def _identidad(ruta: str):
    try:
        st = os.stat(ruta)
    except FileNotFoundError:
        return None
    except OSError as error:
        fallo_io(error, ruta)
    return st if stat.S_ISREG(st.st_mode) else fallo("io", "no es un archivo regular", ruta)

def _punto(ruta: str) -> dict:
    crudo = leer_bytes(ruta + ".punto.json", 16 << 20)
    if crudo is None:
        return {"version_esquema": VERSION_ESQUEMA, "secuencia": 0, "estados": {}, "claves": {}}
    try:
        punto = parsear_json(crudo, ruta)
        if set(punto) != {"version_esquema", "secuencia", "estados", "claves"} or punto["version_esquema"] != 1:
            raise TypeError("claves o versión inesperadas")
        validar_entero(punto["secuencia"], "secuencia")
        for nombre, info in [*punto["estados"].items(), *punto["claves"].items()]:
            validar_id(info.get("elemento", nombre))
            normalizar_estado(info.get("estado", info.get("a")))
            validar_entero(info["secuencia"], "secuencia", 1)
    except (ErrorContrato, TypeError, KeyError, AttributeError) as error:
        fallo("journal_corrupto", f"punto de control ilegible: {error}", ruta)
    return punto

def _validar_transicion(datos) -> dict:
    """Registro completo y normalizado; su serialización no supera MAX_REGISTRO bytes."""
    if not isinstance(datos, dict) or set(datos) - set(CLAVES_TRANSICION):
        fallo("clave_desconocida", "se esperaba un objeto con las claves de una transición", "transicion")
    if {"elemento", "de", "a"} - set(datos):  # registro sin elemento, de o a: error tipado, nunca KeyError
        fallo("campo_ausente", "falta elemento, de o a", "transicion")
    version = validar_entero(datos.get("version_esquema"), "version_esquema")
    if version != VERSION_ESQUEMA:
        fallo("version_futura" if version > VERSION_ESQUEMA else "valor", f"version_esquema {version}", "version")
    opcional = datos.get  # campos opcionales; los obligatorios se indexan
    registro = {
        "version_esquema": VERSION_ESQUEMA, "secuencia": validar_entero(opcional("secuencia"), "secuencia", 1),
        "fecha": validar_fecha(opcional("fecha"), "fecha", obligatorio=True),
        "elemento": validar_id(datos["elemento"], "elemento"),
        "de": None if datos["de"] is None else normalizar_estado(datos["de"], "de"),
        "a": normalizar_estado(datos["a"], "a"), "motivo": validar_texto(opcional("motivo"), "motivo"),
        "datos": validar_json_libre({} if opcional("datos") is None else datos["datos"], "datos", secretos=False),
        "clave_idempotencia": validar_id(opcional("clave_idempotencia"), "clave_idempotencia", nulo=True),
        "job_id": validar_id(opcional("job_id"), "job_id", nulo=True),
        "intento": None if opcional("intento") is None else validar_entero(datos["intento"], "intento", 1, 1000),
        "huella": validar_sha256(opcional("huella"), "huella"),
    }
    if not isinstance(registro["datos"], dict) or registro["de"] == registro["a"]:
        fallo("valor", "datos debe ser un objeto y la transición debe cambiar de estado", "transicion")
    if len(dumps_json(registro).encode("utf-8")) > MAX_REGISTRO:
        fallo("tamano", f"la transición supera {MAX_REGISTRO} bytes", "transicion")
    return registro

def _aplicar(vigente: dict, claves: dict, registro: dict, ruta: str) -> None:
    previo = (vigente.get(registro["elemento"]) or {}).get("estado")
    if registro["de"] != previo:
        fallo("journal_corrupto", f"«{registro['elemento']}» pasa de {registro['de']} pero estaba en {previo}", ruta)
    vigente[registro["elemento"]] = {k: registro[k] for k in ("fecha", "secuencia")} | {"estado": registro["a"]}
    if registro["clave_idempotencia"]:
        claves[registro["clave_idempotencia"]] = {k: registro[k] for k in ("elemento", "a", "secuencia")}

def estado_actual(registros: list, base: dict | None = None) -> dict:
    """Pliega transiciones sobre `base` (estados del punto de control); incoherencia → `journal_corrupto`."""
    vigente = copy.deepcopy(base or {})
    for registro in registros:
        try:
            _aplicar(vigente, {}, {"clave_idempotencia": None, "secuencia": None, "fecha": None, **registro}, "")
        except (KeyError, TypeError):
            fallo("journal_corrupto", "registro sin elemento, de o a", "journal")
    return vigente

def _plegar(c: dict, crudo: bytes, ruta: str, *, tolerante: bool = False) -> int:
    """Aplica a `c` las líneas válidas de `crudo` y devuelve los bytes consumidos. Una ilegible con otra válida
    detrás es `journal_corrupto`; en modo tolerante (cuarentena) se para ahí y anota la mayor secuencia que siga."""
    lineas, consumido, parado = crudo.split(b"\n")[:-1], 0, None  # el trozo sin «\n» final nunca es completo
    for i, linea in enumerate(lineas):
        try:
            registro = _validar_transicion(parsear_json(linea, ruta)) if len(linea) <= MAX_REGISTRO else None
        except ErrorContrato as error:
            registro = error
        if not isinstance(registro, dict):
            parado = parado or (i, registro)
            continue
        c["maxima"] = max(c.get("maxima", 0), registro["secuencia"])
        if parado:
            if not tolerante:
                fallo("journal_corrupto", f"línea {parado[0] + 1} ilegible con otras detrás: {parado[1]}", ruta)
            continue
        if registro["secuencia"] > c["base"]:  # las demás ya están plegadas en el punto (corte al rotar)
            try:
                if registro["secuencia"] != c["secuencia"] + 1:
                    fallo("journal_corrupto", f"secuencia {registro['secuencia']} tras {c['secuencia']}", ruta)
                _aplicar(c["vigente"], c["claves"], registro, ruta)
            except ErrorContrato:
                if not tolerante:
                    raise
                parado = (i, "incoherente")
                continue
            c["registros"].append(registro)
            c["secuencia"] = registro["secuencia"]
        consumido += len(linea) + 1
    return consumido

def _vista(ruta: str) -> dict:
    """Segmento vigente desde la caché del proceso: solo se leen y validan los bytes posteriores a lo ya visto."""
    ruta = os.path.abspath(ruta)
    with _CACHE_LOCK:
        st_punto, st = _identidad(ruta + ".punto.json"), _identidad(ruta)
        clave = (st_punto and (st_punto.st_ino, st_punto.st_size, st_punto.st_mtime_ns), st and (st.st_dev, st.st_ino))
        c = _CACHE.get(ruta)
        if c is None or c["clave"] != clave or st is None or st.st_size < c["offset"]:
            punto = _punto(ruta)
            c = {"clave": clave, "offset": 0, "registros": [], "secuencia": punto["secuencia"],
                 "base": punto["secuencia"], "vigente": punto["estados"], "claves": punto["claves"]}
        c = {**c, "registros": list(c["registros"]), "vigente": dict(c["vigente"]), "claves": dict(c["claves"])}
        nuevo = (leer_bytes(ruta, 4 * MAX_SEGMENTO, c["offset"]) or b"") if st and st.st_size > c["offset"] else b""
        consumido = _plegar(c, nuevo, ruta)
        c["offset"] += consumido
        _CACHE[ruta] = c
        return {**c, "cola": nuevo[consumido:]}

def nombre_apartado(ruta: str) -> str:
    """`<ruta>.corrupto-<fecha>` único (con sufijo si ya existe): dos apartados nunca se pisan."""
    base = f"{ruta}.corrupto-{_dt.datetime.now(_dt.timezone.utc).strftime('%Y%m%dT%H%M%S%fZ')}"
    return next(d for d in (base, *(f"{base}-{n}" for n in range(1, 10**6))) if not os.path.lexists(d))

def _rotar(ruta: str, c: dict, destino: str) -> None:
    """Punto de control primero y después el segmento fuera: un corte entre ambos deja líneas ya plegadas."""
    claves = dict(sorted(c["claves"].items(), key=lambda kv: kv[1]["secuencia"])[-MAX_CLAVES:])
    escribir_atomico(ruta + ".punto.json", dumps_json({"version_esquema": VERSION_ESQUEMA, "claves": claves,
                                                        "secuencia": c["secuencia"], "estados": c["vigente"]}) + "\n")
    try:
        os.replace(ruta, destino)
    except OSError as error:
        fallo_io(error, ruta)
    sincronizar_carpeta(os.path.dirname(os.path.abspath(ruta)))

def _anexar(ruta: str, linea: bytes) -> None:
    nuevo = not os.path.exists(ruta)
    try:
        with open(ruta, "ab", opener=lambda nombre, modo: os.open(nombre, modo | os.O_CLOEXEC, 0o600)) as salida:
            os.fchmod(salida.fileno(), 0o600)
            salida.write(linea)  # bajo el cerrojo; un lector que vea la línea a medias la trata como cola
            salida.flush()
            sincronizar(salida.fileno())
    except OSError as error:
        fallo_io(error, ruta)
    if nuevo:
        sincronizar_carpeta(os.path.dirname(os.path.abspath(ruta)))

def _registrar(ruta, elemento, a, de, *, motivo=None, datos=None, clave_idempotencia=None, job_id=None,
               intento=None, huella=None, ahora=None, plazo=None):
    campos = _validar_transicion({  # una entrada inválida falla antes del cerrojo
        "version_esquema": VERSION_ESQUEMA, "secuencia": 1, "elemento": elemento, "de": None, "a": a,
        "motivo": redactar(motivo), "datos": redactar({} if datos is None else datos), "job_id": job_id,
        "clave_idempotencia": clave_idempotencia, "intento": intento, "huella": huella,
        "fecha": ahora or _dt.datetime.now(_dt.timezone.utc).isoformat()})
    nombre, destino, clave = campos["elemento"], campos["a"], campos["clave_idempotencia"]
    origen = de if de is _SIN_DE or de is None else normalizar_estado(de, "de")
    with _cerrojo(ruta, plazo):
        c = _vista(ruta)
        if c["cola"]:  # corte de un escritor anterior: evidencia aparte y el archivo vuelve a su prefijo válido
            escribir_atomico(nombre_apartado(ruta), c["cola"])
            try:
                os.truncate(ruta, c["offset"])
            except OSError as error:
                fallo_io(error, ruta)
        previo = c["claves"].get(clave) if clave else None
        if previo is not None:
            if (previo["elemento"], previo["a"]) != (nombre, destino):
                fallo("clave_reutilizada", f"la clave ya registró «{previo['elemento']}» → {previo['a']}", "clave")
            return None
        actual = (c["vigente"].get(nombre) or {}).get("estado")
        if origen is not _SIN_DE and origen != actual:
            fallo("transicion_incoherente", f"«{nombre}» está en {actual!r}, no en {origen!r}", "de")
        if actual == destino:
            return None
        if not transicion_permitida(actual, destino):
            fallo("transicion_prohibida", f"«{nombre}» no puede pasar de {actual} a {destino}", "a")
        registro = _validar_transicion({**campos, "secuencia": c["secuencia"] + 1, "de": actual})
        _anexar(ruta, (dumps_json(registro) + "\n").encode("utf-8"))
        c = _vista(ruta)
        if len(c["registros"]) >= MAX_REGISTROS or c["offset"] >= MAX_SEGMENTO:
            _rotar(ruta, c, ruta + ".1")
        return registro

def registrar_cambio(ruta: str, elemento: str, a: str, **opciones) -> dict | None:
    """Paso a `a` con `de` derivado bajo el cerrojo; None si ya estaba en `a` o la clave ya consta. Opciones: motivo,
    datos, clave_idempotencia, job_id, intento, huella, ahora (ISO-8601) y plazo (segundos)."""
    return _registrar(ruta, elemento, a, _SIN_DE, **opciones)

def registrar_transicion(ruta: str, elemento: str, de, a: str, **opciones) -> dict | None:
    """Como `registrar_cambio`, con `de` explícito: si no es el vigente, `transicion_incoherente`."""
    return _registrar(ruta, elemento, a, de, **opciones)

def leer_journal(ruta: str) -> list[dict]:
    """Transiciones válidas del segmento vigente (posteriores al punto de control). Nunca escribe."""
    return copy.deepcopy(_vista(ruta)["registros"])

def estado_vigente(ruta: str) -> dict:
    """{elemento: {"estado", "fecha", "secuencia"}} con el punto de control incluido."""
    return copy.deepcopy(_vista(ruta)["vigente"])

def ultimo(ruta: str, elemento: str | None = None) -> dict | None:
    """Última transición (de una pieza o global); si ya rotó, la resume el punto de control con `de` None."""
    c, nombre = _vista(ruta), validar_id(elemento, "elemento", nulo=True)
    propios = [r for r in c["registros"] if nombre in (None, r["elemento"])]
    resumen = [{"elemento": k, "de": None, "a": e["estado"], "fecha": e["fecha"], "secuencia": e["secuencia"]}
               for k, e in c["vigente"].items() if nombre in (None, k)]
    return copy.deepcopy(propios[-1]) if propios else max(resumen, key=lambda r: r["secuencia"], default=None)

def desde(ruta: str, secuencia: int) -> list[dict]:
    """Transiciones con secuencia >= `secuencia`; `rotado` si alguna ya solo vive en el punto de control."""
    c = _vista(ruta)
    if validar_entero(secuencia, "secuencia", 1) <= c["base"]:
        fallo("rotado", f"la secuencia {secuencia} ya está plegada en el punto de control", "secuencia")
    return copy.deepcopy([r for r in c["registros"] if r["secuencia"] >= secuencia])

def cuarentena(ruta: str, *, plazo: float | None = None) -> str:
    """Corrupción interior: pliega el prefijo válido en el punto y aparta el archivo (devuelve dónde). La secuencia
    siguiente supera cualquiera del archivo apartado, así que `desde` nunca repite números. Un punto de control ilegible
    también se aparta, y se empieza sin él."""
    with _cerrojo(ruta, plazo):
        try:
            punto = _punto(ruta)
        except ErrorContrato as error:
            if error.codigo != "journal_corrupto":
                raise
            punto_apartado = nombre_apartado(ruta + ".punto.json")
            os.replace(ruta + ".punto.json", punto_apartado)
            punto = _punto(ruta)
            if not os.path.exists(ruta):
                return punto_apartado
        crudo = leer_bytes(ruta, 64 << 20)
        if crudo is None:
            fallo("ausente", "no hay journal que apartar", ruta)
        c = {"secuencia": punto["secuencia"], "base": punto["secuencia"], "vigente": punto["estados"],
             "claves": punto["claves"], "registros": []}
        _plegar(c, crudo, ruta, tolerante=True)
        c["secuencia"] = max(c["secuencia"], c.get("maxima", 0))
        destino = nombre_apartado(ruta)
        _rotar(ruta, c, destino)
    return destino
