"""¿Hay una revisión o versión nueva de cada modelo instalado?

`modelos-control actualizaciones --json [--refrescar]`. Solo lee una caché de 24 h. `--refrescar` comprueba ahora,
como mucho una vez por hora. El vigilante comprueba una vez al día con todo ocioso, en un proceso aparte. Nunca
descarga nada ni cambia `motor_elegido`. Aplicar una actualización es `actualizar-modelo`: un plan de `planificar`
con la revisión nueva, confirmado por `plan ejecutar`.

De dónde sale lo instalado:
- catálogo de chat: `origen_descarga` (huggingface o cache-hf-local: repo y commit) o, si falta, la ruta dentro de
  la caché de HF (`models--<org>--<repo>/snapshots/<sha>`). Lo demás (packs de Strata, carpetas locales):
  `sin_origen`;
- recursos de Civitai: los sidecars `*.civitai.json` que deja la descarga bajo `rutas.IMAGEN`.

Una petición por repo o modelo distinto, con el cliente acotado de `explorar` (plazo, tope de bytes, redirecciones
seguras). HF: el `sha` de la revisión principal frente al commit instalado, y `cambia_pesos` si algún archivo de
pesos instalado tiene otro SHA-256 o desaparece. Civitai: la versión más reciente frente a la instalada. Lo marcado
`minor` nunca se ofrece.
"""

from __future__ import annotations

import datetime as _dt
import hashlib
import json
import os
import re
import subprocess
import sys
import time

from . import bibliotecas, cache_hf, pesos_estado, rutas, util
from .almacenamiento_config import BUCLE, EXISTE, FALTA, INACCESIBLE, estado_ruta, inaccesible

VERSION_CONTRATO = 1
CACHE = rutas.estado("actualizaciones.json")
CERROJO = rutas.estado("actualizaciones.lock")
VIGENCIA_S = 24 * 3600
LIMITE_DEMANDA_S = 3600
PLAZO_TOTAL_S = 90
MAX_SIDECARS = 2000
MAX_CAMBIADOS = 20
RE_SNAPSHOT = re.compile(
    r"/models--([A-Za-z0-9][\w.-]{0,95})--([\w.-]{1,95})/snapshots/([0-9a-f]{40})(?:/|$)"
)
PESOS = (".safetensors", ".gguf", ".bin", ".pt", ".pth", ".ckpt")
# «Al día» significa «está y coincide». `ausente` es un modelo con origen cuyos archivos no están;
# `desconocido`, uno cuyo almacenamiento no responde (no se sabe, y no se bloquea esperándolo).
ESTADOS = (
    "al_dia",
    "actualizacion",
    "ausente",
    "sin_origen",
    "desconocido",
    "retirado",
    "requiere_cuenta",
    "error",
)
MOTIVO_RESTAURAR = "El modelo no está en el disco: se restaura desde su origen (no se actualiza en el sitio)."
MOTIVO_SIN_RESPUESTA = "el almacenamiento de datos no responde"


def _iso(ts=None) -> str:
    return _dt.datetime.fromtimestamp(
        ts if ts is not None else time.time(), _dt.timezone.utc
    ).isoformat(timespec="seconds")


# ── Lo instalado ──────────────────────────────────────────────────────────────────────────────────────────────
def _hf_de(spec: dict, *, esperada: bool = False) -> tuple[str, str, str | None] | None:
    """(repo, commit, carpeta de la instantánea local) de una entrada del catálogo.

    Con `esperada=True`, la carpeta canónica se devuelve aunque no exista, para que quien comprueba pueda decir
    «ausente» en vez de confundir «sin carpeta» con «sin origen». El resto de llamadores conservan el contrato de
    siempre (None si la carpeta no está).
    """
    od = (
        spec.get("origen_descarga")
        if isinstance(spec.get("origen_descarga"), dict)
        else {}
    )
    ruta = str(spec.get("ruta") or "")
    m = RE_SNAPSHOT.search(ruta)
    carpeta = ruta[: m.end()].rstrip("/") if m else None
    if (
        od.get("fuente") in ("huggingface", "cache-hf-local")
        and od.get("repo")
        and re.fullmatch(r"[0-9a-f]{40}", str(od.get("commit") or ""))
    ):
        if carpeta is None:
            cand = bibliotecas.snapshot(od["repo"], od["commit"])
            carpeta = (
                cand
                if esperada or (not inaccesible(cand) and os.path.isdir(cand))
                else None
            )
        return str(od["repo"]), str(od["commit"]), carpeta
    if m:
        return f"{m.group(1)}/{m.group(2)}", m.group(3), carpeta
    return None


