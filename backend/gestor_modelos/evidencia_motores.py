"""Lo que cada motor ha demostrado con cada modelo en este Mac, y si esa prueba sigue valiendo.

Una prueba vale para el programa y los pesos exactos con los que se hizo. Cada una guarda la identidad de los dos, y al
leerla se vuelve a calcular: si el motor se actualizó o se recompiló con la misma versión, o si cambiaron los archivos
del modelo, la prueba caduca. Sin una prueba vigente Brida no pasa sola un modelo a ese motor; el que ya lo sirve y el
que fijó la persona siguen como están.

Para apuntar una prueba: `antes = identidad(spec, motor)`, se mide y se llama a `anotar(..., antes=antes)`, que la
descarta si algo cambió mientras tanto. Para decidir: `motivo_bloqueo(...)`. Para enseñar: `informe(...)`.
"""
from __future__ import annotations

import contextlib
import contextvars
import hashlib
import json
import os
import re
import shutil
import time

from . import (
    actualizador_verificable,
    almacenamiento,
    almacenamiento_config,
    bibliotecas,
    catalogo_magnitude,
    idioma,
    magnitude_runtime,
    motores,
    rutas,
    util,
)

TEXTO, VISION = "texto", "vision"
CAPACIDADES = (TEXTO, VISION)
PROBADA, FALLIDA, CADUCADA, SIN_MEDIR = "probada", "fallida", "caducada", "sin_medir"
# Lo que cambia el comportamiento de un modelo; lo demás de su carpeta (README, imágenes) no lo identifica.
ARCHIVOS_MODELO = (".safetensors", ".gguf", ".npz", ".bin", ".mirai", ".json", ".jinja", ".model", ".txt")
MAX_ARCHIVOS = 4000
MAX_PRUEBAS = 4   # por motor y capacidad: la vigente, la de una versión candidata y las de antes, por si se vuelve atrás
RE_BLOB = re.compile(r"[0-9a-f]{40}|[0-9a-f]{64}")

# Los campos de la spec con los archivos que abre el lanzador de cada motor. Estos los sacan de otros campos (`_nombrados`).
CAMPOS_PESOS = ("ruta", "pesos", "mmproj", "draft", "draft_gguf", "vae")
CAMPOS_PESOS_DE = {"splash": ("modelo_dir", "mmproj", "draft"), "ollama": (), "magnitude": ()}
CAMPOS_NOMBRE = {"splash": ("modelo_hf", "revision"), "ollama": ("modelo_ollama",), "magnitude": ("modelo_magnitude",),
                 "mlx-vlm": ("variante",), "mlx-vlm-embed": ("variante",)}


def campos_del_modelo(motor: str) -> tuple[str, ...]:
    """Los campos de la spec de los que dependen los pesos que abre `motor`."""
    return (*CAMPOS_PESOS_DE.get(motor, CAMPOS_PESOS), *CAMPOS_NOMBRE.get(motor, ()))


def _ruta() -> str:
    return rutas.estado("evidencia-motores.json")


def _leer() -> dict:
    datos = util.leer_json(_ruta(), {})
    return datos if isinstance(datos, dict) else {}


# ── La identidad del programa y la de los pesos ──────────────────────────────────────────────────────────────
def _resumen(partes: list) -> str:
    return hashlib.sha256(json.dumps(partes, ensure_ascii=False).encode()).hexdigest()


def _marca(ruta: str) -> list | None:
    """Tamaño y fecha de un archivo. Los blobs de Hugging Face se llaman como el resumen de su contenido: basta eso."""
    try:
        blob = os.path.basename(os.path.realpath(ruta))
        if RE_BLOB.fullmatch(blob):
            return [blob]
        st = os.stat(ruta)
    except OSError:
        return None
    return [st.st_size, st.st_mtime_ns]


def _del_motor(spec: dict, motor: str) -> dict:
    """La spec con la que arrancaría `motor`, sin los campos propios del que está elegido ahora: así una prueba hecha
    antes de cambiar de motor sigue valiendo después."""
    todos = spec.get("motores") if isinstance(spec.get("motores"), dict) else {}
    propios, elegido = (m if isinstance(m, dict) else {} for m in (todos.get(motor), todos.get(spec.get("motor_elegido"))))
    if not propios:
        return dict(spec)
    return {**{k: v for k, v in spec.items() if k not in elegido or k in propios}, **propios}


