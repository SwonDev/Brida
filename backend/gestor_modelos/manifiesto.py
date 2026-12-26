"""Manifiesto del inventario para exportar e importar en Brida.

Cada entrada tiene la forma que lee la app (`ModeloManifiesto`: `origen`, `id`, `revision`, `hash`, `motor`), más campos
aditivos. Para HF, `id` es el repo y `revision` el commit; para Civitai, `id` es el modelo y `revision` la versión, que
es lo que `planesB2` necesita para volver a preparar el plan.

Nunca se calcula un hash aquí: `hash` sale de lo que ya se sabe (el nombre del blob LFS de la caché de HF, el sidecar
de Civitai o el `.hf.json`) y, si no se sabe, va null con su motivo en `hash_fuente`. Los campos salen por lista
blanca, así que nada del catálogo que no esté en ella (notas, rutas, claves) llega al manifiesto.
"""
from __future__ import annotations

import os
import re
import time

from . import bibliotecas, rutas, util

VERSION_CONTRATO = 1
MAX_ENTRADAS = 2000
RE_REPO = re.compile(r"[A-Za-z0-9][\w.-]{0,95}/[\w.-]{1,95}", re.ASCII)
RE_COMMIT = re.compile(r"[0-9a-f]{40}")
RE_SHA = re.compile(r"[0-9a-f]{64}")


def _texto(v, tope: int = 200) -> str | None:
    if not isinstance(v, str):
        return None
    v = "".join(c for c in v if c >= " ").strip()
    return v[:tope] or None


def _entrada(origen, ident, revision, sha, motor, **extra) -> dict:
    return {"origen": origen, "id": ident, "revision": revision, "hash": sha, "motor": motor,
            "catalogo_id": None, "nombre": None, "tipo": None, "archivo": None, "bytes": None,
            "hash_fuente": None, "archivos": [], **extra}


def _de_catalogo(catalogo: dict) -> tuple[list[dict], list[dict]]:
    """Los modelos de chat del catálogo con su repo y commit de HF; los que no tienen origen, aparte."""
    from .actualizaciones import _hf_de, _pesos_locales
    sal, sin = [], []
    for ident, spec in sorted((catalogo or {}).items()):
        if not isinstance(spec, dict):
            continue
        hf = _hf_de(spec)
        nombre = _texto(spec.get("nombre")) or _texto(ident)
        if not hf or not RE_REPO.fullmatch(hf[0]) or not RE_COMMIT.fullmatch(hf[1]):
            sin.append({"id": _texto(ident), "nombre": nombre, "motivo": "sin repo ni commit de Hugging Face conocidos"})
            continue
        pesos = _pesos_locales(hf[2])
        archivos = [{"ruta": _texto(r, 500), "sha256": s if s and RE_SHA.fullmatch(s) else None}
                    for r, s in sorted(pesos.items())][:50]
        unico = archivos[0] if len(archivos) == 1 else None
        if unico and unico["sha256"]:
            sha, fuente = unico["sha256"], "blob LFS de la caché de HF"
        elif not archivos:
            sha, fuente = None, "la instantánea local no está o no tiene pesos"
        else:
            sha, fuente = None, "varios archivos de pesos: ver archivos[]"
        motor = _texto(spec.get("motor_elegido"), 80) or _texto(spec.get("motor"), 80)
        sal.append(_entrada("hf", hf[0], hf[1], sha, motor, catalogo_id=_texto(ident), nombre=nombre, tipo="chat",
                            hash_fuente=fuente, archivos=archivos))
    return sal, sin