def _pesos_locales(carpeta: str | None) -> dict:
    """{archivo de pesos: sha256 del blob} de una instantánea de la caché de HF (el blob LFS se llama por su SHA)."""
    sal = {}
    if not carpeta or inaccesible(carpeta) or not os.path.isdir(carpeta):
        return sal
    for raiz, _, nombres in os.walk(carpeta):
        for n in nombres:
            if not n.lower().endswith(PESOS):
                continue
            ruta = os.path.join(raiz, n)
            sal[os.path.relpath(ruta, carpeta)] = cache_hf.sha256_de(ruta)
    return sal


def _falta(ruta: str | None) -> bool:
    """¿No está `ruta`? La sonda de `almacenamiento_config` va delante: un volumen que no responde no es «falta»."""
    if not ruta:
        return True
    return estado_ruta(ruta)[0] != EXISTE


def _estado_local(
    carpeta: str | None, esperados: list[str] | None = None
) -> tuple[str | None, str | None]:
    """Estado de lo que debería estar en disco: ``(None, None)`` si está; ``ausente``/``desconocido`` si no.

    `esperados` son las rutas de pesos relativas a `carpeta` (las del Hub cuando se conocen). Sin lista, se
    comprueba que la carpeta exista; la caché guarda la lista para detectar un archivo suelto borrado.
    """
    if not carpeta:
        return None, None
    lista = [str(a) for a in esperados or []]
    pesos = [a for a in lista if a.lower().endswith(PESOS)]
    esperados_pesos = pesos or lista
    marca, real = estado_ruta(carpeta)
    if marca == INACCESIBLE:
        return "desconocido", MOTIVO_SIN_RESPUESTA
    if marca == BUCLE:
        return "desconocido", "hay un bucle de enlaces simbólicos"
    if marca == FALTA:
        return "ausente", f"faltan {len(esperados_pesos) or 1} archivos"
    if not pesos:
        return None, None
    faltan = [a for a in pesos if _falta(os.path.join(real or carpeta, a))]
    if faltan:
        return "ausente", f"faltan {len(faltan)} archivos"
    return None, None


def _estado_archivo(archivo: str | None) -> tuple[str | None, str | None]:
    """Como `_estado_local`, para un archivo suelto (Civitai o un peso fuera de la caché de HF)."""
    if not archivo:
        return None, None
    marca, real = estado_ruta(archivo)
    if marca == INACCESIBLE:
        return "desconocido", MOTIVO_SIN_RESPUESTA
    if marca == BUCLE:
        return "desconocido", "hay un bucle de enlaces simbólicos"
    if marca == FALTA:
        return "ausente", "faltan 1 archivos"
    if not os.path.isfile(real or archivo):
        return "ausente", "faltan 1 archivos"
    try:
        if os.path.getsize(real or archivo) <= 0:
            return "ausente", "faltan 1 archivos"
    except OSError:
        return "ausente", "faltan 1 archivos"
    return None, None


_DICHO = {pesos_estado.INSTALADO: "correcto", pesos_estado.DANADO: "danado", pesos_estado.NO_SE_SABE: "desconocido"}


def pesos_en_disco(spec: dict) -> str:
    """¿Están los archivos que carga el motor elegido? `correcto`, `danado`, `ausente` (todos o alguno) o `desconocido`.

    Es lo que se puede comprobar de un modelo que la persona trajo por su cuenta: sin repositorio de origen no hay con
    qué comparar su versión, pero eso no impide saber si está entero."""
    elegido = spec.get("motor_elegido") or spec.get("motor")
    ficha = (spec.get("motores") or {}).get(elegido) or spec
    rutas_pesos = [ficha[c] for c in ("ruta", "pesos", "mmproj") if isinstance(ficha.get(c), str) and os.path.isabs(ficha[c])]
    estados = (_DICHO.get(pesos_estado.modelo(ruta), "ausente") for ruta in rutas_pesos)
    return next((e for e in estados if e != "correcto"), "correcto") if rutas_pesos else "desconocido"


def _contenido(ruta: str) -> str:
    """Huella del contenido de un archivo de configuración, con la sonda previa y sin tocar un volumen caído."""
    marca, real = estado_ruta(ruta)
    if marca != EXISTE:
        return marca
    try:
        h = hashlib.sha256()
        with open(real or ruta, "rb") as f:
            for bloque in iter(lambda: f.read(1 << 20), b""):
                h.update(bloque)
        return h.hexdigest()
    except OSError:
        return "error"


def _marca_mtime(ruta: str) -> str:
    marca, real = estado_ruta(ruta)
    if marca != EXISTE:
        return marca
    try:
        st = os.stat(real or ruta)
        return f"{st.st_size}:{st.st_mtime_ns}"
    except OSError:
        return "error"


