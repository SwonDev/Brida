"""Arnés de prueba de humo real de punta a punta por pareja motor × modalidad.

Un «sí» de punta a punta apoyado solo en pruebas unitarias o dobles «no está demostrado». Este arnés, para cada
pareja compatible de `motores.json`:

- instala el motor si falta (autoinstalación de Brida, `motores.instalar`), con el registro y la versión fijados;
- carga un modelo pequeño y moderno (fixtures fijadas por revisión y SHA en `humo_fixtures.CATALOGO`, o snapshots
  ya presentes en el almacenamiento del usuario), con el tamaño de los pesos calculado ANTES de cargar;
- genera una salida corta y la valida con sus propios medios: imagen con dimensiones y no vacía
  (`humo_salida.validar_imagen`), audio con `earshot measure` más la comprobación WAV/FLAC, texto no vacío,
  vídeo con fotogramas, 3D con malla válida; embeddings y decisiones también se validan;
- ejecuta un motor cada vez, cortando solo si la memoria cableada sube de 84 GiB o el swap sube más de 2 GB desde
  el inicio, y descarga el modelo al terminar (mata el grupo del proceso y libera el sandbox);
- y se niega a empezar una carga real si la cableada ya está en ≥ 60 GiB, o si cableada más los pesos del modelo
  superarían el corte de 84 GiB (puerta de contención de memoria: la cableada llegó a 104 GiB y hubo que frenar).

Modo seco (`--secar`, solo lectura): resuelve TODAS las parejas contra el estado real sin lanzar nada —
instalabilidad, modelo disponible, pesos precalculados — y produce la tabla motor × modalidad con causas y
arreglos de una línea más el plan de lotes. Modo real (`--carga-real <motor> <modalidad>`): ejecuta UNA pareja
bajo las puertas de memoria; nunca lanza dos motores a la vez.

Reutiliza, nunca paralelo: `humo_salida` (validadores y guardia de red local), `humo_fixtures` (modelos
pequeños y modernos con revisión y SHA fijadas), `motores` (registro, instalación, modalidades),
`procesos` (memoria cableada), `humo_motores` (puertos libres, JSON local y entorno de motor), `rutas`/`util`.
"""
from __future__ import annotations

import argparse
import importlib.machinery
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time

from . import bibliotecas, cantidades, claves_motor, humo_fixtures, humo_motores, humo_salida, motores, procesos, rutas, util

# --- Puertas de memoria ----------------------------------------------
CABLEADA_ANTES_GIB = 60.0    # la carga real solo empieza con la cableada POR DEBAJO de este valor
CABLEADA_CORTE_GIB = 84.0    # Se corta si la cableada SUBE DE este valor
SUBIDA_SWAP_CORTE_GIB = 2.0  # Se corta si el swap sube más de 2 GB desde el inicio

# --- Estados de la tabla ----------------------------------------------------------------------
OK = "ok"                    # prueba real pasada
FALLA = "falla"              # prueba real fallida, o componente roto detectado en seco
NO_INSTALABLE = "no_instalable"  # el gestor no puede autoinstalarlo (conocido, bloqueado, sin destino)
LISTO = "listo"              # en seco: preparado para la prueba real, esperando la autorización de carga
APLAZADA = "aplazada"        # aplazamiento transitorio de runtime, no fracaso (como en humo_motores)
SIN_LANZADOR = "sin_lanzador"  # El motor no tiene camino de producción para esta modalidad; no se lanza nada

_EARSHOT = os.path.join(os.path.expanduser("~"), ".local", "bin", "earshot")
_MODALIDADES_TEXTO = ("texto", "codigo", "multimodal")
# Única fuente de verdad de las modalidades que generan aquí. El resto (imagen, música, voz, 3D, vídeo) no:
# salen FALLA «sin generador cableado», nunca LISTO. La usan `resuelve` y `_lanzar_por_defecto` para que no
# existan dos tablas de modalidades que discrepen entre sí.
_GENERABLES = _MODALIDADES_TEXTO


# --------------------------------------------------------------------------------------------
# Parejas del registro
# --------------------------------------------------------------------------------------------
def _modalidades_de(m: dict) -> list[str]:
    """Las modalidades de una entrada del registro: las declaradas o, si no, las de su tipo."""
    declaradas = m.get("modalidades")
    if isinstance(declaradas, list):
        return list(declaradas)
    return list(motores.MODALIDADES_POR_TIPO.get(m.get("tipo"), []))


def parejas(reg: dict | None = None) -> list[tuple[str, str]]:
    """Cada pareja motor × modalidad del registro, en orden de registro. `_nota` y claves privadas fuera."""
    reg = reg if reg is not None else motores.registro()
    res = []
    for ident, m in reg.items():
        if not isinstance(m, dict) or "nombre" not in m:
            continue  # `_nota` y cualquier clave privada del catálogo
        for mod in _modalidades_de(m):
            res.append((ident, mod))
    return res


# --------------------------------------------------------------------------------------------
# Memoria
# --------------------------------------------------------------------------------------------
def lectura_memoria() -> dict:
    """Lectura real: cableada (GiB) y swap usada (GiB). `procesos.wired_gib` ya está probada."""
    return {"wired_gib": procesos.wired_gib(), "swap_gib": _swap_usada_gib()}


