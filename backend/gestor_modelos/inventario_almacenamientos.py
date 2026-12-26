"""Inventario de almacenamientos conectados (`almacenamientos.json`).

Dice qué almacenamientos están conectados, con su papel y su espacio, y de cuál sale cada modelo del catálogo y
cada motor instalado. Lo escribe el vigilante en cada pasada; la barra y la app solo lo leen.

`construir` es pura: recibe los volúmenes montados, el troncal y las bibliotecas ya verificados, las rutas de
modelos y motores, y una función que da el dispositivo de una ruta (``None`` si no existe). `recoger` reúne esos
datos del sistema real y `escribir` publica el resultado de forma atómica con permisos 0600.
"""
from __future__ import annotations

import datetime as _dt
import os
from pathlib import Path
from typing import Any, Callable, Iterable

from . import almacenamiento_config

VERSION = 1
ARCHIVO = "almacenamientos.json"
ID_INTERNO = "interno"
# El volumen de datos del sistema (APFS): `/Users` y `~` cuelgan de él, con un `st_dev` propio en algunos Mac.
DATOS_SISTEMA = "/System/Volumes/Data"
_ORDEN_TIPO = {"red": 1, "externo": 1, "interno": 2}


def host_de(identificador: str | None) -> str | None:
    """Host de un identificador `red:<tipo>://<host>/<recurso>`."""
    if not isinstance(identificador, str) or not identificador.startswith("red:"):
        return None
    _, separador, resto = identificador.partition("://")
    host = resto.split("/", 1)[0] if separador else ""
    return host or None


def _asignar(ruta: str, volumenes: list[dict], dispositivo_de: Callable[[str], int | None]) -> dict | None:
    dispositivo = dispositivo_de(ruta)
    if dispositivo is None:
        return None
    return next((v for v in volumenes if dispositivo in v["dispositivos"]), None)


def construir(*, volumenes: Iterable[dict], troncal: dict | None, bibliotecas: Iterable[dict],
              modelos: dict[str, str], motores: dict[str, str],
              dispositivo_de: Callable[[str], int | None], fecha: str) -> dict[str, Any]:
    """Arma el contenido de `almacenamientos.json` (función pura).

    - `volumenes`: montados, cada uno con `punto`, `dispositivos` (conjunto de `st_dev`), `tipo` (interno, externo
      o red), `id`, `nombre`, `libre_bytes` y `total_bytes`.
    - `troncal` y `bibliotecas`: configurados y montados, con `raiz`, `id`, `nombre`, (bibliotecas) `tipos` y
      `verificado`. Uno montado cuya identidad no se pudo verificar (`verificado` falso, con `motivo`) aparece con el
      papel `sin_verificar` en vez de `troncal` o `biblioteca:<tipo>`: está conectado, pero no se usa.
    - `modelos` y `motores`: {ident: ruta}. Lo que no existe (`dispositivo_de` da ``None``) no aparece.
    """
    vols = [dict(v, papeles=[], dispositivos=set(v["dispositivos"])) for v in volumenes]

    def papel(volumen: dict, nombre: str) -> None:
        if nombre not in volumen["papeles"]:
            volumen["papeles"].append(nombre)

    def configurado(entrada: dict, nombre_papel: str) -> dict | None:
        volumen = _asignar(str(entrada.get("raiz") or ""), vols, dispositivo_de)
        if volumen is None:
            return None
        if entrada.get("verificado") is False:
            nombre_papel = "sin_verificar"
            volumen["motivo"] = entrada.get("motivo")
        if isinstance(entrada.get("id"), str) and entrada["id"]:
            volumen["id"] = entrada["id"]
        nombre = entrada.get("nombre")
        if volumen["tipo"] != "interno" and isinstance(nombre, str) and nombre.strip():
            volumen["nombre"] = nombre.strip()
        papel(volumen, nombre_papel)
        return volumen

    del_troncal = configurado(troncal, "troncal") if troncal else None
    for biblioteca in bibliotecas:
        for tipo in biblioteca.get("tipos") or []:
            configurado(biblioteca, f"biblioteca:{tipo}")

    def origenes(rutas_por_ident: dict[str, str]) -> dict[str, dict]:
        resultado = {}
        for ident, ruta in sorted(rutas_por_ident.items()):
            volumen = _asignar(ruta, vols, dispositivo_de)
            if volumen is None:
                continue
            if volumen is not del_troncal:
                papel(volumen, "modelos_mac")
            resultado[ident] = {"almacenamiento": volumen["id"], "ruta": ruta}
        return resultado

    salida_modelos, salida_motores = origenes(modelos), origenes(motores)
    visibles = [v for v in vols if v["papeles"] and v.get("id")]
    visibles.sort(key=lambda v: (0 if "troncal" in v["papeles"] else _ORDEN_TIPO.get(v["tipo"], 1), v["nombre"]))
    return {
        "version": VERSION,
        "fecha": fecha,
        "almacenamientos": [{
            "id": v["id"], "nombre": v["nombre"], "tipo": v["tipo"],
            "detalle": host_de(v["id"]) if v["tipo"] == "red" else None,
            "ruta": v["punto"], "papeles": v["papeles"],
            "libre_bytes": v.get("libre_bytes"), "total_bytes": v.get("total_bytes"),
            "motivo": v.get("motivo"),
        } for v in visibles],
        "modelos": {k: v for k, v in salida_modelos.items() if any(v["almacenamiento"] == x["id"] for x in visibles)},
        "motores": {k: v for k, v in salida_motores.items() if any(v["almacenamiento"] == x["id"] for x in visibles)},
    }


