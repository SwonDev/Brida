"""Imágenes similares con EmbeddingGemma 2, todo en local.

`imagenes-similares --json-stdin` busca, por una imagen o por un texto, entre:
- `generaciones`: las salidas guardadas en <biblioteca>/generaciones (nunca las efímeras ni las carpetas ocultas);
- `catalogo`: las miniaturas de Civitai y HF que Brida ya guardó en su caché de la biblioteca
  (`AI/cache/brida-miniaturas/<sha256 de la URL>`). El backend no conoce la URL: devuelve esa `clave` y la app la
  traduce a su tarjeta con `CacheDiscoImagenes.nombre(url)`.

El servicio EmbeddingGemma 2 ya corre en 127.0.0.1:8737; aquí no se arranca ni se para. Solo en una prueba aislada
(`GESTOR_PRUEBA`) se puede sustituir su dirección por otra de loopback con `GESTOR_IMAGENES_SIMILARES_URL`, para el
diferencial con Rust; fuera de ella la variable se ignora. Si su motor está descargado, solo se le pide trabajo si
hay memoria libre (lo cargaría: ~0,9 GB). El índice es una base SQLite (0600) en el estado del gestor, incremental
por ruta, tamaño, inodo y fecha, con vectores de 256 dimensiones (Matryoshka). Cada llamada indexa lo nuevo dentro de
un presupuesto de tiempo y dice cuántas quedan (`pendientes`).
"""
from __future__ import annotations

import array
import json
import math
import os
import re
import sqlite3
import time
import urllib.error
import urllib.request

from . import cantidades, rutas
from gestor_modelos.almacenamiento_config import aviso_sin_almacen

VERSION_CONTRATO = 1
DIMENSIONES = 256
AMBITOS = ("generaciones", "catalogo")
EXTENSIONES = (".png", ".jpg", ".jpeg", ".webp")
MAX_BYTES_IMAGEN = 8 * 1024 * 1024
MAX_IMAGENES = 20000
LOTE = 16
PRESUPUESTO_S = 15.0
TIMEOUT_S = 60.0
MAX_LIMITE = 50
MAX_TEXTO = 500
MEMORIA_MINIMA_GIB = 4.0
URL = "http://127.0.0.1:8737"
# La dirección del servicio en una prueba aislada, solo `http://127.0.0.1:<puerto>`.
VARIABLE_URL_PRUEBA = "GESTOR_IMAGENES_SIMILARES_URL"
RE_URL_PRUEBA = re.compile(r"http://127\.0\.0\.1:[1-9][0-9]{0,4}")
RE_CLAVE = re.compile(r"[0-9a-f]{64}")
RE_JOB = re.compile(r"[0-9a-f]{6,32}")
MAGIAS = (b"\x89PNG\r\n\x1a\n", b"\xff\xd8\xff", b"RIFF")


def url() -> str:
    """La dirección del servicio: la fija, o la de `GESTOR_IMAGENES_SIMILARES_URL` en una prueba aislada."""
    if rutas.aislado():
        otra = os.environ.get(VARIABLE_URL_PRUEBA, "")
        if RE_URL_PRUEBA.fullmatch(otra) and int(otra.rsplit(":", 1)[1]) <= 65535:
            return otra
    return URL


def raiz_cache() -> str:
    return os.path.join(rutas.NVME, "cache", "brida-miniaturas")


def _indice() -> str:
    return rutas.estado("imagenes-similares.sqlite")


# ── Servicio ──────────────────────────────────────────────────────────────────────────────────────────────────
class _SinRedirects(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):   # noqa: D401 — nunca se sigue un 3xx fuera de loopback
        return None


def _pedir(ruta: str, cuerpo: dict | None, timeout: float):
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _SinRedirects())
    datos = json.dumps(cuerpo).encode() if cuerpo is not None else None
    req = urllib.request.Request(url() + ruta, data=datos, method="POST" if cuerpo is not None else "GET",
                                 headers={"Content-Type": "application/json", "Accept": "application/json"})
    with opener.open(req, timeout=timeout) as r:
        return json.load(r)


