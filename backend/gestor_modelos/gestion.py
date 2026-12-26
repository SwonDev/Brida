"""Gestión de modelos desde el Inventario: tamaño, eliminar, respaldar, restaurar, mover y verificar.

Reglas de seguridad:

- El objetivo es el MODELO, no la carpeta. Del catálogo solo cuentan los campos de carga útil (`CAMPOS_PESOS`, en la
  raíz, en `respaldo` y en cada `motores.*`); `binario`, `entorno`, `extra_args` y el resto nunca se tocan. Cada
  referencia se resuelve a su conjunto exacto de archivos: un GGUF suelto (con sus partes `-0000N-of-0000M`), una
  carpeta MLX o un snapshot de Hugging Face con los blobs a los que apuntan sus enlaces.
- Un archivo compartido (mismo dev+inode) con otro modelo del catálogo, con otra revisión o con otro archivo del mismo
  repo, o con más de un enlace duro, nunca se borra ni se mueve.
- Contención: todo `realpath` que se toque está dentro de `raiz()` (la raíz configurada; en pruebas, una carpeta del
  sandbox). Un enlace del árbol del modelo que sale de la raíz rechaza la operación entera. Un campo del catálogo que
  apunta fuera (p. ej. la receta de lanzamiento de Strata) se excluye, se informa y no se toca.
- Uso real: Inkling protegido por patrón; modelo cargado o trabajando según el estado del servidor
  (`estado.estado_menu`); archivo abierto por un proceso o repo usado por generación, con `limpieza.en_uso`.
- Toda operación con efecto exige un token emitido por `impacto` y ligado al objetivo y a su huella (archivos con
  dev/ino/tamaño/mtime, unidades, consumidores, modo y destino). Si algo cambia, el token deja de valer. Un solo uso.
- La Papelera es la del sistema: el backend entrega las rutas exactas, la app las recicla con `NSWorkspace.recycle`
  y el backend cierra la operación (comprueba que ya no están, limpia residuos de HF y da de baja el catálogo).

Respaldar, restaurar y mover son trabajos (`trabajos`), con progreso y cancelación (SIGTERM entre trozos).
"""
from __future__ import annotations

import contextlib
import datetime as _dt
import errno
import fnmatch
import hashlib
import json
import os
import re
import secrets
import shutil
import signal
import stat
import sys
import time

from . import bibliotecas, cache_hf, idioma, pesos_en_uso, rutas, util
from .almacenamiento_config import nombre_visible

VERSION_CONTRATO = 1
CAMPOS_PESOS = ("pesos", "ruta", "mmproj", "draft", "draft_gguf", "candidatos")
CLAVES_EJECUCION = frozenset({"binario", "entorno", "extra_args"})
# Órdenes de ejecución que nunca sobreviven dentro de `respaldo`, a cualquier profundidad: `respaldo` solo valida sus
# claves de primer nivel, así que sin este filtro un `wrapper`/`python` anidado llegaba al override.
CLAVES_EJECUCION_ANIDADAS = frozenset({"wrapper", "python"})
CLAVES_OVERRIDE = frozenset({
    "adicional", "aliases", "ambiguo", "cache_type_k", "cache_type_v", "candidatos", "compactar_en",
    "compartido", "contexto", "contexto_max", "draft", "draft_gguf", "espera_s", "exclusivo",
    "flash_attn", "guardia_gb", "kv_fuente", "kv_kib_por_token", "medir", "mmproj", "motor",
    "motor_elegido", "motores", "n_gpu_layers", "nombre", "notas", "origen_ajustes", "origen_descarga", "origen_motor", "parallel_slots",
    "pesos", "pesos_gib", "razonamiento_plantilla", "requiere_fork", "reserva_memoria_gib", "respaldo", "ruta", "sampling",
    "sampling_fuente", "spec_type", "tok_s_medido", "ventana_harness", "vision",
})
CLAVES_MOTOR = frozenset({
    "binario", "bloqueo", "cache_type_k", "cache_type_v", "compactar_en", "contexto", "contexto_max",
    "draft", "draft_cache_type_k", "draft_cache_type_v", "draft_gguf", "draft_n_gpu_layers", "entorno",
    "espera_s", "exclusivo", "experimental", "extra_args", "flash_attn", "guardia_gb", "kv_fuente",
    "kv_kib_por_token", "max_memoria", "medir", "mmproj", "modelo_hf", "modelo_magnitude",
    "modelo_ollama", "motor", "n_gpu_layers", "notas", "parallel_slots", "pesos", "pesos_gib",
    "requiere_fork", "reserva_memoria_gib", "revision", "ruta", "sampling", "spec_type", "threads", "tok_s_medido",
    "ventana_harness", "vision",
})
PROTEGIDOS = ("inkling*",)
# Raíces estructurales de la raíz de datos (<datos>/AI) que ninguna operación puede tomar como «el modelo».
ESTRUCTURALES = frozenset({".", "huggingface", "huggingface/hub", "models", "models/restaurados", "runtimes",
                           "imagen", "adaptadores", "ollama", "comfyui", "generaciones", "strata-components",
                           "splash", "mtp", "mtplx", "packs"})
# Subárboles que nunca son pesos gestionables (motores instalados y el almacén de Ollama).
SUBARBOLES_AJENOS = ("runtimes", "ollama")
RE_IDENT = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
RE_IDENT_HF = re.compile(
    r"^hf:(?P<org>[A-Za-z0-9][A-Za-z0-9._-]*)/(?P<repo>[A-Za-z0-9][A-Za-z0-9._-]*)(?:@(?P<rev>[A-Za-z0-9._-]{1,128}))?$"
)
RE_SEGMENTO_RUTA = re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._+-]{0,127}$")
RE_SNAPSHOT = re.compile(r"^(?P<repo>.*/models--[^/]+)/snapshots/(?P<rev>[^/]+)(?:/(?P<sub>.+))?$")
RE_PARTE = re.compile(r"^(?P<base>.+)-(?P<n>\d{5})-of-(?P<m>\d{5})(?P<ext>\.gguf)$")
RE_SHA = re.compile(r"^[0-9a-f]{64}$")
RE_CLAVE_SECRETA = re.compile(r"(token|secret|password|passwd|clave|api[_-]?key|authorization|cookie)", re.I)
EXT_PESOS = (".gguf", ".safetensors", ".bin", ".pt", ".pth", ".npz", ".onnx", ".ckpt", ".mlx", ".pte", ".mlpackage")
TROZO = 8 * 1024 ** 2
VIDA_TOKEN_S = 15 * 60
MARGEN_ESPACIO = 256 * 1024 ** 2
FORMATO_RESPALDO = "brida-respaldo"
SUFIJO_PAQUETE = ".brida-respaldo"
TIPOS = {"eliminar": "gestion_eliminar", "respaldar": "gestion_respaldar", "restaurar": "gestion_restaurar",
         "mover": "gestion_mover"}
TIPOS_TRABAJO = frozenset(TIPOS.values())
MODOS_ELIMINAR = ("papelera", "definitivo")
ARRANQUE_MAX_S = 120
# Directorios del sistema donde nunca se escribe un respaldo.
PROHIBIDOS_DESTINO = ("/System", "/Library", "/usr", "/bin", "/sbin", "/private", "/etc", "/var", "/Applications",
                      "/opt", "/cores", "/dev")


class Rechazo(Exception):
    """Operación rechazada con un código estable y un mensaje para la persona."""

    def __init__(self, codigo: str, mensaje: str, datos: dict | None = None):
        super().__init__(mensaje)
        self.codigo, self.mensaje, self.datos = codigo, mensaje, datos


class Cancelado(Exception):
    pass


# ── Raíz y contención ─────────────────────────────────────────────────────────────────────────────────────────
def raiz() -> str:
    """Raíz de los modelos. En pruebas (GESTOR_PRUEBA) es SIEMPRE `<sandbox>/AI`: ninguna prueba alcanza los reales."""
    if rutas.aislado():
        return os.path.realpath(os.path.join(rutas.PRUEBA, "AI"))
    return os.path.realpath(rutas.NVME)


def _dentro(real: str, base: str) -> bool:
    try:
        return os.path.commonpath((real, base)) == base
    except ValueError:
        return False


def _rel_raiz(real: str) -> str:
    return os.path.relpath(real, raiz())


def _estructural(real: str) -> bool:
    rel = _rel_raiz(real)
    return rel in ESTRUCTURALES or rel.split(os.sep)[0] in SUBARBOLES_AJENOS


def _lexica(ruta: str) -> str:
    """Ruta con los directorios resueltos y el último componente sin resolver (un archivo de un snapshot es un enlace
    a su blob y tiene que seguir siendo el archivo del snapshot)."""
    return os.path.join(os.path.realpath(os.path.dirname(ruta)), os.path.basename(ruta))


def _ident_valido(ident) -> str:
    if not isinstance(ident, str) or not (1 <= len(ident) <= 256) or "\x00" in ident:
        raise Rechazo("id_invalido", "identificador de modelo no válido")
    if RE_IDENT.match(ident):
        return ident
    m_hf = RE_IDENT_HF.match(ident)
    if m_hf:
        partes_hf = (m_hf["org"], m_hf["repo"], m_hf["rev"])
        if all(p is None or (p not in (".", "..") and ".." not in p) for p in partes_hf):
            return ident
        raise Rechazo("id_invalido", "identificador de modelo no válido")
    if "/" in ident and not ident.startswith(("/", "~")):
        partes = ident.split("/")
        if len(partes) >= 2 and all(
            p not in ("", ".", "..") and RE_SEGMENTO_RUTA.match(p) for p in partes
        ):
            return ident
    raise Rechazo("id_invalido", "identificador de modelo no válido")


def _slug_archivo(ident: str) -> str:
    """Nombre de archivo seguro para cerrojos y paquetes: idéntico al `ident` si es simple, acotado con hash si lleva `/`."""
    if RE_IDENT.match(ident):
        return ident
    base = re.sub(r"[^A-Za-z0-9._-]+", "_", ident).strip("._-")[:64] or "modelo"
    sufijo = hashlib.sha256(ident.encode("utf-8")).hexdigest()[:8]
    return f"{base}-{sufijo}"


def _registro_motores() -> dict:
    from . import motores
    return motores.registro()


def _snapshot_hf(org: str, repo: str, rev: str | None = None) -> str | None:
    base_hf = os.path.join(raiz(), "huggingface", "hub")
    if not os.path.isdir(base_hf):
        return None
    repo_dir = os.path.join(base_hf, f"models--{org}--{repo}")
    snaps_dir = os.path.join(repo_dir, "snapshots")
    if not os.path.isdir(snaps_dir):
        return None
    candidatos: list[str] = []
    if rev:
        candidatos.append(os.path.join(snaps_dir, rev))
    else:
        ref_main = os.path.join(repo_dir, "refs", "main")
        if os.path.isfile(ref_main):
            try:
                with open(ref_main, encoding="utf-8") as fh:
                    ref_rev = fh.read().strip()
                if ref_rev:
                    candidatos.append(os.path.join(snaps_dir, ref_rev))
            except OSError:
                pass
        try:
            for nombre in sorted(os.listdir(snaps_dir)):
                if nombre not in (".", ".."):
                    candidatos.append(os.path.join(snaps_dir, nombre))
        except OSError:
            pass
    base_real = os.path.realpath(base_hf)
    for cand in candidatos:
        if os.path.isdir(cand) and _dentro(os.path.realpath(cand), base_real):
            return cand
    return None


def _spec_inventario(ident: str) -> dict | None:
    """Resuelve modelos del inventario que no están en `modelos-locales.json`:
    Civitai/ComfyUI (ruta relativa bajo `comfyui/models`), HF/MLX (`hf:org/repo@rev`) y servicios/runtimes."""
    m_hf = RE_IDENT_HF.match(ident)
    if m_hf:
        snap = _snapshot_hf(m_hf["org"], m_hf["repo"], m_hf["rev"])
        if snap:
            return {"nombre": f"{m_hf['org']}/{m_hf['repo']}", "ruta": snap}
        return None
    # Recursos de imagen/ComfyUI: el id es la ruta relativa a `imagen` (o a
    # `comfyui/models`), con carpeta o sin ella. El archivo puede ser un enlace
    # a la caché de HF dentro de la raíz, que es como lo instala el gestor. Un
    # enlace de CARPETA no sale nunca de su carpeta de procedencia: seguirlo
    # convertiría en «propio» el contenido real de otro modelo y Eliminar o
    # Mover lo borrarían o moverían en lugar del enlace.
    for base_comfy in (os.path.join(raiz(), "imagen"), os.path.join(raiz(), "comfyui", "models")):
        if not os.path.isdir(base_comfy):
            continue
        ruta = os.path.join(base_comfy, ident)
        if not os.path.lexists(ruta):
            continue
        base_real = os.path.realpath(base_comfy)
        lex = _lexica(ruta)
        real = os.path.realpath(ruta)
        if not _dentro(lex, base_real):
            raise Rechazo("id_invalido", f"«{ident}» sale de {base_real}: no es un recurso de esa carpeta")
        if not _dentro(real, raiz()):
            raise Rechazo("id_invalido", f"«{ident}» enlaza fuera de {raiz()} ({real}): no se sigue")
        rel = _rel_raiz(real)
        if rel in ESTRUCTURALES or rel.split(os.sep)[0] in SUBARBOLES_AJENOS:
            raise Rechazo("id_invalido", f"«{ident}» apunta a {rel}, una carpeta ajena al recurso")
        if os.path.islink(ruta) and os.path.isdir(real) and not _dentro(real, base_real):
            raise Rechazo("id_invalido", f"«{ident}» es un enlace a la carpeta {real}, que no es de este "
                                         "recurso: no se siguen enlaces de carpeta a otros modelos")
        spec = {"nombre": os.path.basename(ident), "motor": "comfyui", "ruta": ruta}
        if ident.startswith("loras/") and os.path.abspath(base_comfy) == os.path.abspath(os.path.join(raiz(), "imagen")):
            # Una LoRA y sus sidecars de procedencia forman una sola unidad de biblioteca.
            payload = [ruta]
            for sufijo in (".civitai.json", ".hf.json"):
                sidecar = ruta + sufijo
                if not os.path.lexists(sidecar):
                    continue
                real_sidecar = _lexica(sidecar)
                if not _dentro(real_sidecar, base_real) or not _dentro(os.path.realpath(sidecar), raiz()):
                    raise Rechazo("id_invalido", f"la ficha de «{ident}» sale de la biblioteca local")
                payload.append(sidecar)
            spec["pesos"] = payload
        return spec
    if "/" in ident:
        return None
    try:
        reg = _registro_motores() or {}
    except Exception:  # noqa: BLE001
        return None
    for motor_id, mspec in reg.items():
        if not isinstance(mspec, dict):
            continue
        mod = mspec.get("modelo")
        if isinstance(mod, dict) and mod.get("id") == ident:
            ruta_mod = mod.get("ruta")
            if isinstance(ruta_mod, str) and ruta_mod:
                exp = os.path.expanduser(ruta_mod)
                if os.path.lexists(exp) and _dentro(os.path.realpath(exp), raiz()):
                    return {"nombre": mod.get("nombre") or ident, "motor": motor_id, "ruta": exp}
            pesos_mod = mod.get("pesos")
            if isinstance(pesos_mod, str) and "/" in pesos_mod:
                org, repo = pesos_mod.split("/", 1)
                snap = _snapshot_hf(org, repo)
                if snap:
                    return {"nombre": mod.get("nombre") or ident, "motor": motor_id, "ruta": snap}
        for conocido in mspec.get("modelos_conocidos") or []:
            if not isinstance(conocido, dict) or conocido.get("id") != ident:
                continue
            repo_conocido = conocido.get("repo")
            snaps: list[str] = []
            for p in mspec.get("pesos") or []:
                if not isinstance(p, dict):
                    continue
                r = p.get("repo")
                if not isinstance(r, str) or "/" not in r:
                    continue
                if repo_conocido and r != repo_conocido:
                    continue
                org, repo = r.split("/", 1)
                snap = _snapshot_hf(org, repo, p.get("commit"))
                if snap and snap not in snaps:
                    snaps.append(snap)
            if not snaps and isinstance(repo_conocido, str) and "/" in repo_conocido:
                org, repo = repo_conocido.split("/", 1)
                snap = _snapshot_hf(org, repo)
                if snap:
                    snaps.append(snap)
            if snaps:
                campo = {"ruta": snaps[0]} if len(snaps) == 1 else {"candidatos": snaps}
                return {"nombre": conocido.get("nombre") or ident, "motor": motor_id, **campo}
    return None


def protegido(ident: str) -> bool:
    return any(fnmatch.fnmatch(ident.lower(), p) for p in PROTEGIDOS)


# ── Catálogo ──────────────────────────────────────────────────────────────────────────────────────────────────
def _catalogo() -> dict:
    datos = util.leer_json(rutas.CATALOGO, {}) or {}
    modelos = datos.get("modelos", datos) if isinstance(datos, dict) else {}
    return {k: v for k, v in modelos.items() if isinstance(k, str) and isinstance(v, dict)}


def _overrides() -> dict:
    datos = util.leer_json(rutas.OVERRIDES, {}) or {}
    return datos if isinstance(datos, dict) else {}


