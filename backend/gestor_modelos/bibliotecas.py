"""Las bibliotecas de modelos de la persona: la vigente y las que se quedaron donde estaban al cambiar de almacén.

Es el lector único: el inventario, el Estudio, el autopiloto, las descargas, la voz y los motores preguntan aquí qué
hay instalado. Lo nuevo se escribe siempre en la vigente (`rutas.NVME`, `rutas.HF_HUB` y `rutas.IMAGEN`).

Las anteriores se declaran en `almacenamiento.json`, en `adicionales[].bibliotecas` del disco donde están
(`almacenamiento_config.cambiar_almacenamiento` y `CambioTroncal` en la app).
"""

from __future__ import annotations

import os
from collections.abc import Iterable, Iterator
from dataclasses import dataclass

from . import almacenamiento_config, rutas


@dataclass(frozen=True)
class Biblioteca:
    raiz: str
    hub: str
    imagen: str

    @property
    def models(self) -> str:
        return os.path.join(self.raiz, "models")

    @property
    def packs(self) -> str:
        return os.path.join(self.raiz, "packs")


def vigente() -> Biblioteca:
    return Biblioteca(rutas.NVME, rutas.HF_HUB, rutas.IMAGEN)


def _declaradas() -> Iterator[tuple[str, str | None]]:
    """(raíz, caché de modelos si no está en su sitio habitual) de cada biblioteca anterior. La del disco del Mac se
    mira siempre: pudo ser el almacén antes de que los cambios se declararan."""
    for adicional in almacenamiento_config.cargar().get("adicionales") or []:
        for datos in (adicional.get("bibliotecas") or []) if isinstance(adicional, dict) else []:
            raiz = datos.get("raiz") if isinstance(datos, dict) else None
            if isinstance(raiz, str) and raiz.startswith("/"):
                hub = datos.get("hf_hub")
                yield raiz, hub if isinstance(hub, str) and hub.startswith("/") else None
    if de_este_mac := almacenamiento_config.raiz_modelos("/", os.path.expanduser("~")):
        yield str(de_este_mac), None


def _repartidas() -> tuple[list[Biblioteca], list[str]]:
    """(bibliotecas anteriores que se pueden leer ahora, raíces de las que no: su disco falta, no contesta o es otro)."""
    vistas = {almacenamiento_config._comparable(os.path.normpath(rutas.NVME))}
    legibles, sin_disco = [], []
    for raiz, hub in _declaradas():
        clave = almacenamiento_config._comparable(os.path.normpath(raiz))
        if clave in vistas:
            continue
        vistas.add(clave)
        confiable = almacenamiento_config.identidad_raiz(raiz)["confianza"] in almacenamiento_config.CONFIANZAS_CONFIABLES
        estado = rutas.es_directorio_acotado(raiz) if confiable else rutas.LENTO
        if estado == rutas.SI:
            legibles.append(Biblioteca(raiz, hub or os.path.join(raiz, "huggingface", "hub"),
                                       os.path.join(raiz, "imagen")))
        elif estado != rutas.NO:
            sin_disco.append(raiz)
    return legibles, sin_disco


def anteriores() -> list[Biblioteca]:
    """Las que se pueden leer ahora: su disco está conectado y es el declarado."""
    return _repartidas()[0]


def exigir_todas() -> None:
    """Lanza `OSError` si falta alguna: lo que haya en ella puede usar archivos de las demás."""
    for ruta in _repartidas()[1]:
        raise OSError(rutas.volumen_caido(ruta) or f"{ruta} no responde")
    for ruta in (*hubs(), *(b.imagen for b in todas())):
        if causa := rutas.volumen_caido(ruta):
            raise OSError(causa)


def todas() -> list[Biblioteca]:
    """La vigente primero."""
    return [vigente(), *anteriores()]


def raices() -> list[str]:
    """Todo lo que contiene modelos de la persona: cada biblioteca y su caché, que puede estar en otra carpeta."""
    return list(dict.fromkeys(ruta for b in todas() for ruta in (b.raiz, b.hub)))


def hubs() -> list[str]:
    """Las cachés de Hugging Face, sin repetir: la elegida, la que cuelga del almacén y las anteriores."""
    return list(dict.fromkeys([rutas.HF_HUB, os.path.join(rutas.NVME, "huggingface", "hub"),
                               *(b.hub for b in anteriores())]))


