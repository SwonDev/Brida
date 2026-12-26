"""Ajustes propios de MTPLX 3: S-Mode opt-in, caché Hugging Face confinada y estado /health filtrado."""

from __future__ import annotations

import http.client
import json
import math
import os
import re
import sys
from pathlib import Path

from . import cache_hf, claves_motor, rutas

MODOS_S_MODE = frozenset({"off", "standard", "extreme"})
MOTIVOS_TRANSITORIOS = frozenset({"warming", "key_new", "recording", "verifying"})
_MOTIVOS_VUELTA_ATRAS = {
    "block_draft_propose_compiled": "MTPLX rechazó la propuesta del borrador especulativo compilado y volvió a la generación nativa.",
    "block_draft_propose_eager": "MTPLX rechazó la propuesta del borrador especulativo eager y volvió a la generación nativa.",
    "block_draft_verify_compiled": "MTPLX rechazó la verificación del borrador especulativo compilado y volvió a la generación nativa.",
    "block_draft_verify_eager": "MTPLX rechazó la verificación del borrador especulativo eager y volvió a la generación nativa.",
}
_RE_CODIGO_MOTIVO = re.compile(r"[A-Za-z0-9_]+(?:\[[0-9]+\])?\Z")
GIB = 1024**3
_VERSION = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\Z")
_MODO_ESPECULACION = re.compile(r"[A-Za-z0-9_-]{1,48}\Z")
_REVISION_HF = re.compile(r"[0-9a-f]{40}\Z")
_ARGUMENTOS_GESTIONADOS = frozenset({
    # Los fija Brida de forma nativa al construir la orden serve.
    "--kv-quant", "--paged-kv-quant", "--paged-kv-quantization", "--speculation", "--s-mode", "--no-s-mode",
    # Exponen el servidor, desactivan protecciones o cambian lo que Brida registra.
    "--host", "--port", "--model", "--model-id", "--no-auth", "--trust-network", "--open-browser",
    "--api-key", "--api-key-file", "--rate-limit", "--unsafe-force-unverified",
    "--retrieval-trust-remote-code", "--yes", "--allow-swap", "--download", "--json", "--output",
    "--no-stats-footer", "--cache-dir", "--project-root", "--offline",
})
_CON_VALOR = frozenset({
    "--kv-quant", "--paged-kv-quant", "--paged-kv-quantization", "--speculation",
    "--host", "--port", "--model", "--model-id", "--api-key", "--api-key-file",
    "--rate-limit", "--output", "--cache-dir", "--project-root",
})


def bytes_pesos_residentes_qwen4(archivos: object) -> int | None:
    """Suma los pesos que MTPLX 3.0.0 cuenta en el suelo residente de un pack Qwen4."""
    if not isinstance(archivos, (list, tuple)):
        return None
    total, encontrados = 0, 0
    for archivo in archivos:
        if isinstance(archivo, dict):
            nombre, tamano = archivo.get("ruta"), archivo.get("tam")
        elif isinstance(archivo, (list, tuple)) and len(archivo) == 2:
            nombre, tamano = archivo
        else:
            continue
        if not isinstance(nombre, str):
            continue
        nombre = Path(nombre).name
        if not ((nombre.startswith("model") and nombre.endswith(".safetensors"))
                or nombre == "mtp.safetensors"):
            continue
        if isinstance(tamano, bool) or not isinstance(tamano, int) or tamano <= 0:
            return None
        total += tamano
        encontrados += 1
    return total if encontrados else None


