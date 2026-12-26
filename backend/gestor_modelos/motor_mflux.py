"""MFLUX: LoRAs nativas, ControlNet y la aceleración opcional qlip-mlx.

Lo que decide este módulo, siempre con el MFLUX instalado de verdad:

- **Pila de LoRA** (`pila_lora`, `honra`): qué órdenes de MFLUX honran `--lora`, según `mflux-capabilities`
  (la herramienta del propio motor), con el resultado en disco ligado al binario y a la versión instalada.
  `generar-recursos` publica con ello `motores.mflux.aplica_lora` y el motivo (`pila_lora`).
- **Compatibilidad de una LoRA** (`lora_compatible`): por la cabecera de su `.safetensors`. MFLUX aplica LoRA
  y LoKr al transformador; no aplica DoRA.
- **ControlNet Canny** (`controlnet_estado`, `argumentos_controlnet`): los pesos que usa el motor
  (`InstantX/FLUX.1-dev-Controlnet-Canny`, revisión fijada por MFLUX). Si no están en la caché de HF del
  almacenamiento, se dice cómo conseguirlos y no se lanza nada.
- **qlip-mlx** (`qlip_estado`, `qlip_fijar`, `orden_qlip`): interruptor opt-in, apagado por defecto, con
  versión y commit fijados. `disponible` se decide importando el paquete en el entorno de MFLUX y llamando a
  `is_available()` (Apple M5 o posterior, macOS 26 o posterior); el pin de MLX se informa, no bloquea.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import time

from . import bibliotecas, rutas, util
from .almacenamiento_config import nombre_visible

VERSION_CONTRATO = 1
ORDEN_POR_DEFECTO = "mflux-generate"
ORDEN_LORA = "--lora"
ORDEN_MFLUX = re.compile(r"mflux-generate[a-z0-9-]*\Z")
ARCHIVO_CAPACIDADES = "mflux-capacidades.json"
SONDA_TIMEOUT_S = 120
# Un fallo de la sonda se recuerda solo este tiempo: un fallo pasajero no debe quedarse pegado.
CAPACIDADES_FALLO_TTL_S = 300
# ControlNet Canny de FLUX.1-dev: el repo y la revisión que el propio MFLUX fija (model_revisions.py).
REPO_CONTROLNET = "InstantX/FLUX.1-dev-Controlnet-Canny"
REVISION_CONTROLNET = "e7cee4b2afa335bf8f913f2b044764b1a1b01881"
OPCIONES_CONTROLNET = ("--controlnet-image-path", "--controlnet-strength")
# qlip-mlx: paquete, versión y commit fijados (no está en PyPI; se instala desde el repositorio).
QLIP = {
    "paquete": "qlip-mlx",
    "version": "0.1.0",
    "repo": "TheStageAI/qlip-mlx",
    "commit": "142d28635aa65c57e6ee4168500f31033ee8a97a",
    "licencia": "MIT",
    "mlx": ">=0.31,<0.32",
    "nanobind": "2.12.0",
    "requisitos": "Apple M5 o posterior, macOS 26 o posterior (Metal 4) y Python 3.12 o posterior",
}
ARCHIVO_QLIP = "mflux-qlip.json"
ACCION_QLIP = "mflux_qlip.activar"
QLIP_SONDA_TTL_S = 600
LANZADOR_QLIP = os.path.join(os.path.dirname(os.path.abspath(__file__)), "mflux_qlip_lanzador.py")

_RE_LORA = re.compile(r"(lora_(a|b|up|down)|\.lora\.|lora_unet|lora_te|lokr_)", re.I)
_RE_DORA = re.compile(r"(lora_magnitude_vector|dora_scale)", re.I)


# ── Capacidades reales del motor ─────────────────────────────────────────────────────────────────────────────────
def _binario_mflux() -> str | None:
    from . import motores
    return motores.binario("mflux")


def _binario_capacidades() -> str | None:
    base = _binario_mflux()
    if not base:
        return None
    ruta = os.path.join(os.path.dirname(base), "mflux-capabilities")
    return ruta if os.path.isfile(ruta) and rutas.permiso_ruta(ruta, os.X_OK, archivo=True) == rutas.SI else None


def _entorno_sonda() -> dict:
    """Entorno mínimo de una sonda: sin credenciales ni red de HF y con HOME, caché y temporales en la carpeta de estado
    (importar MFLUX crea la caché de fuentes de matplotlib y un temporal de torch)."""
    base = rutas.estado("mflux-sonda")
    entorno = {"PATH": rutas.PATH_COMPLETO, "LANG": "es_ES.UTF-8", "HF_HUB_OFFLINE": "1",
               "HF_HUB_DISABLE_TELEMETRY": "1", "PYTHONDONTWRITEBYTECODE": "1"}
    for clave, sub in (("HOME", "home"), ("TMPDIR", "tmp"), ("MPLCONFIGDIR", "matplotlib")):
        entorno[clave] = os.path.join(base, sub)
        os.makedirs(entorno[clave], mode=0o700, exist_ok=True)
    return entorno


def _identidad(binario: str) -> str:
    from . import motores
    st = os.stat(binario)
    return f"{os.path.realpath(binario)}|{st.st_size}|{int(st.st_mtime)}|{motores.version_instalada('mflux') or ''}"


def _sondar(binario: str) -> dict:
    """Lo que `mflux-capabilities` dice de todas las órdenes del MFLUX instalado."""
    base = {"estado": "sin_verificar", "version": None, "ordenes": {}, "motivo": None}
    try:
        entorno = _entorno_sonda()
    except OSError as e:
        return {**base, "motivo": f"no hay sitio para la sonda {nombre_visible('en')} ({type(e).__name__})"}
    try:
        r = subprocess.run([binario, "--format", "json"], capture_output=True, text=True, timeout=SONDA_TIMEOUT_S,
                           env=entorno, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return {**base, "motivo": f"mflux-capabilities no respondió en {SONDA_TIMEOUT_S} s"}
    except OSError as e:
        return {**base, "motivo": f"no se pudo ejecutar mflux-capabilities ({type(e).__name__})"}
    if r.returncode != 0:
        return {**base, "motivo": f"mflux-capabilities salió con {r.returncode}"}
    try:
        datos = json.loads(r.stdout)
        ordenes = {str(c["command"]): {"modulo": c.get("module"), "cobertura": c.get("coverage"),
                                       "opciones": {str(o["flag"]): str(o["status"])
                                                    for o in c.get("options") or []
                                                    if isinstance(o, dict) and o.get("flag")}}
                   for c in datos["commands"] if isinstance(c, dict) and c.get("command")}
    except (ValueError, KeyError, TypeError):
        return {**base, "motivo": "mflux-capabilities devolvió algo que no se entiende"}
    if not ordenes:
        return {**base, "motivo": "mflux-capabilities no declaró ninguna orden"}
    return {"estado": "verificada", "version": datos.get("mflux_version"), "ordenes": ordenes, "motivo": None}


def _ficha_valida(ficha) -> bool:
    """¿La ficha de la caché tiene la forma que escribe este módulo? Lo demás no se usa: se vuelve a preguntar."""
    return (isinstance(ficha, dict) and ficha.get("estado") in ("verificada", "sin_verificar")
            and isinstance(ficha.get("ordenes"), dict))


def _ficha_vigente(ficha: dict) -> bool:
    """Una respuesta verificada vale mientras el binario no cambie; un fallo se recuerda 5 minutos."""
    if ficha.get("estado") == "verificada":
        return True
    try:
        return util.reciente(ficha.get("ts"), CAPACIDADES_FALLO_TTL_S)
    except (TypeError, ValueError, OverflowError):
        return False   # una marca de tiempo que no es un número no vale


def capacidades(orden: str = ORDEN_POR_DEFECTO, *, refrescar: bool = False) -> dict:
    """Lo que el MFLUX instalado honra en una orden: `{orden, estado, version, modulo, opciones, motivo}`.

    `estado` es «verificada» (mflux-capabilities respondió) o «sin_verificar» (no se pudo preguntar). La
    respuesta se guarda en disco ligada al binario y a la versión instalada: mientras no cambien, no se vuelve
    a ejecutar (importar MFLUX tarda varios segundos). Un fallo se recuerda solo 5 minutos, para que un fallo
    pasajero (la sonda tardó demasiado, el disco lleno) no se quede pegado hasta que cambie el motor.
    """
    if not ORDEN_MFLUX.fullmatch(orden):
        raise ValueError(f"orden de MFLUX no válida: {orden}")
    sin = {"orden": orden, "estado": "sin_verificar", "version": None, "modulo": None, "opciones": {}, "motivo": None}
    binario = _binario_capacidades()
    if not binario:
        return {**sin, "motivo": "mflux-capabilities no está junto al binario de MFLUX"}
    ruta = rutas.estado(ARCHIVO_CAPACIDADES)
    cache = util.leer_json(ruta, {})
    if not isinstance(cache, dict):
        cache = {}
    clave = _identidad(binario)
    ficha = cache.get(clave) if not refrescar else None
    if not _ficha_valida(ficha) or not _ficha_vigente(ficha):
        ficha = {**_sondar(binario), "ts": time.time()}
        try:
            util.guardar_json(ruta, {clave: {**ficha, "fecha": time.strftime("%F %T")}})   # una versión por archivo
        except OSError:
            pass   # sin caché en disco se vuelve a preguntar; la respuesta sigue siendo válida
    if ficha["estado"] != "verificada":
        return {**sin, "motivo": ficha.get("motivo")}
    datos = ficha["ordenes"].get(orden)
    if datos is None:
        return {"orden": orden, "estado": "verificada", "version": ficha.get("version"), "modulo": None,
                "opciones": {}, "motivo": "esa orden no existe en el MFLUX instalado"}
    return {"orden": orden, "estado": "verificada", "version": ficha.get("version"), "modulo": datos.get("modulo"),
            "opciones": datos.get("opciones") or {}, "motivo": None}


def honra(orden: str, opcion: str, *, refrescar: bool = False) -> bool | None:
    """¿La orden honra la opción? True o False; None si no se pudo comprobar (MFLUX ausente o sonda fallida)."""
    cap = capacidades(orden, refrescar=refrescar)
    if cap["estado"] != "verificada":
        return None
    return cap["opciones"].get(opcion) == "honored"


def pila_lora(plantillas) -> dict:
    """La pila de LoRA de MFLUX según sus plantillas: qué órdenes aplican LoRA y con qué certeza.

    `aplica_lora` es True cuando alguna orden con LoRA honra `--lora` o cuando no se ha podido comprobar
    (el motor no está o la sonda falló: `estado` «sin_verificar» lo dice); es False solo cuando se ha comprobado
    que ninguna lo honra. Cada generación con LoRA vuelve a comprobarlo antes de lanzar nada.
    """
    por_orden: dict[str, list[str]] = {}
    for p in plantillas:
        if p.get("motor") == "mflux" and p.get("admite_loras"):
            por_orden.setdefault(p.get("binario") or ORDEN_POR_DEFECTO, []).append(f"{p['id']}@v{p['version']}")
    if not por_orden:
        return {"aplica_lora": False, "estado": "sin_plantillas", "ordenes": {}, "version": None,
                "motivo": "ninguna plantilla de MFLUX declara LoRA"}
    ordenes, version, compatibles, sin_verificar, motivos = {}, None, 0, 0, []
    for orden in sorted(por_orden):
        cap = capacidades(orden)
        if cap["estado"] == "verificada":
            honra_lora = cap["opciones"].get(ORDEN_LORA) == "honored"
            compatibles += int(honra_lora)
            version = version or cap.get("version")
            ordenes[orden] = {"estado": "verificada", "honra": honra_lora,
                              "plantillas": sorted(por_orden[orden]), "motivo": cap.get("motivo")}
        else:
            sin_verificar += 1
            motivos.append(cap.get("motivo") or "sin comprobar")
            ordenes[orden] = {"estado": "sin_verificar", "honra": None, "plantillas": sorted(por_orden[orden]),
                              "motivo": cap.get("motivo")}
    if compatibles:
        estado, motivo = "verificada", None
    elif not sin_verificar:
        estado, motivo = "incompatible", "ninguna orden de MFLUX con LoRA honra --lora"
    else:
        estado, motivo = "sin_verificar", "; ".join(dict.fromkeys(motivos))
    return {"aplica_lora": estado != "incompatible", "estado": estado, "ordenes": ordenes, "version": version,
            "motivo": motivo}


# ── LoRAs ───────────────────────────────────────────────────────────────────────────────────────────────────────
def lora_compatible(ruta: str) -> tuple[bool, str]:
    """(compatible, motivo) de una LoRA para MFLUX, por la cabecera de su archivo.

    MFLUX aplica al transformador LoRA y LoKr en los formatos kohya, ComfyUI, diffusers y PEFT; no aplica DoRA
    (`lora_magnitude_vector` / `dora_scale`). Solo se lee la cabecera: no se descarga ni se recorre el archivo.
    """
    if not ruta.lower().endswith(".safetensors"):
        return False, "MFLUX solo aplica LoRA en archivos .safetensors"
    try:
        from . import identificar
        cabecera = identificar.cabecera_safetensors(ruta) or {}
    except Exception:   # noqa: BLE001 — un archivo ajeno o truncado no debe tumbar la validación
        cabecera = {}
    if not cabecera:
        return False, "no se pudo leer la cabecera del .safetensors"
    claves = [k for k in cabecera if k != "__metadata__"]
    if any(_RE_DORA.search(k) for k in claves):
        return False, "es una LoRA DoRA y MFLUX no la aplica"
    if not any(_RE_LORA.search(k) for k in claves):
        return False, "el archivo no contiene tensores de LoRA"
    return True, "LoRA compatible con MFLUX"


# ── ControlNet ──────────────────────────────────────────────────────────────────────────────────────────────────
def _sha(ruta: str) -> str:
    h = hashlib.sha256()
    with open(ruta, "rb") as f:
        while bloque := f.read(1 << 22):
            h.update(bloque)
    return h.hexdigest()


def controlnet_estado() -> dict:
    """Los pesos de ControlNet Canny que usa MFLUX y si están en la caché de HF del almacenamiento."""
    carpeta = bibliotecas.snapshot(REPO_CONTROLNET, REVISION_CONTROLNET)
    presente = os.path.isdir(carpeta) and rutas.dentro_nvme(carpeta)
    total = sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(carpeta) for f in fs) if presente else None
    return {"repo": REPO_CONTROLNET, "revision": REVISION_CONTROLNET, "presente": presente,
            "ruta": carpeta if presente else None, "bytes": total,
            "motivo": None if presente else
            f"faltan los pesos de ControlNet: {REPO_CONTROLNET} en la revisión {REVISION_CONTROLNET[:12]} "
            f"(unos 3,6 GB) en la caché de HF {nombre_visible('de')}"}


def argumentos_controlnet(receta: dict, plantilla: dict) -> list[str]:
    """Los argumentos de ControlNet de una receta, o [] si la plantilla no lo usa.

    La imagen de entrada es la referencia de bordes; se comprueba que sigue siendo la misma que se validó y
    que la orden de MFLUX honra las dos opciones. Sin los pesos en la caché de HF, no se lanza nada.
    """
    if not plantilla.get("controlnet"):
        return []
    orden = plantilla.get("binario") or ORDEN_POR_DEFECTO
    for opcion in OPCIONES_CONTROLNET:
        if honra(orden, opcion) is False:
            raise RuntimeError(f"la orden {orden} de MFLUX no honra {opcion}")
    entradas = receta.get("entradas") or []
    if len(entradas) != 1 or entradas[0].get("rol") != "imagen":
        raise RuntimeError("la plantilla de ControlNet necesita una imagen de entrada")
    entrada = entradas[0]
    if not os.path.isfile(entrada["ruta"]) or _sha(entrada["ruta"]) != entrada["sha256"]:
        raise RuntimeError("la imagen de entrada cambió desde la petición; no se usa")
    estado = controlnet_estado()
    if not estado["presente"]:
        raise RuntimeError(estado["motivo"])
    argumentos = ["--controlnet-image-path", entrada["ruta"]]
    fuerza = (receta.get("parametros") or {}).get("fuerza_control")
    if fuerza is not None:
        argumentos += ["--controlnet-strength", f"{float(fuerza):g}"]
    return argumentos


# ── qlip-mlx ────────────────────────────────────────────────────────────────────────────────────────────────────
def _python_mflux() -> str | None:
    base = _binario_mflux()
    if not base:
        return None
    python = os.path.join(os.path.dirname(base), "python")
    return python if os.path.isfile(python) else None


def _interruptor() -> dict:
    d = util.leer_json(rutas.estado(ARCHIVO_QLIP), {})
    return d if isinstance(d, dict) else {}


_SONDA_QLIP = (
    "import json, sys\n"
    "mlx_version = None\n"
    "try:\n"
    "    import mlx.core\n"
    "    mlx_version = getattr(mlx.core, '__version__', None)\n"
    "except Exception:\n"
    "    pass\n"
    "if mlx_version is None:\n"
    "    try:\n"
    "        import importlib.metadata\n"
    "        mlx_version = importlib.metadata.version('mlx')\n"
    "    except Exception:\n"
    "        pass\n"
    "try:\n"
    "    import qlip_mlx\n"
    "except Exception as e:\n"
    "    print(json.dumps({'instalado': False, 'disponible': False, 'mlx': mlx_version, 'motivo': "
    "'qlip-mlx no está instalado en el entorno de MFLUX'}))\n"
    "    sys.exit(0)\n"
    "try:\n"
    "    disponible = bool(qlip_mlx.is_available())\n"
    "except Exception as e:\n"
    "    print(json.dumps({'instalado': True, 'disponible': False, 'mlx': mlx_version, 'motivo': "
    "'qlip_mlx.is_available() falló'}))\n"
    "    sys.exit(0)\n"
    "print(json.dumps({'instalado': True, 'disponible': disponible, "
    "'version': getattr(qlip_mlx, '__version__', None), 'mlx': mlx_version, "
    "'motivo': None if disponible else 'qlip-mlx necesita Apple M5 o posterior y macOS 26 o posterior'}))\n"
)


def _sondar_qlip(python: str) -> dict:
    """Importa qlip_mlx en el entorno de MFLUX y pregunta si esta máquina lo puede usar."""
    base = {"instalado": False, "disponible": False, "version": None, "mlx": None, "motivo": None}
    try:
        r = subprocess.run([python, "-P", "-c", _SONDA_QLIP], capture_output=True, text=True, timeout=SONDA_TIMEOUT_S,
                           env=_entorno_sonda(), stdin=subprocess.DEVNULL, cwd=rutas.cwd_seguro())
    except (OSError, subprocess.TimeoutExpired) as e:
        return {**base, "motivo": f"no se pudo sondear qlip-mlx ({type(e).__name__})"}
    try:
        datos = json.loads(r.stdout.strip().splitlines()[-1])
    except (ValueError, IndexError):
        return {**base, "motivo": "la sonda de qlip-mlx no devolvió una respuesta válida"}
    if not isinstance(datos, dict):
        return {**base, "motivo": "la sonda de qlip-mlx no devolvió una respuesta válida"}
    return {**base, **datos, "disponible": bool(datos.get("disponible")),
            "instalado": bool(datos.get("instalado"))}


def _sonda_vigente(sonda: dict) -> bool:
    try:
        return util.reciente(sonda.get("fecha"), QLIP_SONDA_TTL_S)
    except (TypeError, ValueError, OverflowError):
        return False   # una fecha que no es un número no vale: se vuelve a sondear


def qlip_estado(*, refrescar: bool = False) -> dict:
    """El interruptor de qlip-mlx y si esta máquina lo puede usar ahora.

    `disponible` se decide importando el paquete en el entorno de MFLUX y llamando a `is_available()`; el
    resultado se guarda 10 minutos (o hasta que se pida con `refrescar`). `aviso` informa cuando la versión de
    MLX instalada no es la que fija qlip-mlx: es un dato para decidir cómo instalarlo, no un bloqueo.
    """
    d = _interruptor()
    sonda = d.get("sondeo") if isinstance(d.get("sondeo"), dict) else None
    python = _python_mflux()
    if python is None:
        sonda = {"instalado": False, "disponible": False, "version": None, "mlx": None,
                 "motivo": "MFLUX no está instalado"}
    elif refrescar or not sonda or not _sonda_vigente(sonda):
        sonda = {**_sondar_qlip(python), "fecha": time.time()}
        try:
            util.guardar_json(rutas.estado(ARCHIVO_QLIP), {**d, "sondeo": sonda})
        except OSError:
            pass   # sin estado en disco se vuelve a sondear; la respuesta sigue siendo válida
    mlx = str(sonda.get("mlx") or "")
    aviso = None
    if mlx and not mlx.startswith("0.31."):   # también sin qlip-mlx: es el dato para decidir cómo instalarlo
        aviso = (f"qlip-mlx fija MLX {QLIP['mlx']} y el entorno de MFLUX tiene MLX {mlx}: instálalo con el pin "
                 f"relajado (nanobind {QLIP['nanobind']} es para MLX 0.31; el README admite 2.13.0 para 0.32) o "
                 "en un entorno aparte")
    return {"version_contrato": VERSION_CONTRATO, "activo": d.get("activo") is True,
            "disponible": bool(sonda.get("disponible")), "instalado": bool(sonda.get("instalado")),
            "motivo": sonda.get("motivo"), "version": sonda.get("version"), "mlx": sonda.get("mlx") or None,
            "aviso": aviso, "fijado": dict(QLIP), "error": None}


def qlip_activo() -> bool:
    """True si el interruptor de qlip-mlx está encendido (por defecto, apagado)."""
    return _interruptor().get("activo") is True


def _huella_qlip() -> str:
    return "sha256:" + hashlib.sha256(json.dumps(
        {"accion": ACCION_QLIP, "version_contrato": VERSION_CONTRATO, "paquete": QLIP["paquete"],
         "version": QLIP["version"], "commit": QLIP["commit"]}, sort_keys=True, ensure_ascii=False).encode()).hexdigest()


def qlip_fijar(datos) -> dict:
    """Enciende o apaga el interruptor de qlip-mlx: `{version_contrato, activo, confirmacion?}`.

    Encenderlo es un opt-in: exige que qlip-mlx esté disponible y una confirmación con la huella y la firma de
    la acción `mflux_qlip.activar` (la primera llamada, sin confirmación, devuelve la huella). Apagarlo no
    exige nada.
    """
    datos = datos if isinstance(datos, dict) else {}
    if datos.get("version_contrato") != VERSION_CONTRATO:
        return {**qlip_estado(), "cambiado": False, "error": {"codigo": "entrada", "mensaje": "falta version_contrato 1"}}
    activo = datos.get("activo")
    if not isinstance(activo, bool):
        return {**qlip_estado(), "cambiado": False, "error": {"codigo": "entrada", "mensaje": "activo: true o false"}}
    if not activo:
        util.guardar_json(rutas.estado(ARCHIVO_QLIP), {**_interruptor(), "activo": False})
        return {**qlip_estado(), "cambiado": True}
    estado = qlip_estado(refrescar=True)
    if not estado["disponible"]:
        return {**estado, "cambiado": False,
                "error": {"codigo": "no_disponible", "mensaje": f"qlip-mlx no está disponible: {estado['motivo']}"}}
    huella = _huella_qlip()
    conf = datos.get("confirmacion") if isinstance(datos.get("confirmacion"), dict) else {}
    if conf.get("confirmado") is not True or conf.get("huella") != huella:
        return {**estado, "cambiado": False, "confirmacion": {"requerida": True, "huella": huella,
                                                               "confirmado": False}}
    from . import firmas
    if error := firmas.verificar(conf, accion=ACCION_QLIP, huella=huella):
        return {**estado, "cambiado": False, "confirmacion": {"requerida": True, "huella": huella,
                                                               "confirmado": False}, "error": error}
    util.guardar_json(rutas.estado(ARCHIVO_QLIP), {**_interruptor(), "activo": True})
    return {**qlip_estado(), "cambiado": True}


def orden_qlip(binario: str, argumentos: list[str]) -> list[str]:
    """La orden de generación con qlip-mlx: el Python del entorno de MFLUX ejecuta el lanzador, que aplica la
    pila de qlip y delega en la misma orden de MFLUX con los mismos argumentos."""
    nombre = os.path.basename(binario)
    if not ORDEN_MFLUX.fullmatch(nombre):
        raise RuntimeError("orden de MFLUX no válida para qlip-mlx")
    python = os.path.join(os.path.dirname(binario), "python")
    if not os.path.isfile(python):
        raise RuntimeError("el entorno de MFLUX no tiene Python para el lanzador de qlip-mlx")
    return [python, LANZADOR_QLIP, "--orden", nombre, *argumentos]
