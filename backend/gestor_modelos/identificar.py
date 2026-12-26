"""Identificar e importar un modelo local por su hash. Lo usa la app al soltar o pegar un archivo («identificación
pendiente»).

`identificar --json-stdin` `{version_contrato, ruta, sha256?}` crea un trabajo (`tipo: identificar`, cancelable):
1. calcula el sha256 del archivo (o de cada `.safetensors` de una carpeta MLX), con progreso;
2. lee la cabecera GGUF o safetensors (o el `config.json` de una carpeta MLX): formato, arquitectura, familia y
   cuantización;
3. busca la coincidencia EXACTA por hash: Civitai (`model-versions/by-hash`, la API oficial) y Hugging Face (el
   sha256 LFS de los archivos de unos pocos repos candidatos: los que nombra la cabecera y los que devuelve la búsqueda
   por el nombre del archivo; HF no tiene búsqueda por hash);
4. deja un plan de importación con huella: a dónde iría en la biblioteca y qué acciones admite.

`identificar importar --json-stdin` `{version_contrato, job_id, accion, confirmacion: {confirmado, huella}}` ejecuta la
acción confirmada en otro trabajo (`tipo: importar`): `enlazar` o `mover` (solo dentro de la biblioteca, mismo volumen)
o `copiar` (desde fuera de la biblioteca: la copia se verifica por sha256 y el original se queda donde estaba). Nunca
copia, mueve ni enlaza sin esa confirmación, nunca sobrescribe y nunca borra el original.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import stat
import struct
import subprocess
import sys
import urllib.parse

from . import bibliotecas, rutas, util
from .almacenamiento_config import nombre_visible

VERSION_CONTRATO = 1
TIPO, TIPO_IMPORTAR = "identificar", "importar"
EXTENSIONES = (".safetensors", ".gguf")
BLOQUE = 8 * 1024 * 1024
MAX_PETICIONES_HF = 12
ACCIONES = ("enlazar", "mover", "copiar")
CUANT_GGUF = {0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 4: "Q4_1_SOME_F16", 7: "Q8_0", 8: "Q5_0", 9: "Q5_1",
              10: "Q2_K", 11: "Q3_K_S", 12: "Q3_K_M", 13: "Q3_K_L", 14: "Q4_K_S", 15: "Q4_K_M", 16: "Q5_K_S",
              17: "Q5_K_M", 18: "Q6_K", 19: "IQ2_XXS", 20: "IQ2_XS", 21: "Q2_K_S", 22: "IQ3_XS", 23: "IQ3_XXS",
              24: "IQ1_S", 25: "IQ4_NL", 26: "IQ3_S", 27: "IQ3_M", 28: "IQ2_S", 29: "IQ2_M", 30: "IQ4_XS",
              31: "IQ1_M", 32: "BF16", 36: "TQ1_0", 37: "TQ2_0", 38: "MXFP4_MOE", 39: "NVFP4", 40: "Q1_0",
              41: "Q2_0", 42: "F8_E4M3", 143: "PTQ1_0"}


class ErrorEntrada(ValueError):
    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo, self.mensaje = codigo, mensaje


def raices() -> list[str]:
    """Dónde puede estar un archivo que se identifica: la biblioteca y las carpetas de usuario a las que se suelta algo."""
    if rutas.PRUEBA:
        return [os.path.realpath(rutas.NVME_PRUEBAS), os.path.realpath(rutas.PRUEBA)]
    return [os.path.realpath(rutas.NVME)] + [os.path.realpath(os.path.join(rutas.H, d))
                                             for d in ("Downloads", "Desktop", "Documents")]


def _dentro(ruta: str, raiz: str) -> bool:
    return ruta == raiz or ruta.startswith(raiz.rstrip(os.sep) + os.sep)


def validar_ruta(ruta) -> tuple[str, str]:
    """(ruta real, «archivo»|«carpeta_mlx»). Rechaza lo que no esté bajo una raíz permitida (también si un enlace
    sale de ella), lo que no sea un archivo normal .safetensors/.gguf o una carpeta MLX, y los vacíos."""
    if not isinstance(ruta, str) or not os.path.isabs(ruta) or "\x00" in ruta or len(ruta) > 2048:
        raise ErrorEntrada("ruta", "una ruta absoluta")
    real = os.path.realpath(ruta)
    if not any(_dentro(real, r) for r in raices()):
        raise ErrorEntrada("ruta", f"solo archivos {nombre_visible('de')}, Descargas, Escritorio o Documentos")
    if os.path.isdir(real):
        nombres = os.listdir(real)
        if "config.json" not in nombres or not any(n.endswith(".safetensors") for n in nombres):
            raise ErrorEntrada("ruta", "una carpeta MLX necesita config.json y sus .safetensors")
        # Revisión de seguridad: un enlace dentro de la carpeta (p. ej. tokenizer.json → ~/.ssh/…) sacaría archivos de
        # fuera de las raíces permitidas al copiarla. Solo archivos y carpetas normales.
        for dirpath, dirnames, filenames in os.walk(real, followlinks=False):
            for n in dirnames + filenames:
                modo = os.lstat(os.path.join(dirpath, n)).st_mode
                if stat.S_ISLNK(modo) or not (stat.S_ISREG(modo) or stat.S_ISDIR(modo)):
                    raise ErrorEntrada("ruta", f"la carpeta contiene un enlace o un archivo especial: {n[:80]}")
        return real, "carpeta_mlx"
    if not os.path.isfile(real) or not real.lower().endswith(EXTENSIONES):
        raise ErrorEntrada("ruta", "un archivo .safetensors o .gguf (nunca pickle)")
    if os.path.getsize(real) == 0:
        raise ErrorEntrada("ruta", "el archivo está vacío")
    return real, "archivo"


def _archivos(real: str, tipo: str) -> list[str]:
    if tipo == "archivo":
        return [real]
    return sorted(os.path.join(real, n) for n in os.listdir(real) if n.endswith(".safetensors")
                  and os.path.isfile(os.path.join(real, n)))


# ── Cabeceras ───────────────────────────────────────────────────────────────────────────────────────────────────
_TAM_GGUF = {0: ("<B", 1), 1: ("<b", 1), 2: ("<H", 2), 3: ("<h", 2), 4: ("<I", 4), 5: ("<i", 4), 6: ("<f", 4),
             7: ("<?", 1), 10: ("<Q", 8), 11: ("<q", 8), 12: ("<d", 8)}


def cabecera_gguf(ruta: str, max_bytes: int = 32 * 1024 * 1024) -> dict:
    """Metadatos generales de un GGUF (cadenas y números; las listas se saltan). {} si no se puede leer."""
    with open(ruta, "rb") as f:
        datos = f.read(max_bytes)
    if datos[:4] != b"GGUF" or len(datos) < 24:
        return {}
    n_claves = struct.unpack_from("<Q", datos, 16)[0]
    pos, sal = 24, {}

    def cadena(p):
        n = struct.unpack_from("<Q", datos, p)[0]
        if n > 1 << 20 or p + 8 + n > len(datos):
            raise ValueError("cadena fuera de lo leído")
        return datos[p + 8:p + 8 + n].decode("utf-8", "replace"), p + 8 + n
    try:
        for _ in range(min(int(n_claves), 4096)):
            clave, pos = cadena(pos)
            tipo = struct.unpack_from("<I", datos, pos)[0]
            pos += 4
            if tipo == 8:
                valor, pos = cadena(pos)
                sal[clave] = valor[:300]
            elif tipo == 9:
                sub, n = struct.unpack_from("<IQ", datos, pos)
                pos += 12
                if sub == 8:
                    for _ in range(n):
                        _, pos = cadena(pos)
                elif sub in _TAM_GGUF:
                    pos += _TAM_GGUF[sub][1] * n
                else:
                    break
            elif tipo in _TAM_GGUF:
                formato, tam = _TAM_GGUF[tipo]
                sal[clave] = struct.unpack_from(formato, datos, pos)[0]
                pos += tam
            else:
                break
    except (struct.error, ValueError):
        pass
    return sal


def cabecera_safetensors(ruta: str) -> dict:
    with open(ruta, "rb") as f:
        largo = struct.unpack("<Q", f.read(8))[0]
        if not 0 < largo <= 64 * 1024 * 1024:
            return {}
        return json.loads(f.read(largo))


def describir(real: str, tipo: str) -> dict:
    """{formato, arquitectura, familia, cuantizacion, nombre, pistas_repo} por el contenido, nunca por el nombre."""
    if tipo == "carpeta_mlx":
        cfg = util.leer_json(os.path.join(real, "config.json"), {}) or {}
        q = cfg.get("quantization") or {}
        return {"formato": "mlx", "arquitectura": cfg.get("model_type") or (cfg.get("architectures") or [None])[0],
                "familia": cfg.get("model_type"), "cuantizacion": f"{q.get('bits')} bits" if q.get("bits") else None,
                "nombre": os.path.basename(real), "pistas_repo": []}
    if real.lower().endswith(".gguf"):
        c = cabecera_gguf(real)
        arq = c.get("general.architecture")
        pistas = [str(c[k]) for k in ("general.source.huggingface.repository", "general.source.repo_url",
                                      "general.base_model.0.repo_url") if c.get(k)]
        return {"formato": "gguf", "arquitectura": arq, "familia": c.get("general.basename") or arq,
                "cuantizacion": CUANT_GGUF.get(c.get("general.file_type")) if isinstance(c.get("general.file_type"), int)
                else None, "nombre": c.get("general.name"), "tamano": c.get("general.size_label"),
                "contexto": c.get(f"{arq}.context_length") if arq else None, "pistas_repo": pistas}
    h = cabecera_safetensors(real)
    meta = h.get("__metadata__") or {}
    claves = [k for k in h if k != "__metadata__"]
    dtypes = sorted({str(v.get("dtype")) for k, v in h.items() if k != "__metadata__" and isinstance(v, dict)})
    if any(re.search(r"lora_(a|b|up|down)|\.lora\.|lora_unet|lora_te", k, re.I) for k in claves):
        familia = "lora"
    elif any(k.startswith("double_blocks.") or ".double_blocks." in k for k in claves):
        familia = "flux"
    elif any("conditioner.embedders.1" in k for k in claves):
        familia = "sdxl"
    elif any(k.startswith("cond_stage_model.") for k in claves):
        familia = "sd15"
    else:
        familia = meta.get("modelspec.architecture")
    return {"formato": "safetensors", "arquitectura": meta.get("modelspec.architecture") or meta.get("format"),
            "familia": familia, "cuantizacion": ", ".join(dtypes) or None, "nombre": meta.get("modelspec.title"),
            "tensores": len(claves), "pistas_repo": []}


# ── Coincidencias ───────────────────────────────────────────────────────────────────────────────────────────────
def _json(url: str, token: str | None = None, abrir=None):
    from . import hf
    return (abrir or hf.json_get)(url, token, "identificar")


def buscar_civitai(sha256: str, *, abrir=None) -> dict | None:
    """La API oficial de Civitai por hash; None si no hay coincidencia."""
    from . import credenciales
    try:
        v = _json(f"https://civitai.com/api/v1/model-versions/by-hash/{sha256}", credenciales.leer("civitai"), abrir)
    except Exception:   # noqa: BLE001  (404 = sin coincidencia)
        return None
    if not isinstance(v, dict) or not v.get("id"):
        return None
    archivo = next((f for f in v.get("files") or [] if str((f.get("hashes") or {}).get("SHA256") or "").lower() == sha256),
                   None)
    return {"proveedor": "civitai", "modelo_id": str(v.get("modelId") or ""), "version_id": str(v["id"]),
            "archivo_id": str((archivo or {}).get("id") or "") or None, "archivo": (archivo or {}).get("name"),
            "nombre": (v.get("model") or {}).get("name") or v.get("name"), "tipo": (v.get("model") or {}).get("type"),
            "base": v.get("baseModel")}


def _candidatos_hf(nombre_archivo: str, pistas: list[str], *, abrir=None) -> list[str]:
    repos = []
    for p in pistas:
        m = re.search(r"huggingface\.co/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)", p) or re.fullmatch(
            r"([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)", p)
        if m:
            repos.append(m.group(1))
    base = re.sub(r"\.(gguf|safetensors)$", "", nombre_archivo, flags=re.I)
    tallo = re.sub(r"[-_.](q\d.*|iq\d.*|f16|bf16|fp16|f32|fp8.*|int8.*|\d{5}-of-\d{5})$", "", base, flags=re.I)
    for consulta in dict.fromkeys([tallo, base]):
        try:
            lista = _json("https://huggingface.co/api/models?" + urllib.parse.urlencode(
                {"search": consulta[:96], "limit": 6, "sort": "downloads"}), None, abrir) or []
        except Exception:   # noqa: BLE001
            lista = []
        repos += [str(x.get("id")) for x in lista if isinstance(x, dict) and x.get("id")]
    return list(dict.fromkeys(repos))


def buscar_hf(sha256: str, nombre_archivo: str, pistas: list[str], *, abrir=None) -> dict | None:
    """El sha256 LFS de cada archivo de unos pocos repos candidatos (la coincidencia tiene que ser exacta)."""
    for repo in _candidatos_hf(nombre_archivo, pistas, abrir=abrir)[:MAX_PETICIONES_HF]:
        try:
            d = _json(f"https://huggingface.co/api/models/{repo}?blobs=true", None, abrir) or {}
        except Exception:   # noqa: BLE001
            continue
        for s in d.get("siblings") or []:
            if str((s.get("lfs") or {}).get("sha256") or "").lower() == sha256:
                return {"proveedor": "hf", "repo": d.get("id") or repo, "revision": d.get("sha"),
                        "archivo": s.get("rfilename"), "gated": d.get("gated")}
    return None


# ── Plan de importación ─────────────────────────────────────────────────────────────────────────────────────────
RE_REPO = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,95}/[A-Za-z0-9_.-]{1,95}")


def _nombre_seguro(nombre) -> str | None:
    """Un nombre de archivo de una API remota, solo como componente final (nada de «/», «..» ni ocultos)."""
    n = os.path.basename(str(nombre or ""))
    return n if n and n not in (".", "..") and not n.startswith(".") and re.fullmatch(r"[\w .()+,=@-]{1,200}", n) else None


def referencia_segura(ref: dict | None) -> dict | None:
    """Lo que viene de Civitai o HF y acaba en una ruta, validado; si algo no encaja, la referencia no se usa."""
    if not ref:
        return None
    if ref.get("proveedor") == "hf":
        from . import hf
        try:
            hf._validar_ruta(str(ref.get("archivo") or ""))
        except ValueError:
            return None
        if not RE_REPO.fullmatch(str(ref.get("repo") or "")) or ".." in str(ref.get("repo")) \
                or not re.fullmatch(r"[0-9a-f]{40}", str(ref.get("revision") or "")):
            return None
        return ref
    if ref.get("proveedor") == "civitai":
        return {**ref, "archivo": _nombre_seguro(ref.get("archivo"))}
    return None


def destino_de(real: str, tipo: str, sha256: str, ref: dict | None, desc: dict) -> str:
    nombre = os.path.basename(real)
    if ref and ref.get("proveedor") == "hf" and re.fullmatch(r"[0-9a-f]{40}", str(ref.get("revision") or "")):
        return os.path.join(rutas.HF_HUB, "models--" + ref["repo"].replace("/", "--"), "blobs", sha256)
    if ref and ref.get("proveedor") == "civitai" and desc.get("formato") == "safetensors":
        carpeta = "loras" if (ref.get("tipo") or "").lower() in ("lora", "locon", "dora") else "checkpoints"
        base = re.sub(r"[^A-Za-z0-9 ._-]", "", str(ref.get("base") or "local"))[:40].strip(" .") or "local"
        return os.path.join(rutas.IMAGEN, carpeta, base, ref.get("archivo") or nombre)
    raiz = os.path.join(rutas._base_nvme_pruebas(), "locales") if rutas.PRUEBA else os.path.join(rutas.NVME, "locales")
    return os.path.join(raiz, sha256[:12], nombre)


def plan_importacion(real: str, tipo: str, sha256: str, ref: dict | None, desc: dict, firma: dict) -> dict:
    en_nvme = rutas.dentro_nvme(real)
    destino = destino_de(real, tipo, sha256, ref, desc)
    acciones = ["enlazar", "mover"] if en_nvme else ["copiar"]
    if tipo == "carpeta_mlx":
        acciones = ["enlazar"] if en_nvme else ["copiar"]
    existe = os.path.lexists(destino)
    canon = {"ruta": real, "sha256": sha256, "destino": destino, "acciones": acciones, "referencia": ref, "firma": firma}
    return {"destino": destino, "acciones": acciones, "destino_existe": existe,
            "efectos": [f"{a}: {real} → {destino}" + (" (el original se queda donde está)" if a == "copiar" else "")
                        for a in acciones],
            "siguiente": {"planificar": {"origen": "hf", "repo": ref["repo"], "revision": ref["revision"]}}
            if ref and ref.get("proveedor") == "hf" else
            {"planificar": {"origen": "civitai", "version": ref["version_id"]}} if ref else None,
            "huella": "sha256:" + hashlib.sha256(json.dumps(canon, sort_keys=True).encode()).hexdigest(),
            # La confirmación ata también la acción elegida: una confirmada para «enlazar» no sirve para «mover».
            "huellas_por_accion": {a: huella_accion(canon, a) for a in acciones},
            "requiere_confirmacion": True}


def huella_accion(canon: dict, accion: str) -> str:
    return "sha256:" + hashlib.sha256(json.dumps({**canon, "accion": accion}, sort_keys=True).encode()).hexdigest()


# ── Trabajos ────────────────────────────────────────────────────────────────────────────────────────────────────
def _lanzar(jid: str) -> None:
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) else []
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    env = {**os.environ, "PATH": rutas.PATH_COMPLETO,
           "PYTHONPATH": os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p)}
    subprocess.Popen([*lanzador, *rutas.orden_python("gestor_modelos.identificar", "--job", jid)], cwd=rutas.cwd_seguro(),
                     env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)


def _salida(estado: str, **campos) -> dict:
    base = {"version_contrato": VERSION_CONTRATO, "job_id": None, "tipo": TIPO, "estado": estado, "cancelable": False,
            "error": None}
    base.update(campos)
    return base


def _firma(real: str, tipo: str) -> dict:
    """Tamaño, fecha e inodo de lo que se identificó: si cambian antes de importar, la importación se rechaza."""
    return {os.path.basename(a): [os.stat(a).st_size, int(os.stat(a).st_mtime), os.stat(a).st_ino]
            for a in _archivos(real, tipo)}


def iniciar(datos, *, lanzar=None, trabajos_mod=None) -> dict:
    from . import trabajos
    tm = trabajos_mod or trabajos
    try:
        if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
                or set(datos) - {"version_contrato", "ruta", "sha256"}:
            raise ErrorEntrada("entrada", "{version_contrato: 1, ruta, sha256?}")
        sha = datos.get("sha256")
        if sha is not None and (not isinstance(sha, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", sha)):
            raise ErrorEntrada("entrada", "sha256: 64 hexadecimales")
        real, tipo = validar_ruta(datos.get("ruta"))
    except ErrorEntrada as e:
        return _salida("error", error={"codigo": e.codigo, "mensaje": e.mensaje})
    total = sum(os.path.getsize(a) for a in _archivos(real, tipo))
    t = tm.registrar(TIPO, {"ruta": real, "clase": tipo, "sha256_dado": (sha or "").lower() or None, "bytes_total": total,
                            "firma": _firma(real, tipo)})
    (lanzar or _lanzar)(t["id"])
    return _salida("aceptado", job_id=t["id"], cancelable=True)


def _sha_con_progreso(archivos: list[str], publicar, cancelado) -> dict:
    hechos, res = 0, {}
    for a in archivos:
        h = hashlib.sha256()
        with open(a, "rb") as f:
            while bloque := f.read(BLOQUE):
                h.update(bloque)
                hechos += len(bloque)
                if hechos % (64 * 1024 * 1024) < BLOQUE:
                    if cancelado():
                        raise _Cancelado()
                    publicar(progreso={"hechos": hechos, "unidad": "bytes"})
        res[a] = h.hexdigest()
    return res


class _Cancelado(Exception):
    pass


def ejecutar_trabajo(jid: str, *, abrir=None, trabajos_mod=None) -> dict:
    from . import procesos, trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(jid) or {}
    if t.get("tipo") not in (TIPO, TIPO_IMPORTAR) or t.get("estado") != "preparado":
        return {"job_id": jid, "estado": "ignorado"}
    if t["tipo"] == TIPO_IMPORTAR:
        return _ejecutar_importar(jid, t, tm)
    pgid = os.getpgid(0)
    tm.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    meta = dict(t.get("meta") or {})

    def publicar(**c):
        meta.update(c)
        tm.actualizar(jid, meta=dict(meta), paso=c.get("paso", meta.get("paso")))

    def cancelado():
        x = tm.leer(jid) or {}
        return x.get("estado") == "cancelando" or bool((x.get("meta") or {}).get("cancelacion_solicitada"))
    try:
        real, tipo = meta["ruta"], meta["clase"]
        if _firma(real, tipo) != meta["firma"]:
            raise RuntimeError("el archivo cambió desde la petición")
        publicar(paso="calculando la huella del archivo", progreso={"hechos": 0, "total": meta["bytes_total"], "unidad": "bytes"})
        shas = _sha_con_progreso(_archivos(real, tipo), lambda **c: publicar(progreso={**c["progreso"],
                                                                                        "total": meta["bytes_total"]}),
                                 cancelado)
        principal = max(shas, key=os.path.getsize)
        sha = shas[principal]
        if meta.get("sha256_dado") and meta["sha256_dado"] != sha:
            raise ValueError("hash_no_coincide")
        publicar(paso="leyendo la cabecera")
        desc = describir(real, tipo)
        publicar(paso="buscando su huella en Civitai y Hugging Face")
        ref = referencia_segura(buscar_civitai(sha, abrir=abrir)) or referencia_segura(
            buscar_hf(sha, os.path.basename(principal), desc.get("pistas_repo") or [], abrir=abrir))
        plan = plan_importacion(real, tipo, sha, ref, desc, meta["firma"])
        resultado = {"sha256": sha, "sha256_por_archivo": {os.path.basename(k): v for k, v in shas.items()},
                     "bytes": meta["bytes_total"], "clase": tipo, "descripcion": desc, "referencia": ref,
                     "coincidencia": "exacta" if ref else "ninguna", "plan": plan}
        publicar(fase="completado", paso="identificado" if ref else "sin coincidencia", resultado=resultado,
                 progreso={"hechos": meta["bytes_total"], "total": meta["bytes_total"], "unidad": "bytes"})
        tm.actualizar(jid, estado="completado", meta=dict(meta))
        return {"job_id": jid, "estado": "completado"}
    except _Cancelado:
        publicar(fase="cancelado", paso="cancelado", error={"codigo": "cancelado", "mensaje": "cancelado"})
        tm.actualizar(jid, estado="cancelado", meta=dict(meta))
        return {"job_id": jid, "estado": "cancelado"}
    except Exception as e:   # noqa: BLE001
        codigo = "hash_no_coincide" if str(e) == "hash_no_coincide" else "ejecucion"
        mensaje = "la huella calculada no es la indicada" if codigo == "hash_no_coincide" else (
            str(e)[:300] if isinstance(e, RuntimeError) else type(e).__name__)
        publicar(fase="fallido", paso="fallido", error={"codigo": codigo, "mensaje": mensaje})
        tm.actualizar(jid, estado="fallido", meta=dict(meta))
        return {"job_id": jid, "estado": "fallido"}


def importar(datos, *, lanzar=None, trabajos_mod=None) -> dict:
    """Con la confirmación (la huella del plan de identificación) crea el trabajo de importación."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or set(datos) - {"version_contrato", "job_id", "accion", "confirmacion"}:
        return _salida("error", tipo=TIPO_IMPORTAR, error={"codigo": "entrada",
                                                          "mensaje": "{version_contrato, job_id, accion, confirmacion}"})
    t = tm.leer(str(datos.get("job_id") or "")) or {}
    res = (t.get("meta") or {}).get("resultado") or {}
    plan = res.get("plan") or {}
    conf = datos.get("confirmacion") or {}
    if t.get("tipo") != TIPO or t.get("estado") != "completado" or not plan:
        return _salida("error", tipo=TIPO_IMPORTAR, error={"codigo": "trabajo", "mensaje": "sin una identificación completada"})
    if datos.get("accion") not in plan["acciones"]:
        return _salida("error", tipo=TIPO_IMPORTAR, error={"codigo": "accion",
                                                          "mensaje": "acciones posibles: " + ", ".join(plan["acciones"])})
    esperada = (plan.get("huellas_por_accion") or {}).get(datos["accion"])
    if conf.get("confirmado") is not True or not esperada or conf.get("huella") != esperada:
        return _salida("error", tipo=TIPO_IMPORTAR, error={
            "codigo": "confirmacion", "mensaje": "hace falta la confirmación con la huella de esa acción "
                                                 "(plan.huellas_por_accion)"})
    from . import firmas
    if error := firmas.verificar(conf, accion=f"identificar.importar.{datos['accion']}", huella=esperada):
        return _salida("error", tipo=TIPO_IMPORTAR, error=error)
    meta = t["meta"]
    if _firma(meta["ruta"], meta["clase"]) != meta["firma"]:
        return _salida("obsoleto", tipo=TIPO_IMPORTAR, error={"codigo": "obsoleto",
                                                             "mensaje": "el archivo cambió desde que se identificó"})
    if os.path.lexists(plan["destino"]):
        return _salida("error", tipo=TIPO_IMPORTAR, error={"codigo": "destino_existe",
                                                          "mensaje": "ya hay algo en el destino: no se sobrescribe"})
    n = tm.registrar(TIPO_IMPORTAR, {"identificacion": t["id"], "accion": datos["accion"], "ruta": meta["ruta"],
                                     "clase": meta["clase"], "firma": meta["firma"], "sha256": res["sha256"],
                                     "destino": plan["destino"], "referencia": res.get("referencia")})
    (lanzar or _lanzar)(n["id"])
    return _salida("aceptado", tipo=TIPO_IMPORTAR, job_id=n["id"], cancelable=True)


