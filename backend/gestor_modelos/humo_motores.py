"""Prueba de un motor de generación sin modelo, para instalarlo o actualizarlo por `motor instalar`.

Los motores de chat se prueban con un modelo real del catálogo (`motores_prueba.probar`). ComfyUI y MFLUX se
instalan antes de tener ningún modelo de imagen, así que su prueba verifica el MOTOR:
- ComfyUI arranca en 127.0.0.1, en un puerto propio de prueba (nunca el 8188 que usan otros scripts), con
  `--offline`, sin nodos de pago ni personalizados y con una base temporal dentro de la biblioteca. `/system_stats` tiene
  que informar de MPS y `/object_info` traer los nodos base (cargar un checkpoint, muestrear, decodificar y guardar).
- MFLUX importa, MLX ve la GPU y `mflux-generate --help` responde.
La generación real con un modelo es la etapa 1 de `generar`. Va en el turno global de pruebas y solo si nadie está usando
un modelo (nunca junto a una carga ni a una respuesta en curso). No apaga a nadie.

Humo semántico: Rapid, Ollama y Prism cargan una fixture local (revisión y SHA-256 fijados) y validan el texto devuelto;
las peticiones solo pueden ir a loopback. La fixture se descarga sola la primera vez que hace falta
(`humo_fixtures.asegurar`), y si no hay red el humo se aplaza con causa y se reintenta en la siguiente comprobación de
salud. Los motores sin fixture semántica conservan su prueba de motor.
"""
from __future__ import annotations

import contextlib
import json
import math
import os
import random
import re
import secrets
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import urllib.error

from . import (atado, bibliotecas, cantidades, causas_ajenas, claves_motor, humo_fixtures, humo_salida, motores,
               procesos, prueba_oficio, puertos_prueba, rutas, util)
from .almacenamiento_config import nombre_visible

PUERTOS_PRUEBA = puertos_prueba.rango()      # bloque de la suite (GESTOR_PUERTOS_PRUEBA_BASE); nunca el 8188
NODOS_BASE = ("CheckpointLoaderSimple", "CLIPTextEncode", "KSampler", "VAEDecode", "SaveImage", "LoraLoader")
MEMORIA_MINIMA_GIB = 12
ESPERA_ARRANQUE_S = 240


def _puerto(excluir: tuple[int, ...] = ()) -> int | None:
    """Primer puerto del bloque de pruebas que nadie ocupa (ni servicio vivo ni reserva a medias)."""
    return causas_ajenas.puerto_libre(excluir)


def _con_puerto(nombre: str, intento, sin_puerto: str) -> tuple[str, str]:
    return causas_ajenas.con_puerto(nombre, intento, elegir=_puerto, sin_puerto=sin_puerto)


def _json(url: str, timeout: float = 5, token: str | None = None):
    """JSON de un endpoint SOLO de loopback; una URL externa lanza `RedProhibida`."""
    try:
        cabeceras = {"X-Gestor-Token": token} if token else {}
        return humo_salida.json_local(url, timeout=timeout, headers=cabeceras)
    except humo_salida.RedProhibida:
        raise
    except Exception:   # noqa: BLE001
        return None


def _codigo(url: str, cabeceras: dict) -> int | None:
    try:
        with humo_salida.abrir_local(url, headers=cabeceras, timeout=5) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code
    except humo_salida.RedProhibida:
        raise
    except Exception:   # noqa: BLE001
        return None


_CERROJOS_PROPIOS: frozenset = frozenset()


@contextlib.contextmanager
def cerrojos_propios(nombres):
    """Durante la migración de runtimes, su prueba de humo no se aplaza por los cerrojos que tiene el propio trabajo
    (generación de sus motores y el de la migración); cualquier otro uso sí la aplaza."""
    global _CERROJOS_PROPIOS
    antes = _CERROJOS_PROPIOS
    _CERROJOS_PROPIOS = frozenset(nombres)
    try:
        yield
    finally:
        _CERROJOS_PROPIOS = antes


def _hay_sitio() -> tuple[bool, str]:
    import motores_prueba
    libre, motivo = motores_prueba.nadie_trabajando()
    if not libre:
        return False, motivo
    from . import generar
    if ocupado := generar.en_uso(ignorar=_CERROJOS_PROPIOS):
        return False, "hay generación en curso: " + ", ".join(ocupado)
    presion = procesos.presion_memoria()
    wired = procesos.wired_gib()
    if presion not in (None, 1):
        return False, f"presión de memoria {presion}"
    if wired is not None and procesos.ram_total_gib() - wired < MEMORIA_MINIMA_GIB:
        return False, f"menos de {cantidades.memoria(MEMORIA_MINIMA_GIB)} libres"
    return True, ""


def entorno_motor(base_temporal: str | None = None) -> dict:
    """Entorno mínimo de un motor de generación: sin credenciales, sin red de HF y con TODAS las cachés en la biblioteca
    (las de pesos y, en la prueba, también las genéricas, para que nada caiga bajo ~)."""
    env = {k: v for k, v in motores.entorno_instalacion().items() if k not in ("GIT_TERMINAL_PROMPT", "GIT_CONFIG_NOSYSTEM")}
    env.update({"HF_HUB_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1", "DO_NOT_TRACK": "1",
                "PYTORCH_ENABLE_MPS_FALLBACK": "1",
                "HF_XET_CACHE": os.path.join(rutas.NVME, "huggingface", "xet"),
                "HF_ASSETS_CACHE": os.path.join(rutas.NVME, "huggingface", "assets")})
    if base_temporal:
        env.update({"XDG_CACHE_HOME": os.path.join(base_temporal, "cache"),
                    "MPLCONFIGDIR": os.path.join(base_temporal, "matplotlib"), "TMPDIR": os.path.join(base_temporal, "tmp")})
        for k in ("XDG_CACHE_HOME", "MPLCONFIGDIR", "TMPDIR"):
            os.makedirs(env[k], exist_ok=True)
    return env


def _temporal() -> str:
    """Base temporal del humo de instalación: el sandbox de la prueba o el espacio temporal de Brida.

    Antes exigía la carpeta `nvme` del volumen, así que el humo de un motor que se instala en el disco del Mac no
    podía empezar sin el volumen de datos. Los temporales del humo no son datos de Brida y ya viven fuera del volumen
    (`rutas.NVME_PRUEBAS` cuelga de `BRIDA_TMP`), así que basta con quitar esa comprobación: en una prueba aislada va
    al sandbox del archivo, y fuera de ella al espacio temporal reservado.
    """
    padre = rutas.PRUEBA or rutas.NVME_PRUEBAS
    os.makedirs(padre, exist_ok=True)
    return tempfile.mkdtemp(prefix="humo-", dir=padre)


def _comfyui(python: str, raiz_version: str) -> tuple[str, str]:
    principal = os.path.join(raiz_version, (motores.registro()["comfyui"].get("principal") or "ComfyUI/main.py"))
    from . import generar

    def intento(puerto: int) -> tuple[str, str]:
        base = _temporal()
        proc = None
        try:
            for d in ("models", "user", "output", "input", "temp", "custom_nodes/gestor_guardia"):
                os.makedirs(os.path.join(base, d), exist_ok=True)
            shutil.copyfile(generar.GUARDIA, os.path.join(base, "custom_nodes", "gestor_guardia", "__init__.py"))
            token = secrets.token_urlsafe(24)
            orden = [python, "-E", "-s", principal, "--listen", "127.0.0.1", "--port", str(puerto), "--offline",
                     "--disable-auto-launch", "--disable-all-custom-nodes", "--whitelist-custom-nodes", "gestor_guardia",
                     "--disable-assets", "--disable-metadata", "--base-directory", base, "--database-url", "sqlite:///:memory:"]
            registro = os.path.join(base, "comfyui.log")
            with open(registro, "w", encoding="utf-8") as log:
                proc = subprocess.Popen(orden, cwd=os.path.dirname(principal), env={**entorno_motor(base),
                                        **motores.aislado_para(python, os.path.join(base, "aislado")),
                                        "GESTOR_COMFYUI_TOKEN": token}, stdout=log,
                                        stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, start_new_session=True)
            vigia = causas_ajenas.Vigia(atado.atar(proc), puerto, registro=registro)
            inicio = time.monotonic()
            stats = None
            while time.monotonic() - inicio < ESPERA_ARRANQUE_S:
                if (codigo := vigia.salida()) is not None:
                    return causas_ajenas.resultado(
                        f"ComfyUI salió con {codigo}: {causas_ajenas.cola(registro)[-400:].strip()}", registro=registro,
                        codigo=codigo)
                stats = _json(f"http://127.0.0.1:{puerto}/system_stats", token=token) if vigia.atiende() else None
                if stats:
                    break
                time.sleep(2)
            if not stats:
                return "fallo", f"ComfyUI no respondió en {ESPERA_ARRANQUE_S} s"
            # La guardia del gestor tiene que estar activa: sin el secreto, nada (403); con otro Host, tampoco.
            for cabeceras in ({}, {"X-Gestor-Token": "otro"}, {"X-Gestor-Token": token, "Host": "atacante.example"}):
                codigo = _codigo(f"http://127.0.0.1:{puerto}/system_stats", cabeceras)
                if codigo != 403:
                    return "fallo", f"la guardia del gestor no protege ComfyUI (respondió {codigo} sin el secreto válido)"
            dispositivos = [str(d.get("type") or "") for d in stats.get("devices") or []]
            if "mps" not in dispositivos:
                return "fallo", f"ComfyUI no ve la GPU (MPS): dispositivos {dispositivos or 'ninguno'}"
            nodos = _json(f"http://127.0.0.1:{puerto}/object_info", timeout=60, token=token) or {}
            faltan = [n for n in sorted(set(NODOS_BASE) | set(generar.nodos_comfyui())) if n not in nodos]
            if faltan:
                return "fallo", f"faltan nodos que usan las plantillas: {', '.join(faltan)}"
            problemas = generar.problemas_de_plantillas(nodos)   # Entradas de cada nodo, sin cargar modelos
            if problemas:
                return "fallo", "las plantillas no encajan con este ComfyUI: " + "; ".join(problemas[:6])
            version = (stats.get("system") or {}).get("comfyui_version") or "?"
            return "ok", (f"ComfyUI {version} arranca en 127.0.0.1:{puerto} con MPS (--offline, sin nodos de pago ni "
                          f"personalizados, guardia activa); {len(nodos)} nodos; las {len(generar.plantillas())} "
                          f"plantillas encajan con sus entradas; sin modelo")
        finally:
            causas_ajenas.cerrar(proc, 30)
            shutil.rmtree(base, ignore_errors=True)

    return _con_puerto("ComfyUI", intento, "no hay puerto libre para la prueba")