def _puede_cargar(salud=None) -> tuple[bool, str | None]:
    """Si el motor está cargado, sí. Si no, solo con memoria libre y sin presión: pedirle trabajo lo carga."""
    from . import procesos
    try:
        s = salud if salud is not None else _pedir("/health", None, 3)
    except Exception:   # noqa: BLE001
        return False, f"la búsqueda por significado ({url().removeprefix('http://')}) no responde"
    if ((s or {}).get("engine") or {}).get("loaded"):
        return True, None
    presion, wired, total = procesos.presion_memoria(), procesos.wired_gib(), procesos.ram_total_gib()
    if presion not in (None, 1):
        return False, f"presión de memoria {presion}: no se carga EmbeddingGemma 2"
    if wired is not None and total and total - wired < MEMORIA_MINIMA_GIB:
        return False, f"menos de {cantidades.memoria(MEMORIA_MINIMA_GIB)} libres: no se carga EmbeddingGemma 2"
    return True, None


def _normal(v) -> array.array:
    vec = array.array("f", (float(x) for x in v[:DIMENSIONES]))
    n = math.sqrt(sum(x * x for x in vec)) or 1.0
    return array.array("f", (x / n for x in vec))


def _vectores(entradas: list[dict], embed=None) -> list[array.array | None]:
    """Un vector por entrada (`{image: ruta}` o `{text: …}`); None en las que el servicio rechace."""
    embed = embed or (lambda ins: _pedir("/embed", {"inputs": ins, "dimensions": DIMENSIONES}, TIMEOUT_S))
    try:
        d = embed(entradas)
        emb = d.get("embeddings") if isinstance(d, dict) else None
        if isinstance(emb, list) and len(emb) == len(entradas):
            return [_normal(e) if isinstance(e, list) and e else None for e in emb]
    except (urllib.error.URLError, OSError, ValueError):
        pass
    if len(entradas) == 1:
        return [None]
    return [_vectores([e], embed)[0] for e in entradas]   # un lote rechazado: una a una


# ── Fuentes ───────────────────────────────────────────────────────────────────────────────────────────────────
def _es_imagen(ruta: str) -> bool:
    try:
        with open(ruta, "rb") as f:
            cabeza = f.read(12)
    except OSError:
        return False
    return cabeza.startswith(MAGIAS[:2]) or (cabeza.startswith(b"RIFF") and cabeza[8:12] == b"WEBP")


def _candidatas(ambitos) -> list[dict]:
    sal = []
    if "generaciones" in ambitos and os.path.isdir(rutas.GENERACIONES):
        for raiz, dirs, nombres in os.walk(rutas.GENERACIONES):
            # Ni efímeras ni carpetas de servicio, ni las vistas previas intermedias (repiten la salida final).
            dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d != "previas")
            for n in sorted(nombres):
                # Solo salidas: las entradas copiadas a la generación (`entrada*`) no son resultados.
                if n.lower().endswith(EXTENSIONES) and not n.startswith((".", "entrada")):
                    ruta = os.path.join(raiz, n)
                    partes = os.path.relpath(ruta, rutas.GENERACIONES).split(os.sep)
                    sal.append({"ambito": "generaciones", "ruta": ruta,
                                "job_id": partes[2] if len(partes) >= 4 and RE_JOB.fullmatch(partes[2]) else None,
                                "tipo": partes[0] if len(partes) >= 2 else None, "clave": None})
                if len(sal) >= MAX_IMAGENES:
                    return sal
    if "catalogo" in ambitos and os.path.isdir(raiz_cache()):
        for n in sorted(os.listdir(raiz_cache())):
            if RE_CLAVE.fullmatch(n):
                sal.append({"ambito": "catalogo", "ruta": os.path.join(raiz_cache(), n), "job_id": None,
                            "tipo": None, "clave": n})
            if len(sal) >= MAX_IMAGENES:
                break
    return sal


def _firma(ruta: str) -> str | None:
    try:
        st = os.lstat(ruta)
    except OSError:
        return None
    if not os.path.isfile(ruta) or os.path.islink(ruta) or st.st_size > MAX_BYTES_IMAGEN or not st.st_size:
        return None
    return f"{st.st_size}:{st.st_ino}:{int(st.st_mtime)}"


