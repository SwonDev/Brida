"""Registro único de trabajos y envolturas `modelo` y `descargas`.

Registro único: ~/.local/state/modelos-motores/trabajos/<id>.json, pid + marca de inicio; se escribe 0600 desde la
creación. Acciones locales de modelos-control → estado local sin overrides, cola ni sincronización →
propagacion_remota=false SIEMPRE; cancelar-descarga no invoca el CLI (lanzaría el siguiente trabajador si queda
cola) y llama a la API pública descargas.cancelar(id). Estas acciones jamás corren en las pruebas: el motor por
defecto invoca modelos-control por ruta absoluta; las pruebas inyectan dobles. bytes_hechos, sha256/verificado,
reanudable y transferencia real (rangos/xet/civitai-range); no modifica descargas.py ni rangos.py. sha256_verificado
solo vale True con evidencia (backend que verificó ese SHA-256 o hash completo); sin SHA válido, siempre falso.
"""

from __future__ import annotations

import os
from contextvars import ContextVar
import re
import signal
import sys
import time
import uuid

from . import procesos, rutas, util
# Sonda de zombis por el módulo real: las pruebas sustituyen `procesos` por dobles que solo modelan inicio().
from . import procesos as _sonda_procesos


class Cancelada(RuntimeError):
    """La persona canceló el trabajo en un momento seguro: no es un fallo de lo que se estaba haciendo."""


VERSION_CONTRATO = 1
ACCIONES_LOCALES = ("cargar", "descargar", "liberar", "cancelar-descarga")
UMBRAL = (
    128 * 1024**2
)  # idéntico a rangos.UMBRAL: por debajo va por huggingface_hub (Xet)
TROZO = 64 * 1024**2  # idéntico a rangos.TROZO
ESTADOS_TERMINALES = ("completado", "hecho", "fallido", "cancelado")
ESTADOS_CANCELABLES = ("preparado", "en_curso", "descargando", "cancelando")
_OPERACION_ID = ContextVar("gestor_modelos_operacion_id", default=None)


def validar_operacion_id(valor: str | None) -> str | None:
    """Acepta solo el id canónico: 16 dígitos hexadecimales minúsculos."""
    if valor is None:
        return None
    if not isinstance(valor, str) or not re.fullmatch(r"[0-9a-f]{16}", valor):
        raise ValueError("operacion_id debe contener 16 caracteres hexadecimales")
    return valor


def establecer_operacion_id(valor: str):
    """Propaga un id durante la orden actual sin crear estado persistente compartido."""
    return _OPERACION_ID.set(validar_operacion_id(valor))


def restaurar_operacion_id(token) -> None:
    _OPERACION_ID.reset(token)


# ─────────────────────────── Registro único de trabajos ───────────────────────────


def _bajo_pruebas() -> bool:
    """El paquete de pruebas solo se importa en el harnés; el CLI de producción nunca lo carga."""
    return any(
        n == "gestor_modelos.pruebas" or n.startswith("gestor_modelos.pruebas.")
        for n in list(sys.modules)
    )


def _exigir_aislado() -> None:
    """Fallar cerrado: ninguna prueba puede crear ni escribir el registro de trabajos real."""
    if _bajo_pruebas() and not rutas.aislado():
        raise RuntimeError("prueba sin GESTOR_PRUEBA: no se escribe el estado real")


def _dir_trabajos() -> str:
    return rutas.estado("trabajos")


def _ruta(tid: str) -> str:
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", str(tid or "")):
        raise ValueError("identificador de trabajo inválido")
    return os.path.join(_dir_trabajos(), f"{tid}.json")


def nuevo_id() -> str:
    return uuid.uuid4().hex[:8]


def registrar(tipo: str, meta: dict | None = None, *, pid=None, inicio=None) -> dict:
    _exigir_aislado()
    meta = dict(meta or {})
    operacion_id = validar_operacion_id(meta.get("operacion_id") or _OPERACION_ID.get())
    meta["operacion_id"] = operacion_id or uuid.uuid4().hex[:16]
    tid = str(meta.pop("id", None) or nuevo_id())
    trabajo = {
        "id": tid,
        "tipo": str(tipo),
        "estado": "preparado",
        "pid": pid,
        "inicio": inicio,
        "creado": time.time(),
        "actualizado": time.time(),
        "mensaje": "",
        "meta": meta,
    }
    ruta = _ruta(tid)
    if os.path.isfile(ruta):
        existente = util.leer_json(ruta, None)
        if isinstance(existente, dict):
            raise ValueError(f"ya existe un trabajo con ese identificador ({tid})")
    util.guardar_json(ruta, trabajo, modo=0o600)
    return trabajo