def generacion(*, catalogo: dict | None = None) -> str:
    """Huella de lo que determina la comprobación: catálogo, overrides y mtime de la caché de HF.

    Si cambia, la caché de `actualizaciones` queda obsoleta y se recalcula en la siguiente ventana ociosa. Se
    calcula con `estado_ruta`: ni el catálogo ni la raíz de modelos se tocan sin sondear antes el
    almacenamiento.
    """
    if catalogo is None:
        pieza_catalogo = _contenido(rutas.CATALOGO)
    else:
        crudo = json.dumps(
            catalogo, sort_keys=True, separators=(",", ":"), ensure_ascii=False
        )
        pieza_catalogo = hashlib.sha256(crudo.encode("utf-8")).hexdigest()
    piezas = (
        "catalogo",
        pieza_catalogo,
        "overrides",
        _contenido(rutas.OVERRIDES),
        "hub",
        *map(_marca_mtime, bibliotecas.hubs()),
    )
    return hashlib.sha256("|".join(piezas).encode("utf-8")).hexdigest()


CARPETAS_FUERA = frozenset(
    {
        "__pycache__",
        "venv",
        "node_modules",
        "runtimes",
        "cache",
        "caches",
        "tmp",
        "temp",
        "comfyui",
        "custom_nodes",
    }
)


def _sidecars_civitai(raiz: str | None = None) -> list[dict]:
    sal = []
    raices = [r for r in ([raiz] if raiz else [b.imagen for b in bibliotecas.todas()])
              if not inaccesible(r) and os.path.isdir(r)]
    for base, carpetas, nombres in (paso for r in raices for paso in os.walk(r)):
        # Nunca carpetas ocultas, de runtimes ni de cachés (en el sitio, para que os.walk no entre).
        carpetas[:] = [
            c
            for c in carpetas
            if not c.startswith(".") and c.lower() not in CARPETAS_FUERA
        ]
        for n in nombres:
            if not n.endswith(".civitai.json"):
                continue
            if len(sal) >= MAX_SIDECARS:
                return sal
            d = util.leer_json(os.path.join(base, n), None)
            if (
                isinstance(d, dict)
                and isinstance(d.get("modelo_id"), int)
                and isinstance(d.get("version_id"), int)
            ):
                sal.append({**d, "_ruta": os.path.join(base, n)})
    return sal


def _real(ruta: str) -> str:
    """`realpath` que no entra en un almacenamiento que no responde (allí se compara la ruta tal cual)."""
    return os.path.abspath(ruta) if inaccesible(ruta) else os.path.realpath(ruta)


def _recursos_comfyui() -> list[dict]:
    """Recursos de imagen/ComfyUI con el MISMO id que publica el inventario (la ruta relativa a `imagen`).

    Un archivo suelto de ComfyUI no se sustituye en el sitio desde `actualizar-modelo`: el gestor lo descargó
    al caché de HF (o lo trajo de Civitai) y la app lo enlaza. `actualizaciones` solo informa de la revisión
    instalada y de si hay otra.
    """
    from . import generar

    sal = []
    for r in generar.recursos():
        if r.get("motor") != "comfyui":
            continue
        proc = generar.procedencia(r)
        fuente = proc.get("fuente")
        instalado = None
        if (
            fuente == "huggingface"
            and proc.get("repo")
            and re.fullmatch(r"[0-9a-f]{40}", str(proc.get("revision") or ""))
        ):
            instalado = {"repo": proc["repo"], "revision": proc["revision"]}
        elif (
            fuente == "civitai"
            and isinstance(proc.get("modelo_id"), int)
            and isinstance(proc.get("version_id"), int)
        ):
            instalado = {
                "modelo_id": proc["modelo_id"],
                "version_id": proc["version_id"],
            }
        if instalado is None:
            fuente = None
        sal.append(
            {
                "id": r["id"],
                "nombre": r.get("nombre") or r["id"],
                "tipo": "recurso_imagen",
                "origen": fuente,
                "instalado": instalado,
                "base": r.get("base"),
                "procedencia": proc,
                "_sidecar": bibliotecas.imagen(r["id"]) + ".civitai.json",
            }
        )
    return sal