def _mflux(binario: str, raiz_version: str) -> tuple[str, str]:
    python = os.path.join(raiz_version, ".venv", "bin", "python")
    base = _temporal()
    try:
        env = {**entorno_motor(base), **motores.aislado_para(python, os.path.join(base, "aislado"))}
        r = subprocess.run([python, "-I", "-c", "import importlib.metadata as m, mlx.core as mx, mflux; "
                                               "print(m.version('mflux'), mx.default_device())"],
                           capture_output=True, text=True, timeout=300, env=env, cwd=rutas.cwd_seguro())
        if r.returncode != 0 or "gpu" not in r.stdout.lower():
            return "fallo", f"MFLUX o MLX no importan o no ven la GPU: {(r.stderr or r.stdout).strip()[-300:]}"
        ayuda = subprocess.run([binario, "--help"], capture_output=True, text=True, timeout=300, env=env, cwd=base)
        if ayuda.returncode != 0 or "--model" not in ayuda.stdout:
            return "fallo", f"mflux-generate --help no responde: {(ayuda.stderr or ayuda.stdout).strip()[-300:]}"
        version, dispositivo = (r.stdout.strip().split(" ", 1) + [""])[:2]
        return "ok", f"MFLUX {version} importa con MLX en {dispositivo}; mflux-generate responde; sin modelo"
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _mlx_audio(binario: str, raiz_version: str) -> tuple[str, str]:
    """Mlx-audio importa con MLX en la GPU, el ejecutor del gestor carga y sus CLI de TTS, STT y música
    responden a --help. Sin modelo ni red."""
    python = os.path.join(raiz_version, ".venv", "bin", "python")
    base = _temporal()
    try:
        env = {**entorno_motor(base), **motores.aislado_para(python, os.path.join(base, "aislado"))}
        r = subprocess.run([python, "-E", "-s", "-P", "-c", "import importlib.metadata as m, mlx.core as mx, mlx_audio, misaki; "
                            "from mlx_audio.tts.utils import load_model; "
                            "print(m.version('mlx-audio'), mx.default_device())"],
                           capture_output=True, text=True, timeout=300, env=env, cwd=rutas.cwd_seguro())
        if r.returncode != 0 or "gpu" not in r.stdout.lower():
            return "fallo", f"mlx-audio o MLX no importan o no ven la GPU: {(r.stderr or r.stdout).strip()[-300:]}"
        for cli in ("mlx_audio.tts.generate", "mlx_audio.stt.generate", "mlx_audio.music.generate"):
            ayuda = subprocess.run([os.path.join(raiz_version, ".venv", "bin", cli), "--help"], capture_output=True,
                                   text=True, timeout=300, env=env, cwd=base)
            if ayuda.returncode != 0 or "usage" not in ayuda.stdout.lower():
                return "fallo", f"{cli} --help no responde: {(ayuda.stderr or ayuda.stdout).strip()[-300:]}"
        version, dispositivo = (r.stdout.strip().split(" ", 1) + [""])[:2]
        return "ok", f"mlx-audio {version} importa con MLX en {dispositivo}; TTS, STT y música responden; sin modelo"
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _mlx_vlm(binario: str, raiz_version: str) -> tuple[str, str]:
    """Mlx-vlm importa con MLX en la GPU, con su carga, su generación y su plantilla de chat, y el ejecutor del
    gestor importa. Sin modelo ni red: la carga de un VLM la prueba `vlm-servicio`."""
    python = os.path.join(raiz_version, ".venv", "bin", "python")
    base = _temporal()
    try:
        env = {**entorno_motor(base), **motores.aislado_para(python, os.path.join(base, "aislado")),
               "TRANSFORMERS_OFFLINE": "1"}
        r = subprocess.run([python, "-E", "-s", "-P", "-c",
                            "import importlib.metadata as m, mlx.core as mx; "
                            "from mlx_vlm import load, generate; from mlx_vlm.prompt_utils import apply_chat_template; "
                            "from mlx_vlm.utils import load_config; "
                            "print(m.version('mlx-vlm'), mx.default_device())"],
                           capture_output=True, text=True, timeout=300, env=env, cwd=rutas.cwd_seguro())
        if r.returncode != 0 or "gpu" not in r.stdout.lower():
            return "fallo", f"mlx-vlm o MLX no importan o no ven la GPU: {(r.stderr or r.stdout).strip()[-300:]}"
        version, dispositivo = (r.stdout.strip().split(" ", 1) + [""])[:2]
        return "ok", f"mlx-vlm {version} importa con MLX en {dispositivo}; carga, generación y plantilla de chat; sin modelo"
    finally:
        shutil.rmtree(base, ignore_errors=True)


# MOTOR-RAPID: la fixture local reemplazable vive en BRIDA_TMP; la prueba no descarga nada.
ESPERA_ARRANQUE_MLX_S = 180


def _post_json(url: str, cuerpo: dict, timeout: float = 180):
    datos = json.dumps(cuerpo).encode("utf-8")
    with humo_salida.abrir_local(url, data=datos, headers={"Content-Type": "application/json"},
                                 timeout=timeout, method="POST") as r:
        return json.loads(r.read().decode("utf-8"))


def _fixture_de(motor: str, por_defecto: str) -> str:
    """Identificador de fixture declarado en el registro, con el valor por defecto del código."""
    return str((motores.registro().get(motor) or {}).get("humo_fixture") or por_defecto)


def _cargar_fixture(ident: str):
    """(fixture, (estado, detalle)): la fixture, descargándola si falta, o el resultado del humo.

    Cada comprobación de salud vuelve a llamar aquí: un aplazamiento por red se reintenta en la siguiente."""
    try:
        return humo_fixtures.asegurar(ident), None
    except humo_fixtures.FixtureAusente as error:
        return None, ("aplazada", f"falta la fixture de humo «{ident}»: {error}")
    except humo_fixtures.FixtureInvalida as error:
        return None, ("fallo", f"la fixture de humo «{ident}» no es válida: {error}")


def _rapid_mlx(binario: str, raiz_version: str) -> tuple[str, str]:
    """MOTOR-RAPID: Rapid-MLX informa su versión, sirve en 127.0.0.1 la fixture MLX local (sin descargas, sin
    cachés en disco y con telemetría apagada) y responde un turno de chat que se valida como texto no vacío."""
    from . import lanzador_rapid_mlx as lz

    esperada = os.path.basename(raiz_version).removesuffix(".incoming")
    fixture, fallo = _cargar_fixture(_fixture_de("rapid-mlx", "rapid-chat"))
    if fallo:
        return fallo
    pesos = fixture.ruta_modelo()
    if not os.path.isdir(pesos):
        return "fallo", "la fixture «rapid-chat» no apunta a una carpeta de modelo"
    base = _temporal()
    proceso = None
    try:
        env = lz.entorno_servidor(os.path.join(base, "sesion"))
        # La sonda sale por la utilidad con el Python del motor y cwd privado; -E -s redundan
        # con la lista blanca del entorno (PYTHONNOUSERSITE, sin PYTHONPATH).
        version = subprocess.run(rutas.orden_python("rapid_mlx", "version", interprete=binario),
                                 capture_output=True, text=True, timeout=180, env=env, cwd=rutas.cwd_seguro())
        if version.returncode != 0 or not re.search(rf"(?<![0-9.]){re.escape(esperada)}(?![0-9.])",
                                                    version.stdout + version.stderr):
            return "fallo", f"rapid-mlx version no informa {esperada}: {(version.stdout + version.stderr).strip()[-200:]}"
        def intento(puerto: int) -> tuple[str, str]:
            orden = lz.orden(binario, pesos, fixture.modelo, puerto)
            fallo, texto = _turno_de_chat("rapid-mlx", "Rapid-MLX", orden, env, base, puerto, fixture.modelo, fixture.prompt)
            if fallo:
                return fallo
            return "ok", (
                f"Rapid-MLX {esperada} sirve «{fixture.modelo}» (revisión {fixture.revision[:12]}) en 127.0.0.1 y "
                f"responde {len(texto)} caracteres de texto; fixture local, sin cachés en disco ni descargas")

        return _con_puerto("Rapid-MLX", intento, "no hay puerto libre para la prueba de Rapid-MLX")
    except (OSError, subprocess.TimeoutExpired, ValueError, MemoryError) as e:
        return causas_ajenas.resultado(f"Rapid-MLX no completó la prueba ({type(e).__name__})", error=e)
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _terminado(nombre: str, codigo: int, registro: str) -> tuple[str, str]:
    return causas_ajenas.resultado(f"{nombre} terminó durante el arranque ({codigo})", registro=registro, codigo=codigo)


def _turno_de_chat(motor: str, nombre: str, orden: list[str], env: dict, base: str, puerto: int, modelo: str,
                   prompt: str, salud=None) -> tuple[tuple[str, str] | None, str]:
    """Arranca un servidor compatible con OpenAI, espera a que ofrezca `modelo` (y a que `salud(puerto)` lo dé por
    listo) y le pide una respuesta corta. Devuelve `(None, texto)` o `((estado, detalle), "")`; lo apaga siempre.
    Su salida queda en `base/servidor.log`."""
    raiz, registro = f"http://127.0.0.1:{puerto}", os.path.join(base, "servidor.log")
    proceso = None
    try:
        orden = claves_motor.proteger(orden, motor, env)
        with open(registro, "wb") as log:
            proceso = subprocess.Popen(orden, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, cwd=base,
                                       env=env, start_new_session=True)
        vigia = causas_ajenas.Vigia(atado.atar(proceso), puerto, registro=registro)
        inicio = time.monotonic()
        while True:
            if (codigo := vigia.salida()) is not None:
                return _terminado(nombre, codigo, registro), ""
            modelos = _json(f"{raiz}/v1/models", timeout=3) if vigia.atiende() else None
            if (isinstance(modelos, dict) and any(m.get("id") == modelo for m in modelos.get("data") or [])
                    and (salud is None or salud(puerto))):
                break
            if time.monotonic() - inicio > ESPERA_ARRANQUE_MLX_S:
                return ("aplazada", f"{nombre} no respondió en {ESPERA_ARRANQUE_MLX_S} s; se reintenta"), ""
            time.sleep(1)
        cuerpo = {"model": modelo, "messages": [{"role": "user", "content": prompt}], "max_tokens": 8,
                  "temperature": 0}
        humo_salida.validar_peticion_modelo(cuerpo, modelo)
        return None, humo_salida.validar_chat(_post_json(f"{raiz}/v1/chat/completions", cuerpo), modelo=modelo)
    except humo_salida.ModeloDistinto as e:
        return ("fallo", f"{nombre} respondió con otro modelo: {e}"), ""
    except humo_salida.SalidaInvalida as e:
        return ("fallo", f"{nombre} devolvió una salida no válida: {e}"), ""
    except humo_salida.RedProhibida as e:
        return ("fallo", f"{nombre} intentó salir a la red durante el humo: {e}"), ""
    except (OSError, ValueError) as e:
        return causas_ajenas.resultado(f"{nombre} no completó la prueba ({type(e).__name__})", error=e,
                                       registro=registro), ""
    finally:
        causas_ajenas.cerrar(proceso)
        claves_motor.borrar_token(puerto)