def _primera(candidatas: list[str], tipo) -> str:
    """La primera que existe; si no está ninguna, la de la biblioteca vigente, que es donde se escribiría."""
    return next((c for c in candidatas if tipo(c) == rutas.SI), candidatas[0])


def _nombre_repo(repo: str) -> str:
    return "models--" + str(repo).replace("/", "--")


def hub_de(repo: str, revision: str) -> str:
    """La caché que tiene ESA revisión: otra revisión, o una descarga a medias, en la vigente no tapa la buena."""
    instantanea = snapshot(repo, revision)
    return os.path.dirname(os.path.dirname(os.path.dirname(instantanea)))


def snapshot(repo: str, revision: str) -> str:
    return _primera([os.path.join(hub, _nombre_repo(repo), "snapshots", str(revision)) for hub in hubs()],
                    rutas.es_directorio_acotado)


def repositorio(repo: str) -> str:
    """El repositorio que tiene alguna revisión: una descarga recién empezada en la vigente no tapa el completo."""
    candidatas = [os.path.join(hub, _nombre_repo(repo)) for hub in hubs()]
    con_revision = (c for c in candidatas if rutas.scandir_nombres_acotado(os.path.join(c, "snapshots"))[0])
    return next(con_revision, None) or _primera(candidatas, rutas.es_directorio_acotado)


def hub_que_contiene(ruta: str) -> str:
    """La caché donde está `ruta`: un motor aislado necesita leerla entera, porque la instantánea enlaza a sus blobs."""
    return next((hub for hub in hubs() if almacenamiento_config.contiene(hub, ruta)), rutas.HF_HUB)


def cache_unica(destino: str, revisiones: Iterable[tuple[str, str]] = ()) -> str:
    """Una sola caché con los repositorios de todas, para los motores que buscan un modelo por su nombre: la vigente
    si no hay más; si las hay, `destino` con un enlace a cada repositorio. Con `revisiones` ((repo, commit)), cada uno
    sale de la que tiene ese commit."""
    otras = [hub for hub in hubs()[1:] if rutas.es_directorio_acotado(hub) == rutas.SI]
    if not otras:
        return rutas.HF_HUB
    repos: dict[str, str] = {}
    for hub in (rutas.HF_HUB, *otras):
        for nombre in rutas.scandir_nombres_acotado(hub)[0]:
            if nombre.startswith("models--"):
                repos.setdefault(nombre, os.path.join(hub, nombre))
    repos.update({_nombre_repo(repo): os.path.join(hub_de(repo, commit), _nombre_repo(repo)) for repo, commit in revisiones})
    os.makedirs(destino, mode=0o700, exist_ok=True)
    for nombre in os.listdir(destino):
        enlace = os.path.join(destino, nombre)
        if os.path.islink(enlace) and os.readlink(enlace) != repos.get(nombre):
            os.unlink(enlace)
    for nombre, repo in repos.items():
        if not os.path.lexists(os.path.join(destino, nombre)):
            os.symlink(repo, os.path.join(destino, nombre))
    return destino


def modelo(*partes: str) -> str:
    """Una carpeta o archivo de `models/`."""
    return _primera([os.path.join(b.models, *partes) for b in todas()], lambda ruta: rutas.stat_acotado(ruta)[0])


def enlazar(destino: str, enlace: str) -> None:
    """Crea `enlace` hacia `destino`: relativo si los dos están en la biblioteca vigente, para que siga valiendo cuando
    se mueva a otro disco; si no, absoluto."""
    raiz = os.path.realpath(rutas.NVME)
    carpeta = os.path.realpath(os.path.dirname(enlace))
    real = os.path.join(os.path.realpath(os.path.dirname(destino)), os.path.basename(destino))
    dentro = almacenamiento_config.contiene(raiz, carpeta) and almacenamiento_config.contiene(raiz, real)
    os.symlink(os.path.relpath(real, carpeta) if dentro else destino, enlace)


def imagen(ident: str) -> str:
    """El archivo de un recurso del Estudio por su id, que es su ruta dentro de `imagen/`."""
    return _primera([os.path.join(b.imagen, ident) for b in todas()],
                    lambda ruta: rutas.stat_acotado(ruta)[0])