def _ejecutable(datos: dict, motor: str) -> str | None:
    if motor == "magnitude":   # la orden registrada solo lo aísla: el programa es la versión instalada
        return os.path.join(magnitude_runtime.raiz(), "cli", "actual", "magnitude")
    declarado = datos.get("binario_forzado")
    if not declarado and motor == "omlx":   # el servidor lo resuelve por el registro antes que por el catálogo
        declarado = motores.binario_activo(motor)
    declarado = declarado or datos.get("binario") or motores.binario_activo(motor)
    if not declarado:
        return None
    ruta = motores.ruta_registro(str(declarado))
    return ruta if os.path.isabs(ruta) else shutil.which(ruta)


def _archivos_del_programa(base: str) -> list:
    """Todos los de una versión que trae su propio Python (Splash), menos los que ese Python compila al usarse."""
    partes = []
    for carpeta, subcarpetas, nombres in os.walk(base):
        subcarpetas[:] = sorted(s for s in subcarpetas if s != "__pycache__")
        for nombre in sorted(nombres):
            if not nombre.endswith(".pyc"):
                completa = os.path.join(carpeta, nombre)
                partes.append([os.path.relpath(completa, base), _marca(completa)])
    return partes


def _acompanantes(ejecutable: str) -> list:
    """Lo que un motor carga además de su ejecutable: los archivos de su versión, los paquetes instalados si es de
    Python o sus bibliotecas."""
    carpeta = os.path.dirname(ejecutable)
    raiz = os.path.dirname(carpeta)
    if os.path.isfile(os.path.join(os.path.dirname(raiz), "install", "launcher.py")):
        return _archivos_del_programa(os.path.dirname(raiz))
    partes = []
    if os.path.isfile(os.path.join(raiz, "pyvenv.cfg")):
        lib = os.path.join(raiz, "lib")
        for version in sorted(os.listdir(lib)):
            sitio = os.path.join(lib, version, "site-packages")
            for paquete in sorted(os.listdir(sitio)) if os.path.isdir(sitio) else ():
                if paquete.endswith(".dist-info"):
                    partes.append([paquete, _marca(os.path.join(sitio, paquete, "RECORD"))])
        return partes
    for lugar in (carpeta, os.path.join(raiz, "lib")):
        for nombre in sorted(os.listdir(lugar)) if os.path.isdir(lugar) else ():
            if nombre.endswith((".dylib", ".metallib", ".so")):
                partes.append([nombre, _marca(os.path.join(lugar, nombre))])
    return partes


def identidad_binario(spec: dict, motor: str) -> str | None:
    """Resumen del programa con el que `motor` serviría el modelo, o None si no se puede leer."""
    ruta = _ejecutable(_del_motor(spec, motor), motor)
    if not ruta or almacenamiento_config.inaccesible(ruta):
        return None
    try:
        # El enlace final no se sigue en un entorno de Python: apuntaría al intérprete, que es el mismo para todos.
        carpeta = os.path.realpath(os.path.dirname(ruta))
        real = os.path.join(carpeta, os.path.basename(ruta))
        if not os.path.isfile(os.path.join(os.path.dirname(carpeta), "pyvenv.cfg")):
            real = os.path.realpath(real)
        contenido = actualizador_verificable.huella(real)
        # Una versión se prueba en `<versión>.incoming` y se renombra al instalarla: es el mismo programa.
        instalado = real.replace(".incoming" + os.sep, os.sep)
        return _resumen([instalado, contenido, _acompanantes(real)]) if contenido else None
    except OSError:
        return None


def _archivos(ruta: str) -> list | None:
    if os.path.isfile(ruta):
        marca = _marca(ruta)
        return [[os.path.basename(ruta), marca]] if marca else None
    partes = []
    for carpeta, subcarpetas, nombres in os.walk(ruta):
        subcarpetas[:] = sorted(s for s in subcarpetas if not s.startswith("."))
        for nombre in sorted(nombres):
            if nombre.lower().endswith(ARCHIVOS_MODELO):
                completa = os.path.join(carpeta, nombre)
                partes.append([os.path.relpath(completa, ruta), _marca(completa)])
        if len(partes) > MAX_ARCHIVOS:
            return None
    return partes or None