def _ejecutar_importar(jid: str, t: dict, tm) -> dict:
    from . import procesos
    pgid = os.getpgid(0)
    tm.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    meta = dict(t.get("meta") or {})
    origen, destino, accion = meta["ruta"], meta["destino"], meta["accion"]
    try:
        if _firma(origen, meta["clase"]) != meta["firma"]:
            raise RuntimeError("el archivo cambió desde que se identificó")
        if os.path.lexists(destino):
            raise RuntimeError("ya hay algo en el destino: no se sobrescribe")
        if not rutas.dentro_nvme(os.path.abspath(destino)) or ".." in destino.split(os.sep):
            raise RuntimeError(f"el destino tiene que estar {nombre_visible('en')}")
        os.makedirs(os.path.dirname(destino), mode=0o755, exist_ok=True)
        if accion == "enlazar":
            bibliotecas.enlazar(origen, destino)
        elif accion == "mover":
            if os.stat(origen).st_dev != os.stat(os.path.dirname(destino)).st_dev:
                raise RuntimeError("mover solo dentro del mismo volumen; desde fuera, copiar")
            os.rename(origen, destino)
        else:   # copiar y verificar: el original se queda donde está
            temporal = destino + ".parcial"
            if meta["clase"] == "carpeta_mlx":
                shutil.copytree(origen, temporal, symlinks=True)   # nunca sigue un enlace (ya se rechazan antes)
                principal = max(_archivos(temporal, "carpeta_mlx"), key=os.path.getsize)
            else:
                shutil.copyfile(origen, temporal)
                principal = temporal
            h = hashlib.sha256()
            with open(principal, "rb") as f:
                while bloque := f.read(BLOQUE):
                    h.update(bloque)
            if h.hexdigest() != meta["sha256"]:
                (shutil.rmtree if os.path.isdir(temporal) else os.unlink)(temporal)
                raise RuntimeError("la copia no coincide con la huella del original; se descarta la copia")
            os.rename(temporal, destino)
        ref = meta.get("referencia") or {}
        ref = referencia_segura(ref) or {}
        if ref.get("proveedor") == "hf" and meta["clase"] == "archivo":
            # En la caché de HF: el blob es el archivo; la instantánea, un enlace a él (`planificar` y `plan
            # ejecutar` ya no lo bajan).
            snap = os.path.join(os.path.dirname(os.path.dirname(destino)), "snapshots", ref["revision"],
                                *str(ref["archivo"]).split("/"))
            if not _dentro(os.path.abspath(snap), os.path.realpath(rutas.HF_HUB)):
                raise RuntimeError("la ruta de la instantánea sale de la caché de HF")
            if not os.path.lexists(snap):
                os.makedirs(os.path.dirname(snap), exist_ok=True)
                os.symlink(os.path.relpath(destino, os.path.dirname(snap)), snap)
        tm.actualizar(jid, estado="completado", meta={**meta, "fase": "completado", "paso": "importado",
                                                       "resultado": {"destino": destino, "accion": accion}})
        return {"job_id": jid, "estado": "completado"}
    except Exception as e:   # noqa: BLE001
        # Solo los mensajes propios; de un OSError, el tipo: su texto lleva rutas del usuario (va al historial).
        mensaje = str(e)[:300] if isinstance(e, RuntimeError) else type(e).__name__
        tm.actualizar(jid, estado="fallido", meta={**meta, "fase": "fallido",
                                                    "error": {"codigo": "ejecucion", "mensaje": mensaje}})
        return {"job_id": jid, "estado": "fallido"}


