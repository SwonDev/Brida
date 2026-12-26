"""Lanzador del motor nanoattention (justrach/nanoattention, binario `nano`) para Inkling 2 Mini: EXPERIMENTAL.

Sirve un checkpoint de Inkling 2 Mini con el adaptador OpenAI de la revisión fijada (tools/inkling_adapter.py,
--engine native) sobre el binario `nano` compilado desde esa misma revisión. Se niega a arrancar, antes de
ejecutar nada, si:
- no está validado: <raíz>/.validado.json no existe, no cita el commit de la revisión activa o no liga el sha256 del
  binario. Esquema: {"commit": "…", "binario_sha256": "…", "banco": "…"}. Solo la validación del banco de paridad
  escribe ese fichero; este código nunca lo crea;
- la revisión activa no es válida: <raíz>/actual/ORIGEN.txt no tiene un «commit: …» de 40 hex, o falta el
  binario. La revisión exigida sale de la versión activa (no de una constante), así que --volver puede arrancar
  la anterior si su .validado.json corresponde;
- el binario cambió desde la validación, o la spec pide otro binario;
- el checkpoint o el drafter están incompletos: falta config.json, o el índice de pesos cita un shard que no existe;
- la spec añade opciones (extra_args): la validación cubre solo la configuración que fija este lanzador;
- hay otro servidor de modelos vivo o memoria cableada por encima de 12 GiB (mismo criterio que lanzador_megakernel).
No hay red: el checkpoint y el drafter ya están en disco.

mcode-servidor llama a `motivo_no_arranca` antes de liberar ningún modelo (un arranque rechazado nunca desaloja
otro) y a `comando` para construir la orden. `spec` es la entrada `motores.nanoattention` del modelo, con `ruta`,
`draft` y, opcionalmente, `contexto`.
"""
from __future__ import annotations

import hashlib
import json
import os

from gestor_modelos.lanzador_megakernel import MAX_WIRED_PREVIO_GIB, _wired_gib, otros_servidores
from gestor_modelos import cantidades, rutas


def raiz_nanoattention() -> str:
    """Raíz de runtimes dedicados de Brida (`rutas.RUNTIMES_DEDICADOS`; nunca una ruta de red). Se lee al
    usarla, no al importar: una prueba puede sustituirla."""
    return os.path.join(rutas.RUNTIMES_DEDICADOS, "nanoattention")


ETIQUETA = "v0.3.75"
OBJETO_ETIQUETA = "9c54a162fc95bd062d30fd60ff0f880ed728a9fa"   # objeto de la etiqueta anotada
COMMIT = "3177694056381261e505c0d22058c545f5eae271"             # peel de v0.3.75
VERSION = f"{ETIQUETA}-{COMMIT[:8]}"
# El envoltorio vive junto a este módulo: así la orden es la misma en la app y en una superposición de pruebas.
ADAPTADOR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "adaptador_nanoattention.py")
# Tope inicial: el README mide hasta 131K, pero aquí solo cuenta lo validado en el banco.
CONTEXTO_MAX = 32768
# El drafter solo se usa hasta el contexto en el que el banco demostró paridad token a token (core, 8K). A 32K el
# banco dio divergencia y ninguna ventaja (49,8 frente a 51,6 tok/s): arriba de este umbral se sirve sin drafter.
CONTEXTO_PARIDAD = 8192
# Configuración medida por el upstream para Inkling 2 Mini en M3 Ultra (3p_hidden).
LOOP_PASSES, LOOPCD, LOOPCD_OMEGA = "3", "hidden", "0.5"
# En este Mac (M5 Max) el gate de decodificación 2 (d2_gate) del preset dio con v0.3.4 logits no finitos en
# generaciones largas (NonFiniteLogits). v0.3.75 anuncia un arreglo de esa carrera que aún no ha pasado por el
# banco: sigue apagado; el resto del preset se conserva. El adaptador upstream no tiene «--knob» (argparse lo
# tomaría como abreviatura de «--knobs» y perdería el preset), así que se apaga con --drop-knob del envoltorio.
KNOBS_APAGADOS = ("d2_gate",)


class NoArrancaError(RuntimeError):
    """Motivo, en lenguaje de usuario, por el que nanoattention no arranca ahora."""


def _validado(raiz: str, commit: str) -> dict:
    try:
        with open(os.path.join(raiz, ".validado.json"), encoding="utf-8") as f:
            datos = json.load(f)
    except (OSError, ValueError):
        raise NoArrancaError("nanoattention no está validado: falta el banco de paridad frente al motor actual")
    if not isinstance(datos, dict) or datos.get("commit") != commit or not datos.get("binario_sha256"):
        raise NoArrancaError("la validación de nanoattention no corresponde a la revisión activa o está "
                             "incompleta: hay que repetir el banco")
    return datos


def _sha256(ruta: str) -> str:
    h = hashlib.sha256()
    with open(ruta, "rb") as f:
        for bloque in iter(lambda: f.read(1 << 20), b""):
            h.update(bloque)
    return h.hexdigest()


def _revision_activa(raiz: str) -> tuple[str, str, list[str]]:
    """Carpeta, commit y líneas de ORIGEN.txt de la versión a la que apunta `actual`, leídas una sola vez."""
    actual = os.path.realpath(os.path.join(raiz, "actual"))
    try:
        with open(os.path.join(actual, "ORIGEN.txt"), encoding="utf-8") as f:
            lineas = f.read().splitlines()
    except OSError:
        raise NoArrancaError("nanoattention no está instalado: falta actual/ORIGEN.txt")
    commits = [ln.split(":", 1)[1].strip() for ln in lineas if ln.startswith("commit:")]
    if not commits or len(commits[0]) != 40 or any(c not in "0123456789abcdef" for c in commits[0]):
        raise NoArrancaError("la revisión activa de nanoattention no tiene un commit válido en ORIGEN.txt")
    return actual, commits[0], lineas