# En la prueba de humo de Seed-VC, un pickle con un objeto arbitrario tiene que fallar cerrado.
PRUEBA_PICKLE = """
import os, pickle, sys
marca = os.path.join(sys.argv[1], "marca")
class Malo:
    def __reduce__(self):
        return (open, (marca, "w"))
with open(os.path.join(sys.argv[1], "malo.pt"), "wb") as f:
    pickle.dump({"net": Malo()}, f)
import torch
try:
    torch.load(os.path.join(sys.argv[1], "malo.pt"), map_location="cpu", weights_only=False)
    print("CARGO")
except Exception:
    print("RECHAZADO")
print("MARCA" if os.path.exists(marca) else "SIN_MARCA")
torch.save({"w": torch.zeros(2)}, os.path.join(sys.argv[1], "bueno.pt"))
print("BUENO" if list(torch.load(os.path.join(sys.argv[1], "bueno.pt"), map_location="cpu")) == ["w"] else "MALO")
print("MPS" if torch.backends.mps.is_available() else "SIN_MPS", torch.__version__)
sys.path.insert(0, sys.argv[2])
import modules.commons
print("CODIGO")
"""


def _seed_vc(binario: str, raiz_version: str) -> tuple[str, str]:
    """Torch carga en MPS, su código del commit fijado importa y TORCH_FORCE_WEIGHTS_ONLY_LOAD=1 hace que un pickle
    con un objeto arbitrario falle cerrado (sin ejecutar nada) mientras un state_dict normal carga."""
    base = _temporal()
    try:
        env = {**entorno_motor(base), **motores.entorno_aislado(os.path.join(base, "aislado")),
               "TORCH_FORCE_WEIGHTS_ONLY_LOAD": "1", "HF_HUB_OFFLINE": "1"}
        r = subprocess.run([binario, "-I", "-c", PRUEBA_PICKLE, base, os.path.join(raiz_version, "seed-vc")],
                           capture_output=True, text=True, timeout=600, env=env, cwd=rutas.cwd_seguro())
        lineas = r.stdout.split()
        if r.returncode != 0 or "CODIGO" not in lineas:
            return "fallo", f"Seed-VC no importa: {(r.stderr or r.stdout).strip()[-300:]}"
        if "RECHAZADO" not in lineas or "SIN_MARCA" not in lineas:
            return "fallo", "un pickle con un objeto arbitrario NO falló cerrado; no se activa"
        if "BUENO" not in lineas or "MPS" not in lineas:
            return "fallo", f"torch no carga pesos normales o no ve la GPU (MPS): {r.stdout.strip()[-200:]}"
        version = lineas[lineas.index("MPS") + 1] if "MPS" in lineas else "?"
        return "ok", (f"Seed-VC (torch {version}) importa con MPS; un pickle con objeto arbitrario falla cerrado y un "
                      "state_dict normal carga; sin modelo")
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _haru(binario: str, raiz_version: str) -> tuple[str, str]:
    """MLX en la GPU, haru_mlx del commit fijado importa (DuplexSession, HaruModel) y websockets está."""
    base = _temporal()
    try:
        env = {**entorno_motor(base), **motores.entorno_aislado(os.path.join(base, "aislado")), "HF_HUB_OFFLINE": "1"}
        r = subprocess.run([binario, "-I", "-c", "import sys; sys.path.insert(0, sys.argv[1]); import mlx.core as mx; "
                            "import websockets; from haru_mlx import DuplexSession, HaruModel; "
                            "print(mx.default_device())", os.path.join(raiz_version, "haru", "haru_mlx")],
                           capture_output=True, text=True, timeout=600, env=env, cwd=rutas.cwd_seguro())
        if r.returncode != 0 or "gpu" not in r.stdout.lower():
            return "fallo", f"haru_mlx no importa o MLX no ve la GPU: {(r.stderr or r.stdout).strip()[-300:]}"
        return "ok", f"haru_mlx importa con MLX en {r.stdout.strip()}; websockets presente; sin modelo"
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _idol(binario: str, raiz_version: str) -> tuple[str, str]:
    """Torch ve MPS y el paquete idol del commit fijado importa (IdolPipeline). Sin modelo ni red."""
    base = _temporal()
    try:
        env = {**entorno_motor(base), **motores.entorno_aislado(os.path.join(base, "aislado")), "HF_HUB_OFFLINE": "1"}
        r = subprocess.run([binario, "-I", "-c", "import sys; sys.path.insert(0, sys.argv[1]); import torch; "
                            "from idol import IdolPipeline; print('MPS' if torch.backends.mps.is_available() else 'SIN_MPS',"
                            " torch.__version__)", os.path.join(raiz_version, "idol-sdk")],
                           capture_output=True, text=True, timeout=600, env=env, cwd=rutas.cwd_seguro())
        if r.returncode != 0 or not r.stdout.startswith("MPS"):
            return "fallo", f"IDOL no importa o torch no ve la GPU (MPS): {(r.stderr or r.stdout).strip()[-300:]}"
        return "ok", f"IDOL (torch {r.stdout.split()[1]}) importa con MPS; sin modelo"
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _transformers(binario: str) -> tuple[str, str]:
    """Transformers importa lo que usa el ejecutor de modelos y torch ve la GPU (MPS). Sin modelo ni red."""
    base = _temporal()
    try:
        env = {**entorno_motor(base), **motores.entorno_aislado(os.path.join(base, "aislado")), "HF_HUB_OFFLINE": "1"}
        r = subprocess.run([binario, "-I", "-B", "-c", "import PIL, scipy.signal, soundfile, torch, torchvision, transformers; "
                            "transformers.pipeline; print('MPS' if torch.backends.mps.is_available() else 'SIN_MPS', "
                            "transformers.__version__)"],
                           capture_output=True, text=True, timeout=600, env=env, cwd=rutas.cwd_seguro())
        if r.returncode != 0 or not r.stdout.startswith("MPS"):
            return "fallo", f"Transformers no importa o torch no ve la GPU (MPS): {(r.stderr or r.stdout).strip()[-300:]}"
        return "ok", f"Transformers {r.stdout.split()[1]} importa con MPS; sin modelo"
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _trellis(binario: str, raiz_version: str) -> tuple[str, str]:
    """torch ve MPS y el paquete trellis_silicon del commit fijado importa (instalado editable
    por setup.sh; `core` se importa antes que torch, como exige el port). Sin modelo ni red."""
    base = _temporal()
    try:
        env = {**entorno_motor(base), **motores.entorno_aislado(os.path.join(base, "aislado")), "HF_HUB_OFFLINE": "1"}
        r = subprocess.run([binario, "-I", "-c", "import trellis_silicon.core; import torch; "
                            "print('MPS' if torch.backends.mps.is_available() else 'SIN_MPS', torch.__version__)"],
                           capture_output=True, text=True, timeout=600, env=env, cwd=rutas.cwd_seguro())
        if r.returncode != 0 or not r.stdout.startswith("MPS"):
            return "fallo", f"TRELLIS-Silicon no importa o torch no ve la GPU (MPS): {(r.stderr or r.stdout).strip()[-300:]}"
        return "ok", f"TRELLIS-Silicon (torch {r.stdout.split()[1]}) importa con MPS; sin modelo"
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _parakeet(binario: str, raiz_version: str) -> tuple[str, str]:
    """Transcribe el corpus fijo con parakeet-mlx desde su instantánea y valida texto y tiempos.

    Sin red ni descargas: si falta el modelo o el TTS del sistema para el corpus, se aplaza con el motivo. El
    ejecutor real vive junto al gestor; el `binario` del motor solo aporta su Python.
    """
    from . import comparativa_stt

    python = os.path.join(os.path.dirname(binario), "python")
    if not os.path.isfile(python):
        return "fallo", "no encuentro el Python del entorno de Parakeet"
    snap = comparativa_stt._snapshot_parakeet()
    if not snap:
        return "aplazada", "falta la instantánea del modelo de Parakeet (descárgala antes)"
    corpus = comparativa_stt.asegurar_corpus()
    if corpus.get("estado") != "listo":
        return "aplazada", corpus.get("motivo") or "no se pudo preparar el corpus fijo"
    base = _temporal()
    try:
        salida = os.path.join(base, "parakeet")
        os.makedirs(salida, exist_ok=True)
        env = {
            **entorno_motor(base),
            **motores.entorno_aislado(os.path.join(base, "aislado")),
            "HF_HUB_OFFLINE": "1",
            "PARAKEET_CACHE_DIR": bibliotecas.hub_que_contiene(snap),
            "TMPDIR": os.path.join(base, "tmp"),
        }
        os.makedirs(env["TMPDIR"], exist_ok=True)
        receta = {"modelo": comparativa_stt.MODELO_PARAKEET, "modelo_ruta": snap, "audio": corpus["ruta"],
                  "salida": salida, "cache_dir": env["PARAKEET_CACHE_DIR"]}
        r = subprocess.run(
            [python, "-I", comparativa_stt.EJECUTOR],
            input=json.dumps(receta),
            text=True,
            capture_output=True,
            env=env,
            cwd=salida,
            timeout=900,
        )
        datos = util.leer_json(os.path.join(salida, "transcripcion.json"), None)
        if r.returncode != 0 or not isinstance(datos, dict) or not str(datos.get("texto") or "").strip():
            detalle = None
            for linea in (r.stdout or "").splitlines():
                if linea.startswith("{"):
                    try:
                        evento = json.loads(linea)
                    except ValueError:
                        continue
                    if evento.get("evento") == "error":
                        detalle = evento.get("mensaje")
                        break
            return "fallo", f"Parakeet no transcribió el corpus: {detalle or (r.stderr or '').strip()[-200:]}"
        segmentos = datos.get("segmentos") or []
        inicios = [float(s.get("inicio") or 0) for s in segmentos]
        if inicios != sorted(inicios):
            return "fallo", "los segmentos de Parakeet no son monótonos"
        return "ok", (
            f"Parakeet transcribió {len(datos['texto'])} caracteres en {len(segmentos)} segmento(s), "
            f"offline y desde la instantánea local"
        )
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _acestep(binario: str, raiz_version: str) -> tuple[str, str]:
    """ACE-Step: torch ve MPS, MLX ve la GPU y el código del motor importa con su manejador real. Sin pesos ni red:
    los ~10 GB de checkpoints se bajan la primera vez que se genere música."""
    base = _temporal()
    try:
        env = {**entorno_motor(base), **motores.entorno_aislado(os.path.join(base, "aislado")), "HF_HUB_OFFLINE": "1"}
        carpeta = str((motores.registro().get("acestep", {}).get("origen") or {}).get("carpeta") or "")
        codigo = os.path.join(raiz_version, carpeta) if carpeta else raiz_version
        r = subprocess.run([binario, "-I", "-c",
                            "import sys; sys.path.insert(0, sys.argv[1]); import torch, mlx.core as mx; "
                            "from acestep.gpu_config import is_mps_platform; from acestep.handler import AceStepHandler; "
                            "print('MPS' if is_mps_platform() else 'SIN_MPS', torch.__version__, mx.default_device().type)",
                            codigo],
                           capture_output=True, text=True, timeout=900, env=env, cwd=rutas.cwd_seguro())
        linea = [l for l in r.stdout.splitlines() if l.startswith(("MPS", "SIN_MPS"))]
        if r.returncode != 0 or not linea or not linea[0].startswith("MPS"):
            return "fallo", f"ACE-Step no importa o no ve la GPU (MPS/MLX): {(r.stderr or r.stdout).strip()[-300:]}"
        partes = linea[0].split()
        return "ok", f"ACE-Step importa con torch {partes[1]} y MLX en {partes[-1]}; sin pesos"
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _acemusic(binario: str, raiz_version: str) -> tuple[str, str]:
    """ACE Music: el programa nativo responde y el entorno del runtime importa MLX y el código del motor. Sin
    pesos ni red: los ~12,7 GiB se bajan la primera vez que se genere música, tras aceptar su licencia."""
    base = _temporal()
    try:
        env = {**entorno_motor(base), **motores.entorno_aislado(os.path.join(base, "aislado")), "HF_HUB_OFFLINE": "1"}
        r = subprocess.run([binario, "--version"], capture_output=True, text=True, timeout=120, env=env,
                           cwd=rutas.cwd_seguro())
        if r.returncode != 0 or "acemusic" not in r.stdout:
            return "fallo", f"el programa nativo no responde a --version: {(r.stderr or r.stdout).strip()[-200:]}"
        version = r.stdout.strip()
        python = os.path.join(raiz_version, ".venv", "bin", "python")
        if not os.path.isfile(python):
            return "fallo", "el runtime no trae el entorno Python (.venv/bin/python)"
        carpeta = str((motores.registro().get("acemusic", {}).get("origen") or {}).get("carpeta") or "")
        codigo = os.path.join(raiz_version, carpeta) if carpeta else raiz_version
        r = subprocess.run(
            [python, "-I", "-c",
             "import sys; sys.path.insert(0, sys.argv[1]); import acemusic, mlx_lm; "
             "import mlx.core as mx; print('OK', 'gpu' if mx.default_device().type == mx.DeviceType.gpu else mx.default_device().type)", codigo],
            capture_output=True, text=True, timeout=600, env=env, cwd=rutas.cwd_seguro())
        linea = [l for l in r.stdout.splitlines() if l.startswith("OK")]
        if r.returncode != 0 or not linea:
            return "fallo", f"ACE Music no importa con su entorno: {(r.stderr or r.stdout).strip()[-300:]}"
        if linea[0].split()[-1] != "gpu":
            return "fallo", f"MLX no ve la GPU ({linea[0].split()[-1]}); ACE Music necesita Apple Silicon con MLX"
        return "ok", f"{version}; el entorno importa el código del motor y MLX en la GPU; sin pesos"
    finally:
        shutil.rmtree(base, ignore_errors=True)