def _swap_usada_gib(runner=None) -> float | None:
    """`sysctl vm.swapusage` → GiB usados de swap. None si no se pudo leer. `runner` inyectable en pruebas.

    La salida real es «total = 6144.00M  used = 4996.56M  free = 1147.44M  (encrypted)»: las unidades van sin
    «B» final y admiten K/M/G/T, así que la regex no exige la «B»."""
    import re
    run = runner or subprocess.run
    try:
        r = run(["sysctl", "-n", "vm.swapusage"], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return None
    m = re.search(r"used\s*=\s*([\d.]+)\s*([KMGT])", r.stdout or "")
    if not m:
        return None
    valor = float(m.group(1))
    unidad = {"K": 1024.0, "M": 1024.0 ** 2, "G": 1024.0 ** 3, "T": 1024.0 ** 4}[m.group(2)]
    return valor * unidad / 1024.0 ** 3


def puede_empezar(mem: dict) -> tuple[bool, str]:
    """La carga real solo empieza con la cableada POR DEBAJO de 60 GiB (puerta de contención)."""
    w = mem.get("wired_gib")
    if w is None:
        return False, "no se pudo leer la memoria cableada"
    if w >= CABLEADA_ANTES_GIB:
        return False, f"cableada {cantidades.memoria(w)} ≥ {cantidades.memoria(CABLEADA_ANTES_GIB)}: carga real prohibida hasta que baje"
    return True, ""


def corte(mem: dict, swap_inicio: float | None) -> tuple[bool, str]:
    """Corte SOLO si la cableada sube de 84 GiB o el swap sube más de 2 GB desde el inicio."""
    w = mem.get("wired_gib")
    if w is not None and w > CABLEADA_CORTE_GIB:
        return True, f"cableada {cantidades.memoria(w)} > {cantidades.memoria(CABLEADA_CORTE_GIB)}"
    s = mem.get("swap_gib")
    if swap_inicio is not None and s is not None and s - swap_inicio > SUBIDA_SWAP_CORTE_GIB:
        return True, f"swap subió {cantidades.memoria(s - swap_inicio)} > {cantidades.memoria(SUBIDA_SWAP_CORTE_GIB)}"
    return False, ""


# --------------------------------------------------------------------------------------------
# Modelo pequeño y moderno para cada pareja
# --------------------------------------------------------------------------------------------
# Candidatos cerrados por modalidad (orden: primero el más pequeño y moderno) para los motores SIN fixture.
# Si ningún snapshot existe en el almacenamiento, la pareja queda «falta modelo» con arreglo de descarga.
_CANDIDATOS = {
    "texto": ["mlx-community/Qwen3.5-2B-MLX-4bit"],
    "codigo": ["mlx-community/Qwen3.5-2B-MLX-4bit"],
    "multimodal": ["mlx-community/Qwen3.5-2B-MLX-4bit"],
    "imagen": ["black-forest-labs/FLUX.2-klein-4B"],
    "musica": ["ACE-Step/ACE-Step-1.5"],
    "audio_voz": ["mlx-community/Qwen3-TTS-1.7B-Base-bf16"],
    "video": ["llfn/LongLive-1.3B-10bits"],
    "3d": ["speridlabs/idol"],
    "embeddings": ["google/embeddinggemma-2"],
}


def _fixture_de(ident: str, reg: dict) -> dict | None:
    """La especificación de fixture del registro (`humo_fixture`), o None si no la tiene."""
    fix_id = (reg.get(ident) or {}).get("humo_fixture")
    if isinstance(fix_id, str) and fix_id in humo_fixtures.CATALOGO:
        return {"id": fix_id, **humo_fixtures.CATALOGO[fix_id]}
    return None


def _pesos_fixture_bytes(spec: dict) -> int:
    return sum(int(a.get("bytes") or 0) for a in spec.get("archivos") or [])


def _formato_desde_nombres(nombres) -> str | None:
    """Formato de lanzamiento deducido de las extensiones de los ficheros de pesos: GGUF si alguno es
    `.gguf`, si no MLX si hay `.safetensors`. None si ninguno lo es (el lanzador queda pendiente)."""
    for n in nombres:
        if str(n).lower().endswith(".gguf"):
            return "gguf"
    for n in nombres:
        if str(n).lower().endswith(".safetensors"):
            return "mlx"
    return None


def _nombres_pesos_snapshot(carpeta: str) -> list[str]:
    """Nombres de los ficheros del snapshot más nuevo del hub (para deducir el formato de lanzamiento)."""
    snaps = os.path.join(carpeta, "snapshots")
    nombres: list[str] = []
    if not os.path.isdir(snaps):
        return nombres
    for rev in sorted(os.listdir(snaps)):
        for carp, _, archivos in os.walk(os.path.join(snaps, rev)):
            nombres.extend(archivos)
        if nombres:
            break
    return nombres


def modelo_para(ident: str, modalidad: str, reg: dict | None = None, hub: str | None = None) -> dict | None:
    """Modelo disponible para la pareja: la fixture fijada si la hay, o un snapshot presente en el hub.

    Solo comprueba presencia (no descarga): el modo seco no escribe ni descarga nada. `hub` es inyectable para pruebas; por
    defecto se miran las cachés de todas las bibliotecas. El `formato` se deduce de los pesos para que el lanzador por
    defecto sepa qué motor cableado usar."""
    reg = reg if reg is not None else motores.registro()
    spec = _fixture_de(ident, reg)
    if spec:
        b = _pesos_fixture_bytes(spec)
        return {"id": spec["id"], "fixture": True, "tipo": spec.get("tipo"),
                "formato": _formato_desde_nombres([a.get("ruta") for a in spec.get("archivos") or []]),
                "pesos_bytes": b or None, "ruta": None, "ruta_modelo": spec.get("ruta_modelo")}
    for repo in _CANDIDATOS.get(modalidad, []):
        carpeta = os.path.join(hub, f"models--{repo.replace('/', '--')}") if hub else bibliotecas.repositorio(repo)
        if os.path.isdir(carpeta) and _pesos_en_snapshot(carpeta) > 0:
            modelo = {"id": repo, "fixture": False, "tipo": modalidad,
                      "formato": _formato_desde_nombres(_nombres_pesos_snapshot(carpeta)),
                      "pesos_bytes": None, "ruta": carpeta, "ruta_modelo": None}
            faltan = _pesos_faltantes(carpeta)  # Un snapshot parcial no cuenta como modelo
            if faltan:
                modelo["incompleto"] = faltan
            return modelo
    return None


def _pesos_en_snapshot(carpeta: str) -> int:
    """Bytes de pesos (safetensors/bin/gguf) del snapshot más nuevo, o 0."""
    snaps = os.path.join(carpeta, "snapshots")
    if not os.path.isdir(snaps):
        return 0
    total = 0
    for rev in sorted(os.listdir(snaps)):
        for carp, _, archivos in os.walk(os.path.join(snaps, rev)):
            for a in archivos:
                if a.endswith((".safetensors", ".bin", ".gguf", ".pt", ".pth", ".msh")):
                    try:
                        total += os.path.getsize(os.path.join(carp, a))
                    except OSError:
                        continue
        if total > 0:
            break
    return total


_EXTENSIONES_PESOS = (".safetensors", ".bin", ".gguf", ".pt", ".pth", ".msh")


def _peso_con_cabecera(ruta: str) -> bool:
    """¿El fichero de pesos empieza con una cabecera de formato reconocible?

    Safetensors: los 8 primeros bytes son la longitud de la cabecera JSON (> 0 y razonable); GGUF: magia `GGUF`.
    Un fichero de relleno (ceros) no pasa: no es un modelo."""
    import struct
    nombre = ruta.lower()
    try:
        with open(ruta, "rb") as f:
            cab = f.read(8)
    except OSError:
        return False
    if nombre.endswith(".safetensors"):
        if len(cab) < 8:
            return False
        n = struct.unpack("<Q", cab[:8])[0]
        return 0 < n <= 64 * 1024 * 1024
    if nombre.endswith(".gguf"):
        return cab[:4] == b"GGUF"
    return True


def _pesos_faltantes(carpeta: str) -> str | None:
    """Motivo de incompletud del snapshot del hub, o None si está completo.

    Lo esperado sale del índice de shards (`*.index.json`) si existe, o del manifest de la caché HF
    (`trees/*.json`); sin manifest, solo se exige cabecera de formato válida a los pesos presentes."""
    snaps_dir = os.path.join(carpeta, "snapshots")
    if not os.path.isdir(snaps_dir):
        return None
    raiz_rev, presentes = None, set()
    for rev in sorted(os.listdir(snaps_dir)):
        raiz = os.path.join(snaps_dir, rev)
        ps = set()
        for carp, _, archivos in os.walk(raiz):
            for a in archivos:
                if a.lower().endswith(_EXTENSIONES_PESOS):
                    ps.add(os.path.relpath(os.path.join(carp, a), raiz))
        if ps:
            raiz_rev, presentes = raiz, ps
            break
    if not presentes:
        return None  # sin pesos: `modelo_para` ya no lo trata como modelo

    indice = None
    for carp, _, archivos in os.walk(raiz_rev):
        for a in archivos:
            if a.endswith(".index.json"):
                indice = os.path.join(carp, a)
                break
        if indice:
            break
    if indice:
        try:
            with open(indice, encoding="utf-8") as f:
                shards = set((json.load(f).get("weight_map") or {}).values())
        except (OSError, ValueError):
            shards = set()
        faltan = sorted(s for s in shards if s not in presentes)
        return f"faltan {len(faltan)} shard(s) del índice: {faltan[0]}" if faltan else None

    trees_dir = os.path.join(carpeta, "trees")
    if os.path.isdir(trees_dir):
        for nombre in sorted(os.listdir(trees_dir)):
            ruta_json = os.path.join(trees_dir, nombre)
            if not ruta_json.endswith(".json"):
                continue
            try:
                with open(ruta_json, encoding="utf-8") as f:
                    esperados = {p for p in (json.load(f).get("files") or {}) if p.lower().endswith(_EXTENSIONES_PESOS)}
            except (OSError, ValueError):
                continue
            faltan = sorted(esperados - presentes)
            return f"faltan {len(faltan)} fichero(s) de pesos del manifest: {faltan[0]}" if faltan else None

    for rel in sorted(presentes):
        if not _peso_con_cabecera(os.path.join(raiz_rev, rel)):
            return f"los pesos no tienen cabecera de formato válida ({rel})"
    return None


def pesos_gib(ident: str, modalidad: str, modelo: dict | None = None, reg: dict | None = None) -> float | None:
    """Tamaño de los pesos en GiB ANTES de cargar. Fuentes: modelo dado, fixture del registro.

    None si ninguna fuente lo da: sin cálculo previo no se empieza una carga real (regla de contención)."""
    reg = reg if reg is not None else motores.registro()
    if modelo:
        b = modelo.get("pesos_bytes")
        if isinstance(b, (int, float)) and b > 0:
            return round(b / 1024 ** 3, 2)
        ruta = modelo.get("ruta")
        if ruta and os.path.isdir(ruta):
            total = _pesos_en_snapshot(ruta)
            return round(total / 1024 ** 3, 2) if total > 0 else None
    spec = _fixture_de(ident, reg)
    if spec:
        b = _pesos_fixture_bytes(spec)
        if b > 0:
            return round(b / 1024 ** 3, 2)
    return None


# --------------------------------------------------------------------------------------------
# Caminos de ejecución por modalidad (reutilizan ejecutores y lanzadores existentes)
# --------------------------------------------------------------------------------------------
def ejecutor_para(ident: str, modalidad: str, reg: dict | None = None) -> str | None:
    """Nombre del camino de ejecución de la pareja, o None si no existe (→ FALLA con arreglo).

    Se quitaron todos los nombres de ejecutores que no existen en el paquete. Sólo se devuelve
    «servidor_local» (el lanzador de servidores de chat), el único camino real de este módulo; el resto, None."""
    reg = reg if reg is not None else motores.registro()
    m = reg.get(ident) or {}
    humo = m.get("humo")
    if humo in ("rapid_mlx", "ollama", "llamacpp_prism", "sushi", "omlx", "uzu"):
        return "servidor_local"
    if m.get("tipo") == "chat":
        return "servidor_local"
    return None


# --------------------------------------------------------------------------------------------
# Resolución en seco
# --------------------------------------------------------------------------------------------
def _instalable_de(m: dict) -> bool:
    """La regla de `motor instalar` sobre una entrada del registro: la sabe instalar y no está
    bloqueada ni retirada."""
    return bool(m) and (
        m.get("gestion") == "registro" and not m.get("bloqueo") and not m.get("retirado")
        and (m.get("origen") or {}).get("tipo") in motores.TIPOS_ORIGEN
    )


def resuelve(ident: str, modalidad: str, *, reg: dict | None = None, instalado_fn=None, hub: str | None = None,
             runtimes: str | None = None) -> dict:
    """Resuelve la pareja contra el estado real SIN lanzar nada. Devuelve su ficha para la tabla.

    `instalado_fn`, `hub` y `runtimes` son inyectables para pruebas; por defecto son `motores.instalado`,
    `rutas.HF_HUB` y `rutas.RUNTIMES`. En la ejecución real llegan explícitos, en solo lectura."""
    reg = reg if reg is not None else motores.registro()
    m = reg.get(ident) or {}
    ficha = {"motor": ident, "modalidad": modalidad, "modelo": None, "pesos_gib": None,
             "instalado": False, "arreglo": None}

    if m.get("gestion") == "conocido":
        return {**ficha, "estado": NO_INSTALABLE,
                "motivo": "motor conocido: Brida no lo autoinstala; se instala a mano",
                "arreglo": f"UAP-10a-{ident}"}
    if m.get("bloqueo"):
        return {**ficha, "estado": NO_INSTALABLE, "motivo": f"bloqueado en el registro: {m['bloqueo']}"}
    if modalidad not in _GENERABLES:
        # Este módulo solo genera texto/código/multimodal. Otra modalidad nunca llega a LISTO.
        return {**ficha, "estado": FALLA,
                "motivo": f"sin generador cableado para {modalidad}",
                "arreglo": f"unidad de generación para {modalidad}"}
    if motores.es_dedicado(ident) and not os.path.isdir(runtimes or rutas.RUNTIMES):
        return {**ficha, "estado": NO_INSTALABLE,
                "motivo": "el volumen de datos no tiene la raíz de runtimes",
                "arreglo": "montar el volumen de datos"}

    # El motor dedicado se busca en la raíz de runtimes recibida (--runtimes), no en la predeterminada.
    anterior_dedicados = rutas.RUNTIMES_DEDICADOS
    if runtimes:
        rutas.RUNTIMES_DEDICADOS = runtimes
    try:
        instalado = bool((instalado_fn or motores.instalado)(ident))
    finally:
        rutas.RUNTIMES_DEDICADOS = anterior_dedicados
    ficha["instalado"] = instalado
    if not instalado and not _instalable_de(m):
        if m.get("retirado"):
            causa = "retirado del registro"
        elif m.get("gestion") != "registro":
            causa = f"gestion «{m.get('gestion')}»: no lo instala el registro de Brida"
        else:
            causa = f"origen «{(m.get('origen') or {}).get('tipo', 'desconocido')}» que Brida no sabe instalar"
        return {**ficha, "estado": FALLA, "motivo": f"no instalable por Brida: {causa}",
                "arreglo": f"unidad de instalación para {ident}"}

    modelo = modelo_para(ident, modalidad, reg, hub=hub)
    if modelo:
        ficha["modelo"] = modelo["id"]
        ficha["modelo_dict"] = modelo  # Lanzador y generador necesitan el dict, no el id
        ficha["pesos_gib"] = pesos_gib(ident, modalidad, modelo, reg)

    ejecutor = ejecutor_para(ident, modalidad, reg)
    if ejecutor is None:
        return {**ficha, "estado": FALLA,
                "motivo": f"sin camino de ejecución para {ident} × {modalidad}",
                "arreglo": f"unidad ejecutor para {ident} × {modalidad}"}
    if modelo is None:
        return {**ficha, "estado": FALLA,
                "motivo": f"no hay modelo pequeño y moderno de {modalidad} en el almacenamiento",
                "arreglo": f"unidad de descarga de modelo {modalidad} para {ident}"}
    if modelo.get("incompleto"):
        return {**ficha, "estado": FALLA,
                "motivo": f"snapshot incompleto: {modelo['incompleto']}",
                "arreglo": f"descargar el snapshot completo de {modelo['id']}"}
    return {**ficha, "estado": LISTO, "motivo": "preparado para la prueba real (espera la autorización de carga)"}


# --------------------------------------------------------------------------------------------
# Validadores por modalidad (los medios de cada producto)
# --------------------------------------------------------------------------------------------
def _duracion_ffprobe(ruta: str, ffprobe: list[str] | None = None) -> float:
    """Duración de audio con ffprobe cuando earshot no está: exige finita > 0. Devuelve la duración en s.

    Earshot es opcional por diseño de Brida: sin él, el chequeo mínimo de audio (duración > 0) lo cubre ffprobe.
    El humo no autoinstala ffprobe. `ffprobe` es inyectable en pruebas, como en `fotogramas`."""
    cmd = ffprobe or ["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", ruta]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.SubprocessError) as e:
        raise humo_salida.SalidaInvalida(f"ffprobe no se pudo ejecutar: {e}") from e
    texto = (r.stdout or "").strip()
    try:
        dur = float(texto)
    except ValueError:
        raise humo_salida.SalidaInvalida(f"ffprobe no dio una duración: {texto[:80]!r}") from None
    if dur <= 0 or dur != dur:  # NaN incluido
        raise humo_salida.SalidaInvalida(f"ffprobe: duración inválida ({dur!r})")
    return dur