def _spec(ident: str) -> dict:
    spec = _catalogo().get(ident)
    if spec is None:
        spec = _overrides().get(ident)
    if spec is None:
        spec = _spec_inventario(ident)
    if not isinstance(spec, dict):
        raise Rechazo("modelo_no_encontrado", f"«{ident}» no está en el catálogo")
    return spec


def _referencias(spec: dict) -> list[tuple[str, str]]:
    """(campo, valor) de cada ruta de carga útil del modelo: raíz, `respaldo` y `motores.*`."""
    refs: list[tuple[str, str]] = []

    def campos(d: dict, prefijo: str) -> None:
        for campo in CAMPOS_PESOS:
            v = d.get(campo)
            for x in (v if isinstance(v, list) else [v]):
                if isinstance(x, str) and x.startswith(("/", "~/")):
                    refs.append((prefijo + campo, x))

    campos(spec, "")
    if isinstance(spec.get("respaldo"), dict):
        campos(spec["respaldo"], "respaldo.")
    for motor, sub in (spec.get("motores") or {}).items() if isinstance(spec.get("motores"), dict) else []:
        if isinstance(sub, dict):
            campos(sub, f"motores.{motor}.")
    return refs


# ── Resolución del conjunto exacto de archivos ────────────────────────────────────────────────────────────────
def _partes(lex: str) -> list[str]:
    """Un GGUF partido se nombra por su primera parte: las hermanas `-0000N-of-0000M` van con él."""
    m = RE_PARTE.match(os.path.basename(lex))
    if not m:
        return [lex]
    carpeta, total = os.path.dirname(lex), int(m["m"])
    return [os.path.join(carpeta, f"{m['base']}-{i:05d}-of-{m['m']}{m['ext']}") for i in range(1, total + 1)]


def _clasificar(campo: str, valor: str) -> dict:
    """Unidad (hf | carpeta | archivo) de una referencia, o el motivo por el que queda fuera."""
    ruta = os.path.expanduser(valor)
    base = {"campo": campo, "valor": valor}
    if not os.path.lexists(ruta):
        return {**base, "motivo": "ausente"}
    real = os.path.realpath(ruta)
    if not _dentro(real, raiz()):
        return {**base, "motivo": "externa", "real": real}
    if _rel_raiz(real) in ESTRUCTURALES:
        return {**base, "motivo": "estructural", "real": real}
    if _rel_raiz(real).split(os.sep)[0] in SUBARBOLES_AJENOS:
        return {**base, "motivo": "ajena", "real": real}   # Ollama o un motor: no es el modelo gestionado
    absoluta = os.path.abspath(ruta)
    if _dentro(absoluta, raiz()):
        # Un enlace de carpeta (el último tramo o una carpeta intermedia) no sale nunca de su árbol de primer
        # nivel dentro de la raíz. Seguirlo fuera de él haría que el contenido real de otro modelo contara como
        # propio y que Eliminar o Mover lo tocaran en lugar del enlace.
        tope = os.path.join(raiz(), _rel_raiz(absoluta).split(os.sep)[0])
        padre = os.path.realpath(os.path.dirname(absoluta))
        if not _dentro(padre, tope) or (os.path.isdir(real) and not _dentro(real, tope)):
            raise Rechazo("enlace_carpeta_ajena",
                          f"«{valor}» atraviesa una carpeta enlazada y sale de {tope} ({real}): no se sigue un "
                          "enlace de carpeta a otro modelo")
    lex = real if os.path.isdir(real) else _lexica(ruta)
    if not _dentro(lex, raiz()):
        lex = real   # un enlace de fuera (p. ej. ~/.minimax) que apunta a un archivo de la raíz: cuenta el archivo
    m = RE_SNAPSHOT.match(lex)
    if m:
        snapshot = os.path.join(m["repo"], "snapshots", m["rev"])
        entradas = None if not m["sub"] or os.path.isdir(lex) else _partes(lex)
        arbol = lex if os.path.isdir(lex) else None
        return {**base, "tipo": "hf", "top": snapshot, "repo": m["repo"], "revision": m["rev"],
                "arbol": arbol, "entradas": entradas}
    if os.path.isdir(real):
        return {**base, "tipo": "carpeta", "top": real, "arbol": real, "entradas": None}
    return {**base, "tipo": "archivo", "top": os.path.dirname(lex), "arbol": None, "entradas": _partes(lex)}


def _unidades(spec: dict) -> tuple[list[dict], list[dict]]:
    """Unidades del modelo fusionadas por (tipo, top) y referencias excluidas (con su motivo)."""
    unidades: dict[tuple, dict] = {}
    excluidas = []
    for campo, valor in _referencias(spec):
        c = _clasificar(campo, valor)
        if "motivo" in c:
            excluidas.append(c)
            continue
        clave = (c["tipo"], c["top"])
        u = unidades.setdefault(clave, {"tipo": c["tipo"], "top": c["top"], "repo": c.get("repo"),
                                        "revision": c.get("revision"), "campos": [], "arboles": set(),
                                        "sueltas": set(), "valores": set()})
        u["campos"].append(campo)
        u["valores"].add(valor)
        if c["arbol"]:
            u["arboles"].add(c["arbol"])
        for e in c["entradas"] or []:
            u["sueltas"].add(e)
    vistos, unicas = set(), []
    for e in excluidas:
        clave = (e["motivo"], e.get("real") or e["valor"])
        if clave not in vistos:
            vistos.add(clave)
            unicas.append(e)
    return list(unidades.values()), unicas


def _rol(nombre: str) -> str:
    n = nombre.lower()
    if n.endswith(EXT_PESOS) and "tokenizer" not in n:
        return "pesos"
    if n.startswith(("tokenizer", "vocab", "merges", "special_tokens")) or n.endswith((".model", ".tiktoken")):
        return "tokenizer"
    if n.endswith((".json", ".jinja", ".yaml", ".yml", ".txt", ".md", ".py", ".toml")):
        return "configuracion"
    return "otros"


def _entrada(ruta: str, unidad: dict, estricto: bool) -> dict | None:
    """Ficha de un elemento del árbol del modelo (archivo regular o enlace). None si se omite en modo tolerante."""
    R = raiz()
    st_l = os.lstat(ruta)
    rel = os.path.relpath(ruta, unidad["top"])
    base = {"ruta": ruta, "rel": rel, "rol": _rol(os.path.basename(ruta)), "lino": st_l.st_ino, "ldev": st_l.st_dev}
    if stat.S_ISLNK(st_l.st_mode):
        real = os.path.realpath(ruta)
        if not _dentro(real, R):
            if estricto:
                raise Rechazo("enlace_externo", f"«{rel}» enlaza fuera de {R} ({real}): no se toca nada",
                              {"ruta": ruta, "destino": real})
            return None
        if not os.path.exists(real):
            return {**base, "tipo": "colgante", "real": None, "propio": False, "bytes": 0, "tam": 0}
        st = os.stat(real)
        if stat.S_ISDIR(st.st_mode):
            return {**base, "tipo": "enlace_carpeta", "real": real, "propio": False, "bytes": 0, "tam": 0}
        blob = cache_hf.blob_de(ruta) if unidad["tipo"] == "hf" else None
        if blob and blob.comun and blob.repo_dir == unidad["repo"]:
            # El contenido está en el almacén común de la caché: del repo solo es el enlace.
            st_b = os.lstat(blob.ruta)
            base |= {"blob": blob.ruta, "bdev": st_b.st_dev, "bino": st_b.st_ino}
        propio = "blob" in base or unidad["tipo"] == "hf" and _dentro(real, os.path.join(unidad["repo"], "blobs"))
        return {**base, "tipo": "blob" if propio else "enlace", "real": real, "propio": propio,
                "dev": st.st_dev, "ino": st.st_ino, "nlink": st.st_nlink, "tam": st.st_size,
                "bytes": st.st_blocks * 512, "mtime_ns": st.st_mtime_ns}
    if stat.S_ISREG(st_l.st_mode):
        return {**base, "tipo": "archivo", "real": os.path.realpath(ruta), "propio": True, "dev": st_l.st_dev,
                "ino": st_l.st_ino, "nlink": st_l.st_nlink, "tam": st_l.st_size, "bytes": st_l.st_blocks * 512,
                "mtime_ns": st_l.st_mtime_ns}
    if estricto:
        raise Rechazo("tipo_no_admitido", f"«{rel}» no es un archivo ni un enlace")
    return None


def _recorrer(arbol: str, unidad: dict, estricto: bool) -> list[dict]:
    res = []
    for carpeta, dirs, nombres in os.walk(arbol, followlinks=False):
        for d in list(dirs):
            p = os.path.join(carpeta, d)
            if os.path.islink(p):   # una carpeta enlazada no se recorre: se trata como enlace
                dirs.remove(d)
                nombres.append(d)
        for n in sorted(nombres):
            if (e := _entrada(os.path.join(carpeta, n), unidad, estricto)) is not None:
                res.append(e)
    return res


def _archivos_unidad(u: dict, estricto: bool) -> list[dict]:
    rutas_vistas, res = set(), []
    for arbol in sorted(u["arboles"]):
        for e in _recorrer(arbol, u, estricto):
            if e["ruta"] not in rutas_vistas:
                rutas_vistas.add(e["ruta"])
                res.append(e)
    for s in sorted(u["sueltas"]):
        if s in rutas_vistas or any(_dentro(s, a) for a in u["arboles"]):
            continue
        if not os.path.lexists(s):
            if estricto:
                raise Rechazo("parte_ausente", f"falta «{os.path.basename(s)}» del modelo")
            continue
        if (e := _entrada(s, u, estricto)) is not None:
            rutas_vistas.add(s)
            res.append(e)
    return res


def _otros_del_repo(repo: str, propias: set[str]) -> list[str]:
    """Elementos de los snapshots del repo que no son del modelo (otras revisiones u otros archivos)."""
    res = []
    snaps = os.path.join(repo, "snapshots")
    if not os.path.isdir(snaps):
        return res
    for carpeta, dirs, nombres in os.walk(snaps, followlinks=False):
        for n in nombres + [d for d in dirs if os.path.islink(os.path.join(carpeta, d))]:
            p = os.path.join(carpeta, n)
            if p not in propias:
                res.append(p)
    return res


def contenido(ident: str, *, estricto: bool = True, catalogo: dict | None = None, usos: pesos_en_uso.Usos | None = None) -> dict:
    """Conjunto exacto de archivos del modelo, con lo compartido marcado y lo excluido informado. Con `usos` cuenta también lo
    que otro modelo o una carpeta de enlaces usa sin que el catálogo lo nombre: el segundo trozo de un montaje, por ejemplo."""
    _ident_valido(ident)
    cat = _catalogo() if catalogo is None else catalogo
    spec = cat.get(ident)
    if spec is None:
        spec = _spec(ident)
    unidades, excluidas = _unidades(spec)
    archivos = []
    for u in unidades:
        u["archivos"] = _archivos_unidad(u, estricto)
        archivos.extend(u["archivos"])
    # Propietarios ajenos: otros modelos del catálogo, otras revisiones u otros archivos del mismo repo.
    ajenos: dict[tuple, set[str]] = {}
    repos_ajenos: dict[str, set[str]] = {}
    for otro, otra in cat.items():
        if otro == ident:
            continue
        try:
            us, _ = _unidades(otra)
        except Exception:  # noqa: BLE001 — una entrada rota de otro modelo no puede abrir un agujero
            continue
        for u in us:
            if u["repo"]:
                repos_ajenos.setdefault(u["repo"], set()).add(otro)
            try:
                for e in _archivos_unidad(u, estricto=False):
                    for clave in _claves(e):
                        ajenos.setdefault(clave, set()).add(f"modelo «{otro}»")
            except OSError:
                continue
    for u in unidades if usos else ():
        for e in u["archivos"]:
            for clave, ruta in zip(_claves(e), (e["ruta"], *([e["blob"]] if "blob" in e else []), e.get("real"))):
                if quienes := usos.de_otros(ruta, ident):
                    ajenos.setdefault(clave, set()).update(quienes)
        if u["repo"] and (quienes := usos.de_otros(u["repo"], ident)):
            repos_ajenos.setdefault(u["repo"], set()).update(quienes)
    propias = {e["ruta"] for e in archivos}
    for u in unidades:
        if u["tipo"] != "hf":
            continue
        otros = _otros_del_repo(u["repo"], propias)
        u["exclusiva"] = not otros and not repos_ajenos.get(u["repo"])
        for p in otros:
            try:
                e = _entrada(p, u, estricto=False)
            except OSError:
                continue
            if e:
                for clave in _claves(e):
                    ajenos.setdefault(clave, set()).add("otra revisión u otro archivo del repo")
    comunes = _usos_comunes(archivos)
    for e in archivos:
        enlace = set(ajenos.get(("l", e["ldev"], e["lino"]), set()))
        datos = set(ajenos.get(("r", e["dev"], e["ino"]), set())) if e.get("ino") is not None else set()
        if e["tipo"] == "archivo":
            datos |= enlace
        if e.get("nlink", 1) > 1:
            datos.add("otro enlace duro del mismo archivo")
        datos |= comunes.get(e["ruta"], set())
        e["enlace_compartido"] = bool(enlace)
        e["contenido_compartido"] = bool(datos)
        e["blob_compartido"] = bool(ajenos.get(("b", e["bdev"], e["bino"]))) if "blob" in e else bool(datos)
        e["compartido_con"] = sorted(enlace | datos)
    for u in unidades:
        if u["tipo"] == "carpeta":
            u["exclusiva"] = all(not e["compartido_con"] for e in u["archivos"])
        elif u["tipo"] == "archivo":
            u["exclusiva"] = False
    return {"id": ident, "spec": spec, "unidades": unidades, "archivos": archivos, "excluidas": excluidas,
            "repos_ajenos": {k: sorted(v) for k, v in repos_ajenos.items()}}


def _nombrar(quien: str) -> str:
    """Quién comparte un archivo, en el idioma de la app. `compartido_con` va siempre en español: entra en la huella que
    confirma la operación y no puede cambiar con el idioma del proceso que la ejecuta."""
    for clave, forma in (("comparte_modelo", r"modelo «(.+)»"), ("comparte_repo", r"el repo (.+)")):
        if m := re.fullmatch(forma, quien, re.S):
            return idioma.texto(clave, nombre=m[1])
    return next((idioma.texto(c) for c in ("comparte_revision", "comparte_enlace_duro", "comparte_imagen", "comparte_desconocido")
                 if idioma.texto(c, codigo="es") == quien), quien)


def _usos_comunes(archivos: list[dict]) -> dict[str, set[str]]:
    """{ruta: quién más usa su blob común}, esté o no en el catálogo. Si no se puede saber, cuenta como usado."""
    comunes = [e for e in archivos if "blob" in e]
    if not comunes:
        return {}
    try:
        hubs = {os.path.dirname(os.path.dirname(os.path.dirname(e["blob"]))) for e in comunes}
        usados = {c: u for hub in hubs for c, u in cache_hf.comunes_en_uso(hub).items()}
        imagen = cache_hf.desde_imagen()
    except OSError:
        return {e["ruta"]: {"algo que no se ha podido comprobar"} for e in comunes}
    res = {}
    for e in comunes:
        suyo = os.path.dirname(os.path.dirname(e["blob"]))
        otros = {os.path.dirname(os.path.dirname(u)) for u in usados.get(e["real"], [])} - {suyo}
        res[e["ruta"]] = {f"el repo {cache_hf.repo_de(o) or os.path.basename(o)}" for o in otros}
        if e["real"] in imagen:
            res[e["ruta"]].add("la biblioteca de imagen")
    return res


def _claves(e: dict) -> list[tuple]:
    claves = [("l", e["ldev"], e["lino"])]
    if "blob" in e:
        claves.append(("b", e["bdev"], e["bino"]))
    if e.get("ino") is not None:
        claves.append(("r", e["dev"], e["ino"]))
    return claves


def _borrable(e: dict) -> bool:
    """El contenido real se puede borrar: es del modelo y nadie más lo usa."""
    return bool(e["propio"]) and not e["contenido_compartido"]


def _enlace_borrable(e: dict) -> bool:
    """El elemento del árbol (archivo o enlace) se puede quitar: ningún otro modelo nombra ese mismo elemento."""
    return not e["enlace_compartido"] and (e["tipo"] != "archivo" or _borrable(e))


def tamanos(c: dict) -> dict:
    vistos, total, liberable, desglose = set(), 0, 0, {}
    compartidos = []
    for e in c["archivos"]:
        if e.get("ino") is None:
            continue
        clave = (e["dev"], e["ino"])
        if clave in vistos:
            continue
        vistos.add(clave)
        total += e["bytes"]
        desglose[e["rol"]] = desglose.get(e["rol"], 0) + e["bytes"]
        if _borrable(e):
            liberable += e["bytes"]
        elif e["compartido_con"]:
            compartidos.append({"ruta": e["ruta"], "bytes": e["bytes"], "con": [_nombrar(x) for x in e["compartido_con"]]})
    return {"bytes_total": total, "bytes_liberables": liberable, "desglose": desglose,
            "archivos_n": len(c["archivos"]), "compartidos": compartidos}


# ── Tamaño para leer ──────────────────────────────────────────────────────────────────────────────────────────
# Sin sus pesos principales no hay modelo ni tamaño que dar; sin una pieza auxiliar, se mide el resto y se nombra.
CAMPOS_PRINCIPALES = ("pesos", "ruta", "modelo_dir")
PIEZAS_AUXILIARES = {"mmproj": "vision", "draft": "borrador", "draft_gguf": "borrador"}
MAX_ARCHIVOS_MEDIDA = 50_000


