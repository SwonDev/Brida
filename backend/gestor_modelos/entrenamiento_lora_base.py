"""Descarga de base HF, espacio y verificación íntegra de snapshots para LoRA."""
from __future__ import annotations

import math

from . import bibliotecas, cache_hf, cantidades, entrenamiento_lora_registro as core

def _normalizar_manifiesto_base(receta: dict, datos) -> dict | None:
    """Acepta solo un manifiesto fijado a commit con rutas seguras y tamaño para cada archivo."""
    if not isinstance(datos, dict) or datos.get("repo") != receta["base"]["repo"]:
        return None
    sha, archivos = datos.get("sha"), datos.get("archivos")
    if not isinstance(sha, str) or not core.re.fullmatch(r"[0-9a-f]{40}", sha) or not isinstance(archivos, list):
        return None
    normalizados, rutas_vistas = [], set()
    for archivo in archivos:
        if not isinstance(archivo, dict):
            return None
        ruta, tam, sha256 = archivo.get("ruta"), archivo.get("tam"), archivo.get("sha256")
        if (not isinstance(ruta, str) or not ruta or ruta.startswith("/") or "\\" in ruta
                or any(ord(c) < 32 or ord(c) == 127 for c in ruta)
                or any(parte in ("", ".", "..") for parte in ruta.split("/"))
                or isinstance(tam, bool) or not isinstance(tam, int) or tam <= 0 or ruta in rutas_vistas):
            return None
        if sha256 is not None and (not isinstance(sha256, str) or not core.re.fullmatch(r"[0-9a-f]{64}", sha256)):
            return None
        rutas_vistas.add(ruta)
        normalizados.append({"ruta": ruta, "tam": tam, "sha256": sha256})
    if not normalizados:
        return None
    return {"repo": receta["base"]["repo"], "sha": sha, "archivos": normalizados}


def _manifiesto_base(receta: dict, trabajo: dict | None = None) -> dict | None:
    """Manifiesto ya aceptado en el trabajo o en el estado local; no exige red."""
    meta = (trabajo or {}).get("meta") or {}
    manifiesto = core._normalizar_manifiesto_base(receta, meta.get("base_manifiesto"))
    if manifiesto:
        return manifiesto
    return core._normalizar_manifiesto_base(receta, core.util.leer_json(core.rutas.estado(core.RUTA_MANIFIESTO_BASE), None))


def _guardar_manifiesto_base(receta: dict, datos, tid: str | None = None) -> dict:
    manifiesto = core._normalizar_manifiesto_base(receta, datos)
    if manifiesto is None:
        raise core.ErrorEntrenamiento("descarga", "Hugging Face no devolvió la lista completa de archivos de la base")
    core.util.guardar_json(core.rutas.estado(core.RUTA_MANIFIESTO_BASE), manifiesto, modo=0o600)
    if tid:
        trabajo = core.trabajos.leer(tid) or {}
        core.trabajos.actualizar(tid, meta={**(trabajo.get("meta") or {}), "base_manifiesto": manifiesto})
    return manifiesto


def _instantánea_local(receta: dict, manifiesto: dict | None = None) -> str | None:
    """La instantánea solo es completa si cada archivo declarado existe y conserva su tamaño."""
    repo = receta["base"]["repo"]
    manifiesto = core._normalizar_manifiesto_base(receta, manifiesto) if manifiesto else core._manifiesto_base(receta)
    if manifiesto is None:
        return None
    carpeta = bibliotecas.snapshot(repo, manifiesto["sha"])
    return carpeta if core._snapshot_intacto(carpeta, manifiesto) else None


def _snapshot_intacto(carpeta: str, manifiesto: dict | None = None) -> bool:
    """Valida todos los archivos del commit contra el manifiesto sin releer los pesos completos."""
    if not isinstance(manifiesto, dict) or not core.os.path.isdir(carpeta):
        return False
    raiz_repo = core.os.path.realpath(core.os.path.dirname(core.os.path.dirname(carpeta)))
    archivos = manifiesto.get("archivos")
    if not archivos:
        return False
    for archivo in archivos:
        ruta = core.os.path.join(carpeta, *archivo["ruta"].split("/"))
        if not core.os.path.isfile(ruta):
            return False
        try:
            if cache_hf.real_de_instantanea(ruta, raiz_repo) is None or core.os.path.getsize(ruta) != archivo["tam"]:
                return False
        except (OSError, ValueError):
            return False
    return True