OLLAMA_EQUIPO = "3MU9H2V9Y9"


def _version_esperada(raiz_real: str) -> str:
    """La versión de la carpeta instalada. Durante la instalación la carpeta es «<versión>.incoming»: el sufijo es de
    la etapa y no forma parte de la versión."""
    nombre = os.path.basename(raiz_real.rstrip(os.sep))
    return nombre.removesuffix(".incoming").lstrip("v")


def verificar_cli_ollama(binario: str, raiz_version: str) -> tuple[str, str]:
    """Firma Developer ID de Ollama, notarización, ausencia de app y `--version` de la versión instalada. No descarga
    nada ni arranca el daemon: lo usan la instalación, la adopción de una instalación legada y el humo."""
    binario_real = os.path.realpath(binario)
    raiz_real = os.path.realpath(raiz_version)
    try:
        if os.path.commonpath((binario_real, raiz_real)) != raiz_real or os.path.basename(binario_real) != "ollama":
            return "fallo", "el binario no es el CLI ollama de la versión instalada"
    except ValueError:
        return "fallo", "el binario está fuera de la versión instalada"
    if not os.path.isfile(binario_real) or rutas.permiso_ruta(binario_real, os.X_OK, archivo=True) != rutas.SI:
        return "fallo", "no existe el binario CLI de Ollama"
    for _actual, carpetas, _ in os.walk(raiz_real):
        if any(nombre.lower().endswith(".app") for nombre in carpetas):
            return "fallo", "el paquete incluye una app; solo se admite el CLI/daemon"
    try:
        firma = subprocess.run(["/usr/bin/codesign", "-dv", "--verbose=4", binario_real],
                               capture_output=True, text=True, timeout=30)
        notarizacion = subprocess.run(["/usr/sbin/spctl", "-a", "-vv", "-t", "install", binario_real],
                                      capture_output=True, text=True, timeout=30)
        version = subprocess.run([binario_real, "--version"], capture_output=True, text=True,
                                 timeout=30, cwd=raiz_real, env={"PATH": "/usr/bin:/bin", "HOME": raiz_real})
    except (OSError, subprocess.TimeoutExpired) as error:
        return causas_ajenas.resultado(f"no se pudo verificar el CLI de Ollama ({type(error).__name__})", error=error)
    if f"TeamIdentifier={OLLAMA_EQUIPO}" not in firma.stderr:
        return "fallo", "la firma del CLI no pertenece al Developer ID oficial de Ollama"
    integridad = subprocess.run(["/usr/bin/codesign", "--verify", "--strict", binario_real],
                                capture_output=True, text=True, timeout=30)
    if integridad.returncode != 0:
        return "fallo", "la firma del CLI no verifica (binario alterado o firma rota)"
    if notarizacion.returncode != 0 or "Notarized Developer ID" not in (notarizacion.stderr + notarizacion.stdout):
        return "fallo", "el CLI no tiene notarización Developer ID verificada"
    esperada = _version_esperada(raiz_real)
    # Sin daemon, ollama imprime «client version is X»: la comprobación exige la versión exacta, no un prefijo.
    if version.returncode != 0 or not re.search(rf"version is {re.escape(esperada)}(?![0-9A-Za-z.])",
                                                version.stdout + version.stderr):
        return "fallo", f"ollama --version no informa la versión instalada {esperada}"
    return "ok", f"CLI {esperada} firmado por {OLLAMA_EQUIPO} y notarizado"


def _crear_modelo_ollama(binario_real: str, fixture, entorno: dict, base: str) -> None:
    """Crea el modelo del humo desde el GGUF de la fixture, sin red y sin `ollama pull`.

    Falla cerrado si el archivo no es un GGUF real, si el CLI no puede crearlo o si la fixture no declara modelo.
    El modelo queda dentro del `OLLAMA_MODELS` del sandbox."""
    gguf = fixture.ruta_modelo()
    if not os.path.isfile(gguf):
        raise humo_fixtures.FixtureInvalida("la fixture «ollama-chat» no apunta a un archivo de modelo")
    with open(gguf, "rb") as f:
        if f.read(4) != b"GGUF":
            raise humo_fixtures.FixtureInvalida("el archivo de la fixture «ollama-chat» no es un GGUF")
    modelfile = os.path.join(base, "Modelfile")
    with open(modelfile, "w", encoding="utf-8") as f:
        f.write(f"FROM {gguf}\n")
    creacion = subprocess.run([binario_real, "create", fixture.modelo, "-f", modelfile], capture_output=True,
                              text=True, timeout=600, cwd=base, env=entorno)
    if creacion.returncode != 0:
        cola = (creacion.stderr or creacion.stdout).strip()[-240:]
        raise humo_salida.SalidaInvalida(f"ollama create de la fixture falló: {cola or creacion.returncode}")