def estado(job_id, *, trabajos_mod=None) -> dict | None:
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") not in (TIPO, TIPO_IMPORTAR):
        return None
    meta = t.get("meta") or {}
    reg = t.get("estado")
    actual = {"preparado": "aceptado", "en_curso": "ejecutando"}.get(reg, reg)
    if reg == "en_curso" and not tm.vivo(t):
        actual = "fallido"
    return {"version_contrato": VERSION_CONTRATO, "job_id": t["id"], "tipo": t["tipo"], "estado": actual,
            "paso": t.get("paso") or meta.get("paso"), "progreso": meta.get("progreso"), "aplazado": None,
            "vista_previa": None, "salidas": [], "resultado": meta.get("resultado"),
            "cancelable": actual in ("aceptado", "ejecutando"), "error": meta.get("error")}


def cancelar(job_id, *, trabajos_mod=None) -> dict | None:
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") not in (TIPO, TIPO_IMPORTAR):
        return None
    if t.get("estado") in ("preparado", "en_curso"):
        tm.actualizar(str(job_id), meta={**(t.get("meta") or {}), "cancelacion_solicitada": True})
    return estado(job_id, trabajos_mod=tm)


if __name__ == "__main__":
    import argparse
    a = argparse.ArgumentParser(description="Trabajo de identificación o importación")
    a.add_argument("--job", required=True)
    sys.exit(0 if ejecutar_trabajo(a.parse_args().job).get("estado") in ("completado", "cancelado") else 1)
