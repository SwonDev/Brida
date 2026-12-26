"""Conversión y cuantización reversible de modelos, gestionada por mcode-servidor.

Sigue el patrón de `reversibles.py`: sin `confirmacion` se prepara y se devuelve la
huella; con `confirmacion: {confirmado: true, huella, firma?}` se encola el trabajo. El
original nunca se borra ni se sobrescribe. La salida y su manifiesto quedan juntos,
bajo la raíz de modelos del almacenamiento, y revertir retira solo lo generado.

La raíz se deriva de `rutas.NVME` (o del aislamiento de pruebas), nunca de una ruta
personal fija. Las órdenes de conversión se construyen en `ordenes()` y se ejecutan
en el trabajo con `subprocess`, de forma que las pruebas las sustituyen por dobles.
"""

from __future__ import annotations

import datetime as _dt
import functools
import glob
import hashlib
import json
import math
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

from . import cantidades, codigo_modelo, espacio, gguf_cabecera, idioma, idioma_frases, procesos, rutas, trabajos, util
from .almacenamiento_config import nombre_visible

VERSION_CONTRATO = 1
TIPO_TRABAJO = "convertir_modelo"
MANIFIESTO = "conversion.json"
MARGEN_RAM = 0.15  # la memoria libre debe superar el plan en un 15 %
ANDAMIAJE_GIB = 1.5  # búferes del conversor, como la guardia de mcode-servidor
ANDAMIAJE_PESOS = 0.05
MARGEN_DISCO_GIB = 2
MAX_FIXTURE_BYTES = 512 * 1024**2
MAX_ARCHIVOS = 20_000
MAX_STDIN = 64 * 1024
MAX_TEXTO = 200
MAX_PARAMETROS = 64
RE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}\Z")

# Catálogo cerrado: una arquitectura fuera de él nunca produce un archivo a medias.
FORMATOS = {
    "gguf": {
        "extension": ".gguf",
        "cuantizaciones": ("q2_k", "q3_k_m", "q4_k_m", "q5_k_m", "q6_k", "q8_0", "f16"),
        "motor": "llamacpp",
        "factor_disco": 2.2,
        "arquitecturas": frozenset(
            {
                "llama",
                "mistral",
                "mixtral",
                "qwen",
                "qwen2",
                "qwen3",
                "phi",
                "phi2",
                "phi3",
                "gemma",
                "gemma2",
                "gemma3",
                "starcoder2",
                "deepseek2",
                "command-r",
            }
        ),
    },
    "mlx": {
        "extension": "",  # la salida es una carpeta
        "cuantizaciones": ("4bit", "6bit", "8bit", "bf16", "fp16"),
        "motor": "omlx",
        "factor_disco": 1.5,
        "arquitecturas": frozenset(
            {
                "llama",
                "mistral",
                "qwen",
                "qwen2",
                "qwen3",
                "phi",
                "phi3",
                "gemma",
                "gemma2",
                "gemma3",
            }
        ),
    },
}

# Solo los campos del plan; `confirmacion` viaja aparte y no entra en la huella.
CLAVES_PLAN = frozenset(
    {
        "version_contrato",
        "origen",
        "formato",
        "cuantizacion",
        "arquitectura",
        "parametros",
        "licencia",
        "procedencia",
    }
)
CLAVES_ENTRADA = CLAVES_PLAN | {"confirmacion"}


class Cancelada(RuntimeError):
    """La cancelación pidió parar: se limpian los temporales propios y nada más."""


def _salida(estado: str, **campos) -> dict:
    base = {
        "version_contrato": VERSION_CONTRATO,
        "estado": estado,
        "job_id": None,
        "origen": None,
        "destino": None,
        "formato": None,
        "cuantizacion": None,
        "arquitectura": None,
        "compatibilidad": None,
        "tamano_origen_bytes": None,
        "memoria_prevista_gib": None,
        "memoria_disponible_gib": None,
        "espacio_previsto_bytes": None,
        "espacio_disponible_bytes": None,
        "espacio_temporal_bytes": None,
        "temporal_carpeta": None,
        "efectos": [],
        "confirmacion": None,
        "parametros": None,
        "licencia": None,
        "procedencia": None,
        "resultado": None,
        "error": None,
    }
    base.update(campos)
    return base


def _error(codigo: str, mensaje: str, detalle: str | None = None) -> dict:
    return {"codigo": codigo, "mensaje": mensaje, "detalle": detalle}


def _huella(plan: dict) -> str:
    contenido = {
        k: v for k, v in plan.items() if k not in ("plan_id", "expira_en", "huella")
    }
    return (
        "sha256:"
        + hashlib.sha256(
            json.dumps(contenido, sort_keys=True, ensure_ascii=False).encode("utf-8")
        ).hexdigest()
    )


def _huella_plan(plan: dict) -> str:
    """Huella estable: solo lo acordado, nunca la RAM o el disco medidos al preparar."""
    claves = (
        "version_contrato",
        "origen",
        "destino",
        "formato",
        "cuantizacion",
        "arquitectura",
        "compatibilidad",
        "parametros",
        "licencia",
        "procedencia",
    )
    return _huella({k: plan.get(k) for k in claves})


def _confirmado(conf, huella: str, accion: str) -> dict | None:
    if (
        not isinstance(conf, dict)
        or conf.get("confirmado") is not True
        or conf.get("huella") != huella
    ):
        return _error(
            "confirmacion", "Hace falta la confirmación con la huella preparada"
        )
    from . import firmas

    return firmas.verificar(conf, accion=accion, huella=huella)


def _texto_breve(datos: dict, clave: str) -> tuple[str | None, dict | None]:
    """Licencia y procedencia entran en la huella, así que se validan antes de mostrarlas."""
    valor = datos.get(clave)
    if valor is None:
        return None, None
    if not isinstance(valor, str):
        return None, _error("entrada", f"«{clave}» debe ser texto")
    texto = valor.strip()
    if (
        not texto
        or len(texto) > MAX_TEXTO
        or any(ord(c) < 32 or ord(c) == 127 for c in texto)
    ):
        return None, _error(
            "entrada",
            f"«{clave}» debe tener entre 1 y {MAX_TEXTO} caracteres imprimibles",
        )
    return texto, None


def _parametros_de(datos: dict) -> tuple[int | str | None, dict | None]:
    """Número de parámetros (entero) o una etiqueta corta; nunca un texto libre sin límite."""
    valor = datos.get("parametros")
    if valor is None:
        return None, None
    if isinstance(valor, bool):
        return None, _error(
            "entrada", "«parametros» debe ser un entero positivo o una etiqueta corta"
        )
    if isinstance(valor, int):
        if not 0 < valor <= 10**13:
            return None, _error(
                "entrada", "«parametros» debe ser un entero positivo de hasta 10^13"
            )
        return valor, None
    if isinstance(valor, str):
        texto = valor.strip()
        if (
            texto
            and len(texto) <= MAX_PARAMETROS
            and re.fullmatch(r"[A-Za-z0-9._+\- ]+", texto)
        ):
            return texto, None
    return None, _error(
        "entrada",
        f"«parametros» debe ser un entero positivo o una etiqueta de hasta {MAX_PARAMETROS} caracteres",
    )


def raiz_modelos() -> str:
    """Raíz de pesos: la del almacenamiento de datos en producción, el aislamiento en pruebas."""
    if rutas.aislado():
        return os.path.realpath(rutas.NVME_PRUEBAS)
    return os.path.realpath(rutas.NVME)