def instalados(
    catalogo: dict | None = None,
    sidecars: list | None = None,
    recursos: list | None = None,
) -> list[dict]:
    if catalogo is None:
        catalogo = util.leer_json(rutas.CATALOGO, {}) or {}
    sidecars = _sidecars_civitai() if sidecars is None else sidecars
    recursos = _recursos_comfyui() if recursos is None else recursos
    sal = []
    # La instantánea de un repo puede estar declarada por otra entrada del mismo catálogo (dos ids, un repo). Se
    # usa esa carpeta declarada antes que la canónica, que solo es una suposición.
    declaradas = {}
    for spec in (catalogo or {}).values():
        if not isinstance(spec, dict):
            continue
        marca = RE_SNAPSHOT.search(str(spec.get("ruta") or ""))
        if marca:
            declaradas.setdefault(
                f"{marca.group(1)}/{marca.group(2)}",
                str(spec["ruta"])[: marca.end()].rstrip("/"),
            )
    for ident, spec in sorted((catalogo or {}).items()):
        if not isinstance(spec, dict):
            continue
        hf = _hf_de(spec, esperada=True)
        base = {"id": ident, "nombre": spec.get("nombre") or ident, "tipo": "chat"}
        if hf:
            carpeta = hf[2]
            if carpeta == bibliotecas.snapshot(hf[0], hf[1]) and hf[0] in declaradas:
                if estado_ruta(carpeta)[0] == FALTA:
                    carpeta = declaradas[hf[0]]
            pesos = _pesos_locales(carpeta)
            sal.append(
                {
                    **base,
                    "origen": "huggingface",
                    "instalado": {"repo": hf[0], "revision": hf[1]},
                    "_carpeta": carpeta,
                    "_archivos": sorted(pesos),
                    "_pesos": pesos,
                }
            )
        else:
            sal.append({**base, "origen": None, "instalado": None})
    # Los recursos de imagen usan el id del inventario (la ruta del archivo), que es el que consulta la ficha.
    # No se aplican en el sitio: la app conserva el aviso y no ofrece un botón que el backend vaya a rechazar.
    cubiertos = set()
    pesos_por_instantanea = {}
    for r in recursos:
        origen = r.get("origen")
        instalado = r.get("instalado")
        pesos = None
        if origen == "huggingface" and instalado:
            instalado = dict(instalado)
            clave = (instalado["repo"], instalado["revision"])
            if clave not in pesos_por_instantanea:
                pesos_por_instantanea[clave] = _pesos_locales(bibliotecas.snapshot(*clave))
            pesos = pesos_por_instantanea[clave]
        elif origen == "civitai" and instalado:
            instalado = dict(instalado)
        else:
            origen, instalado = None, None
        destino = (
            ("Hugging Face" if origen == "huggingface" else "Civitai")
            if origen
            else "local"
        )
        sal.append(
            {
                "id": r["id"],
                "nombre": r.get("nombre") or r["id"],
                "tipo": r.get("tipo") or "recurso_imagen",
                "origen": origen,
                "instalado": instalado,
                "_base": r.get("base"),
                "_pesos": pesos if origen == "huggingface" and instalado else None,
                "_aplicable": False,
                "_motivo_aplicable": (
                    f"Se descargó de {destino}. Brida no sustituye en el sitio un archivo de "
                    "ComfyUI: descarga la revisión nueva desde su origen."
                ),
            }
        )
        cubiertos.add(_real(r.get("_sidecar") or ""))
    for sc in sidecars:
        if _real(sc.get("_ruta") or "") in cubiertos:
            continue
        ruta_sc = str(sc.get("_ruta") or "")
        archivo = (
            ruta_sc[: -len(".civitai.json")]
            if ruta_sc.endswith(".civitai.json")
            else None
        )
        sal.append(
            {
                "id": f"civitai:{sc['modelo_id']}:{sc['version_id']}",
                "nombre": sc.get("nombre") or sc.get("archivo"),
                "tipo": "recurso_civitai",
                "origen": "civitai",
                "instalado": {
                    "modelo_id": sc["modelo_id"],
                    "version_id": sc["version_id"],
                },
                "_base": sc.get("baseModel"),
                "_archivo": archivo,
            }
        )
    return sal


# ── Comprobación ──────────────────────────────────────────────────────────────────────────────────────────────
def _codigo(e) -> int | None:
    """Código HTTP de un error del cliente de `explorar` (lo lleva en `codigo` o en el texto «respondió NNN»)."""
    codigo = getattr(e, "codigo", None)
    if isinstance(codigo, int):
        return codigo
    m = re.search(r"respondió (\d{3})", str(e))
    return int(m.group(1)) if m else None


def _estado_error(e) -> str:
    codigo = _codigo(e)
    if codigo == 404:
        return "retirado"
    if codigo in (401, 403):
        return "requiere_cuenta"
    return "error"


