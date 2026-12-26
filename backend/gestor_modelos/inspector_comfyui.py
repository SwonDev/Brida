"""Inspector ComfyUI accionable: lista curada y plantillas guardadas por la persona.

Dos órdenes, ambas sin tocar el runtime de ComfyUI:

- `lista_curada()`: solo lectura. Devuelve las clases de nodo que usan las plantillas curadas del
  backend (`generar.nodos_comfyui()`), contra las que la app compara los nodos ausentes.
- `guardar_plantilla(datos)`: escribe UN archivo nuevo en `AI/plantillas-usuario/comfyui/` de la biblioteca
  (modo 0600, nunca sobrescribe). Vuelve a validar el workflow aquí: no confía en la app.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import unicodedata

from . import cantidades, rutas
from gestor_modelos.almacenamiento_config import aviso_sin_almacen

VERSION_CONTRATO = 1
MAX_BYTES_WORKFLOW = 4 * 1024 * 1024
MAX_NOMBRE = 80
CARPETA_PLANTILLAS = ("plantillas-usuario", "comfyui")


class ErrorPlantilla(Exception):
    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo = codigo
        self.mensaje = mensaje


def _sobre(**campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, **campos, "error": None}


def _error(codigo: str, mensaje: str) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "error": {"codigo": codigo, "mensaje": mensaje}}


def lista_curada() -> dict:
    """Solo lectura: nodos de las plantillas curadas y sus identificadores de versión."""
    from . import generar

    nodos = generar.nodos_comfyui()
    plantillas = sorted(f"{p['id']}@{p['version']}" for p in generar.plantillas().values() if p["motor"] == "comfyui")
    return _sobre(nodos=nodos, plantillas=plantillas)


def clases_de_workflow(workflow: object) -> list[str]:
    """Clases de nodo de un workflow exportado: formato UI (`nodes[].type`) o API (`{id: {class_type}}`)."""
    if not isinstance(workflow, dict):
        raise ErrorPlantilla("estructura", "El archivo no es un flujo de ComfyUI.")
    nodos = workflow.get("nodes")
    if isinstance(nodos, list):
        tipos = [n.get("type") for n in nodos if isinstance(n, dict)]
    else:
        tipos = [v.get("class_type") for v in workflow.values() if isinstance(v, dict) and "class_type" in v]
    tipos = [t for t in tipos if isinstance(t, str) and t.strip()]
    if not tipos:
        raise ErrorPlantilla("estructura", "El archivo no contiene nodos de ComfyUI.")
    return sorted(set(tipos))


def slug_nombre(nombre: str) -> str:
    sin_tildes = unicodedata.normalize("NFKD", nombre).encode("ascii", "ignore").decode("ascii")
    slug = re.sub(r"[^a-z0-9]+", "-", sin_tildes.lower()).strip("-")
    return slug[:40].rstrip("-") or "plantilla"


def _carpeta_destino() -> str:
    """La biblioteca o nada: si el volumen no está montado, falla antes de crear ningún directorio."""
    base = rutas.NVME
    if not base or base == rutas.NVME_NO_MONTADO or not os.path.isdir(base):
        raise ErrorPlantilla("nvme", f"{aviso_sin_almacen()}: no se guarda la plantilla.")
    return os.path.join(base, *CARPETA_PLANTILLAS)


def guardar_plantilla(datos: dict) -> dict:
    """Escribe una plantilla nueva. `datos` = {nombre, workflow}; el workflow va como objeto JSON o como su texto."""
    if not isinstance(datos, dict):
        return _error("entrada", "La entrada debe ser un objeto JSON.")
    try:
        nombre = str(datos.get("nombre") or "").strip()
        if not nombre or len(nombre) > MAX_NOMBRE:
            raise ErrorPlantilla("nombre", f"El nombre debe tener entre 1 y {MAX_NOMBRE} caracteres.")
        workflow = datos.get("workflow")
        if isinstance(workflow, str):
            try:
                workflow = json.loads(workflow)
            except (ValueError, RecursionError):
                raise ErrorPlantilla("estructura", "El archivo no es un flujo de ComfyUI.") from None
        serializado = json.dumps(workflow, ensure_ascii=False, indent=2, sort_keys=True)
        if len(serializado.encode("utf-8")) > MAX_BYTES_WORKFLOW:
            raise ErrorPlantilla("tamano", f"El workflow supera el límite de {cantidades.disco(MAX_BYTES_WORKFLOW)}.")
        from . import generar

        curada = set(generar.nodos_comfyui())
        clases = clases_de_workflow(workflow)
        fuera = [c for c in clases if c not in curada]
        if fuera:
            raise ErrorPlantilla(
                "fuera_de_lista",
                "Contiene nodos fuera de la lista curada: " + ", ".join(fuera) + ".",
            )
        carpeta = _carpeta_destino()
        os.makedirs(carpeta, mode=0o700, exist_ok=True)
        sha = hashlib.sha256(serializado.encode("utf-8")).hexdigest()
        nombre_archivo = f"{slug_nombre(nombre)}-{sha[:8]}.json"
        ruta = os.path.join(carpeta, nombre_archivo)
        try:
            fd = os.open(ruta, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            return _sobre(nombre_archivo=nombre_archivo, sha256=sha, nodos=clases, ya_existia=True)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(serializado + "\n")
        return _sobre(nombre_archivo=nombre_archivo, sha256=sha, nodos=clases, ya_existia=False)
    except ErrorPlantilla as e:
        return _error(e.codigo, e.mensaje)