def _de_civitai(sidecars: list[dict]) -> list[dict]:
    sal = []
    for sc in sidecars:
        if not isinstance(sc, dict) or "modelo_id" not in sc or "version_id" not in sc:   # no dice qué modelo es
            continue
        sha = str(sc.get("sha256") or "").lower()
        ruta = str(sc.get("_ruta") or "")
        archivo = os.path.basename(ruta[:-len(".civitai.json")]) if ruta.endswith(".civitai.json") else None
        motor = "comfyui" if any(ruta.startswith((b.imagen + os.sep, os.path.realpath(b.imagen) + os.sep))
                                 for b in bibliotecas.todas()) else None
        sal.append(_entrada("civitai", str(sc["modelo_id"]), str(sc["version_id"]),
                            sha if RE_SHA.fullmatch(sha) else None, motor,
                            nombre=_texto(sc.get("nombre")) or _texto(archivo), tipo=_texto(sc.get("tipo"), 40),
                            archivo=_texto(archivo, 300),
                            hash_fuente="sidecar de Civitai" if RE_SHA.fullmatch(sha) else "el sidecar no trae sha256"))
    return sal


def _de_recursos(recursos: list[dict], vistos: set) -> list[dict]:
    """Los recursos de generación de HF (componentes de ComfyUI, MFLUX y mlx-audio) con su procedencia."""
    from . import generar
    from .actualizaciones import _pesos_locales
    sal = []
    for r in recursos:
        try:
            p = generar.procedencia(r)
        except Exception:   # noqa: BLE001 — un recurso raro no tumba el manifiesto
            continue
        if p.get("fuente") != "huggingface" or not p.get("repo") or not RE_REPO.fullmatch(str(p["repo"])) \
                or not RE_COMMIT.fullmatch(str(p.get("revision") or "")):
            continue
        clave = (p["repo"], p["revision"], p.get("archivo"))
        if clave in vistos:
            continue
        vistos.add(clave)
        sha = str(r.get("sha256") or "").lower()
        archivos = []
        if not p.get("archivo"):   # repo completo (MFLUX, mlx-audio): cada peso con el sha de su blob LFS
            snap = bibliotecas.snapshot(p["repo"], p["revision"])
            archivos = [{"ruta": _texto(a, 500), "sha256": s if s and RE_SHA.fullmatch(s) else None}
                        for a, s in sorted(_pesos_locales(snap).items())][:50]
        sal.append(_entrada("hf", p["repo"], p["revision"], sha if RE_SHA.fullmatch(sha) else None,
                            _texto(r.get("motor"), 80), nombre=_texto(r.get("nombre")),
                            tipo=_texto(r.get("carpeta"), 40), archivo=_texto(p.get("archivo"), 500),
                            bytes=r.get("bytes") if isinstance(r.get("bytes"), int) else None,
                            hash_fuente=("blob LFS de la caché de HF" if RE_SHA.fullmatch(sha)
                                         else "repo completo: ver archivos[]"), archivos=archivos))
    return sal


def manifiesto(*, catalogo=None, sidecars=None, recursos=None, ahora=None) -> dict:
    """`inventario-manifiesto --json`: lo instalado con su origen, revisión y hash, listo para el documento de Brida."""
    from . import generar
    sal = {"version_contrato": VERSION_CONTRATO, "generado": time.strftime("%Y-%m-%dT%H:%M:%S%z",
                                                                             time.localtime(ahora or time.time())),
           "manifiesto": [], "sin_origen": [], "red": {"usa": False}, "lee_llavero": False, "error": None}
    try:
        cat = catalogo if catalogo is not None else (util.leer_json(rutas.CATALOGO, {}) or {})
        de_cat, sin = _de_catalogo(cat)
        vistos = {(e["id"], e["revision"], None) for e in de_cat}
        from . import indice_instalados   # Sin recorrer la biblioteca desde la app
        cv = _de_civitai(indice_instalados.leer() if sidecars is None else sidecars)
        rec = _de_recursos(generar.recursos() if recursos is None else recursos, vistos)
        sal["manifiesto"] = (de_cat + cv + rec)[:MAX_ENTRADAS]
        sal["sin_origen"] = sin
    except Exception as e:   # noqa: BLE001
        sal["error"] = {"codigo": "manifiesto", "mensaje": f"no se pudo leer el inventario ({type(e).__name__})"}
    return sal
