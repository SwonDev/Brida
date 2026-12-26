"""Catálogo local y versionado de recomendaciones y aceleradores tomados como idea de Magnitude."""
from __future__ import annotations

import copy
import json
import os
import re
import subprocess
from functools import lru_cache

from . import hf, rutas

VERSION = 1
ESTADOS = {"supported", "deprecated", "disabled"}
RE_COMMIT = re.compile(r"[0-9a-f]{40}")
ARCHIVO = os.path.join(os.path.dirname(__file__), "catalogo_magnitude.json")


def validar(datos: dict) -> dict:
    if not isinstance(datos, dict) or datos.get("version") != VERSION or not isinstance(datos.get("modelos"), list):
        raise ValueError("catálogo de Magnitude no válido")
    ids = set()
    for modelo in datos["modelos"]:
        if not isinstance(modelo, dict) or not re.fullmatch(r"[a-z0-9][a-z0-9.-]{0,95}", str(modelo.get("id") or "")):
            raise ValueError("identificador de modelo no válido")
        ident = modelo["id"]
        if ident in ids:
            raise ValueError("identificador duplicado en el catálogo")
        ids.add(ident)
        if modelo.get("estado") not in ESTADOS:
            raise ValueError(f"estado no válido en {ident}")
        hf._validar_repo(modelo.get("repositorio"))
        if not RE_COMMIT.fullmatch(str(modelo.get("commit") or "")):
            raise ValueError(f"falta el commit fijado en {ident}")
        cuantizaciones = modelo.get("cuantizaciones")
        if not isinstance(cuantizaciones, list) or not cuantizaciones:
            raise ValueError(f"falta la escalera de cuantizaciones en {ident}")
        formatos = set()
        for q in cuantizaciones:
            if not isinstance(q, dict) or q.get("estado") not in ESTADOS or not isinstance(q.get("archivos"), list) \
                    or not isinstance(q.get("formato"), str) or not q["formato"]:
                raise ValueError(f"peldaño no válido en {ident}")
            if q["formato"] in formatos:
                raise ValueError(f"peldaño duplicado en {ident}: {q['formato']}")
            formatos.add(q["formato"])
            for ruta in q["archivos"]:
                hf._validar_ruta(ruta)
            sustituto = q.get("sustituto")
            if q["estado"] in ("deprecated", "disabled") and (
                    not isinstance(sustituto, str) or not sustituto or sustituto == q["formato"] or not any(
                        x.get("formato") == sustituto and x.get("estado") == "supported"
                        for x in cuantizaciones if isinstance(x, dict))):
                raise ValueError(f"el peldaño {q.get('formato')} de {ident} necesita un sustituto soportado")
        aceleradores = modelo.get("aceleradores", [])
        if not isinstance(aceleradores, list):
            raise ValueError(f"aceleradores no válidos en {ident}")
        for acelerador in aceleradores:
            if (not isinstance(acelerador, dict) or not isinstance(acelerador.get("tipo"), str)
                    or not acelerador["tipo"] or not isinstance(acelerador.get("motor"), str)
                    or not acelerador["motor"]
                    or acelerador.get("estado") not in ("activo", "declarado", "omitido")
                    or not isinstance(acelerador.get("medido"), bool)):
                raise ValueError(f"estado de acelerador no válido en {ident}")
        if modelo["estado"] in ("deprecated", "disabled"):
            sustituto = modelo.get("sustituto")
            if sustituto not in ids and not any(m.get("id") == sustituto for m in datos["modelos"]):
                raise ValueError(f"{ident} necesita un sustituto incluido en el catálogo")
    for modelo in datos["modelos"]:
        if modelo.get("estado") in ("deprecated", "disabled"):
            sustituto = next(m for m in datos["modelos"] if m["id"] == modelo["sustituto"])
            if sustituto.get("estado") != "supported":
                raise ValueError(f"el sustituto de {modelo['id']} no está soportado")
    return datos


@lru_cache(maxsize=1)
def _leer() -> dict:
    with open(ARCHIVO, encoding="utf-8") as f:
        return validar(json.load(f))


def listar(*, incluir_retirados: bool = True) -> list[dict]:
    modelos = _leer()["modelos"]
    return copy.deepcopy([m for m in modelos if incluir_retirados or m["estado"] == "supported"])


def modelo(ident: str) -> dict | None:
    encontrado = next((m for m in _leer()["modelos"] if m["id"] == ident), None)
    return copy.deepcopy(encontrado) if encontrado else None


def aceleradores(ident: str, motor: str | None = None) -> list[dict]:
    m = next((x for x in _leer()["modelos"] if x["id"] == ident), None)
    if not m:
        return []
    sal = [a for a in m.get("aceleradores") or [] if motor is None or a.get("motor") == motor]
    return copy.deepcopy(sal)