def _dentro_de_raiz(ruta: str) -> bool:
    real = os.path.realpath(ruta)
    raiz = raiz_modelos()
    try:
        return os.path.commonpath((real, raiz)) == raiz and real != raiz
    except ValueError:
        return False


def _archivo_real(ruta: str) -> str | None:
    """Archivo al que apunta la ruta, solo si su destino sigue dentro de la raíz."""
    real = os.path.realpath(ruta)
    if not _dentro_de_raiz(real) or not os.path.isfile(real):
        return None
    return real


def _tamano(origen: str) -> tuple[int, int]:
    """Bytes y número de archivos; sigue enlaces de la caché de HF solo dentro de la raíz."""
    if os.path.isfile(origen):
        real = _archivo_real(origen)
        return (os.stat(real).st_size, 1) if real else (0, 0)
    total, cantidad = 0, 0
    for actual, dirs, nombres in os.walk(origen, followlinks=False):
        dirs[:] = sorted(d for d in dirs if not os.path.islink(os.path.join(actual, d)))
        for nombre in nombres:
            real = _archivo_real(os.path.join(actual, nombre))
            if real is None:
                continue
            total += os.stat(real).st_size
            cantidad += 1
            if cantidad > MAX_ARCHIVOS:
                raise ValueError(
                    "el modelo tiene demasiados archivos para medirlo con seguridad"
                )
    return total, cantidad


def _arquitectura_de(origen: str, formato: str) -> str | None:
    """Infiere la arquitectura del original sin cargar pesos ni consultar la red.

    Un archivo se lee como cabecera GGUF; una carpeta, de su `config.json` (un HF
    de precisión completa también se convierte a GGUF y no es un archivo).
    """
    if os.path.isfile(origen):
        if formato != "gguf":
            return None
        try:
            with open(origen, "rb") as f:
                datos = f.read(gguf_cabecera.MAX_CABECERA)
            return (gguf_cabecera.analizar(datos) or {}).get("arquitectura")
        except Exception:  # noqa: BLE001
            return None
    config = os.path.join(origen, "config.json")
    try:
        with open(config, encoding="utf-8") as f:
            datos = json.load(f)
    except (OSError, ValueError):
        return None
    valor = datos.get("model_type") if isinstance(datos, dict) else None
    return str(valor).lower() if isinstance(valor, str) and valor else None


def _destino_de(origen: str, formato: str, cuantizacion: str) -> str:
    base = os.path.basename(os.path.normpath(origen))
    # Solo un archivo pierde su extensión: una carpeta puede llevarla en el nombre
    # («qwen3-1.7b») y recortarla cambiaría el nombre visible del modelo.
    nombre = os.path.splitext(base)[0] if os.path.isfile(origen) else base
    sufijo = (
        cuantizacion
        if cuantizacion in ("f16", "bf16", "fp16")
        else cuantizacion.replace("_", "-")
    )
    etiqueta = f"{nombre}-{sufijo}" + (FORMATOS[formato]["extension"] or "")
    return os.path.join(os.path.dirname(origen), etiqueta)


def formatos() -> dict:
    """Catálogo de formatos y cuantizaciones, sin rutas ni estado."""
    return {
        "version_contrato": VERSION_CONTRATO,
        "error": None,
        "formatos": {
            k: {
                "cuantizaciones": list(v["cuantizaciones"]),
                "motor": v["motor"],
                "arquitecturas": sorted(v["arquitecturas"]),
            }
            for k, v in FORMATOS.items()
        },
    }


def planificar(
    datos, *, libre_gib: float | None = None, libre_bytes: int | None = None
) -> dict:
    """Calcula el plan previo: formato, cuantización, compatibilidad, RAM y disco."""
    if not isinstance(datos, dict) or set(datos) - CLAVES_PLAN:
        return _salida(
            "error",
            error=_error(
                "entrada",
                "Campos: version_contrato, origen, formato, cuantizacion y, opcionales, "
                "arquitectura, parametros, licencia y procedencia",
            ),
        )
    if datos.get("version_contrato") != VERSION_CONTRATO:
        return _salida(
            "error", error=_error("entrada", "Versión de contrato no reconocida")
        )
    extras = {}
    for clave in ("licencia", "procedencia"):
        valor, fallo = _texto_breve(datos, clave)
        if fallo:
            return _salida("error", error=fallo)
        extras[clave] = valor
    extras["parametros"], fallo = _parametros_de(datos)
    if fallo:
        return _salida("error", error=fallo)
    origen = datos.get("origen")
    if (
        not isinstance(origen, str)
        or not origen.startswith("/")
        or ".." in origen.split(os.sep)
    ):
        return _salida(
            "error",
            error=_error(
                "entrada",
                "El origen debe ser una ruta absoluta dentro de la raíz de modelos",
            ),
        )
    if not _dentro_de_raiz(origen) or not (
        os.path.isfile(origen) or os.path.isdir(origen)
    ):
        return _salida(
            "error",
            error=_error(
                "entrada",
                f"El origen no existe o está fuera de la raíz de modelos {nombre_visible('de')}",
            ),
        )
    formato = datos.get("formato")
    if formato not in FORMATOS:
        return _salida(
            "error", error=_error("entrada", "El formato debe ser gguf o mlx")
        )
    cuant = datos.get("cuantizacion")
    if cuant not in FORMATOS[formato]["cuantizaciones"]:
        return _salida(
            "error",
            error=_error(
                "entrada",
                f"Cuantización no disponible para {formato}; las hay: "
                + ", ".join(FORMATOS[formato]["cuantizaciones"]),
            ),
        )
    try:
        if os.path.isdir(origen):
            codigo_modelo.exigir_sin_codigo(origen)   # los conversores cargan el modelo con el código que traiga
    except ValueError as motivo:
        return _salida("error", error=_error("codigo", str(motivo)))
    arquitectura = datos.get("arquitectura")
    if arquitectura is None:
        arquitectura = _arquitectura_de(origen, formato)
    arquitectura = str(arquitectura or "").strip().lower()
    permitidas = FORMATOS[formato]["arquitecturas"]
    if not arquitectura:
        return _salida(
            "error",
            origen=origen,
            formato=formato,
            cuantizacion=cuant,
            error=_error(
                "arquitectura_no_determinada",
                "No se puede identificar la arquitectura; indícala para continuar",
            ),
        )
    if arquitectura not in permitidas:
        return _salida(
            "error",
            origen=origen,
            formato=formato,
            cuantizacion=cuant,
            arquitectura=arquitectura,
            error=_error(
                "arquitectura_no_soportada",
                f"La arquitectura «{arquitectura}» no tiene conversión verificada a {formato}; "
                "no se crea ningún archivo",
                "Arquitecturas verificadas: " + ", ".join(sorted(permitidas)),
            ),
        )
    destino = _destino_de(origen, formato, cuant)
    if os.path.lexists(destino) or os.path.lexists(destino + "." + MANIFIESTO):
        return _salida(
            "error",
            origen=origen,
            destino=destino,
            formato=formato,
            cuantizacion=cuant,
            arquitectura=arquitectura,
            error=_error(
                "destino_ocupado",
                "Ya existe el destino; elige otra cuantización o cambia el nombre del original",
            ),
        )
    try:
        tamano, _ = _tamano(origen)
    except (OSError, ValueError) as e:
        return _salida(
            "error",
            origen=origen,
            error=_error("entrada", "No se puede medir el original", str(e)[:200]),
        )
    gibb = tamano / 1024**3
    prevista = round(ANDAMIAJE_GIB + ANDAMIAJE_PESOS * gibb, 2)
    disponible = libre_gib
    if disponible is None:
        medido = procesos.memoria_disponible() or {}
        disponible = medido.get("disponible_gib")
    if (
        not isinstance(disponible, (int, float))
        or isinstance(disponible, bool)
        or not math.isfinite(float(disponible))
        or disponible < 0
    ):
        # Sin medida no se supone memoria libre: la guardia falla cerrada, nunca «preparado».
        return _salida(
            "error",
            origen=origen,
            destino=destino,
            formato=formato,
            cuantizacion=cuant,
            arquitectura=arquitectura,
            tamano_origen_bytes=tamano,
            memoria_prevista_gib=prevista,
            error=_error(
                "memoria_no_medida",
                "No se puede medir la memoria libre; no se prepara una conversión a ciegas",
                "No se puede medir la memoria libre, así que no se empieza por seguridad. Vuelve a intentarlo en un momento",
            ),
        )
    necesita = round(prevista * (1 + MARGEN_RAM), 2)
    if disponible <= necesita:
        return _salida(
            "sin_memoria",
            origen=origen,
            destino=destino,
            formato=formato,
            cuantizacion=cuant,
            arquitectura=arquitectura,
            tamano_origen_bytes=tamano,
            memoria_prevista_gib=prevista,
            memoria_disponible_gib=disponible,
            error=_error(
                "sin_memoria",
                f"Hacen falta más de {cantidades.memoria(necesita)} libres y hay {cantidades.memoria(disponible)}",
                "El plan pide " + f"{cantidades.memoria(prevista)} y exige un 15 % de margen",
            ),
        )
    factor = FORMATOS[formato]["factor_disco"]
    try:
        space = espacio.comprobar(
            destino,
            tamano,
            margen_gib=MARGEN_DISCO_GIB,
            factor=factor,
            libre=libre_bytes,
        )
    except RuntimeError as e:
        return _salida(
            "sin_espacio",
            origen=origen,
            destino=destino,
            formato=formato,
            cuantizacion=cuant,
            arquitectura=arquitectura,
            tamano_origen_bytes=tamano,
            memoria_prevista_gib=prevista,
            memoria_disponible_gib=disponible,
            error=_error("sin_espacio", str(e)[:240]),
        )
    compatibilidad = {
        "motor": FORMATOS[formato]["motor"],
        "arquitectura": arquitectura,
        "cuantizacion": cuant,
        "contexto": _contexto_de(origen, formato),
        "nota": "Se valida la estructura y, si la salida es diminuta, se carga antes de publicar.",
    }
    plan = _salida(
        "preparado",
        origen=origen,
        destino=destino,
        formato=formato,
        cuantizacion=cuant,
        arquitectura=arquitectura,
        compatibilidad=compatibilidad,
        tamano_origen_bytes=tamano,
        memoria_prevista_gib=prevista,
        memoria_disponible_gib=disponible,
        espacio_previsto_bytes=space["necesario_bytes"],
        espacio_disponible_bytes=space["disponible_bytes"],
        espacio_temporal_bytes=space["necesario_bytes"],
        temporal_carpeta=os.path.dirname(destino),
        parametros=extras["parametros"],
        licencia=extras["licencia"],
        procedencia=extras["procedencia"],
        efectos=[
            f"Crea {os.path.basename(destino)} junto al original y lo deja intacto.",
            f"Pide {cantidades.memoria(necesita)} libres con un 15 % de margen; se puede cancelar y revertir.",
        ],
    )
    plan["confirmacion"] = {
        "requerida": True,
        "huella": _huella_plan(plan),
        "confirmado": False,
    }
    return plan