# ── Índice ────────────────────────────────────────────────────────────────────────────────────────────────────
def _abrir() -> sqlite3.Connection:
    ruta = _indice()
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    nueva = not os.path.exists(ruta)
    db = sqlite3.connect(ruta, timeout=10)
    if nueva:
        os.chmod(ruta, 0o600)
    db.execute("CREATE TABLE IF NOT EXISTS imagenes (ruta TEXT PRIMARY KEY, ambito TEXT NOT NULL, firma TEXT NOT NULL, "
               "job_id TEXT, tipo TEXT, clave TEXT, vector BLOB, error INTEGER NOT NULL DEFAULT 0)")
    return db


def indexar(ambitos=AMBITOS, *, presupuesto_s: float = PRESUPUESTO_S, embed=None, reloj=time.monotonic) -> dict:
    """Añade lo nuevo o cambiado y quita lo que ya no está; para cuando se acaba el presupuesto."""
    fin = reloj() + presupuesto_s
    db = _abrir()
    try:
        actuales = {c["ruta"]: c for c in _candidatas(ambitos)}
        vistas = {r: f for r, f in db.execute("SELECT ruta, firma FROM imagenes WHERE ambito IN (%s)"
                                              % ",".join("?" * len(ambitos)), tuple(ambitos))}
        for ruta in set(vistas) - set(actuales):
            db.execute("DELETE FROM imagenes WHERE ruta = ?", (ruta,))
        por_hacer = []
        for ruta, c in actuales.items():
            firma = _firma(ruta)
            if firma is None:
                continue
            if vistas.get(ruta) != firma:
                por_hacer.append({**c, "firma": firma})
        hechas = 0
        for i in range(0, len(por_hacer), LOTE):
            if reloj() >= fin:
                break
            lote = [c for c in por_hacer[i:i + LOTE] if _es_imagen(c["ruta"])]
            for c, v in zip(lote, _vectores([{"image": c["ruta"]} for c in lote], embed) if lote else []):
                db.execute("INSERT OR REPLACE INTO imagenes VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                           (c["ruta"], c["ambito"], c["firma"], c["job_id"], c["tipo"], c["clave"],
                            v.tobytes() if v is not None else None, 0 if v is not None else 1))
                hechas += 1
            db.commit()
        pendientes = max(0, len(por_hacer) - hechas)
        total = db.execute("SELECT COUNT(*) FROM imagenes WHERE vector IS NOT NULL").fetchone()[0]
        db.commit()
        return {"indexadas": total, "nuevas": hechas, "pendientes": pendientes}
    finally:
        db.close()


# ── Búsqueda ──────────────────────────────────────────────────────────────────────────────────────────────────
def _salida(estado: str, **campos) -> dict:
    sal = {"version_contrato": VERSION_CONTRATO, "estado": estado, "consulta": None, "resultados": [],
           "indexadas": None, "nuevas": None, "pendientes": None, "dimensiones": DIMENSIONES,
           "modelo": "embeddinggemma-2", "red": {"usa": False, "local": url()}, "lee_llavero": False, "error": None}
    sal.update(campos)
    return sal


def _dentro(ruta: str, raiz: str) -> bool:
    real, base = os.path.realpath(ruta), os.path.realpath(raiz)
    return real == base or real.startswith(base + os.sep)


