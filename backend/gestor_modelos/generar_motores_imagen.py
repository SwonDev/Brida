"""Motores de imagen: el grafo y el adaptador de ComfyUI (servidor propio en loopback, eventos y salidas) y el de MFLUX."""
from __future__ import annotations

import contextlib
import json
import os
import re
import secrets
import select
import shutil
import subprocess
import time

from . import aceleracion_applesilicon, atado, bibliotecas, motores, procesos, rutas, util
from .almacenamiento_config import nombre_visible
from .generar_familias import _familia, _sha_cacheado, base_de_mflux
from .generar_procesos import (
    _apagar, _cola_redactada, _copiar_entradas, _dentro, _mime, _primer_fotograma, _peticion, _puerto_alto,
    _redactar, _sha_archivo, entorno_generacion,
)
from .generar_reglas import ARRANQUE_MAX_S, CLIENTE, GUARDIA, REPO_HF, REVISION, Cancelado, ErrorEntrada
from .generar_turno import _Trabajo

def _relativo(ident: str) -> str:
    """`checkpoints/SDXL 1.0/x.safetensors` → `SDXL 1.0/x.safetensors`: el nombre que espera el cargador de ComfyUI."""
    partes = ident.split(os.sep, 1)
    return partes[1] if len(partes) == 2 else partes[0]


def _con_loras(grafo: dict, plantilla: dict, loras: list[dict]) -> dict:
    """Inserta una cadena de LoraLoader tras el cargador del checkpoint y reconecta a ella a quien usaba su modelo
    (salida 0) y su CLIP (salida 1). Solo con LoRA validadas; el resto del grafo no cambia."""
    if not loras:
        return grafo
    lm = plantilla.get("lora_modelos") or {}
    if lm:   # Una cadena por modelo (Wan 2.2 A14B: ruido alto y bajo), cada una tras su cargador
        for destino, conf in lm.items():
            propias = [l for l in loras if l.get("modelo") == destino]
            if propias:
                grafo = _cadena_loras(grafo, str(conf["nodo"]), propias, plantilla, f"lora_{destino}")
        return grafo
    return _cadena_loras(grafo, str(plantilla.get("nodo_checkpoint") or ""), loras, plantilla, "lora")


def _cadena_loras(grafo: dict, origen: str, loras: list[dict], plantilla: dict, prefijo: str) -> dict:
    if origen not in grafo:
        raise ErrorEntrada("plantilla", "la plantilla no declara su cargador de checkpoint")
    nuevo = {k: v for k, v in grafo.items()}
    previo = origen
    creados = set()
    indice = 1
    solo_modelo = plantilla.get("lora_clase") == "LoraLoaderModelOnly"   # vídeo: la LoRA solo toca el modelo
    for l in loras:
        while f"{prefijo}{indice}" in nuevo:
            indice += 1
        nodo = f"{prefijo}{indice}"
        indice += 1
        creados.add(nodo)
        nuevo[nodo] = ({"class_type": "LoraLoaderModelOnly", "inputs": {
            "model": [previo, 0], "lora_name": _relativo(l["id"]), "strength_model": l["peso_modelo"]}}
            if solo_modelo else {"class_type": "LoraLoader", "inputs": {
                "model": [previo, 0], "clip": [previo, 1], "lora_name": _relativo(l["id"]),
                "strength_model": l["peso_modelo"], "strength_clip": l["peso_clip"]}})
        previo = nodo
    for clave, nodo in nuevo.items():
        if clave in creados:
            continue
        entradas = {}
        salidas_lora = (0,) if solo_modelo else (0, 1)
        for k, v in (nodo.get("inputs") or {}).items():
            entradas[k] = [previo, v[1]] if isinstance(v, list) and len(v) == 2 and v[0] == origen \
                and v[1] in salidas_lora else v
        nuevo[clave] = {**nodo, "inputs": entradas}
    return nuevo