def _contexto_de(origen: str, formato: str) -> int | None:
    if formato == "gguf" and os.path.isfile(origen):
        try:
            with open(origen, "rb") as f:
                return gguf_cabecera.analizar(f.read(gguf_cabecera.MAX_CABECERA)).get(
                    "contexto_maximo"
                )
        except Exception:  # noqa: BLE001
            return None
    try:
        with open(os.path.join(origen, "config.json"), encoding="utf-8") as f:
            valor = json.load(f).get("max_position_embeddings")
        return (
            int(valor)
            if isinstance(valor, int) and not isinstance(valor, bool) and valor > 0
            else None
        )
    except (OSError, ValueError, AttributeError):
        return None


def ejecutar(datos, *, lanzar=None, trabajos_mod=None) -> dict:
    """Prepara y encola el trabajo; no convierte nada en el proceso que llama."""
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or set(datos) - CLAVES_ENTRADA:
        return _salida(
            "error", error=_error("entrada", "Campos no reconocidos en la conversión")
        )
    plan = planificar({k: v for k, v in datos.items() if k in CLAVES_PLAN})
    if plan["estado"] != "preparado":
        return plan
    if error := _confirmado(
        datos.get("confirmacion"), plan["confirmacion"]["huella"], "conversion.ejecutar"
    ):
        return {**plan, "estado": "error", "error": error}
    meta = {
        k: plan.get(k)
        for k in (
            "origen",
            "destino",
            "formato",
            "cuantizacion",
            "arquitectura",
            "compatibilidad",
            "tamano_origen_bytes",
            "memoria_prevista_gib",
            "parametros",
            "licencia",
            "procedencia",
        )
    }
    meta.update(huella=plan["confirmacion"]["huella"], fase="aceptado")
    # Comprobar y registrar bajo el mismo cerrojo: dos clics no pueden lanzar dos trabajos
    # al mismo destino ni pasar los dos la misma memoria libre como si estuviera reservada.
    with _cerrojo_conversion():
        activos = [
            t
            for t in tm.listar()
            if t.get("tipo") == TIPO_TRABAJO
            and t.get("estado") in ("preparado", "en_curso", "cancelando")
        ]
        if any(
            (t.get("meta") or {}).get("destino") == plan["destino"] for t in activos
        ):
            return {
                **plan,
                "estado": "error",
                "error": _error(
                    "destino_en_curso",
                    "Ya hay una conversión en marcha hacia ese destino; espera o cancélala",
                ),
            }
        reservada = sum(
            float((t.get("meta") or {}).get("memoria_prevista_gib") or 0)
            for t in activos
        )
        disponible = plan.get("memoria_disponible_gib")
        if (
            isinstance(disponible, (int, float))
            and (reservada + plan["memoria_prevista_gib"]) * (1 + MARGEN_RAM)
            > disponible
        ):
            return {
                **plan,
                "estado": "sin_memoria",
                "error": _error(
                    "sin_memoria",
                    "Las conversiones en curso ya reservan la memoria libre; espera a que terminen",
                    f"En curso: {cantidades.memoria(reservada)} y este plan pide "
                    f"{cantidades.memoria(plan['memoria_prevista_gib'])}",
                ),
            }
        trabajo = tm.registrar(TIPO_TRABAJO, meta)
        try:
            (lanzar or _lanzar)(trabajo["id"])
        except Exception as e:  # noqa: BLE001
            tm.actualizar(
                trabajo["id"],
                estado="fallido",
                meta={
                    **meta,
                    "error": _error("lanzamiento", type(e).__name__, str(e)[:300]),
                },
            )
            return {
                **plan,
                "job_id": trabajo["id"],
                "estado": "error",
                "error": _error(
                    "lanzamiento", "No se pudo iniciar el trabajo", str(e)[:200]
                ),
            }
    return {
        **plan,
        "estado": "aceptado",
        "job_id": trabajo["id"],
        "confirmacion": {**plan["confirmacion"], "confirmado": True},
    }


