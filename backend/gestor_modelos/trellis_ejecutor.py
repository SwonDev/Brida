"""Ejecutor de malla 3D del gestor: una imagen → GLB texturizado con TRELLIS.2-4B sobre
TRELLIS-Silicon (MPS/Metal). Corre con el Python del entorno de trellis-silicon (`python -I`) y no importa nada
del gestor.

Lee UNA receta por stdin y emite eventos JSON por stdout (listo, cargado, hecho, error), como los demás ejecutores.
Sin red: los pesos los da la caché HF gestionada de Brida (`HF_HUB_OFFLINE=1` y `HF_HUB_CACHE` del llamador), con
los commits de su lista cerrada del registro (TRELLIS.2-4B, el decodificador de estructura esparsa de
TRELLIS-image-large, BiRefNet para el quita-fondo y DINOv3 como condicionador de imagen).

Receta: {"imagen": ruta, "salida": carpeta, "pipeline": "512"|"1024", "pasos": entero o nulo, "semilla": entero}.
`generador` se inyecta en las pruebas (escribe un GLB real en la carpeta de salida y falla si el estado está mal);
por defecto ejecuta el pipeline verdadero (`trellis_silicon.core`: load_pipeline + generate_glb).
"""
import json
import os
import sys
import time

PIPELINES = ("512", "1024")
PASOS_MAX = 50


def _validar(r: dict) -> tuple[str, int | None, int]:
    if not os.path.isfile(str(r.get("imagen") or "")):
        raise ValueError("falta la imagen de entrada")
    if not os.path.isdir(str(r.get("salida") or "")):
        raise ValueError("falta la carpeta de salida")
    pipeline = str(r.get("pipeline") or "512")
    if pipeline not in PIPELINES:
        raise ValueError(f"pipeline debe ser uno de {', '.join(PIPELINES)}")
    pasos = r.get("pasos")
    if pasos is not None:
        pasos = int(pasos)
        if not 1 <= pasos <= PASOS_MAX:
            raise ValueError(f"pasos debe estar entre 1 y {PASOS_MAX}")
    semilla = int(r.get("semilla") or 42)
    if semilla < 0:
        raise ValueError("semilla debe ser cero o positiva")
    return pipeline, pasos, semilla


def _generar_real(r: dict, pipeline: str, pasos: int | None, semilla: int) -> dict:
    """Camino verdadero: el pipeline de TRELLIS-Silicon en MPS. Importa `core` antes que torch (hace el ajuste de
    backend que debe correr primero) y devuelve las métricas del GLB escrito."""
    from trellis_silicon.core import WatchdogEmptyMeshError, generate_glb, load_pipeline
    from trellis_silicon.image_input import open_image

    inicio = time.monotonic()
    # `pipeline` (texto "512"/"1024") decide la resolución; el objeto cargado va aparte para no sobrescribirlo.
    pipe = load_pipeline(pipeline)
    carga_s = round(time.monotonic() - inicio, 2)
    imagen = open_image(r["imagen"])
    base = os.path.join(str(r["salida"]), "malla")
    try:
        resultado = generate_glb(pipe, imagen, seed=semilla, pipeline_type=pipeline, texture_size=1024,
                                 no_texture=False, output_base=base, steps=pasos)
    except WatchdogEmptyMeshError:
        raise RuntimeError("el decodificador produjo una malla vacía: el vigilante de GPU de macOS puede haber "
                           "terminado el kernel; prueba a generar sin pantallas externas conectadas "
                           "(detalle completo en el registro del trabajo)")
    glb = str(resultado.get("glb_path") or "")
    if not glb or not os.path.isfile(glb):
        raise RuntimeError("el pipeline no escribió el GLB anunciado")
    import torch
    mps = torch.backends.mps.is_available()
    return {"glb": glb, "metricas": {
        "carga_s": carga_s,
        "generacion_s": round(float(resultado.get("gen_time") or 0.0), 2),
        "vertices": int(resultado.get("vertices") or 0),
        # El pipeline fijado devuelve `triangles` (no `triangulos`); leer la clave real o sale 0.
        "triangulos": int(resultado.get("triangles") or 0),
        "backend": str(resultado.get("backend") or "sin dato"),
        "dispositivo": "mps" if mps else "cpu",
        "memoria_pico_gib": round(torch.mps.driver_allocated_memory() / 1024 ** 3, 2) if mps else None,
        "pipeline": pipeline, "pasos": pasos if pasos is not None else 12, "semilla": semilla}}


def ejecutar(entrada: dict, generador=None) -> dict:
    """Valida la receta, genera el GLB y devuelve el evento `hecho` con sus archivos y métricas.
    El GLB anunciado debe existir de verdad en disco: el evento no se emite sin archivo."""
    pipeline, pasos, semilla = _validar(entrada)
    resultado = (generador or _generar_real)(entrada, pipeline, pasos, semilla)
    glb = str(resultado.get("glb") or "")
    if not glb or not os.path.isfile(glb):
        raise RuntimeError("el generador no escribió el GLB anunciado")
    return {"evento": "hecho",
            "archivos": [{"ruta": glb, "mime": "model/gltf-binary"}],
            "metricas": resultado.get("metricas") or {}}


def main() -> int:
    os.environ["HF_HUB_OFFLINE"] = "1"
    salida = os.fdopen(os.dup(1), "w", encoding="utf-8")
    os.dup2(2, 1)
    sys.stdout = sys.stderr

    def emitir(**ev):
        salida.write(json.dumps(ev, ensure_ascii=False) + "\n")
        salida.flush()

    try:
        r = json.loads(sys.stdin.read())
        if not isinstance(r, dict):
            raise ValueError("la receta debe ser un objeto JSON")
        emitir(evento="listo")
        inicio = time.monotonic()
        hecho = ejecutar(r)
        emitir(evento="cargado", segundos=round(time.monotonic() - inicio, 2))
        emitir(**hecho)
        return 0
    except Exception as e:   # noqa: BLE001
        emitir(evento="error", codigo="ejecucion", mensaje=f"{type(e).__name__} en el ejecutor de malla 3D")
        return 1


if __name__ == "__main__":
    sys.exit(main())