def _archivos_leidos(ruta: str) -> dict[tuple[int, int], int]:
    """{(dev, ino): bytes en disco} de un archivo (con sus partes) o de una carpeta, siguiendo sus enlaces."""
    medidos: dict[tuple[int, int], int] = {}

    def sumar(archivo: str) -> None:
        st = os.stat(archivo)
        if stat.S_ISREG(st.st_mode):
            medidos[(st.st_dev, st.st_ino)] = st.st_blocks * 512

    if not os.path.isdir(ruta):
        for parte in _partes(_lexica(ruta)):
            sumar(parte)
        return medidos
    vistas: set[str] = set()
    for carpeta, dirs, nombres in os.walk(ruta, followlinks=True):
        real = os.path.realpath(carpeta)
        if real in vistas:
            dirs[:] = []
            continue
        vistas.add(real)
        for nombre in nombres:
            sumar(os.path.join(carpeta, nombre))
            if len(medidos) > MAX_ARCHIVOS_MEDIDA:
                raise OSError(errno.E2BIG, "demasiados archivos para medirlos", ruta)
    return medidos


def _referencias_medida(spec: dict) -> list[tuple[str, str]]:
    """Las de `_referencias` y las carpetas de modelo, con las del motor en uso antes que las de los demás."""
    motores = spec.get("motores") if isinstance(spec.get("motores"), dict) else {}
    en_uso = spec.get("motor_elegido") or spec.get("motor")
    ordenados = dict(sorted(motores.items(), key=lambda par: par[0] != en_uso))
    referencias = _referencias({**spec, "motores": ordenados})
    for prefijo, campos in [("", spec), *((f"motores.{m}.", c) for m, c in ordenados.items() if isinstance(c, dict))]:
        carpeta = campos.get("modelo_dir")
        if isinstance(carpeta, str) and carpeta.startswith(("/", "~/")):
            referencias.append((prefijo + "modelo_dir", carpeta))
    return referencias


def _medir(spec: dict) -> dict:
    """Lo que ocupa un modelo y dónde está, también si sus pesos viven fuera de la biblioteca.

    Solo sirve para enseñarlo: qué se puede borrar o mover lo sigue decidiendo `contenido`, que nunca sale de
    `raiz()`. Si faltan los pesos o su almacenamiento no responde, `bytes` es None y `motivo` dice por qué. Si solo
    falta una pieza auxiliar, `bytes` es lo que ocupa el resto y `faltan` la nombra.
    """
    from .almacenamiento_config import EXISTE, INACCESIBLE, estado_ruta

    referencias = _referencias_medida(spec)
    # Los pesos del modelo mandan. Si solo los declaran sus motores, o hay varios candidatos, basta con uno.
    propios = any(campo in CAMPOS_PRINCIPALES for campo, _ in referencias)
    archivos: dict[tuple[int, int], int] = {}
    ruta, externo, motivo = None, False, None
    faltan: set[str] = set()
    alternativa_ausente, alternativa_medida = None, False
    for campo, valor in referencias:
        es_alternativa = campo == "candidatos" or (
            not propios and campo.startswith("motores.") and campo.rpartition(".")[2] in CAMPOS_PRINCIPALES)
        expandida = os.path.expanduser(valor)
        situacion, real = estado_ruta(expandida)
        fallo = None
        if situacion != EXISTE or real is None:
            fallo = "sin_respuesta" if situacion == INACCESIBLE else "ausente"
        elif _dentro(real, raiz()) and _estructural(real) and os.path.isdir(real):
            fallo = "estructural"
        else:
            try:
                archivos.update(_archivos_leidos(expandida))
            except OSError:
                fallo = "ausente"
        if fallo is None:
            alternativa_medida = alternativa_medida or es_alternativa
            if ruta is None and (es_alternativa or campo in CAMPOS_PRINCIPALES):
                ruta, externo = expandida, not _dentro(real, raiz())
        elif es_alternativa:
            alternativa_ausente = alternativa_ausente or fallo
        elif campo in CAMPOS_PRINCIPALES:
            motivo = motivo or fallo
        elif campo in PIEZAS_AUXILIARES:
            faltan.add(PIEZAS_AUXILIARES[campo])
    if motivo is None and alternativa_ausente and not alternativa_medida:
        motivo = alternativa_ausente
    if motivo is None and not archivos:
        motivo = "sin_ruta"
    return {"bytes": None if motivo else sum(archivos.values()), "archivos": {} if motivo else archivos,
            "ruta": ruta, "externo": externo, "motivo": motivo, "faltan": sorted(faltan)}


# ── Uso real e impacto ────────────────────────────────────────────────────────────────────────────────────────
def _estado_servidor() -> dict:
    from . import estado
    return estado.estado_menu()


def _consumidores_texto() -> list[tuple[str, str]]:
    from . import almacenamiento
    return almacenamiento._textos_consumidores()


def _servicio_propio(ruta: str, ident: str) -> bool:
    """Archivos que describen al propio modelo (catálogo, overrides, servicios y su LaunchAgent): no son consumidores."""
    real = os.path.realpath(ruta)
    propios = {os.path.realpath(p) for p in (rutas.CATALOGO, rutas.OVERRIDES, rutas.SERVICIOS)}
    nombre = os.path.basename(real)
    return (real in propios or nombre in (f"{rutas.etiqueta_heredada(f'modelo.{ident}')}.plist", f"{rutas.ETIQUETA}.modelo.{ident}.plist")
            or "/gestor_modelos/" in real)


def _etiqueta_consumidor(ruta: str) -> str:
    h = os.path.expanduser("~")
    rel = os.path.relpath(ruta, h) if ruta.startswith(h + os.sep) else ruta
    partes = rel.split(os.sep)
    if partes[:2] == ["Library", "LaunchAgents"]:
        return os.path.basename(ruta).removesuffix(".plist")
    if partes and partes[0] in (".config", "AI", ".local") and len(partes) > 2:
        return partes[1] if partes[0] != "AI" else partes[2]
    return partes[0].lstrip(".") or ruta


def consumidores(c: dict, usos: pesos_en_uso.Usos | None = None) -> dict:
    """Quién usa el modelo. Con `usos`, también las configuraciones y los servicios que llevan a sus archivos por otra ruta."""
    ident, spec = c["id"], c["spec"]
    motores = sorted({m for m in [spec.get("motor"), spec.get("motor_elegido")] if m} |
                     set(spec.get("motores") or {}))
    modelos = sorted({n.removeprefix("modelo «").removesuffix("»") for e in c["archivos"]
                      for n in e["compartido_con"] if n.startswith("modelo «")})
    claves = {u["top"] for u in c["unidades"]} | {v for u in c["unidades"] for v in u["valores"]}
    patron = re.compile(r"(?<![\w.-])" + re.escape(ident) + r"(?![\w.-])")
    configuraciones = []
    for ruta, texto in _consumidores_texto():
        if _servicio_propio(ruta, ident):
            continue
        if patron.search(texto) or any(k in texto for k in claves):
            configuraciones.append(_etiqueta_consumidor(ruta))
    for ruta in _rutas_de(c) if usos else ():
        configuraciones += [_etiqueta_consumidor(quien) for corto in usos.quien_la_nombra(ruta, ident)
                            if not _servicio_propio(quien := os.path.expanduser(corto), ident)]
    harnesses, cargado, trabajando = [], False, False
    for m in (_estado_servidor().get("modelos") or []):
        if m.get("id") == ident:
            harnesses = sorted(set(m.get("usuarios") or []))
            cargado, trabajando = bool(m.get("activo")), bool(m.get("trabajando"))
    return {"motores": motores, "harnesses": harnesses, "configuraciones": sorted(set(configuraciones)),
            "modelos": modelos, "cargado": cargado, "trabajando": trabajando}


def _rutas_de(c: dict) -> list[str]:
    return list(dict.fromkeys(ruta for e in c["archivos"] for ruta in (e["ruta"], e.get("blob"), e.get("real")) if ruta))


def bloqueos(c: dict, cons: dict, operacion: str, usos: pesos_en_uso.Usos | None = None) -> list[dict]:
    """Motivos que impiden borrar o mover (respaldar solo lee y no se bloquea por uso)."""
    from . import limpieza
    if operacion not in ("eliminar", "mover"):
        return []
    res = [{"codigo": "ruta_estructural", "mensaje": f"el campo «{e['campo']}» apunta a una carpeta general "
                                                     f"({e['real']}): no es el modelo"}
           for e in c["excluidas"] if e["motivo"] == "estructural"]
    if not c["unidades"]:
        res.append({"codigo": "sin_archivos", "mensaje": f"no hay archivos del modelo {nombre_visible('en')}"})
    if protegido(c["id"]):
        res.append({"codigo": "protegido", "mensaje": "Inkling está protegido: no se borra ni se mueve"})
    if cons["cargado"] or cons["trabajando"]:
        quien = ", ".join(cons["harnesses"]) or "el servidor"
        res.append({"codigo": "cargado", "mensaje": f"está cargado en {quien}: descárgalo antes"})
    if programas := sorted({p for ruta in _rutas_de(c) for p in usos.quien_la_nombra(ruta, c["id"], procesos=True)} if usos else ()):
        res.append({"codigo": "en_uso", "mensaje": idioma.texto("limpieza_enlazada", quien=", ".join(programas))})
    generacion = limpieza._referencias_hf(historial=False)
    revisados = set()
    for u in c["unidades"]:
        objetivos = [(u["top"], False)] if u["tipo"] == "carpeta" else [
            (e.get("blob") or e["real"] or e["ruta"], e["tipo"] == "enlace") for e in u["archivos"]]
        for o, solo_el_enlace in objetivos:
            if o in revisados:
                continue
            revisados.add(o)
            motivo = limpieza.en_uso(o, textos=[], protegidos=generacion, solo_el_enlace=solo_el_enlace)
            if motivo:
                res.append({"codigo": "en_uso", "mensaje": f"{os.path.basename(o)}: {motivo}"})
                break
    if operacion == "mover":
        compartidos = [e for e in c["archivos"] if e["compartido_con"]]
        if compartidos:
            res.append({"codigo": "compartido", "mensaje": idioma.texto("comparte_mover", quien=", ".join(
                sorted({_nombrar(x) for e in compartidos for x in e["compartido_con"]})))})
        for u in c["unidades"]:
            if u["tipo"] == "hf" and not u.get("exclusiva"):
                res.append({"codigo": "repo_compartido",
                            "mensaje": f"el repo {os.path.basename(u['repo'])} tiene otras revisiones o usuarios"})
        if c["id"] not in _overrides():
            res.append({"codigo": "sin_alta", "mensaje": "se detectó por escaneo y no tiene alta propia: "
                                                         "moverlo lo sacaría del catálogo"})
    return res


def _huella(*partes) -> str:
    return hashlib.sha256(json.dumps(partes, sort_keys=True, ensure_ascii=False, default=str).encode()).hexdigest()


def _firma_contenido(c: dict) -> list:
    return sorted([e["ruta"], e.get("real"), e.get("dev"), e.get("ino"), e.get("tam"), e.get("mtime_ns"),
                   e["ldev"], e["lino"], e.get("bino"), e["compartido_con"]] for e in c["archivos"])


# ── Confirmaciones (token ligado al objetivo y al impacto) ────────────────────────────────────────────────────
def _dir_tokens() -> str:
    return rutas.estado("gestion-confirmaciones")


def _ruta_token(token) -> str | None:
    if not isinstance(token, str) or not re.fullmatch(r"[A-Za-z0-9_-]{20,64}", token):
        return None
    return os.path.join(_dir_tokens(), f"{token}.json")


def _cerrojo_tokens():
    os.makedirs(_dir_tokens(), mode=0o700, exist_ok=True)
    return util.cerrojo(os.path.join(_dir_tokens(), ".lock"))


def emitir_token(solicitud: dict, huella: str, extra: dict | None = None) -> dict:
    token = secrets.token_urlsafe(24)
    ahora = time.time()
    rec = {"token": token, "solicitud": solicitud, "huella": huella, "creado": ahora,
           "expira": ahora + VIDA_TOKEN_S, "consumido": False, "preparado": False, **(extra or {})}
    with _cerrojo_tokens():
        util.guardar_json(_ruta_token(token), rec, 0o600)
    return rec


def _leer_token(token) -> dict | None:
    ruta = _ruta_token(token)
    rec = util.leer_json(ruta, None) if ruta else None
    return rec if isinstance(rec, dict) and rec.get("token") == token else None


def _validar_token(token, solicitud: dict) -> dict:
    rec = _leer_token(token)
    if rec is None:
        raise Rechazo("token_invalido", "la confirmación no existe: revisa el impacto otra vez")
    if rec.get("consumido"):
        raise Rechazo("token_usado", "esa confirmación ya se usó")
    if time.time() >= float(rec.get("expira") or 0):
        raise Rechazo("token_caducado", "la confirmación caducó: revisa el impacto otra vez")
    if rec.get("solicitud") != solicitud:
        raise Rechazo("token_ajeno", "la confirmación es de otra operación u otro modelo")
    return rec


def _consumir_token(token, solicitud: dict, huella: str | None) -> dict:
    with _cerrojo_tokens():
        rec = _validar_token(token, solicitud)
        if huella is not None and rec.get("huella") != huella:
            raise Rechazo("impacto_cambiado", "el modelo cambió desde la confirmación: revisa el impacto otra vez")
        rec["consumido"] = True
        util.guardar_json(_ruta_token(token), rec, 0o600)
        return rec


def _marcar_preparado(token, solicitud: dict, huella: str, **campos) -> dict:
    with _cerrojo_tokens():
        rec = _validar_token(token, solicitud)
        if rec.get("huella") != huella:
            raise Rechazo("impacto_cambiado", "el modelo cambió desde la confirmación: revisa el impacto otra vez")
        rec.update(campos, preparado=True)
        util.guardar_json(_ruta_token(token), rec, 0o600)
        return rec


# ── Destinos ──────────────────────────────────────────────────────────────────────────────────────────────────
def _destino_respaldo(destino) -> str:
    if not isinstance(destino, str) or not destino.startswith("/") or "\0" in destino:
        raise Rechazo("destino_invalido", "el destino tiene que ser una carpeta absoluta")
    real = os.path.realpath(destino)
    h = os.path.realpath(os.path.expanduser("~"))
    if real == "/" or any(_dentro(real, p) for p in PROHIBIDOS_DESTINO) or \
            any(_dentro(real, os.path.join(h, p)) for p in ("Library", ".Trash")):
        raise Rechazo("destino_prohibido", f"no se escribe en {real}: es del sistema")
    if not os.path.isdir(real):
        raise Rechazo("destino_invalido", f"{real} no es una carpeta")
    escritura = rutas.sonda_escritura(real)   # sin `access()`: se cuelga en smbfs
    if escritura == rutas.LENTO:
        raise Rechazo(rutas.VolumenLento.codigo, rutas.VolumenLento(real).strerror)
    if escritura != rutas.SI:
        raise Rechazo("destino_invalido", f"no se puede escribir en {real}")
    return real


def _destino_mover(destino, c: dict) -> str:
    if not isinstance(destino, str) or not destino.startswith("/") or "\0" in destino:
        raise Rechazo("destino_invalido", "el destino tiene que ser una carpeta absoluta")
    real = os.path.realpath(destino)
    if not _dentro(real, raiz()) or real == raiz():
        raise Rechazo("destino_fuera", f"los modelos solo viven en {raiz()}")
    if not os.path.isdir(real):
        raise Rechazo("destino_invalido", f"{real} no es una carpeta")
    if any(_dentro(real, p) for p in [raiz() + "/runtimes", raiz() + "/ollama"]):
        raise Rechazo("destino_prohibido", "esa carpeta es de los motores")
    for u in c["unidades"]:
        origen = u["repo"] if u["tipo"] == "hf" else u["top"]
        if _dentro(real, origen):
            raise Rechazo("destino_dentro", "el destino está dentro del propio modelo")
    return real


def _espacio(ruta: str) -> dict:
    try:
        du = shutil.disk_usage(ruta)
        return {"total": du.total, "libre": du.free}
    except OSError:
        return {"total": None, "libre": None}


def _limite_archivo(ruta: str) -> int | None:
    """Tamaño máximo de archivo del sistema de archivos del destino (FAT32: 4 GiB)."""
    try:
        bits = os.pathconf(ruta, "PC_FILESIZEBITS")
    except (OSError, ValueError):
        return None
    return (1 << (bits - 1)) - 1 if 0 < bits < 64 else None


def _destinos_mover(c: dict, destino: str) -> list[tuple[str, str]]:
    """[(origen, destino)] de cada pieza que se mueve: el repo HF entero, la carpeta o cada archivo suelto."""
    pares = []
    for u in c["unidades"]:
        if u["tipo"] == "hf":
            pares.append((u["repo"], os.path.join(destino, os.path.basename(u["repo"]))))
        elif u["tipo"] == "carpeta":
            pares.append((u["top"], os.path.join(destino, os.path.basename(u["top"]))))
        else:
            carpeta = os.path.join(destino, os.path.basename(u["top"]))
            for e in u["archivos"]:
                pares.append((e["ruta"], os.path.join(carpeta, os.path.basename(e["ruta"]))))
    return pares