def medir_audio(ruta: str, comando: list[str] | None = None) -> float:
    """Duración de la salida en segundos. Earshot (`measure --json --light`) si está; si no, ffprobe.

    Earshot es opcional por diseño de Brida: cuando no está, el chequeo mínimo de audio (duración finita > 0) lo
    cubre ffprobe, así que su ausencia ya no es FALLA."""
    if comando is None:
        earshot = shutil.which("earshot") or (_EARSHOT if os.path.isfile(_EARSHOT) else None)
        if earshot is None:
            return _duracion_ffprobe(ruta)  # earshot ausente: el chequeo mínimo lo cubre ffprobe
        comando = [earshot, "measure", "--json", "--light", ruta]
    cmd = comando
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.SubprocessError) as e:
        raise humo_salida.SalidaInvalida(f"earshot measure no se pudo ejecutar: {e}") from e
    if r.returncode != 0:
        raise humo_salida.SalidaInvalida(f"earshot measure falló ({r.stderr.strip()[:120]})")
    try:
        datos = json.loads(r.stdout)
    except ValueError:
        raise humo_salida.SalidaInvalida("earshot measure no devolvió JSON") from None
    if not isinstance(datos, dict):
        raise humo_salida.SalidaInvalida("earshot measure no devolvió un objeto JSON")
    dur = datos.get("duration")
    if not isinstance(dur, (int, float)) or dur <= 0 or dur != dur:  # NaN incluido
        raise humo_salida.SalidaInvalida(f"earshot measure: duración inválida ({dur!r})")
    return float(dur)


