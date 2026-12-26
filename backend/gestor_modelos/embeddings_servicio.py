"""Embeddings bajo demanda con Mistral Multimodal Embed: lo que busca en los documentos donde no está EmbeddingGemma.

`asegurar()` devuelve la URL del servicio y lo arranca si hace falta. Se apaga solo tras `REPOSO_S` sin peticiones: en un
Mac pequeño no ocupa memoria mientras no se usa. Solo escucha en loopback y nunca descarga.
"""

from __future__ import annotations

import os
import signal
import subprocess
import time

from . import autoaprovision_catalogo as catalogo, bibliotecas, idioma, modalidades, procesos, rutas, util

CANDIDATO = "embeddings-mistral-1b"
PUERTO, REPOSO_S, ESPERA_ARRANQUE_S = 8829, 300, 120
URL, MODELO = f"http://127.0.0.1:{PUERTO}", "mistral-multimodal-embed-1b"


class NoDisponible(RuntimeError):
    """El servicio no puede atender ahora; el mensaje es para la persona."""


def _carpeta() -> str:
    fuente = catalogo.candidato(CANDIDATO)["fuente"]
    return bibliotecas.snapshot(fuente["repo"], fuente["revision"])


def instalado() -> bool:
    from . import aprovision_plan
    c = catalogo.candidato(CANDIDATO)
    return aprovision_plan.motor_instalado(c["motor"]) and aprovision_plan.pesos_completos(c)


def _es_de_brida() -> bool:
    """¿Escucha el adaptador de Brida? Se mira el proceso y no lo que contesta: va a recibir texto de los documentos.
    El núcleo solo enseña los sockets de la misma cuenta, así que el de otra no pasa."""
    pid = next(iter(procesos.oyentes(PUERTO) or ()), None)
    return bool(pid) and modalidades.adaptador_mistral_embed() in procesos.orden_de(pid)


def _declarada() -> bool:
    return bool(os.environ.get("GESTOR_MISTRAL_EMBED_URL"))


def en_marcha(modelo: str, url_de) -> str:
    """La URL a la que pedir los embeddings de `modelo`: el de Mistral se arranca al usarlo; las demás las da `url_de`.
    `NoDisponible` si no puede atender: no se sigue con la URL por omisión, que podría ser de otro programa."""
    return asegurar() if modelo == MODELO and not _declarada() else url_de(modelo)


def de_fiar(url: str) -> bool:
    """Se mira antes de cada envío: el servicio se apaga en reposo y otro programa podría quedarse con su puerto a mitad
    de un indexado."""
    return url.rstrip("/") != URL or _declarada() or _es_de_brida()


def _responde() -> bool:
    salud = procesos.http_json(PUERTO, "/health", 2)
    return isinstance(salud, dict) and salud.get("model") == MODELO and _es_de_brida()


def asegurar(*, lanzar=None) -> str:
    """URL del servicio, en marcha. `NoDisponible` si no está instalado, no arranca o el puerto es de otro."""
    if _responde():
        return URL
    if not instalado():
        raise NoDisponible(idioma.texto("embeddings_sin_instalar"))
    with util.cerrojo(rutas.estado("embeddings-servicio.lock"), plazo_s=ESPERA_ARRANQUE_S) as turno:
        if not turno.adquirido:
            raise NoDisponible(idioma.texto("embeddings_no_arranca"))
        if _responde():   # lo arrancó quien tenía el turno
            return URL
        if procesos.escucha(PUERTO):
            raise NoDisponible(idioma.texto("embeddings_puerto_ocupado", puerto=str(PUERTO)))
        from . import motores
        orden = modalidades.comando_mistral_embed(motores.binario("mlx-vlm"), _carpeta(), PUERTO, variante="4bit",
                                                  reposo_s=REPOSO_S)
        proceso = (lanzar or _lanzar)(orden)
        limite = time.monotonic() + ESPERA_ARRANQUE_S
        while time.monotonic() < limite and proceso.poll() is None:
            if _responde():
                return URL
            time.sleep(0.25)
        if proceso.poll() is None:
            os.killpg(proceso.pid, signal.SIGTERM)
        raise NoDisponible(idioma.texto("embeddings_no_arranca"))


def _lanzar(orden: list[str]) -> subprocess.Popen:
    with util.abrir_privado(rutas.estado("embeddings-servicio.log"), "w") as registro:
        return subprocess.Popen(orden, cwd=rutas.cwd_seguro(), stdin=subprocess.DEVNULL, stdout=registro,
                                stderr=subprocess.STDOUT, start_new_session=True)