def grafo_comfyui(plantilla: dict, receta: dict, prefijo: str, nombres_entradas: dict | None = None) -> dict:
    """Rellena los huecos tipados (`"$nombre"`) de la plantilla; ningún otro valor de la petición entra al grafo.
    `nombres_entradas`: {rol: nombre en la carpeta de entrada de ComfyUI} de las imágenes copiadas para el trabajo."""
    valores = {"prompt": receta["prompt"], "negativo": receta["negativo"], "prefijo": prefijo,
               "letra": receta.get("letra") or "",
               **(nombres_entradas or {}), **receta["parametros"]}
    if receta.get("modelo"):
        valores["modelo"] = _relativo(receta["modelo"]["id"])
    for nombre, c in (receta.get("componentes") or {}).items():
        valores[nombre] = _relativo(c["id"])

    def rellenar(v):
        if isinstance(v, str) and v.startswith("$"):
            if v[1:] not in valores:
                raise ErrorEntrada("plantilla", f"hueco sin valor en la plantilla: {v[1:]}")
            return valores[v[1:]]
        if isinstance(v, dict):
            return {k: rellenar(x) for k, x in v.items()}
        if isinstance(v, list):
            return [rellenar(x) for x in v]
        return v
    return _con_loras(rellenar(plantilla["grafo"]), plantilla, receta.get("loras") or [])


# Familias en las que el «codificador de texto» de ComfyUI es el LM autorregresivo que genera la música (YuE2 y el LM
# de 5 Hz de ACE-Step 1.5). En Apple Silicon ComfyUI lo ejecuta en la CPU (vram_state SHARED → text_encoder_device =
# cpu): medido, YuE2 a 1,6 s por token, 1267 s para 30 s de audio. Con la memoria unificada, la CPU no ahorra memoria,
# así que se lanza con --gpu-only. El resto de familias (imagen, MiniMax H3) queda como se midió.
FAMILIAS_LM_EN_GPU = frozenset({"yue2", "ace_step15"})


def opciones_comfyui(receta: dict) -> list[str]:
    """Opciones de lanzamiento de ComfyUI que dependen de la receta (lista cerrada). Un flujo importado no tiene modelo
    principal: sus familias salen de los nombres de sus pesos."""
    familias = {(receta.get("modelo") or {}).get("familia")}
    if not receta.get("modelo"):
        familias |= {_familia(None, os.path.basename(c["id"])) for c in (receta.get("componentes") or {}).values()}
    return ["--gpu-only"] if familias & FAMILIAS_LM_EN_GPU else []


def _verificar_duenio_comfyui(puerto: int, proc: subprocess.Popen) -> None:
    """Antes de mandar el token a ComfyUI: si el puerto lo escucha otro proceso, no se le da el token."""
    if procesos.escucha(puerto) and not procesos.escucha_el_proceso(puerto, proc.pid):
        raise RuntimeError("otro proceso ocupa el puerto de ComfyUI; no se le envía el token")


def _otras_carpetas_comfyui(base: str) -> list[str]:
    """Las carpetas `imagen/` de las bibliotecas anteriores, para que ComfyUI encuentre sus recursos por el mismo id.

    La vigente va primero (`--models-directory`), igual que en `bibliotecas.imagen`. Solo se declaran las carpetas de
    modelos conocidas: ComfyUI ejecuta el código de `custom_nodes`, y su lista de nodos permitidos mira solo el nombre."""
    from . import componentes
    carpetas = {f"biblioteca_{n}": {"base_path": b.imagen, **{c: c for c in componentes.CARPETAS
                                                              if os.path.isdir(os.path.join(b.imagen, c))}}
                for n, b in enumerate(bibliotecas.anteriores()) if os.path.isdir(b.imagen)}
    if not carpetas:
        return []
    archivo = os.path.join(base, "otras-bibliotecas.yaml")
    util.guardar_json(archivo, carpetas, 0o600)   # JSON es YAML válido
    return ["--extra-model-paths-config", archivo]