def _comprobar_hf(m: dict, info: dict) -> dict:
    instalado = m["instalado"]
    sha = info.get("sha")
    esperados = [
        a["ruta"]
        for a in info.get("archivos") or []
        if isinstance(a, dict) and isinstance(a.get("ruta"), str)
    ]
    if not m.get("_archivos"):
        m["_archivos"] = sorted(a for a in esperados if a.lower().endswith(PESOS))
    # Si falta algún archivo de la instantánea instalada, el modelo está ausente aunque la revisión remota
    # coincida. Se mira la lista local (o la del Hub si no había ninguna), no los nombres de la revisión nueva.
    estado, motivo = _estado_local(m.get("_carpeta"), m["_archivos"] or esperados)
    if estado:
        return {
            "estado": estado,
            "disponible": None,
            "motivo": motivo,
            "_aplicable": False,
            "_motivo_aplicable": MOTIVO_RESTAURAR,
        }
    if sha == instalado["revision"]:
        return {"estado": "al_dia", "disponible": None}
    remotos = {
        a.get("ruta"): (a.get("sha256") or "").lower() or None
        for a in info.get("archivos") or []
        if isinstance(a, dict)
    }
    pesos = m.get("_pesos") or {}
    cambiados = sorted(
        r
        for r, s in pesos.items()
        if r not in remotos or (s and remotos.get(r) and remotos[r] != s)
    )
    return {
        "estado": "actualizacion",
        "disponible": {
            "revision": sha,
            "fecha": info.get("modificado"),
            "cambia_pesos": bool(cambiados),
            "archivos_cambiados": cambiados[:MAX_CAMBIADOS],
            "notas": None,
        },
    }


def _mejoras_hf(m: dict, info: dict) -> list[dict]:
    """Piezas GGUF que publica el repositorio y no están con el modelo: el proyector de visión y el borrador
    especulativo. De cada clase, la más ligera; solo se anotan, no se descargan."""
    from .artefactos import NOMBRE_DRAFT, NOMBRE_MMPROJ

    locales = [r for r in m.get("_pesos") or {} if r.lower().endswith(".gguf")]
    if not locales:
        return []
    remotos = sorted(
        (a.get("tam") or 0, a["ruta"])
        for a in info.get("archivos") or []
        if isinstance(a, dict)
        and isinstance(a.get("ruta"), str)
        and a["ruta"].lower().endswith(".gguf")
    )
    sal = []
    for clase, nombre in (("vision", NOMBRE_MMPROJ), ("borrador", NOMBRE_DRAFT)):
        candidatas = [(tam, ruta) for tam, ruta in remotos if nombre.search(ruta)]
        if candidatas and not any(nombre.search(r) for r in locales):
            tam, ruta = candidatas[0]
            sal.append({"clase": clase, "archivo": ruta, "bytes": tam or None})
    return sal


MAX_NOTAS = 10


def _notas_civitai(versiones: list[dict], instalada_id: int) -> dict:
    """Las versiones más nuevas que la instalada, con su descripción saneada (sin peticiones de más)."""
    from .explorar import _texto_html

    orden = sorted(
        versiones,
        key=lambda v: str(v.get("publishedAt") or v.get("createdAt") or ""),
        reverse=True,
    )
    ids = [int(v["id"]) for v in orden]
    nuevas = orden[: ids.index(instalada_id)] if instalada_id in ids else orden[:1]
    entradas = []
    for v in nuevas[:MAX_NOTAS]:
        texto, enlaces = _texto_html(v.get("description"))
        entradas.append(
            {
                "id": str(v["id"]),
                "titulo": str(v.get("name") or "")[:200] or None,
                "fecha": v.get("publishedAt") or v.get("createdAt"),
                "texto": texto[:4000] if texto else None,
                "enlaces": enlaces[:10],
            }
        )
    return {
        "fuente": "civitai",
        "entradas": entradas,
        "completas": instalada_id in ids and len(nuevas) <= MAX_NOTAS,
    }


def _notas_hf(commits, instalada: str) -> dict:
    """Los commits del repo desde la revisión instalada (exclusive), de la página que da el Hub."""
    entradas, encontrada = [], False
    for c in commits if isinstance(commits, list) else []:
        if not isinstance(c, dict) or not re.fullmatch(
            r"[0-9a-f]{40}", str(c.get("id") or "")
        ):
            continue
        if c["id"] == instalada:
            encontrada = True
            break
        if len(entradas) < MAX_NOTAS * 2:
            mensaje = "".join(
                ch for ch in str(c.get("message") or "") if ch in "\n\t" or ch >= " "
            ).strip()
            entradas.append(
                {
                    "id": c["id"],
                    "titulo": str(c.get("title") or "")[:200] or None,
                    "fecha": c.get("date") if isinstance(c.get("date"), str) else None,
                    "texto": re.sub(r"\n{3,}", "\n\n", mensaje)[:1000] or None,
                    "enlaces": [],
                }
            )
    return {
        "fuente": "huggingface",
        "entradas": entradas,
        "completas": encontrada and len(entradas) < MAX_NOTAS * 2,
    }