def _ollama(binario: str, raiz_version: str) -> tuple[str, str]:
    """Verifica el CLI firmado y prueba daemon + chat con la fixture LOCAL preprovisionada.

    Nunca hace `ollama pull`: el modelo se crea con `ollama create` a partir del GGUF de la fixture, con su revisión
    y SHA declarados. Si la fixture no está, el humo se aplaza; si está corrupta, falla."""
    from . import adaptador_ollama

    estado, detalle = verificar_cli_ollama(binario, raiz_version)
    if estado != "ok":
        return estado, detalle
    binario_real = os.path.realpath(binario)
    try:
        rutas.exigir_nvme()
        os.makedirs(rutas.OLLAMA_SMOKE, mode=0o700, exist_ok=True)
        base = tempfile.mkdtemp(prefix="humo-ollama-", dir=rutas.OLLAMA_SMOKE)
    except (OSError, rutas.SinNvme) as error:
        return "aplazada", f"no se pudo preparar el sandbox de Ollama {nombre_visible('en')} ({type(error).__name__})"

    def intento(puerto: int) -> tuple[str, str]:
        fixture, fallo = _cargar_fixture(_fixture_de("ollama", "ollama-chat"))
        if fallo:
            return fallo
        registro, proceso = os.path.join(base, "ollama.log"), None
        try:
            entorno = adaptador_ollama.entorno_ollama(puerto + adaptador_ollama.DESPLAZAMIENTO,
                                                      2048, 1, sandbox=base)
            os.makedirs(entorno["HOME"], mode=0o700, exist_ok=True)
            os.makedirs(entorno["TMPDIR"], mode=0o700, exist_ok=True)
            os.makedirs(entorno["OLLAMA_MODELS"], mode=0o700, exist_ok=True)
            adaptador = os.path.join(os.path.dirname(__file__), "adaptador_ollama.py")
            env_python = {"PATH": "/usr/bin:/bin", "HOME": base, "TMPDIR": entorno["TMPDIR"],
                          "BRIDA_CONFIG_DIR": rutas.CONFIG_DIR_RAICES,
                          "PYTHONDONTWRITEBYTECODE": "1"}
            if rutas.PRUEBA:
                env_python["GESTOR_PRUEBA"] = rutas.PRUEBA
            with open(registro, "wb") as log:
                proceso = subprocess.Popen(
                    [sys.executable, "-I", "-B", adaptador, "--puerto", str(puerto), "--binario", binario_real,
                     "--modelo-ollama", fixture.modelo, "--id", "r4-10-smoke", "--contexto", "2048",
                     "--paralelo", "1", "--sandbox", base],
                    stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                    start_new_session=True, cwd=base, env=env_python)
            vigia = causas_ajenas.Vigia(atado.atar(proceso), puerto, puerto + adaptador_ollama.DESPLAZAMIENTO, registro=registro)
            inicio = time.monotonic()
            while time.monotonic() - inicio < 90:
                if (codigo := vigia.salida()) is not None:
                    return _terminado("Ollama", codigo, registro)
                if vigia.atiende() and _json(f"http://127.0.0.1:{puerto}/health", timeout=3):
                    break
                time.sleep(1)
            else:
                return "aplazada", "el adaptador Ollama no respondió en 90 s; se reintenta"

            _crear_modelo_ollama(binario_real, fixture, entorno, base)
            cuerpo = {"model": fixture.modelo, "messages": [{"role": "user", "content": fixture.prompt}],
                      # sin apagarlo, el razonamiento del modelo de la fixture gasta los 16 tokens y el texto llega vacío.
                      "max_tokens": 16, "stream": False, "reasoning_effort": "none"}
            humo_salida.validar_peticion_modelo(cuerpo, fixture.modelo)
            try:
                with humo_salida.abrir_local(f"http://127.0.0.1:{puerto}/v1/chat/completions",
                                             data=json.dumps(cuerpo).encode("utf-8"),
                                             headers={"Content-Type": "application/json"}, timeout=180,
                                             method="POST") as respuesta:
                    datos = json.load(respuesta)
            except urllib.error.HTTPError as error:
                return "fallo", f"el chat OpenAI-compatible de Ollama respondió {error.code}"
            except (urllib.error.URLError, TimeoutError) as error:
                return "aplazada", f"el chat de Ollama no respondió a tiempo ({type(error).__name__})"
            texto = humo_salida.validar_chat(datos, modelo=fixture.modelo)
            bytes_fixture = sum(int(a.get("bytes") or 0) for a in fixture.archivos)
            return "ok", (f"{detalle}; daemon en 127.0.0.1, «{fixture.modelo}» desde la fixture local "
                          f"({fixture.revision[:12]}, {bytes_fixture} bytes) y {len(texto)} caracteres de chat; sin pull")
        except humo_fixtures.FixtureInvalida as error:
            return "fallo", f"la fixture de humo de Ollama no es válida: {error}"
        except humo_salida.ModeloDistinto as error:
            return "fallo", f"Ollama respondió con otro modelo: {error}"
        except humo_salida.SalidaInvalida as error:
            return "fallo", f"Ollama devolvió una salida no válida: {error}"
        except humo_salida.RedProhibida as error:
            return "fallo", f"Ollama intentó salir a la red durante el humo: {error}"
        except subprocess.TimeoutExpired:
            return "fallo", "ollama create de la fixture tardó demasiado"
        except (OSError, ValueError, MemoryError) as error:
            return causas_ajenas.resultado(f"el humo aislado de Ollama falló ({type(error).__name__})", error=error,
                                           registro=registro)
        finally:
            causas_ajenas.cerrar(proceso, 20)

    try:
        return _con_puerto("Ollama", intento, "no hay puerto libre para la prueba de Ollama")
    finally:
        shutil.rmtree(base, ignore_errors=True)
        _quitar_si_vacio(rutas.OLLAMA_SMOKE)


def _omlx(binario: str, raiz_version: str) -> tuple[str, str]:
    """oMLX arranca en loopback y sin modelo (base, modelos, temporales y caché en un sandbox de la biblioteca), con la
    guardia de memoria de oMLX activa, y `/v1/models` responde vacío. No carga pesos ni toca la GPU."""
    from . import adaptador_omlx

    esperada = os.path.basename(raiz_version).removesuffix(".incoming")
    env = {"PATH": "/usr/bin:/bin", "HOME": raiz_version, "TMPDIR": "/private/tmp"}
    try:
        version = subprocess.run([binario, "--version"], capture_output=True, text=True, timeout=120,
                                 env=env, cwd=raiz_version)
    except (OSError, subprocess.TimeoutExpired) as e:
        return causas_ajenas.resultado(f"no arranca ({type(e).__name__})", error=e)
    if version.returncode != 0 or not re.search(rf"(?<![0-9.]){re.escape(esperada)}(?![0-9.])",
                                                version.stdout + version.stderr):
        return "fallo", f"omlx --version no informa {esperada}: {(version.stdout + version.stderr).strip()[-200:]}"
    try:
        rutas.exigir_nvme()
        os.makedirs(rutas.OMLX_SMOKE, mode=0o700, exist_ok=True)
        base = tempfile.mkdtemp(prefix="humo-omlx-", dir=rutas.OMLX_SMOKE)
    except (OSError, rutas.SinNvme) as error:
        return "aplazada", f"no se pudo preparar el sandbox de oMLX {nombre_visible('en')} ({type(error).__name__})"
    try:
        entorno = adaptador_omlx.entorno_omlx(base)
        for d in ("home", "tmp", "hf", "base", "modelos", "ssd"):
            os.makedirs(os.path.join(base, d), mode=0o700, exist_ok=True)

        def intento(puerto: int) -> tuple[str, str]:
            proceso = None
            try:
                orden = adaptador_omlx.comando_omlx(binario, puerto, base=os.path.join(base, "base"),
                                                    modelos=os.path.join(base, "modelos"),
                                                    cache=os.path.join(base, "ssd"), cache_max="1GB", hot_cache="1GB",
                                                    guardia_gb=4)
                orden = claves_motor.proteger(orden, "omlx", entorno)
                registro = os.path.join(base, "omlx.log")
                with open(registro, "wb") as log:
                    proceso = subprocess.Popen(orden, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                                               cwd=base, env=entorno, start_new_session=True)
                vigia = causas_ajenas.Vigia(atado.atar(proceso), puerto, registro=registro)
                inicio = time.monotonic()
                while time.monotonic() - inicio < 120:
                    if (codigo := vigia.salida()) is not None:
                        return _terminado("oMLX", codigo, registro)
                    modelos = _json(f"http://127.0.0.1:{puerto}/v1/models", timeout=3) if vigia.atiende() else None
                    if isinstance(modelos, dict) and modelos.get("data") == []:
                        return "ok", f"oMLX {esperada} arranca en 127.0.0.1 sin modelo, con la caché KV en SSD de prueba"
                    time.sleep(1)
                return "aplazada", "oMLX no respondió en 120 s; se reintenta"
            finally:
                causas_ajenas.cerrar(proceso)
                claves_motor.borrar_token(puerto)

        return _con_puerto("oMLX", intento, "no hay puerto libre para la prueba de oMLX")
    finally:
        shutil.rmtree(base, ignore_errors=True)
        _quitar_si_vacio(rutas.OMLX_SMOKE)


def _sushi(binario: str, raiz_version: str) -> tuple[str, str]:
    """MOTOR-SUSHI: Sushi informa su versión, trae las opciones que usa el gestor y arranca en 127.0.0.1 sin modelo
    (`/v1/models` vacío). El HOME va a un sandbox de la biblioteca, así que `.sushi` nunca aparece bajo `~`; el aviso de
    versión queda apagado. No carga pesos ni toca la GPU."""
    from . import lanzador_sushi

    esperada = os.path.basename(raiz_version).removesuffix(".incoming")
    base = _temporal()
    try:
        env = lanzador_sushi.entorno_servidor(os.path.join(base, "home"))
        version = subprocess.run(
            [binario, "--version"],
            capture_output=True,
            text=True,
            timeout=120,
            env=env,
            cwd=base,
        )
        salida = version.stdout + version.stderr
        if version.returncode != 0 or not re.search(
            rf"(?<![0-9.]){re.escape(esperada)}(?![0-9.])", salida
        ):
            return (
                "fallo",
                f"sushi --version no informa {esperada}: {salida.strip()[-200:]}",
            )
        ayuda = subprocess.run(
            [binario, "--help"],
            capture_output=True,
            text=True,
            timeout=120,
            env=env,
            cwd=base,
        )
        faltan = [
            o
            for o in (
                "--no-update-check",
                "--ssd-budget-gb",
                "--model-dir",
                "--log-file",
            )
            if o not in ayuda.stdout + ayuda.stderr
        ]
        if ayuda.returncode != 0 or faltan:
            return "fallo", "sushi --help no trae lo que usa el gestor: " + (
                ", ".join(faltan) or "falla"
            )
        vacio = os.path.join(base, "modelos")
        os.makedirs(vacio, mode=0o700, exist_ok=True)

        def intento(puerto: int) -> tuple[str, str]:
            proceso = None
            try:
                orden = [
                    binario,
                    "serve",
                    "--model-dir",
                    vacio,
                    "--host",
                    lanzador_sushi.HOST_LOCAL,
                    "--port",
                    str(puerto),
                    "--no-update-check",
                    "--log-file",
                    "off",
                ]
                orden = claves_motor.proteger(orden, "sushi", env)
                registro = os.path.join(base, "sushi.log")
                with open(registro, "wb") as log:
                    proceso = subprocess.Popen(
                        orden,
                        stdin=subprocess.DEVNULL,
                        stdout=log,
                        stderr=subprocess.STDOUT,
                        cwd=base,
                        env=env,
                        start_new_session=True,
                    )
                vigia = causas_ajenas.Vigia(atado.atar(proceso), puerto, registro=registro)
                inicio = time.monotonic()
                while time.monotonic() < inicio + 120:
                    if (codigo := vigia.salida()) is not None:
                        return _terminado("Sushi", codigo, registro)
                    modelos = _json(
                        f"http://{lanzador_sushi.HOST_LOCAL}:{puerto}/v1/models", timeout=3
                    ) if vigia.atiende() else None
                    if isinstance(modelos, dict) and modelos.get("data") == []:
                        return "ok", (
                            f"Sushi {esperada} arranca en 127.0.0.1 sin modelo, con HOME {nombre_visible('en')} y sin "
                            "aviso de versión"
                        )
                    time.sleep(1)
                return "aplazada", "Sushi no respondió en 120 s; se reintenta"
            finally:
                causas_ajenas.cerrar(proceso)
                claves_motor.borrar_token(puerto)

        return _con_puerto("Sushi", intento, "no hay puerto libre para la prueba de Sushi")
    except (OSError, subprocess.TimeoutExpired, ValueError, MemoryError) as e:
        return causas_ajenas.resultado(f"Sushi no completó la prueba ({type(e).__name__})", error=e)
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _quitar_si_vacio(carpeta: str) -> None:
    """Retira la carpeta de sandbox de humo de motores si ya no tiene nada."""
    with contextlib.suppress(OSError):
        os.rmdir(carpeta)


