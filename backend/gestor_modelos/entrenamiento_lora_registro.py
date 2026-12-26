"""Registro, contrato y cola del entrenamiento LoRA de difusión (mflux + Krea 2 Raw).

La descarga y verificación de la base viven en `entrenamiento_lora_base`; el worker, el runtime y la publicación, en
`entrenamiento_lora_worker`. Aquí se conservan el registro, la cola, el contrato de estado y los imports públicos de App/MCP.

Cierra el ciclo entrenar → usar de la fila 4: valida el dataset, estima o mide memoria, lanza un trabajo reanudable, extrae
el adaptador del checkpoint de mflux, convierte sus claves al formato que carga el `LoraLoaderModelOnly` del ComfyUI del
Estudio y lo publica con procedencia (hash, licencia y origen) en la biblioteca de LoRAs que lee el Estudio.

Base técnica de la unidad: candidato único **mflux 0.24.0 + Krea 2 Raw**
(QLoRA q8, rank 16, 28 bloques, gradient checkpointing), aplicado sobre Krea 2 Turbo por ComfyUI. El pico de
memoria y el tiempo por paso no están publicados para esta receta en Mac: antes de medir, la UI dice «sin dato en
este Mac» y no recomienda automáticamente que cabe; la primera ejecución registra consumo y tiempos para
calibrar. Krea 2 Raw es gated y ocupa ~36 GB: se avisa del espacio antes y la descarga va por la vía de Brida
(raíz HF gestionada + cuenta HF del llavero, sin persistir el token ni usar `hf auth login`).

Decisiones que no son obvias:

- **Reutiliza, no duplica.** El dataset se valida con `datasets_lora` (su contrato, extendido con el
  perfil `krea-2-raw`); el runtime MFLUX se detecta con `motores.binario` y su entorno con la convención de
  `generar.entorno_generacion` (MFLUX_* y cachés en el volumen de datos, nada bajo `~/`); el espacio con `espacio`; el
  registro de trabajo con `trabajos`; la credencial HF con `credenciales` (solo en el entorno del proceso, nunca
  en disco ni en logs).
- **La conversión de claves está verificada contra ComfyUI v0.48.0** (el tag que fija Brida): mflux deja claves
  `transformer.blocks.N.attn.wq.lora_A/B.weight` dentro de `checkpoints/NNNNNNN_checkpoint.zip`; ComfyUI
  registra para Krea 2 las rutas `diffusion_model.blocks.N.attn.wq` etc. (`comfy/lora.py:373-383` +
  `comfy/utils.py:krea2_to_diffusers` + `comfy/weight_adapter/lora.py:160-180`), así que renombrar el prefijo
  `transformer.` → `diffusion_model.` hace que el adaptador resuelva tal cual. `_resuelve_comfyui` comprueba el
  resultado contra ese mapa antes de publicar.
- **Pausa y reanudación honestas.** mflux no tiene pausa cooperativa: guarda checkpoint cada `save_frequency`
  pasos y al terminar. «Pausar» interrumpe el entrenador (SIGINT) y deja el último checkpoint válido como punto
  de reprise; «Reanudar» continúa con `--resume` desde el último checkpoint *verificado* (si el último quedó a
  medias por la interrupción, se retrocede al anterior válido). Un paso en curso se repite; nunca se pierde trabajo
  ya guardado.
- **Sin rutas absolutas en el contrato.** Las respuestas informan de identificadores, estados y cifras; ningún
  mensaje reproduce una ruta personal, un caption ni el token.
"""
from __future__ import annotations

import argparse
import contextlib
import hashlib
import importlib
import json
import os
import platform
import re
import signal
import struct
import subprocess
import sys
import time
import uuid

from . import (cantidades, credenciales, datasets_lora, espacio, idioma, motores, procesos, rutas, trabajos, util)
from .limites_entrenamiento import LIMITES, PREDETERMINADOS

VERSION_CONTRATO = 1
TIPO_TRABAJO = "entrenamiento-lora"

# ── Receta única (allowlist cerrada): mflux 0.24.x + Krea 2 Raw ───────────────────────────────────────────────
# Versiones y hashes verificados contra PyPI (rueda 0.24.0, SHA-256 publicado) y la receta del README de Krea 2
# dentro del propio wheel. No se atribuye al release el entrenamiento de Qwen-Image-2.1.
RECETA_KREA2_RAW = {
    "id": "krea2-raw-lora",
    "nombre": "Krea 2 Raw · LoRA q8",
    "base": {
        "repo": "krea/Krea-2-Raw",
        "gated": True,
        "licencia": "LicenseRef-krea-2-community-license",
        "bytes_aprox": 35_700_000_000,   # ~35,7 GB en el hub (transformer 26,28 + text_encoder 8,88 + VAE 0,51)
    },
    "entrenador": {"nombre": "mflux", "version": "0.24.0", "version_maxima_exclusiva": "0.25.0",
                    "rueda_sha256": "682368f04a1b2b0871144a8d57b7f7866e84dd0fd2bc3a765d1d57918e21237e"},
    "perfil_dataset": "krea-2-raw",
    "qlora": {"quantize": 8, "rank": 16, "bloques": 28, "batch": 1, "max_resolution": 512,
               "gradient_checkpointing": True, "optimizer": "AdamW", "learning_rate": 2e-4},
    "aplicacion": {"motor": "comfyui", "nodo": "LoraLoaderModelOnly", "plantilla": "krea2-txt2img",
                    "familia": "krea2"},
}
BYTES_ENTRENADOR_APROX = 1_100_000_000   # el runtime de mflux 0.24.0 ya instalado, con sus dependencias
RECETAS = (RECETA_KREA2_RAW,)
RECETA_POR_ID = {r["id"]: r for r in RECETAS}