def _instalado(actual: str, commit: str, lineas: list[str], validado: dict) -> str:
    binario = os.path.join(actual, "zig-out", "bin", "nano")
    if not any(ln.startswith("etiqueta: ") for ln in lineas) or rutas.permiso_ruta(binario, os.X_OK, archivo=True) != rutas.SI:
        raise NoArrancaError(f"nanoattention no está instalado completo en {os.path.basename(actual)}")
    if commit == COMMIT and not any(
            ln.startswith(f"etiqueta: {ETIQUETA} (objeto de etiqueta {OBJETO_ETIQUETA}") for ln in lineas):
        raise NoArrancaError("la etiqueta de la revisión activa no coincide con la fijada")
    if _sha256(binario) != validado["binario_sha256"]:
        raise NoArrancaError("el binario de nanoattention cambió desde la validación: hay que repetir el banco")
    return binario


def _nada_mas_cargado() -> None:
    if otros := otros_servidores():
        raise NoArrancaError(f"nanoattention solo arranca con nada cargado y hay {len(otros)} servidores de modelos "
                             f"vivos ({otros[0]})")
    wired = _wired_gib()
    if wired is None or wired > MAX_WIRED_PREVIO_GIB:
        cifra = "no se pudo leer" if wired is None else cantidades.memoria(wired)
        raise NoArrancaError(f"nanoattention solo arranca con ≤ {cantidades.memoria(MAX_WIRED_PREVIO_GIB)} de memoria cableada "
                             f"(ahora: {cifra})")


def _modelo(ruta: str | None, que: str) -> str:
    ruta = os.path.expanduser(ruta or "")
    if not os.path.isfile(os.path.join(ruta, "config.json")):
        raise NoArrancaError(f"falta {que} (config.json) en «{ruta or 'sin ruta'}»")
    indice = os.path.join(ruta, "model.safetensors.index.json")
    if os.path.isfile(indice):
        try:
            with open(indice, encoding="utf-8") as f:
                shards = set(json.load(f)["weight_map"].values())
        except (OSError, ValueError, KeyError, AttributeError):
            raise NoArrancaError(f"el índice de pesos de {que} no se puede leer")
        faltan = sorted(s for s in shards if not os.path.isfile(os.path.join(ruta, s)))
        if faltan:
            raise NoArrancaError(f"faltan shards de {que}: {faltan[0]}")
    elif not any(n.endswith(".safetensors") for n in os.listdir(ruta)):
        raise NoArrancaError(f"no hay pesos (.safetensors) en {que}")
    return ruta


def comando(spec: dict, ident: str, puerto: int, *, raiz: str | None = None) -> list[str]:
    """Orden de arranque del adaptador sobre nano. Lanza NoArrancaError si no se puede arrancar ahora."""
    raiz = raiz or raiz_nanoattention()
    from .almacenamiento_config import inaccesible
    if inaccesible(raiz) or any(isinstance(spec.get(k), str) and spec[k] and inaccesible(os.path.expanduser(spec[k]))
                                for k in ("binario", "ruta", "draft")):
        raise NoArrancaError("nanoattention o sus pesos están en un almacenamiento que no responde: no se arranca")
    if spec.get("extra_args"):
        raise NoArrancaError("extra_args no está admitido: la configuración validada la fija el lanzador")
    actual, commit, lineas = _revision_activa(raiz)
    binario = _instalado(actual, commit, lineas, _validado(raiz, commit))
    if spec.get("binario") and os.path.realpath(os.path.expanduser(spec["binario"])) != os.path.realpath(binario):
        raise NoArrancaError("nanoattention solo arranca con su binario validado: no admite otro binario")
    _nada_mas_cargado()
    ckpt = _modelo(spec.get("ruta"), "el checkpoint de Inkling 2 Mini")
    draft = _modelo(spec.get("draft"), "el drafter DFlash2")
    contexto = min(int(spec.get("contexto") or CONTEXTO_MAX), CONTEXTO_MAX)
    knobs = os.path.join(actual, "src", "mega", "presets", "inkling.json")
    con_draft = ["--draft", draft] if contexto <= CONTEXTO_PARIDAD else []
    # El entorno de la propia versión: trae el Transformers con el que se validó.
    return [os.path.join(actual, ".venv", "bin", "python"), ADAPTADOR, "--id", ident, "--tools", os.path.join(actual, "tools"),
            *[arg for knob in KNOBS_APAGADOS for arg in ("--drop-knob", knob)], ckpt,
            "--engine", "native", "--binary", binario, "--knobs", knobs, *con_draft,
            "--loop-passes", LOOP_PASSES, "--loopcd", LOOPCD, "--loopcd-omega", LOOPCD_OMEGA,
            "--port", str(puerto), "--context", str(contexto)]


def motivo_no_arranca(spec: dict, ident: str, puerto: int, *, raiz: str | None = None) -> str | None:
    """Motivo por el que no arranca ahora, o None. No lanza procesos ni libera nada."""
    try:
        comando(spec, ident, puerto, raiz=raiz)
    except NoArrancaError as e:
        return str(e)
    return None