def _comprobar_civitai(m: dict, modelo: dict) -> dict:
    from .explorar import _vetado

    if _vetado(
        modelo, adultos=True
    ):  # lo instalado lo eligió el usuario; minor (y poi + NSFW) nunca se ofrece
        return {
            "estado": "retirado",
            "disponible": None,
            "motivo": "el modelo ya no se ofrece (marcado)",
        }
    versiones = [
        v
        for v in modelo.get("modelVersions") or []
        if isinstance(v, dict) and v.get("id")
    ]
    if not versiones:
        return {"estado": "retirado", "disponible": None}
    ultima = max(
        versiones, key=lambda v: str(v.get("publishedAt") or v.get("createdAt") or "")
    )
    if int(ultima["id"]) == int(m["instalado"]["version_id"]):
        return {"estado": "al_dia", "disponible": None}
    return {
        "estado": "actualizacion",
        "disponible": {
            "version_id": int(ultima["id"]),
            "nombre": ultima.get("name"),
            "publicada": ultima.get("publishedAt"),
            "base_model": ultima.get("baseModel"),
            "mismo_base": ultima.get("baseModel") == m.get("_base")
            if m.get("_base")
            else None,
            "notas": _notas_civitai(versiones, int(m["instalado"]["version_id"])),
        },
    }


def _llamadas_por_defecto():
    from . import credenciales, explorar

    def info_hf(repo, token):
        p = explorar._Plazo(
            explorar.PLAZO_TOTAL_S
        )  # cada petición, su plazo; el total lo acota comprobar()
        return explorar._info_hf(
            lambda url, t, s: explorar._abrir_plazo(url, t, p, s), repo, None, token, p
        )

    def modelo_cv(ident, token):
        p = explorar._Plazo(explorar.PLAZO_TOTAL_S)
        return explorar._detalle_cv(
            lambda url, t, s: explorar._abrir_plazo(url, t, p, s),
            "models",
            ident,
            token,
            p,
        )

    def commits_hf(repo, sha, token):
        """La historia desde la revisión nueva (50 commits por página del Hub)."""
        p = explorar._Plazo(explorar.PLAZO_TOTAL_S)
        url = f"{explorar.hf_endpoint()}/api/models/{repo}/commits/{sha}"
        return explorar._json_url(
            lambda u, t, s: explorar._abrir_plazo(u, t, p, s),
            url,
            token,
            p,
            "Hugging Face",
        )

    return {
        "info_hf": info_hf,
        "modelo_cv": modelo_cv,
        "commits_hf": commits_hf,
        "token": lambda proveedor: credenciales.leer(proveedor),
    }