def _repo_solo_del_modelo(u: dict) -> bool:
    """El repo entero es del modelo: todos sus enlaces son suyos y sus blobs son exactamente los que usa."""
    if not all(_enlace_borrable(e) and (e["tipo"] != "blob" or not e["blob_compartido"]) for e in u["archivos"]):
        return False
    blobs = os.path.join(u["repo"], "blobs")
    en_disco = {os.path.join(blobs, n) for n in os.listdir(blobs)} if os.path.isdir(blobs) else set()
    return en_disco == {e.get("blob") or e["real"] for e in u["archivos"] if e["tipo"] == "blob"}


# ── Papelera: unidades exactas que recicla la app ─────────────────────────────────────────────────────────────
def _reciclables(c: dict) -> list[str]:
    items = []
    for real in {e["real"] for e in c["archivos"] if "blob" in e and _borrable(e)}:   # el almacén común va aparte del repo
        items += [real, *([real + cache_hf.REFERENCIAS] if os.path.isfile(real + cache_hf.REFERENCIAS) else [])]
    for u in c["unidades"]:
        if u["tipo"] == "hf" and u.get("exclusiva") and _repo_solo_del_modelo(u):
            items.append(u["repo"])
            continue
        if u["tipo"] == "carpeta" and u.get("exclusiva") and all(_enlace_borrable(e) for e in u["archivos"]):
            items.append(u["top"])
            continue
        for e in u["archivos"]:
            if _enlace_borrable(e):
                items.append(e["ruta"])
            if e["tipo"] == "blob" and not e["blob_compartido"]:
                items.append(e.get("blob") or e["real"])
    res = []
    for p in sorted(set(items), key=len):
        if not any(_dentro(p, q) for q in res):
            res.append(p)
    return res


# ── Impacto ───────────────────────────────────────────────────────────────────────────────────────────────────
def _solicitud(operacion: str, ident: str | None, modo=None, destino=None, paquete=None) -> dict:
    return {"operacion": operacion, "id": ident, "modo": modo, "destino": destino, "paquete": paquete}


def _usos_de_fuera() -> pesos_en_uso.Usos:
    try:
        return pesos_en_uso.leer()
    except OSError as e:   # sin saber quién más usa los archivos no se quita ni se mueve ninguno
        raise Rechazo("uso_desconocido", idioma.texto("cache_uso_desconocido", causa=str(e.strerror or e))) from e


def _calcular(operacion: str, ident: str, modo=None, destino=None) -> tuple[dict, dict, str]:
    usos = _usos_de_fuera() if operacion in ("eliminar", "mover") else None
    c = contenido(ident, estricto=True, usos=usos)
    cons = consumidores(c, usos)
    t = tamanos(c)
    bl = bloqueos(c, cons, operacion, usos)
    datos = {"id": ident, "operacion": operacion, "modo": modo, "raiz": raiz(), "protegido": protegido(ident),
             **t, "unidades": [_publica_unidad(u) for u in c["unidades"]],
             "excluidas": [{"campo": e["campo"], "ruta": e["valor"], "motivo": e["motivo"]} for e in c["excluidas"]],
             "consumidores": cons, "bloqueos": bl}
    extra = []
    if operacion == "eliminar":
        if modo not in MODOS_ELIMINAR:
            raise Rechazo("modo_invalido", "modo de eliminación: papelera o definitivo")
        datos["reciclar"] = _reciclables(c) if modo == "papelera" else []
        datos["borrar_n"] = sum(1 for e in c["archivos"] if _enlace_borrable(e))
        datos["conservar_n"] = sum(1 for e in c["archivos"] if not _enlace_borrable(e) or e["contenido_compartido"])
        datos["requiere_nombre"] = modo == "definitivo"
        extra = [datos["reciclar"]]
    elif operacion == "respaldar":
        real = _destino_respaldo(destino)
        if any(_dentro(real, u["repo"] if u["tipo"] == "hf" else u["top"]) for u in c["unidades"]):
            raise Rechazo("destino_dentro", "el destino está dentro del propio modelo")
        paquete = os.path.join(real, _slug_archivo(ident) + SUFIJO_PAQUETE)
        parcial = _parcial_respaldo(real, ident)
        esp = _espacio(real)
        hecho = _bytes_parcial(parcial)
        limite = _limite_archivo(real)
        mayor = max((e["tam"] for e in c["archivos"] if e.get("tam")), default=0)
        necesario = max(0, t["bytes_total"] - hecho) + MARGEN_ESPACIO
        if os.path.lexists(paquete):
            bl.append({"codigo": "ya_existe", "mensaje": f"ya hay un respaldo en {paquete}"})
        if esp["libre"] is not None and esp["libre"] < necesario:
            bl.append({"codigo": "sin_espacio", "mensaje": "no cabe en el destino"})
        if limite is not None and mayor > limite:
            bl.append({"codigo": "sistema_archivos", "mensaje": "el destino no admite archivos tan grandes (FAT32)"})
        datos["destino"] = {"ruta": real, "paquete": paquete, "libre": esp["libre"], "total": esp["total"],
                            "necesario": necesario, "ya_copiado": hecho, "reanuda": hecho > 0}
        destino = real
        extra = [real]
    elif operacion == "mover":
        real = _destino_mover(destino, c)
        pares = _destinos_mover(c, real)
        ocupados = [d for _, d in pares if os.path.lexists(d)]
        if ocupados:
            bl.append({"codigo": "ya_existe", "mensaje": "ya existe " + ", ".join(ocupados)})
        mismo = all(os.stat(os.path.dirname(o)).st_dev == os.stat(real).st_dev for o, _ in pares)
        esp = _espacio(real)
        if not mismo and esp["libre"] is not None and esp["libre"] < t["bytes_total"] + MARGEN_ESPACIO:
            bl.append({"codigo": "sin_espacio", "mensaje": "no cabe en el destino"})
        datos["destino"] = {"ruta": real, "mismo_volumen": mismo, "libre": esp["libre"],
                            "piezas": [{"de": o, "a": d} for o, d in pares]}
        destino = real
        extra = [real, pares]
    elif operacion != "tamano":
        raise Rechazo("operacion_invalida", f"operación desconocida: {operacion}")
    huella = _huella(operacion, ident, modo, destino, _firma_contenido(c), cons, bl, extra)
    return datos, c, huella


def _publica_unidad(u: dict) -> dict:
    return {"tipo": u["tipo"], "ruta": u["repo"] if u["tipo"] == "hf" else u["top"],
            "revision": u.get("revision"), "campos": sorted(set(u["campos"])), "exclusiva": bool(u.get("exclusiva")),
            "archivos_n": len(u["archivos"])}


def impacto(datos: dict) -> dict:
    operacion = datos.get("operacion")
    if operacion == "restaurar":
        return _impacto_restaurar(datos)
    ident = _ident_valido(datos.get("id"))
    modo = datos.get("modo") if operacion == "eliminar" else None
    info, _, huella = _calcular(operacion, ident, modo, datos.get("destino"))
    destino = (info.get("destino") or {}).get("ruta")
    info["token"], info["expira_en"] = None, None
    if not info["bloqueos"] and operacion in TIPOS:
        rec = emitir_token(_solicitud(operacion, ident, modo, destino), huella)
        info["token"], info["expira_en"] = rec["token"], _iso(rec["expira"])
    return _ok("impacto", info)


# ── Eliminar ──────────────────────────────────────────────────────────────────────────────────────────────────
def _registrar(operacion: str, ident: str | None, estado: str, meta: dict) -> None:
    """Actividad: cada operación con efecto queda en el registro único de trabajos (lo lee el historial)."""
    from . import trabajos
    t = trabajos.registrar(TIPOS[operacion], {"id_modelo": ident, **meta})
    trabajos.actualizar(t["id"], estado=estado, mensaje=meta.get("mensaje", ""))


def _quitar_alta(ident: str) -> dict | None:
    from . import limpieza
    return limpieza._quitar_override(ident)


def _reponer_alta(ident: str, entrada: dict | None) -> None:
    from . import limpieza
    if entrada is not None:
        limpieza.reponer_override(ident, entrada)


def _publicar() -> None:
    from . import alta
    alta.publicar()


def _enlaces_mlx() -> str:
    from . import alta
    return alta.ENLACES_MLX


def _elegir_enlace_a_objetivo(objetivos):
    """Decide por entrada: solo un enlace cuyo destino real cae dentro de un objetivo se quita; el resto se deja."""
    def elegir(ruta_dir, dirfd, nombre, vista):
        if not stat.S_ISLNK(vista.st_mode):
            return SALTAR
        destino = os.path.realpath(os.path.join(ruta_dir, os.readlink(nombre, dir_fd=dirfd)))
        return BORRAR if any(_dentro(destino, objetivo) for objetivo in objetivos) else SALTAR
    return elegir


def _limpiar_enlaces_mlx(ident: str, unidades: list[dict], *, gancho_hijo=None) -> list[str]:
    """Retira los enlaces de mlx-serve de este modelo que apuntan dentro de lo desinstalado.

    Solo se tocan ENLACES: un archivo regular de la carpeta no se borra nunca, y un enlace que apunta a
    otro modelo (o a cualquier ruta ajena) se conserva. La carpeta se retira únicamente si queda vacía.
    Todo va por descriptores de la carpeta de enlaces (`_borrado_en_carpeta`); `gancho_hijo` es solo para pruebas.
    """
    raiz_mlx = _enlaces_mlx()
    slug = _slug_archivo(ident)
    base = os.path.join(raiz_mlx, slug)
    objetivos = set()
    for u in unidades or []:
        top = os.path.realpath(u.get("top") or "")
        if top and _dentro(top, raiz()):
            objetivos.add(top)
        # Un enlace de mlx-serve a un modelo HF resuelve al blob de su entrada, no al archivo de la
        # instantánea: cada elemento aporta su destino real. Quitar el enlace no borra el blob.
        for e in u.get("archivos") or []:
            for ruta in (e.get("ruta"), e.get("real")):
                if isinstance(ruta, str) and ruta:
                    objetivos.add(os.path.realpath(ruta))
        if u.get("tipo") == "hf" and not u.get("archivos"):
            # Papelera: de la unidad solo queda su receta. Sin la lista de archivos, el límite es el repo y lo que tenía en
            # el almacén común (el enlace vive en la carpeta de ESTE modelo, así que solo se retira lo suyo).
            objetivos.update(u.get("comunes") or [])
            repo = os.path.realpath(u.get("repo") or "")
            if repo and _dentro(repo, raiz()):
                objetivos.add(repo)
    quitados: list[str] = []
    if not os.path.isdir(raiz_mlx) or os.path.islink(raiz_mlx):
        return quitados
    limite = os.path.dirname(os.path.realpath(raiz_mlx))
    elegir = _elegir_enlace_a_objetivo(objetivos)
    if os.path.islink(base):
        # La base misma es un enlace: se quita como entrada de la carpeta de enlaces, sin tocar su destino.
        def elegir_base(ruta_dir, dirfd, nombre, vista):
            return elegir(ruta_dir, dirfd, nombre, vista) if nombre == slug else SALTAR
        _borrado_en_carpeta(raiz_mlx, limite, elegir=elegir_base, gancho_hijo=gancho_hijo, registro=quitados)
    elif os.path.isdir(base):
        # La carpeta del modelo se vacía por enlaces; se retira solo si queda vacía (omitir_no_vacias).
        _borrado_en_carpeta(base, raiz_mlx, elegir=elegir, gancho_hijo=gancho_hijo, omitir_no_vacias=True,
                            retirar_raiz=True, registro=quitados)
    return quitados


def _elegir_vacia(ruta_dir, dirfd, nombre, vista):
    """Carpetas que se pueden retirar si quedan vacías; los archivos no se tocan nunca."""
    if not stat.S_ISDIR(vista.st_mode):
        return SALTAR
    return RECORRER if _estructural(os.path.join(ruta_dir, nombre)) else BORRAR


def _rmdir_vacias(top: str, limite: str, *, gancho_hijo=None) -> list[str]:
    """Borra carpetas vacías de `top` hacia abajo y hacia arriba sin pasar de `limite` ni tocar una carpeta
    estructural. Nunca borra un archivo. Todo va por descriptores (`_borrado_en_carpeta`)."""
    quitadas: list[str] = []
    if not isinstance(top, str) or not os.path.isdir(top) or os.path.islink(top):
        return quitadas
    lim = os.path.realpath(limite)
    if not _dentro(_lexica(top), lim):
        return quitadas
    _borrado_en_carpeta(top, limite, elegir=_elegir_vacia, gancho_hijo=gancho_hijo, omitir_no_vacias=True,
                        retirar_raiz=not _estructural(top), registro=quitadas)
    actual = os.path.dirname(top)
    while _dentro(actual, lim) and actual != lim and not _estructural(actual) and os.path.isdir(actual) \
            and not os.listdir(actual):
        if not _borrado_en_carpeta(actual, limite, omitir_no_vacias=True, retirar_raiz=True, registro=quitadas):
            break
        actual = os.path.dirname(actual)
    return quitadas


def _repo_hf_valido(repo: str) -> bool:
    """El repo HF del modelo: carpeta real (nunca un enlace) de la caché, dentro de la raíz."""
    if not isinstance(repo, str) or not repo or os.path.islink(repo):
        return False
    real = os.path.realpath(repo)
    return os.path.isdir(real) and _dentro(real, raiz()) and os.path.basename(real).startswith("models--")


def _quedan_snapshots(repo: str) -> bool:
    snaps = os.path.join(repo, "snapshots")
    if not os.path.isdir(snaps) or os.path.islink(snaps):
        return False
    try:
        with os.scandir(snaps) as it:
            return any(True for _ in it)
    except OSError:
        return True


def _blobs_compartidos(repo: str) -> bool:
    """Algún blob que no es solo de este modelo: un enlace que no va al almacén común o más de un enlace duro."""
    blobs = os.path.join(repo, "blobs")
    if not os.path.isdir(blobs) or os.path.islink(blobs):
        return False
    try:
        nombres = os.listdir(blobs)
    except OSError:
        return True
    for n in nombres:
        p = os.path.join(blobs, n)
        try:
            if os.path.islink(p):
                if cache_hf.blob_de(p):
                    continue
                return True
            if os.stat(p).st_nlink > 1:
                return True
        except OSError:
            return True
    return False


def _sigue_siendo(dirfd: int, nombre: str, vista: os.stat_result) -> bool:
    """Comprueba con `lstat(nombre, dir_fd=…)` que la entrada sigue siendo la misma (dispositivo e inodo) que se vio."""
    ahora = os.stat(nombre, dir_fd=dirfd, follow_symlinks=False)
    return (ahora.st_dev, ahora.st_ino) == (vista.st_dev, vista.st_ino)


def _misma_identidad(a: os.stat_result, b: os.stat_result) -> bool:
    return (a.st_dev, a.st_ino) == (b.st_dev, b.st_ino)