def fotogramas(ruta: str, ffprobe: list[str] | None = None) -> int:
    """Cuenta de fotogramas leídos del vídeo con ffprobe; exige > 0."""
    cmd = ffprobe or ["ffprobe", "-v", "error", "-select_streams", "v:0", "-count_frames",
                      "-show_entries", "stream=nb_read_frames", "-of", "csv=p=0", ruta]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.SubprocessError) as e:
        raise humo_salida.SalidaInvalida(f"ffprobe no se pudo ejecutar: {e}") from e
    texto = (r.stdout or "").strip()
    try:
        n = int(texto)
    except ValueError:
        raise humo_salida.SalidaInvalida(f"ffprobe no contó fotogramas: {texto[:80]!r}") from None
    if n <= 0:
        raise humo_salida.SalidaInvalida("el vídeo no tiene fotogramas")
    return n


def validar_malla(ruta: str) -> int:
    """Malla 3D válida (PLY de Gaussian splatting, la salida de IDOL): cabecera `ply`, ≥ 1 vértice. Devuelve N."""
    try:
        with open(ruta, "rb") as f:
            data = f.read(8 * 1024 * 1024)
    except OSError as e:
        raise humo_salida.SalidaInvalida(f"la malla no se pudo leer: {e}") from e
    if not data.startswith(b"ply"):
        raise humo_salida.SalidaInvalida("la malla no es PLY (sin cabecera `ply`)")
    if b"end_header" not in data:
        raise humo_salida.SalidaInvalida("la malla no tiene cabecera PLY completa (`end_header`)")
    import re
    m = re.search(rb"element\s+vertex\s+(\d+)", data)
    if not m:
        raise humo_salida.SalidaInvalida("la malla no declara vértices")
    n = int(m.group(1))
    if n <= 0:
        raise humo_salida.SalidaInvalida("la malla declara 0 vértices")
    return n


def validar_salida(tipo: str, ruta: str, *, medir=None, fotog=None) -> None:
    """Valida la salida de la pareja con sus medios. Lanza `SalidaInvalida` si no es válida."""
    if tipo in _MODALIDADES_TEXTO:
        try:
            with open(ruta, encoding="utf-8") as f:
                texto = f.read()
        except OSError as e:
            raise humo_salida.SalidaInvalida(f"la salida de texto no se pudo leer: {e}") from e
        if not texto.strip():
            raise humo_salida.SalidaInvalida("salida de texto vacía")
    elif tipo == "imagen":
        humo_salida.validar_imagen(ruta)  # dimensiones y no vacía (ya probado en humo_salida)
    elif tipo in ("audio", "musica", "audio_voz"):
        humo_salida.validar_audio(ruta)   # formato y cabeceras WAV/FLAC
        (medir or medir_audio)(ruta)      # earshot measure: duración finita > 0
    elif tipo == "video":
        humo_salida.validar_video(ruta)   # dimensiones y duración
        (fotog or fotogramas)(ruta)       # fotogramas > 0
    elif tipo == "3d":
        validar_malla(ruta)
    elif tipo == "embeddings":
        datos = util.leer_json(ruta, None)
        if not isinstance(datos, list) or not datos or not all(isinstance(x, (int, float)) for x in datos):
            raise humo_salida.SalidaInvalida("los embeddings no son un vector numérico no vacío")
    elif tipo == "decision":
        datos = util.leer_json(ruta, None)
        if not isinstance(datos, dict) or not datos:
            raise humo_salida.SalidaInvalida("la decisión no es un objeto no vacío")
    else:
        raise humo_salida.SalidaInvalida(f"tipo de salida no soportado: {tipo!r}")