def _llamacpp_prism(binario: str, raiz_version: str) -> tuple[str, str]:
    """El llama-server de PrismML es la versión del paquete, trae lo que usa el gestor (LoRA con escala, KV cuantizada,
    Flash Attention, clave por archivo, sin interfaz web ni /slots) y, con la fixture local Bonsai+LoRA, carga el modelo
    y devuelve texto. Sin fixture se aplaza: no se declara «ok» por arrancar."""
    env = {"PATH": "/usr/bin:/bin", "HOME": raiz_version, "TMPDIR": "/private/tmp"}
    try:
        v = subprocess.run([binario, "--version"], capture_output=True, text=True, timeout=60, env=env, cwd=raiz_version)
        h = subprocess.run([binario, "--help"], capture_output=True, text=True, timeout=60, env=env, cwd=raiz_version)
    except (OSError, subprocess.TimeoutExpired) as e:
        return causas_ajenas.resultado(f"no arranca ({type(e).__name__})", error=e)
    version = (v.stdout + v.stderr)
    m = re.search(r"build (\d+), commit ([0-9a-f]{7,})", version)
    if v.returncode != 0 or not m:
        return "fallo", f"--version no responde como llama.cpp: {version.strip()[-200:]}"
    faltan = [o for o in ("--lora-scaled", "--lora-init-without-apply", "--cache-type-k", "--flash-attn",
                          "--api-key-file", "--no-webui", "--no-slots", "--parallel") if o not in h.stdout + h.stderr]
    if faltan:
        return "fallo", "le faltan opciones que usa el gestor: " + ", ".join(faltan)
    fixture, fallo = _cargar_fixture(_fixture_de("llamacpp-prism", "prism-bonsai"))
    if fallo:
        return fallo
    lora = fixture.ruta_archivo("lora")
    if not lora or not os.path.isfile(lora):
        return "fallo", "la fixture «prism-bonsai» no declara el LoRA compatible (archivos_extra.lora)"
    base = _temporal()
    registro = os.path.join(base, "prism.log")
    try:
        def intento(puerto: int) -> tuple[str, str]:
            proceso = None
            try:
                clave_texto = secrets.token_urlsafe(32)
                clave = os.path.join(base, "api-key")
                with open(clave, "w", encoding="utf-8") as f:
                    f.write(clave_texto)
                os.chmod(clave, 0o600)
                orden = [binario, "-m", fixture.ruta_modelo(), "--host", "127.0.0.1", "--port", str(puerto),
                         "--no-webui", "--no-slots", "--parallel", "1", "--ctx-size", "512", "--api-key-file", clave,
                         "--lora-scaled", f"{lora}:0.8"]
                with open(registro, "wb") as log:
                    proceso = subprocess.Popen(orden, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT,
                                               cwd=base, env={**env, "TMPDIR": os.path.join(base, "tmp")},
                                               start_new_session=True)
                cabeceras = {"Authorization": f"Bearer {clave_texto}"}
                vigia = causas_ajenas.Vigia(atado.atar(proceso), puerto, registro=registro)
                inicio = time.monotonic()
                while time.monotonic() - inicio < 120:
                    if (codigo := vigia.salida()) is not None:
                        return _terminado("Prism", codigo, registro)
                    if vigia.atiende():
                        with contextlib.suppress(OSError, ValueError):
                            humo_salida.json_local(f"http://127.0.0.1:{puerto}/health", timeout=3, headers=cabeceras)
                            break
                    time.sleep(1)
                else:
                    return "aplazada", "Prism no respondió en 120 s; se reintenta"
                try:
                    props = humo_salida.json_local(f"http://127.0.0.1:{puerto}/props", timeout=3, headers=cabeceras)
                except (OSError, ValueError, urllib.error.URLError):
                    props = {}
                modelo_servido = str(props.get("model_path") or "")
                if modelo_servido and os.path.basename(modelo_servido) != os.path.basename(fixture.ruta_modelo()):
                    return "fallo", f"Prism cargó otro modelo: {os.path.basename(modelo_servido)}"
                with humo_salida.abrir_local(
                    f"http://127.0.0.1:{puerto}/completion",
                    data=json.dumps({"prompt": fixture.prompt, "n_predict": 8, "temperature": 0,
                                     "stream": False}).encode("utf-8"),
                    headers={"Content-Type": "application/json", **cabeceras}, timeout=180, method="POST",
                ) as respuesta:
                    datos = json.loads(respuesta.read().decode("utf-8"))
                texto = humo_salida.validar_texto(str(datos.get("content") or ""), min_bytes=1)
                return "ok", (f"llama-server de PrismML build {m.group(1)} (commit {m.group(2)}) carga la fixture Bonsai+LoRA "
                              f"({fixture.revision[:12]}) y devuelve {len(texto)} caracteres; sin red")
            finally:
                causas_ajenas.cerrar(proceso, 20)

        return _con_puerto("Prism", intento, "no hay puerto libre para la prueba de Prism")
    except humo_salida.ModeloDistinto as e:
        return "fallo", f"Prism respondió con otro modelo: {e}"
    except humo_salida.SalidaInvalida as e:
        return "fallo", f"Prism devolvió una salida no válida: {e}"
    except humo_salida.RedProhibida as e:
        return "fallo", f"Prism intentó salir a la red durante el humo: {e}"
    except (OSError, subprocess.TimeoutExpired, ValueError, urllib.error.URLError, MemoryError) as e:
        return causas_ajenas.resultado(f"Prism no completó la prueba ({type(e).__name__})", error=e, registro=registro)
    finally:
        shutil.rmtree(base, ignore_errors=True)


# Pruebas que no cargan modelo ni tocan la GPU: no esperan a que nadie deje de responder.
def _uzu(binario: str, raiz_version: str) -> tuple[str, str]:
    """`--version` coincide y, si ya hay un modelo dado de alta con uzu, la versión nueva tiene que cargarlo y
    generar: los checkpoints de Mirai van ligados a la herramienta de conversión de cada release."""
    import motores_prueba

    from . import comparativa_motores, lanzador_uzu

    esperada = os.path.basename(raiz_version).removesuffix(".incoming").removeprefix("v")
    try:
        r = subprocess.run(lanzador_uzu.encerrado(lanzador_uzu.entorno_servidor(), [binario, "--version"]),
                           capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired) as e:
        return causas_ajenas.resultado(f"uzu no completó la prueba ({type(e).__name__})", error=e)
    if r.returncode != 0 or not re.search(rf"(?<![0-9.]){re.escape(esperada)}(?![0-9.])", r.stdout + r.stderr):
        return "fallo", f"mirai --version no informa {esperada}"
    suyos = []
    for ident, entrada in comparativa_motores.catalogo().items():
        suya = (entrada.get("motores") or {}).get("uzu") or (entrada if entrada.get("motor") == "uzu" else None)
        if suya:
            suyos.append((ident, {**entrada, **suya}))
    if not suyos:
        return "ok", f"uzu {esperada} responde a --version; todavía no hay modelos suyos que probar"
    ident, spec = min(suyos, key=lambda par: par[1].get("pesos_gib") or 0)
    estado, detalle, _ = motores_prueba.probar_spec(
        {**spec, "binario": binario, "binario_forzado": binario}, ident, max_tokens=16, con_cargados=False
    )
    return estado, detalle


def _mtplx(binario: str, raiz_version: str) -> tuple[str, str]:
    """Humo de MTPLX 3 sin modelo: versión, ayuda pública y flags avanzados, sin red ni caché persistente."""
    from . import lanzador_mtplx

    esperada = os.path.basename(raiz_version).removesuffix(".incoming").removeprefix("v")
    if not re.fullmatch(r"\d+(?:\.\d+){1,3}(?:[-+][A-Za-z0-9.-]+)?", esperada):
        return "fallo", "la carpeta activa de MTPLX no contiene una versión válida"
    base = _temporal()
    try:
        env = entorno_motor(base)
        env = lanzador_mtplx.entorno_servidor(
            env, raiz_cache=os.path.join(base, "hf"), raiz_temporal=base
        )
        env.update({"HOME": os.path.join(base, "home"), "HF_HUB_OFFLINE": "1", "MTPLX_NO_COLOR": "1"})
        os.makedirs(env["HOME"], mode=0o700, exist_ok=True)
        ordenes = (
            ([binario, "--version"], "--version"),
            ([binario, "serve", "--help"], "serve --help"),
            ([binario, "help", "flags"], "help flags"),
        )
        for orden, etiqueta in ordenes:
            try:
                respuesta = subprocess.run(
                    orden,
                    capture_output=True,
                    text=True,
                    timeout=120,
                    env=env,
                    cwd=base,
                    stdin=subprocess.DEVNULL,
                )
            except (OSError, subprocess.SubprocessError) as error:
                return causas_ajenas.resultado(f"mtplx {etiqueta} no completó la prueba ({type(error).__name__})",
                                               error=error)
            salida = respuesta.stdout + "\n" + respuesta.stderr
            if respuesta.returncode != 0:
                return "fallo", f"mtplx {etiqueta} terminó con código {respuesta.returncode}"
            if etiqueta == "--version":
                if not re.search(rf"(?<![0-9.]){re.escape(esperada)}(?![0-9.])", salida):
                    return "fallo", f"mtplx --version no informa {esperada}"
                continue
            obligatorios = {
                "serve --help": (
                    "--model", "--host", "--port", "--context-window", "--kv-quant",
                    "--speculation", "--s-mode", "--fan-mode", "--ssd-session-cache", "--yes",
                ),
                "help flags": (
                    "--model-id", "--ssd-session-cache-dir", "--ssd-session-cache-max-size", "--no-stats-footer",
                ),
            }[etiqueta]
            faltan = [flag for flag in obligatorios if flag not in salida]
            if faltan:
                return "fallo", f"mtplx {etiqueta} no publica flags requeridos: {', '.join(faltan)}"
        return "ok", f"MTPLX {esperada} responde a --version y documenta serve; sin modelo ni red"
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _gguf_minimo(arquitectura: str) -> bytes:
    """Un GGUF sin tensores, con lo justo para que un motor lea su arquitectura y su tokenizador."""
    def texto(valor: str) -> bytes:
        datos = valor.encode("utf-8")
        return struct.pack("<Q", len(datos)) + datos

    def lista(clave: str, tipo: int, valores: list) -> bytes:
        cuerpo = b"".join(texto(v) if tipo == 8 else struct.pack("<i", v) for v in valores)
        return texto(clave) + struct.pack("<IIQ", 9, tipo, len(valores)) + cuerpo

    # El alfabeto de bytes de GPT-2: los imprimibles son ellos mismos y el resto va detrás del 255.
    visibles = [*range(33, 127), *range(161, 173), *range(174, 256)]
    ocultos = iter(range(256, 512))
    alfabeto = [chr(b) if b in visibles else chr(next(ocultos)) for b in range(256)]
    campos = [texto(clave) + struct.pack("<I", 8) + texto(valor) for clave, valor in (
        ("general.architecture", arquitectura), ("tokenizer.ggml.model", "gpt2"), ("tokenizer.ggml.pre", "inkling2"),
        ("tokenizer.chat_template", "{{ messages[0].content }}"))]
    campos += [lista("tokenizer.ggml.tokens", 8, [*alfabeto, "<|endoftext|>"]),
               lista("tokenizer.ggml.merges", 8, ["a b"]), lista("tokenizer.ggml.token_type", 5, [1] * 256 + [3]),
               texto("tokenizer.ggml.eos_token_id") + struct.pack("<II", 4, 256)]
    return b"GGUF" + struct.pack("<IQQ", 3, 0, len(campos)) + b"".join(campos) + b"\0" * 64