def _lanzar(jid: str) -> None:
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    env = {
        **os.environ,
        "PATH": rutas.PATH_COMPLETO,
        "PYTHONPATH": os.pathsep.join(
            p for p in (raiz, os.environ.get("PYTHONPATH")) if p
        ),
    }
    subprocess.Popen(
        rutas.orden_python("gestor_modelos.conversion_modelos", "--job", jid),
        cwd=raiz_modelos(),
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def ordenes(datos: dict, temporal: str, *, herramientas=None) -> list[list[str]]:
    """Órdenes de conversión; el temporal vive siempre en el almacenamiento, junto al destino.

    Un GGUF ya convertido se cuantiza directamente (`--allow-requantize`, que avisa de la
    pérdida de calidad); un modelo de Hugging Face pasa antes por `convert_hf_to_gguf.py`.
    """
    formato, origen, cuant = datos["formato"], datos["origen"], datos["cuantizacion"]
    h = herramientas if herramientas is not None else herramientas_de(formato)
    if formato == "gguf":
        salida = os.path.join(temporal, "salida.gguf")
        tipo = cuant.upper()
        if origen.lower().endswith(".gguf"):
            return [[h["cuantizador"], "--allow-requantize", origen, salida, tipo]]
        intermedio = os.path.join(temporal, "base.gguf")
        return [
            [h["python"], h["convertidor"], origen, "--outfile", intermedio, "--outtype", "f16"],
            [h["cuantizador"], intermedio, salida, tipo],
        ]
    salida = os.path.join(temporal, "salida")
    if cuant in ("4bit", "6bit", "8bit"):
        return [
            [
                h["mlx_lm"],
                "--hf-path",
                origen,
                "--mlx-path",
                salida,
                "-q",
                "--q-bits",
                str({"4bit": 4, "6bit": 6, "8bit": 8}[cuant]),
                "--q-group-size",
                "64",
            ]
        ]
    return [
        [
            h["mlx_lm"],
            "--hf-path",
            origen,
            "--mlx-path",
            salida,
            "--dtype",
            "bfloat16" if cuant == "bf16" else "float16",
        ]
    ]


def _gguf_py_de(convertidor: str) -> str:
    """Carpeta que hace importable `gguf` para un convertidor de llama.cpp."""
    vecino = os.path.join(os.path.dirname(convertidor), "gguf-py")
    if os.path.isdir(os.path.join(vecino, "gguf")):
        return vecino
    abuelo = os.path.dirname(os.path.dirname(convertidor))
    return abuelo if os.path.isdir(os.path.join(abuelo, "gguf")) else ""


@functools.lru_cache(maxsize=4)
def _python_para_convertir(raiz: str) -> str:
    """Python con torch, numpy y sentencepiece para `convert_hf_to_gguf.py`."""
    candidatos = [sys.executable]
    for patron in (
        "runtimes/*/*/.venv/bin/python3",
        "runtimes/*/.venv/bin/python3",
        "uv-tools/*/bin/python3",
    ):
        candidatos.extend(sorted(glob.glob(os.path.join(raiz, patron)), reverse=True))
    for ruta in dict.fromkeys(candidatos):
        # Los candidatos cuelgan de la raíz de datos, que puede ser SMB: `access()` se queda colgado ahí y
        # `stat` no, así que el permiso de ejecución se lee de sus bits.
        if not (os.path.isfile(ruta) and os.stat(ruta).st_mode & 0o111):
            continue
        try:
            # `-I`: el sondeo no puede depender del cwd ni de PYTHONPATH. Con `-c`, el cwd
            # entra en sys.path y un `torch/` suelto (p. ej. la raíz AI) hacía pasar a un
            # intérprete sin torch; el convertidor, que corre como script, luego fallaba.
            prueba = subprocess.run(
                [ruta, "-I", "-c", "import torch, numpy, sentencepiece"],
                capture_output=True,
                timeout=30,
                stdin=subprocess.DEVNULL,
            )
        except (OSError, subprocess.SubprocessError):
            continue
        if prueba.returncode == 0:
            return ruta
    return sys.executable


def herramientas_de(formato: str) -> dict:
    """Localiza las herramientas de llama.cpp o las del entorno MTPLX elegido por el registro."""
    if formato == "gguf":
        raiz = os.path.realpath(rutas.NVME)
        convertidor = ""
        gguf_py = ""
        for base, dirs, nombres in os.walk(os.path.join(raiz, "runtimes")):
            dirs[:] = [d for d in dirs if d != ".git"]
            if "convert_hf_to_gguf.py" not in nombres:
                continue
            candidato = os.path.join(base, "convert_hf_to_gguf.py")
            dependencia = _gguf_py_de(candidato)
            if dependencia:
                convertidor, gguf_py = candidato, dependencia
                break
        if not convertidor:
            referencias = os.path.join(
                raiz, "referencias", "atomic-engine", "convert_hf_to_gguf.py"
            )
            dependencia = _gguf_py_de(referencias) if os.path.isfile(referencias) else ""
            if dependencia:
                convertidor, gguf_py = referencias, dependencia
        cuantizador = ""
        for nombre in ("llama-quantize", "quantize"):
            encontrado = shutil.which(nombre)
            if encontrado:
                cuantizador = encontrado
                break
        if not cuantizador:
            for base, dirs, nombres in os.walk(
                os.path.join(raiz, "runtimes", "llamacpp")
            ):
                dirs[:] = []
                if "llama-quantize" in nombres:
                    cuantizador = os.path.join(base, "llama-quantize")
                    break
        cargador = ""
        for nombre in ("llama-cli", "llama-completion"):
            encontrado = shutil.which(nombre)
            if encontrado:
                cargador = encontrado
                break
        return {
            "python": _python_para_convertir(raiz),
            "convertidor": convertidor,
            "cuantizador": cuantizador,
            "cargador": cargador,
            "gguf_py": gguf_py,
        }
    from . import motores

    herramientas = {"mlx_lm": "", "generador": ""}
    mtplx = motores.binario("mtplx")
    entorno = os.path.realpath(os.path.dirname(mtplx)) if mtplx else ""
    for clave, nombre in (("mlx_lm", "mlx_lm.convert"), ("generador", "mlx_lm.generate")):
        ruta = os.path.join(entorno, nombre) if entorno else ""
        if ruta and os.path.isfile(ruta) and rutas.permiso_ruta(ruta, os.X_OK, archivo=True) == rutas.SI:
            herramientas[clave] = ruta
        else:
            encontrado = shutil.which(nombre)
            herramientas[clave] = encontrado or ("mlx_lm.convert" if clave == "mlx_lm" else "")
    return herramientas


def _cargar_modelo(
    ruta: str, formato: str, *, herramientas=None, timeout: int = 180
) -> dict:
    """Carga real de la salida cuando es un modelo diminuto; uno grande se omite y se anota.

    La carga se hace con el binario del motor, sin red y sin GPU, para comprobar que el
    formato convertido de verdad se abre. No se arranca ni se para ningún servicio.
    """
    tamano = os.stat(ruta).st_size if os.path.isfile(ruta) else _tamano(ruta)[0]
    if tamano > MAX_FIXTURE_BYTES:
        return {
            "estado": "omitida",
            "detalle": f"supera el límite de prueba de {cantidades.disco(MAX_FIXTURE_BYTES)}",
        }
    h = herramientas if herramientas is not None else herramientas_de(formato)
    entorno = {
        k: v
        for k, v in os.environ.items()
        if k not in ("GESTOR_PRUEBA", "GESTOR_TEST_INTERNO", "GESTOR_TMP_PRUEBAS")
    }
    entorno.update(
        PATH=rutas.PATH_COMPLETO, HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1"
    )
    if formato == "gguf":
        binario = h.get("cargador") or ""
        if not binario:
            return {"estado": "fallido", "detalle": "no hay llama.cpp instalado para cargar la salida"}
        orden = [binario, "-m", ruta, "-n", "1", "-p", "OK", "-ngl", "0"]
    else:
        binario = h.get("generador") or ""
        if not binario:
            return {"estado": "fallido", "detalle": "no hay mlx_lm instalado para cargar la salida"}
        orden = [binario, "--model", ruta, "--prompt", "OK", "--max-tokens", "1"]
    inicio = time.monotonic()
    try:
        r = subprocess.run(
            orden,
            capture_output=True,
            text=True,
            timeout=timeout,
            env=entorno,
            stdin=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError) as e:
        return {"estado": "fallido", "detalle": type(e).__name__}
    if r.returncode != 0:
        cola = ((r.stderr or "") + "\n" + (r.stdout or "")).strip().splitlines()
        return {
            "estado": "fallido",
            "detalle": " ".join(cola[-2:])[:200] or f"código {r.returncode}",
        }
    return {
        "estado": "ok",
        "motor": "llama.cpp" if formato == "gguf" else "mlx_lm",
        "segundos": round(time.monotonic() - inicio, 2),
    }


def validar_resultado(
    ruta: str, formato: str, arquitectura: str, *, cargar=None
) -> dict:
    """Valida metadatos y estructura. `cargar` hace la prueba real del modelo pequeño."""
    if not os.path.exists(ruta):
        return {
            "estado": "fallido",
            "estructura": None,
            "carga": None,
            "error": _error("estructura", "La conversión no dejó el archivo esperado"),
        }
    estructura = None
    try:
        if formato == "gguf":
            if not os.path.isfile(ruta):
                raise ValueError("la salida GGUF no es un archivo")
            with open(ruta, "rb") as f:
                estructura = gguf_cabecera.analizar(f.read(gguf_cabecera.MAX_CABECERA))
            if estructura["arquitectura"].lower() != arquitectura.lower():
                raise ValueError("la arquitectura de la salida no coincide con el plan")
        else:
            if not os.path.isdir(ruta):
                raise ValueError("la salida MLX no es una carpeta")
            with open(os.path.join(ruta, "config.json"), encoding="utf-8") as f:
                config = json.load(f)
            if not any(n.endswith(".safetensors") for n in os.listdir(ruta)):
                raise ValueError("no hay pesos safetensors en la salida")
            estructura = {
                "estado": "verificada",
                "arquitectura": str(config.get("model_type") or "").lower(),
                "tensores": None,
            }
            if estructura["arquitectura"] != arquitectura.lower():
                raise ValueError("la arquitectura de la salida no coincide con el plan")
    except (OSError, ValueError, KeyError, TypeError) as e:
        return {
            "estado": "fallido",
            "estructura": None,
            "carga": None,
            "error": _error(
                "estructura", "La salida no pasó la validación", str(e)[:200]
            ),
        }
    carga = None
    if cargar is not None:
        try:
            carga = cargar(ruta)
        except Exception as e:  # noqa: BLE001
            carga = {"estado": "fallido", "detalle": type(e).__name__}
    if isinstance(carga, dict) and carga.get("estado") == "fallido":
        return {
            "estado": "fallido",
            "estructura": estructura,
            "carga": carga,
            "error": _error(
                "carga",
                "El modelo de prueba no se pudo cargar",
                str(carga.get("detalle"))[:200],
            ),
        }
    return {"estado": "ok", "estructura": estructura, "carga": carga, "error": None}


def _sha256(ruta: str) -> str:
    h = hashlib.sha256()
    with open(ruta, "rb") as f:
        for bloque in iter(lambda: f.read(1 << 20), b""):
            h.update(bloque)
    return h.hexdigest()


def _manifiesto(
    meta: dict, origen_sha: str, salida_sha: str, tamano: int, herramienta: str
) -> dict:
    return {
        "version_contrato": VERSION_CONTRATO,
        "origen": meta["origen"],
        "destino": meta["destino"],
        "formato": meta["formato"],
        "cuantizacion": meta["cuantizacion"],
        "arquitectura": meta["arquitectura"],
        "parametros": meta.get("parametros"),
        "licencia": meta.get("licencia"),
        "procedencia": meta.get("procedencia"),
        "hash_origen": origen_sha,
        "hash_destino": salida_sha,
        "tamano_destino_bytes": tamano,
        "herramienta": herramienta,
        "job_id": meta.get("job_id"),
        "creado_en": _dt.datetime.now(_dt.timezone.utc).isoformat(timespec="seconds"),
    }


def _tmp_dentro(destino: str, jid: str) -> str:
    prefijo = f".convertir-{jid[:8]}-"
    return tempfile.mkdtemp(prefix=prefijo, dir=os.path.dirname(destino))


def _ruta_cerrojo(jid: str) -> str:
    """Cerrojo del trabajo, compartido por el inicio, la publicación y la cancelación."""
    nombre = "conv-" + hashlib.sha256(str(jid).encode("utf-8")).hexdigest()[:16]
    return os.path.join(rutas.estado("trabajos"), nombre + ".lock")


def _cerrojo_trabajo(jid: str):
    return util.cerrojo(_ruta_cerrojo(jid))


def _cerrojo_conversion():
    """Cerrojo corto para aceptar trabajos: comprobación y registro bajo el mismo cerrojo."""
    return util.cerrojo(os.path.join(rutas.estado("trabajos"), "conversion.lock"))


def _iniciar_bajo_cerrojo(tm, jid: str, pid: int) -> str:
    """Publica el pid y decide `en_curso` con el mismo cerrojo que usa la cancelación.

    Un `cancelar` anterior (o el que espera al cerrojo) deja el estado en `cancelado` y aquí
    se detecta antes de ejecutar nada; un `cancelar` posterior ve el pid y manda la señal.
    """
    with _cerrojo_trabajo(jid):
        t = tm.leer(jid) or {}
        if t.get("tipo") != TIPO_TRABAJO:
            return "ajeno"
        if t.get("estado") != "preparado":
            return "cancelado" if t.get("estado") in ("cancelado", "cancelando") else "ajeno"
        arranque = procesos.inicio(int(pid))
        if arranque is not None:
            # Publicar el pid sin tocar el estado: la cancelación ya puede encontrarlo.
            tm.actualizar(jid, pid=int(pid), inicio=arranque)
        t = tm.leer(jid) or {}
        if t.get("estado") != "preparado":
            return "cancelado" if t.get("estado") in ("cancelado", "cancelando") else "ajeno"
        tm.actualizar(jid, estado="en_curso")
        return "iniciado"


def _temporales_del_trabajo(jid: str, meta: dict) -> list[str]:
    candidatos: list[str] = []
    temporal = meta.get("temporal")
    if isinstance(temporal, str) and temporal:
        candidatos.append(temporal)
    destino = meta.get("destino")
    if isinstance(destino, str) and destino:
        prefijo = f".convertir-{jid[:8]}-"
        try:
            for nombre in os.listdir(os.path.dirname(destino)):
                if nombre.startswith(prefijo):
                    candidatos.append(os.path.join(os.path.dirname(destino), nombre))
        except OSError:
            pass
    return list(dict.fromkeys(candidatos))


def _retirar_temporales(jid: str, meta: dict) -> list[str]:
    """Retira solo los `.convertir-<jid>-*` de este trabajo; nunca nada más."""
    prefijo = f".convertir-{jid[:8]}-"
    retirados = []
    for ruta in _temporales_del_trabajo(jid, meta):
        if not os.path.basename(os.path.normpath(ruta)).startswith(prefijo):
            continue
        if not _dentro_de_raiz(ruta) or not os.path.isdir(ruta):
            continue
        shutil.rmtree(ruta, ignore_errors=True)
        if not os.path.exists(ruta):
            retirados.append(ruta)
    return retirados


def _retirar_manifiesto_huerfano(jid: str, meta: dict) -> bool:
    """Retira un manifiesto de este trabajo cuando su resultado no llegó a publicarse."""
    destino = meta.get("destino")
    if not isinstance(destino, str) or not destino:
        return False
    manifiesto = destino + "." + MANIFIESTO
    if (
        os.path.exists(destino)
        or not os.path.isfile(manifiesto)
        or not _dentro_de_raiz(manifiesto)
    ):
        return False
    datos = util.leer_json(manifiesto, None)
    if not isinstance(datos, dict) or datos.get("job_id") != jid:
        return False
    try:
        os.unlink(manifiesto)
        return True
    except OSError:
        return False


def _cache_hf_de_trabajo(jid: str) -> tuple[str, bool]:
    """Reserva una caché privada; nunca comparte ni reclama una caché preexistente."""
    base = os.path.join(raiz_modelos(), "cache", "huggingface", "conversion")
    os.makedirs(base, exist_ok=True)
    cache = os.path.join(base, str(jid))
    try:
        os.mkdir(cache)
        return cache, True
    except FileExistsError:
        # Un resto previo puede pertenecer a otra ejecución; se usa sin reclamarlo y no se borra.
        return cache, False


def _retirar_cache_hf_de_trabajo(jid: str, cache: str, propia: bool) -> bool:
    """Elimina solo la caché privada que este proceso creó para este id."""
    base = os.path.join(raiz_modelos(), "cache", "huggingface", "conversion")
    if (
        not propia
        or os.path.basename(os.path.normpath(cache)) != str(jid)
        or os.path.realpath(os.path.dirname(cache)) != os.path.realpath(base)
        or not _dentro_de_raiz(cache)
        or os.path.islink(cache)
        or not os.path.isdir(cache)
    ):
        return False
    shutil.rmtree(cache, ignore_errors=True)
    return not os.path.exists(cache)


def _bloquear_cancelacion():
    """Bloquea SIGTERM/SIGINT durante la publicación para que no la parta en dos."""
    if not hasattr(signal, "pthread_sigmask"):
        return None
    try:
        return signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGTERM, signal.SIGINT})
    except (OSError, ValueError):
        return None


