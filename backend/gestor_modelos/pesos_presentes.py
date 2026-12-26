"""¿Están en este Mac los pesos de un modelo? Tener su motor no es tenerlo.

Una sola respuesta para las tres formas en que Brida conoce un modelo: el catálogo, la lista cerrada de pesos de un motor y
el modelo de un servicio. Solo es que sí con todos sus archivos, en cualquiera de las bibliotecas. Aquí se sabe dónde mirar;
si lo que hay está entero lo dice `pesos_estado`. Su gemelo en Rust es `estado_app/pesos.rs`."""
from __future__ import annotations

import os
import stat

from . import bibliotecas, pesos_estado, rutas


def dicho(estado: str) -> bool | None:
    """Sí, no o, si no se ha podido mirar, nada: un disco desconectado no desinstala un modelo."""
    return None if estado == pesos_estado.NO_SE_SABE else estado == pesos_estado.INSTALADO


def alguno(*respuestas: bool | None) -> bool | None:
    """Con un sí basta; sin ninguno, solo es que no si no queda nada por saber."""
    return True if True in respuestas else None if None in respuestas else False


def del_catalogo(spec: dict) -> bool | None:
    """Los archivos que carga su motor. De los que guarda el propio motor (Ollama) no hay ruta que mirar: valen."""
    elegido, motores = spec.get("motor_elegido") or spec.get("motor"), spec.get("motores")
    ficha = motores.get(elegido) if isinstance(motores, dict) else None
    ficha = ficha if isinstance(ficha, dict) and ficha else spec
    estados = [pesos_estado.modelo(ficha[c]) for c in ("ruta", "pesos", "mmproj") if isinstance(ficha.get(c), str) and os.path.isabs(ficha[c])]
    # Con una parte que falta no está, aunque de otra no se sepa.
    return dicho(next((e for e in estados if e not in (pesos_estado.INSTALADO, pesos_estado.NO_SE_SABE)),
                      pesos_estado.NO_SE_SABE if pesos_estado.NO_SE_SABE in estados else pesos_estado.INSTALADO))


def del_bloque(bloque: dict) -> bool | None:
    """Los de un bloque de la lista cerrada de un motor (`pesos` del registro), en su revisión y con su tamaño, si lo declara."""
    copia = bibliotecas.snapshot(bloque["repo"], bloque["commit"])
    for a in bloque["archivos"]:
        estado, info = rutas.stat_acotado(os.path.join(copia, *a["ruta"].split("/")))
        if estado == rutas.LENTO:
            return None
        if estado != rutas.SI or info is None or not stat.S_ISREG(info.st_mode) or info.st_size != a.get("bytes", a.get("tam", info.st_size)):
            return False
    return True


def del_repositorio(repo: str) -> bool | None:
    """Los de alguna revisión del repositorio, en cualquiera de las bibliotecas."""
    revisiones = [os.path.join(snapshots, revision)
                  for hub in bibliotecas.hubs()
                  for snapshots in [os.path.join(hub, "models--" + repo.replace("/", "--"), "snapshots")]
                  for revision in rutas.scandir_nombres_acotado(snapshots)[0]]
    return dicho(pesos_estado.repositorio(revisiones)[0])


def del_servicio(modelo: dict) -> bool | None:
    """Los del modelo de un servicio: en la carpeta que declara o, si ya no están ahí, en la caché de una biblioteca."""
    ruta = modelo.get("ruta")
    return alguno(dicho(pesos_estado.modelo(os.path.expanduser(ruta))) if ruta else False,
                  *(del_repositorio(modelo[c]) for c in ("pesos", "pesos_bf16", "repo") if modelo.get(c)))


def servicio_listo(ident: str) -> bool:
    """El servicio está instalado y tiene su modelo. Uno en marcha lo tiene, aunque lo guarde donde Brida no mira."""
    from urllib.parse import urlsplit

    from . import motores, procesos
    m = motores.registro().get(ident) or {}
    if not motores.instalado(ident):
        return False
    puerto = urlsplit(str((m.get("servicio") or {}).get("url") or "")).port
    return bool(del_servicio(m.get("modelo") or {}) or (puerto and procesos.escucha(puerto)))