def leer(tid: str) -> dict | None:
    try:
        data = util.leer_json(_ruta(tid), None)
    except ValueError:
        return None
    if not isinstance(data, dict):
        return None
    # De otra versión o a medias: se lee como un trabajo sin ese dato, y la lista entera se sigue pudiendo ordenar.
    if not isinstance(data.get("meta"), (dict, type(None))):
        data["meta"] = {}
    for marca in ("creado", "actualizado"):
        if marca in data and (isinstance(data[marca], bool) or not isinstance(data[marca], (int, float))):
            data[marca] = 0
    return data


def actualizar(tid: str, **campos) -> dict | None:
    _exigir_aislado()
    t = leer(tid)
    if t is None:
        return None
    t.update(campos)
    t["actualizado"] = time.time()
    util.guardar_json(_ruta(tid), t, modo=0o600)
    return t


def iniciar(tid: str, *, pid=None, inicio=None) -> dict | None:
    _exigir_aislado()
    t = leer(tid)
    if t is None:
        return None
    if pid is not None:
        t["pid"] = int(pid)
        t["inicio"] = int(inicio) if inicio is not None else procesos.inicio(int(pid))
    t["estado"] = "en_curso"
    t["actualizado"] = time.time()
    util.guardar_json(_ruta(tid), t, modo=0o600)
    return t


def listar() -> list[dict]:
    directorio = _dir_trabajos()
    if not os.path.isdir(directorio):
        return []
    out = []
    for nombre in os.listdir(directorio):
        if not nombre.endswith(".json"):
            continue
        t = leer(nombre[:-5])
        if t is not None:
            out.append(t)
    return out


def _proceso_vivo(pid, inicio) -> bool:
    if pid is None:
        return False
    try:
        # Un zombi (terminado, sin recoger) no está vivo aunque conserve su marca de inicio.
        return (
            procesos.inicio(int(pid)) == int(inicio)
            and not _sonda_procesos.es_zombi(int(pid))
        )
    except (OSError, ValueError, TypeError):
        return False


def vivo(t: dict) -> bool:
    return _proceso_vivo(t.get("pid"), t.get("inicio"))


def cancelar(tid: str) -> dict | None:
    _exigir_aislado()
    t = leer(tid)
    if t is None:
        return None
    if t.get("estado") in ESTADOS_TERMINALES:
        return None
    if t.get("estado") == "cancelando":
        return t
    if vivo(t):
        pid = int(t["pid"])
        # killpg solo vale si el pid es líder de grupo; si no, ESRCH deja el trabajo «cancelando».
        try:
            lider = os.getpgid(pid) == pid
        except OSError:
            lider = False
        try:
            (os.killpg if lider else os.kill)(pid, signal.SIGTERM)
        except OSError:
            pass
        return actualizar(tid, estado="cancelando")
    return actualizar(tid, estado="cancelado")


def confirmar_cancelacion(tid: str, *, esperar: float = 0.0) -> dict | None:
    _exigir_aislado()
    t = leer(tid)
    if t is None:
        return None
    if t.get("estado") == "cancelando":
        if esperar > 0:
            limite = time.time() + esperar
            while time.time() < limite and vivo(t):
                time.sleep(0.25)
        if not vivo(t):
            return actualizar(tid, estado="cancelado")
        return t
    if t.get("estado") in ESTADOS_CANCELABLES:
        if not vivo(t):
            return actualizar(tid, estado="cancelado")
        return t
    return t


# ─────────────────────────── Envolturas `modelo` (acciones locales)
# ───────────────────────────


def _descripcion(accion: str, p: dict) -> str:
    if accion == "cargar":
        return f"Cargar «{p.get('ident')}» (local; no escribe overrides)"
    if accion == "descargar":
        return f"Descargar «{p.get('ident')}» (local; no escribe overrides)"
    if accion == "liberar":
        return "Liberar la memoria de todos los modelos (local; no escribe overrides)"
    return f"Cancelar la descarga «{p.get('id')}» (local; no escribe overrides)"


def _parametros_accion(accion: str, parametros) -> dict:
    if accion not in ACCIONES_LOCALES:
        raise ValueError(
            f"acción desconocida: {accion!r} (válidas: {', '.join(ACCIONES_LOCALES)})"
        )
    p = dict(parametros or {})
    if accion in ("cargar", "descargar"):
        ident = str(p.get("ident") or "").strip()
        if not ident:
            raise ValueError("falta el identificador del modelo (ident)")
        return {"ident": ident}
    if accion == "cancelar-descarga":
        tid = str(p.get("id") or "").strip()
        if not tid:
            raise ValueError("falta el identificador de la descarga (id)")
        return {"id": tid}
    return {}


