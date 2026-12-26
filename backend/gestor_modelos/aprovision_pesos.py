"""Adaptador de pesos fijados (Hugging Face y Civitai) sobre la cola de descargas.

Convierte un pin en una entrada de `descargas` con la revisión fija y exactamente sus archivos. No transfiere nada:
la cola sigue siendo la única que descarga, y su trabajador pide aquí el plan de una entrada con pin y la
comprobación de tamaño y huella de cada archivo antes del alta.

Un pin tiene la forma de un candidato (o de una dependencia) del catálogo de autoaprovisionamiento:

    {"fuente": {"repo": "org/modelo", "revision": <commit de 40 hex>, "gated": bool}     # Hugging Face
               o {"civitai_version": int, "gated": bool},                               # Civitai
     "licencia": {"identificador": str, "consentimiento": "ninguno" u otro},
     "archivos": [{"ruta": str, "bytes": int, "sha256": hex64}]   # HF; lo que no es LFS trae "sha1" (blob de git)
                 o [{"id": int, "bytes": int, "sha256": hex64}],  # Civitai: exactamente uno
     "carpeta_comfyui": str}                                      # opcional: un componente suelto para ComfyUI
"""

from __future__ import annotations

import hashlib
import os
import re

from . import cache_hf, civitai, credenciales, descargas, hf, rutas

DISCREPANCIAS = ("hash_incorrecto", "tamano_incorrecto")
_HUELLAS = {"sha256": re.compile(r"[0-9a-f]{64}"), "sha1": re.compile(r"[0-9a-f]{40}")}


class Rechazo(RuntimeError):
    """El pin no se puede dar por bueno; `estado` dice por qué."""

    def __init__(self, estado: str, mensaje: str):
        super().__init__(mensaje)
        self.estado = estado


def _exigir(condicion, mensaje: str) -> None:
    if not condicion:
        raise ValueError(f"pin no válido: {mensaje}")


def _positivo(valor) -> bool:
    return isinstance(valor, int) and not isinstance(valor, bool) and valor > 0


def validar(pin: dict) -> dict:
    """El pin reducido a lo que usa el adaptador; `ValueError` si le falta identidad (nada se completa a ojo)."""
    _exigir(isinstance(pin, dict), "no es un objeto")
    fuente, licencia, archivos = pin.get("fuente", pin), pin.get("licencia"), pin.get("archivos")
    _exigir(isinstance(fuente, dict), "falta la fuente")
    _exigir(
        isinstance(licencia, dict) and all(isinstance(licencia.get(k), str) and licencia[k]
                                           for k in ("identificador", "consentimiento")),
        "falta la licencia o su consentimiento",
    )
    _exigir(isinstance(archivos, list) and archivos and all(isinstance(a, dict) for a in archivos), "faltan archivos")
    es_civitai = "civitai_version" in fuente
    carpeta = pin.get("carpeta_comfyui")
    filas = []
    for a in archivos:
        _exigir(_positivo(a.get("bytes")), "cada archivo necesita su tamaño en bytes")
        huellas = [k for k in _HUELLAS if a.get(k) is not None]
        _exigir(len(huellas) == 1, "cada archivo necesita una sola huella")
        clave = huellas[0]
        _exigir(isinstance(a[clave], str) and _HUELLAS[clave].fullmatch(a[clave]), f"{clave} mal formado")
        if es_civitai:
            _exigir(_positivo(a.get("id")) and clave == "sha256", "un archivo de Civitai lleva id y sha256")
            filas.append({"id": a["id"], "bytes": a["bytes"], clave: a[clave]})
            continue
        ruta = hf._validar_ruta(a.get("ruta"))
        _exigir(ruta is not None, "falta la ruta de un archivo")
        _exigir(not hf._coincide(ruta.lower(), hf.PROHIBIDOS), f"{ruta}: los pickles y el código no se descargan")
        _exigir(clave == "sha256" or not ruta.endswith((".safetensors", ".gguf")), f"{ruta}: los pesos exigen sha256")
        filas.append({"ruta": ruta, "bytes": a["bytes"], clave: a[clave]})
    base = {"archivos": filas, "licencia": licencia["identificador"], "consentimiento": licencia["consentimiento"],
            "gated": bool(fuente.get("gated")) or licencia["consentimiento"] == "gated"}
    if es_civitai:
        _exigir(_positivo(fuente["civitai_version"]) and len(filas) == 1, "una versión de Civitai y un solo archivo")
        return {**base, "origen": "civitai", "version": fuente["civitai_version"]}
    revision = fuente.get("revision")
    _exigir(isinstance(revision, str) and hf.RE_SHA.fullmatch(revision), "la revisión debe ser un commit fijo")
    _exigir(len({f["ruta"] for f in filas}) == len(filas), "archivo repetido")
    _exigir(carpeta is None or len(filas) == 1, "un componente de ComfyUI es un solo archivo")
    return {**base, "origen": "hf", "repo": hf._validar_repo(fuente.get("repo")), "revision": revision,
            "carpeta": carpeta}