# --------------------------------------------------------------------------------------------
# Ejecución real (una pareja cada vez, bajo las puertas de memoria)
# --------------------------------------------------------------------------------------------
def _puerto_libre() -> int:
    return humo_motores._puerto()


def _sandbox(nombre: str) -> str:
    """Carpeta temporal aislada para la ejecución (se libera al terminar). Nunca es el HOME real."""
    return tempfile.mkdtemp(prefix=f"arnes-humo-{nombre}-")


# Raíz temporal de desarrollo del checkout (`<checkout>/tmp`): la sandbox aislada que usa el runner de pruebas
# (la computa `rutas._raiz_tmp_de_desarrollo`). Se admite para que el aislamiento de prueba no rechace la raíz
# temporal legítima del runner.
_RAIZ_TMP_DESARROLLO = os.path.realpath(
    os.path.join(os.path.dirname(os.path.abspath(__file__)), os.pardir, os.pardir, "tmp"))


def _es_temporal(ruta: str) -> bool:
    """True si `ruta` vive bajo una carpeta temporal (BRIDA_TMP debe apuntar a un temporal).

    Cubre el temporal del proceso (`tempfile.gettempdir()`), las raíces habituales de macOS y Linux (ya que
    `mktemp` y `TMPDIR` no siempre coinciden con la raíz de `tempfile`) y la raíz temporal de desarrollo del
    checkout (`<checkout>/tmp`, la sandbox aislada del runner de pruebas).

    NO se admite `rutas.BRIDA_TMP` entre las raíces. `rutas.BRIDA_TMP` es la propia `BRIDA_TMP` del entorno al
    importar, así que incluirla volvía la guarda tautológica: aceptaba cualquier carpeta local (incluso no
    temporal) sólo por coincidir con esa variable. La guarda debe rechazar un directorio no temporal aunque
    coincida con `rutas.BRIDA_TMP`."""
    raices = {tempfile.gettempdir(), "/tmp", "/private/tmp", "/var/folders", _RAIZ_TMP_DESARROLLO}
    real = os.path.realpath(ruta)
    for r in raices:
        rc = os.path.realpath(r)
        if real == rc or real.startswith(rc + os.sep):
            return True
    return False


def _aislamiento() -> tuple[bool, str]:
    """La carga real solo escribe bajo un aislamiento de prueba. Devuelve `(ok, motivo)`.

    Sin `GESTOR_PRUEBA` el gestor usa el almacenamiento real de Brida (`rutas`), así que se niega antes de
    tocar nada; `BRIDA_TMP` debe ser la raíz temporal de la prueba (bajo una carpeta temporal)."""
    gp = os.environ.get("GESTOR_PRUEBA")
    if not gp:
        return False, ("aislamiento ausente: la carga real exige GESTOR_PRUEBA; sin él se escribiría "
                       "en la Brida instalada")
    bt = os.environ.get("BRIDA_TMP")
    if not bt:
        return False, "aislamiento ausente: la carga real exige BRIDA_TMP (raíz temporal de la prueba)"
    if not os.path.isdir(bt):
        return False, f"aislamiento inválido: BRIDA_TMP «{bt}» no es una carpeta"
    if not _es_temporal(bt):
        return False, f"aislamiento inválido: BRIDA_TMP «{bt}» no apunta a una carpeta temporal"
    return True, ""


def _dependencia_ausente(modalidad: str, disponible=None) -> str | None:
    """Aviso con la acción concreta si la modalidad necesita ffprobe y no está. None si sobra.

    Brida debe bastarse sola: en vez de lanzar el motor en vano o fallar sin más, se comprueba la herramienta de
    validación antes de empezar. `disponible(nombre)` es inyectable en pruebas; por defecto busca en el PATH y,
    para earshot, también en `~/.local/bin`.

    Earshot es opcional por diseño de Brida: si falta, el chequeo mínimo de audio (duración > 0 y no silencio)
    lo cubre ffprobe, así que su ausencia ya no es FALLA. El humo no autoinstala ffprobe; lo declara como aviso
    y pide prepararlo antes de la prueba real."""
    def _hay(nombre: str) -> bool:
        if disponible is not None:
            return bool(disponible(nombre))
        return bool(shutil.which(nombre) or (nombre == "earshot" and os.path.isfile(_EARSHOT)))

    if modalidad in ("audio", "musica", "audio_voz", "video") and not _hay("ffprobe"):
        # Aviso honesto. El humo NO autoinstala ffprobe; sólo lo declara y pide prepararlo antes.
        return ("ffprobe no está y la validación de audio/vídeo lo necesita: el humo no lo autoinstala, "
                "prepara ffprobe antes de la prueba real")
    return None


def _ruta_modelo(ident: str, modelo: dict | None) -> str | None:
    """Ruta local de los pesos: fixture asegurada (descarga real, ya gateada) o snapshot del hub.

    No traga la causa. Si la fixture falta o es inválida, propaga el `FixtureAusente`/`FixtureInvalida` real
    en vez de devolver None; si no, `_lanzar_por_defecto` la informaría como un falso «lanzamiento pendiente»
    que oculta el motivo verdadero (p. ej. «en pruebas no se descarga nada»)."""
    if not modelo:
        return None
    if modelo.get("fixture"):
        # La descarga de fixtures sólo se permite en la ejecución real (bandera del dict del modelo);
        # nunca en la suite. Sin bandera, `asegurar` se niega («en pruebas no se descarga nada»).
        permitir = bool(modelo.get("permitir_descarga_fixture"))
        return humo_fixtures.asegurar(modelo["id"], permitir_en_pruebas=permitir).ruta_modelo()
    ruta = modelo.get("ruta")
    if ruta and os.path.isdir(ruta):
        return ruta
    return None


class SinLanzador(RuntimeError):
    """El motor no tiene camino de producción para esta modalidad. No se lanza nada (no es FALLA)."""


# --- Producción: punto único de lanzamiento de los motores --------------------------------------- El
# humo lanza cada motor como lo lanza Brida en producción: reutilizando `Gestor.comando_backend` de
# `bin/mcode-servidor`, que delega en los lanzadores propios (rapid-mlx, sushi, uzu, nanoattention,
# megakernel) y en sus ramas por motor. Aquí no se escribe ningún lanzador nuevo: sólo se mapea el ident
# al valor `motor` que entiende `comando_backend` y se le pasa la spec mínima que da la fila del humo.
_MOTOR_MCODE = {
    "omlx": "omlx", "mtplx": "mtplx", "mlx-serve": "mlx-serve", "llamacpp": "llamacpp",
    "qwegn": "qwegn", "strata": "strata", "rapid-mlx": "rapid-mlx", "vllm-mlx": "vllm-mlx",
    "sushi": "sushi",
    "uzu": "uzu", "atomic": "atomic", "ollama": "ollama", "splash": "splash",
    "megakernel": "megakernel", "llamacpp-prism": "llamacpp", "nanoattention": "nanoattention",
    "mlx-vlm": "mlx-vlm", "mlx-audio": "mlx-audio", "acestep": "acestep",
    "mlx-vlm-embed": "mlx-vlm-embed", "magnitude": "magnitude",
}
_MCODE_CACHE: dict = {}