def accion_preparada(accion: str, parametros=None) -> dict:
    try:
        p = _parametros_accion(accion, parametros)
    except (TypeError, ValueError) as e:
        return {
            "version_contrato": VERSION_CONTRATO,
            "accion": str(accion),
            "estado": "fallo",
            "cambios": [],
            "efectos": [],
            "propagacion_remota": False,
            "requiere_confirmacion": True,
            "error": {"codigo": "parametros", "mensaje": str(e)},
        }
    return {
        "version_contrato": VERSION_CONTRATO,
        "accion": accion,
        "estado": "preparado",
        "cambios": [],
        "efectos": [_descripcion(accion, p)],
        "propagacion_remota": False,
        "requiere_confirmacion": True,
        "error": None,
    }


# ─────────────────────────── Envolturas `descargas` (progreso y hash por archivo)
# ───────────────────────────


def _carpeta_repo(cache_dir, repo) -> str:
    return os.path.join(cache_dir, "models--" + str(repo).replace("/", "--"))


def _blob_de_archivo(carpeta_repo, sha256) -> str | None:
    if not sha256 or not re.fullmatch(r"[0-9a-fA-F]{64}", str(sha256).strip()):
        return None
    return os.path.join(carpeta_repo, "blobs", str(sha256).lower())


def _bytes_hechos_archivo(capeta, blob, tam, plan_archivo=None) -> int:
    if capeta == "civitai":
        destino = (plan_archivo or {}).get("destino")
        if not destino:
            return 0
        parte = destino + ".part"
        if os.path.isfile(parte):
            return os.path.getsize(parte)
        if os.path.isfile(destino):
            return os.path.getsize(destino)
        return 0
    if blob and os.path.isfile(blob):
        # Sin tamaño en el plan (planes de `planificar` anteriores), lo que mide el blob en
        # vez de 0.
        return os.path.getsize(blob) if tam is None else min(int(tam), os.path.getsize(blob))
    if blob and os.path.isfile(blob + ".parcial.json"):
        e = util.leer_json(blob + ".parcial.json", None) or {}
        if e.get("tam") == tam and e.get("trozo"):
            return min(int(tam or 0), len(e.get("hechos") or []) * int(e["trozo"]))
    return 0


HASHES_VERIFICADOS = "hashes-verificados.json"
MAX_SHA_EN_LECTURA = 256 * 1024 * 1024   # más grande: solo de la caché (la verificación la hace la descarga)


def _sha_en_cache(blob: str, calcular: bool) -> str | None:
    """sha256 de un archivo, en caché por (ruta real, tamaño, inodo y fecha). `trabajo estado` es una LECTURA que la app
    consulta en bucle (10 s por consulta con un blob grande de una descarga fallida): solo se calcula aquí si el
    archivo es pequeño; si no, solo vale lo que ya esté en la caché."""
    try:
        real = os.path.realpath(blob)
        st = os.stat(real)
    except OSError:
        return None
    clave = f"{real}|{st.st_size}|{st.st_ino}|{st.st_mtime_ns}"
    ruta = rutas.estado(HASHES_VERIFICADOS)
    cache = util.leer_json(ruta, {}) or {}
    if clave in cache:
        return cache[clave]
    if not calcular or st.st_size > MAX_SHA_EN_LECTURA:
        return None
    from . import hf
    sha = hf.sha256_archivo(real).lower()
    cache = {k: v for k, v in (util.leer_json(ruta, {}) or {}).items() if os.path.exists(k.split("|", 1)[0])}
    cache[clave] = sha
    util.guardar_json(ruta, cache, 0o600)
    return sha


def _verificado_archivo(trabajo, blob, tam, sha256) -> bool:
    sha = str(sha256 or "").strip().lower()
    if not re.fullmatch(r"[0-9a-f]{64}", sha):
        return False
    if trabajo and trabajo.get("estado") in ("hecho", "pendiente"):
        return True
    if (
        blob
        and os.path.isfile(blob)
        and int(tam or 0) > 0
        and os.path.getsize(blob) >= int(tam or 0)
    ):
        return _sha_en_cache(blob, calcular=True) == sha
    return False


def _transferencia(tam, cabecera=None) -> tuple[str | None, bool, int | None]:
    if cabecera == "civitai":
        return "civitai-range", True, None
    if tam is None:
        return None, False, None
    if int(tam) >= UMBRAL:
        return "rangos", True, TROZO
    return "xet", False, None