# --- Recogida del sistema real ---

def _dispositivo(ruta: str) -> int | None:
    """`st_dev` de la ruta; ``None`` si no existe o pasa por un recurso de red que no responde (no se toca)."""
    real = almacenamiento_config.realpath_seguro(ruta)
    if real is None:
        return None
    try:
        return os.stat(real).st_dev
    except OSError:
        return None


def _espacio(punto: str) -> tuple[int | None, int | None]:
    if not almacenamiento_config.ruta_accesible(punto):
        return None, None
    try:
        datos = os.statvfs(punto)
    except OSError:
        return None, None
    return datos.f_bavail * datos.f_frsize, datos.f_blocks * datos.f_frsize


def volumenes_montados(raiz_volumenes: str = "/Volumes", tabla: list[dict] | None = None) -> list[dict]:
    """El disco del Mac y cada volumen montado bajo /Volumes, según la tabla de montajes (sin tocar ninguno).

    Un recurso de red cuyo anfitrión no responde no aparece: cuenta como no conectado.
    """
    internos = {d for d in (_dispositivo("/"), _dispositivo(DATOS_SISTEMA)) if d is not None}
    libre, total = _espacio(DATOS_SISTEMA if os.path.isdir(DATOS_SISTEMA) else "/")
    volumenes = [{"punto": "/", "dispositivos": internos, "tipo": "interno", "id": ID_INTERNO,
                  "nombre": almacenamiento_config.nombre_del_disco_del_mac(), "libre_bytes": libre, "total_bytes": total}]
    prefijo = raiz_volumenes.rstrip("/") + "/"
    tabla = almacenamiento_config.montajes() if tabla is None else tabla
    puntos = sorted({m["punto"] for m in tabla if m.get("punto", "").startswith(prefijo)
                     and "/" not in m["punto"][len(prefijo):]})
    for punto in puntos:
        nombre = os.path.basename(punto)
        if not almacenamiento_config.ruta_accesible(punto):
            continue
        dispositivo = _dispositivo(punto)
        if dispositivo is None or dispositivo in internos:
            continue
        identificador = almacenamiento_config._uuid_del_volumen(Path(punto))
        libre, total = _espacio(punto)
        volumenes.append({"punto": punto, "dispositivos": {dispositivo},
                          "tipo": "red" if (identificador or "").startswith("red:") else "externo",
                          "id": identificador or f"ruta:{punto}", "nombre": nombre, "libre_bytes": libre, "total_bytes": total})
    return volumenes