def comprobar(
    *,
    llamadas=None,
    catalogo=None,
    sidecars=None,
    recursos=None,
    reloj=time.monotonic,
    ahora=None,
) -> dict:
    """Comprueba todo lo instalado (una petición por repo/modelo distinto) y deja el resultado en la caché."""
    ll = llamadas or _llamadas_por_defecto()
    ahora = ahora or time.time()
    if inaccesible(rutas.NVME):
        # Sin el almacenamiento de datos, lo instalado allí parecería desaparecido (Civitai fuera, pesos sin
        # comprobar): no se reescribe la lista, se conserva la anterior y se anota por qué no se comprobó. La
        # marca de tiempo tampoco avanza: cuando vuelva, la siguiente pasada ociosa comprueba de verdad.
        previo = util.leer_json(CACHE, {}) or {}
        datos = {
            **previo,
            "ts": previo.get("ts") or 0,
            "modelos": previo.get("modelos") or [],
            "omitida": "el almacenamiento de datos no responde",
        }
        util.guardar_json(CACHE, datos)
        return datos
    fin = reloj() + PLAZO_TOTAL_S
    modelos, vistos, peticiones, notas_vistas, token_de = (
        instalados(catalogo, sidecars, recursos),
        {},
        0,
        {},
        {},
    )
    local: dict[str, dict] = {}
    previo = util.leer_json(CACHE, {}) or {}
    cache_local = previo.get("local") if isinstance(previo.get("local"), dict) else {}
    for m in modelos:
        if m["origen"] is None:
            m.update({"estado": "sin_origen", "disponible": None})
            continue
        # La lista esperada es la de la comprobación anterior más lo que hay ahora, para que borrar un archivo
        # suelto se note. Solo si la carpeta es la misma: otra instantánea es otro conjunto de archivos.
        guardado = cache_local.get(m["id"])
        if (
            m["origen"] == "huggingface"
            and isinstance(guardado, dict)
            and guardado.get("carpeta") == m.get("_carpeta")
            and isinstance(guardado.get("archivos"), list)
        ):
            m["_archivos"] = sorted(
                set(guardado["archivos"]) | set(m.get("_archivos") or [])
            )
        # Si ya sabemos qué archivos debería haber y no están, no se pide nada al remoto: «al día» no puede
        # significar «el remoto no cambió» con los pesos perdidos.
        if m["origen"] == "huggingface":
            estado, motivo = (
                _estado_local(m.get("_carpeta"), m.get("_archivos"))
                if m.get("_archivos")
                else (None, None)
            )
        else:
            estado, motivo = _estado_archivo(m.get("_archivo"))
        if estado:
            m.update(
                {
                    "estado": estado,
                    "disponible": None,
                    "motivo": motivo,
                    "_aplicable": False,
                    "_motivo_aplicable": MOTIVO_RESTAURAR,
                }
            )
            continue
        clave = (
            m["origen"],
            m["instalado"].get("repo") or m["instalado"].get("modelo_id"),
        )
        if reloj() >= fin:
            m.update(
                {"estado": "error", "disponible": None, "motivo": "plazo total agotado"}
            )
            continue
        try:
            if clave not in vistos:
                peticiones += 1
                if m["origen"] == "huggingface":
                    try:
                        token_de[clave] = None
                        vistos[clave] = ll["info_hf"](clave[1], None)
                    except Exception as e:  # noqa: BLE001
                        if _codigo(e) not in (401, 403):
                            raise
                        token = ll["token"](
                            "hf"
                        )  # gated: solo entonces se usa la cuenta del Llavero
                        if not token:
                            raise
                        peticiones += 1
                        token_de[clave] = (
                            token  # las notas de este repo también la necesitarán
                        )
                        vistos[clave] = ll["info_hf"](clave[1], token)
                else:
                    vistos[clave] = ll["modelo_cv"](clave[1], None)
            r = (_comprobar_hf if m["origen"] == "huggingface" else _comprobar_civitai)(
                m, vistos[clave]
            )
            if m["origen"] == "huggingface":
                m["_mejoras"] = _mejoras_hf(m, vistos[clave])
            if (
                m["origen"] == "huggingface"
                and r.get("estado") == "actualizacion"
                and "commits_hf" in ll
                and reloj() < fin
            ):
                nueva = r["disponible"]["revision"]
                if (clave[1], nueva) not in notas_vistas:
                    peticiones += 1
                    try:
                        notas_vistas[(clave[1], nueva)] = ll["commits_hf"](
                            clave[1], nueva, token_de.get(clave)
                        )
                    except Exception:  # noqa: BLE001 — sin notas, la actualización sigue valiendo
                        notas_vistas[(clave[1], nueva)] = None
                commits = notas_vistas[(clave[1], nueva)]
                r["disponible"]["notas"] = (
                    _notas_hf(commits, m["instalado"]["revision"]) if commits else None
                )
        except Exception as e:  # noqa: BLE001 — un modelo que falla no tumba los demás
            vistos.setdefault(clave, None)
            r = {
                "estado": _estado_error(e),
                "disponible": None,
                "motivo": type(e).__name__,
            }
        if r.get("estado") is None:
            r = {"estado": "error", "disponible": None}
        m.update(r)
    for m in modelos:
        local[m["id"]] = {
            "carpeta": m.pop("_carpeta", None),
            "archivos": m.pop("_archivos", None),
            "archivo": m.pop("_archivo", None),
        }
        # Sin respuesta del repositorio, vale lo que se supo la vez anterior.
        mejoras = m.pop("_mejoras", None)
        if mejoras is None:
            guardado = cache_local.get(m["id"])
            mejoras = guardado.get("mejoras") if isinstance(guardado, dict) else None
        if mejoras:
            local[m["id"]]["mejoras"] = mejoras
        m.pop("_pesos", None)
        m.pop("_base", None)
        m.pop("_sidecar", None)
        m.pop("procedencia", None)
        m["aplicable"] = m.pop("_aplicable", True)
        m["motivo_aplicacion"] = m.pop("_motivo_aplicable", None)
        m["comprobado"] = _iso(ahora)
        m.setdefault("motivo", None)
    datos = {
        "ts": ahora,
        "modelos": modelos,
        "peticiones": peticiones,
        "generacion": generacion(catalogo=catalogo),
        "local": local,
    }
    util.guardar_json(CACHE, datos)
    return datos


def _resumen(modelos) -> dict:
    r = {
        "al_dia": 0,
        "actualizacion": 0,
        "ausente": 0,
        "sin_origen": 0,
        "desconocido": 0,
        "otros": 0,
    }
    for m in modelos:
        estado = m.get("estado")
        r[estado if estado in r else "otros"] += 1
    return r


def _revisar_local(m: dict, info: dict | None) -> None:
    """Vuelve a mirar el disco al servir la caché: lo remoto puede seguir igual y los pesos haber desaparecido.

    Nunca ofrece actualizar un modelo ausente; deja el motivo y remite a la restauración.
    """
    info = info if isinstance(info, dict) else {}
    if m.get("origen") == "huggingface":
        carpeta = info.get("carpeta")
        if not carpeta:
            inst = m.get("instalado") if isinstance(m.get("instalado"), dict) else {}
            repo, revision = (
                str(inst.get("repo") or ""),
                str(inst.get("revision") or ""),
            )
            if repo and re.fullmatch(r"[0-9a-f]{40}", revision):
                carpeta = bibliotecas.snapshot(repo, revision)
        estado, motivo = _estado_local(carpeta, info.get("archivos"))
    elif m.get("origen") == "civitai":
        estado, motivo = _estado_archivo(info.get("archivo"))
    else:
        return
    if estado:
        m.update(
            {
                "estado": estado,
                "disponible": None,
                "motivo": motivo,
                "aplicable": False,
                "motivo_aplicacion": MOTIVO_RESTAURAR,
            }
        )