def _abrir_carpeta(ruta: str) -> tuple[int, os.stat_result] | None:
    """Abre `ruta` como carpeta sin seguir enlaces y fija su identidad: el `lstat` de la ruta debe ser el mismo
    dispositivo e inodo que el `fstat` del descriptor. Devuelve (descriptor, stat) o None; quien llama cierra el
    descriptor."""
    try:
        validado = os.lstat(ruta)
        if not stat.S_ISDIR(validado.st_mode):
            return None
        fd = os.open(ruta, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except (OSError, TypeError, ValueError):
        return None
    try:
        abierto = os.fstat(fd)
    except OSError:
        os.close(fd)
        return None
    if not _misma_identidad(abierto, validado):
        os.close(fd)
        return None
    return fd, abierto


def _ruta_sigue(ruta: str, identidad: os.stat_result) -> bool:
    try:
        return _misma_identidad(os.lstat(ruta), identidad)
    except OSError:
        return False


def _enumerar(dirfd: int) -> list[str] | None:
    try:
        with os.scandir(dirfd) as it:
            return [entrada.name for entrada in it]
    except OSError:
        return None


# Decisiones por entrada de `_procesar`: quitar, recorrer sin quitar la carpeta o dejarla.
BORRAR, RECORRER, SALTAR = "borrar", "recorrer", "saltar"


def _procesar(dirfd: int, dispositivo: int, ruta: str, nombres: list[str], *, elegir, gancho_hijo,
              omitir_no_vacias: bool, registro) -> bool:
    """Aplica la decisión de `elegir(ruta, dirfd, nombre, vista)` a cada entrada de la carpeta abierta `dirfd`
    (llamada `ruta`, solo para decidir y registrar; nunca se borra por esa ruta). Cada entrada se mira con
    `lstat(nombre, dir_fd=…)` justo antes de actuar: un enlace se desenlaza y nunca se sigue; una carpeta se abre con
    `O_NOFOLLOW` relativa a `dirfd` y se recorre solo si su `fstat` coincide con esa vista; antes de cada `rmdir` y
    `unlink` se vuelve a comprobar la entrada. `RECORRER` vacía una carpeta sin quitarla; `omitir_no_vacias` deja en
    pie las carpetas que no quedan vacías. Devuelve False si algo no coincide o falla: quien llama aborta.
    `gancho_hijo(dirfd, nombre)` lo usan solo las pruebas, entre la vista de la entrada y su borrado."""
    try:
        for nombre in nombres:
            vista = os.stat(nombre, dir_fd=dirfd, follow_symlinks=False)
            if gancho_hijo is not None:
                gancho_hijo(dirfd, nombre)
            accion = BORRAR if elegir is None else elegir(ruta, dirfd, nombre, vista)
            if accion == SALTAR:
                continue
            hijo_ruta = os.path.join(ruta, nombre)
            if stat.S_ISDIR(vista.st_mode):
                if vista.st_dev != dispositivo:
                    return False
                hijo = os.open(nombre, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=dirfd)
                try:
                    if not _misma_identidad(os.fstat(hijo), vista):
                        return False
                    subnombres = _enumerar(hijo)
                    if subnombres is None or not _procesar(
                            hijo, dispositivo, hijo_ruta, subnombres, elegir=elegir, gancho_hijo=gancho_hijo,
                            omitir_no_vacias=omitir_no_vacias, registro=registro):
                        return False
                finally:
                    os.close(hijo)
                if accion == RECORRER:
                    continue
                if not _sigue_siendo(dirfd, nombre, vista):
                    return False
                try:
                    os.rmdir(nombre, dir_fd=dirfd)
                except OSError as fallo:
                    if omitir_no_vacias and fallo.errno in (errno.ENOTEMPTY, errno.EEXIST):
                        continue
                    raise
            else:
                if accion == RECORRER:
                    continue
                if not _sigue_siendo(dirfd, nombre, vista):
                    return False
                # Archivos, enlaces (también a carpetas), sockets y demás: se desenlazan sin seguirlos.
                os.unlink(nombre, dir_fd=dirfd)
            if registro is not None:
                registro.append(hijo_ruta)
    except OSError:
        return False
    return True


def _retirar_carpeta(ruta: str, identidad: os.stat_result) -> bool:
    """Quita la carpeta `ruta` (ya vacía) por el descriptor de su padre, tras comprobar que sigue siendo la vista."""
    padre, nombre = os.path.split(os.path.abspath(ruta))
    abierto = _abrir_carpeta(padre)
    if abierto is None:
        return False
    pfd, _ = abierto
    try:
        if not _sigue_siendo(pfd, nombre, identidad):
            return False
        os.rmdir(nombre, dir_fd=pfd)
        return True
    except OSError:
        return False
    finally:
        os.close(pfd)


def _borrado_en_carpeta(ruta: str, limite: str, *, elegir=None, gancho=None, gancho_hijo=None,
                        omitir_no_vacias: bool = False, retirar_raiz: bool = False, registro=None) -> bool:
    """Punto único de borrado dentro de una carpeta validada: la limpieza de residuos HF, de enlaces MLX y de
    `_borrar_arbol` pasan por aquí. Valida `ruta` dentro de `limite` (sin enlace), la abre fijando su identidad,
    enumera sus entradas, llama a `gancho` (solo pruebas), comprueba que la ruta sigue siendo esa carpeta y aplica
    `elegir` por descriptor. Tras validar, todo el borrado sigue al descriptor: una sustitución de la ruta después de
    esa comprobación no desvía nada hacia fuera. `retirar_raiz` quita también la carpeta si queda vacía."""
    try:
        if not isinstance(ruta, str) or not ruta or os.path.islink(ruta):
            return False
        real, lim = _lexica(ruta), os.path.realpath(limite)
        if real == lim or not _dentro(real, lim):
            return False
    except (OSError, ValueError):
        return False
    abierto = _abrir_carpeta(ruta)
    if abierto is None:
        return False
    fd, identidad = abierto
    try:
        nombres = _enumerar(fd)
        if nombres is None:
            return False
        if gancho is not None:
            gancho(ruta)
        if not _ruta_sigue(ruta, identidad):
            return False
        if not _procesar(fd, identidad.st_dev, ruta, nombres, elegir=elegir, gancho_hijo=gancho_hijo,
                         omitir_no_vacias=omitir_no_vacias, registro=registro):
            return False
    finally:
        os.close(fd)
    if not retirar_raiz:
        return True
    if not _retirar_carpeta(ruta, identidad):
        return False
    if registro is not None:
        registro.append(ruta)
    return True


def _borrar_arbol(top: str, limite: str, *, gancho=None, gancho_hijo=None) -> bool:
    """Borra `top` sin seguir enlaces ni volver a resolver nombres (`_borrado_en_carpeta`). `gancho` (antes de
    comprobar la ruta) y `gancho_hijo` (por entrada) son solo para las pruebas de sustitución (TOCTOU)."""
    return _borrado_en_carpeta(top, limite, gancho=gancho, gancho_hijo=gancho_hijo, retirar_raiz=True)


def _elegir_nombre(nombre_buscado: str):
    """Quita un único archivo de la carpeta, el que tiene ese nombre; el resto se deja."""
    def elegir(ruta_dir, dirfd, nombre, vista):
        return BORRAR if nombre == nombre_buscado and not stat.S_ISDIR(vista.st_mode) else SALTAR
    return elegir


def _elegir_ref(rev: str):
    """Quita los archivos de `refs` cuyo contenido es la revisión retirada; las carpetas se recorren sin quitarse."""
    def elegir(ruta_dir, dirfd, nombre, vista):
        if stat.S_ISDIR(vista.st_mode):
            return RECORRER
        if not stat.S_ISREG(vista.st_mode):
            return SALTAR
        try:
            fd = os.open(nombre, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dirfd)
        except OSError:
            return SALTAR
        try:
            with os.fdopen(fd, encoding="utf-8") as archivo:
                contenido = archivo.read().strip()
        except (OSError, UnicodeDecodeError):
            return SALTAR
        return BORRAR if contenido == rev else SALTAR
    return elegir


def _residuos_hf(u: dict, *, repo_compartido: bool = False, gancho_hijo=None) -> list[str]:
    """Tras quitar el modelo: metadatos de su revisión, auxiliares suyos y el repo si queda solo suyo.

    `repo_compartido` lo marca el catálogo: otro modelo usa el mismo repo. En ese caso solo se retiran
    carpetas vacías y los metadatos de ESTA revisión; nunca se borra un posible auxiliar compartido.
    Cada borrado va por descriptores de su carpeta (`_borrado_en_carpeta`) dentro del repo HF del modelo.
    """
    repo, rev, hechos = u.get("repo"), u.get("revision"), []
    if not repo or not rev or not _repo_hf_valido(repo):
        return hechos
    repo = os.path.realpath(repo)
    snapshot = os.path.join(repo, "snapshots", rev)
    arbol = os.path.join(repo, "trees", f"{rev}.json")
    if os.path.lexists(arbol) and _dentro(os.path.realpath(arbol), repo):
        _borrado_en_carpeta(os.path.join(repo, "trees"), repo, elegir=_elegir_nombre(f"{rev}.json"),
                            gancho_hijo=gancho_hijo, registro=hechos)
    if os.path.isdir(snapshot) and _dentro(os.path.realpath(snapshot), repo):
        if repo_compartido:
            hechos += _rmdir_vacias(snapshot, repo, gancho_hijo=gancho_hijo)
        elif _borrar_arbol(snapshot, repo):
            # README, plantillas y demás auxiliares de esta revisión: no los comparte otro modelo.
            hechos.append(snapshot)
    if not os.path.lexists(snapshot) and _dentro(os.path.realpath(os.path.dirname(snapshot)), repo):
        _borrado_en_carpeta(os.path.join(repo, "refs"), repo, elegir=_elegir_ref(rev), gancho_hijo=gancho_hijo,
                            registro=hechos)
        ne = os.path.join(repo, ".no_exist", rev)
        if os.path.isdir(ne) and not os.path.islink(ne) and _dentro(os.path.realpath(ne), repo) \
                and _borrar_arbol(ne, repo):
            hechos.append(ne)
    for sub in ("snapshots", "refs", "blobs", ".no_exist", "trees"):
        p = os.path.join(repo, sub)
        if os.path.isdir(p) and not os.path.islink(p):
            hechos += _rmdir_vacias(p, repo, gancho_hijo=gancho_hijo)
    if not repo_compartido and not _quedan_snapshots(repo) and not _blobs_compartidos(repo) and _repo_hf_valido(repo):
        comunes = cache_hf.comunes_de(repo)
        if _borrar_arbol(repo, raiz()):
            hechos += [repo, *(comun for comun in sorted(comunes) if cache_hf.liberar(comun))]
    return hechos


def _cerrar_residuos(c: dict) -> list[str]:
    hechos = []
    ajenos = {}
    for repo, modelos in (c.get("repos_ajenos") or {}).items():
        ajenos[os.path.realpath(repo)] = modelos
    for u in c["unidades"]:
        if u["tipo"] == "hf":
            hechos += _residuos_hf(u, repo_compartido=bool(ajenos.get(os.path.realpath(u.get("repo") or ""))))
        elif u["tipo"] == "carpeta":
            hechos += _rmdir_vacias(u["top"], raiz())
        elif os.path.isdir(u["top"]) and not os.listdir(u["top"]) and not _estructural(u["top"]):
            hechos += _rmdir_vacias(u["top"], raiz())
    hechos += _limpiar_enlaces_mlx(c["id"], c["unidades"])
    return hechos


_RENAME_EXCL = 0x00000004


def _renombrar_sin_pisar(pfd: int, origen: str, destino: str) -> bool:
    """Renombra `origen` a `destino` dentro de la carpeta `pfd` sin sustituir nada que ya exista en `destino`:
    `renameatx_np` con `RENAME_EXCL` en macOS y, si no está, `link` + `unlink` (el enlace también falla si el
    destino existe). False si no se pudo renombrar; entonces `origen` sigue donde estaba."""
    try:
        import ctypes

        funcion = ctypes.CDLL(None, use_errno=True).renameatx_np
    except (OSError, AttributeError):
        funcion = None
    if funcion is not None:
        funcion.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
        funcion.restype = ctypes.c_int
        return funcion(pfd, os.fsencode(origen), pfd, os.fsencode(destino), _RENAME_EXCL) == 0
    try:
        os.link(origen, destino, src_dir_fd=pfd, dst_dir_fd=pfd, follow_symlinks=False)
    except OSError:
        return False
    os.unlink(origen, dir_fd=pfd)
    return True


def _desenlazar_verificado(ruta: str, dev: int, ino: int, gancho=None, gancho_previo=None) -> str:
    """Quita `ruta` solo si sigue siendo el elemento medido (dispositivo, inodo y tipo) y está dentro de la raíz. Su
    carpeta se abre sin seguir enlaces y todo va por el descriptor de esa carpeta: la entrada se aparta a un nombre
    aleatorio, se vuelve a medir allí y solo entonces se desenlaza; si ya no es la medida, vuelve a su nombre sin pisar
    nada y no se borra (si su nombre ya está ocupado, `Rechazo` indica dónde se conserva). Devuelve "borrado",
    "ausente" o "cambiado". `gancho(ruta)` lo usan solo las pruebas, antes de la comprobación; `gancho_previo(carpeta)`
    también es solo de pruebas: corre tras la comprobación y antes de apartar la entrada."""
    real = _lexica(ruta)
    if not _dentro(real, raiz()):
        return "cambiado"
    if gancho is not None:
        gancho(ruta)
    padre, nombre = os.path.split(real)
    abierto = _abrir_carpeta(padre)
    if abierto is None:
        return "cambiado" if os.path.isdir(padre) else "ausente"
    pfd, _ = abierto
    try:
        try:
            vista = os.stat(nombre, dir_fd=pfd, follow_symlinks=False)
        except FileNotFoundError:
            return "ausente"
        if (vista.st_dev, vista.st_ino) != (dev, ino):
            return "cambiado"
        if gancho_previo is not None:
            gancho_previo(padre)
        # Entre la comprobación y el borrado la entrada puede cambiar de objeto. Se aparta a un nombre que solo conoce
        # este proceso y se mide ahí: lo que se desenlaza es lo que se acaba de medir. La ventana que queda exige
        # adivinar el token aleatorio y está fuera del modelo de amenaza.
        apartado = f".brida-borrando-{secrets.token_hex(16)}"
        try:
            os.rename(nombre, apartado, src_dir_fd=pfd, dst_dir_fd=pfd)
        except FileNotFoundError:
            return "ausente"
        ahora = os.stat(apartado, dir_fd=pfd, follow_symlinks=False)
        tipo = stat.S_IFMT(vista.st_mode)
        if (ahora.st_dev, ahora.st_ino, stat.S_IFMT(ahora.st_mode)) != (dev, ino, tipo):
            # No es lo autorizado: vuelve a su nombre. Si ese nombre ya está ocupado no se pisa; el objeto queda
            # intacto con el nombre apartado, que se cita en el error para poder recuperarlo.
            if not _renombrar_sin_pisar(pfd, apartado, nombre):
                raise Rechazo("cambiado", f"{real} cambió durante la operación; el objeto encontrado se conserva "
                                          f"como {os.path.join(padre, apartado)}")
            return "cambiado"
        try:
            os.unlink(apartado, dir_fd=pfd)
        except OSError as error:
            # No se pudo borrar (p. ej. marca de inmutable): la entrada vuelve a su nombre antes de propagar el error.
            if not _renombrar_sin_pisar(pfd, apartado, nombre):
                raise Rechazo("cambiado", f"no se pudo borrar {real} ({error}); se conserva como "
                                          f"{os.path.join(padre, apartado)}") from error
            raise
        return "borrado"
    finally:
        os.close(pfd)


def _borrar_definitivo(c: dict, *, gancho=None) -> tuple[int, int, list[str]]:
    """Borra los enlaces del árbol del modelo y el contenido que es solo suyo; nada compartido. Antes de cada borrado
    comprueba que el elemento es el mismo (dev+inode) que se midió al calcular el impacto (`_desenlazar_verificado`). Lo del
    almacén común va al final: antes se quitan los enlaces que llevan a él."""
    borrados, liberados, conservados = 0, 0, []
    vistos, comunes = set(), {}
    for u in c["unidades"]:
        for e in u["archivos"]:
            if "blob" in e:
                comunes[e["blob"]] = e
            elif e["tipo"] == "blob" and _borrable(e) and (e["dev"], e["ino"]) not in vistos:
                if _desenlazar_verificado(e["real"], e["dev"], e["ino"], gancho) != "borrado":
                    raise Rechazo("cambiado", f"{e['real']} cambió durante la operación")
                vistos.add((e["dev"], e["ino"]))
                liberados += e["bytes"]
                borrados += 1
            elif e["tipo"] == "blob" and e["contenido_compartido"]:
                conservados.append(e["real"])
            if not _enlace_borrable(e):
                conservados.append(e["ruta"])
                continue
            estado = _desenlazar_verificado(e["ruta"], e["ldev"], e["lino"], gancho)
            if estado == "ausente":
                continue
            if estado == "cambiado":
                raise Rechazo("cambiado", f"{e['ruta']} cambió durante la operación")
            borrados += 1
            if e["tipo"] == "archivo":
                liberados += e["bytes"]
    for blob, e in comunes.items():
        if e["blob_compartido"]:
            conservados.append(e["real"])
            continue
        if _desenlazar_verificado(blob, e["bdev"], e["bino"], gancho) != "borrado":
            raise Rechazo("cambiado", f"{blob} cambió durante la operación")
        borrados += 1
        with cache_hf.libre(e["real"]) as sin_uso:   # otro repositorio pudo empezar a usarlo desde la confirmación
            if not sin_uso or not _borrable(e):
                conservados.append(e["real"])
                continue
            if _desenlazar_verificado(e["real"], e["dev"], e["ino"], gancho) != "borrado":
                raise Rechazo("cambiado", f"{e['real']} cambió durante la operación")
            cache_hf.olvidar_referencias(e["real"])
        borrados += 1
        liberados += e["bytes"]
    return borrados, liberados, conservados


def eliminar(datos: dict) -> dict:
    try:
        rutas.exigir_nvme()
    except rutas.SinNvme as e:
        raise Rechazo("volumen", str(e)) from e
    ident = _ident_valido(datos.get("id"))
    with util.cerrojo(rutas.estado(f"gestion-{_slug_archivo(ident)}.lock")):
        return _eliminar_bajo_cerrojo(datos, ident)


def _eliminar_bajo_cerrojo(datos: dict, ident: str) -> dict:
    modo, fase, token = datos.get("modo"), datos.get("fase") or "ejecutar", datos.get("token")
    solicitud = _solicitud("eliminar", ident, modo, None)
    if modo == "papelera" and fase == "confirmar":
        return _cerrar_papelera(ident, token, solicitud)
    info, c, huella = _calcular("eliminar", ident, modo)
    if info["bloqueos"]:
        raise Rechazo("bloqueado", info["bloqueos"][0]["mensaje"], {"bloqueos": info["bloqueos"]})
    if modo == "papelera":
        if fase != "preparar":
            raise Rechazo("fase_invalida", "la Papelera se hace en dos fases: preparar y confirmar")
        supervivientes = _supervivientes_papelera(c, info["reciclar"])
        _marcar_preparado(token, solicitud, huella, reciclar=info["reciclar"], supervivientes=supervivientes,
                          unidades=[_unidad_residuos(u) for u in c["unidades"]],
                          repos_ajenos=c.get("repos_ajenos") or {})
        return _ok("eliminar", {"id": ident, "modo": modo, "fase": "preparar", "reciclar": info["reciclar"],
                                "raiz": raiz(), "bytes_liberables": info["bytes_liberables"]})
    if modo != "definitivo":
        raise Rechazo("modo_invalido", "modo de eliminación: papelera o definitivo")
    if datos.get("nombre_confirmado") != ident:
        raise Rechazo("nombre_no_coincide", "para borrar definitivamente escribe el identificador exacto del modelo")
    _consumir_token(token, solicitud, huella)
    quitada = _quitar_alta(ident)
    try:
        borrados, liberados, conservados = _borrar_definitivo(c)
    except Exception as e:
        _reponer_alta(ident, quitada)
        _registrar("eliminar", ident, "fallido", {"modo": modo, "mensaje": str(e)[:300]})
        raise
    residuos = _cerrar_residuos(c)
    liberados += _quitar_conversaciones(ident)
    _publicar()
    _registrar("eliminar", ident, "completado", {"modo": modo, "bytes_liberados": liberados, "archivos": borrados})
    return _ok("eliminar", {"id": ident, "modo": modo, "borrados_n": borrados, "bytes_liberados": liberados,
                            "conservados": conservados, "residuos": residuos,
                            "catalogo": {"override_quitado": quitada is not None,
                                         "nota": None if quitada is not None else
                                         "detectado por escaneo: sale del catálogo en el próximo escaneo"}})


def _quitar_conversaciones(ident: str) -> int:
    """Las conversaciones que guardó el modelo se van con él. Que no se puedan borrar no deshace la eliminación."""
    from . import conversaciones_disco
    try:
        return conversaciones_disco.quitar_modelo(ident)
    except (OSError, RuntimeError):
        return 0


def _unidad_residuos(u: dict) -> dict:
    return {"tipo": u["tipo"], "top": u["top"], "repo": u["repo"], "revision": u["revision"],
            "comunes": sorted({e["real"] for e in u["archivos"] if "blob" in e})}


def _supervivientes_papelera(c: dict, reciclar: list[str]) -> list[dict]:
    """Firma por dev+inode los padres, hermanos y archivos que la Papelera debe conservar."""
    base = raiz()
    objetivos = {os.path.abspath(p) for p in reciclar}
    registros: dict[str, dict] = {}

    def agregar(ruta: str) -> None:
        ruta = os.path.abspath(ruta)
        if ruta in registros or not os.path.lexists(ruta) or not _dentro(_lexica(ruta), base):
            return
        try:
            st = os.lstat(ruta)
        except OSError:
            return
        registros[ruta] = {"ruta": ruta, "dev": st.st_dev, "ino": st.st_ino}

    def prevista_para_reciclar(ruta: str) -> bool:
        return any(ruta == objetivo or _dentro(ruta, objetivo) for objetivo in objetivos)

    for objetivo in objetivos:
        padre = os.path.dirname(objetivo)
        actual = padre
        while _dentro(_lexica(actual), base):
            agregar(actual)
            if actual == base:
                break
            actual = os.path.dirname(actual)
        if os.path.isdir(padre) and not os.path.islink(padre):
            try:
                for hijo in os.scandir(padre):
                    if not prevista_para_reciclar(hijo.path):
                        agregar(hijo.path)
            except OSError:
                continue

    for archivo in c["archivos"]:
        for ruta in (archivo.get("ruta"), archivo.get("real")):
            if isinstance(ruta, str) and not prevista_para_reciclar(os.path.abspath(ruta)):
                agregar(ruta)
    return sorted(registros.values(), key=lambda item: item["ruta"])


def _identidad_preservada(item: dict) -> bool:
    ruta = item.get("ruta")
    if not isinstance(ruta, str) or not _dentro(_lexica(ruta), raiz()):
        return False
    try:
        st = os.lstat(ruta)
    except OSError:
        return False
    return st.st_dev == item.get("dev") and st.st_ino == item.get("ino")


def _cerrar_papelera(ident: str, token, solicitud: dict) -> dict:
    with _cerrojo_tokens():
        rec = _validar_token(token, solicitud)
        if not rec.get("preparado"):
            raise Rechazo("fase_invalida", "falta preparar la Papelera con esta confirmación")
        quedan = [p for p in rec.get("reciclar") or [] if os.path.lexists(p)]
        if quedan:
            raise Rechazo("papelera_incompleta", "la Papelera no recibió todo: " + ", ".join(quedan),
                          {"quedan": quedan})
        faltan = [item["ruta"] for item in rec.get("supervivientes") or [] if not _identidad_preservada(item)]
        if faltan:
            raise Rechazo("papelera_incompleta", "la Papelera retiró archivos que debían conservarse: "
                          + ", ".join(faltan), {"faltan": faltan})
        if any(m.get("id") == ident and (m.get("activo") or m.get("trabajando"))
               for m in (_estado_servidor().get("modelos") or [])):
            raise Rechazo("impacto_cambiado", "el modelo se cargó durante la preparación: revisa el impacto otra vez")
        rec["consumido"] = True
        util.guardar_json(_ruta_token(token), rec, 0o600)
    c = {"id": ident, "unidades": [{**u, "archivos": []} for u in rec.get("unidades") or []],
         "repos_ajenos": rec.get("repos_ajenos") or {}}
    quitada = _quitar_alta(ident)
    residuos = _cerrar_residuos(c)
    _quitar_conversaciones(ident)
    _publicar()
    _registrar("eliminar", ident, "completado", {"modo": "papelera", "reciclados": len(rec.get("reciclar") or [])})
    return _ok("eliminar", {"id": ident, "modo": "papelera", "fase": "confirmar", "residuos": residuos,
                            "reciclados": rec.get("reciclar") or [],
                            "catalogo": {"override_quitado": quitada is not None}})


# ── Copia verificada ──────────────────────────────────────────────────────────────────────────────────────────
def _sha256(ruta: str, cancelado=None, al_leer=None) -> str:
    h = hashlib.sha256()
    with open(ruta, "rb") as f:
        while bloque := f.read(TROZO):
            if cancelado and cancelado():
                raise Cancelado()
            h.update(bloque)
            if al_leer:
                al_leer(len(bloque))
    return h.hexdigest()


def _copiar_verificado(origen: str, destino: str, sha: str, cancelado, al_leer) -> None:
    """Copia con el hash del origen ya calculado: hash del flujo copiado y relectura de la copia. `.parte` hasta que
    coincide; si no, se borra y falla."""
    parte = destino + ".parte"
    os.makedirs(os.path.dirname(destino), exist_ok=True)
    try:
        h = hashlib.sha256()
        # O_NOFOLLOW: ni el origen validado ni el `.parte` pueden cambiarse por un enlace entre la
        # comprobación y la copia (un respaldo manipulado o un parcial preparado por otro).
        fd_origen = os.open(origen, os.O_RDONLY | os.O_NOFOLLOW)
        try:
            fd_parte = os.open(parte, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
        except BaseException:
            os.close(fd_origen)
            raise
        with os.fdopen(fd_origen, "rb") as fi, os.fdopen(fd_parte, "wb") as fo:
            while bloque := fi.read(TROZO):
                if cancelado():
                    raise Cancelado()
                fo.write(bloque)
                h.update(bloque)
                al_leer(len(bloque))
            fo.flush()
            os.fsync(fo.fileno())
        if h.hexdigest() != sha:
            raise RuntimeError(f"el origen cambió durante la copia: {origen}")
        if _sha256(parte, cancelado, al_leer) != sha:
            raise RuntimeError(f"la copia no coincide con el origen: {destino}")
        os.replace(parte, destino)
    except BaseException:
        with contextlib.suppress(OSError):
            os.unlink(parte)
        raise


def _rel_segura(rel) -> str:
    if not isinstance(rel, str) or not rel or "\0" in rel or "\\" in rel or rel.startswith("/"):
        raise Rechazo("receta_invalida", f"ruta no válida en la receta: {rel!r}")
    partes = rel.split("/")
    if any(p in ("", ".", "..") for p in partes):
        raise Rechazo("receta_invalida", f"ruta no válida en la receta: {rel!r}")
    return rel


# ── Respaldar ─────────────────────────────────────────────────────────────────────────────────────────────────
def _parcial_respaldo(destino: str, ident: str) -> str:
    return os.path.join(destino, f".{_slug_archivo(ident)}{SUFIJO_PAQUETE}.parcial")


def _bytes_parcial(parcial: str) -> int:
    diario = util.leer_json(os.path.join(parcial, "diario.json"), {}) or {}
    return sum(int(a.get("tam") or 0) for a in (diario.get("archivos") or {}).values() if a.get("copiado"))


def _componentes(c: dict) -> list[dict]:
    comps = []
    for i, u in enumerate(c["unidades"]):
        nombre = re.sub(r"[^A-Za-z0-9._-]", "_", os.path.basename(u["top"])) or "modelo"
        archivos = [e for e in u["archivos"] if e["tipo"] in ("archivo", "blob", "enlace") and e.get("real")]
        comps.append({"carpeta": f"c{i}-{nombre}", "unidad": u, "archivos": archivos})
    return comps


def _sin_secretos(valor):
    if isinstance(valor, dict):
        return {k: _sin_secretos(v) for k, v in valor.items() if not RE_CLAVE_SECRETA.search(str(k))}
    if isinstance(valor, list):
        return [_sin_secretos(v) for v in valor]
    return valor


def _sin_ejecucion(valor):
    """La receta nunca transporta orden de ejecución ni entorno del motor."""
    if isinstance(valor, dict):
        return {k: _sin_ejecucion(v) for k, v in valor.items() if k not in CLAVES_EJECUCION}
    if isinstance(valor, list):
        return [_sin_ejecucion(v) for v in valor]
    return valor


def _sin_ejecucion_anidada(valor):
    """Quita `wrapper` y `python` a cualquier profundidad de un bloque `respaldo`."""
    if isinstance(valor, dict):
        return {k: _sin_ejecucion_anidada(v) for k, v in valor.items() if k not in CLAVES_EJECUCION_ANIDADAS}
    if isinstance(valor, list):
        return [_sin_ejecucion_anidada(v) for v in valor]
    return valor


def _portable(valor, mapeos: list[tuple[str, str]]):
    """Rutas del modelo → `@cN/rel`; rutas del HOME → `~/…`; sin rutas absolutas de esta máquina."""
    h = os.path.expanduser("~")
    if isinstance(valor, str) and valor.startswith(("/", "~/")):
        ruta = os.path.expanduser(valor)
        lex = _lexica(ruta) if os.path.lexists(ruta) else ruta
        for origen, marca in mapeos:
            for forma in (ruta, lex):
                if forma == origen or forma.startswith(origen + "/"):
                    return marca + forma[len(origen):]
        return "~" + ruta[len(h):] if ruta.startswith(h + "/") else valor
    if isinstance(valor, dict):
        return {k: _portable(v, mapeos) for k, v in valor.items()}
    if isinstance(valor, list):
        return [_portable(v, mapeos) for v in valor]
    return valor


def _perfil_g2(ident: str):
    """Configuración óptima del perfil, si ese módulo está instalado (import protegido)."""
    try:
        from . import perfiles  # type: ignore[attr-defined]
    except ImportError:
        return None
    try:
        return (perfiles.leer().get("perfiles") or {}).get(ident)
    except Exception:  # noqa: BLE001
        return None


def _medidas(ident: str):
    try:
        from . import medidas
        return medidas.representativas().get(ident)
    except Exception:  # noqa: BLE001
        return None


def _receta(c: dict, comps: list[dict], hashes: dict) -> dict:
    ident = c["id"]
    entrada = _overrides().get(ident) or c["spec"]
    mapeos = []
    for comp in comps:
        u = comp["unidad"]
        marca = "@" + comp["carpeta"]
        mapeos.append((u["top"], marca))
    entrada = _portable(_sin_ejecucion(_sin_secretos({k: v for k, v in entrada.items() if k != "origen"})), mapeos)
    return {
        "formato": FORMATO_RESPALDO, "version": 1, "creado": _iso(time.time()), "id": ident,
        "motor": c["spec"].get("motor_elegido") or c["spec"].get("motor"), "contexto": c["spec"].get("contexto"),
        "perfil": _perfil_g2(ident), "medidas": _medidas(ident), "catalogo": entrada,
        "componentes": [{"carpeta": comp["carpeta"], "tipo": comp["unidad"]["tipo"],
                         "repo": os.path.basename(comp["unidad"]["repo"]) if comp["unidad"]["repo"] else None,
                         "revision": comp["unidad"]["revision"],
                         "archivos": [{"ruta": e["rel"], "bytes": e["tam"], "sha256": hashes[f"{comp['carpeta']}/{e['rel']}"],
                                       "rol": e["rol"]} for e in comp["archivos"]]}
                        for comp in comps],
    }


class _Progreso:
    """Progreso en bytes del modelo: cada archivo pasa tres veces (hash del origen, copia y relectura)."""

    def __init__(self, jid: str | None, total: int, pasadas: int = 3):
        self.jid, self.total, self.pasadas = jid, max(total, 1), pasadas
        self.hecho, self.ultimo, self.paso = 0, 0.0, "preparando"

    def leer(self, n: int) -> None:
        self.hecho += n
        self.emitir()

    def emitir(self, forzar: bool = False) -> None:
        if not self.jid or (not forzar and time.monotonic() - self.ultimo < 0.5):
            return
        self.ultimo = time.monotonic()
        from . import trabajos
        t = trabajos.leer(self.jid) or {}
        meta = dict(t.get("meta") or {})
        meta["progreso"] = {"hechos": min(self.total, self.hecho // self.pasadas), "total": self.total,
                            "unidad": "bytes"}
        meta["paso"] = self.paso
        trabajos.actualizar(self.jid, meta=meta)


def _ejecutar_respaldo(meta: dict, cancelado, jid: str | None = None) -> dict:
    ident, destino = meta["id_modelo"], meta["destino"]
    c = contenido(ident, estricto=True)
    if _huella_respaldo(c, destino) != meta["huella_contenido"]:
        raise Rechazo("impacto_cambiado", "el modelo cambió desde la confirmación")
    comps = _componentes(c)
    total = sum(e["tam"] for comp in comps for e in comp["archivos"])
    paquete, parcial = os.path.join(destino, _slug_archivo(ident) + SUFIJO_PAQUETE), _parcial_respaldo(destino, ident)
    if os.path.lexists(paquete):
        raise Rechazo("ya_existe", f"ya hay un respaldo en {paquete}")
    os.makedirs(parcial, mode=0o700, exist_ok=True)
    ruta_diario = os.path.join(parcial, "diario.json")
    diario = util.leer_json(ruta_diario, {}) or {}
    if diario.get("id") != ident:
        diario = {"id": ident, "archivos": {}}
    hecho = sum(int(a.get("tam") or 0) for a in diario["archivos"].values() if a.get("copiado"))
    libre = _espacio(destino)["libre"]
    if libre is not None and libre < total - hecho + MARGEN_ESPACIO:
        raise Rechazo("sin_espacio", "no cabe en el destino")
    prog = _Progreso(jid, total)
    hashes = {}
    for comp in comps:
        for e in comp["archivos"]:
            clave = f"{comp['carpeta']}/{_rel_segura(e['rel'])}"
            destino_archivo = os.path.join(parcial, "archivos", comp["carpeta"], e["rel"])
            st = os.stat(e["real"])
            firma = [st.st_size, st.st_mtime_ns, st.st_ino]
            previo = diario["archivos"].get(clave) or {}
            if previo.get("firma") == firma and RE_SHA.match(str(previo.get("sha256") or "")):
                sha = previo["sha256"]
                prog.leer(st.st_size)
            else:
                prog.paso = f"calculando la huella de {e['rel']}"
                sha = _sha256(e["real"], cancelado, prog.leer)
                previo = {"firma": firma, "sha256": sha, "tam": st.st_size, "copiado": False}
            hashes[clave] = sha
            if previo.get("copiado") and os.path.isfile(destino_archivo) and \
                    os.path.getsize(destino_archivo) == st.st_size:
                prog.paso = f"comprobando lo ya copiado: {e['rel']}"
                if _sha256(destino_archivo, cancelado, lambda n: prog.leer(2 * n)) == sha:
                    continue
            previo["copiado"] = False
            diario["archivos"][clave] = previo
            util.guardar_json(ruta_diario, diario, 0o600)
            prog.paso = f"copiando {e['rel']}"
            _copiar_verificado(e["real"], destino_archivo, sha, cancelado, prog.leer)
            if os.stat(e["real"]).st_mtime_ns != st.st_mtime_ns:
                os.unlink(destino_archivo)
                raise RuntimeError(f"el origen cambió durante la copia: {e['rel']}")
            previo["copiado"] = True
            diario["archivos"][clave] = previo
            util.guardar_json(ruta_diario, diario, 0o600)
    receta = _receta(c, comps, hashes)
    util.guardar_json(os.path.join(parcial, "receta.json"), receta, 0o600)
    os.unlink(ruta_diario)
    os.rename(parcial, paquete)
    prog.paso = "completado"
    prog.hecho = prog.total * prog.pasadas
    prog.emitir(forzar=True)
    return {"paquete": paquete, "bytes": total, "archivos_n": sum(len(x["archivos"]) for x in comps)}


def _huella_respaldo(c: dict, destino: str) -> str:
    return _huella(destino, _firma_contenido(c))


# ── Restaurar ─────────────────────────────────────────────────────────────────────────────────────────────────
def _validar_claves_override(entrada: dict) -> None:
    desconocidas = set(entrada) - CLAVES_OVERRIDE - CLAVES_EJECUCION
    if desconocidas:
        raise Rechazo("receta_invalida", "claves de catálogo no permitidas: " + ", ".join(sorted(desconocidas)))
    motores = entrada.get("motores")
    if motores is not None:
        if not isinstance(motores, dict):
            raise Rechazo("receta_invalida", "motores no es un objeto válido")
        for nombre, spec in motores.items():
            if not isinstance(nombre, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", nombre) or \
                    not isinstance(spec, dict):
                raise Rechazo("receta_invalida", "definición de motor no válida")
            desconocidas = set(spec) - CLAVES_MOTOR
            if desconocidas:
                raise Rechazo("receta_invalida", "claves de motor no permitidas: " + ", ".join(sorted(desconocidas)))
    respaldo = entrada.get("respaldo")
    if respaldo is not None:
        if not isinstance(respaldo, dict) or set(respaldo) - CLAVES_OVERRIDE - CLAVES_EJECUCION:
            raise Rechazo("receta_invalida", "respaldo con claves no permitidas")


def _validar_forma_pesos(entrada: dict, carpetas: set[str]) -> None:
    """Cada referencia de peso debe ser absoluta o un marcador de componente conocido."""
    def valor_peso(valor):
        if valor is None:
            return
        if isinstance(valor, list):
            for elemento in valor:
                valor_peso(elemento)
            return
        if not isinstance(valor, str) or not valor:
            raise Rechazo("receta_invalida", "un campo de pesos no contiene una ruta válida")
        if valor.startswith("@"):
            marca = valor[1:].split("/", 1)[0]
            if marca not in carpetas:
                raise Rechazo("receta_invalida", "campo de pesos con componente desconocido")
        elif not valor.startswith(("/", "~/")):
            raise Rechazo("receta_invalida", "los campos de pesos deben usar rutas absolutas o componentes")

    def recorrer(obj):
        if isinstance(obj, dict):
            for clave, valor in obj.items():
                if clave in CAMPOS_PESOS:
                    valor_peso(valor)
                elif isinstance(valor, (dict, list)):
                    recorrer(valor)
        elif isinstance(obj, list):
            for elemento in obj:
                recorrer(elemento)

    recorrer(entrada)


def _referencias_pesos_recursivas(entrada: dict, prefijo: str = ""):
    for clave, valor in entrada.items():
        campo = f"{prefijo}.{clave}" if prefijo else clave
        if clave in CAMPOS_PESOS:
            for ruta in (valor if isinstance(valor, list) else [valor]):
                if isinstance(ruta, str):
                    yield campo, ruta
        elif isinstance(valor, dict):
            yield from _referencias_pesos_recursivas(valor, campo)
        elif isinstance(valor, list):
            for i, item in enumerate(valor):
                if isinstance(item, dict):
                    yield from _referencias_pesos_recursivas(item, f"{campo}[{i}]")


def _entrada_restaurada(entrada: dict, componentes: list[dict], final: str) -> dict:
    """Restaura solo configuración de catálogo conocida y con todos los pesos dentro del destino."""
    _validar_claves_override(entrada)
    carpetas = {c["carpeta"] for c in componentes}
    _validar_forma_pesos(entrada, carpetas)
    mapeos = [("@" + c["carpeta"], os.path.join(final, c["carpeta"])) for c in componentes]
    salida = _sin_ejecucion(_remapear(entrada, mapeos))
    if isinstance(salida.get("respaldo"), dict):
        salida["respaldo"] = _sin_ejecucion_anidada(salida["respaldo"])
    base_final = os.path.realpath(final)
    for campo, valor in _referencias_pesos_recursivas(salida):
        real = os.path.realpath(os.path.expanduser(valor))
        if not _dentro(real, base_final):
            raise Rechazo("receta_invalida", f"el campo {campo} debe apuntar dentro del modelo restaurado")
    return salida


def _validar_receta(paquete: str) -> dict:
    real = os.path.realpath(paquete) if isinstance(paquete, str) and paquete.startswith("/") else None
    if not real or not os.path.isdir(real):
        raise Rechazo("paquete_invalido", "elige la carpeta .brida-respaldo")
    ruta_receta = os.path.join(real, "receta.json")
    if os.path.islink(ruta_receta) or not os.path.isfile(ruta_receta) or os.path.getsize(ruta_receta) > 8 << 20:
        raise Rechazo("receta_invalida", "falta receta.json o no es un archivo normal")
    receta = util.leer_json(ruta_receta, None)
    if not isinstance(receta, dict) or receta.get("formato") != FORMATO_RESPALDO or receta.get("version") != 1:
        raise Rechazo("receta_invalida", "no es un respaldo de Brida")
    _ident_valido(receta.get("id"))
    comps = receta.get("componentes")
    if not isinstance(comps, list) or not comps:
        raise Rechazo("receta_invalida", "la receta no tiene componentes")
    carpetas, total, n = set(), 0, 0
    for comp in comps:
        carpeta = comp.get("carpeta") if isinstance(comp, dict) else None
        if not isinstance(carpeta, str) or not re.fullmatch(r"c\d{1,3}-[A-Za-z0-9._-]{1,200}", carpeta) \
                or carpeta in carpetas:
            raise Rechazo("receta_invalida", "carpeta de componente no válida")
        carpetas.add(carpeta)
        archivos = comp.get("archivos")
        if not isinstance(archivos, list) or not archivos:
            raise Rechazo("receta_invalida", f"el componente {carpeta} no tiene archivos")
        rutas_comp = set()
        for a in archivos:
            if not isinstance(a, dict):
                raise Rechazo("receta_invalida", "archivo no válido en la receta")
            rel = _rel_segura(a.get("ruta"))
            if rel in rutas_comp:
                raise Rechazo("receta_invalida", f"archivo repetido: {rel}")
            rutas_comp.add(rel)
            if not RE_SHA.match(str(a.get("sha256") or "")):
                raise Rechazo("receta_invalida", f"sha256 no válido para {rel}")
            if not isinstance(a.get("bytes"), int) or isinstance(a.get("bytes"), bool) or a["bytes"] < 0:
                raise Rechazo("receta_invalida", f"tamaño no válido para {rel}")
            origen = os.path.join(real, "archivos", carpeta, rel)
            st = _lstat_seguro(origen, real)
            if st is None or not stat.S_ISREG(st.st_mode) or not _dentro(os.path.realpath(origen), real):
                raise Rechazo("receta_invalida", f"falta {rel} en el respaldo o no es un archivo normal")
            if st.st_size != a["bytes"]:
                raise Rechazo("receta_invalida", f"{rel} no tiene el tamaño de la receta")
            total += a["bytes"]
            n += 1
    if not isinstance(receta.get("catalogo"), dict):
        raise Rechazo("receta_invalida", "la receta no trae la entrada del catálogo")
    _validar_claves_override(receta["catalogo"])
    _validar_forma_pesos(receta["catalogo"], carpetas)
    return {"paquete": real, "receta": receta, "bytes": total, "archivos_n": n}


def _lstat_seguro(ruta: str, base: str):
    """lstat de un archivo del respaldo sin atravesar ninguna carpeta intermedia que sea un enlace."""
    try:
        actual = os.path.dirname(ruta)
        while _dentro(actual, base) and actual != base:
            if os.path.islink(actual):
                return None
            actual = os.path.dirname(actual)
        return os.lstat(ruta)
    except OSError:
        return None


def _destino_restaurar(ident: str) -> tuple[str, str]:
    base = os.path.join(raiz(), "models", "restaurados")
    slug = _slug_archivo(ident)
    return os.path.join(base, slug), os.path.join(base, f".{slug}.restaurando")


def _calcular_restaurar(paquete) -> tuple[dict, dict, str]:
    v = _validar_receta(paquete)
    ident = v["receta"]["id"]
    final, _ = _destino_restaurar(ident)
    _entrada_restaurada(v["receta"]["catalogo"], v["receta"]["componentes"], final)
    bl = []
    if ident in _catalogo() or ident in _overrides():
        bl.append({"codigo": "ya_existe", "mensaje": f"ya hay un modelo «{ident}» en el catálogo"})
    if os.path.lexists(final):
        bl.append({"codigo": "ya_existe", "mensaje": f"ya existe {final}"})
    esp = _espacio(raiz())
    if esp["libre"] is not None and esp["libre"] < v["bytes"] + MARGEN_ESPACIO:
        bl.append({"codigo": "sin_espacio", "mensaje": f"no cabe {nombre_visible('en')}"})
    info = {"id": ident, "operacion": "restaurar", "paquete": v["paquete"], "bytes_total": v["bytes"],
            "archivos_n": v["archivos_n"], "destino": {"ruta": final, "libre": esp["libre"]}, "bloqueos": bl,
            "motor": v["receta"].get("motor"), "perfil": v["receta"].get("perfil") is not None}
    return info, v, _huella("restaurar", v["paquete"], _firma_paquete(v), bl)


def _impacto_restaurar(datos: dict) -> dict:
    info, v, huella = _calcular_restaurar(datos.get("paquete"))
    info["token"], info["expira_en"] = None, None
    if not info["bloqueos"]:
        rec = emitir_token(_solicitud("restaurar", info["id"], paquete=v["paquete"]), huella)
        info["token"], info["expira_en"] = rec["token"], _iso(rec["expira"])
    return _ok("impacto", info)


def _firma_paquete(v: dict) -> list:
    res = []
    for comp in v["receta"]["componentes"]:
        for a in comp["archivos"]:
            p = os.path.join(v["paquete"], "archivos", comp["carpeta"], a["ruta"])
            st = os.lstat(p)
            res.append([comp["carpeta"], a["ruta"], a["sha256"], st.st_size, st.st_mtime_ns, st.st_ino])
    ruta_receta = os.path.join(v["paquete"], "receta.json")
    st = os.lstat(ruta_receta)
    res.append(["receta.json", st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, _sha256(ruta_receta)])
    return res


def _rmtree_seguro(ruta: str, base: str) -> None:
    if os.path.lexists(ruta) and _dentro(os.path.realpath(ruta), base) and os.path.realpath(ruta) != base:
        if os.path.isdir(ruta) and not os.path.islink(ruta):
            shutil.rmtree(ruta)
        else:
            os.unlink(ruta)


def _remapear(valor, mapeos: list[tuple[str, str]], expandir: bool = True):
    """Cambia el prefijo de cada cadena por el primero que encaje (de más largo a más corto)."""
    if isinstance(valor, str):
        for origen, nuevo in mapeos:
            if valor == origen or valor.startswith(origen + "/"):
                return nuevo + valor[len(origen):]
        return os.path.expanduser(valor) if expandir and valor.startswith("~/") else valor
    if isinstance(valor, dict):
        return {k: _remapear(v, mapeos, expandir) for k, v in valor.items()}
    if isinstance(valor, list):
        return [_remapear(v, mapeos, expandir) for v in valor]
    return valor


def _ejecutar_restaurar(meta: dict, cancelado, jid: str | None = None) -> dict:
    v = _validar_receta(meta["paquete"])
    receta, ident = v["receta"], v["receta"]["id"]
    if _huella_paquete(v) != meta["huella_contenido"]:
        raise Rechazo("impacto_cambiado", "el respaldo cambió desde la confirmación")
    final, parcial = _destino_restaurar(ident)
    if ident in _catalogo() or ident in _overrides() or os.path.lexists(final):
        raise Rechazo("ya_existe", f"ya hay un modelo «{ident}»")
    libre = _espacio(raiz())["libre"]
    if libre is not None and libre < v["bytes"] + MARGEN_ESPACIO:
        raise Rechazo("sin_espacio", f"no cabe {nombre_visible('en')}")
    base = os.path.dirname(final)
    os.makedirs(base, exist_ok=True)
    _rmtree_seguro(parcial, base)   # un intento anterior a medias no se reutiliza: se rehace verificado
    prog = _Progreso(jid, v["bytes"], pasadas=2)
    try:
        for comp in receta["componentes"]:
            for a in comp["archivos"]:
                origen = os.path.join(v["paquete"], "archivos", comp["carpeta"], a["ruta"])
                destino = os.path.join(parcial, comp["carpeta"], a["ruta"])
                prog.paso = f"copiando {a['ruta']}"
                _copiar_verificado(origen, destino, a["sha256"], cancelado, prog.leer)
        os.rename(parcial, final)
    except BaseException:
        _rmtree_seguro(parcial, base)
        raise
    entrada = _entrada_restaurada(receta["catalogo"], receta["componentes"], final)
    try:
        from . import alta
        alta.escribir_override(ident, entrada)
    except BaseException:
        _rmtree_seguro(final, base)
        raise
    _publicar()
    prog.paso = "completado"
    prog.hecho = prog.total * prog.pasadas
    prog.emitir(forzar=True)
    return {"id": ident, "destino": final, "bytes": v["bytes"], "archivos_n": v["archivos_n"]}


def _huella_paquete(v: dict) -> str:
    return _huella(v["paquete"], _firma_paquete(v))


# ── Mover ─────────────────────────────────────────────────────────────────────────────────────────────────────
def _copiar_arbol(origen: str, destino: str, cancelado, prog: _Progreso) -> None:
    """Copia entre discos: enlaces relativos internos como enlaces y archivos con verificación sha256. Un enlace al almacén
    común de la caché, que se queda donde está, se copia con su contenido."""
    if os.path.isfile(origen) and not os.path.islink(origen):
        sha = _sha256(origen, cancelado, prog.leer)
        _copiar_verificado(origen, destino, sha, cancelado, prog.leer)
        return
    for carpeta, dirs, nombres in os.walk(origen, followlinks=False):
        rel = os.path.relpath(carpeta, origen)
        os.makedirs(os.path.join(destino, rel), exist_ok=True)
        for n in nombres + [d for d in dirs if os.path.islink(os.path.join(carpeta, d))]:
            p = os.path.join(carpeta, n)
            q = os.path.normpath(os.path.join(destino, rel, n))
            blob = cache_hf.blob_de(p)
            if blob and blob.comun and p == blob.ruta:
                _copiar_verificado(blob.real, q, _sha256(blob.real, cancelado, prog.leer), cancelado, prog.leer)
            elif os.path.islink(p):
                objetivo = os.readlink(p)
                if os.path.isabs(objetivo) or not _dentro(blob.ruta if blob else os.path.realpath(p), origen):
                    raise Rechazo("enlace_externo", f"{p} enlaza fuera de lo que se mueve")
                os.symlink(objetivo, q)
            else:
                sha = _sha256(p, cancelado, prog.leer)
                _copiar_verificado(p, q, sha, cancelado, prog.leer)


def _llevar_comunes(repo: str, comunes: dict[str, str], hechos: list, cancelado, prog: _Progreso) -> None:
    """Tras renombrar un repo HF, trae a sus `blobs` lo que tenía en el almacén común (`{nombre: blob común}`), que ya no
    está a su alcance: lo que nadie más usa se mueve y lo demás se copia. En `hechos` queda cómo deshacerlo."""
    for nombre, real in comunes.items():
        blob = os.path.join(repo, "blobs", nombre)
        enlace = os.readlink(blob)
        with cache_hf.libre(real) as sin_uso:
            if sin_uso:
                hechos.append(("movido", real, blob, enlace))
                os.rename(real, blob)   # sustituye al enlace
                continue
        hechos.append(("copiado", real, blob, enlace))
        _copiar_verificado(real, blob, _sha256(real, cancelado, prog.leer), cancelado, prog.leer)


def _devolver_comunes(hechos: list) -> None:
    for modo, real, blob, enlace in reversed(hechos):
        if os.path.islink(blob):
            continue
        if modo == "movido":
            os.rename(blob, real)
        else:
            os.unlink(blob)
        os.symlink(enlace, blob)


def _reparar_enlaces(repo: str, viejo: str) -> int:
    """Tras mover un repo HF: un enlace absoluto que apuntaba al repo viejo se rehace relativo."""
    hechos = 0
    for carpeta, _, nombres in os.walk(os.path.join(repo, "snapshots"), followlinks=False):
        for n in nombres:
            p = os.path.join(carpeta, n)
            if os.path.islink(p):
                objetivo = os.readlink(p)
                if os.path.isabs(objetivo) and (objetivo == viejo or objetivo.startswith(viejo + "/")):
                    nuevo = os.path.relpath(repo + objetivo[len(viejo):], carpeta)
                    os.unlink(p)
                    os.symlink(nuevo, p)
                    hechos += 1
                if not _dentro(os.path.realpath(p), repo):
                    raise Rechazo("enlace_roto", f"{p} no resuelve dentro del repo movido")
    return hechos


def _mapeos_mover(c: dict, pares: list[tuple[str, str]]) -> list[tuple[str, str]]:
    """(prefijo viejo, prefijo nuevo) de cada pieza en todas sus grafías: la real y la del catálogo (alias
    `~/AI/models/…`, que enlaza a la raíz de datos del volumen), de más larga a más corta."""
    mapeos = {o: d for o, d in pares}
    for u in c["unidades"]:
        for valor in u["valores"]:
            ruta = os.path.expanduser(valor)
            lex = os.path.realpath(ruta) if os.path.isdir(ruta) else _lexica(ruta)
            for o, d in pares:
                if lex != o and not lex.startswith(o + "/"):
                    continue
                resto = lex[len(o):]
                for forma in (valor, ruta):
                    if not resto:
                        mapeos.setdefault(forma, d)
                    elif forma.endswith(resto):
                        mapeos.setdefault(forma[: -len(resto)], d)
    return sorted(mapeos.items(), key=lambda m: -len(m[0]))


def _renombrar(o: str, d: str) -> None:
    os.rename(o, d)


def _ejecutar_mover(meta: dict, cancelado, jid: str | None = None) -> dict:
    from . import alta
    ident, destino = meta["id_modelo"], meta["destino"]
    info, c, huella = _calcular("mover", ident, None, destino)
    if huella != meta["huella_contenido"]:
        raise Rechazo("impacto_cambiado", "el modelo cambió desde la confirmación")
    if info["bloqueos"]:
        raise Rechazo("bloqueado", info["bloqueos"][0]["mensaje"])
    pares = _destinos_mover(c, destino)
    mapeos = _mapeos_mover(c, pares)
    anterior = _overrides().get(ident)
    nueva = _remapear(anterior, mapeos, expandir=False)
    total = tamanos(c)["bytes_total"]
    prog = _Progreso(jid, total, pasadas=1 if info["destino"]["mismo_volumen"] else 3)
    hechos: list[tuple[str, str, str]] = []   # (modo, origen, destino) para deshacer
    traidos: list[tuple[str, str, str, str]] = []
    comunes = {o: {n: b.real for n in os.listdir(os.path.join(o, "blobs"))
                   if (b := cache_hf.blob_de(os.path.join(o, "blobs", n))) and b.comun}
               for o, _ in pares if os.path.isdir(os.path.join(o, "blobs"))}
    enlaces = []
    try:
        for o, d in pares:
            if cancelado():
                raise Cancelado()
            os.makedirs(os.path.dirname(d), exist_ok=True)
            if os.path.lexists(d):
                raise Rechazo("ya_existe", f"ya existe {d}")
            prog.paso = f"moviendo {os.path.basename(o)}"
            try:
                _renombrar(o, d)
            except OSError as e:
                if e.errno != errno.EXDEV:
                    raise
                hechos.append(("copia", o, d))   # antes de copiar: si falla a medias, se borra lo copiado
                _copiar_arbol(o, d, cancelado, prog)
            else:
                hechos.append(("rename", o, d))
                _llevar_comunes(d, comunes.get(o, {}), traidos, cancelado, prog)
            if os.path.basename(d).startswith("models--"):
                _reparar_enlaces(d, o)
        for viejo, nuevo in mapeos:
            enlaces += alta._repuntar_enlaces_mlx(ident, viejo, nuevo)
        alta.reemplazar_override(ident, nueva)
    except BaseException as fallo:
        errores_reversion = []
        try:
            alta._deshacer_enlaces(list(reversed(enlaces)))
        except BaseException as e:
            errores_reversion.append(e)
        try:
            _devolver_comunes(traidos)
        except BaseException as e:
            errores_reversion.append(e)
        for modo, o, d in reversed(hechos):
            try:
                if modo == "rename":
                    os.rename(d, o)
                else:
                    _rmtree_seguro(d, raiz())
            except BaseException as e:
                errores_reversion.append(e)
        for u in c["unidades"]:
            if u["tipo"] == "archivo":
                try:
                    _rmdir_vacias(os.path.join(destino, os.path.basename(u["top"])), destino)
                except BaseException as e:
                    errores_reversion.append(e)
        fuentes_presentes = bool(c["archivos"]) and all(
            os.path.lexists(e["ruta"]) and os.path.isfile(e["real"]) for e in c["archivos"]
        )
        if fuentes_presentes:
            try:
                if _overrides().get(ident) != anterior:
                    alta.reemplazar_override(ident, anterior)
            except BaseException as e:
                errores_reversion.append(e)
                try:
                    _quitar_alta(ident)
                except BaseException as quitar_error:
                    errores_reversion.append(quitar_error)
        else:
            try:
                _quitar_alta(ident)
            except BaseException as e:
                errores_reversion.append(e)
        if errores_reversion:
            detalle = "; ".join(str(e)[:150] for e in errores_reversion)
            raise Rechazo("reversion_incompleta", "no se pudo revertir de forma segura: " + detalle) from fallo
        raise
    # Solo con todo copiado, verificado y el catálogo al día se borra el origen de las copias entre discos.
    for modo, o, _ in hechos:
        if modo == "copia":
            try:
                _rmtree_seguro(o, raiz())
            except OSError as e:
                raise Rechazo("origen_sin_borrar", f"movido y en el catálogo, pero no se pudo borrar el origen {o}: "
                                                   f"{e.strerror or e}") from e
    for real in {real for suyos in comunes.values() for real in suyos.values()}:
        cache_hf.liberar(real)
        cache_hf.olvidar_referencias(real)
    for u in c["unidades"]:
        if u["tipo"] == "archivo":
            _rmdir_vacias(u["top"], raiz())
    _publicar()
    prog.paso = "completado"
    prog.hecho = prog.total * prog.pasadas
    prog.emitir(forzar=True)
    return {"id": ident, "piezas": [{"de": o, "a": d, "modo": m} for m, o, d in hechos], "enlaces_mlx": len(enlaces)}


# ── Trabajos ──────────────────────────────────────────────────────────────────────────────────────────────
EJECUTORES = {"gestion_respaldar": _ejecutar_respaldo, "gestion_restaurar": _ejecutar_restaurar,
              "gestion_mover": _ejecutar_mover}


def _lanzar(jid: str) -> None:
    import subprocess
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) and not rutas.aislado() else []
    paquete = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    env = {**os.environ, "PATH": rutas.PATH_COMPLETO,
           "PYTHONPATH": os.pathsep.join(p for p in (paquete, os.environ.get("PYTHONPATH")) if p)}
    subprocess.Popen([*lanzador, *rutas.orden_python("gestor_modelos.gestion", "--job", jid)], cwd=rutas.cwd_seguro(),
                     env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)


def _iniciar_trabajo(operacion: str, datos: dict, *, lanzar=None) -> dict:
    try:
        rutas.exigir_nvme()
    except rutas.SinNvme as e:
        raise Rechazo("volumen", str(e)) from e
    from . import trabajos
    ident = datos.get("id")
    if operacion == "restaurar":
        info, v, huella = _calcular_restaurar(datos.get("paquete"))
        ident = info["id"]
        if info["bloqueos"]:
            raise Rechazo("bloqueado", info["bloqueos"][0]["mensaje"], {"bloqueos": info["bloqueos"]})
        _consumir_token(datos.get("token"), _solicitud("restaurar", ident, paquete=v["paquete"]), huella)
        meta = {"id_modelo": ident, "paquete": v["paquete"], "huella_contenido": _huella_paquete(v),
                "bytes_total": v["bytes"]}
    else:
        ident = _ident_valido(ident)
        destino = datos.get("destino")
        info, c, huella = _calcular(operacion, ident, None, destino)
        if info["bloqueos"]:
            raise Rechazo("bloqueado", info["bloqueos"][0]["mensaje"], {"bloqueos": info["bloqueos"]})
        destino = info["destino"]["ruta"]
        _consumir_token(datos.get("token"), _solicitud(operacion, ident, None, destino), huella)
        meta = {"id_modelo": ident, "destino": destino, "bytes_total": info["bytes_total"],
                "huella_contenido": _huella_respaldo(c, destino) if operacion == "respaldar" else huella}
    t = trabajos.registrar(TIPOS[operacion], {**meta, "paso": "en cola"})
    (lanzar or _lanzar)(t["id"])
    return _ok(operacion, {"id": ident, "job_id": t["id"], "tipo": TIPOS[operacion]})


def ejecutar_trabajo(jid: str) -> dict:
    """El hijo de un trabajo: un trabajo por modelo a la vez y SIGTERM atendido entre trozos."""
    from . import procesos, trabajos
    t = trabajos.leer(jid) or {}
    if t.get("tipo") not in EJECUTORES or t.get("estado") != "preparado":
        return {"job_id": jid, "estado": "ignorado"}
    pgid = os.getpgid(0)
    trabajos.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    parar = {"si": False}
    signal.signal(signal.SIGTERM, lambda *_: parar.__setitem__("si", True))
    meta = dict(t.get("meta") or {})
    ident = meta.get("id_modelo") or "restaurar"
    try:
        with util.cerrojo(rutas.estado(f"gestion-{_slug_archivo(ident)}.lock")):
            resultado = EJECUTORES[t["tipo"]](meta, lambda: parar["si"], jid)
        meta = dict((trabajos.leer(jid) or {}).get("meta") or meta)
        meta.update(paso="completado", resultado=resultado, error=None)
        trabajos.actualizar(jid, estado="completado", meta=meta)
        return {"job_id": jid, "estado": "completado"}
    except Cancelado:
        meta = dict((trabajos.leer(jid) or {}).get("meta") or meta)
        nota = "cancelado; el respaldo se reanuda donde se quedó" if t["tipo"] == "gestion_respaldar" else \
            "cancelado; no se cambió nada"
        meta.update(paso=nota, error=None)
        trabajos.actualizar(jid, estado="cancelado", meta=meta)
        return {"job_id": jid, "estado": "cancelado"}
    except Exception as e:  # noqa: BLE001 — el error se publica en el trabajo, nunca se traga
        meta = dict((trabajos.leer(jid) or {}).get("meta") or meta)
        codigo = e.codigo if isinstance(e, Rechazo) else "ejecucion"
        meta.update(paso="fallido", error={"codigo": codigo, "mensaje": str(e)[:400]})
        trabajos.actualizar(jid, estado="fallido", meta=meta)
        return {"job_id": jid, "estado": "fallido"}


def estado_trabajo(job_id) -> dict | None:
    """`trabajo estado <id> --json` de un trabajo de gestión; None si no es de gestión."""
    from . import trabajos
    t = trabajos.leer(str(job_id))
    if not t or t.get("tipo") not in TIPOS_TRABAJO:
        return None
    meta, reg = t.get("meta") or {}, t.get("estado")
    actual = {"preparado": "aceptado", "en_curso": "ejecutando"}.get(reg, reg)
    error = meta.get("error")
    if reg in ("en_curso", "cancelando") and not trabajos.vivo(t):
        actual = "cancelado" if reg == "cancelando" else "fallido"
        error = error or ({"codigo": "interrumpido", "mensaje": "el trabajo se detuvo sin terminar"}
                          if reg == "en_curso" else None)
    # reloj: está arrancando; darlo por muerto lanzaría otro
    elif reg == "preparado" and time.time() - float(t.get("creado") or 0) > ARRANQUE_MAX_S:
        actual, error = "fallido", {"codigo": "no_arranco", "mensaje": "el trabajo no llegó a arrancar"}
    return {"version_contrato": VERSION_CONTRATO, "job_id": t["id"], "tipo": t["tipo"], "estado": actual,
            "paso": meta.get("paso"), "progreso": meta.get("progreso"),
            "cancelable": actual in ("aceptado", "ejecutando"), "id_modelo": meta.get("id_modelo"),
            "resultado": meta.get("resultado"), "salidas": [], "error": error}


def cancelar_trabajo(job_id) -> dict | None:
    from . import trabajos
    t = trabajos.leer(str(job_id))
    if not t or t.get("tipo") not in TIPOS_TRABAJO:
        return None
    trabajos.cancelar(t["id"])
    return estado_trabajo(t["id"])


# ── Lecturas ──────────────────────────────────────────────────────────────────────────────────────────────────
def tamano(datos: dict) -> dict:
    ident = _ident_valido(datos.get("id"))
    c = contenido(ident, estricto=False)
    t = tamanos(c)
    medida = _medir(c["spec"])
    if medida["bytes"] is not None:
        t["bytes_total"] = medida["bytes"]
    return _ok("tamano", {"id": ident, **t, "ruta": medida["ruta"], "externo": medida["externo"],
                          "sin_medir": medida["motivo"], "faltan": medida["faltan"],
                          "unidades": [_publica_unidad(u) for u in c["unidades"]],
                          "excluidas": [{"campo": e["campo"], "ruta": e["valor"], "motivo": e["motivo"]}
                                        for e in c["excluidas"]],
                          "archivos": [{"ruta": e["rel"], "unidad": i, "bytes": e["bytes"], "rol": e["rol"],
                                        "compartido": bool(e["compartido_con"])}
                                       for i, u in enumerate(c["unidades"]) for e in u["archivos"]][:500]})


def inventario(_datos: dict | None = None) -> dict:
    """Tamaño, ruta y espacio liberable de cada modelo. `bytes_total` es null si no se pudo medir (`sin_medir`)."""
    cat = _catalogo()
    vistos: dict[tuple[int, int], int] = {}
    modelos = []
    for ident in sorted(cat):
        medida = _medir(cat[ident])
        try:
            liberables = tamanos(contenido(ident, estricto=False, catalogo=cat))["bytes_liberables"]
        except Rechazo:
            liberables = 0
        modelos.append({"id": ident, "bytes_total": medida["bytes"], "bytes_liberables": liberables,
                        "protegido": protegido(ident), "ruta": medida["ruta"], "externo": medida["externo"],
                        "sin_medir": medida["motivo"], "faltan": medida["faltan"]})
        vistos.update(medida["archivos"])
    esp = _espacio(raiz())
    return _ok("inventario", {"bytes_total": sum(vistos.values()), "volumen": {"ruta": raiz(), **esp},
                              "modelos": modelos,
                              "nota": "sin contar dos veces los archivos compartidos; los clones APFS no se "
                                      "distinguen y cuentan como espacio propio"})


def verificar(datos: dict) -> dict:
    """Integridad local (cada archivo existe y cada enlace resuelve) y, si vino de HF con el gestor, los SHA del Hub."""
    ident = _ident_valido(datos.get("id"))
    c = contenido(ident, estricto=True)
    problemas = [f"{e['rel']}: enlace colgante" for e in c["archivos"] if e["tipo"] == "colgante"]
    problemas += [f"falta {e['valor']}" for e in c["excluidas"] if e["motivo"] == "ausente"]
    hub = None
    o = c["spec"].get("origen_descarga") or {}
    if o.get("fuente") == "huggingface" and o.get("repo") and o.get("commit"):
        from . import credenciales, hf
        try:
            malos = hf.verificar(bibliotecas.hub_de(o["repo"], o["commit"]), o["repo"], o["commit"],
                                 hf.info_modelo(o["repo"], o["commit"], credenciales.leer("hf")),
                                 esperados=o.get("archivos"))
            hub = {"comprobado": True, "discrepancias": list(malos)}
            problemas += [f"{m}: no coincide con el Hub" for m in malos]
        except Exception as e:  # noqa: BLE001
            hub = {"comprobado": False, "motivo": str(e)[:200]}
    return _ok("verificar", {"id": ident, "estado_integridad": "correcto" if not problemas else "discrepancias",
                             "problemas": problemas, "hub": hub, "archivos_n": len(c["archivos"])})


# ── Despacho ──────────────────────────────────────────────────────────────────────────────────────────────────
def _iso(ts: float) -> str:
    return _dt.datetime.fromtimestamp(ts, _dt.timezone.utc).isoformat(timespec="seconds")


def _ok(operacion: str, datos: dict) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "operacion": operacion, "error": None,
            "datos": datos}


def _error(operacion: str, codigo: str, mensaje: str, datos: dict | None = None) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": "error", "operacion": operacion,
            "error": {"codigo": codigo, "mensaje": mensaje}, "datos": datos}


ORDENES = {
    "tamano": tamano, "inventario": inventario, "impacto": impacto, "eliminar": eliminar, "verificar": verificar,
    "respaldar": lambda d: _iniciar_trabajo("respaldar", d), "restaurar": lambda d: _iniciar_trabajo("restaurar", d),
    "mover": lambda d: _iniciar_trabajo("mover", d),
}


def despachar(argv: list[str], stdin=None) -> dict:
    """`gestion <orden> --json-stdin` (cuerpo JSON por stdin) o `gestion trabajo|cancelar <job> --json`."""
    if len(argv) == 4 and argv[1] in ("trabajo", "cancelar") and argv[3] == "--json":
        sal = (estado_trabajo if argv[1] == "trabajo" else cancelar_trabajo)(argv[2])
        return sal or _error(argv[1], "no_encontrado", "trabajo de gestión no encontrado")
    if len(argv) != 3 or argv[2] != "--json-stdin" or argv[1] not in ORDENES:
        return _error("gestion", "orden", "uso: gestion <" + "|".join(ORDENES) + "> --json-stdin")
    operacion = argv[1]
    try:
        crudo = stdin.read(256 * 1024 + 1) if stdin is not None else ""
        if len(crudo) > 256 * 1024:
            raise Rechazo("entrada", "entrada demasiado grande")
        datos = json.loads(crudo) if crudo.strip() else {}
        if not isinstance(datos, dict):
            raise Rechazo("entrada", "la entrada tiene que ser un objeto JSON")
        return ORDENES[operacion](datos)
    except Rechazo as e:
        return _error(operacion, e.codigo, e.mensaje, e.datos)
    except ValueError:
        return _error(operacion, "entrada", "la entrada no es JSON válido")
    except OSError as e:
        return _error(operacion, "disco", f"{e.strerror or e}: {e.filename or ''}".strip())


if __name__ == "__main__" and len(sys.argv) == 3 and sys.argv[1] == "--job":
    print(json.dumps(ejecutar_trabajo(sys.argv[2]), ensure_ascii=False))