def _instantanea(p: dict) -> str:
    return os.path.join(hf._carpeta_repo(rutas.HF_HUB, p["repo"]), "snapshots", p["revision"])


def _plan_hf(p: dict) -> tuple[dict, dict]:
    """`descargas.preparar` clasifica y rechaza lo que ningún motor sirve; los archivos son los del pin."""
    nombres = [a["ruta"] for a in p["archivos"]]
    entrada = {"origen": "hf", "repo": p["repo"], "revision": p["revision"]}
    gguf = next((r for r in nombres if r.endswith(".gguf") and "mmproj" not in r.lower()), None)
    if p["carpeta"]:
        entrada.update(archivo=nombres[0], componente_comfyui=p["carpeta"])
    elif gguf:
        entrada["archivo"] = gguf
    base = descargas.preparar(entrada)
    fijo = descargas._preparar_actualizacion_hf({**entrada, "archivos_fijos": nombres})
    publicados = {a["ruta"]: a for a in fijo["archivos_info"]}
    for a in p["archivos"]:
        publicado = publicados.get(a["ruta"])
        if publicado is None:
            raise ValueError(f"{p['repo']}@{p['revision'][:8]} no tiene {a['ruta']}")
        if int(publicado["tam"]) != a["bytes"]:
            raise Rechazo("tamano_incorrecto", f"{a['ruta']}: el Hub publica otro tamaño que el fijado")
        if a.get("sha256") and publicado.get("sha256") and publicado["sha256"].lower() != a["sha256"]:
            raise Rechazo("hash_incorrecto", f"{a['ruta']}: el Hub publica otro SHA-256 que el fijado")
    total = sum(a["bytes"] for a in p["archivos"])
    # Lo que ya estaba al planificar no es de este trabajo. Viaja en el plan, que la fila conserva al reanudar y al
    # reintentar: una discrepancia solo borra lo que el trabajo trajo.
    previos = [r for r in nombres if os.path.lexists(os.path.join(_instantanea(p), r))]
    elegidos = {**fijo["plan"], "cuantizacion": base["plan"].get("cuantizacion"), "bytes": total}
    plan = {**base, "previos": previos, "plan": elegidos, "bytes": total,
            "archivos_info": [{"ruta": a["ruta"], "tam": a["bytes"], "sha256": a.get("sha256")} for a in p["archivos"]]}
    return entrada, plan


