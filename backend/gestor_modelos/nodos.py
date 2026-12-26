"""Nodos y extensiones de ComfyUI (`custom_nodes`): inventario, canales, snapshots y vuelta atrás.

ComfyUI carga cada carpeta de `custom_nodes` que no empiece por «.» ni termine en «.disabled». Aquí no hay
instalación de nodos: solo se actualiza, se apaga (bypass sin borrar) o se vuelve a un estado anterior de los
nodos que ya están. La regla de seguridad es la del informe: **nunca se ejecuta `install.py`** ni código del
nodo; `requirements.txt` solo se lee para enseñar el impacto. Instalar dependencias es una acción aparte del
gestor de runtimes, con su propio snapshot.

Cada cambio guarda antes un snapshot fechado con el commit, el remoto y el estado de cada nodo, más el de
ComfyUI. La prueba de humo es de sintaxis (compila todos los `.py` del nodo, sin importarlos) y, si se inyecta,
la comprobación real contra `/object_info` cuando ComfyUI está levantado. Un fallo devuelve el nodo al commit
anterior y lo dice.

Canales: `estable` (última etiqueta sin pre-release; si el nodo no etiqueta, no propone nada) y `beta` (cualquier
etiqueta o la cabeza de la rama). `fijado` lo aplica `actualizaciones_elemento` al congelar el elemento.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import time

from . import rutas, util

VERSION_CONTRATO = 1
CANALES = ("estable", "beta")
SUFIJO_APAGADO = ".disabled"
EDAD_ESTABLE_S = 24 * 3600
MAX_SNAPSHOTS = 50
MAX_REQUISITOS = 200
ID_SEGURO = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}\Z")
VERSION = re.compile(r"v?\d+(?:\.\d+){1,3}(?:[-+.]?[A-Za-z][0-9A-Za-z.-]{0,20})?\Z")
PRE_RELEASE = re.compile(r"(?i)(?:\d(?:a|b|rc|alpha|beta|pre|preview|dev|nightly|canary)\d*$"
                         r"|[-+](?:a|b|rc|alpha|beta|pre|preview|dev|nightly|canary))")
COMMIT = re.compile(r"[0-9a-f]{40}\Z")
SNAPSHOT_ID = re.compile(r"\d{8}T\d{6}Z-[0-9a-f]{8}\Z")
REF_SEGURA = re.compile(r"[A-Za-z0-9][A-Za-z0-9._/+-]{0,127}\Z")


class ErrorNodo(RuntimeError):
    """Un nodo no se puede leer, actualizar o restaurar con seguridad."""


def _iso(ts: float | None = None) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() if ts is None else ts))


def _raiz(raiz: str | None = None) -> str:
    return raiz or os.path.join(rutas.COMFYUI, "custom_nodes")


def _dir_estado(estado_dir: str | None = None) -> str:
    return estado_dir or os.path.join(rutas.estado("actualizaciones"), "nodos")


def _huella(payload: dict) -> str:
    limpio = {k: v for k, v in payload.items() if k not in ("id", "huella")}
    return hashlib.sha256(
        json.dumps(limpio, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()


# ── git sin shell, sin hooks y con errores legibles ─────────────────────────────────────────────────────────
def _git(args: list[str], cwd: str, *, timeout: int = 180) -> str:
    if not rutas.herramientas_desarrollo():
        raise ErrorNodo("los nodos de ComfyUI se instalan con git: instala antes las herramientas de Apple")
    orden = ["git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", *args]
    entorno = {**os.environ, "GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_NOSYSTEM": "1", "LC_ALL": "C"}
    try:
        r = subprocess.run(orden, cwd=cwd, capture_output=True, text=True, timeout=timeout, env=entorno)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise ErrorNodo(f"git no respondió ({type(e).__name__})") from e
    if r.returncode != 0:
        detalle = " ".join((r.stderr or r.stdout or "").split())[:300]
        raise ErrorNodo(f"git {args[0]} falló: {detalle}")
    return (r.stdout or "").strip()


def _opcional(args: list[str], cwd: str) -> str | None:
    try:
        return _git(args, cwd) or None
    except ErrorNodo:
        return None


def _es_repo(ruta: str) -> bool:
    return os.path.exists(os.path.join(ruta, ".git"))


def _tiene_commit(ruta: str, commit: str) -> bool:
    """¿El repositorio local ya conoce ese commit? (`cat-file -e` no imprime nada: no sirve `_opcional`)."""
    if not COMMIT.fullmatch(str(commit)) or not rutas.herramientas_desarrollo():
        return False
    try:
        r = subprocess.run(["git", "-c", "core.hooksPath=/dev/null", "cat-file", "-e", f"{commit}^{{commit}}"],
                           cwd=ruta, capture_output=True, text=True, timeout=60,
                           env={**os.environ, "LC_ALL": "C", "GIT_TERMINAL_PROMPT": "0"})
    except (OSError, subprocess.TimeoutExpired):
        return False
    return r.returncode == 0


def _info(ruta: str) -> dict:
    """Metadatos locales del nodo, sin red. `git=False` cuando no es un repositorio."""
    if not _es_repo(ruta):
        return {"git": False, "remoto": None, "rama": None, "commit": None, "etiqueta": None, "sucio": None,
                "fecha": None}
    remoto = _opcional(["config", "--get", "remote.origin.url"], ruta)
    rama = _opcional(["rev-parse", "--abbrev-ref", "HEAD"], ruta)
    commit = _opcional(["rev-parse", "HEAD"], ruta)
    etiqueta = _opcional(["describe", "--tags", "--exact-match", "HEAD"], ruta)
    sucio = bool(_opcional(["status", "--porcelain"], ruta))
    fecha = _opcional(["log", "-1", "--format=%cI", "HEAD"], ruta)
    return {"git": bool(remoto and commit), "remoto": remoto, "rama": rama, "commit": commit,
            "etiqueta": etiqueta, "sucio": sucio, "fecha": fecha}


def _requisitos(ruta: str) -> list[str]:
    archivo = os.path.join(ruta, "requirements.txt")
    try:
        with open(archivo, encoding="utf-8", errors="replace") as f:
            lineas = [" ".join(l.split())[:160] for l in f.read(MAX_REQUISITOS * 160).splitlines()]
    except OSError:
        return []
    return [l for l in lineas if l and not l.startswith("#")][:MAX_REQUISITOS]


def _buscar(ident: str, raiz: str) -> tuple[str, bool]:
    """(ruta real, habilitado) del nodo, esté encendido o apagado."""
    if not isinstance(ident, str) or not ID_SEGURO.fullmatch(ident):
        raise ErrorNodo("identificador de nodo no válido")
    for nombre, habilitado in ((ident, True), (ident + SUFIJO_APAGADO, False)):
        ruta = os.path.join(raiz, nombre)
        if os.path.isdir(ruta) and not os.path.islink(ruta):
            return ruta, habilitado
    raise ErrorNodo(f"el nodo «{ident}» no está en custom_nodes")


def instalados(raiz: str | None = None) -> list[dict]:
    """Inventario local de `custom_nodes`, ordenado por id. No ejecuta nada del nodo."""
    base = _raiz(raiz)
    if not os.path.isdir(base):
        return []
    salida = []
    for nombre in sorted(os.listdir(base)):
        ruta = os.path.join(base, nombre)
        if nombre.startswith(".") or nombre == "__pycache__" or not os.path.isdir(ruta) or os.path.islink(ruta):
            continue
        apagado = nombre.endswith(SUFIJO_APAGADO)
        ident = nombre[: -len(SUFIJO_APAGADO)] if apagado else nombre
        if not ID_SEGURO.fullmatch(ident):
            continue
        info = _info(ruta)
        salida.append({"id": ident, "carpeta": nombre, "habilitado": not apagado,
                       "requisitos": len(_requisitos(ruta)), **info})
    return salida


# ── canales y comprobación ───────────────────────────────────────────────────────────────────────────────────
def _clave(etiqueta: str) -> tuple:
    """Orden de versiones sin depender de `packaging`: números y, a igualdad, release > pre-release."""
    numeros = re.match(r"v?(\d+(?:\.\d+)*)", etiqueta)
    partes = [int(x) for x in numeros.group(1).split(".")] if numeros else []
    partes += [0] * (4 - len(partes))
    return tuple(partes[:4]) + (0 if PRE_RELEASE.search(etiqueta) else 1, etiqueta)


def _etiquetas(ruta: str) -> list[tuple[str, str]]:
    """Etiquetas del remoto con SU COMMIT. Las anotadas publican dos refs (`tag` y `tag^{}`): manda la pelada."""
    salida = _git(["ls-remote", "--tags", "origin"], ruta)
    directas, peladas = {}, {}
    for linea in salida.splitlines():
        sha, _, ref = linea.partition("\t")
        if not COMMIT.fullmatch(sha) or not ref.startswith("refs/tags/"):
            continue
        etiqueta = ref[len("refs/tags/"):]
        if etiqueta.endswith("^{}"):
            peladas[etiqueta[:-3]] = sha
        elif VERSION.fullmatch(etiqueta):
            directas[etiqueta] = sha
    return [(etiqueta, peladas.get(etiqueta) or sha) for etiqueta, sha in directas.items()]


def comprobar(ident: str, *, canal: str = "estable", raiz: str | None = None) -> dict:
    """Última versión del nodo que ofrece su canal. Solo metadatos (`git ls-remote`), sin tocar el árbol."""
    if canal not in CANALES:
        return {"version_contrato": VERSION_CONTRATO, "id": ident, "estado": "error",
                "error": {"codigo": "canal", "mensaje": f"canal no válido: {canal}"}}
    base = _raiz(raiz)
    try:
        ruta, _ = _buscar(ident, base)
    except ErrorNodo as e:
        return {"version_contrato": VERSION_CONTRATO, "id": ident, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": str(e)}}
    info = _info(ruta)
    if not info["git"] or not info["remoto"]:
        return {"version_contrato": VERSION_CONTRATO, "id": ident, "canal": canal, "estado": "sin_origen",
                "instalada": info["etiqueta"] or (info["commit"] or "")[:12] or None, "disponible": None,
                "detalle": "el nodo no es un repositorio git con remoto: no hay versiones que comprobar"}
    try:
        etiquetas = _etiquetas(ruta)
    except ErrorNodo as e:
        return {"version_contrato": VERSION_CONTRATO, "id": ident, "canal": canal, "estado": "error",
                "instalada": info["etiqueta"] or (info["commit"] or "")[:12] or None, "disponible": None,
                "error": {"codigo": "red", "mensaje": str(e)}}
    utiles = [t for t in etiquetas if canal == "beta" or not PRE_RELEASE.search(t[0])]
    instalada = info["etiqueta"] or (info["commit"] or "")[:12] or None
    if utiles:
        etiqueta, sha = max(utiles, key=lambda t: _clave(t[0]))
        al_dia = bool(info["commit"] and info["commit"] == sha)
        return {"version_contrato": VERSION_CONTRATO, "id": ident, "canal": canal,
                "estado": "al_dia" if al_dia else "actualizacion", "instalada": instalada,
                "disponible": None if al_dia else etiqueta, "commit": sha, "publicado": None}
    if canal == "beta":
        head = _git(["ls-remote", "origin", "HEAD"], ruta).split()
        sha = head[0] if head and COMMIT.fullmatch(head[0]) else None
        if not sha:
            return {"version_contrato": VERSION_CONTRATO, "id": ident, "canal": canal, "estado": "sin_datos",
                    "instalada": instalada, "disponible": None,
                    "detalle": "el remoto no publica una cabeza legible"}
        al_dia = bool(info["commit"] and info["commit"] == sha)
        return {"version_contrato": VERSION_CONTRATO, "id": ident, "canal": canal,
                "estado": "al_dia" if al_dia else "actualizacion", "instalada": instalada,
                "disponible": None if al_dia else f"c-{sha[:7]}", "commit": sha, "publicado": None,
                "detalle": None if al_dia else "rama (el nodo no publica etiquetas)"}
    return {"version_contrato": VERSION_CONTRATO, "id": ident, "canal": canal, "estado": "sin_datos",
            "instalada": instalada, "disponible": None,
            "detalle": "sin etiquetas estables; usa el canal Beta o fija un commit"}


# ── snapshots ───────────────────────────────────────────────────────────────────────────────────────────────
def _comfyui(raiz: str) -> dict | None:
    padre = os.path.dirname(os.path.realpath(raiz))
    if not _es_repo(padre):
        return None
    return {"commit": _opcional(["rev-parse", "HEAD"], padre),
            "etiqueta": _opcional(["describe", "--tags", "--exact-match", "HEAD"], padre),
            "sucio": bool(_opcional(["status", "--porcelain"], padre))}


def snapshot(*, raiz: str | None = None, estado_dir: str | None = None, motivo: str = "") -> dict:
    """Guarda el conjunto de nodos (commit, remoto y encendido) antes de tocar nada."""
    base = _raiz(raiz)
    payload = {"version_contrato": VERSION_CONTRATO, "categoria": "nodo", "creado": _iso(),
               "raiz": os.path.basename(os.path.realpath(base)), "nodos": instalados(base),
               "comfyui": _comfyui(base), "motivo": " ".join(str(motivo).split())[:200]}
    huella = _huella(payload)
    sid = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime()) + "-" + huella[:8]
    carpeta = _dir_estado(estado_dir)
    os.makedirs(carpeta, exist_ok=True)
    sello = sid.rsplit("-", 1)[0]
    for intento in range(256):
        sid = f"{sello}-{huella[:6]}{intento:02x}"
        ruta = os.path.join(carpeta, sid + ".json")
        if not os.path.exists(ruta):
            break
    util.guardar_json(ruta, {**payload, "id": sid, "huella": huella})
    _podar(carpeta)
    return {"version_contrato": VERSION_CONTRATO, "id": sid, "creado": payload["creado"], "huella": huella,
            "nodos": len(payload["nodos"]), "comfyui": payload["comfyui"], "archivo": sid + ".json"}


def _podar(carpeta: str) -> None:
    try:
        archivos = sorted((os.path.join(carpeta, n) for n in os.listdir(carpeta) if n.endswith(".json")),
                          key=os.path.getmtime, reverse=True)
    except OSError:
        return
    for viejo in archivos[MAX_SNAPSHOTS:]:
        try:
            os.remove(viejo)
        except OSError:
            pass


def leer_snapshot(snapshot_id: str, estado_dir: str | None = None) -> dict:
    if not isinstance(snapshot_id, str) or not SNAPSHOT_ID.fullmatch(snapshot_id):
        raise ErrorNodo("identificador de snapshot no válido")
    ruta = os.path.join(_dir_estado(estado_dir), snapshot_id + ".json")
    try:
        with open(ruta, encoding="utf-8") as f:
            payload = json.load(f)
    except (OSError, ValueError) as e:
        raise ErrorNodo(f"no se puede leer el snapshot {snapshot_id}") from e
    if not isinstance(payload, dict) or payload.get("huella") != _huella(payload):
        raise ErrorNodo("el snapshot no cuadra con su huella: no se usa")
    return payload


def historial(*, estado_dir: str | None = None, elemento: str | None = None, limite: int = 20) -> list[dict]:
    carpeta = _dir_estado(estado_dir)
    try:
        nombres = sorted((n for n in os.listdir(carpeta) if n.endswith(".json")), reverse=True)
    except OSError:
        return []
    salida = []
    for nombre in nombres:
        try:
            with open(os.path.join(carpeta, nombre), encoding="utf-8") as f:
                p = json.load(f)
        except (OSError, ValueError):
            continue
        if not isinstance(p, dict) or p.get("huella") != _huella(p):
            continue
        ids = {n.get("id") for n in p.get("nodos") or [] if isinstance(n, dict)}
        if elemento and elemento not in ids:
            continue
        salida.append({"id": p.get("id"), "creado": p.get("creado"), "motivo": p.get("motivo"),
                       "nodos": len(ids), "huella": p.get("huella")})
        if len(salida) >= max(1, int(limite)):
            break
    return salida


# ── prueba de humo ──────────────────────────────────────────────────────────────────────────────────────────
def humo(ruta: str) -> tuple[bool, str]:
    """Compila los `.py` del nodo sin importarlos (importarlos ejecutaría código del tercero)."""
    fallos, total = [], 0
    for actual, dirs, archivos in os.walk(ruta):
        dirs[:] = [d for d in dirs if d not in (".git", "__pycache__", "venv", ".venv")]
        for nombre in archivos:
            if not nombre.endswith(".py"):
                continue
            total += 1
            ruta_py = os.path.join(actual, nombre)
            try:
                with open(ruta_py, encoding="utf-8", errors="replace") as f:
                    compile(f.read(), ruta_py, "exec")
            except (OSError, SyntaxError) as e:
                fallos.append(f"{os.path.relpath(ruta_py, ruta)}: {type(e).__name__}")
    if fallos:
        return False, ("no compila: " + "; ".join(fallos[:5]))[:300]
    return True, f"{total} archivos Python compilan"


def _medir(smoke, ruta: str) -> tuple[bool, str]:
    try:
        r = smoke(ruta) if smoke else humo(ruta)
    except Exception as error:   # noqa: BLE001 — un smoke roto es un smoke fallido, no una excepción suelta
        return False, f"{type(error).__name__}: {str(error)[:200]}"
    if isinstance(r, tuple) and len(r) == 2:
        return bool(r[0]), str(r[1])[:300]
    if isinstance(r, dict):
        return bool(r.get("ok")), str(r.get("detalle") or "")[:300]
    return bool(r), "prueba de humo" if r else "la prueba de humo no pasó"


# ── cambios ─────────────────────────────────────────────────────────────────────────────────────────────────
def _resolver_commit(ruta: str, ref: str) -> str:
    if COMMIT.fullmatch(ref):
        candidato = ref
    elif REF_SEGURA.fullmatch(ref) and not ref.startswith("-"):
        candidato = _git(["rev-parse", f"{ref}^{{commit}}"], ruta)
    else:
        raise ErrorNodo("referencia no válida")
    if not COMMIT.fullmatch(candidato):
        raise ErrorNodo("la referencia no resuelve a un commit")
    _git(["cat-file", "-e", f"{candidato}^{{commit}}"], ruta)
    return candidato


def actualizar(ident: str, *, canal: str = "estable", destino: str | None = None, raiz: str | None = None,
               smoke=None, estado_dir: str | None = None) -> dict:
    """Actualiza UN nodo con snapshot previo, prueba de humo y vuelta automática al commit anterior."""
    base = _raiz(raiz)
    try:
        ruta, _ = _buscar(ident, base)
        info = _info(ruta)
        if not info["git"]:
            raise ErrorNodo("el nodo no es un repositorio git: no se actualiza")
        if info["sucio"]:
            raise ErrorNodo("el nodo tiene cambios locales sin confirmar: no se toca")
    except ErrorNodo as e:
        return {"version_contrato": VERSION_CONTRATO, "id": ident, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": str(e)}}
    antes_requisitos = _requisitos(ruta)
    cambiado = False
    try:
        _git(["fetch", "--tags", "--prune", "origin"], ruta)
        elegido = comprobar(ident, canal=canal, raiz=base)
        ref = destino or elegido.get("disponible")
        if not ref:
            return {"version_contrato": VERSION_CONTRATO, "id": ident, "estado": elegido.get("estado") or "sin_datos",
                    "instalada": info["etiqueta"] or (info["commit"] or "")[:12],
                    "detalle": elegido.get("detalle"), "error": elegido.get("error")}
        commit = _resolver_commit(ruta, ref)
        if commit == info["commit"]:
            return {"version_contrato": VERSION_CONTRATO, "id": ident, "estado": "al_dia",
                    "de": info["etiqueta"] or (info["commit"] or "")[:12],
                    "a": info["etiqueta"] or (info["commit"] or "")[:12]}
        previo = snapshot(raiz=base, estado_dir=estado_dir, motivo=f"antes de actualizar {ident}")
        _git(["checkout", "--detach", commit], ruta)
        cambiado = True
        ok, detalle = _medir(smoke, ruta)
        if not ok:
            if info["commit"]:
                _git(["checkout", "--detach", info["commit"]], ruta)
            return {"version_contrato": VERSION_CONTRATO, "id": ident, "estado": "fallido", "revertido": True,
                    "de": info["etiqueta"] or (info["commit"] or "")[:12], "a": ref,
                    "commit": info["commit"], "snapshot": previo,
                    "prueba": {"ok": False, "detalle": detalle},
                    "error": {"codigo": "humo", "mensaje": f"la prueba de humo no pasó ({detalle}); se volvió a "
                                                          f"{info['etiqueta'] or info['commit'][:12]}"}}
        despues = _requisitos(ruta)
        anadidos = [r for r in despues if r not in antes_requisitos]
        quitados = [r for r in antes_requisitos if r not in despues]
        return {"version_contrato": VERSION_CONTRATO, "id": ident, "estado": "completado", "revertido": False,
                "de": info["etiqueta"] or (info["commit"] or "")[:12], "a": ref, "commit": commit,
                "snapshot": previo, "prueba": {"ok": True, "detalle": detalle},
                "requisitos": {"anadidos": anadidos, "quitados": quitados, "instalados": False,
                               "nota": ("requirements.txt cambió: instálalo desde el gestor de runtimes con su "
                                        "snapshot" if anadidos or quitados else "sin cambios de dependencias")}}
    except ErrorNodo as e:
        if info["commit"] and _opcional(["rev-parse", "HEAD"], ruta) != info["commit"]:
            try:
                _git(["checkout", "--detach", info["commit"]], ruta)
            except ErrorNodo:
                pass
        return {"version_contrato": VERSION_CONTRATO, "id": ident, "estado": "fallido", "revertido": cambiado,
                "de": info["etiqueta"] or (info["commit"] or "")[:12],
                "snapshot": previo if cambiado else None,
                "error": {"codigo": "git", "mensaje": str(e)}}


def restaurar(snapshot_id: str, *, raiz: str | None = None, smoke=None,
              estado_dir: str | None = None) -> dict:
    """Devuelve el conjunto de nodos a los commits y al encendido de un snapshot, con prueba y vuelta atrás."""
    base = _raiz(raiz)
    try:
        payload = leer_snapshot(snapshot_id, estado_dir)
    except ErrorNodo as e:
        return {"version_contrato": VERSION_CONTRATO, "estado": "error", "snapshot": snapshot_id,
                "error": {"codigo": "snapshot", "mensaje": str(e)}}
    if os.path.basename(os.path.realpath(base)) != payload.get("raiz"):
        return {"version_contrato": VERSION_CONTRATO, "estado": "error", "snapshot": snapshot_id,
                "error": {"codigo": "raiz", "mensaje": "el snapshot es de otra carpeta custom_nodes"}}
    previo = snapshot(raiz=base, estado_dir=estado_dir, motivo=f"antes de restaurar {snapshot_id}")
    tocados, restaurados, omitidos, fallos = [], [], [], []
    for nodo in payload.get("nodos") or []:
        if not isinstance(nodo, dict):
            continue
        ident, commit = nodo.get("id"), nodo.get("commit")
        if not ident or not commit or not COMMIT.fullmatch(str(commit)):
            omitidos.append({"id": ident, "motivo": "sin commit en el snapshot"})
            continue
        try:
            ruta, _ = _buscar(str(ident), base)
        except ErrorNodo:
            omitidos.append({"id": ident, "motivo": "ya no está en custom_nodes"})
            continue
        info = _info(ruta)
        if not info["git"]:
            omitidos.append({"id": ident, "motivo": "ya no es un repositorio git"})
            continue
        if info["sucio"]:
            fallos.append({"id": ident, "motivo": "tiene cambios locales sin confirmar"})
            continue
        try:
            tocados.append((ident, ruta, info["commit"]))
            if not _tiene_commit(ruta, str(commit)):
                _git(["fetch", "--tags", "--prune", "origin"], ruta)
            destino = _resolver_commit(ruta, str(commit))
            _git(["checkout", "--detach", destino], ruta)
            ok, detalle = _medir(smoke, ruta)
            if not ok:
                raise ErrorNodo(f"la prueba de humo no pasó ({detalle})")
            restaurados.append(ident)
        except ErrorNodo as e:
            fallos.append({"id": ident, "motivo": str(e)[:200]})
    if fallos:
        for ident, ruta, commit in tocados:
            if not commit:
                continue
            try:
                _git(["checkout", "--detach", commit], ruta)
            except ErrorNodo:
                pass
        return {"version_contrato": VERSION_CONTRATO, "estado": "fallido", "revertido": True,
                "snapshot": snapshot_id, "snapshot_previo": previo, "restaurados": [],
                "revertidos": [i for i, _r, _c in tocados], "omitidos": omitidos, "fallos": fallos,
                "error": {"codigo": "humo", "mensaje": "no se pudo restaurar el conjunto; cada nodo volvió a su "
                                                       "commit anterior"}}
    fallos_flags = []
    for nodo in payload.get("nodos") or []:
        if not isinstance(nodo, dict) or nodo.get("id") not in restaurados:
            continue
        try:
            _fijar_encendido(str(nodo["id"]), bool(nodo.get("habilitado")), base)
        except ErrorNodo as e:
            fallos_flags.append({"id": nodo.get("id"), "motivo": str(e)[:200]})
    return {"version_contrato": VERSION_CONTRATO, "estado": "completado" if not fallos_flags else "parcial",
            "revertido": False, "snapshot": snapshot_id, "snapshot_previo": previo,
            "restaurados": restaurados, "omitidos": omitidos, "fallos": fallos_flags}


def _fijar_encendido(ident: str, encendido: bool, base: str) -> bool:
    """Renombra entre `nodo` y `nodo.disabled` (el bypass de ComfyUI, sin borrar nada)."""
    for nombre, actual in ((ident, True), (ident + SUFIJO_APAGADO, False)):
        ruta = os.path.join(base, nombre)
        if actual == encendido or not os.path.isdir(ruta) or os.path.islink(ruta):
            continue
        destino = os.path.join(base, ident if encendido else ident + SUFIJO_APAGADO)
        if os.path.lexists(destino):
            raise ErrorNodo(f"no se puede renombrar {nombre}: {os.path.basename(destino)} ya existe")
        os.rename(ruta, destino)
        return True
    return False


def apagar(ident: str, *, raiz: str | None = None) -> dict:
    return _cambiar_encendido(ident, False, raiz)


def encender(ident: str, *, raiz: str | None = None) -> dict:
    return _cambiar_encendido(ident, True, raiz)


def _cambiar_encendido(ident: str, encendido: bool, raiz: str | None) -> dict:
    base = _raiz(raiz)
    try:
        _buscar(ident, base)
        cambiado = _fijar_encendido(ident, encendido, base)
    except ErrorNodo as e:
        return {"version_contrato": VERSION_CONTRATO, "id": ident, "estado": "error",
                "error": {"codigo": "entrada", "mensaje": str(e)}}
    return {"version_contrato": VERSION_CONTRATO, "id": ident,
            "estado": "completado" if cambiado else "al_dia", "habilitado": encendido,
            "detalle": None if cambiado else "ya estaba así"}


# ── CLI de diagnóstico (sin red salvo `comprobar`) ───────────────────────────────────────────────────────────
def _main(argv: list[str]) -> int:
    import argparse
    a = argparse.ArgumentParser(description="Nodos de ComfyUI: inventario, comprobación y snapshots")
    a.add_argument("verbo", choices=("instalados", "comprobar", "snapshot", "historial", "restaurar"))
    a.add_argument("id", nargs="?")
    a.add_argument("--canal", default="estable", choices=CANALES)
    arg = a.parse_args(argv)
    if arg.verbo == "instalados":
        salida = instalados()
    elif arg.verbo == "comprobar":
        salida = comprobar(arg.id or "", canal=arg.canal)
    elif arg.verbo == "snapshot":
        salida = snapshot(motivo="manual")
    elif arg.verbo == "historial":
        salida = historial(elemento=arg.id)
    else:
        salida = restaurar(arg.id or "")
    print(json.dumps(salida, indent=2, ensure_ascii=False))
    return 0 if not (isinstance(salida, dict) and salida.get("estado") == "error") else 1


if __name__ == "__main__":
    raise SystemExit(_main(__import__("sys").argv[1:]))
