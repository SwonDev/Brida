"""Los motores que Brida ya instala pero que todavía no sirven para conversar (`sin_servidor` en el registro).

Se mira su última versión con la misma pasada que busca motores nuevos. Solo se propone si su README enseña la orden que
arranca el servidor y su código nombra la arquitectura de algún modelo de la persona: lo que un README promete para más
adelante no cuenta. Desde ahí sigue el camino de cualquier motor integrado: confirmación, prueba y comparación con el actual.
"""
from __future__ import annotations

import os
import re
import shutil
import tempfile

from . import artefactos, motores, rutas, util
from .motores_descriptor import assets_candidatos, orden_servidor

MAX_FUENTE = 2 << 20
_RE_ARQUITECTURA = re.compile(r"[a-z0-9][a-z0-9._-]{1,60}\Z")


def seguidos(curados: dict | None = None) -> dict[str, tuple[str, dict]]:
    """{repositorio en minúsculas: (motor, su ficha del registro)}."""
    fichas = motores.registro_propio() if curados is None else curados
    return {m["origen"]["repo"].lower(): (ident, m) for ident, m in fichas.items()
            if isinstance(m, dict) and m.get("sin_servidor") and (m.get("origen") or {}).get("repo")}


def de_repo(repo: str) -> tuple[str, dict] | None:
    return seguidos().get(repo.lower())


def arquitectura(spec: dict) -> str | None:
    """La que declara el GGUF principal de un modelo del catálogo, o None si no es GGUF."""
    for sub in (spec, *(spec.get("motores") or {}).values()):
        pesos = str((sub or {}).get("pesos") or "") if isinstance(sub, dict) else ""
        if pesos.endswith(".gguf"):
            valor = artefactos.cabecera_gguf(os.path.expanduser(pesos), ("general.architecture",)).get("general.architecture")
            if valor and _RE_ARQUITECTURA.fullmatch(valor):
                return valor
    return None


def arquitecturas_propias() -> set[str]:
    catalogo = util.leer_json(rutas.CATALOGO, {}) or {}
    return {a for spec in catalogo.get("modelos", catalogo).values() if isinstance(spec, dict) and (a := arquitectura(spec))}


def nombradas(carpeta: str, arquitecturas: set[str]) -> list[str]:
    """Las que el código escribe entre comillas, que es como se compara `general.architecture`."""
    vistas = set()
    for base, _, archivos in os.walk(carpeta):
        for nombre in archivos:
            ruta = os.path.join(base, nombre)
            if os.path.islink(ruta) or os.path.getsize(ruta) > MAX_FUENTE:
                continue
            with open(ruta, encoding="utf-8", errors="ignore") as f:
                texto = f.read()
            vistas |= {a for a in arquitecturas - vistas if f'"{a}"' in texto}
    return sorted(vistas)


def _cadena(m: dict, codigo: str) -> dict:
    """La cadena que declara el código de esa versión: la del registro si es la misma o, si no, con la suma que publica
    GitHub. {version, sha256, bytes}."""
    fijada = m["origen"]["compilacion"]["cadena"]
    declara = fijada["declarada_en"]
    try:
        with open(os.path.join(codigo, declara["archivo"]), encoding="utf-8") as f:
            hallada = re.search(declara["patron"], f.read())
    except OSError:
        hallada = None
    if not hallada:
        raise motores.SinMotor(f"su código no dice con qué {fijada['nombre']} se compila")
    version = hallada.group(1)
    if version == fijada["version"]:
        return {k: fijada[k] for k in ("version", "sha256", "bytes")}
    release = motores._get_json(f"{motores.API_GITHUB}repos/{fijada['repo']}/releases/tags/v{version}") or {}
    archivo = fijada["archivo"].replace("{version}", version)
    pieza = next((a for a in release.get("assets") or [] if a.get("name") == archivo), {})
    digest = re.fullmatch(r"sha256:([0-9a-f]{64})", str(pieza.get("digest") or "").lower())
    if not digest:
        raise motores.SinMotor(f"{fijada['nombre']} {version} no publica su sha256")
    return {"version": version, "sha256": digest.group(1), "bytes": int(pieza.get("size") or 0)}


def novedad(m: dict, release: dict, readme: str) -> dict:
    """Qué trae esa versión para esta persona: {arquitecturas, fuente}, o `SinMotor` con lo que le falta. `fuente` es
    {commit, arbol, cadena} si hay que compilarla, y None si publica un programa para este Mac."""
    etiqueta = str(release["tag_name"])
    version = motores._sin_v(etiqueta)
    if not orden_servidor(readme):
        raise motores.SinMotor(f"la {version} todavía no tiene servidor")
    propias = arquitecturas_propias()
    if not propias:
        raise motores.SinMotor("no hay ningún modelo GGUF con el que usarlo")
    repo = m["origen"]["repo"]
    datos = motores._get_json(f"{motores.API_GITHUB}repos/{repo}/commits/{etiqueta}") or {}
    commit, arbol = str(datos.get("sha") or ""), str(((datos.get("commit") or {}).get("tree") or {}).get("sha") or "")
    os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
    temporal = tempfile.mkdtemp(prefix="seguimiento-", dir=rutas.NVME_PRUEBAS)
    try:
        codigo = os.path.join(temporal, "codigo")
        motores.descargar_codigo(repo, commit, codigo, arbol)
        admite = nombradas(os.path.join(codigo, m["origen"]["compilacion"]["fuentes"]), propias)
        if not admite:
            raise motores.SinMotor(f"la {version} tiene servidor, pero no abre ninguno de tus modelos "
                                   f"({', '.join(sorted(propias))})")
        fuente = None if assets_candidatos(release) else {"commit": commit, "arbol": arbol, "cadena": _cadena(m, codigo)}
    finally:
        shutil.rmtree(temporal, ignore_errors=True)
    return {"arquitecturas": admite, "fuente": fuente}


def origen_compilado(m: dict, fuente, etiqueta: str, motivo: str) -> dict:
    """El origen de una versión posterior: la receta sale siempre del registro; de `fuente`, solo qué código y qué cadena."""
    commit, arbol = str((fuente or {}).get("commit") or ""), str((fuente or {}).get("arbol") or "")
    if not motores.COMMIT.fullmatch(commit) or not motores.COMMIT.fullmatch(arbol):
        raise motores.SinMotor("la versión seguida no fija su código")
    propia = {k: (fuente.get("cadena") or {}).get(k) for k in ("version", "sha256", "bytes")}
    receta = m["origen"]["compilacion"]
    origen = {**m["origen"], "etiqueta": etiqueta, "commit": commit, "arbol": arbol, "fijacion": {"motivo": motivo},
              "compilacion": {**receta, "cadena": {**receta["cadena"], **propia}}}
    from .motores_compilacion import cadena
    cadena(origen)
    return origen