# Las siete dianas de la receta sobre los 28 bloques (README de Krea 2 en el wheel 0.24.0).
DIANAS = tuple(
    (f"blocks.{{block}}.{familia}.{nombre}", {"start": 0, "end": RECETA_KREA2_RAW["qlora"]["bloques"]})
    for familia, nombres in (("attn", ("wq", "wk", "wv", "wo")), ("mlp", ("gate", "up", "down")))
    for nombre in nombres
)

# Rutas de módulo que ComfyUI v0.48.0 resuelve para Krea 2 tras el renombrado del prefijo (verificado en
# `comfy/lora.py` y `comfy/utils.py:krea2_to_diffusers` del tag fijado por Brida). Se comprueban antes de publicar.
_MODULOS_COMFYUI = frozenset(
    f"diffusion_model.blocks.{n}.{familia}.{nombre}"
    for n in range(RECETA_KREA2_RAW["qlora"]["bloques"])
    for familia, nombres in (("attn", ("wq", "wk", "wv", "wo")), ("mlp", ("gate", "up", "down")))
    for nombre in nombres
)
_RE_CLAVE_LORA = re.compile(r"^(diffusion_model\.(?:blocks\.\d+\.(?:attn|mlp)\.\w+))\.lora_[AB]\.weight\Z")

POLL_S = 1.0          # intervalo de vigilancia del entrenador
PLAZO_SIGTERM_S = 20  # espera de SIGTERM antes de SIGKILL al cancelar
RE_SHA = re.compile(r"[0-9a-f]{64}")
RE_TID = re.compile(r"[A-Za-z0-9_-]{1,64}")


class ErrorEntrenamiento(ValueError):
    """Fallo tipado del contrato: `codigo` para la app y `mensaje` en español con la acción."""

    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo = codigo
        self.mensaje = mensaje

    def como_dict(self) -> dict:
        return {"codigo": self.codigo, "mensaje": self.mensaje}


def _mensaje_fallo(etapa: str, error: Exception) -> str:
    """Convierte errores técnicos en avisos españoles sin rutas, trazas ni datos del sistema."""
    if isinstance(error, ErrorEntrenamiento):
        return error.mensaje
    try:
        from . import hf
        if isinstance(error, hf.ErrorRemoto):
            return str(error)[:300]
    except ImportError:
        pass
    mensajes = {
        "lanzar": "No se pudo preparar o iniciar el entrenamiento.",
        "runtime": "No se pudo preparar el runtime MFLUX.",
        "descarga": "No se pudo completar la descarga por un error de red o almacenamiento.",
        "entrenar": "El entrenador terminó con un error. Consulta el registro técnico para más detalle.",
        "publicar": "No se pudo publicar el adaptador de entrenamiento.",
        "medicion": "El adaptador se publicó, pero no se pudo guardar la medición.",
        "espacio": "No se pudo comprobar el espacio disponible.",
    }
    return mensajes.get(etapa, "No se pudo completar el entrenamiento.")