def _manifiesto_ollama(nombre: str) -> str | None:
    """El manifiesto de un modelo de Ollama lleva los resúmenes de todas sus capas."""
    base, _, etiqueta = nombre.partition(":")
    partes = base.split("/")
    if len(partes) == 1:
        partes = ["library", *partes]
    if len(partes) == 2:
        partes = ["registry.ollama.ai", *partes]
    for raiz in (os.environ.get("OLLAMA_MODELS"), almacenamiento.OLLAMA, os.path.join(rutas.H, ".ollama", "models")):
        ruta = os.path.join(raiz, "manifests", *partes, etiqueta or "latest") if raiz else None
        if huella := actualizador_verificable.huella(ruta):
            return huella
    return None


def _commit_hf(repo: str, revision: str) -> str | None:
    """El commit de una revisión de Hugging Face: ella misma o la que apunta la caché local."""
    if RE_BLOB.fullmatch(revision):
        return revision
    if ".." in f"{repo}/{revision}".split("/"):
        return None
    try:
        with open(os.path.join(bibliotecas.repositorio(repo), "refs", revision), encoding="utf-8") as f:
            return f.read().strip() or None
    except OSError:
        return None


def _nombrados(datos: dict, motor: str) -> list | None:
    """Los pesos que la spec nombra sin dar su ruta, o None si no se puede saber cuáles son."""
    if motor == "splash" and not datos.get("modelo_dir"):
        repo, revision = str(datos.get("modelo_hf") or ""), str(datos.get("revision") or "main")
        commit = _commit_hf(repo, revision) if repo else None
        return [["modelo_hf", repo, commit]] if commit else None
    if motor == "ollama":
        manifiesto = _manifiesto_ollama(str(datos.get("modelo_ollama") or ""))
        return [["ollama", manifiesto]] if manifiesto else None
    if motor == "magnitude":
        nombre = str(datos.get("modelo_magnitude") or "")
        repo = next((m["repositorio"] for m in catalogo_magnitude.listar() for c in m.get("cuantizaciones") or ()
                     if nombre and c.get("modelo_magnitude") == nombre), None)
        commit = _commit_hf(repo, "main") if repo else None
        return [["magnitude", nombre, commit]] if commit else None
    return [[c, str(datos[c])] for c in CAMPOS_NOMBRE.get(motor, ()) if datos.get(c)]


def identidad_modelo(spec: dict, motor: str) -> str | None:
    """Resumen de los archivos del modelo que abriría `motor`, o None si no se pueden leer."""
    datos = _del_motor(spec, motor)
    partes = _nombrados(datos, motor)
    if partes is None:
        return None
    for campo in CAMPOS_PESOS_DE.get(motor, CAMPOS_PESOS):
        ruta = datos.get(campo)
        if not isinstance(ruta, str) or not ruta.strip():
            continue
        ruta = os.path.expanduser(ruta)
        if almacenamiento_config.inaccesible(ruta):
            return None
        archivos = _archivos(ruta)
        if not archivos:
            return None
        partes.append([campo, archivos])
    return _resumen(partes) if partes else None


_LECTURAS: contextvars.ContextVar[dict | None] = contextvars.ContextVar("lecturas_de_identidad", default=None)


@contextlib.contextmanager
def lectura_unica():
    """Dentro del bloque, cada programa y cada modelo se leen una sola vez. Es para informes que preguntan muchas veces
    por lo mismo; medir y apuntar una prueba siempre leen lo que hay en ese momento."""
    marca = _LECTURAS.set({})
    try:
        yield
    finally:
        _LECTURAS.reset(marca)


def _leido(leer, spec: dict, motor: str) -> str | None:
    lecturas = _LECTURAS.get()
    if lecturas is None:
        return leer(spec, motor)
    # Solo cuentan los campos de los que depende la lectura: el mismo motor sirve a muchos modelos.
    datos = _del_motor(spec, motor)
    campos = campos_del_modelo(motor) if leer is identidad_modelo else ("binario_forzado", "binario")
    clave = (leer.__name__, motor, *(str(datos.get(campo)) for campo in campos))
    if clave not in lecturas:
        lecturas[clave] = leer(spec, motor)
    return lecturas[clave]