def plan_memoria_qwen4(pesos_residentes_bytes: object, ram_total_bytes: object) -> dict[str, int] | None:
    """Adapta el preflight de MTPLX 3.0.0 al tope por pack que configura Brida.

    El preflight suma los archivos residentes del pack y `_resident_floor_margin_bytes` de
    `mtplx.server.openai`; `memory_plan.system_reserve_bytes` calcula el espacio que queda fuera
    del límite del motor. Se usa el tamaño real de cada pack, nunca un umbral de memoria fijo.
    """
    if isinstance(pesos_residentes_bytes, bool) or not isinstance(pesos_residentes_bytes, int) \
            or isinstance(ram_total_bytes, bool) or not isinstance(ram_total_bytes, int) \
            or pesos_residentes_bytes <= 0 or ram_total_bytes <= 0:
        return None

    # Copia de MTPLX 3.0.0; la guarda test_privacidad lo vigila.
    # Origen: server/openai.py::_resident_floor_margin_bytes.
    margen_residente = 6 * GIB if ram_total_bytes >= 112 * GIB else max(2 * GIB, ram_total_bytes // 32)
    # Copia de MTPLX 3.0.0; la guarda test_privacidad lo vigila.
    # Origen: memory_plan.py::system_reserve_bytes.
    reserva_sistema = min(16 * GIB, max(8 * GIB, ram_total_bytes // 8))
    residente = pesos_residentes_bytes + margen_residente
    return {
        "peso_residente_bytes": pesos_residentes_bytes,
        "margen_residente_bytes": margen_residente,
        "minimo_residente_bytes": residente,
        "reserva_sistema_bytes": reserva_sistema,
        "tope_bytes": residente + reserva_sistema,
    }


def resolver_ruta_modelo(ruta: str) -> str:
    """Si MTPLX recibe la raíz de la caché HF, usa la revisión apuntada por `refs/main`."""
    recibida = os.path.expanduser(os.fspath(ruta))
    raiz = Path(recibida)
    referencia = raiz / "refs" / "main"
    if referencia.is_symlink():
        raise ValueError("La referencia refs/main de la caché Hugging Face de MTPLX no es válida.")
    if not referencia.exists():
        parece_cache_hf = raiz.name.startswith("models--") or (raiz / "refs").exists() or (raiz / "snapshots").exists()
        if parece_cache_hf and not (raiz / "config.json").is_file():
            raise ValueError("La raíz de la caché Hugging Face de MTPLX no contiene refs/main.")
        return recibida
    if not referencia.is_file():
        raise ValueError("La referencia refs/main de la caché Hugging Face de MTPLX no es válida.")
    try:
        with open(referencia, "rb") as fh:
            datos = fh.read(257)
    except OSError as error:
        raise ValueError("No se pudo leer refs/main de la caché Hugging Face de MTPLX.") from error
    if len(datos) > 256:
        raise ValueError("La referencia refs/main de la caché Hugging Face de MTPLX no es válida.")
    try:
        revision = datos.decode("ascii").strip()
    except UnicodeError as error:
        raise ValueError("No se pudo leer refs/main de la caché Hugging Face de MTPLX.") from error
    if not _REVISION_HF.fullmatch(revision):
        raise ValueError("La referencia refs/main de la caché Hugging Face de MTPLX no es válida.")

    snapshots = raiz / "snapshots"
    try:
        raiz_real = raiz.resolve(strict=True)
        snapshots_real = snapshots.resolve(strict=True)
        snapshot_real = (snapshots / revision).resolve(strict=True)
        config_real = (snapshot_real / "config.json").resolve(strict=True)
    except (OSError, RuntimeError) as error:
        raise ValueError("No se encontró el snapshot principal de la caché Hugging Face de MTPLX.") from error
    if (snapshots_real.parent != raiz_real or snapshot_real.parent != snapshots_real
            or not snapshot_real.is_dir() or not config_real.is_file()):
        raise ValueError("El snapshot principal de la caché Hugging Face de MTPLX está incompleto.")
    if (not config_real.is_relative_to(raiz_real)
            and not cache_hf.real_de_instantanea(str(snapshot_real / "config.json"), str(raiz_real))):
        raise ValueError("La configuración del snapshot MTPLX sale de su caché Hugging Face.")
    return str(snapshot_real)


def argumentos_s_mode(valor: object) -> list[str]:
    """Devuelve flags oficiales de MTPLX 3; un valor ausente siempre significa modo sin pérdidas."""
    modo = valor if isinstance(valor, str) else "off"
    if modo not in MODOS_S_MODE:
        raise ValueError("S-Mode MTPLX no válido: elige Desactivado, Estándar o Extremo.")
    if modo == "off":
        return []
    if modo == "standard":
        return ["--s-mode"]
    return ["--s-mode=extreme"]


def _avisar_retirado(nombre: str) -> None:
    print(f"  ⚠ extra_args: «{nombre}» lo controla Brida; se retira", file=sys.stderr)


def filtrar_argumentos_gestionados(argumentos: object, gestionados: object = None,
                                   con_valor: object = None, avisar: object = None) -> list[str]:
    """Retira de `extra_args` las opciones que Brida fija nativo o que exponen o desactivan serve.

    Cubre las abreviaturas de argparse (prefijos sin ambigüedad): `--hos` se retira como `--host`.
    `avisar` recibe el nombre de cada argumento retirado, sin su valor; por defecto avisa en stderr.
    `gestionados` y `con_valor` permiten reutilizar el filtro en otros motores.
    """
    if not isinstance(argumentos, (list, tuple)):
        return []
    gestion = _ARGUMENTOS_GESTIONADOS if gestionados is None else frozenset(gestionados)
    valores = _CON_VALOR if con_valor is None else frozenset(con_valor)
    aviso = _avisar_retirado if avisar is None else avisar
    salida: list[str] = []
    retirados: list[str] = []
    indice = 0
    while indice < len(argumentos):
        valor = argumentos[indice]
        if not isinstance(valor, str):
            indice += 1
            continue
        nombre = valor.split("=", 1)[0]
        if len(nombre) > 2 and any(opcion.startswith(nombre) for opcion in gestion):
            retirados.append(nombre)
            indice += 1
            if (valor == nombre and any(opcion.startswith(nombre) for opcion in valores)
                    and indice < len(argumentos)
                    and isinstance(argumentos[indice], str) and not argumentos[indice].startswith("--")):
                indice += 1
            continue
        salida.append(valor)
        indice += 1
    for nombre in retirados:
        aviso(nombre)
    return salida


def entorno_servidor(entorno: dict[str, str] | None = None, *, raiz_cache: str | None = None,
                     raiz_temporal: str | None = None, sesiones: str | None = None) -> dict[str, str]:
    """Fija el Hub en Brida y confina HOME de HF, cachés auxiliares y temporales al área temporal.

    MTPLX descarga su drafter de forma automática. HF_HUB_CACHE y sus aliases apuntan al almacén de Brida;
    el resto de rutas que puede escribir el proceso quedan bajo el temporal aislado del llamante. Si se
    indica `sesiones`, crea también la carpeta de sesiones SSD al arrancar, como las cachés; un fallo
    al crearla se comunica con `ValueError`, igual que una caché fuera del temporal.
    """
    resultado = dict(entorno or {})
    # MTPLX descarga su drafter por su cuenta; offline heredado dejaría el servidor en un modo degradado.
    resultado.pop("HF_HUB_OFFLINE", None)
    raiz_hub = os.path.realpath(os.path.abspath(raiz_cache if raiz_cache is not None else rutas.HF_HUB))
    raiz_tmp = os.path.realpath(os.path.abspath(raiz_temporal if raiz_temporal is not None else rutas.BRIDA_TMP))
    directorio = os.path.join(raiz_tmp, "mtplx")
    cache_dirs = (
        os.path.join(directorio, "hf-home"),
        os.path.join(directorio, "hf-xet"),
        os.path.join(directorio, "hf-assets"),
        os.path.join(directorio, "xdg-cache"),
        os.path.join(directorio, "tmp"),
    )
    destinos = {
        "HF_HOME": cache_dirs[0],
        "HF_HUB_CACHE": raiz_hub,
        "HUGGINGFACE_HUB_CACHE": raiz_hub,
        "TRANSFORMERS_CACHE": raiz_hub,
        "HF_XET_CACHE": cache_dirs[1],
        "HF_ASSETS_CACHE": cache_dirs[2],
        "XDG_CACHE_HOME": cache_dirs[3],
        "TMPDIR": cache_dirs[4],
        "TMP": cache_dirs[4],
        "TEMP": cache_dirs[4],
        "HF_HUB_DISABLE_TELEMETRY": "1",
        "DO_NOT_TRACK": "1",
    }
    for ruta in cache_dirs:
        # La contención léxica no basta: un enlace preexistente podría sacar una escritura del temporal.
        try:
            contenida = os.path.commonpath((raiz_tmp, os.path.realpath(ruta))) == raiz_tmp
        except ValueError:
            contenida = False
        if os.path.islink(ruta) or not contenida:
            raise ValueError("las cachés de MTPLX deben quedarse dentro del temporal de la unidad")
        os.makedirs(ruta, mode=0o700, exist_ok=True)
        try:
            contenida = os.path.commonpath((raiz_tmp, os.path.realpath(ruta))) == raiz_tmp
        except ValueError:
            contenida = False
        if os.path.islink(ruta) or not contenida:
            raise ValueError("las cachés de MTPLX deben quedarse dentro del temporal de la unidad")
    if sesiones is not None:
        try:
            os.makedirs(sesiones, exist_ok=True)
        except OSError as error:
            raise ValueError(f"No se pudo crear la carpeta de sesiones de MTPLX: {error}") from error
    resultado.update(destinos)
    return resultado


def _texto_seguro(valor: object, maximo: int = 200) -> str | None:
    if not isinstance(valor, str):
        return None
    texto = " ".join("".join(c for c in valor if c.isprintable()).split())[:maximo]
    return texto or None


def normalizar_health(datos: object) -> dict | None:
    """Publica un subconjunto tipado, acotado y legible del /health de MTPLX 3."""
    if not isinstance(datos, dict):
        return None
    runtime = datos.get("smode_runtime")
    runtime = runtime if isinstance(runtime, dict) else {}
    nativo = datos.get("native_engine_active")
    version = datos.get("native_engine_version")
    ronda = datos.get("native_round_pct")
    if isinstance(ronda, bool) or not isinstance(ronda, (int, float)) or not math.isfinite(float(ronda)) \
            or not 0 <= float(ronda) <= 100:
        ronda = None
    else:
        ronda = round(float(ronda), 2)
    if not isinstance(nativo, bool):
        nativo = None
    if not isinstance(version, str) or not _VERSION.fullmatch(version):
        version = None
    modo_generacion = datos.get("generation_mode")
    if not isinstance(modo_generacion, str) or not _MODO_ESPECULACION.fullmatch(modo_generacion):
        modo_generacion = None
    elif modo_generacion.lower() == "mtp":
        modo_generacion = "MTP"
    drafter = runtime.get("block_drafter_active")
    if not isinstance(drafter, bool):
        drafter = False if isinstance(runtime.get("block_drafter_unavailable_reason"), str) \
            and runtime["block_drafter_unavailable_reason"].strip() else None
    decline = _texto_seguro(datos.get("top_decline_reason"))
    if decline and decline.casefold() in MOTIVOS_TRANSITORIOS:
        decline = None
    elif decline:
        traducido = _MOTIVOS_VUELTA_ATRAS.get(decline.casefold())
        if traducido:
            decline = traducido
        elif _RE_CODIGO_MOTIVO.fullmatch(decline):
            decline = f"Vuelta atrás de MTPLX (código {decline})"
    motivo_drafter = _texto_seguro(runtime.get("block_drafter_unavailable_reason"))
    if motivo_drafter == "drafter_not_installed":
        motivo_drafter = "El drafter auxiliar no está instalado."
    decline_bruto = datos.get("top_decline_reason")
    motivo_drafter_bruto = runtime.get("block_drafter_unavailable_reason")
    completo = (
        isinstance(datos.get("native_engine_active"), bool)
        and version is not None
        and ronda is not None
        and "top_decline_reason" in datos
        and (decline_bruto is None or isinstance(decline_bruto, str))
        and isinstance(datos.get("smode_runtime"), dict)
        and modo_generacion is not None
        and (isinstance(runtime.get("block_drafter_active"), bool) or bool(motivo_drafter_bruto))
        and (motivo_drafter_bruto is None or isinstance(motivo_drafter_bruto, str))
    )
    if not completo:
        estado = "desconocido"
        motivo = "A la respuesta de MTPLX sobre su estado le faltan datos que da la versión 3."
    elif decline or motivo_drafter or nativo is False or drafter is False:
        estado = "degradado"
        motivo = (decline or motivo_drafter
                  or ("MTPLX informa que el motor nativo no está activo." if nativo is False
                      else "MTPLX informa que el drafter no está activo."))
    elif nativo is None:
        estado = "desconocido"
        motivo = "MTPLX no confirma el estado del motor nativo."
    else:
        estado = "correcto"
        motivo = None
    return {
        "estado": estado,
        "motivo": motivo,
        "motor_nativo": nativo,
        "version_motor_nativo": version,
        "cobertura_rondas_pct": ronda,
        "modo_generacion": modo_generacion,
        "drafter_activo": drafter,
        "motivo_drafter_no_disponible": motivo_drafter,
        "motivo_vuelta_atras": decline,
    }


def salud_desconocida(motivo: str) -> dict:
    """Forma estable para los fallos de transporte: la interfaz nunca convierte una ausencia en estado correcto."""
    return {
        "estado": "desconocido",
        "motivo": _texto_seguro(motivo) or "No se pudo consultar el estado de MTPLX.",
        "motor_nativo": None,
        "version_motor_nativo": None,
        "cobertura_rondas_pct": None,
        "modo_generacion": None,
        "drafter_activo": None,
        "motivo_drafter_no_disponible": None,
        "motivo_vuelta_atras": None,
    }


def consultar_health(puerto: int) -> dict:
    """Consulta solo el loopback del backend activo y publica los campos MTPLX permitidos."""
    if isinstance(puerto, bool) or not isinstance(puerto, int) or not 1 <= puerto <= 65535:
        return salud_desconocida("El puerto del servicio MTPLX no es válido.")
    conexion = None
    try:
        # HTTPConnection fija el destino en loopback y no sigue redirecciones a otra máquina.
        conexion = http.client.HTTPConnection("127.0.0.1", puerto, timeout=1.5)
        token = claves_motor.leer_token(puerto)
        conexion.request("GET", "/health", headers={"Connection": "close",
                                                    **({"Authorization": f"Bearer {token}"} if token else {})})
        respuesta = conexion.getresponse()
        if respuesta.status != 200:
            return salud_desconocida(f"MTPLX respondió con un error al consultar su estado (HTTP {respuesta.status}).")
        bruto = respuesta.read(65537)
    except (OSError, http.client.HTTPException) as error:
        return salud_desconocida(f"No se pudo consultar el estado de MTPLX ({type(error).__name__}).")
    finally:
        if conexion is not None:
            conexion.close()
    if len(bruto) > 65536:
        return salud_desconocida("La respuesta de MTPLX sobre su estado supera el límite permitido.")
    try:
        datos = json.loads(bruto.decode("utf-8"))
    except (ValueError, UnicodeError):
        return salud_desconocida("La respuesta de MTPLX sobre su estado no es JSON UTF-8 válido.")
    normalizado = normalizar_health(datos)
    return normalizado if normalizado is not None else salud_desconocida(
        "La respuesta de MTPLX sobre su estado no es un objeto JSON válido."
    )