def _desbloquear_cancelacion(previo) -> None:
    if previo is None:
        return
    try:
        signal.pthread_sigmask(signal.SIG_SETMASK, previo)
    except (OSError, ValueError):
        pass


def ejecutar_trabajo(
    jid: str,
    *,
    trabajos_mod=None,
    subprocess_mod=None,
    cargar=None,
    herramientas=None,
    dormir=time.sleep,
) -> dict:
    """Trabajo: convierte, valida, publica con manifiesto y limpia solo su temporal."""
    global _JOB_ACTUAL
    tm = trabajos_mod or trabajos
    sp = subprocess_mod or subprocess
    t = tm.leer(jid) or {}
    if t.get("tipo") != TIPO_TRABAJO:
        return {"job_id": jid, "estado": "ignorado"}
    pgid = os.getpgid(0)
    _JOB_ACTUAL = str(jid)
    decision = _iniciar_bajo_cerrojo(tm, jid, pgid)
    if decision != "iniciado":
        return {"job_id": jid, "estado": decision}
    t = tm.leer(jid) or t
    meta = dict(t.get("meta") or {})
    meta.update(job_id=jid)
    _retirar_temporales(jid, meta)  # restos de un intento anterior que murió

    def cancelada() -> bool:
        return (tm.leer(jid) or {}).get("estado") in ("cancelado", "cancelando", "fallido")

    temporal = ""
    cache_hf = ""
    cache_hf_propia = False
    publicado = False
    try:
        if not _dentro_de_raiz(meta["destino"]) or not _dentro_de_raiz(meta["origen"]):
            raise RuntimeError("el origen o el destino salen de la raíz de modelos")
        if os.path.lexists(meta["destino"]):
            raise RuntimeError("el destino apareció ocupado durante la conversión")
        temporal = _tmp_dentro(meta["destino"], jid)
        # El temporal queda registrado antes de convertir: si el worker muere, `estado` lo retira.
        meta.update(
            temporal=temporal,
            fase="convirtiendo",
            paso="Convirtiendo el modelo",
            progreso=0,
        )
        tm.actualizar(jid, meta=meta)
        h = herramientas if herramientas is not None else herramientas_de(meta["formato"])
        pasos = ordenes(meta, temporal, herramientas=h)
        entorno = {**os.environ}
        cache_hf, cache_hf_propia = _cache_hf_de_trabajo(jid)
        entorno["HF_HOME"] = cache_hf
        entorno["HF_HUB_CACHE"] = os.path.join(cache_hf, "hub")
        # El original es local: la conversión no debe salir a la red ni usar la caché del Mac.
        entorno["HF_HUB_OFFLINE"] = "1"
        entorno["TRANSFORMERS_OFFLINE"] = "1"
        if h.get("gguf_py"):  # el convertidor importa `gguf` desde su propio árbol
            entorno["PYTHONPATH"] = os.pathsep.join(
                p for p in (h["gguf_py"], os.environ.get("PYTHONPATH")) if p
            )
        for i, orden in enumerate(pasos, 1):
            if cancelada():
                raise Cancelada()
            if not all(orden):
                raise RuntimeError("falta la herramienta de conversión de este formato")
            meta.update(
                paso=f"Paso {i} de {len(pasos)}", progreso=round(i / len(pasos), 2)
            )
            tm.actualizar(jid, meta=meta)
            resultado = sp.run(
                orden,
                capture_output=True,
                text=True,
                timeout=6 * 3600,
                stdin=subprocess.DEVNULL,
                env=entorno,
            )
            if resultado.returncode != 0:
                if cancelada():
                    raise Cancelada()
                raise RuntimeError(
                    (resultado.stderr or resultado.stdout or "falló la conversión")[
                        -300:
                    ].strip()
                )
            dormir(0.01)
        salida = os.path.join(
            temporal, "salida.gguf" if meta["formato"] == "gguf" else "salida"
        )
        if cancelada():
            raise Cancelada()
        meta.update(
            fase="validando",
            paso="Validando metadatos y carga del modelo",
            progreso=0.9,
        )
        tm.actualizar(jid, meta=meta)
        cargar_de = cargar or (
            lambda r: _cargar_modelo(r, meta["formato"], herramientas=h)
        )
        comprobacion = validar_resultado(
            salida, meta["formato"], meta["arquitectura"], cargar=cargar_de
        )
        if comprobacion["estado"] != "ok":
            raise RuntimeError(comprobacion["error"]["mensaje"])
        hash_origen = (
            _sha256(meta["origen"])
            if os.path.isfile(meta["origen"])
            else _hash_carpeta(meta["origen"])
        )
        hash_salida = (
            _sha256(salida) if meta["formato"] == "gguf" else _hash_carpeta(salida)
        )
        manifiesto = _manifiesto(
            meta,
            hash_origen,
            hash_salida,
            os.stat(salida).st_size
            if meta["formato"] == "gguf"
            else _tamano(salida)[0],
            "llama.cpp" if meta["formato"] == "gguf" else "mlx_lm",
        )
        ruta_manifiesto = os.path.join(temporal, MANIFIESTO)
        util.guardar_json(ruta_manifiesto, manifiesto, 0o600)
        if cancelada():
            raise Cancelada()
        # Otra copia pudo crear el destino mientras el conversor trabajaba: se comprueba
        # justo antes de publicar y se falla cerrado en vez de sobrescribirla.
        if os.path.lexists(meta["destino"]):
            raise RuntimeError("el destino apareció ocupado antes de publicar")
        # Publicación atómica frente a la cancelación: señales bloqueadas, el mismo cerrojo que
        # usa `cancelar` y una sola escritura del estado final. El manifiesto va primero: si el
        # proceso muere entre los dos renombrados queda un manifiesto sin resultado que `estado`
        # retira; nunca un resultado publicado sin manifiesto (no revertible).
        previo = _bloquear_cancelacion()
        try:
            with _cerrojo_trabajo(jid):
                if (tm.leer(jid) or {}).get("estado") in ("cancelado", "cancelando", "fallido"):
                    raise Cancelada()
                os.replace(ruta_manifiesto, meta["destino"] + "." + MANIFIESTO)
                try:
                    os.replace(salida, meta["destino"])
                except OSError:
                    _retirar_manifiesto_huerfano(jid, meta)
                    raise
                publicado = True
                _PUBLICADOS.add(str(jid))
                _limpiar(temporal)
                temporal = ""
                meta.update(
                    fase="completado",
                    paso="Completado",
                    progreso=1,
                    validacion=comprobacion,
                    resultado=manifiesto,
                    temporal=None,
                )
                tm.actualizar(jid, estado="completado", meta=meta)
        finally:
            _desbloquear_cancelacion(previo)
        return {"job_id": jid, "estado": "completado"}
    except Cancelada:
        if publicado:
            return {"job_id": jid, "estado": "completado"}
        estado_actual = (tm.leer(jid) or {}).get("estado")
        if estado_actual == "fallido":
            return {"job_id": jid, "estado": "fallido"}
        _limpiar(temporal)
        _retirar_temporales(jid, meta)
        _retirar_manifiesto_huerfano(jid, meta)
        meta.update(
            fase="cancelado",
            paso="Cancelado: se borran solo los temporales",
            temporal=None,
        )
        tm.actualizar(jid, estado="cancelado", meta=meta)
        return {"job_id": jid, "estado": "cancelado"}
    except Exception as e:  # noqa: BLE001
        # Una cancelación puede llegar como SIGTERM al proceso del trabajo o como un
        # subproceso que muere con el grupo: primero se mira el estado, luego el error.
        if publicado:
            try:
                tm.actualizar(jid, estado="completado", meta=meta)
            except Exception:  # noqa: BLE001
                pass
            return {"job_id": jid, "estado": "completado"}
        if (tm.leer(jid) or {}).get("estado") == "fallido":
            return {"job_id": jid, "estado": "fallido"}
        if cancelada():
            _limpiar(temporal)
            _retirar_temporales(jid, meta)
            _retirar_manifiesto_huerfano(jid, meta)
            meta.update(
                fase="cancelado",
                paso="Cancelado: se borran solo los temporales",
                temporal=None,
            )
            tm.actualizar(jid, estado="cancelado", meta=meta)
            return {"job_id": jid, "estado": "cancelado"}
        _limpiar(temporal)
        _retirar_temporales(jid, meta)
        _retirar_manifiesto_huerfano(jid, meta)
        meta.update(
            fase="fallido",
            paso="Fallido",
            error=_error("ejecucion", type(e).__name__, str(e)[:300]),
            temporal=None,
        )
        tm.actualizar(jid, estado="fallido", meta=meta)
        return {"job_id": jid, "estado": "fallido"}
    finally:
        if cache_hf:
            _retirar_cache_hf_de_trabajo(jid, cache_hf, cache_hf_propia)