def aceleradores_repo(repo: str, motor: str | None = None) -> list[dict]:
    m = next((x for x in _leer()["modelos"] if x.get("repositorio", "").lower() == repo.lower()), None)
    return aceleradores(m["id"], motor) if m else []


def _etiquetas_version(version: dict) -> set[str]:
    """Términos exactos para enlazar una versión de Magnitude con el catálogo curado."""
    etiqueta = version.get("label")
    return set(re.findall(r"[a-z0-9]+(?:_[a-z0-9]+)*", etiqueta.lower())) if isinstance(etiqueta, str) else set()


def _coincide_version(version: dict, cuantizacion: dict) -> bool:
    etiquetas = _etiquetas_version(version)
    formato = str(cuantizacion.get("formato") or "").lower()
    if formato in etiquetas:
        return True
    # Algunos catálogos de Magnitude usan el alias corto `q2` mientras el
    # repositorio publica el formato GGUF `Q2_0`.
    alias = str(cuantizacion.get("modelo_magnitude") or "").rsplit(":", 1)[-1].lower()
    return bool(alias and alias in etiquetas)


def preflight(ident: str) -> dict:
    """Consulta `models show` sin iniciar Magnitude ni cargar pesos."""
    m = modelo(ident)
    if not m or m.get("motor") != "magnitude":
        raise ValueError("el modelo no pertenece al catálogo de Magnitude")

    base = {
        "version_contrato": 1,
        "modelo_id": m["id"],
        "repositorio": m["repositorio"],
        "cuantizaciones": [],
        "variante_elegida": None,
    }
    cli = rutas.orden_propia("magnitude-aislado")
    try:
        resultado = subprocess.run(
            [cli, "models", "show", "--json", m["repositorio"]],
            capture_output=True,
            text=True,
            timeout=20,
            check=False,
            env={"PATH": "/usr/bin:/bin:/usr/sbin:/sbin"},
        )
    except FileNotFoundError:
        return {**base, "estado": "pendiente", "detalle": "Magnitude aislado no está disponible."}
    except subprocess.TimeoutExpired:
        return {**base, "estado": "pendiente", "detalle": "La consulta de Magnitude agotó el tiempo de espera."}
    except OSError:
        return {**base, "estado": "error", "detalle": "No se pudo consultar Magnitude."}

    if resultado.returncode != 0:
        salida = f"{resultado.stdout}\n{resultado.stderr}".lower()
        if resultado.returncode == 75 or "no_service_running" in salida or "no service running" in salida:
            return {**base, "estado": "pendiente", "detalle": "El servicio local de Magnitude no está disponible."}
        return {**base, "estado": "error", "detalle": "Magnitude no pudo evaluar las variantes."}

    try:
        datos = json.loads(resultado.stdout)
    except (TypeError, json.JSONDecodeError):
        return {**base, "estado": "error", "detalle": "Magnitude devolvió un JSON no válido."}
    inspeccion = datos.get("inspection") if isinstance(datos, dict) else None
    versiones = inspeccion.get("versions") if isinstance(inspeccion, dict) else None
    if not isinstance(versiones, list):
        return {**base, "estado": "error", "detalle": "Magnitude no publicó las variantes evaluadas."}

    evaluaciones = []
    for cuantizacion in m["cuantizaciones"]:
        if cuantizacion.get("estado") != "supported":
            continue
        coincidencias = [v for v in versiones if isinstance(v, dict) and _coincide_version(v, cuantizacion)]
        if len(coincidencias) != 1:
            continue
        version = coincidencias[0]
        evaluacion = version.get("assessment")
        etiqueta = evaluacion.get("_tag") if isinstance(evaluacion, dict) else None
        memoria = evaluacion.get("memory") if isinstance(evaluacion, dict) else None
        memoria_bytes = memoria.get("totalRequiredBytes") if isinstance(memoria, dict) else None
        evaluaciones.append({
            "formato": cuantizacion["formato"],
            "evaluacion": etiqueta if etiqueta in ("Fits", "DoesNotFit", "Unsupported") else "sin_evaluacion",
            "cabe": etiqueta == "Fits",
            "recomendada": version.get("recommended") is True,
            "seleccionada": False,
            "bytes": version.get("sizeBytes") if isinstance(version.get("sizeBytes"), int) else cuantizacion.get("bytes"),
            "memoria_requerida_bytes": memoria_bytes if isinstance(memoria_bytes, int) else None,
        })

    aptas = [v for v in evaluaciones if v["cabe"]]
    recomendadas_aptas = [v for v in aptas if v["recomendada"]]
    elegida = recomendadas_aptas[0] if len(recomendadas_aptas) == 1 else aptas[0] if len(aptas) == 1 else None
    if elegida:
        elegida["seleccionada"] = True
    return {
        **base,
        "estado": "ok",
        "detalle": None if elegida else "No hay una única variante con evaluación Fits para seleccionar.",
        "cuantizaciones": evaluaciones,
        "variante_elegida": elegida["formato"] if elegida else None,
    }