def actualizaciones(refrescar: bool = False, *, ahora=None, **kw) -> dict:
    ahora = ahora or time.time()
    cache = util.leer_json(CACHE, {}) or {}
    gen = generacion(catalogo=kw.get("catalogo"))
    obsoleto = bool(cache) and cache.get("generacion") != gen
    sal = {
        "version_contrato": VERSION_CONTRATO,
        "estado": "ok",
        "error": None,
        "desde_cache": True,
        "obsoleto": obsoleto,
        "generacion": gen,
    }
    # Una caché obsoleta por cambio de generación no espera la hora del límite: el usuario la pidió y el motivo
    # es un cambio real de catálogo, overrides o caché de HF (no una consulta de más al mismo estado).
    if refrescar and util.reciente(cache.get("ts"), LIMITE_DEMANDA_S, ahora) and not obsoleto:
        sal.update(
            aviso="solo se puede comprobar una vez por hora",
            proximo_permitido=_iso(float(cache["ts"]) + LIMITE_DEMANDA_S),
        )
    elif refrescar or not cache:
        cache, sal["desde_cache"] = comprobar(ahora=ahora, **kw), False
    elif not util.reciente(cache.get("ts"), VIGENCIA_S, ahora):
        sal["aviso"] = (
            "la comprobación tiene más de 24 h; se renovará en la próxima ventana ociosa"
        )
    obsoleto = bool(cache) and cache.get("generacion") != gen
    sal["obsoleto"] = obsoleto
    if obsoleto:
        sal["aviso"] = (
            "el catálogo o el contenido de la caché de HF cambió: la comprobación quedó obsoleta y se "
            "recalculará en la próxima ventana ociosa"
        )
    modelos = list(cache.get("modelos") or [])
    local = cache.get("local") if isinstance(cache.get("local"), dict) else {}
    for m in modelos:  # Una caché de antes de las notas las da como null, con la clave presente
        if isinstance(m.get("disponible"), dict):
            m["disponible"].setdefault("notas", None)
        m.setdefault(
            "aplicable", True
        )  # una caché anterior a los recursos de imagen: se aplica como siempre
        m.setdefault("motivo_aplicacion", None)
        if sal["desde_cache"]:
            _revisar_local(m, local.get(m.get("id")))
    sal.update(
        capturado=_iso(float(cache.get("ts") or ahora)),
        modelos=modelos,
        resumen=_resumen(modelos),
        red={
            "usa": not sal["desde_cache"],
            "proveedores": ["huggingface", "civitai"],
            "peticiones_estimadas": cache.get("peticiones"),
            "coste_conocido": "metadatos; sin coste de API",
        },
        lee_llavero=True,
    )
    if cache.get("omitida"):
        sal["aviso"] = f"no se comprobó: {cache['omitida']}"
        sal["omitida"] = True   # para quien lo explica en el idioma de la persona
    return sal


def quizas_comprobar(ocioso: bool, *, ahora=None, lanzar=None) -> bool:
    """Para los extras del vigilante: una vez al día o cuando cambia la generación, con todo ocioso y en un
    proceso aparte con su cerrojo."""
    if not ocioso:
        return False
    ahora = ahora or time.time()
    cache = util.leer_json(CACHE, {}) or {}
    if inaccesible(rutas.NVME):
        return False  # sin el almacenamiento de datos no hay nada que comprobar: se reintenta cuando vuelva
    # Un cambio de catálogo, overrides o caché de HF deja la caché obsoleta aunque no hayan pasado 24 h.
    if (
        util.reciente(cache.get("ts"), VIGENCIA_S, ahora)
        and cache.get("generacion") == generacion()
    ):
        return False
    with util.cerrojo(CERROJO, no_bloqueante=True, plazo_s=0.05) as cerrojo:
        if not cerrojo.adquirido:
            return False
        from .novedades import entorno_minimo

        raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        (lanzar or subprocess.Popen)(
            [*rutas.orden_python("gestor_modelos.actualizaciones", "--comprobar")],
            start_new_session=True,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            cwd=rutas.cwd_seguro(),
            pass_fds=(cerrojo.descriptor,),
            env=entorno_minimo(PYTHONPATH=raiz),
        )
    return True


if __name__ == "__main__":
    if sys.argv[1:] == ["--comprobar"]:
        comprobar()