def _comfyui(trabajo: _Trabajo, receta: dict, plantilla: dict, carpeta: str) -> list[dict]:
    python = motores.binario("comfyui")
    raiz_version = motores.raiz_en_uso("comfyui")
    principal = os.path.join(raiz_version, motores.registro()["comfyui"].get("principal") or "ComfyUI/main.py")
    base = rutas.COMFYUI
    for d in ("custom_nodes/gestor_guardia", "user", "temp"):
        os.makedirs(os.path.join(base, d), mode=0o700, exist_ok=True)
    os.makedirs(os.path.join(rutas.GENERACIONES, "entradas"), mode=0o700, exist_ok=True)
    destino_guardia = os.path.join(base, "custom_nodes", "gestor_guardia", "__init__.py")
    shutil.copyfile(GUARDIA, destino_guardia)          # siempre la del gestor, nunca otra que haya quedado ahí
    token, puerto = secrets.token_urlsafe(32), _puerto_alto()
    env = entorno_generacion(base, binario=python, GESTOR_COMFYUI_TOKEN=token)
    nodos = ["gestor_guardia"]
    # El complemento solo se carga cuando está instalado y listo para ESTE runtime. El perfil
    # (kernels FP8/DiT/Conv3D a mano, sin INT8, sin enrutador de atención ni codificador de
    # texto en MPS) sale de `entorno_perfil()`: la misma función que usan la prueba de humo y
    # las mediciones A/B. El entorno corta la red de pip y manda las compilaciones JIT a la
    # biblioteca. Los modos aproximados del paquete siguen apagados.
    if aceleracion_applesilicon.activa():
        nodos.append(aceleracion_applesilicon.CARPETA_NODO)
        env.update(aceleracion_applesilicon.entorno_perfil())
        env["TORCH_EXTENSIONS_DIR"] = os.path.join(base, "cache", "torch_extensions")
    registro = os.path.join(env["TMPDIR"], f"comfyui-{trabajo.jid}.log")
    orden = [python, "-E", "-s", principal, "--listen", "127.0.0.1", "--port", str(puerto), "--offline",
             "--disable-all-custom-nodes", "--whitelist-custom-nodes", *nodos, "--disable-assets",
             "--disable-metadata", "--database-url", "sqlite:///:memory:", "--disable-auto-launch",
             "--base-directory", base, "--models-directory", rutas.IMAGEN, *_otras_carpetas_comfyui(base),
             "--output-directory", rutas.GENERACIONES,
             "--input-directory", os.path.join(rutas.GENERACIONES, "entradas"),
             "--temp-directory", os.path.join(base, "temp"), "--user-directory", os.path.join(base, "user"),
             "--preview-method", "latent2rgb", "--preview-size", "512", *opciones_comfyui(receta)]
    proc = cliente = None
    pid_prompt = None
    try:
        with util.abrir_privado(registro, "w") as log:
            proc = subprocess.Popen(orden, cwd=os.path.dirname(principal), env=env, stdout=log, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL, start_new_session=True)
        atado.atar(proc)
        trabajo.publicar(fase="arrancando", paso="arrancando ComfyUI")
        inicio = time.monotonic()
        while True:
            trabajo.comprobar()
            if proc.poll() is not None:
                cola = _cola_redactada(registro, receta)
                raise RuntimeError(f"ComfyUI salió con {proc.returncode}: {cola.strip()}")
            try:
                _verificar_duenio_comfyui(puerto, proc)
                _peticion(puerto, token, "/system_stats", timeout=3)
                trabajo.marca("listo")
                break
            except (OSError, ValueError):
                if time.monotonic() - inicio > ARRANQUE_MAX_S:
                    raise RuntimeError(f"ComfyUI no respondió en {ARRANQUE_MAX_S} s")
                time.sleep(1)
        prefijo = os.path.join(os.path.relpath(carpeta, rutas.GENERACIONES), "salida")
        nombres = _copiar_entradas(receta, trabajo.jid)
        grafo = grafo_comfyui(plantilla, receta, prefijo, nombres)
        previas = os.path.join(carpeta, "previas")
        cliente = subprocess.Popen([python, "-E", "-s", CLIENTE], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.DEVNULL, text=True, cwd=carpeta, start_new_session=True,
                                   env={**env, "GESTOR_PUERTO": str(puerto), "GESTOR_PREVIAS": previas})
        cliente.stdin.write(json.dumps({"grafo": grafo, "client_id": trabajo.jid}))
        cliente.stdin.close()
        trabajo.publicar(fase="generando", paso="generando")
        imagenes, error = None, None
        while True:
            if trabajo.cancelado():
                if pid_prompt:
                    with contextlib.suppress(Exception):
                        _verificar_duenio_comfyui(puerto, proc)
                        _peticion(puerto, token, "/queue", {"delete": [pid_prompt]})
                        _peticion(puerto, token, "/interrupt", {"prompt_id": pid_prompt})
                try:
                    cliente.wait(timeout=30)
                except subprocess.TimeoutExpired:
                    pass
                raise Cancelado()
            listo, _, _ = select.select([cliente.stdout], [], [], 1.0)
            if not listo:
                if cliente.poll() is not None:
                    break
                continue
            linea = cliente.stdout.readline()
            if not linea:
                break
            try:
                ev = json.loads(linea)
            except ValueError:
                continue
            tipo = ev.get("evento")
            if tipo == "aceptado":
                pid_prompt = ev.get("prompt_id")
                trabajo.marca("aceptado")
            elif tipo == "progreso":
                trabajo.marca("primer_paso")
                trabajo.publicar(False, progreso={"hechos": ev.get("hechos"), "total": ev.get("total"), "unidad": "pasos"},
                                 paso=f"paso {ev.get('hechos')} de {ev.get('total')}")
            elif tipo == "previa" and _dentro(str(ev.get("ruta") or ""), previas):
                trabajo.publicar(False, vista_previa={k: ev.get(k) for k in ("ruta", "mime", "bytes", "paso")})
            elif tipo == "hecho":
                imagenes = ev.get("imagenes") or []
                trabajo.marca("fin")
            elif tipo == "interrumpido":
                raise Cancelado()
            elif tipo == "error":
                error = f"{ev.get('codigo')}: {str(ev.get('mensaje') or '')[:300]}"
        cliente.wait(timeout=30)
        if error or imagenes is None:
            raise RuntimeError(_redactar(error or "ComfyUI terminó sin resultado", receta))
        salidas = []
        for im in imagenes:
            ruta = os.path.join(rutas.GENERACIONES, str(im.get("subfolder") or ""), str(im.get("filename") or ""))
            if not _dentro(ruta, carpeta) or not os.path.isfile(ruta):
                raise RuntimeError("ComfyUI dio una salida fuera de la carpeta del trabajo")
            os.chmod(ruta, 0o600)
            salidas.append({"ruta": ruta, "mime": _mime(ruta), "bytes": os.path.getsize(ruta), "sha256": _sha_archivo(ruta)})
        if not salidas:
            raise RuntimeError("ComfyUI no guardó ninguna imagen")
        video = next((s for s in salidas if s["mime"].startswith("video/")), None)
        if video:
            previa = _primer_fotograma(python, video["ruta"], os.path.join(carpeta, "previas", "primer-fotograma.jpg"))
            if previa:
                trabajo.publicar(vista_previa=previa)
        return salidas
    finally:
        if cliente is not None and cliente.poll() is None:
            _apagar(cliente)
        if proc is not None and proc.poll() is None:
            for ruta, cuerpo in (("/history", {"delete": [pid_prompt]} if pid_prompt else None),
                                 ("/free", {"unload_models": True, "free_memory": True})):
                if cuerpo:
                    with contextlib.suppress(Exception):
                        _verificar_duenio_comfyui(puerto, proc)
                        _peticion(puerto, token, ruta, cuerpo)
        _apagar(proc)
        with contextlib.suppress(OSError):
            os.unlink(registro)            # podría llevar trozos de la petición; los errores ya van redactados
        shutil.rmtree(os.path.join(rutas.GENERACIONES, "entradas", trabajo.jid), ignore_errors=True)