def identidad(spec: dict, motor: str) -> dict | None:
    """`{"binario", "modelo"}` de esa pareja ahora mismo; None si falta alguno de los dos."""
    if not isinstance(spec, dict) or not motor:
        return None
    modelo = _leido(identidad_modelo, spec, motor)
    binario = _leido(identidad_binario, spec, motor) if modelo else None
    return {"binario": binario, "modelo": modelo} if binario and modelo else None


# ── Apuntar y leer pruebas ───────────────────────────────────────────────────────────────────────────────────
def anotar(ident: str, spec: dict, motor: str, capacidad: str, superada: bool, *, antes: dict | None,
           tok_s: float | None = None) -> bool:
    """Guarda el resultado de una prueba real de `capacidad`. `antes` es la identidad leída al empezar: si falta o ya
    no es la misma, la prueba no acredita a nadie y no se guarda. `tok_s`, solo de una medida de rendimiento."""
    if capacidad not in CAPACIDADES or not antes or identidad(spec, motor) != antes:
        return False
    fila = {**antes, "superada": bool(superada), "fecha": int(time.time())}
    if tok_s:
        fila["tok_s"] = round(float(tok_s), 1)
    with util.cerrojo(_ruta() + ".lock"):
        datos = _leer()
        capacidades = datos.setdefault(ident, {}).setdefault(motor, {})
        previas = _filas(capacidades.get(capacidad))
        misma = next((p for p in previas if _misma(p, antes)), {})
        if "tok_s" in misma:
            fila.setdefault("tok_s", misma["tok_s"])
        capacidades[capacidad] = [*(p for p in previas if p is not misma), fila][-MAX_PRUEBAS:]
        util.guardar_json(_ruta(), datos, 0o600)
    return True


def _misma(fila: dict, actual: dict) -> bool:
    return fila.get("binario") == actual["binario"] and fila.get("modelo") == actual["modelo"]


def _filas(valor) -> list[dict]:
    return [f for f in valor if isinstance(f, dict)] if isinstance(valor, list) else []


def _guardadas(ident: str, motor: str, capacidad: str) -> list[dict]:
    datos = _leer()
    for clave in (ident, motor, capacidad):
        datos = datos.get(clave) if isinstance(datos, dict) else None
    return _filas(datos)


def estado(ident: str, spec: dict, motor: str, capacidad: str) -> dict:
    """`{"estado", "motivo", "fecha", "tok_s"}` de lo que `motor` ha demostrado con ese modelo."""
    filas = _guardadas(ident, motor, capacidad)
    nombre = nombre_motor(motor)
    if not filas:
        return {"estado": SIN_MEDIR, "motivo": idioma.texto("evidencia_sin_medir"), "fecha": None, "tok_s": None}
    actual = identidad(spec, motor)
    fila = next((f for f in filas if actual and _misma(f, actual)), filas[-1])
    fecha = time.strftime("%Y-%m-%d", time.localtime(int(fila.get("fecha") or 0)))
    if actual is None:
        return {"estado": CADUCADA, "motivo": idioma.texto("evidencia_ilegible", motor=nombre),
                "fecha": fecha, "tok_s": None}
    if not _misma(fila, actual):
        clave = "evidencia_otro_motor" if fila.get("binario") != actual["binario"] else "evidencia_otro_modelo"
        return {"estado": CADUCADA, "motivo": idioma.texto(clave, motor=nombre), "fecha": fecha, "tok_s": None}
    superada = fila.get("superada") is True
    clave = f"evidencia_{'probada' if superada else 'fallida'}_{capacidad}"
    return {"estado": PROBADA if superada else FALLIDA, "motivo": idioma.texto(clave, motor=nombre, fecha=fecha),
            "fecha": fecha, "tok_s": fila.get("tok_s") if superada else None}


def tok_s(ident: str, spec: dict, motor: str) -> float | None:
    """Velocidad medida con este mismo programa y estos mismos pesos, o None."""
    return estado(ident, spec, motor, TEXTO)["tok_s"]