def _hash_carpeta(carpeta: str) -> str:
    h = hashlib.sha256()
    for raiz, dirs, nombres in os.walk(carpeta, followlinks=False):
        dirs[:] = sorted(dirs)
        for nombre in sorted(nombres):
            ruta = os.path.join(raiz, nombre)
            real = _archivo_real(ruta)
            if real is None:
                continue
            h.update(os.path.relpath(ruta, carpeta).encode("utf-8"))
            with open(real, "rb") as f:
                for bloque in iter(lambda: f.read(1 << 20), b""):
                    h.update(bloque)
    return h.hexdigest()


def _limpiar(temporal: str) -> None:
    if temporal and os.path.isdir(temporal) and _dentro_de_raiz(temporal):
        shutil.rmtree(temporal, ignore_errors=True)


def _estado_bajo_cerrojo(job_id, tm) -> dict:
    jid = str(job_id) if job_id is not None else ""
    try:
        t = tm.leer(jid) if jid else None
    except ValueError:
        t = None
    if not t or t.get("tipo") != TIPO_TRABAJO:
        return _salida(
            "no_disponible",
            job_id=jid or None,
            error=_error(
                "no_encontrado",
                "No hay ningún trabajo de conversión con ese identificador",
            ),
        )
    meta = t.get("meta") or {}
    reg = t.get("estado")
    actual = {"preparado": "aceptado", "en_curso": "ejecutando"}.get(reg, reg)
    if reg == "en_curso" and not tm.vivo(t):
        # Un worker muerto no puede quedarse «en_curso»: bloquearía su destino para siempre y
        # `cancelar` respondería terminal sin arreglarlo. Se marca fallido una sola vez.
        meta = {
            **meta,
            "fase": "fallido",
            "paso": "Fallido",
            "error": meta.get("error")
            or _error(
                "interrumpido",
                "El proceso del trabajo desapareció; se retiraron sus temporales",
                "Puedes volver a lanzar la conversión",
            ),
        }
        try:
            tm.actualizar(t["id"], estado="fallido", meta=meta)
        except (OSError, ValueError):
            pass
        actual = "fallido"
    if actual in ("fallido", "cancelado"):
        # Un worker muerto deja su temporal y, si murió entre los dos renombrados, un
        # manifiesto sin resultado: la API los retira aquí, solo los de este trabajo.
        _retirar_temporales(t["id"], meta)
        _retirar_manifiesto_huerfano(t["id"], meta)
    destino = meta.get("destino")
    huella_revertir = (
        _huella({"accion": "conversion.revertir", "job_id": t["id"], "destino": destino})
        if reg == "completado" and isinstance(destino, str) and destino
        else None
    )
    return {
        "version_contrato": VERSION_CONTRATO,
        "job_id": t["id"],
        "estado": actual,
        "paso": meta.get("paso"),
        "progreso": meta.get("progreso"),
        "origen": meta.get("origen"),
        "destino": meta.get("destino"),
        "formato": meta.get("formato"),
        "cuantizacion": meta.get("cuantizacion"),
        "parametros": meta.get("parametros"),
        "licencia": meta.get("licencia"),
        "procedencia": meta.get("procedencia"),
        "cancelable": actual in ("aceptado", "ejecutando"),
        "resultado": meta.get("resultado"),
        "validacion": meta.get("validacion"),
        "revertir_huella": huella_revertir,
        "error": meta.get("error"),
    }