def archivos_de_trabajo(
    t: dict, plan: dict | None = None, *, cache_dir: str | None = None
) -> list[dict]:
    if not isinstance(t, dict):
        return []
    entrada = t.get("entrada") if isinstance(t.get("entrada"), dict) else {}
    origen = entrada.get("origen") or (plan or {}).get("origen")
    cache = cache_dir or rutas.HF_HUB
    salida = []
    if origen == "civitai":
        archivo = (plan or {}).get("archivo") or {}
        destino = (plan or {}).get("destino")
        tam = (plan or {}).get("bytes")
        punto = _archivos_civitai(plan or {}, destino, archivo, tam, t)
        salida.extend(punto)
    elif origen == "hf":
        repo = (plan or {}).get("repo") or entrada.get("repo")
        if not repo:
            return []
        carpeta = _carpeta_repo(cache, repo)
        archivos = (plan or {}).get("archivos_info") or []
        if not archivos:
            # Sin plan, se descubre el listado por el sidecar <blob>.parcial.json de rangos
            archivos = _archivos_sidecars(carpeta)
        for a in archivos:
            tam = a.get("tam")
            sha = (a.get("sha256") or "").strip()
            blob = _blob_de_archivo(carpeta, sha)
            # Sin sha256 (archivos pequeños por xet) no hay blob que contar: se informa 0 y se declara desconocido
            bytes_hechos = _bytes_hechos_archivo("hf", blob, tam, None)
            verificado = _verificado_archivo(t, blob, tam, sha)
            tr, reanudable, trozo = _transferencia(tam)
            salida.append(
                {
                    "nombre": a.get("ruta") or a.get("nombre"),
                    "bytes_total": tam,
                    "bytes_hechos": bytes_hechos,
                    "sha256_esperado": (sha.lower() or None),
                    "sha256_verificado": verificado,
                    "reanudable": reanudable,
                    "trozo_bytes": trozo,
                    "transferencia": tr,
                }
            )
    else:
        # origen desconocido (p. ej. local o ya sin entrada): se informa, no se inventa
        salida.append(
            {
                "nombre": None,
                "bytes_total": t.get("bytes_total"),
                "bytes_hechos": t.get("bytes_hechos") or 0,
                "sha256_esperado": None,
                "sha256_verificado": False,
                "reanudable": False,
                "trozo_bytes": None,
                "transferencia": None,
            }
        )
    return salida


def _archivos_sidecars(carpeta) -> list[dict]:
    out = []
    blobs = os.path.join(carpeta, "blobs")
    if not os.path.isdir(blobs):
        return out
    for nombre in os.listdir(blobs):
        if not nombre.endswith(".parcial.json"):
            continue
        e = util.leer_json(os.path.join(blobs, nombre), None) or {}
        if e.get("ruta"):
            out.append(
                {"ruta": e["ruta"], "tam": e.get("tam"), "sha256": e.get("sha256")}
            )
    return out


def _archivos_civitai(plan, destino, archivo, tam, t) -> list[dict]:
    nombre = (archivo or {}).get("name") or (plan or {}).get("nombre") or "archivo"
    sha = (archivo or {}).get("sha256") or (archivo or {}).get("hash")
    sha = str(sha or "").strip().lower()
    sha_valido = bool(re.fullmatch(r"[0-9a-f]{64}", sha))
    bytes_hechos = _bytes_hechos_archivo("civitai", None, tam, {"destino": destino})
    verificado = False
    if sha_valido and t and t.get("estado") in ("hecho", "pendiente"):
        verificado = True
    elif (
        sha_valido
        and destino
        and os.path.isfile(destino)
        and int(tam or 0) > 0
        and os.path.getsize(destino) >= int(tam or 0)
    ):
        from . import hf

        verificado = hf.sha256_archivo(destino).lower() == sha
    return [
        {
            "nombre": nombre,
            "bytes_total": tam,
            "bytes_hechos": bytes_hechos,
            "sha256_esperado": (sha if sha_valido else None),
            "sha256_verificado": verificado,
            "reanudable": True,
            "trozo_bytes": None,
            "transferencia": "civitai-range",
        }
    ]


def progreso(
    t: dict, plan: dict | None = None, *, cache_dir: str | None = None
) -> dict:
    archivos = archivos_de_trabajo(t, plan, cache_dir=cache_dir)
    bytes_hechos = sum(int(a.get("bytes_hechos") or 0) for a in archivos)
    bytes_total = sum(
        a.get("bytes_total") for a in archivos if a.get("bytes_total") is not None
    )
    verificados = sum(1 for a in archivos if a.get("sha256_verificado"))
    return {
        "archivos": archivos,
        "bytes_hechos": bytes_hechos,
        "bytes_total": bytes_total,
        "archivos_verificados": verificados,
        "archivos_totales": len(archivos),
    }