# ── Sobre común ────────────────────────────────────────────────────────────────────────────────────────────────
def _salida(estado: str = "ok", **campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": estado, "error": None, **campos}


def _error(codigo: str, mensaje: str, **campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "error",
            "error": {"codigo": codigo, "mensaje": mensaje}, **campos}


# Ruta compartida con el módulo de runtime y publicación.


from .firmas_auto import RUTA_FIRMANDO_OPERADOR


# ── Caché de la base, espacio y memoria ────────────────────────────────────────────────────────────────────────


RUTA_MEDICION = "entrenamiento-lora-memoria.json"
RUTA_MANIFIESTO_BASE = "entrenamiento-lora-manifiesto-base.json"
RUTA_CERROJO_COLA = "entrenamiento-lora-cola.lock"


def medicion_guardada() -> dict | None:
    return util.leer_json(rutas.estado(RUTA_MEDICION), None)


def estado_memoria() -> dict:
    """«sin dato en este Mac» hasta la primera medición; después, lo medido con su configuración exacta."""
    med = medicion_guardada()
    if not med:
        return {"estado": "sin_dato", "medicion": None,
                "nota": "sin dato en este Mac: la primera ejecución medirá el consumo y los tiempos"}
    return {"estado": "medido", "medicion": med, "nota": None}


# ── Rutas de trabajo ──────────────────────────────────────────────────────────────────────────────────────────
def _carpeta_trabajo(tid: str) -> str:
    return os.path.join(rutas.GENERACIONES, "entrenamiento-lora", tid)


def _ruta_config(tid: str) -> str:
    return os.path.join(_carpeta_trabajo(tid), "config.json")


def _ruta_salida(tid: str) -> str:
    return os.path.join(_carpeta_trabajo(tid), "salida")


def _ruta_log(tid: str) -> str:
    return os.path.join(_carpeta_trabajo(tid), "entrenador.log")


def _ruta_procedencia(tid: str) -> str:
    return os.path.join(_carpeta_trabajo(tid), "procedencia.json")


def _exigir_tid(tid: str) -> str:
    if not isinstance(tid, str) or not RE_TID.fullmatch(tid):
        raise ErrorEntrenamiento("trabajo", "identificador de trabajo inválido")
    return tid


# ── Dataset (reutiliza datasets_lora) ─────────────────────────────────────────────────────────────────────────
def _dataset_validado(receta: dict, datos: dict) -> dict:
    """Valida el paquete del dataset con su contrato y exige que sea de esta receta.

    Acepta `carpeta` (paquete ya escrito) o `dataset_id`+`digest` (ya importado al almacenamiento de datos).
    """
    if not isinstance(datos, dict):
        raise ErrorEntrenamiento("dataset", "faltan los datos del dataset")
    carpeta = datos.get("carpeta")
    if isinstance(carpeta, str) and carpeta:
        if not os.path.isdir(carpeta):
            raise ErrorEntrenamiento("dataset", "la carpeta del dataset no existe")
        try:
            manifiesto = datasets_lora.validar_paquete(carpeta)
        except datasets_lora.ErrorDataset as e:
            raise ErrorEntrenamiento("dataset", e.como_dict()["mensaje"]) from None
    else:
        # Dataset ya importado: la ruta la resuelve el contrato (valida id y digest con su formato).
        try:
            carpeta = datasets_lora.destino_de(datos.get("dataset_id"), datos.get("digest"))
        except (datasets_lora.ErrorDataset, TypeError, ValueError) as e:
            raise ErrorEntrenamiento("dataset",
                                     "indica la carpeta del dataset o un id y digest válidos") from e
        try:
            manifiesto = datasets_lora.validar_paquete(carpeta)
        except datasets_lora.ErrorDataset as e:
            raise ErrorEntrenamiento("dataset", e.como_dict()["mensaje"]) from None
    ent = manifiesto["entrenador"]
    if (ent["nombre"], ent["version"], ent["perfil"]) != (
            receta["entrenador"]["nombre"], receta["entrenador"]["version"], receta["perfil_dataset"]):
        raise ErrorEntrenamiento("dataset",
                                 "el dataset no es de esta receta: se esperaba mflux 0.24.0 con perfil krea-2-raw")
    base = manifiesto["modelo_base"]
    if base["id"] != receta["base"]["repo"]:
        raise ErrorEntrenamiento("dataset", f"el dataset declara otra base ({base['id']}); esta receta entrena "
                                            f"{receta['base']['repo']}")
    samples = os.path.join(carpeta, datasets_lora.CARPETA_MUESTRAS)
    if not os.path.isdir(samples):
        raise ErrorEntrenamiento("dataset", "el paquete no tiene la carpeta de muestras")
    return {"carpeta": carpeta, "samples": samples, "manifiesto": manifiesto,
            "dataset_id": manifiesto["dataset_id"], "digest": manifiesto["digest"],
            "muestras": len(manifiesto["muestras"])}


def _config_entrenamiento(receta: dict, dataset: dict, tid: str, pasos: int, epochs: int,
                          save_frequency: int) -> dict:
    """Config de mflux-train con la receta oficial de Krea 2 Raw (q8, rank 16, 28 bloques, grad checkpointing)."""
    qlora = receta["qlora"]
    return {
        "model": "krea-2-raw",
        "data": dataset["samples"],
        "seed": 42,
        "steps": pasos,
        "guidance": 0.0,
        "quantize": qlora["quantize"],
        "max_resolution": qlora["max_resolution"],
        "gradient_checkpointing": qlora["gradient_checkpointing"],
        "training_loop": {"num_epochs": epochs, "batch_size": qlora["batch"]},
        "optimizer": {"name": qlora["optimizer"], "learning_rate": qlora["learning_rate"]},
        "checkpoint": {"output_path": _ruta_salida(tid), "save_frequency": save_frequency},
        "lora_layers": {"targets": [{"module_path": mp, "blocks": bl, "rank": qlora["rank"]}
                                     for mp, bl in DIANAS]},
    }


def _pasos_validos(pasos, epochs, save_frequency) -> tuple[int, int, int]:
    for nombre, valor in (("steps", pasos), ("epochs", epochs), ("save_frequency", save_frequency)):
        minimo, maximo = LIMITES[nombre]
        if isinstance(valor, bool) or not isinstance(valor, int) or not minimo <= valor <= maximo:
            raise ErrorEntrenamiento("entrada", f"{nombre} debe ser un entero de {minimo} a {maximo}")
    return pasos, epochs, save_frequency


_EXTENSIONES_MUESTRA = (".png", ".jpg", ".jpeg", ".webp")


def _contar_muestras(carpeta) -> int:
    """Muestras de imagen del dataset (las mismas que descubre el entrenador)."""
    if not isinstance(carpeta, str) or not os.path.isdir(carpeta):
        return 0
    return sum(1 for nombre in os.listdir(carpeta) if nombre.lower().endswith(_EXTENSIONES_MUESTRA))


def _iteraciones_de(muestras: int, batch: int, epochs: int) -> int:
    """Iteraciones de entrenamiento exactamente como las calcula el wheel (`total_number_of_steps` del
    iterador): lotes por época × épocas. Los «steps» de la config son los pasos de difusión de las
    previews, no las iteraciones del entrenamiento; son magnitudes distintas."""
    if batch < 1:
        raise ErrorEntrenamiento("entrada", "batch_size debe ser ≥ 1")
    return ((muestras + batch - 1) // batch) * epochs


def _texto_descarga(bytes_base: int, entrenador_listo: bool) -> str:
    """Lo que el entrenamiento bajará de internet, dicho a la persona antes de que lo apruebe."""
    if bytes_base:
        descarga = idioma.texto("entrenamiento_descarga_base", tamano=cantidades.disco(bytes_base, idioma.resolver()))
    else:
        descarga = idioma.texto("entrenamiento_descarga_nada")
    if entrenador_listo:
        return descarga
    return idioma.texto("entrenamiento_descarga_y_entrenador", descarga=descarga,
                        tamano=cantidades.disco(BYTES_ENTRENADOR_APROX, idioma.resolver()))


# ── Plan (solo lectura) ────────────────────────────────────────────────────────────────────────────────────────
def planificar(datos) -> dict:
    """Ensaya el entrenamiento sin escribir nada: dataset, runtime, espacio, memoria y licencia de la base."""
    try:
        if not isinstance(datos, dict):
            raise ErrorEntrenamiento("entrada", "faltan los datos del plan")
        receta = RECETA_POR_ID.get(datos.get("receta"))
        if receta is None:
            raise ErrorEntrenamiento("receta", f"receta no admitida: {str(datos.get('receta'))[:80]}")
        dataset = _dataset_validado(receta, datos)
        runtime = runtime_estado()
        espacio = espacio_estado(receta)
        memoria = estado_memoria()
        pasos, epochs, save_frequency = _pasos_validos(
            *(datos.get(nombre, valor) for nombre, valor in PREDETERMINADOS.items()))
        iteraciones = _iteraciones_de(dataset["muestras"], receta["qlora"]["batch"], epochs)
        motivos = []
        if not runtime["entrenador"]:
            motivos.append("falta el runtime MFLUX (se aprovisiona solo al lanzar)")
        if not espacio["suficiente"]:
            motivos.append(espacio["motivo"])
        return _salida(receta=receta, dataset={k: dataset[k] for k in ("dataset_id", "digest", "muestras")},
                       runtime=runtime, espacio=espacio, memoria=memoria,
                       base=receta["base"], qlora=receta["qlora"], pasos=pasos, iteraciones=iteraciones,
                       epochs=epochs, save_frequency=save_frequency, listo=not motivos, motivos=motivos,
                       impedimento=espacio["motivo"],
                       descarga=_texto_descarga(_bytes_descarga(receta), runtime["entrenador"]))
    except ErrorEntrenamiento as e:
        return _error(e.codigo, e.mensaje)


# ── Lanzar y ciclo de vida del trabajo ─────────────────────────────────────────────────────────────────────────
@contextlib.contextmanager
def _cola_exclusiva():
    """Exclusión no bloqueante para que lanzar y reanudar compartan el único recurso de entrenamiento."""
    with util.cerrojo(rutas.estado(RUTA_CERROJO_COLA), no_bloqueante=True) as cerrojo:
        if not cerrojo.adquirido:
            raise ErrorEntrenamiento("trabajo", "ya se está iniciando otro entrenamiento; vuelve a intentarlo")
        yield


def _unico_trabajo_pesado(*, ignorar_tid: str | None = None) -> None:
    """La cola sólo ejecuta un trabajo pesado a la vez: no hay dos entrenamientos simultáneos."""
    for t in sorted(trabajos.listar(), key=lambda dato: dato.get("actualizado", 0), reverse=True):
        if t.get("id") != ignorar_tid and t.get("tipo") == TIPO_TRABAJO and t.get("estado") in (
                "preparado", "en_curso", "descargando", "pausando", "cancelando"):
            if not trabajos.vivo(t):
                _finalizar(t["id"], estado="fallido",
                           motivo="El entrenamiento se interrumpió antes de terminar; puedes lanzarlo de nuevo.",
                           peticion=None)
                continue
            raise ErrorEntrenamiento("trabajo", "ya hay un entrenamiento en curso; pausa o cancélalo antes de "
                                                "lanzar otro")


def _registrar_worker_lanzado(tid: str, proceso) -> None:
    """Registra el PID y la marca del worker devueltos por el lanzador sin pisar un cierre rápido."""
    pid = getattr(proceso, "pid", None)
    if isinstance(pid, bool) or not isinstance(pid, int) or pid <= 0:
        return
    inicio = procesos.inicio(pid)
    if inicio is None:
        raise ErrorEntrenamiento("worker", "no se pudo verificar el proceso del worker")
    trabajo = trabajos.leer(tid) or {}
    if trabajo.get("estado") in trabajos.ESTADOS_TERMINALES:
        return
    pid_guardado, inicio_guardado = trabajo.get("pid"), trabajo.get("inicio")
    if pid_guardado is not None and (pid_guardado != pid or inicio_guardado != inicio):
        raise ErrorEntrenamiento("worker", "el registro del worker no coincide con su proceso")
    trabajos.actualizar(tid, pid=pid, inicio=int(inicio))


def _lanzar_y_registrar_worker(tid: str, lanzador=None) -> None:
    proceso = (lanzador or _lanzar_worker)(tid)
    _registrar_worker_lanzado(tid, proceso)


def lanzar(datos, *, _lanzar=None) -> dict:
    """Acepta, registra y lanza el entrenamiento; devuelve el `trabajo_id` sin esperar al resultado."""
    try:
        with _cola_exclusiva():
            return _lanzar_entrenamiento(datos, _lanzar=_lanzar)
    except ErrorEntrenamiento as e:
        return _error(e.codigo, e.mensaje)
    except Exception as e:
        return _error("lanzar", _mensaje_fallo("lanzar", e))


def _lanzar_entrenamiento(datos, *, _lanzar=None) -> dict:
    try:
        if not isinstance(datos, dict):
            raise ErrorEntrenamiento("entrada", "faltan los datos del entrenamiento")
        receta = RECETA_POR_ID.get(datos.get("receta"))
        if receta is None:
            raise ErrorEntrenamiento("receta", f"receta no admitida: {str(datos.get('receta'))[:80]}")
        _unico_trabajo_pesado()
        dataset = _dataset_validado(receta, datos)
        espacio = espacio_estado(receta)
        if not espacio["suficiente"]:
            raise ErrorEntrenamiento("espacio", espacio["motivo"])
        pasos, epochs, save_frequency = _pasos_validos(
            *(datos.get(nombre, valor) for nombre, valor in PREDETERMINADOS.items()))
        # El runtime se aprovisiona solo, en el worker, antes de lanzar; nunca se pide instalar a mano.
        iteraciones = _iteraciones_de(dataset["muestras"], receta["qlora"]["batch"], epochs)
        meta = {"receta": receta["id"], "dataset_id": dataset["dataset_id"], "dataset_digest": dataset["digest"],
                "pasos": pasos, "iteraciones": iteraciones, "epochs": epochs,
                "save_frequency": save_frequency, "base": receta["base"]["repo"]}
        trabajo = trabajos.registrar(TIPO_TRABAJO, meta)
        tid = trabajo["id"]
        try:
            carpeta = _carpeta_trabajo(tid)
            os.makedirs(carpeta, exist_ok=True)
            config = _config_entrenamiento(receta, dataset, tid, pasos, epochs, save_frequency)
            util.guardar_json(_ruta_config(tid), config, modo=0o600)
            trabajos.actualizar(tid, estado="en_curso")
            lanzador = _lanzar or _lanzar_worker
            _lanzar_y_registrar_worker(tid, lanzador)
        except ErrorEntrenamiento as e:
            _finalizar(tid, estado="fallido", motivo=e.mensaje, peticion=None)
            return _error(e.codigo, e.mensaje)
        except Exception as e:
            # Incluso si falla la preparación o la escritura de config, el registro deja de estar activo.
            motivo = _mensaje_fallo("lanzar", e)
            _finalizar(tid, estado="fallido", motivo=motivo, peticion=None)
            return _error("lanzar", motivo)
        return _salida(trabajo_id=tid, estado="en_curso")
    except ErrorEntrenamiento as e:
        raise


def _lanzar_worker(tid: str):
    """Lanza el worker del trabajo en un proceso aparte (no bloquea la orden); las pruebas lo ejecutan en línea.

    Reutiliza el lanzador de hijo controlado del producto (`mantenimiento_app._lanzar_trabajador`): grupo propio,
    `PYTHONPATH` explícito para que el hijo importe el paquete y `cwd` privado.
    """
    from . import mantenimiento_app
    return mantenimiento_app._lanzar_trabajador(
        rutas.orden_python("gestor_modelos.entrenamiento_lora", "_worker", tid))


_CLAVES_CHECKPOINT = ("config", "optimizer", "lora_adapter", "iterator", "loss")


def _peticion(trabajo: dict) -> str | None:
    return trabajo.get("peticion") if isinstance(trabajo, dict) else None


def _ruta_cerrojo(tid: str) -> str:
    return os.path.join(_carpeta_trabajo(tid), "reanudar.lock")


def _meta_sin_pid(meta) -> dict:
    meta = dict(meta or {})
    meta.pop("pid_entrenador", None)
    meta.pop("inicio_entrenador", None)
    return meta


def _finalizar(tid: str, **campos) -> dict | None:
    """Cierre terminal: limpia la identidad del worker y la del entrenador del registro."""
    trabajo = trabajos.leer(tid) or {}
    campos.setdefault("pid", None)
    campos.setdefault("inicio", None)
    campos["meta"] = _meta_sin_pid(trabajo.get("meta"))
    return trabajos.actualizar(tid, **campos)


def _salida_registrada(tid: str, trabajo: dict | None = None) -> str:
    """La salida registrada del trabajo: la base, o la nueva que se registró al reiniciar sin checkpoint."""
    meta = ((trabajo if trabajo is not None else trabajos.leer(tid)) or {}).get("meta") or {}
    nombre = meta.get("salida")
    if not isinstance(nombre, str) or not nombre:
        nombre = "salida"
    return os.path.join(_carpeta_trabajo(tid), nombre)


def _salida_nueva(tid: str, trabajo: dict) -> None:
    """Registra una salida nueva para reiniciar sin punto de control: siempre un nombre único, aunque la
    anterior no exista, para que el registro distinga el reinicio y los checkpoints vayan a donde Brida mira."""
    base = _ruta_salida(tid)
    nueva = f"{base}-{uuid.uuid4().hex[:8]}"
    meta = dict(trabajo.get("meta") or {})
    meta["salida"] = os.path.basename(nueva)
    trabajos.actualizar(tid, meta=meta)
    config = util.leer_json(_ruta_config(tid), None)
    if isinstance(config, dict):
        checkpoint = dict(config.get("checkpoint") or {})
        checkpoint["output_path"] = nueva
        config["checkpoint"] = checkpoint
        util.guardar_json(_ruta_config(tid), config, modo=0o600)


# ── Control del trabajo ────────────────────────────────────────────────────────────────────────────────────────
def _trabajo_activo(tid: str) -> dict:
    trabajo = trabajos.leer(tid)
    if trabajo is None:
        raise ErrorEntrenamiento("trabajo", "el trabajo no existe")
    if trabajo.get("tipo") != TIPO_TRABAJO:
        raise ErrorEntrenamiento("trabajo", "ese trabajo no es un entrenamiento")
    return trabajo


def pausar(tid: str) -> dict:
    """Pausa controlada: el entrenador se interrumpe y el último checkpoint válido queda como punto de reprise."""
    try:
        _exigir_tid(tid)
        trabajo = _trabajo_activo(tid)
        if trabajo.get("estado") not in ("en_curso", "preparado"):
            raise ErrorEntrenamiento("trabajo", f"no se puede pausar un trabajo en estado {trabajo.get('estado')}")
        trabajos.actualizar(tid, estado="pausando", peticion="pausar")
        return _salida(trabajo_id=tid, estado="pausando", peticion="pausar")
    except ErrorEntrenamiento as e:
        return _error(e.codigo, e.mensaje)


def reanudar(tid: str) -> dict:
    """Reanuda desde el último checkpoint válido (o desde cero con una salida nueva registrada).
    La cola global y el cerrojo del trabajo evitan workers simultáneos de distintos trabajos o del mismo."""
    try:
        _exigir_tid(tid)
        with _cola_exclusiva():
            _unico_trabajo_pesado(ignorar_tid=tid)
            return _reanudar_bajo_cerrojo(tid)
    except ErrorEntrenamiento as e:
        return _error(e.codigo, e.mensaje)
    except Exception as e:
        return _error("reanudar", _mensaje_fallo("lanzar", e))


def _reanudar_bajo_cerrojo(tid: str) -> dict:
    try:
        with util.cerrojo(_ruta_cerrojo(tid), plazo_s=30) as cerrojo:
            if not cerrojo.adquirido:
                raise ErrorEntrenamiento("trabajo", "el trabajo ya se está reanudando")
            trabajo = _trabajo_activo(tid)   # relee dentro del cerrojo: el estado puede haber cambiado
            if trabajo.get("estado") != "pausado":
                raise ErrorEntrenamiento("trabajo", f"no se reanuda un trabajo en estado {trabajo.get('estado')}")
            reprise = trabajo.get("checkpoint_reprise")
            if reprise and not os.path.isfile(reprise):
                reprise = None   # el checkpoint ya no está: se reanuda desde cero
            if not reprise:
                _salida_nueva(tid, trabajo)
            trabajos.actualizar(tid, estado="en_curso", peticion="reanudar", checkpoint_reprise=reprise)
            try:
                _lanzar_y_registrar_worker(tid)
            except ErrorEntrenamiento:
                raise
            except Exception as e:
                motivo = _mensaje_fallo("lanzar", e)
                _finalizar(tid, estado="fallido", motivo=motivo, peticion=None)
                return _error("reanudar", motivo)
        return _salida(trabajo_id=tid, estado="en_curso", checkpoint_reprise=bool(reprise))
    except ErrorEntrenamiento as e:
        raise


def cancelar(tid: str) -> dict:
    """Cancelación segura: interrumpe el entrenador y conserva dataset y último checkpoint. Cancelar un
    trabajo pausado lo deja «cancelado» y limpia su PID: no hay proceso que señalizar."""
    try:
        _exigir_tid(tid)
        trabajo = _trabajo_activo(tid)
        estado = trabajo.get("estado")
        if estado in trabajos.ESTADOS_TERMINALES:
            raise ErrorEntrenamiento("trabajo", f"el trabajo ya está en estado {estado}")
        if estado == "pausado":
            # El entrenador ya terminó (la pausa lo interrumpió): se cancela directamente y se limpia el PID.
            _finalizar(tid, estado="cancelado", peticion=None, checkpoint_reprise=None)
            return _salida(trabajo_id=tid, estado="cancelado")
        if not trabajos.vivo(trabajo):
            motivo = "El entrenamiento se interrumpió antes de terminar; puedes lanzarlo de nuevo."
            _finalizar(tid, estado="fallido", motivo=motivo, peticion=None)
            return _salida(trabajo_id=tid, estado="fallido", motivo=motivo)
        trabajos.actualizar(tid, estado="cancelando", peticion="cancelar")
        meta = trabajo.get("meta") or {}
        pid = meta.get("pid_entrenador")
        if pid and _proceso_propio(int(pid), meta.get("inicio_entrenador")):
            # Solo se señala el proceso que se registró (misma marca de inicio); nunca un PID reciclado.
            try:
                os.killpg(os.getpgid(int(pid)), signal.SIGTERM)
            except (OSError, ProcessLookupError):
                pass
            return _salida(trabajo_id=tid, estado="cancelando")
        # Sin entrenador comprobable: el worker vivo honra la petición en su siguiente lectura del registro.
        return _salida(trabajo_id=tid, estado="cancelando")
    except ErrorEntrenamiento as e:
        return _error(e.codigo, e.mensaje)


def _proceso_propio(pid: int, inicio) -> bool:
    """¿El PID sigue siendo el mismo proceso que se registró? Compara la marca de inicio: un PID
    reciclado por otro proceso ajeno no coincide y nunca se señala."""
    if inicio is None:
        return False
    try:
        return procesos.inicio(pid) == int(inicio)
    except (OSError, ValueError, TypeError):
        return False


# Contrato de tamaños Safetensors consumido por entrenamiento_lora_worker.
_TAM_DTYPE = {"F64": 8, "F32": 4, "F16": 2, "BF16": 2, "I64": 8, "I32": 4, "I16": 2, "I8": 1, "U8": 1, "BOOL": 1}


# ── Estado (contrato) ──────────────────────────────────────────────────────────────────────────────────────────
def estado() -> dict:
    recetas = list(RECETAS)
    runtime = runtime_estado()
    espacio = espacio_estado(RECETA_KREA2_RAW)
    memoria = estado_memoria()
    jobs = []
    for t in sorted(trabajos.listar(), key=lambda dato: dato.get("actualizado", 0), reverse=True):
        if t.get("tipo") != TIPO_TRABAJO:
            continue
        meta = t.get("meta") or {}
        jobs.append({"id": t.get("id"), "estado": t.get("estado"), "receta": meta.get("receta"),
                     "dataset_id": meta.get("dataset_id"), "pasos": meta.get("pasos"),
                     "iteraciones": meta.get("iteraciones"), "motivo": t.get("motivo"),
                     "checkpoint_publicado": t.get("checkpoint_publicado"), "aviso": t.get("aviso")})
    return _salida(recetas=recetas, runtime=runtime, espacio=espacio, memoria=memoria,
                    trabajos=jobs, adaptadores=_listar_adaptadores())


# ── Despacho del contrato App↔CLI ──────────────────────────────────────────────────────────────────────────────
MAX_STDIN = 64 * 1024


def _leer_json(stdin, limite: int = MAX_STDIN):
    texto = (stdin or sys.stdin).read(limite + 1)
    if len(texto) > limite:
        raise ErrorEntrenamiento("entrada", "la entrada supera el límite")
    try:
        return json.loads(texto or "{}")
    except ValueError:
        raise ErrorEntrenamiento("entrada", "JSON inválido en la entrada") from None


def despachar(argv: list[str], stdin=None) -> dict | None:
    """Las seis formas del contrato; None si la orden no es de entrenamiento (la atiende otro despachador)."""
    if argv[:1] != ["entrenamiento-lora"]:
        return None
    resto = argv[1:]
    try:
        if resto == ["estado", "--json"]:
            return estado()
        if resto == ["planificar", "--json-stdin"]:
            return planificar(_leer_json(stdin))
        if resto == ["lanzar", "--json-stdin"]:
            return lanzar(_leer_json(stdin))
        if len(resto) == 3 and resto[0] == "pausar" and resto[2] == "--json":
            return pausar(resto[1])
        if len(resto) == 3 and resto[0] == "reanudar" and resto[2] == "--json":
            return reanudar(resto[1])
        if len(resto) == 3 and resto[0] == "cancelar" and resto[2] == "--json":
            return cancelar(resto[1])
        return _error("orden", "uso: entrenamiento-lora estado|planificar|lanzar|pausar|reanudar|cancelar")
    except ErrorEntrenamiento as e:
        return _error(e.codigo, e.mensaje)


# ── CLI (vía real del contrato, fuera de la allowlist para el worker interno) ─────────────────────────────────
def main(argv: list[str], stdin=None) -> int:
    parser = argparse.ArgumentParser(prog="entrenamiento_lora",
                                     description="Entrenamiento LoRA de difusión (mflux + Krea 2 Raw)")
    parser.add_argument("verbo", choices=["estado", "planificar", "lanzar", "pausar", "reanudar", "cancelar",
                                          "_worker"])
    parser.add_argument("id", nargs="?", default=None)
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--json-stdin", action="store_true")
    args = parser.parse_args(argv)
    try:
        if args.verbo == "_worker":
            ejecutar_trabajo(_exigir_tid(args.id or ""))
            return 0
        if args.verbo == "estado":
            salida = estado()
        elif args.verbo == "planificar":
            salida = planificar(_leer_json(stdin))
        elif args.verbo == "lanzar":
            salida = lanzar(_leer_json(stdin))
        elif args.verbo == "pausar":
            salida = pausar(args.id or "")
        elif args.verbo == "reanudar":
            salida = reanudar(args.id or "")
        else:
            salida = cancelar(args.id or "")
    except ErrorEntrenamiento as e:
        salida = _error(e.codigo, e.mensaje)
    print(json.dumps(salida, ensure_ascii=False))
    return 0 if salida.get("error") is None else 1


def _delegado(modulo: str, nombre: str):
    """Carga la responsabilidad diferida sin crear ciclos en los imports internos."""
    def llamar(*args, **kwargs):
        implementacion = importlib.import_module(f".{modulo}", __package__)
        return getattr(implementacion, nombre)(*args, **kwargs)

    llamar.__name__ = nombre
    llamar.__qualname__ = nombre
    return llamar


_DELEGADOS_BASE = (
    "_normalizar_manifiesto_base", "_manifiesto_base", "_guardar_manifiesto_base",
    "_instantánea_local", "_snapshot_intacto", "_base_en_cache", "_bytes_descarga", "_bytes_requeridos",
    "espacio_estado", "_asegurar_base",
)
_DELEGADOS_WORKER = (
    "_leer_safetensors", "_escribir_safetensors", "convertir_claves", "_modulos_de",
    "_resuelve_comfyui", "_binario_entrenador", "_version_mflux", "runtime_estado",
    "_firma_operador", "_aprovisionar_runtime", "_datos_mac", "_entorno_entrenador",
    "_checkpoint_valido", "_checkpoints", "ejecutar_trabajo", "_interrumpir",
    "_enviar_senal", "_motivo_fallo", "_guardar_medicion", "extraer_adapter",
    "_verificar_adaptador", "publicar", "_leer_datos", "_iteraciones_del_checkpoint",
    "_listar_adaptadores",
)
for _nombre in _DELEGADOS_BASE:
    globals()[_nombre] = _delegado("entrenamiento_lora_base", _nombre)
for _nombre in _DELEGADOS_WORKER:
    globals()[_nombre] = _delegado("entrenamiento_lora_worker", _nombre)


def __getattr__(nombre: str):
    if nombre == "_base":
        return importlib.import_module(".entrenamiento_lora_base", __package__)
    if nombre == "_worker":
        return importlib.import_module(".entrenamiento_lora_worker", __package__)
    raise AttributeError(nombre)

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], sys.stdin))