def estado(job_id, *, trabajos_mod=None) -> dict:
    """Lee y repara el estado con el mismo cerrojo que inicio, publicación y cancelación."""
    tm = trabajos_mod or trabajos
    jid = str(job_id) if job_id is not None else ""
    with _cerrojo_trabajo(jid):
        return _estado_bajo_cerrojo(job_id, tm)


def cancelar(job_id, *, trabajos_mod=None) -> dict:
    """Cancela con el mismo cerrojo que usa el inicio: la carrera no pierde la cancelación."""
    tm = trabajos_mod or trabajos
    with _cerrojo_trabajo(str(job_id)):
        e = _estado_bajo_cerrojo(job_id, tm)
        if e["estado"] == "no_disponible":
            return e
        if e["estado"] in ("completado", "fallido", "cancelado"):
            return {
                **e,
                "error": _error("terminal", "El trabajo ya terminó; no se puede cancelar"),
            }
        cancelado = tm.cancelar(str(job_id))
        return {
            **e,
            "estado": "cancelando"
            if cancelado and cancelado.get("estado") == "cancelando"
            else "cancelado",
        }


def revertir(datos, *, trabajos_mod=None) -> dict:
    """Borra solo el resultado y su manifiesto, previa comprobación de la huella."""
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or set(datos) - {
        "version_contrato",
        "job_id",
        "confirmacion",
    }:
        return _salida(
            "error",
            error=_error("entrada", "Campos: version_contrato, job_id y confirmacion"),
        )
    if datos.get("version_contrato") != VERSION_CONTRATO:
        return _salida(
            "error", error=_error("entrada", "Versión de contrato no reconocida")
        )
    jid = str(datos.get("job_id") or "")
    if not RE_ID.fullmatch(jid):
        return _salida(
            "error", error=_error("entrada", "Identificador de trabajo no válido")
        )
    t = tm.leer(jid) or {}
    if t.get("tipo") != TIPO_TRABAJO or t.get("estado") != "completado":
        return _salida(
            "no_disponible",
            job_id=jid,
            error=_error(
                "sin_resultado",
                "Ese trabajo no tiene un resultado publicado que revertir",
            ),
        )
    meta = dict(t.get("meta") or {})
    destino = meta.get("destino") or ""
    manifiesto = destino + "." + MANIFIESTO
    datos_manifiesto = util.leer_json(manifiesto, None)
    if (
        not isinstance(datos_manifiesto, dict)
        or datos_manifiesto.get("job_id") != jid
        or datos_manifiesto.get("destino") != destino
    ):
        return _salida(
            "no_disponible",
            job_id=jid,
            error=_error(
                "sin_manifiesto",
                "Faltan los datos de la conversión; no se borra nada",
            ),
        )
    if not _dentro_de_raiz(destino) or not os.path.exists(destino):
        return _salida(
            "no_disponible",
            job_id=jid,
            error=_error(
                "sin_resultado", "El resultado ya no está en su ruta; no se borra nada"
            ),
        )
    actual = (
        _sha256(destino) if meta.get("formato") == "gguf" else _hash_carpeta(destino)
    )
    if actual != datos_manifiesto.get("hash_destino"):
        return _salida(
            "no_disponible",
            job_id=jid,
            error=_error(
                "modificado",
                "El resultado cambió desde la conversión; no se borra nada",
            ),
        )
    firmado = _huella(
        {"accion": "conversion.revertir", "job_id": jid, "destino": destino}
    )
    if error := _confirmado(datos.get("confirmacion"), firmado, "conversion.revertir"):
        return _salida(
            "error",
            job_id=jid,
            error=error,
            confirmacion={"requerida": True, "huella": firmado, "confirmado": False},
        )
    from . import limpieza

    if motivo := limpieza.motivo_en_uso(destino, con_su_modelo=True):
        return _salida("error", job_id=jid, error=_error("en_uso", motivo))
    if os.path.isdir(destino):
        shutil.rmtree(destino, ignore_errors=True)
    else:
        os.unlink(destino)
    try:
        os.unlink(manifiesto)
    except OSError:
        pass
    meta.update(revertido=True, fase="revertido", resultado=None)
    tm.actualizar(jid, meta=meta)
    return _salida(
        "revertido",
        job_id=jid,
        destino=destino,
        efectos=["Se borró el resultado con los datos de su conversión; el original sigue intacto."],
    )