# ── Decidir ──────────────────────────────────────────────────────────────────────────────────────────────────
def declara_vision(spec: dict, motor: str) -> bool:
    return bool(spec.get("vision")) and _del_motor(spec, motor).get("vision") is not False


def exige_vision(ident: str, spec: dict) -> bool:
    """Si el motor que sirve hoy el modelo ve imágenes, el que lo sustituya también tiene que verlas."""
    actual = str(spec.get("motor_elegido") or spec.get("motor") or "")
    return declara_vision(spec, actual) and estado(ident, spec, actual, VISION)["estado"] != FALLIDA


def motivo_descarte(ident: str, spec: dict, motor: str) -> str | None:
    """Por qué se sabe ya que `motor` no sirve para sustituir al actual, aunque nadie lo haya probado del todo."""
    if (texto := estado(ident, spec, motor, TEXTO))["estado"] == FALLIDA:
        return texto["motivo"]
    if not exige_vision(ident, spec):
        return None
    if not declara_vision(spec, motor):
        return idioma.texto("evidencia_sin_vision", motor=nombre_motor(motor))
    vision = estado(ident, spec, motor, VISION)
    return vision["motivo"] if vision["estado"] == FALLIDA else None


def motivo_bloqueo(ident: str, spec: dict, motor: str) -> str | None:
    """Por qué Brida no puede pasar sola el modelo a `motor`, o None si está demostrado todo lo que hace falta."""
    if descarte := motivo_descarte(ident, spec, motor):
        return descarte
    for capacidad in (TEXTO, VISION) if exige_vision(ident, spec) else (TEXTO,):
        prueba = estado(ident, spec, motor, capacidad)
        if prueba["estado"] != PROBADA:
            return prueba["motivo"]
    return None


# ── Enseñar ──────────────────────────────────────────────────────────────────────────────────────────────────
def nombre_motor(motor: str) -> str:
    return str((motores.registro().get(motores.resolver(motor)) or {}).get("nombre") or motor)


def _por_que(ident: str, spec: dict, motor: str, propio: dict, cambio: dict) -> str:
    """Quién eligió el motor que sirve el modelo y con qué criterio."""
    if "motor_elegido" in propio and propio.get("origen_motor") == "usuario":
        return idioma.texto("motor_por_persona")
    if cambio.get("motor") == motor and cambio.get("estado") in ("activo", "confirmado"):
        anterior = nombre_motor(str((cambio.get("anterior") or {}).get("motor") or ""))
        clave = "motor_por_relevo" if cambio.get("causa") == "relevo" else "motor_por_medida"
        return idioma.texto(clave, anterior=anterior)
    probados = [m for m in (spec.get("motores") or {}) if estado(ident, spec, m, TEXTO)["estado"] == PROBADA]
    if "motor_elegido" in propio and motor in probados and len(probados) > 1:
        return idioma.texto("motor_por_alta")
    if "motor_elegido" in propio and "origen_motor" not in propio:   # no consta quién lo puso
        return idioma.texto("motor_por_ajustes")
    return idioma.texto("motor_por_catalogo")


def informe(ident: str, spec: dict, *, propio: dict | None = None, cambio: dict | None = None,
            en_uso: str | None = None) -> dict:
    """Lo que enseña la ficha: qué motor sirve el modelo, por qué, y qué se ha comprobado de cada capacidad.

    `propio` es la entrada del modelo en `overrides.json`; `cambio`, el último cambio de motor que hizo Brida, y
    `en_uso`, el motor que pone el perfil de rendimiento activo."""
    elegido = str(spec.get("motor_elegido") or spec.get("motor") or "")
    motor = en_uso or elegido
    por_que = (_por_que(ident, spec, motor, propio or {}, cambio or {}) if motor == elegido
               else idioma.texto("motor_por_perfil", anterior=nombre_motor(elegido)))
    capacidades = [c for c in CAPACIDADES if c == TEXTO or declara_vision(spec, motor)]
    return {"motor": motor, "nombre": nombre_motor(motor),
            "por_que": por_que,
            "capacidades": [{"capacidad": c, **estado(ident, spec, motor, c)} for c in capacidades]}