def _cargar_mcode():
    """Carga `bin/mcode-servidor` como módulo (una vez) y devuelve el módulo con su clase `Gestor`.

    Es el mismo patrón que la prueba de rapid-mlx: el script no es un paquete, así que se carga con
    `SourceFileLoader`. Sólo se usa para construir el argv con `comando_backend`; aquí no se lanza nada."""
    if "modulo" in _MCODE_CACHE:
        return _MCODE_CACHE["modulo"]
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ruta = os.path.join(raiz, "bin", "mcode-servidor")
    cargador = importlib.machinery.SourceFileLoader("mcode_servidor_humo_real", ruta)
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader("mcode_servidor_humo_real", cargador))
    cargador.exec_module(modulo)
    _MCODE_CACHE["modulo"] = modulo
    return modulo


def _orden_produccion(ident: str, ruta_modelo: str, binario: str | None, puerto: int) -> list[str] | None:
    """argv del motor con su lanzador de producción, o None si no tiene camino de producción (→ SIN_LANZADOR).

    `comando_backend` recibe la spec mínima que la fila del humo puede dar: el motor, los pesos y el binario
    del registro (nunca del PATH ni de Homebrew). Los motores sin rama aquí devuelven
    None: es un hueco de Brida, no del humo."""
    motor = _MOTOR_MCODE.get(ident)
    if motor is None:
        return None
    smc = _cargar_mcode()
    gestor = smc.Gestor.__new__(smc.Gestor)
    gestor.catalogo = {}
    spec = {"motor": motor, "ruta": ruta_modelo, "pesos": ruta_modelo, "binario": binario,
            "binario_forzado": binario, "aliases": [ident], "contexto": 4096}
    if ident == "llamacpp-prism":
        spec["requiere_fork"] = True  # el fork de PrismML exige su propio binario, no el llama-server del PATH
    return gestor.comando_backend(ident, spec, puerto)


def _popen(cmd, env, cwd):
    return subprocess.Popen(cmd, env=env, cwd=cwd, stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL, start_new_session=True)


def _lanzar_por_defecto(ident: str, modalidad: str, modelo: dict | None, sandbox: str, pesos: float,
                        binario: str | None):
    """Lanza el motor en el sandbox aislado y el puerto libre. Devuelve `(proc, puerto)`.

    El argv lo construye el lanzador de producción del motor (`_orden_produccion`, que reutiliza
    `comando_backend` de mcode-servidor) con el binario del registro; nunca un programa genérico del PATH.
    Un motor sin camino de producción lanza `SinLanzador` y no se arranca nada."""
    if modalidad not in _GENERABLES:
        # Este módulo solo lanza motores de chat (texto/código/multimodal). Otra modalidad no se lanza.
        raise RuntimeError(f"sin generador cableado para {ident} × {modalidad}: unidad de generación pendiente")
    env = {**humo_motores.entorno_motor(sandbox), **motores.entorno_aislado(os.path.join(sandbox, "aislado")),
           "HF_HUB": rutas.HF_HUB,
           # El motor lanzado no descarga ni actualiza nada en el almacenamiento real (solo lectura).
           "HF_HUB_OFFLINE": "1",
           # Las cachés de HF (xet/assets) van al sandbox de la prueba, no al volumen real de datos.
           "HF_XET_CACHE": os.path.join(sandbox, "hf-xet"),
           "HF_ASSETS_CACHE": os.path.join(sandbox, "hf-assets")}
    ruta_modelo = _ruta_modelo(ident, modelo)
    puerto = _puerto_libre()
    if puerto is None:  # Sin puerto libre no se lanza; motivo claro en vez de argv con «None»
        raise RuntimeError("no se pudo reservar un puerto libre para el motor")
    # Sin binario del registro no se arranca. La rama llama-server de `comando_backend` caería en
    # `/opt/homebrew/bin/llama-server` (PATH/Homebrew), justo lo que está prohibido; se corta aquí y
    # `ejecutar` lo traduce a FALLA. El parámetro ya no trae valor por defecto, para que no se olvide.
    if not binario:
        raise RuntimeError(f"sin binario del registro para {ident}: no se usa el PATH ni Homebrew")
    argv = _orden_produccion(ident, ruta_modelo, binario, puerto)
    if argv is None:
        raise SinLanzador(f"sin lanzador de producción para {ident} × {modalidad}: hueco de Brida, no del humo")
    argv = claves_motor.proteger(argv, _MOTOR_MCODE[ident], env)
    return _popen(argv, env, sandbox), puerto


def _generar_por_defecto(ident: str, modalidad: str, modelo: dict | None, sandbox: str, puerto: int,
                         destino: str) -> None:
    """Genera la salida de la pareja y la escribe en `destino`.

    Cableado: las modalidades de chat (texto/código/multimodal) contra el servidor OpenAI local ya lanzado —
    que es lo que cubre el primer lote y la carga real. El resto de modalidades (audio/3D/imagen/vídeo) no
    tienen un modelo completo en el almacenamiento, así que quedan FALLA con su arreglo explícito en vez de
    cablearse en vano."""
    if modalidad in _MODALIDADES_TEXTO:
        import urllib.request
        req = urllib.request.Request(
            f"http://127.0.0.1:{puerto}/v1/chat/completions",
            data=json.dumps({"messages": [{"role": "user", "content": "Escribe una frase corta en español."}],
                             "max_tokens": 64}).encode(),
            headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=120) as r:
            datos = json.load(r)
        texto = (datos.get("choices") or [{}])[0].get("message", {}).get("content", "")
        with open(destino, "w", encoding="utf-8") as f:
            f.write(texto or "")
        return
    raise RuntimeError(
        f"sin generador cableado para {ident} × {modalidad}: no hay unidad de generación para esta modalidad; "
        f"cablear {modalidad} exige verificar su ejecutor y tener un modelo completo")


def _binario_instalado(ident: str, runtimes: str | None) -> str | None:
    """Binario de un motor ya instalado. Con `--runtimes`, se resuelve en esa raíz recibida apuntando
    `rutas.RUNTIMES_DEDICADOS` sólo durante la resolución (se restaura al salir); reutiliza `motores.binario`."""
    anterior = rutas.RUNTIMES_DEDICADOS
    if runtimes:
        rutas.RUNTIMES_DEDICADOS = runtimes
    try:
        return motores.binario(ident)
    finally:
        rutas.RUNTIMES_DEDICADOS = anterior