def _plan_civitai(p: dict) -> tuple[dict, dict]:
    fijado = p["archivos"][0]
    entrada = {"origen": "civitai", "version": p["version"], "archivo": fijado["id"]}
    plan = descargas.preparar(entrada)
    if (civitai._hash(plan["archivo"], "SHA256") or "").lower() != fijado["sha256"]:
        raise Rechazo("hash_incorrecto", "Civitai publica otro SHA-256 que el fijado")
    # `sizeKB` es un decimal (bytes / 1024): se admite menos de 1 KiB; el tamaño exacto se mide al transferir.
    if abs(float(plan["archivo"].get("sizeKB") or 0) * 1024 - fijado["bytes"]) >= 1024:
        raise Rechazo("tamano_incorrecto", "Civitai publica otro tamaño que el fijado")
    return entrada, {**plan, "bytes": fijado["bytes"]}


def preparar(pin: dict, *, aceptado: bool = False) -> dict:
    """Plan sin transferir: `{"estado": "listo", "entrada", "plan"}` o `{"estado", "motivo"}` con
    `requiere_aceptacion`, `bloqueado`, `hash_incorrecto` o `tamano_incorrecto`. `aceptado` es la aceptación de la
    licencia que el llamante ya recogió; los rechazos de `descargas.preparar` se propagan tal cual."""
    p = validar(pin)
    try:
        rutas.exigir_nvme()
    except rutas.SinNvme as e:
        return {"estado": "bloqueado", "motivo": str(e)}
    if p["consentimiento"] != "ninguno" and aceptado is not True:
        return {"estado": "requiere_aceptacion", "motivo": f"falta aceptar la licencia {p['licencia']}"}
    sin_token = {"estado": "requiere_aceptacion",
                 "motivo": "acceso restringido: vincula la cuenta y acepta las condiciones en el proveedor"}
    if p["gated"] and not credenciales.leer(p["origen"]):
        return sin_token
    try:
        entrada, plan = (_plan_civitai if p["origen"] == "civitai" else _plan_hf)(p)
    except (PermissionError, hf.AccesoDenegado) as e:
        return {"estado": "requiere_aceptacion", "motivo": str(e)}
    except Rechazo as e:
        return {"estado": e.estado, "motivo": str(e)}
    if plan.get("gated") and not plan.get("con_token"):
        return sin_token
    if not rutas.dentro_nvme(plan["destino"]):
        return {"estado": "bloqueado", "motivo": "el destino queda fuera de la raíz de modelos configurada"}
    return {"estado": "listo", "plan": plan, "entrada": {**entrada, "pin": pin, "aceptado": aceptado is True}}


def encolar(pin: dict, *, aceptado: bool = False) -> dict:
    """Mete el pin en la cola de descargas (`{"estado": "en_cola", "trabajo"}`); arrancar el trabajador es del
    llamante. Si no está `listo`, devuelve lo mismo que `preparar` y no encola nada."""
    r = preparar(pin, aceptado=aceptado)
    if r["estado"] != "listo":
        return r
    que = r["entrada"].get("repo") or r["plan"].get("nombre")
    trabajo = descargas.encolar(r["entrada"], {"que": que, "bytes": r["plan"]["bytes"]})
    return {"estado": "en_cola", "trabajo": trabajo["id"]}


def plan_fijado(entrada: dict) -> dict:
    """El trabajador replanifica desde el pin: lo publicado o el token pueden haber cambiado desde que se encoló."""
    r = preparar(entrada["pin"], aceptado=entrada.get("aceptado", False))
    if r["estado"] != "listo":
        raise Rechazo(r["estado"], r["motivo"])
    return r["plan"]


def _huella_git(ruta: str) -> str:
    """El SHA-1 con el que git (y el Hub, para lo que no es LFS) identifica un contenido."""
    h = hashlib.sha1(b"blob %d\0" % os.path.getsize(ruta))
    with open(ruta, "rb") as f:
        for bloque in iter(lambda: f.read(civitai.BLOQUE), b""):
            h.update(bloque)
    return h.hexdigest()