def _atomic(binario: str, raiz_version: str) -> tuple[str, str]:
    """La estable de Atomic reconoce la arquitectura de sus modelos, lee su tokenizador y su servidor arranca. Con un
    modelo de la persona la compara después `paridad_motores`, frente a la versión que ya tenga."""
    from . import lanzador_atomic

    arquitectura = "inkling2_loop"
    base = _temporal()
    try:
        entorno = lanzador_atomic.entorno_servidor(os.path.join(base, "sesion"))
        opciones = {"capture_output": True, "text": True, "timeout": 120, "env": entorno, "cwd": base,
                    "stdin": subprocess.DEVNULL}
        pesos = os.path.join(base, "minimo.gguf")
        with open(pesos, "wb") as f:
            f.write(_gguf_minimo(arquitectura))
        # Sin tensores no puede cargarlo: si conoce la arquitectura, pide el primero de sus parámetros.
        motor = subprocess.run([binario, "--model", pesos, "--serve"], **opciones)
        if f"{arquitectura}." not in motor.stdout + motor.stderr:
            return "fallo", f"Atomic no reconoce {arquitectura}: {(motor.stderr or motor.stdout).strip()[-200:]}"
        servidor, _ = lanzador_atomic.preparar(binario, pesos, "minimo", 4096, os.path.join(base, "servir"), entorno)
        ayuda = subprocess.run([*servidor[:3], "--help"], **opciones)
        if ayuda.returncode != 0 or "--offline" not in ayuda.stdout:
            return "fallo", f"el servidor de Atomic no arranca: {(ayuda.stderr or ayuda.stdout).strip()[-200:]}"
        return "ok", (f"Atomic {os.path.basename(raiz_version).removesuffix('.incoming')} reconoce {arquitectura}, lee "
                      "su tokenizador y su servidor arranca; sin modelo ni red")
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as e:
        return "fallo", f"Atomic no completó la prueba ({e})"[:300]
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _mlx_minimo(carpeta: str) -> None:
    """Un Llama de una capa con pesos al azar (unos 60 KB): lo justo para que un motor de MLX lo cargue y genere."""
    ancho, interior, vocabulario = 32, 64, 64
    capa = "model.layers.0."
    formas = {"model.embed_tokens.weight": (vocabulario, ancho), "model.norm.weight": (ancho,),
              "lm_head.weight": (vocabulario, ancho),
              **{f"{capa}self_attn.{p}_proj.weight": (ancho, ancho) for p in "qkvo"},
              f"{capa}mlp.gate_proj.weight": (interior, ancho), f"{capa}mlp.up_proj.weight": (interior, ancho),
              f"{capa}mlp.down_proj.weight": (ancho, interior), f"{capa}input_layernorm.weight": (ancho,),
              f"{capa}post_attention_layernorm.weight": (ancho,)}
    azar, datos, cabecera = random.Random(1), bytearray(), {"__metadata__": {"format": "mlx"}}
    especiales = ["<unk>", "<s>", "</s>"]
    for nombre, forma in formas.items():
        valores = [azar.uniform(-0.1, 0.1) for _ in range(math.prod(forma))]
        if nombre == "lm_head.weight":   # nunca elige un token especial: la respuesta siempre trae texto
            valores[:len(especiales) * ancho] = [0.0] * (len(especiales) * ancho)
        inicio = len(datos)
        datos += struct.pack(f"<{len(valores)}f", *valores)
        cabecera[nombre] = {"dtype": "F32", "shape": list(forma), "data_offsets": [inicio, len(datos)]}
    indice = json.dumps(cabecera).encode("utf-8")
    with open(os.path.join(carpeta, "model.safetensors"), "wb") as f:
        f.write(struct.pack("<Q", len(indice)) + indice + datos)
    palabras = {**{t: i for i, t in enumerate(especiales)},
                **{f"p{i}": i for i in range(len(especiales), vocabulario)}}
    for archivo, contenido in {
        "config.json": {
            "model_type": "llama", "architectures": ["LlamaForCausalLM"], "hidden_size": ancho, "num_hidden_layers": 1,
            "intermediate_size": interior, "num_attention_heads": 2, "num_key_value_heads": 2, "rms_norm_eps": 1e-5,
            "vocab_size": vocabulario, "max_position_embeddings": 512, "rope_theta": 10000.0,
            "tie_word_embeddings": False, "bos_token_id": 1, "eos_token_id": 2, "torch_dtype": "float32"},
        "tokenizer.json": {
            "version": "1.0", "truncation": None, "padding": None, "normalizer": None, "post_processor": None,
            "decoder": None, "pre_tokenizer": {"type": "Whitespace"},
            "added_tokens": [{"id": i, "content": t, "single_word": False, "lstrip": False, "rstrip": False,
                              "normalized": False, "special": True} for i, t in enumerate(especiales)],
            "model": {"type": "WordLevel", "vocab": palabras, "unk_token": "<unk>"}},
        "tokenizer_config.json": {
            "tokenizer_class": "PreTrainedTokenizerFast", "bos_token": "<s>", "eos_token": "</s>",
            "unk_token": "<unk>", "chat_template": "{% for m in messages %}{{ m.content }} {% endfor %}"},
    }.items():
        with open(os.path.join(carpeta, archivo), "w", encoding="utf-8") as f:
            json.dump(contenido, f)


def _vllm_mlx(binario: str, raiz_version: str) -> tuple[str, str]:
    """vllm-mlx informa su versión, carga un modelo mínimo como en producción, da por buena su salud, responde y no
    copia la petición a su registro."""
    from . import lanzador_vllm_mlx as lz

    esperada = os.path.basename(raiz_version).removesuffix(".incoming")
    modelo, prompt = "minimo", "p7 p8 peticionprivada"
    base = _temporal()

    def lista(puerto: int) -> bool:
        salud = _json(f"http://127.0.0.1:{puerto}/health", timeout=3)
        return isinstance(salud, dict) and salud.get("status") == "healthy" and salud.get("model_loaded") is True

    try:
        env = lz.entorno_servidor(os.path.join(base, "sesion"))
        version = subprocess.run(
            [binario, "-I", "-c", "from importlib.metadata import version; print(version('vllm-mlx'))"],
            capture_output=True, text=True, timeout=120, env=env, cwd=rutas.cwd_seguro())
        if version.stdout.strip() != esperada:
            return "fallo", f"vllm-mlx no es la {esperada}: {(version.stdout + version.stderr).strip()[-200:]}"
        pesos = os.path.join(base, modelo)
        os.makedirs(pesos)
        _mlx_minimo(pesos)

        def intento(puerto: int) -> tuple[str, str]:
            fallo, texto = _turno_de_chat(lz.MOTOR, lz.NOMBRE, lz.orden(binario, pesos, modelo, puerto), env, base,
                                          puerto, modelo, prompt, lista)
            if fallo:
                return fallo
            with open(os.path.join(base, "servidor.log"), encoding="utf-8", errors="replace") as f:
                if prompt.split()[-1] in f.read():
                    return "fallo", "vllm-mlx copia las peticiones a su registro"
            return "ok", (f"vllm-mlx {esperada} carga un modelo mínimo en 127.0.0.1, está sano y responde {len(texto)} "
                          "caracteres; sin descargas y sin copiar la petición a su registro")

        return _con_puerto("vllm-mlx", intento, "no hay puerto libre para la prueba de vllm-mlx")
    except (OSError, subprocess.TimeoutExpired, MemoryError) as e:
        return causas_ajenas.resultado(f"vllm-mlx no completó la prueba ({type(e).__name__})", error=e)
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _llamacpp_sherry(binario: str, raiz_version: str) -> tuple[str, str]:
    """El llama-server oficial arranca con la `libmtmd` que lleva Brida, es la versión para la que se compiló y admite lo que usa
    la conversación. Sin modelo: si la biblioteca no casara con el motor, no llegaría a decir su versión."""
    from . import sherry_conversacion
    propia = os.path.join(sherry_conversacion.biblioteca(), "libmtmd.1.dylib")
    if not os.path.isfile(propia):
        return "fallo", "a esta copia de Brida le falta la biblioteca con que SherryOmni oye"
    env = {"PATH": "/usr/bin:/bin", "HOME": raiz_version, "TMPDIR": "/private/tmp", "DYLD_PRINT_LIBRARIES": "1",
           "DYLD_LIBRARY_PATH": sherry_conversacion.biblioteca()}
    try:
        v = subprocess.run([binario, "--version"], capture_output=True, text=True, timeout=60, env=env, cwd=raiz_version)
        h = subprocess.run([binario, "--help"], capture_output=True, text=True, timeout=60, env=env, cwd=raiz_version)
    except (OSError, subprocess.TimeoutExpired) as e:
        return causas_ajenas.resultado(f"no arranca ({type(e).__name__})", error=e)
    esperada = motores.registro()["llamacpp-sherry"]["biblioteca"]["version"].removeprefix("b")
    dicho = v.stdout + v.stderr
    if v.returncode != 0 or f"build {esperada}," not in dicho:
        return "fallo", f"llama.cpp no arranca con la biblioteca de SherryOmni: {dicho.strip()[-200:]}"
    if os.path.realpath(propia) not in dicho and propia not in dicho:
        return "fallo", "llama.cpp no ha cargado la biblioteca de SherryOmni"
    faltan = [o for o in ("--mmproj", "--lora", "--override-kv", "--spec-type", "--chat-template-file", "--offline")
              if o not in h.stdout + h.stderr]
    if faltan:
        return "fallo", "le faltan opciones que usa el gestor: " + ", ".join(faltan)
    return "ok", f"llama.cpp b{esperada} arranca con la biblioteca de SherryOmni; sin modelo"


def _sculta(binario: str, raiz_version: str) -> tuple[str, str]:
    """Compila un objeto de verdad y comprueba las respuestas de las que depende «Construir con piezas»: cambia a menudo, y una
    versión que las cambie no se activa."""
    from . import taller_sculta
    base = _temporal()
    try:
        return "ok", taller_sculta.comprobar(binario, base)
    except taller_sculta.FalloTaller as e:
        return "fallo", str(e)[:300]
    finally:
        shutil.rmtree(base, ignore_errors=True)