def ejecutar(ident: str, modalidad: str, *, reg: dict | None = None, hub: str | None = None,
             medir: callable | None = None, lanzar: callable | None = None, generar: callable | None = None,
             instalado_fn=None, dormir=time.sleep, intervalo: float = 1.0,
             matar: callable | None = None, terminar: callable | None = None,
             runtimes: str | None = None, permitir_descarga_fixture: bool = False) -> tuple[str, str]:
    """Ejecuta UNA pareja de punta a punta. `medir`, `lanzar`, `generar`, `matar` y `terminar` son inyectables.

    Puertas: aislamiento de prueba, cableada < 60 GiB y cableada+pesos ≤ 84 GiB para empezar; corte a 84 GiB
    o swap +2 GB desde un hilo demonio mientras el hilo principal genera; pesos precalculados; un motor cada
    vez; el modelo se descarga al terminar (grupo de procesos y sandbox)."""
    reg = reg if reg is not None else motores.registro()
    aislado, motivo_aislado = _aislamiento()  # Antes de tocar nada
    if not aislado:
        return FALLA, motivo_aislado
    mem = (medir or lectura_memoria)()
    puede, motivo = puede_empezar(mem)
    if not puede:
        return APLAZADA, motivo
    swap_inicio = mem.get("swap_gib")

    ficha = resuelve(ident, modalidad, reg=reg, hub=hub, instalado_fn=instalado_fn, runtimes=runtimes)
    if ficha["estado"] == NO_INSTALABLE:
        return ficha["estado"], ficha["motivo"]
    if ficha["estado"] == FALLA:
        return FALLA, ficha["motivo"]
    modelo = ficha.get("modelo_dict")  # El dict del modelo, no el id
    if permitir_descarga_fixture and modelo and modelo.get("fixture"):
        # En la ejecución real la fixture que falte se descarga dentro del aislamiento; esta bandera la lee
        # `_ruta_modelo` para pasar `permitir_en_pruebas=True` a `asegurar`. La suite no la fija jamás.
        modelo = {**modelo, "permitir_descarga_fixture": True}
    pesos = ficha["pesos_gib"]
    if pesos is None:
        return FALLA, "sin cálculo previo del tamaño de los pesos: no se empieza la carga (regla de contención)"
    w = mem.get("wired_gib")
    if w is not None and w + pesos > CABLEADA_CORTE_GIB:
        return APLAZADA, (f"cableada {cantidades.memoria(w)} + pesos {cantidades.memoria(pesos)} superan el corte de "
                          f"{cantidades.memoria(CABLEADA_CORTE_GIB)}: no se empieza la carga")

    ejecutor = ejecutor_para(ident, modalidad, reg)
    if ejecutor is None:
        return FALLA, f"sin camino de ejecución para {ident} × {modalidad}"

    falta_dep = _dependencia_ausente(modalidad)  # earshot/ffprobe antes de lanzar el motor en vano
    if falta_dep:
        return FALLA, falta_dep

    # Descubrir la ausencia de lanzador de producción ANTES de instalar. Sin esto, un motor de chat sin mapa
    # se instalaría y sólo después `_orden_produccion` devolvería None (SIN_LANZADOR), gastando la
    # instalación en vano. Sólo con el lanzador real: los dobles de prueba inyectan `lanzar` y simulan un
    # motor lanzable (por eso los ident sintéticos no se ven afectados).
    if lanzar is None and _MOTOR_MCODE.get(ident) is None:
        return SIN_LANZADOR, f"sin lanzador de producción para {ident}: hueco de Brida, no del humo"

    binario = None
    if not ficha["instalado"]:
        try:
            info = motores.instalar(ident, lambda binario: humo_motores.probar(ident, binario))
            binario = info.get("ruta") if isinstance(info, dict) else None
        except motores.Aplazada as e:  # Aplazada(SinMotor), debe cazarse antes que la base
            return APLAZADA, str(e)
        except motores.SinMotor as e:
            return NO_INSTALABLE, str(e)
        except OSError as e:
            return FALLA, f"la instalación falló: {e}"
    else:
        # El binario de un motor ya instalado se resuelve en la raíz recibida (--runtimes), no en la
        # predeterminada; nada del PATH ni de Homebrew.
        binario = _binario_instalado(ident, runtimes)

    sandbox = None
    proc = None
    detener = threading.Event()
    corte_motivo = [None]
    hilo = None
    try:
        sandbox = _sandbox(f"{ident}-{modalidad}")
        lanzar = lanzar or _lanzar_por_defecto
        generar = generar or _generar_por_defecto
        try:
            proc, puerto = lanzar(ident, modalidad, modelo, sandbox, pesos, binario)
        except SinLanzador as e:  # Sin camino de producción no se lanza nada; no es FALLA
            return SIN_LANZADOR, str(e)
        except Exception as e:  # noqa: BLE001 — H1: un lanzador sin cablear o que falla es FALLA, no una explosión
            return FALLA, f"el lanzamiento falló: {e}"
        # La vigilancia corre en un hilo demonio y la generación en el hilo principal, de modo que un servidor
        # que no termina solo no bloquee la generación. Al cortar, el hilo mata el grupo del proceso.
        hilo = threading.Thread(target=_vigilar,
                                args=(proc, swap_inicio, medir or lectura_memoria, dormir, intervalo,
                                      detener, corte_motivo, matar or _matar_grupo), daemon=True)
        hilo.start()
        salida = os.path.join(sandbox, "salida")
        os.makedirs(salida, exist_ok=True)
        destino = os.path.join(salida, "output")
        fallo_generar = None
        try:
            generar(ident, modalidad, modelo, sandbox, puerto, destino)
        except Exception as e:  # noqa: BLE001 — cualquier fallo de generación es FALLA de la pareja
            fallo_generar = e
        detener.set()
        if hilo is not None:
            hilo.join(timeout=5)
        if corte_motivo[0]:
            return APLAZADA, corte_motivo[0]
        if fallo_generar is not None:
            return FALLA, f"la generación falló: {fallo_generar}"
        try:
            validar_salida(modalidad, destino,
                           medir=medir_audio if modalidad in ("audio", "musica", "audio_voz") else None,
                           fotog=fotogramas if modalidad == "video" else None)
        except humo_salida.SalidaInvalida as e:
            return FALLA, f"la salida no es válida: {e}"
        return OK, f"{ident} × {modalidad}: generación y validación correctas (pesos {cantidades.memoria(pesos)})"
    finally:
        (terminar or _terminar)(proc, sandbox)


def _vigilar(proc, swap_inicio, medir, dormir, intervalo, detener, corte_motivo, matar) -> None:
    """Hilo demonio de vigilancia: corta solo si la cableada sube de 84 GiB o swap +2 GB; al cortar,
    registra el motivo y mata el grupo del proceso para interrumpir la generación del hilo principal."""
    while not detener.is_set():
        try:
            if proc is not None and proc.poll() is not None:
                break  # el motor terminó solo; nada que vigilar
        except Exception:
            break
        corto, motivo = corte(medir(), swap_inicio)
        if corto:
            corte_motivo[0] = motivo
            try:
                matar(proc)
            except Exception:
                pass
            return
        dormir(intervalo)