def comprobar_hf(entrada: dict) -> None:
    """Tamaño y huella de cada archivo de la instantánea frente al pin, con la verificación de `hf` para SHA-256."""
    p = validar(entrada["pin"])
    carpeta = _instantanea(p)
    for a in p["archivos"]:
        ruta = os.path.join(carpeta, a["ruta"])
        if not os.path.isfile(ruta) or os.path.getsize(ruta) != a["bytes"]:
            raise Rechazo("tamano_incorrecto", f"{a['ruta']}: no mide los {a['bytes']} bytes fijados")
    malos = hf.verificar(rutas.HF_HUB, p["repo"], p["revision"], {"archivos": p["archivos"]})
    malos += [f"{a['ruta']}: SHA-1 distinto del fijado" for a in p["archivos"]
              if a.get("sha1") and _huella_git(os.path.join(carpeta, a["ruta"])) != a["sha1"]]
    if malos:
        raise Rechazo("hash_incorrecto", "; ".join(malos[:5]))


def comprobar_civitai(entrada: dict, archivo: dict, ruta: str) -> None:
    """Antes de dar por bueno un archivo de Civitai: tamaño fijado y digest igual al publicado y al del pin."""
    fijado = validar(entrada["pin"])["archivos"][0]
    if os.path.getsize(ruta) != fijado["bytes"]:
        raise Rechazo("tamano_incorrecto", f"el archivo no mide los {fijado['bytes']} bytes fijados")
    digest = hf.sha256_archivo(ruta)
    if digest != (civitai._hash(archivo, "SHA256") or "").lower() or digest != fijado["sha256"]:
        raise Rechazo("hash_incorrecto", "el SHA-256 del archivo no es el publicado y fijado")


def _descartar(pin: dict, plan: dict) -> None:
    """Borra el staging de lo que trajo el trabajo: la instantánea y sus blobs sueltos (HF), o el `.part` (Civitai).
    Sin `previos` en el plan (HF) o sin `destino` (Civitai) no hay staging de este trabajo: no se toca nada."""
    p = validar(pin)
    if p["origen"] != "hf":
        destino = plan.get("destino")
        if destino and os.path.lexists(destino + ".part"):
            os.unlink(destino + ".part")
        return
    if "previos" not in plan:
        return
    previos = plan["previos"]
    repo = hf._carpeta_repo(rutas.HF_HUB, p["repo"])
    sueltos = set()
    for a in p["archivos"]:
        enlace = os.path.join(_instantanea(p), a["ruta"])
        if a["ruta"] not in previos and os.path.lexists(enlace):
            if blob := cache_hf.blob_de(enlace):
                sueltos.add(blob.ruta)
            os.unlink(enlace)
    if sueltos:
        cache_hf.retirar_sueltos(repo, sueltos)


def al_fallar(trabajo: dict, error: Exception) -> dict:
    """Campos que el trabajador añade a la fila fallida de un pin; con discrepancia, limpia el staging.
    Con la raíz que no responde no se toca el volumen: stat, realpath y walk se quedarían colgados; los
    restos se limpian en la pasada siguiente, cuando la raíz vuelva a responder."""
    if isinstance(error, rutas.SinNvme):
        estado = "bloqueado"
    elif isinstance(error, OSError) and rutas.inaccesible(rutas.NVME):
        estado = "bloqueado"   # la raíz cayó durante el trabajo; el motivo queda en el mensaje de la fila
    else:
        estado = "hash_incorrecto" if isinstance(error, hf.ErrorIntegridad) else getattr(error, "estado", None)
    plan = trabajo.get("plan") or {}   # sin plan no llegó a transferir nada
    if estado in DISCREPANCIAS + ("bloqueado",) and plan:
        if rutas.inaccesible(rutas.NVME):
            descargas._log("la raíz no responde: el staging del pin queda para la pasada siguiente")
        else:
            try:
                _descartar(trabajo["entrada"]["pin"], plan)
            except OSError as e:   # el estado se informa igual; lo que quede se ve en el registro
                descargas._log(f"no pude borrar el staging del pin: {e}")
    return {"estado_pin": estado}