def configurados(config: dict | None = None) -> tuple[dict | None, list[dict]]:
    """(troncal, bibliotecas) de `almacenamiento.json` que están montados (verificados o no)."""
    config = almacenamiento_config.cargar() if config is None else config

    def entrada(asignacion: Any) -> dict | None:
        estado = almacenamiento_config.verificar_volumen(asignacion)
        if estado["estado"] == almacenamiento_config.NO_CONECTADO:
            return None
        verificado = estado["estado"] == almacenamiento_config.CONECTADO
        return {"raiz": str(estado["raiz"] if verificado else estado["punto"]), "id": asignacion.get("uuid"),
                "nombre": asignacion.get("nombre"), "verificado": verificado, "motivo": estado["motivo"]}

    troncal = entrada(config.get("troncal")) if isinstance(config.get("troncal"), dict) else None
    bibliotecas = []
    for adicional in config.get("adicionales") or []:
        if not isinstance(adicional, dict) or not isinstance(adicional.get("volumen"), dict):
            continue
        tipos = [t for t in adicional.get("tipos") or [] if isinstance(t, str) and t]
        datos = entrada(adicional["volumen"]) if tipos else None
        if datos is not None:
            bibliotecas.append({**datos, "tipos": tipos})
    return troncal, bibliotecas


def ruta_modelo(spec: dict, hubs: Iterable[str] = ()) -> str | None:
    """Ruta de los pesos de un modelo del catálogo: `modelo_dir`, `pesos` o `ruta`; si solo trae `modelo_hf`, su
    repositorio en una caché de Hugging Face."""
    for campo in ("modelo_dir", "pesos", "ruta"):
        valor = spec.get(campo)
        if isinstance(valor, str) and valor.startswith(("/", "~/")):
            ruta = os.path.expanduser(valor)
            if almacenamiento_config.realpath_seguro(ruta) is not None:
                return ruta
    repo = spec.get("modelo_hf")
    if isinstance(repo, str) and repo.count("/") == 1:
        carpeta = "models--" + repo.split(":", 1)[0].replace("/", "--")
        for hub in hubs:
            ruta = os.path.join(hub, carpeta)
            real = almacenamiento_config.realpath_seguro(ruta)
            if real is not None and os.path.isdir(real):
                return ruta
    return None


def rutas_modelos(catalogo: dict, hubs: Iterable[str] = ()) -> dict[str, str]:
    hubs = list(hubs)
    resultado = {}
    for ident, spec in (catalogo or {}).items():
        if isinstance(spec, dict):
            ruta = ruta_modelo(spec, hubs)
            if ruta:
                resultado[ident] = ruta
    return resultado


def raiz_motor(binario: str) -> str:
    """Raíz visible de un motor: hasta su enlace `actual` si lo tiene; si no, el propio ejecutable."""
    partes = binario.split(os.sep)
    return os.sep.join(partes[:partes.index("actual") + 1]) if "actual" in partes else binario


def rutas_motores() -> dict[str, str]:
    from . import motores
    resultado = {}
    for ident in motores.registro():
        try:
            binario = motores.binario(ident)
        except Exception:  # noqa: BLE001 — un motor mal declarado no tumba el inventario
            binario = None
        if binario:
            resultado[ident] = raiz_motor(binario)
    return resultado


def recoger(catalogo: dict) -> dict[str, Any]:
    from .bibliotecas import hubs
    troncal, bibliotecas = configurados()
    return construir(volumenes=volumenes_montados(), troncal=troncal, bibliotecas=bibliotecas,
                     modelos=rutas_modelos(catalogo, hubs()), motores=rutas_motores(),
                     dispositivo_de=_dispositivo,
                     fecha=_dt.datetime.now().astimezone().isoformat(timespec="seconds"))


def escribir(datos: dict[str, Any], destino: str | None = None) -> str:
    from . import rutas, util
    destino = destino or rutas.estado(ARCHIVO)
    util.guardar_json(destino, datos, 0o600)
    return destino