def _matar_grupo(proc) -> None:
    """Mata el grupo de procesos del motor (SIGTERM y, si persiste, SIGKILL). Silencioso si ya no existe."""
    if proc is None:
        return
    try:
        os.killpg(os.getpgid(proc.pid), 15)
        for _ in range(20):
            if proc.poll() is not None:
                break
            time.sleep(0.25)
        if proc.poll() is None:
            os.killpg(os.getpgid(proc.pid), 9)
    except (ProcessLookupError, PermissionError, OSError):
        pass


def _terminar(proc, sandbox) -> None:
    """Descarga el modelo al terminar: mata el grupo del proceso y libera el sandbox."""
    _matar_grupo(proc)
    if sandbox:
        try:
            shutil.rmtree(sandbox, ignore_errors=True)
        except OSError:
            pass


# --------------------------------------------------------------------------------------------
# Tabla y plan de lotes
# --------------------------------------------------------------------------------------------
def tabla(filas: list[dict]) -> str:
    """Tabla motor × modalidad en Markdown: estado, causa/motivo y arreglo de una línea por FALLA."""
    lineas = ["| Motor | Modalidad | Estado | Causa/motivo | Arreglo |",
              "|---|---|---|---|---|"]
    for f in filas:
        arreglo = f.get("arreglo") or ("—" if f["estado"] != FALLA else "sin arreglo: causa no identificada")
        lineas.append(f"| {f['motor']} | {f['modalidad']} | {f['estado'].upper()} | {f.get('motivo', '')} | {arreglo} |")
    return "\n".join(lineas)


def plan_lotes(filas: list[dict], tam: int = 8) -> list[dict]:
    """Plan de lotes: lotes de ≤ 8 MOTORES (no parejas), determinista. Solo parejas LISTO.

    Orden: instalados primero, luego por motor y por su peso (los más ligeros antes). Cada lote nombra sus
    motores y el número de parejas LISTO que contiene."""
    listos = [f for f in filas if f["estado"] == LISTO]
    por_motor: dict[str, list[dict]] = {}
    for f in listos:
        por_motor.setdefault(f["motor"], []).append(f)
    cola = sorted(por_motor, key=lambda m: (not any(x["instalado"] for x in por_motor[m]),
                                            min(x.get("pesos_gib") or 0.0 for x in por_motor[m]), m))
    lotes, grupo = [], []
    for m in cola:
        if len(grupo) >= tam:
            lotes.append(_lote(grupo, por_motor))
            grupo = []
        grupo.append(m)
    if grupo:
        lotes.append(_lote(grupo, por_motor))
    return lotes


def _lote(motores_lote, por_motor) -> dict:
    return {"motores": motores_lote, "parejas": sum(len(por_motor[m]) for m in motores_lote)}


def resumen(filas: list[dict]) -> dict:
    cuenta = {}
    for f in filas:
        cuenta[f["estado"]] = cuenta.get(f["estado"], 0) + 1
    return {"total": len(filas), "por_estado": cuenta}


def ejecutar_lote(filas: list[dict], numero: int, tam: int = 8, **iny) -> list[dict] | None:
    """Ejecuta el lote N: sus motores, uno cada vez y liberado al terminar. None si el lote no existe.

    Solo parejas LISTO del lote; cada `ejecutar` vuelve a comprobar las puertas de memoria y libera su motor
    al terminar. `iny` se reenvía a `ejecutar` (dobles inyectables en pruebas)."""
    lotes = plan_lotes(filas, tam=tam)
    if not (1 <= numero <= len(lotes)):
        return None
    nombres_lote = set(lotes[numero - 1]["motores"])  # No sombreado del módulo `motores`
    resultados = []
    for f in filas:
        if f["estado"] == LISTO and f["motor"] in nombres_lote:
            estado, detalle = ejecutar(f["motor"], f["modalidad"], **iny)
            resultados.append({"motor": f["motor"], "modalidad": f["modalidad"],
                               "estado": estado, "detalle": detalle})
    return resultados


# --------------------------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------------------------
def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description="Prueba de humo real por motor × modalidad.")
    p.add_argument("--secar", action="store_true",
                   help="resuelve todas las parejas en seco (solo lectura, no lanza nada) e imprime la tabla")
    p.add_argument("--json", action="store_true", help="salida en JSON (tabla + lotes + resumen)")
    p.add_argument("--almacenamiento", metavar="RUTA",
                   help="carpeta hub (models--*) elegida por el usuario, en solo lectura; nunca se deduce "
                        "del HOME")
    p.add_argument("--runtimes", metavar="RUTA",
                   help="raíz de runtimes de los motores dedicados, en solo lectura, recibida igual que el "
                        "almacenamiento")
    p.add_argument("--carga-real", nargs=2, metavar=("MOTOR", "MODALIDAD"),
                   help="ejecuta UNA pareja real bajo las puertas de memoria (cableada < 60 GB)")
    p.add_argument("--lote", type=int, metavar="N",
                   help="ejecuta el lote N (≤ 8 motores, uno cada vez, liberado al terminar) bajo las puertas")
    args = p.parse_args(argv)

    if args.carga_real:
        aislado, motivo_aislado = _aislamiento()  # Se niega antes de tocar nada
        if not aislado:
            print(motivo_aislado, file=sys.stderr)
            return 2
        ident, modalidad = args.carga_real
        # Almacenamiento y runtimes explícitos (solo lectura); la fixture que falte se descarga en el aislamiento.
        estado, detalle = ejecutar(ident, modalidad, hub=args.almacenamiento, runtimes=args.runtimes,
                                   permitir_descarga_fixture=True)
        print(f"{estado}: {detalle}")
        return 0 if estado in (OK, APLAZADA) else 1

    if args.lote:
        aislado, motivo_aislado = _aislamiento()  # Se niega antes de tocar nada
        if not aislado:
            print(motivo_aislado, file=sys.stderr)
            return 2
        filas = [resuelve(ident, mod, hub=args.almacenamiento, runtimes=args.runtimes)
                 for ident, mod in parejas()]
        resultados = ejecutar_lote(filas, args.lote, hub=args.almacenamiento, runtimes=args.runtimes,
                                   permitir_descarga_fixture=True)
        if resultados is None:
            print(f"el lote {args.lote} no existe (hay {len(plan_lotes(filas))} lotes)", file=sys.stderr)
            return 2
        for r in resultados:
            print(f"{r['estado']}: {r['motor']} × {r['modalidad']}: {r['detalle']}")
        return 0

    if not args.secar:
        p.print_help()
        return 2

    filas = [resuelve(ident, mod, hub=args.almacenamiento, runtimes=args.runtimes)
             for ident, mod in parejas()]
    if args.json:
        print(json.dumps({"filas": filas, "lotes": plan_lotes(filas), "resumen": resumen(filas)},
                         ensure_ascii=False, indent=1))
    else:
        print(tabla(filas))
        print()
        for i, lote in enumerate(plan_lotes(filas), 1):
            print(f"Lote {i}: {', '.join(lote['motores'])} ({lote['parejas']} parejas)")
        print()
        print(json.dumps(resumen(filas), ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())