def _llama_blood(binario: str, _raiz_version: str) -> tuple[str, str]:
    """llama.blood abre la GPU y compila sus núcleos de Metal, en su recinto. No carga ningún modelo."""
    from . import motores_compilacion

    base = _temporal()
    try:
        r = motores_compilacion.ejecutar_encerrado(binario, ["selfcheck"], base)
    except (OSError, subprocess.TimeoutExpired, MemoryError) as e:
        return causas_ajenas.resultado(f"llama.blood no completó la prueba ({type(e).__name__})", error=e)
    finally:
        shutil.rmtree(base, ignore_errors=True)
    if r.returncode != 0 or "shaders ok" not in r.stderr:
        return "fallo", f"llama.blood no pasa su selfcheck: {(r.stderr or r.stdout).strip()[-300:]}"
    return "ok", "llama.blood compila sus núcleos de Metal y abre la GPU; sin modelo y sin red"


SIN_MODELO = {
    "llamacpp-sherry": _llamacpp_sherry,
    "atomic": _atomic,
    "vllm-mlx": _vllm_mlx,
    "acestep": _acestep,
    "acemusic": _acemusic,
    "mtplx": _mtplx,
    "omlx": _omlx,
    "sushi": _sushi,
    "sculta": _sculta,
    "llama-blood": _llama_blood,
}


def _magenta_rt(binario: str, raiz_version: str) -> tuple[str, str]:
    """Comprueba que el entorno de magenta-rt quedó instalable y que MLX de verdad importa (sin pesos ni red): el humo
    prueba el extra mlx, no solo el CLI (que no importa MLX al arrancar). La inferencia y el tiempo real quedan
    pendientes de medición real."""
    base = _temporal()
    python = os.path.join(os.path.dirname(binario or ""), "python")
    try:
        env = {**entorno_motor(base), **motores.entorno_aislado(os.path.join(base, "aislado")), "HF_HUB_OFFLINE": "1"}
        r = subprocess.run([python, "-I", "-c", "from magenta_rt.mlx.system import MagentaRTSystemA2AMlxfn"],
                           capture_output=True, text=True, timeout=300, env=env, cwd=rutas.cwd_seguro())
        if r.returncode != 0:
            return "fallo", f"mlx no importa en el entorno de magenta-rt: {(r.stderr or r.stdout).strip()[-300:]}"
        return "ok", "Magenta RealTime: el entorno importa magenta_rt.mlx (MLX); los pesos se bajan por la lista cerrada"
    finally:
        shutil.rmtree(base, ignore_errors=True)


def probar(ident: str, binario: str) -> tuple[str, str]:
    """(estado, detalle) del humo de `ident`. Lo que no es culpa del motor (puerto, memoria, disco o red) se aplaza; un
    error del almacenamiento, que tampoco dice nada de la versión, se lanza."""
    try:
        estado, detalle = _probar(ident, binario)
    except (MemoryError, OSError) as error:
        if not causas_ajenas.en_error(error):
            raise
        return causas_ajenas.resultado(f"{ident} no completó la prueba ({type(error).__name__})", error=error)
    return causas_ajenas.resultado(detalle) if estado == "fallo" else (estado, detalle)


def _probar(ident: str, binario: str) -> tuple[str, str]:
    """(estado, detalle) con estado ok, fallo o aplazada. `binario` es el ejecutable del motor dentro de su versión
    (la etapa `.incoming` durante una instalación)."""
    if (motores.registro().get(ident) or {}).get("descriptor"):   # integrado: se prueba como al integrarlo
        from . import motores_genericos
        return motores_genericos.probar_instalado(ident, binario)   # ya coge su propio turno
    import motores_prueba

    if (motores.registro().get(ident) or {}).get("humo") == "uzu":
        return _uzu(binario, os.path.dirname(binario))  # fuera del turno: su prueba con modelo ya lo toma

    @motores_prueba._con_turno(2)
    def _y_su_oficio():
        estado, detalle = _dentro()
        relativo = (motores.registro().get(ident) or {}).get("binario") or ""
        if estado != "ok" or not binario.endswith("/" + relativo):
            return estado, detalle
        return prueba_oficio.completar(ident, binario, binario[: -len(relativo) - 1], detalle)

    def _dentro():
        m0 = motores.registro().get(ident) or {}
        if m0.get("humo") in SIN_MODELO:
            raiz0 = binario[: -len(m0.get("binario") or "")].rstrip("/") if m0.get("binario") and \
                binario.endswith(m0["binario"]) else None
            if not raiz0 or not os.path.isdir(raiz0):
                return "fallo", "no encuentro la carpeta de la versión del motor"
            return SIN_MODELO[m0["humo"]](binario, raiz0)
        sitio, motivo = _hay_sitio()
        if not sitio:
            return "aplazada", motivo
        m = motores.registro().get(ident) or {}
        raiz = binario[: -len(m.get("binario") or "")].rstrip("/") if m.get("binario") and binario.endswith(m["binario"]) else None
        if not raiz or not os.path.isdir(raiz):
            return "fallo", "no encuentro la carpeta de la versión del motor"
        if m.get("humo") == "comfyui":
            return _comfyui(binario, raiz)
        if m.get("humo") == "ollama":
            return _ollama(binario, raiz)
        if m.get("humo") == "mflux":
            return _mflux(binario, raiz)
        if m.get("humo") == "mlx-audio":
            return _mlx_audio(binario, raiz)
        if m.get("humo") == "mlx-vlm":
            return _mlx_vlm(binario, raiz)
        if m.get("humo") == "rapid-mlx":
            return _rapid_mlx(binario, raiz)
        if m.get("humo") == "seed-vc":
            return _seed_vc(binario, raiz)
        if m.get("humo") == "llamacpp-prism":
            return _llamacpp_prism(binario, raiz)
        if m.get("humo") == "idol-sdk":
            return _idol(binario, raiz)
        if m.get("humo") == "transformers":
            return _transformers(binario)
        if m.get("humo") == "trellis-silicon":
            return _trellis(binario, raiz)
        if m.get("humo") == "haru-mlx":
            return _haru(binario, raiz)
        if m.get("humo") == "parakeet-mlx":
            return _parakeet(binario, raiz)
        if m.get("humo") == "magenta-rt":
            return _magenta_rt(binario, raiz)
        return "fallo", f"{ident} no tiene prueba de motor"
    try:
        # La fase de humo también fija sus cachés en la carpeta del motor (nada de ~/.cache ni ~/Library/Caches).
        with motores.fase_motor(ident):
            return _y_su_oficio()
    except motores.SinMotor as e:
        return "aplazada", str(e)
    except humo_salida.RedProhibida as e:
        return "fallo", f"el humo intentó salir a la red: {e}"


# ── Aplazamientos del humo ───────────────────────────────────────────────────────────────────── El humo de un
# motor «sin modelo» (oMLX, llama.cpp de PrismML) corre en un puerto de prueba, con su sandbox y sin tocar a ningún
# servidor vivo (Hy4, Inkling…): solo se aplaza por el turno global (otra prueba o una carga real de
# mcode-servidor), por falta de puerto en el bloque de pruebas o por no responder a tiempo. Son bloqueos pasajeros:
# la pasada espera en el sitio (sin reinstalar) y, si aun así no hay turno, lo anota con su antigüedad en vez de
# repetirlo en silencio cada hora.
ESPERA_HUMO_S = 600
REINTENTO_HUMO_S = 30
TOPE_APLAZAMIENTO_H = 6   # el mismo que `espera_maxima_con_harness_abierto_h` de la política, si no se puede leer


def probar_con_espera(ident: str, binario: str, *, espera_s: float = ESPERA_HUMO_S, dormir=time.sleep,
                      reloj=time.monotonic, prueba=None) -> tuple[str, str]:
    """`probar`, pero mientras responda «aplazada» reintenta cada `REINTENTO_HUMO_S` hasta `espera_s`. Un «ok» o un
    «fallo» salen al instante. Nunca apaga ni desplaza a nadie: solo espera su turno."""
    prueba = prueba or probar
    limite = reloj() + espera_s
    while True:
        estado, detalle = prueba(ident, binario)
        if estado != "aplazada" or reloj() >= limite:
            return estado, detalle
        dormir(REINTENTO_HUMO_S)


def tope_aplazamiento_h(ruta: str | None = None) -> float:
    """Horas que se tolera un humo aplazado antes de avisar: `espera_maxima_con_harness_abierto_h` de la política de
    actualizaciones del usuario (`~/.config/harnesses/actualizaciones.json`), o `TOPE_APLAZAMIENTO_H`."""
    ruta = ruta or os.path.join(os.path.expanduser("~"), ".config", "harnesses", "actualizaciones.json")
    try:
        with open(ruta, encoding="utf-8") as f:
            valor = float(json.load(f)["espera_maxima_con_harness_abierto_h"])
        return valor if valor > 0 else float(TOPE_APLAZAMIENTO_H)
    except (OSError, ValueError, KeyError, TypeError):
        return float(TOPE_APLAZAMIENTO_H)


def anotar_aplazamiento(ident: str, version: str, motivo: str, *, ahora: float | None = None,
                        estado: dict | None = None, tope_h: float | None = None) -> dict:
    """Anota (en el estado del motor, sin archivos nuevos) desde cuándo se aplaza la prueba de `version` y cuántas
    pasadas lleva. Devuelve {desde, horas, pasadas, avisar}: `avisar` cuando supera el tope de la política. La versión
    sigue sin promoverse y la instalada sigue funcionando: aplazar nunca la marca como mala."""
    import motores_prueba
    ahora = time.time() if ahora is None else ahora
    if estado is None:
        try:
            with open(motores_prueba.ESTADO, encoding="utf-8") as f:
                estado = (json.load(f) or {}).get(ident) or {}
        except (OSError, ValueError, AttributeError):
            estado = {}
    mismo = estado.get("aplazada_version") == version and isinstance(estado.get("aplazada_desde"), (int, float))
    desde = float(estado["aplazada_desde"]) if mismo else ahora
    pasadas = int(estado.get("aplazadas") or 0) + 1 if mismo else 1
    horas = max(0.0, (ahora - desde) / 3600)
    tope = tope_aplazamiento_h() if tope_h is None else tope_h
    avisar = horas >= tope
    texto = f"{version}: humo aplazado ({motivo})"[:160] + (f"; lleva {horas:.0f} h y {pasadas} pasadas" if avisar else "")
    motores_prueba.anotar_estado(ident, resultado=texto, suceso=f"{version}: humo aplazado", aplazada_version=version, aplazada_desde=desde, aplazadas=pasadas)
    return {"desde": desde, "horas": horas, "pasadas": pasadas, "avisar": avisar}


def limpiar_aplazamiento(ident: str) -> None:
    import motores_prueba
    motores_prueba.anotar_estado(ident, aplazada_version=None, aplazada_desde=None, aplazadas=0)