def _consulta(datos: dict) -> tuple[dict | None, dict | None]:
    """La entrada de la consulta para `/embed` y su descripción, o el error."""
    c = datos.get("consulta")
    if not isinstance(c, dict) or len(c) != 1 or next(iter(c)) not in ("ruta", "clave", "job_id", "texto"):
        return None, {"codigo": "entrada", "mensaje": "consulta: exactamente una de ruta, clave, job_id o texto"}
    tipo, valor = next(iter(c.items()))
    if not isinstance(valor, str) or not valor.strip():
        return None, {"codigo": "entrada", "mensaje": f"{tipo} debe ser un texto"}
    if tipo == "texto":
        if len(valor) > MAX_TEXTO or any(ord(ch) < 32 and ch not in "\n\t" for ch in valor):
            return None, {"codigo": "entrada", "mensaje": f"texto de hasta {MAX_TEXTO} caracteres"}
        return {"text": f"task: search result | query: {valor.strip()}", "_desc": {"texto": valor.strip()}}, None
    if tipo == "clave":
        if not RE_CLAVE.fullmatch(valor):
            return None, {"codigo": "entrada", "mensaje": "clave: 64 hexadecimales (sha256 de la URL)"}
        ruta = os.path.join(raiz_cache(), valor)
    elif tipo == "job_id":
        if not RE_JOB.fullmatch(valor):
            return None, {"codigo": "entrada", "mensaje": "job_id no válido"}
        ruta = next((c["ruta"] for c in _candidatas(("generaciones",)) if c["job_id"] == valor), None)
        if not ruta:
            return None, {"codigo": "imagen", "mensaje": "esa generación no tiene imágenes guardadas"}
    else:
        ruta = valor
    # Solo imágenes del gestor: nada fuera de las generaciones ni de la caché de miniaturas de Brida.
    if not (_dentro(ruta, rutas.GENERACIONES) or _dentro(ruta, raiz_cache())) or os.path.islink(ruta) \
            or _firma(ruta) is None or not _es_imagen(ruta):
        return None, {"codigo": "imagen", "mensaje": "la imagen no existe o está fuera de las generaciones y la caché"}
    return {"image": os.path.realpath(ruta), "_desc": {tipo: valor}}, None


def buscar(datos, *, embed=None, salud=None, reloj=time.monotonic) -> dict:
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "consulta", "ambitos", "limite", "umbral"}:
        return _salida("error", error={"codigo": "entrada",
                                       "mensaje": "campos: version_contrato, consulta, ambitos?, limite?, umbral?"})
    ambitos = datos.get("ambitos", list(AMBITOS))
    limite, umbral = datos.get("limite", 20), datos.get("umbral", 0.0)
    if not isinstance(ambitos, list) or not ambitos or set(ambitos) - set(AMBITOS) \
            or isinstance(limite, bool) or not isinstance(limite, int) or not 1 <= limite <= MAX_LIMITE \
            or isinstance(umbral, bool) or not isinstance(umbral, (int, float)) or not -1 <= umbral <= 1:
        return _salida("error", error={"codigo": "entrada", "mensaje": f"ambitos ⊆ {list(AMBITOS)}, limite 1..{MAX_LIMITE}, "
                                                                      "umbral -1..1"})
    if not os.path.isdir(rutas.NVME):
        return _salida("error", error={"codigo": "nvme", "mensaje": aviso_sin_almacen()})
    entrada, error = _consulta(datos)
    if error:
        return _salida("error", error=error)
    desc = entrada.pop("_desc")
    ok, motivo = _puede_cargar(salud)
    if not ok:
        return _salida("aplazado", consulta=desc, error={"codigo": "servicio", "mensaje": motivo})
    estado_indice = indexar(tuple(ambitos), embed=embed, reloj=reloj)
    q = _vectores([entrada], embed)[0]
    if q is None:
        return _salida("error", consulta=desc, **estado_indice,
                       error={"codigo": "servicio", "mensaje": "la búsqueda por significado no pudo hacer la consulta"})
    propia = entrada.get("image")
    db = _abrir()
    try:
        filas = db.execute("SELECT ruta, ambito, job_id, tipo, clave, vector FROM imagenes WHERE vector IS NOT NULL "
                           "AND ambito IN (%s)" % ",".join("?" * len(ambitos)), tuple(ambitos)).fetchall()
    finally:
        db.close()
    puntos = []
    for ruta, ambito, job, tipo, clave, blob in filas:
        if propia and os.path.realpath(ruta) == propia:
            continue   # la propia imagen no es un resultado
        v = array.array("f")
        v.frombytes(blob)
        sim = sum(a * b for a, b in zip(q, v))
        if sim >= umbral:
            puntos.append({"ambito": ambito, "ruta": ruta, "clave": clave, "job_id": job, "tipo": tipo,
                           "similitud": round(sim, 4)})
    puntos.sort(key=lambda p: -p["similitud"])
    return _salida("ok", consulta=desc, resultados=puntos[:limite], **estado_indice)