def _mflux(trabajo: _Trabajo, receta: dict, plantilla: dict, carpeta: str) -> list[dict]:
    binario = motores.binario("mflux")
    if plantilla.get("binario"):   # otra orden del mismo entorno (mflux-generate-flux2…), nunca fuera de él
        if not re.fullmatch(r"mflux-generate[a-z0-9-]*", plantilla["binario"]):
            raise RuntimeError("orden de MFLUX no válida en la plantilla")
        binario = os.path.join(os.path.dirname(binario), plantilla["binario"])
    repo = receta["modelo"]["id"][3:].split("@", 1)[0]
    if not REPO_HF.fullmatch(repo):
        raise RuntimeError("repo de MFLUX no válido")
    # `plan ejecutar` descarga por commit y no deja `refs/main`: sin red, MFLUX no resolvería el repo por nombre
    # (prueba real). Se le da la instantánea verificada por su ruta y el modelo base del que parte.
    snap = bibliotecas.snapshot(repo, receta["modelo"]["revision"])
    if not REVISION.fullmatch(str(receta["modelo"]["revision"] or "")) or not os.path.isdir(snap) \
            or not rutas.dentro_nvme(snap):
        raise RuntimeError(f"la instantánea del modelo no está en la caché de HF {nombre_visible('de')}")
    base_mflux = base_de_mflux(repo, plantilla)
    base = os.path.join(rutas.GENERACIONES, ".mflux")
    env = entorno_generacion(base, binario=motores.binario("mflux"))
    prompt_txt = os.path.join(carpeta, ".prompt.txt")
    with util.abrir_privado(prompt_txt, "w") as f:
        f.write(receta["prompt"])
    salida = os.path.join(carpeta, "salida.png")
    previas = os.path.join(carpeta, "previas")
    os.makedirs(previas, mode=0o700, exist_ok=True)
    valores = {f"${k}": str(v) for k, v in receta["parametros"].items()}
    # --no-exif: MFLUX incrusta por omisión el prompt en los metadatos de cada imagen (prueba real).
    loras = []
    for l in receta.get("loras") or []:
        ruta_lora = os.path.realpath(bibliotecas.imagen(l["id"]))
        if not rutas.dentro_nvme(ruta_lora) or _sha_cacheado(ruta_lora) != l["sha256"]:
            raise RuntimeError("una LoRA cambió desde la petición; no se usa")
        loras += ["--lora", ruta_lora, f"{l['peso_modelo']:g}"]
    from . import motor_mflux
    orden = [binario, "--model", snap, "--base-model", base_mflux, "--no-exif", "--prompt-file", prompt_txt, *loras,
             "--output", salida,
             "--stepwise-image-output-dir", previas, *[valores.get(a, a) for a in plantilla["orden"]],
             *motor_mflux.argumentos_controlnet(receta, plantilla)]   # ControlNet
    if receta.get("aceleracion") == "qlip-mlx":   # La misma orden, con la pila de qlip-mlx
        orden = motor_mflux.orden_qlip(binario, orden[1:])
    registro = os.path.join(env["TMPDIR"], f"mflux-{trabajo.jid}.log")
    proc = None
    try:
        with util.abrir_privado(registro, "w") as log:
            proc = subprocess.Popen(orden, cwd=carpeta, env=env, stdout=log, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL, start_new_session=True)
        atado.atar(proc)
        trabajo.publicar(fase="generando", paso="generando con MFLUX")
        trabajo.marca("listo")
        trabajo.marca("aceptado")
        total = receta["parametros"].get("pasos")
        while proc.poll() is None:
            if trabajo.cancelado():
                raise Cancelado()
            time.sleep(1)
            texto = open(registro, encoding="utf-8", errors="replace").read()[-2000:]
            pasos = re.findall(r"(\d+)/(\d+) \[", texto)
            if pasos:
                trabajo.marca("primer_paso")
                trabajo.publicar(False, progreso={"hechos": int(pasos[-1][0]), "total": int(pasos[-1][1]),
                                                  "unidad": "pasos"}, paso=f"paso {pasos[-1][0]} de {pasos[-1][1]}")
            imgs = sorted((os.path.join(previas, n) for n in os.listdir(previas) if n.lower().endswith(".png")),
                          key=os.path.getmtime)
            if imgs:
                trabajo.publicar(False, vista_previa={"ruta": imgs[-1], "mime": "image/png",
                                                      "bytes": os.path.getsize(imgs[-1]), "paso": total})
        trabajo.marca("fin")
        if proc.returncode != 0 or not os.path.isfile(salida):
            cola = _cola_redactada(registro, receta)
            raise RuntimeError(f"MFLUX salió con {proc.returncode}: {cola.strip()}")
        os.chmod(salida, 0o600)
        return [{"ruta": salida, "mime": "image/png", "bytes": os.path.getsize(salida), "sha256": _sha_archivo(salida)}]
    finally:
        _apagar(proc)
        for r in (prompt_txt, registro):
            with contextlib.suppress(OSError):
                os.unlink(r)