def _base_en_cache(receta: dict) -> bool:
    """¿La base de la receta está completa en la caché HF gestionada (no hace falta descargar ~36 GB)?"""
    return core._instantánea_local(receta) is not None


def _bytes_descarga(receta: dict) -> int:
    """Lo que falta por descargar de la base: nada si ya está completa."""
    return 0 if core._base_en_cache(receta) else receta["base"]["bytes_aprox"]


def _bytes_requeridos(receta: dict) -> int:
    """Descarga de la base si falta + margen de checkpoints y salidas del entrenamiento."""
    return core._bytes_descarga(receta) + 2 * 1024 ** 3   # checkpoints, optimizer y salidas de preview


def espacio_estado(receta: dict) -> dict:
    """Aviso de espacio antes de descargar/entrenar (Krea 2 Raw ~36 GB). Reutiliza `espacio.comprobar`; no
    lanza la excepción al llamador: la convierte en un motivo visible."""
    requeridos = core._bytes_requeridos(receta)
    try:
        info = core.espacio.comprobar(core.rutas.HF_HUB, requeridos)
    except RuntimeError:
        necesario = core.espacio.requerido_bytes(requeridos)
        return {"suficiente": False, "necesario_bytes": necesario, "disponible_bytes": None,
                "motivo": core.idioma.texto("entrenamiento_sin_espacio", tamano=cantidades.disco(necesario, core.idioma.resolver()))}
    except (OSError, ValueError) as e:
        return {"suficiente": False, "necesario_bytes": None, "disponible_bytes": None,
                "motivo": core._mensaje_fallo("espacio", e)}
    return {"suficiente": True, "necesario_bytes": info["necesario_bytes"],
            "disponible_bytes": info["disponible_bytes"], "motivo": None}


def _asegurar_base(tid: str, receta: dict) -> None:
    """La base local está completa o se descarga con el descargador de Brida (reanudable y con la cuenta
    HF del llavero). El entrenamiento nunca arranca en modo offline con una copia incompleta. Una
    cancelación pedida antes de descargar evita gastar la descarga de ~36 GB."""
    if core._peticion(core.trabajos.leer(tid) or {}) == "cancelar":
        return
    trabajo = core.trabajos.leer(tid) or {}
    manifiesto = core._manifiesto_base(receta, trabajo)
    if core._instantánea_local(receta, manifiesto):
        return
    from . import hf
    repo = receta["base"]["repo"]
    token = core.credenciales.leer("hf")
    core.trabajos.actualizar(tid, estado="descargando")
    if manifiesto is None:
        try:
            info = hf.info_modelo(repo, token=token)
            manifiesto = core._guardar_manifiesto_base(receta, info, tid)
        except core.ErrorEntrenamiento:
            raise
        except Exception as e:
            raise core.ErrorEntrenamiento("descarga", core._mensaje_fallo("descarga", e)) from e
    else:
        manifiesto = core._guardar_manifiesto_base(receta, manifiesto, tid)

    def cancelada(_hechos: int, _total: int | None) -> bool:
        return core._peticion(core.trabajos.leer(tid) or {}) == "cancelar"

    archivos = manifiesto["archivos"]
    try:
        hf.descargar(
            repo, manifiesto["sha"], [hf._patron_literal(a["ruta"]) for a in archivos],
            token=token, cache_dir=core.rutas.HF_HUB,
            al_progreso=cancelada, total=sum(a["tam"] for a in archivos), archivos=archivos,
        )
    except hf.Cancelado:
        raise
    except Exception as e:
        raise core.ErrorEntrenamiento("descarga", core._mensaje_fallo("descarga", e)) from e
    if not core._instantánea_local(receta, manifiesto):
        raise core.ErrorEntrenamiento("descarga", "La descarga quedó incompleta o no coincide con los archivos publicados de la base.")