_JOB_ACTUAL: str | None = None
_PUBLICADOS: set[str] = set()


def _cancelar_por_senal(_senal, _marco) -> None:  # noqa: ARG001
    """La cancelación del gestor llega como SIGTERM: se convierte en limpieza ordenada.

    Si este trabajo ya publicó su resultado, la señal llegó tarde: se ignora para no
    convertir un `completado` con el resultado en su sitio en un `cancelado` mentiroso.
    """
    if _JOB_ACTUAL is not None and _JOB_ACTUAL in _PUBLICADOS:
        return
    raise Cancelada()


def _preparar_senales() -> None:
    for nombre in ("SIGTERM", "SIGINT"):
        senal = getattr(signal, nombre, None)
        if senal is None:
            continue
        try:
            signal.signal(senal, _cancelar_por_senal)
        except (OSError, ValueError):
            pass


def cli(argv: list[str] | None = None) -> int:
    """Entrada única de mcode-servidor `--conversion` y del worker de trabajos."""
    argv = list(sys.argv[1:] if argv is None else argv)
    if "--job" in argv:
        _preparar_senales()
        jid = argv[argv.index("--job") + 1]
        return 0 if ejecutar_trabajo(jid)["estado"] != "fallido" else 1
    if not argv:
        print(
            "Uso: --conversion formatos|planificar|ejecutar|estado|cancelar|revertir|trabajar",
            file=sys.stderr,
        )
        return 2
    idioma.atender_orden()
    accion, resto = argv[0], argv[1:]
    try:
        if accion in ("planificar", "ejecutar", "revertir"):
            texto = sys.stdin.read(MAX_STDIN + 1)
            if len(texto) > MAX_STDIN:
                raise ValueError(f"la entrada supera el límite de {cantidades.disco(MAX_STDIN)}")
            datos = json.loads(texto)
            salida = {
                "planificar": planificar,
                "ejecutar": ejecutar,
                "revertir": revertir,
            }[accion](datos)
        elif accion == "formatos":
            salida = formatos()
        elif accion == "estado":
            salida = estado(resto[0])
        elif accion == "cancelar":
            salida = cancelar(resto[0])
        elif accion == "trabajar":
            _preparar_senales()
            salida = ejecutar_trabajo(resto[0])
        else:
            print(f"conversión desconocida: {accion}", file=sys.stderr)
            return 2
    except (IndexError, ValueError) as e:
        salida = _salida(
            "error", error=_error("entrada", "No se pudo leer la orden", str(e)[:200])
        )
    print(json.dumps(idioma_frases.respuesta(salida, idioma.de_la_orden()), ensure_ascii=False))
    return 2 if isinstance(salida, dict) and salida.get("error") else 0


if __name__ == "__main__":
    sys.exit(cli())
