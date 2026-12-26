"""Autopiloto. Resolutor de dependencias, diagnóstico local, plan con una sola confirmación y trabajo padre que reutiliza
`planificar` y `plan ejecutar` (descargas) y `motor instalar` (instalación de motores).

- El grafo sale del registro de motores (`motores.json`) y de `planificar` (`app_api.planificar`); no hay un catálogo
  paralelo. Cadena: modelo → motor o runtime dedicado → componentes → entorno → prueba.
- Nada se inventa: un runtime sin versión fijada, un servicio externo o un motor pendiente de compilar bloquean el plan
  con una causa cerrada (`CAUSAS`).
- `diagnosticar` es idempotente: sin red, sin escrituras, sin arrancar ni cargar nada (solo lee el registro, el disco y
  la salud en loopback de los servicios registrados).
- La huella cubre el grafo canónico (no `capturado`, ni los `plan_id` internos de `planificar`, ni los bytes libres):
  el espacio y el volumen son precondiciones que `ejecutar` vuelve a comprobar.
- `ejecutar` recalcula el grafo (si cambió: `obsoleto`, sin escribir), confirma por dentro las propuestas frescas de
  `motor instalar` y `planificar` solo si coinciden con el plan y espera a sus trabajos. Un intento por huella de
  fallo.
- Nunca: borrar, `chmod`, matar procesos ajenos, reiniciar servicios externos ni ejecutar órdenes o rutas de un modelo.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import uuid

from . import bibliotecas, cantidades, firmas_auto, motores, rutas, util
from gestor_modelos.almacenamiento_config import aviso_sin_almacen, nombre_visible

VERSION_CONTRATO = 1
TIPO = "autopiloto"
CAUSAS = ("volumen_no_montado", "sin_espacio", "sin_origen_verificado", "hash_no_coincide", "incompatible",
          "sin_motor", "servicio_externo", "ocupado", "requiere_aceptacion_licencia", "faltante", "roto",
          "motor_desinstalado")
ESTADOS_DIAGNOSTICO = ("correcto", "faltante", "roto", "incompatible", "bloqueado", "desconocido")
TIPOS_OBJETIVO = ("modelo", "motor", "runtime_dedicado", "migracion")
VIGENCIA_PLAN_S = 1800
PLAZO_ARRANQUE_S = 120                # lo que tarda, como mucho, un trabajo lanzado en decir que está en marcha
MAX_LOGS = 200
RESERVA_FIJA = 20 * 1024 ** 3          # la guarda de `plan ejecutar`: descarga + 10 % y
                                       # 20 GiB libres
RE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.:@/+-]{0,200}")
RE_REPO = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,95}/[A-Za-z0-9_.-]{1,95}")
# Instalación estimada de un entorno de Python (venv): se marca como estimación, nunca como dato exacto.
ESTIMACION_ENTORNO = {"pytorch-mps": 4 * 1024 ** 3, "mlx": 2 * 1024 ** 3, None: 2 * 1024 ** 3}


class ErrorEntrada(ValueError):
    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo, self.mensaje = codigo, mensaje


def _ahora() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _dir(*partes: str) -> str:
    ruta = os.path.join(rutas.estado("autopiloto"), *partes)
    os.makedirs(os.path.dirname(ruta) if partes else ruta, mode=0o700, exist_ok=True)
    return ruta


# ── Objetivo ────────────────────────────────────────────────────────────────────────────────────────────────────
def objetivo_de(datos) -> dict:
    """Solo ids de los registros: `{tipo: modelo|motor|runtime_dedicado|migracion, id}`. Nada de rutas, URL ni
    órdenes. La única migración es `runtimes-a-nvme` (runtimes-al-almacenamiento)."""
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO:
        raise ErrorEntrada("entrada", "falta version_contrato 1")
    o = datos.get("objetivo")
    if not isinstance(o, dict) or set(o) != {"tipo", "id"} or o.get("tipo") not in TIPOS_OBJETIVO:
        raise ErrorEntrada("objetivo", "objetivo: {tipo: modelo|motor|runtime_dedicado|migracion, id}")
    ident = o.get("id")
    if o["tipo"] == "migracion":
        from . import migracion
        if ident != migracion.ID:
            raise ErrorEntrada("objetivo", f"la única migración es «{migracion.ID}»")
        return {"tipo": "migracion", "id": migracion.ID}
    if not isinstance(ident, str) or not RE_ID.fullmatch(ident) or ".." in ident or ident.startswith("/") \
            or "://" in ident:
        raise ErrorEntrada("objetivo", "el id tiene que ser uno de los registros (sin rutas ni URL)")
    if o["tipo"] in ("motor", "runtime_dedicado"):
        real = motores.resolver(ident)
        m = motores.registro().get(real)
        if not isinstance(m, dict):
            raise ErrorEntrada("objetivo", "ese motor no está en el registro")
        return {"tipo": "runtime_dedicado" if m.get("clase") == "runtime_dedicado" else "motor", "id": real}
    if ident.startswith("hf:"):
        if not RE_REPO.fullmatch(ident[3:]):
            raise ErrorEntrada("objetivo", "hf:<org>/<repo>")
    elif ident.startswith("civitai:"):
        if not re.fullmatch(r"\d{1,10}", ident[8:]):
            raise ErrorEntrada("objetivo", "civitai:<id de versión>")
    elif ident not in _catalogo():
        raise ErrorEntrada("objetivo", "ese modelo no está en el catálogo (para uno nuevo: hf:<repo> o civitai:<versión>)")
    return {"tipo": "modelo", "id": ident}


def _catalogo() -> dict:
    try:
        from . import estado_sistema
        return estado_sistema._catalogo() or {}
    except Exception:   # noqa: BLE001
        return {}


# ── Grafo ───────────────────────────────────────────────────────────────────────────────────────────────────────
def _elemento(tipo: str, ident: str, **campos) -> dict:
    base = {"tipo": tipo, "id": ident, "version": None,
            "origen": {"proveedor": None, "repo": None, "revision": None, "archivo": None, "sha256": None},
            "destino": None, "bytes_descarga": 0, "bytes_instalados": 0, "estimado": False, "verificacion": None,
            "reutilizado": False}
    base.update(campos)
    return base


def _bloqueo(codigo: str, elemento: str, detalle: str, url: str | None = None) -> dict:
    assert codigo in CAUSAS, codigo
    salida = {"codigo": codigo, "elemento": elemento, "detalle": detalle}
    if url:
        salida["url"] = url
    return salida


def _pines_conocidos(ident: str, m: dict) -> dict | None:
    """Lee y comprueba los pines de los modelos conocidos de un motor o servicio (`modelos_conocidos[]` con `revision`
    y, opcionalmente, `archivos` con `sha256` y `bytes`). Mismo mecanismo que la lista cerrada `pesos[]`: cuando el
    snapshot está en la caché de HF, cada archivo declarado se recalcula y se contrasta con su SHA-256 y tamaño del
    catálogo; una revisión que no es un commit de 40 hex o un hash que no coincide es un bloqueo (`hash_no_coincide`).
    Devuelve el bloqueo, o `None`. Hoy lo consume el drafter DFlash2 de nanoattention y el checkpoint de Inkling."""
    for conocido in m.get("modelos_conocidos") or []:
        if not isinstance(conocido, dict):
            continue
        revision = conocido.get("revision")
        if revision is not None and not re.fullmatch(r"[0-9a-f]{40}", str(revision or "")):
            return _bloqueo("hash_no_coincide", f"modelo:{conocido.get('id') or ident}",
                            f"{conocido.get('id') or ident}: la revisión fijada no es un commit de 40 hexadecimales")
        archivos = conocido.get("archivos")
        if not isinstance(archivos, list) or not archivos or not conocido.get("repo") or not revision:
            continue
        snap = bibliotecas.snapshot(conocido["repo"], revision)
        if not os.path.isdir(snap):
            continue
        from . import hf
        for a in archivos:
            ruta = os.path.join(snap, *str(a.get("ruta") or "").split("/"))
            if not a.get("ruta"):
                continue
            if not os.path.isfile(ruta):
                return _bloqueo("hash_no_coincide", f"modelo:{conocido.get('id') or ident}",
                                f"{conocido['repo']}/{a['ruta']}: falta en la instantánea fijada")
            if a.get("bytes") and os.path.getsize(ruta) != int(a["bytes"]):
                return _bloqueo("hash_no_coincide", f"modelo:{conocido.get('id') or ident}",
                                f"{conocido['repo']}/{a['ruta']}: el tamaño no es el del catálogo")
            if a.get("sha256") and hf.sha256_archivo(ruta).lower() != str(a["sha256"]).lower():
                return _bloqueo("hash_no_coincide", f"modelo:{conocido.get('id') or ident}",
                                f"{conocido['repo']}/{a['ruta']}: la huella no es la del catálogo")
    return None


def estado_origen(ident: str) -> tuple[str, str]:
    """(estado, detalle) del registro: fijable (`motor instalar` lo instala), servicio_externo,
    mantenido_fuera, sin_version, pendiente_compilable, descartado o desinstalado (lo quitó la persona)."""
    m = motores.registro().get(ident) or {}
    if m.get("desinstalado"):
        return "desinstalado", str(motores.Desinstalado(ident, m.get("nombre")))
    if m.get("descartado") or (motores.bloqueo_vigente(ident, m) and not motores.activa_autorizada(ident)):
        return "descartado", str(m.get("nota") or "descartado en el registro")[:200]
    if m.get("gestion") == "servicio":
        return "servicio_externo", "servicio existente: se usa y se prueba, nunca se instala ni se reinicia"
    if m.get("gestion") == "actualizador":
        return "mantenido_fuera", f"lo mantiene su actualizador ({(m.get('origen') or {}).get('mantenedor') or 'propio'})"
    if m.get("gestion") == "registro":
        return "fijable", "versión fija, con su origen y su huella comprobados, y prueba de humo"
    if m.get("pendiente"):
        return "pendiente_compilable", f"pendiente de {m['pendiente'].get('de')}: {m['pendiente'].get('motivo')}"
    return "sin_version", "el registro no fija todavía una versión ni un origen verificable"


def _grafo_motor(ident: str, g: dict, *, b9=None, acceso_confirmado=None) -> str:
    """Añade al grafo el motor, su entorno, sus componentes (pesos de su lista cerrada) y su prueba.

    `acceso_confirmado` son los repos cuya licencia ya aceptó el usuario y cuyo token el backend acaba de comprobar
    (`reintentar`): solo esos componentes dejan de bloquearse por «requiere aceptar la licencia»."""
    m = motores.registro().get(ident) or {}
    clave = f"motor:{ident}"
    if any(e["id"] == clave for e in g["elementos"]):
        return clave
    origen = m.get("origen") or {}
    instalado = motores.instalado(ident)
    estado, detalle = estado_origen(ident)
    el = _elemento("motor", clave, version=motores.version_instalada(ident) if instalado else None,
                   destino=motores.carpeta(ident) if m.get("gestion") == "registro" else None, reutilizado=instalado,
                   verificacion=origen.get("verificacion") or detalle)
    el["origen"].update(proveedor={"pypi": "pypi"}.get(origen.get("tipo"), "github" if origen.get("repo") else None),
                        repo=origen.get("repo") or origen.get("paquete"))
    g["elementos"].append(el)
    actualizando = False
    if instalado:
        # Un motor instalado que se quedó atrás se actualiza por `motor instalar` con la última estable del
        # canal; nunca se repite la instalada, nunca se baja de versión y nunca una RC/beta (la propuesta solo
        # resuelve estables). Sin propuesta o sin nada mejor, el motor se reutiliza tal cual y no hay paso.
        actualizando = estado == "fijable" and _planifica_actualizacion(ident, el, m, g, b9=b9)
        if not actualizando:
            return clave
    elif estado == "servicio_externo":
        g["bloqueos"].append(_bloqueo("servicio_externo", clave, detalle))
    elif estado in ("sin_version", "pendiente_compilable", "mantenido_fuera"):
        g["bloqueos"].append(_bloqueo("sin_origen_verificado", clave, detalle))
    elif estado == "desinstalado":
        g["bloqueos"].append(_bloqueo("motor_desinstalado", clave, detalle))
    elif estado == "descartado":
        g["bloqueos"].append(_bloqueo("incompatible", clave, detalle))
    else:
        from . import instalar_motor
        prop = (b9 or instalar_motor.propuesta)(ident)
        if prop.get("estado") != "preparado":
            err = prop.get("error") or {}
            # «destino» de `motor instalar` no siempre es el volumen: un motor dedicado va al disco
            # del Mac.
            codigo = "volumen_no_montado" if err.get("codigo") == "destino" \
                and not motores.destino_runtime_disponible(ident) else "sin_origen_verificado"
            g["bloqueos"].append(_bloqueo(codigo, clave, str(err.get("mensaje") or "sin propuesta de instalación")[:200]))
        else:
            _anotar_propuesta(el, ident, m, prop, g)
    for bloque in motores.componentes(m):   # componentes del motor (lista cerrada)
        cid = f"componente:{bloque['repo']}@{bloque['commit'][:8]}"
        snap = bibliotecas.snapshot(bloque["repo"], bloque["commit"])
        presentes = all(os.path.isfile(os.path.join(snap, *a["ruta"].split("/"))) for a in bloque["archivos"])
        c = _elemento("componente", cid, version=bloque["commit"], destino=snap, reutilizado=presentes,
                      verificacion="huella de cada archivo, comparada con la lista de Brida para este motor")
        c["origen"].update(proveedor="hf", repo=bloque["repo"], revision=bloque["commit"],
                           archivo=", ".join(a["ruta"] for a in bloque["archivos"])[:400],
                           sha256=next((a.get("sha256") for a in bloque["archivos"] if a.get("sha256")), None))
        c["papel"] = bloque.get("papel")
        c["entrada_b2"] = {"origen": "hf", "repo": bloque["repo"], "para_motor": ident}
        aceptacion = bloque.get("requiere_aceptacion")
        ya_aceptada = bloque["repo"] in set(acceso_confirmado or ())
        if isinstance(aceptacion, dict) and aceptacion.get("url") and not presentes and not ya_aceptada:
            # Brida no acepta la licencia por el usuario. El componente no se planifica hasta que su cuenta tenga
            # acceso; se marca «requiere aceptación» con la URL para abrirla y reintentar.
            c["requiere_aceptacion"] = dict(aceptacion)
            c.pop("entrada_b2", None)
            g["elementos"].append(c)
            g["bloqueos"].append(_bloqueo("requiere_aceptacion_licencia", cid,
                                          f"{bloque['repo']}: acepta la licencia en {aceptacion['url']} y reintenta",
                                          url=aceptacion["url"]))
            g["dependencias"].append({"de": clave, "a": cid, "relacion": "requiere"})
            continue
        g["elementos"].append(c)
        g["dependencias"].append({"de": clave, "a": cid, "relacion": "requiere"})
    if m.get("humo") or origen.get("ayuda"):
        pr = _elemento("prueba", f"prueba:{ident}", verificacion=f"prueba de humo «{m.get('humo') or 'ayuda'}»",
                       reutilizado=instalado and not actualizando)   # el humo se repite al actualizar o instalar
        g["elementos"].append(pr)
        g["dependencias"].append({"de": pr["id"], "a": clave, "relacion": "requiere"})
    return clave


def _anotar_propuesta(el: dict, ident: str, m: dict, prop: dict, g: dict) -> None:
    """Anota en el grafo lo que `motor instalar` propone (versión, bytes, destino y hash) y su entorno de
    dependencias; lo usan tanto una instalación nueva como la actualización de un motor instalado."""
    clave = f"motor:{ident}"
    el.update(version=prop.get("version"), bytes_descarga=int(prop.get("bytes_artefacto") or 0),
              destino=(prop.get("destino") or {}).get("ruta"))
    el["origen"].update(revision=prop.get("commit_esperado") or prop.get("version"),
                        archivo=prop.get("artefacto"), sha256=prop.get("sha256_esperado"))
    dep = prop.get("dependencias") or {}
    if dep:
        ent = _elemento("entorno", f"entorno:{ident}", version=f"python {dep.get('python') or '3.12'}",
                        destino=os.path.join(el["destino"] or "", prop.get("version") or "", ".venv"),
                        bytes_instalados=ESTIMACION_ENTORNO.get((m.get("entorno") or {}).get("framework"),
                                                                ESTIMACION_ENTORNO[None]),
                        estimado=True, verificacion=dep.get("politica"))
        ent["origen"].update(proveedor="pypi",
                             archivo=", ".join(dep.get("requisitos") or [])[:400] or None,
                             sha256=None)
        ent["sdist_permitidos"] = dep.get("sdist_permitidos") or []
        ent["corte"] = dep.get("corte")
        g["elementos"].append(ent)
        g["dependencias"].append({"de": clave, "a": ent["id"], "relacion": "requiere"})


def _planifica_actualizacion(ident: str, el: dict, m: dict, g: dict, *, b9=None) -> bool:
    """¿`autopiloto` actualiza este motor instalado? Solo cuando la propuesta fresca resuelve una estable
    estrictamente posterior a la instalada: nunca la misma versión, nunca una anterior y nunca una previa elegida
    en Beta. Una propuesta que falle o que no ofrezca nada mejor deja el motor reutilizado; no bloquea. La versión
    que la persona decidió usar pese a su veto tampoco se cambia."""
    if motores.activa_autorizada(ident):
        return False
    try:
        from . import instalar_motor
        prop = (b9 or instalar_motor.propuesta)(ident)
    except Exception:   # noqa: BLE001 — consultar la propuesta no puede tumbar el grafo: el motor se reutiliza
        return False
    if prop.get("estado") != "preparado":
        return False
    nueva, instalada = str(prop.get("version") or ""), el.get("version")
    if not instalada or not nueva or nueva == instalada \
            or not motores._version_del_canal(nueva, False) \
            or motores.retrocede_de_previa(instalada, nueva) \
            or motores._clave_version(nueva) <= motores._clave_version(instalada):
        return False
    el["reutilizado"] = False
    _anotar_propuesta(el, ident, m, prop, g)
    return True


def _grafo_modelo(objetivo: dict, g: dict, *, b2=None, b9=None, acceso_confirmado=None) -> None:
    ident = objetivo["id"]
    if ident.startswith(("hf:", "civitai:")):
        from . import app_api
        entrada = {"origen": "hf", "repo": ident[3:]} if ident.startswith("hf:") else \
            {"origen": "civitai", "version": ident[8:]}
        sal = (b2 or app_api.planificar)(entrada)
        clave = f"modelo:{ident}"
        ref = sal.get("referencia") or {}
        hf = ref.get("hf") or {}
        cv = ref.get("civitai") or {}
        archivos = [a for a in sal.get("archivos") or [] if isinstance(a, dict)]
        el = _elemento("modelo", clave, version=hf.get("revision") or cv.get("version_id"),
                       destino=(sal.get("destino") or {}).get("ruta"),
                       bytes_descarga=int((sal.get("destino") or {}).get("bytes_necesarios") or 0),
                       verificacion="huella de cada archivo, comparada con la que publica Hugging Face")
        el["origen"].update(proveedor="hf" if hf.get("repo") else "civitai", repo=hf.get("repo") or cv.get("modelo_id"),
                            revision=hf.get("revision") or cv.get("version_id"),
                            archivo=", ".join(str(a.get("ruta") or a.get("nombre") or "") for a in archivos)[:400] or None,
                            sha256=next((a.get("sha256") for a in archivos if a.get("principal")), None))
        el["archivos"] = sorted(((a.get("ruta") or a.get("nombre")), a.get("sha256"), int(a.get("bytes") or 0))
                                for a in archivos)
        el["entrada_b2"] = entrada
        if hf.get("repo") and hf.get("revision"):
            snap = bibliotecas.snapshot(hf["repo"], hf["revision"])
            el["reutilizado"] = bool(archivos) and all(os.path.isfile(os.path.join(snap, *str(n).split("/")))
                                                      for n, _, _ in el["archivos"])
            if el["reutilizado"]:
                el["bytes_descarga"] = 0
        g["elementos"].append(el)
        if sal.get("estado") != "listo" and not el["reutilizado"]:
            err = sal.get("error") or {}
            codigo = {"sin_motor": "sin_motor", "espacio": "sin_espacio", "requiere_cuenta": "sin_origen_verificado",
                      "no_cabe": "incompatible"}.get(err.get("codigo"), "incompatible")
            g["bloqueos"].append(_bloqueo(codigo, clave, str(err.get("mensaje") or sal.get("estado"))[:200]))
        motor = (sal.get("motor") or {}).get("id")
        if motor and motor in motores.registro():
            cm = _grafo_motor(motor, g, b9=b9, acceso_confirmado=acceso_confirmado)
            g["dependencias"].append({"de": clave, "a": cm, "relacion": "requiere"})
        elif not motor:
            g["bloqueos"].append(_bloqueo("sin_motor", clave, "ningún motor sirve para este modelo"))
        return
    spec = _catalogo().get(ident) or {}
    clave = f"modelo:{ident}"
    ruta = spec.get("ruta")
    presente = bool(ruta) and os.path.exists(os.path.expanduser(str(ruta)))
    el = _elemento("modelo", clave, destino=ruta, reutilizado=presente, verificacion="catálogo del gestor")
    g["elementos"].append(el)
    if not presente:
        g["bloqueos"].append(_bloqueo("incompatible", clave, "el catálogo apunta a una ruta que no existe"))
    motor = motores.resolver(str(spec.get("motor") or ""))
    if motor in motores.registro():
        cm = _grafo_motor(motor, g, b9=b9, acceso_confirmado=acceso_confirmado)
        g["dependencias"].append({"de": clave, "a": cm, "relacion": "requiere"})


def ciclos(dependencias: list[dict]) -> list[list[str]]:
    """Ciclos del grafo (búsqueda en profundidad); un ciclo bloquea el plan."""
    hijos: dict[str, list[str]] = {}
    for d in dependencias:
        hijos.setdefault(d["de"], []).append(d["a"])
    encontrados, estado = [], {}

    def visitar(n, camino):
        estado[n] = 1
        for h in hijos.get(n, []):
            if estado.get(h) == 1:
                encontrados.append(camino[camino.index(h):] + [h] if h in camino else [n, h])
            elif not estado.get(h):
                visitar(h, camino + [h])
        estado[n] = 2
    for n in list(hijos):
        if not estado.get(n):
            visitar(n, [n])
    return encontrados


def grafo(objetivo: dict, *, b2=None, b9=None, acceso_confirmado=None) -> dict:
    g = {"elementos": [], "dependencias": [], "bloqueos": []}
    if objetivo["tipo"] == "modelo":
        _grafo_modelo(objetivo, g, b2=b2, b9=b9, acceso_confirmado=acceso_confirmado)
    else:
        _grafo_motor(objetivo["id"], g, b9=b9, acceso_confirmado=acceso_confirmado)
    for ciclo in ciclos(g["dependencias"]):
        g["bloqueos"].append(_bloqueo("incompatible", ciclo[0], "ciclo de dependencias: " + " → ".join(ciclo)))
    return g


# ── Plan ────────────────────────────────────────────────────────────────────────────────────────────────────────
def _pasos(g: dict) -> list[dict]:
    """Orden: motores (con su entorno y prueba) → componentes y modelo → comprobación final."""
    pasos = []
    for e in g["elementos"]:
        if e["tipo"] == "motor" and not e["reutilizado"]:
            pasos.append({"accion": "instalar_motor", "via": "B9", "elemento": e["id"]})
    for e in g["elementos"]:
        if e["tipo"] in ("componente", "modelo") and not e["reutilizado"] and e.get("entrada_b2"):
            pasos.append({"accion": "descargar", "via": "B8", "elemento": e["id"]})
    pasos.append({"accion": "comprobar", "via": "B25", "elemento": g["elementos"][0]["id"] if g["elementos"] else None})
    for i, p in enumerate(pasos, 1):
        p["orden"] = i
    return pasos


def _canonico(objetivo: dict, g: dict, pasos: list[dict]) -> dict:
    """Lo que ata la huella: el grafo y los pasos (sin capturado, sin plan_id de `planificar` ni
    bytes libres)."""
    elementos = [{k: v for k, v in e.items() if k not in ("entrada_b2",)} for e in g["elementos"]]
    return {"version_contrato": VERSION_CONTRATO, "objetivo": objetivo,
            "elementos": sorted(elementos, key=lambda e: e["id"]),
            "dependencias": sorted(g["dependencias"], key=lambda d: (d["de"], d["a"])),
            "bloqueos": sorted(g["bloqueos"], key=lambda b: (b["codigo"], b["elemento"])), "pasos": pasos}


def huella(canonico: dict) -> str:
    return "sha256:" + hashlib.sha256(json.dumps(canonico, sort_keys=True, ensure_ascii=False,
                                                 separators=(",", ":")).encode()).hexdigest()


def _precondicion_volumen(g: dict) -> dict:
    """La precondición «volumen» del plan, comprobando el destino de CADA elemento pendiente.

    Antes se exigía el volumen a cualquier objetivo y solo se miraban los elementos `motor`/`entorno`; los pesos
    (`modelo`/`componente`) no contaban, así que el plan decía «listo» con el volumen caído y 50 GiB de pesos
    pendientes. Ahora:

    - cada runtime comprueba SU destino (`motores.destino_instalable`: disco del Mac o volumen montado, nunca red);
    - cada peso necesita el volumen de datos montado, porque es donde se escriben descarga e instalación.

    Si el volumen se cae con pesos pendientes, el plan sale bloqueado (falla cerrado).
    """
    pendientes = [e for e in g.get("elementos") or [] if not e.get("reutilizado")]
    fallan, mirados = [], 0
    for e in pendientes:
        destino = str(e.get("destino") or "")
        if not destino:
            continue
        if e.get("tipo") in ("motor", "entorno"):
            mirados += 1
            if not motores.destino_instalable(destino):
                fallan.append(f"{e['id']}: su destino ({destino}) no está disponible")
        else:
            mirados += 1
            if not motores.nvme_montado():
                fallan.append(f"{e['id']}: {aviso_sin_almacen()}")
    if mirados == 0:
        # Sin destinos conocidos (o nada pendiente) manda el volumen, que es donde viven los pesos.
        cumple = motores.nvme_montado()
        fallan = [] if cumple else [aviso_sin_almacen()]
    else:
        cumple = not fallan
    detalle = (f"{nombre_visible('inicio')} y los destinos de los runtimes, disponibles" if cumple
               else "; ".join(fallan)[:300])
    return {"codigo": "volumen", "cumple": cumple, "detalle": detalle}


def _medida_de(destino: str) -> str | None:
    """Carpeta existente donde medir el espacio de `destino`, sin tocar un montaje que no responde.

    Sube al ancestro que ya existe: la carpeta del motor puede no existir todavía y `disk_usage` de una ruta
    inexistente no responde. Con un tramo inaccesible devuelve ``None``: no se mide un disco que no contesta.
    """
    from . import almacenamiento_config as ac

    candidato = destino
    while candidato and candidato != "/":
        estado, real = ac.estado_ruta(candidato)
        if estado == ac.INACCESIBLE:
            return None
        if estado == ac.EXISTE:
            return real or candidato
        candidato = os.path.dirname(candidato) or "/"
    return None


def _discos_de_medida(g: dict) -> list[dict]:
    """Agrupa lo pendiente por el DISCO donde se escribe, con lo que pide y lo que hay libre en él.

    Antes se medía un solo disco (el del primer motor) y se comparaba con la descarga de todos los pendientes: el
    plan podía decir «cabe» o «no cabe» mirando el disco equivocado. Ahora cada destino aporta al grupo de su disco
    y cada grupo compara sus bytes con su espacio libre. `disco` es ``None`` cuando no hay dónde medir (volumen de
    datos caído, montaje colgado o carpeta inexistente sin ancestro): ese grupo no cumple.
    """
    grupos: dict[str | None, dict] = {}
    for e in g.get("elementos") or []:
        if e["reutilizado"]:
            continue
        destino = str(e.get("destino") or "")
        if e.get("tipo") == "prueba" and not destino \
                and not int(e.get("bytes_descarga") or 0) and not int(e.get("bytes_instalados") or 0):
            # El humo no descarga ni escribe pesos: sin bytes ni destino no pide espacio a ningún disco.
            continue
        if e.get("tipo") in ("motor", "entorno"):
            disco = _medida_de(destino) if destino else None
        else:
            # Los pesos se escriben en el volumen de datos: sin él no hay disco que medir (el plan ya sale bloqueado).
            disco = _medida_de(destino or rutas.NVME) if motores.nvme_montado() else None
        grupo = grupos.setdefault(disco, {"disco": disco, "descarga": 0, "instalacion": 0, "temporales": 0,
                                          "elementos": []})
        grupo["descarga"] += int(e.get("bytes_descarga") or 0)
        grupo["instalacion"] += int(e.get("bytes_instalados") or 0)
        grupo["temporales"] = max(grupo["temporales"], int(e.get("bytes_descarga") or 0))
        grupo["elementos"].append(e["id"])
    salida = []
    for grupo in grupos.values():
        disco = grupo["disco"]
        grupo["reserva"] = int(grupo["descarga"] * 0.1) + RESERVA_FIJA
        grupo["necesita"] = grupo["descarga"] + grupo["instalacion"] + grupo["reserva"]
        libre = None
        if disco and os.path.isdir(disco):
            try:
                libre = shutil.disk_usage(disco).free
            except OSError:
                libre = None   # el disco dejó de contestar entre la sonda y la medida: no se afirma nada
        grupo["libre"] = libre
        grupo["cumple"] = libre is not None and libre >= grupo["necesita"]
        salida.append(grupo)
    return salida


def _bytes_y_precondiciones(g: dict) -> tuple[dict, list[dict]]:
    pendientes = [e for e in g["elementos"] if not e["reutilizado"]]
    descarga = sum(int(e["bytes_descarga"] or 0) for e in pendientes)
    instalacion = sum(int(e["bytes_instalados"] or 0) for e in pendientes)
    temporales = max([int(e["bytes_descarga"] or 0) for e in pendientes] or [0])
    discos = _discos_de_medida(g)
    if not discos:
        # Nada pendiente con destino: se informa del volumen, que es donde vivirían los pesos (y de donde se bloquea).
        medida = _medida_de(rutas.NVME) if motores.nvme_montado() else None
        libre = None
        if medida and os.path.isdir(medida):
            try:
                libre = shutil.disk_usage(medida).free
            except OSError:
                libre = None
        discos = [{"disco": medida, "libre": libre, "necesita": int(descarga * 0.1) + RESERVA_FIJA,
                   "descarga": descarga, "instalacion": instalacion, "temporales": temporales, "elementos": [],
                   "reserva": int(descarga * 0.1) + RESERVA_FIJA,
                   "cumple": libre is not None and libre >= int(descarga * 0.1) + RESERVA_FIJA}]
    medidos = [d["libre"] for d in discos if d["libre"] is not None]
    libres = min(medidos) if medidos else 0   # el disco más apretado es el que puede bloquear el plan
    reserva = int(descarga * 0.1) + RESERVA_FIJA
    bytes_ = {"descarga": descarga, "instalacion": instalacion, "temporales_maximos": temporales, "libres": libres,
              "reserva": reserva, "estimados": any(e["estimado"] for e in pendientes)}
    fallan = [d for d in discos if not d["cumple"]]
    if not fallan:
        detalle = (f"hacen falta {cantidades.disco(descarga + instalacion + reserva)} con la reserva; "
                   f"hay {cantidades.disco(libres)} libres en {len(discos) or 1} destino(s)")
    elif any(d["disco"] is None for d in fallan):
        detalle = "no se puede medir el espacio de " + ", ".join(sorted(
            {e for d in fallan if d["disco"] is None for e in d["elementos"]}))[:260]
    else:
        peor = min(fallan, key=lambda d: d["libre"] if d["libre"] is not None else 0)
        detalle = (f"hacen falta {cantidades.disco(peor['necesita'])} con la reserva en {peor['disco']}; "
                   f"hay {cantidades.disco(peor['libre'])} libres")
    pre = [_precondicion_volumen(g),
           {"codigo": "espacio", "cumple": not fallan, "detalle": detalle}]
    return bytes_, pre


def _efectos(g: dict) -> list[str]:
    res = []
    for e in g["elementos"]:
        if e["reutilizado"]:
            continue
        if e["tipo"] == "motor":
            nombre = (motores.registro().get(e["id"][6:]) or {}).get("nombre") or e["id"][6:]
            que = f"{nombre} {e['version']}" if e["version"] else nombre
            res.append(f"Instala {que}. La versión que ya tienes se conserva.")
        elif e["tipo"] in ("componente", "modelo") and e["origen"]["repo"]:   # sin origen no se puede descargar nada
            res.append(f"Descarga {e['origen']['repo']} ({cantidades.disco(e['bytes_descarga'])}). No borra nada.")
    return res


def _salida_plan(estado: str, **campos) -> dict:
    base = {"version_contrato": VERSION_CONTRATO, "estado": estado, "plan_id": None, "huella": None,
            "capturado": _ahora(), "objetivo": None, "accion": "preparar", "elementos": [], "dependencias": [],
            "pasos": [], "pendientes": [], "sin_cambios": None, "bytes": None, "efectos": [], "precondiciones": [], "bloqueos": [], "reversible": True,
            "requiere_confirmacion": False, "error": None}
    base.update(campos)
    return base


def plan(datos, *, b2=None, b9=None, accion: str = "preparar", acceso_confirmado=None) -> dict:
    try:
        objetivo = objetivo_de(datos)
        if objetivo["tipo"] == "migracion":
            from . import migracion
            return migracion.plan(datos, objetivo)
        if datos.get("accion", accion) != accion or set(datos) - {"version_contrato", "objetivo", "accion", "causa_id"}:
            raise ErrorEntrada("entrada", "accion: preparar; campos: version_contrato, objetivo, accion")
    except ErrorEntrada as e:
        return _salida_plan("error", error={"codigo": e.codigo, "mensaje": e.mensaje})
    g = grafo(objetivo, b2=b2, b9=b9, acceso_confirmado=acceso_confirmado)
    pasos = _pasos(g)
    canon = _canonico(objetivo, g, pasos)
    bytes_, pre = _bytes_y_precondiciones(g)
    pendientes = [{"id": e["id"], "bytes": int(e["bytes_descarga"] or 0)} for e in g["elementos"]
                  if not e["reutilizado"] and e["tipo"] != "prueba"]
    completo = all(p["accion"] == "comprobar" for p in pasos)
    bloqueos = list(g["bloqueos"])
    # El volumen se exige por el destino real: solo bloquea si lo que se instala vive dentro de él.
    for p in pre:
        if not p["cumple"] and p["codigo"] in ("volumen", "espacio"):
            bloqueos.append(_bloqueo("volumen_no_montado" if p["codigo"] == "volumen" else "sin_espacio",
                                     objetivo["id"], p["detalle"]))
    estado = "bloqueado" if bloqueos else "listo"
    h = huella(canon)
    plan_id = uuid.uuid4().hex[:16]
    sal = _salida_plan(estado, plan_id=plan_id, huella=h, objetivo=objetivo, accion=accion,
                       elementos=[{k: v for k, v in e.items() if k != "entrada_b2"} for e in g["elementos"]],
                       dependencias=g["dependencias"], pasos=pasos, pendientes=pendientes, bytes=bytes_, efectos=_efectos(g),
                       sin_cambios=None if bloqueos or not completo else f"a «{objetivo['id']}» no le falta nada",
                       precondiciones=pre, bloqueos=bloqueos,
                       requiere_confirmacion=estado == "listo" and not completo,
                       error={"codigo": bloqueos[0]["codigo"], "mensaje": bloqueos[0]["detalle"]} if bloqueos else None)
    util.guardar_json(_dir("planes", f"{plan_id}.json"),
                      {"plan": sal, "canonico": canon, "entradas_b2": {e["id"]: e["entrada_b2"] for e in g["elementos"]
                                                                        if e.get("entrada_b2")},
                       "expira": time.time() + VIGENCIA_PLAN_S, "firma_barata": _firma_barata(objetivo)}, 0o600)
    return sal


def reintentar(datos, *, b2=None, b9=None, acceso=None) -> dict:
    """«Reintentar» tras aceptar una licencia. Vuelve a comprobar el acceso del token del usuario y, solo si ya lo
    tiene, planifica el motor sin el bloqueo de aceptación; si sigue pendiente, devuelve el plan bloqueado con la
    URL para abrirla. Brida nunca acepta la licencia por el usuario."""
    try:
        objetivo = objetivo_de(datos)
    except ErrorEntrada as e:
        return _salida_plan("error", error={"codigo": e.codigo, "mensaje": e.mensaje})
    if objetivo["tipo"] not in ("motor", "runtime_dedicado"):
        return plan(datos, b2=b2, b9=b9)
    from . import credenciales, descargas
    token = credenciales.leer("hf")
    confirmados = set()
    for bloque in motores.componentes(motores.registro().get(objetivo["id"]) or {}):
        aceptacion = bloque.get("requiere_aceptacion")
        if not (isinstance(aceptacion, dict) and aceptacion.get("url")):
            continue
        pendiente = (acceso or descargas._aceptacion_pendiente)(bloque, token)
        if pendiente is None:
            confirmados.add(bloque["repo"])
            continue
        cid = f"componente:{bloque['repo']}@{str(bloque.get('commit') or '')[:8]}"
        detalle = f"{bloque['repo']}: acepta la licencia en {pendiente['url']} y reintenta"
        return _salida_plan("bloqueado", objetivo=objetivo,
                            bloqueos=[_bloqueo("requiere_aceptacion_licencia", cid, detalle,
                                               url=pendiente["url"])],
                            error={"codigo": "requiere_aceptacion_licencia", "mensaje": detalle})
    return plan(datos, b2=b2, b9=b9, acceso_confirmado=confirmados)


# ── Diagnóstico ─────────────────────────────────────────────────────────────────────────────────────────────────
def _evidencia(fuente: str, esperado, observado, fecha: str | None = None) -> dict:
    return {"fuente": fuente, "esperado": esperado, "observado": observado, "fecha": fecha}


def _salida_diag(estado: str, objetivo, causa=None, evidencias=None, afectados=None, reparable=False,
                 requiere_red=False, error=None) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": estado, "capturado": _ahora(), "objetivo": objetivo,
            "causa": causa, "evidencias": evidencias or [], "afectados": afectados or [], "reparable": reparable,
            "requiere_red": requiere_red, "error": error,
            "integridad": None}   # aditivo: solo los modelos de chat lo rellenan


def _diag_migracion(objetivo: dict, ev: list) -> dict:
    """La migración de runtimes: correcta si sus motores ya están en el almacenamiento de datos; si no, cuáles faltan. Nunca se repara
    con `reparar`: se migra con su plan (con ensayo y confirmación)."""
    from . import migracion
    ub = migracion.estado_ubicaciones()
    idents = migracion.motores_de()
    for i in idents:
        ev.append(_evidencia("ubicacion", f"{i} en el almacenamiento de datos", "el almacenamiento de datos" if ub.get(i) == "nvme" else "el Mac"))
    if migracion.en_curso():
        return _salida_diag("bloqueado", objetivo, {"codigo": "en_curso", "resumen": "la migración está en curso"},
                            ev, idents)
    quedan = [i for i in idents if ub.get(i) != "nvme"]
    if not quedan:
        return _salida_diag("correcto", objetivo, None, ev, idents)
    return _salida_diag("faltante", objetivo, {"codigo": "migracion_pendiente",
                                               "resumen": f"siguen en el Mac: {', '.join(quedan)}; se migran con su plan"},
                        ev, quedan)


def _diag_motor(ident: str, ev: list, salud=None) -> tuple[str, dict | None, bool]:
    m = motores.registro().get(ident) or {}
    estado, detalle = estado_origen(ident)
    if estado == "servicio_externo":
        from . import estado_sistema
        version, est = estado_sistema.estado_servicio(ident, m, pedir=salud)
        ev.append(_evidencia("servicio", "instalado y, si tiene salud, activo", est))
        if est == "no instalado":
            return "faltante", {"codigo": "servicio_externo", "resumen": "servicio externo no instalado: " + detalle}, False
        return "correcto", None, False
    binario = motores.binario(ident)
    ev.append(_evidencia("registro", m.get("gestion"), estado))
    if not binario:
        ev.append(_evidencia("binario", m.get("binario") or m.get("principal"), "ausente"))
        if estado == "fijable":
            return "faltante", {"codigo": "faltante", "resumen": "no está instalado; Brida puede instalarlo"}, True
        codigo = {"descartado": "incompatible", "desinstalado": "motor_desinstalado"}.get(estado, "sin_origen_verificado")
        return "bloqueado", {"codigo": codigo, "resumen": detalle}, False
    ev.append(_evidencia("binario", "presente", binario))
    if m.get("principal") and m.get("gestion") == "registro":
        principal = os.path.join(motores.carpeta(ident), "actual", m["principal"])
        if not os.path.isfile(principal):
            ev.append(_evidencia("principal", m["principal"], "ausente"))
            return "roto", {"codigo": "roto", "resumen": "el entorno está incompleto (falta su archivo principal)"}, True
    version = motores.version_instalada(ident)
    ev.append(_evidencia("version", "la instalada por el registro", version))
    if m.get("gestion") == "registro" and not motores.destino_runtime_disponible(ident):
        return "bloqueado", {"codigo": "volumen_no_montado", "resumen": aviso_sin_almacen()}, False
    faltan = []
    exige_aceptacion = []
    for bloque in motores.componentes(m):
        snap = bibliotecas.snapshot(bloque["repo"], bloque["commit"])
        for a in bloque["archivos"]:
            if not os.path.isfile(os.path.join(snap, *a["ruta"].split("/"))):
                faltan.append(f"{bloque['repo']}/{a['ruta']}")
        aceptacion = bloque.get("requiere_aceptacion")
        if isinstance(aceptacion, dict) and aceptacion.get("url") and any(
                not os.path.isfile(os.path.join(snap, *a["ruta"].split("/"))) for a in bloque["archivos"]):
            exige_aceptacion.append((bloque["repo"], aceptacion["url"]))
    if motores.componentes(m):
        ev.append(_evidencia("componentes", "todos los pesos de su lista cerrada", "faltan: " + ", ".join(faltan[:6])
                             if faltan else "todos presentes"))
    pin = _pines_conocidos(ident, m)
    if pin is not None:
        return "roto", {"codigo": pin["codigo"], "resumen": pin["detalle"]}, False
    if exige_aceptacion:
        repo, url = exige_aceptacion[0]
        return "bloqueado", {"codigo": "requiere_aceptacion_licencia",
                             "resumen": f"{repo}: acepta la licencia en {url} y reintenta", "url": url}, False
    if faltan:
        return "faltante", {"codigo": "componente_faltante", "resumen": f"faltan {len(faltan)} pesos de su lista cerrada"}, True
    return "correcto", None, False


def diagnosticar(datos, *, salud=None) -> dict:
    """Local e idempotente: sin red (salvo la salud en loopback de un servicio registrado), sin escribir, sin arrancar
    motores ni cargar modelos."""
    try:
        objetivo = objetivo_de(datos)
    except ErrorEntrada as e:
        return _salida_diag("desconocido", None, error={"codigo": e.codigo, "mensaje": e.mensaje})
    ev: list = []
    montado = motores.nvme_montado()
    ev.append(_evidencia("volumen", "disco de los modelos conectado", "conectado" if montado else "sin conectar"))
    if objetivo["tipo"] == "migracion":   # E2E: antes caía en el diagnóstico de motor
        return _diag_migracion(objetivo, ev)
    if objetivo["tipo"] != "modelo":
        estado, causa, reparable = _diag_motor(objetivo["id"], ev, salud=salud)
        return _salida_diag(estado, objetivo, causa, ev, [objetivo["id"]], reparable, requiere_red=reparable)
    ident = objetivo["id"]
    if ident.startswith(("hf:", "civitai:")):
        return _salida_diag("faltante", objetivo, {"codigo": "faltante", "resumen": "modelo nuevo: hace falta un plan"},
                            ev, [ident], True, requiere_red=True)
    spec = _catalogo().get(ident) or {}
    ruta = os.path.expanduser(str(spec.get("ruta") or ""))
    if not montado and ruta.startswith(rutas.NVME):
        return _salida_diag("bloqueado", objetivo, {"codigo": "volumen_no_montado", "resumen": aviso_sin_almacen()},
                            ev, [ident])
    ev.append(_evidencia("archivo", spec.get("ruta"), "presente" if ruta and os.path.exists(ruta) else "ausente"))
    if not ruta or not os.path.exists(ruta):
        return _salida_diag("faltante", objetivo, {"codigo": "faltante", "resumen": "el archivo del modelo no está"},
                            ev, [ident], True, requiere_red=True)
    motor = motores.resolver(str(spec.get("motor") or ""))
    if motor in motores.registro():
        estado, causa, reparable = _diag_motor(motor, ev, salud=salud)
        if estado != "correcto":
            return _salida_diag(estado, objetivo, causa, ev, [ident, motor], reparable, requiere_red=reparable)
    # Integridad: solo con un sha256 ya calculado (nunca se lee un modelo entero para diagnosticar). Sin dato, el
    # modelo está «correcto, integridad sin verificar», y verificar es una acción opcional que solo se hace con el
    # modelo ocioso.
    integ = integridad(ident, ruta)
    ev.append(_evidencia("integridad", "huella calculada antes",
                         "sin dato en caché" if not integ["verificada"] else
                         ("coincide" if integ["ok"] else "NO coincide") + f" ({integ['fecha']})", integ.get("fecha")))
    if integ["verificada"] and integ["ok"] is False:
        sal = _salida_diag("roto", objetivo, {"codigo": "integridad_rota",
                                              "resumen": "la huella de algún archivo no coincide con la esperada"},
                           ev, [ident], True, requiere_red=True)
    else:
        sal = _salida_diag("correcto", objetivo, None, ev, [ident])
    sal["integridad"] = integ
    return sal


# ── Integridad de los modelos de chat (verificación opcional, con el modelo ocioso) ───────────────────────────
EXT_PESOS = (".safetensors", ".gguf", ".bin", ".npz", ".npy", ".pt", ".pth")
VIGENCIA_A_MEDIAS_S = 24 * 3600


def _archivos_modelo(ruta: str) -> list[str]:
    """Los archivos de pesos del modelo (un GGUF suelto o los de su carpeta), sin salir de ella."""
    if os.path.isfile(ruta):
        return [ruta]
    sal = []
    for raiz, dirs, nombres in os.walk(ruta):
        for n in sorted(nombres):
            if n.lower().endswith(EXT_PESOS):
                sal.append(os.path.join(raiz, n))
    return sorted(sal)[:500]


def _firma_archivos(archivos: list[str]) -> list:
    out = []
    for a in archivos:
        try:
            st = os.stat(a)
        except OSError:
            continue
        out.append([a, st.st_size, int(st.st_mtime)])
    return out


def _esperado(archivo: str) -> str | None:
    """El sha256 que publica Hugging Face para ese archivo, si viene de su caché."""
    from . import cache_hf
    return cache_hf.sha256_de(archivo)


class EnUso(RuntimeError):
    """El modelo está cargado o trabajando: su comprobación espera, no ha fallado."""


def _del_estudio() -> dict:
    """Los modelos y las piezas que usa el Estudio, con la ruta de sus archivos: no tienen servicio ni están en el catálogo."""
    from . import autoaprovision_catalogo, bibliotecas, generar
    nombres = {c["fuente"]["repo"]: c["nombre"] for c in autoaprovision_catalogo.cargar()["candidatos"]}
    salida = {}
    for r in generar.en_disco():   # también los estropeados: son los que hay que poder comprobar y reparar
        repo = r["id"][3:].split("@", 1)[0] if r["id"].startswith("hf:") else r.get("repo")
        ruta = r.get("ruta_real") or bibliotecas.snapshot(repo, r["revision"])
        salida[r["id"]] = {"nombre": nombres.get(repo) or r["nombre"], "ruta": ruta, "motor_estudio": r["motor"]}
    return salida


def catalogo_pesos() -> dict:
    """Todo lo que Brida carga desde un archivo de pesos: los modelos del catálogo y los del Estudio."""
    try:
        estudio = _del_estudio()
    except (OSError, ValueError, KeyError, rutas.VolumenCaido):
        estudio = {}
    return {**estudio, **_catalogo()}


def _uso_en_el_estudio(motor: str) -> str | None:
    from . import generar
    return "el Estudio lo está usando" if generar.motor_ocupado(motor) else None


def en_uso(ident: str) -> str | None:
    """Motivo por el que el modelo está en uso (cargado, respondiendo o con usuarios), o None."""
    import subprocess
    if ident not in _catalogo() and (motor := (_del_estudio().get(ident) or {}).get("motor_estudio")):
        return _uso_en_el_estudio(motor)
    try:
        e = json.loads(subprocess.run([rutas.orden_propia("modelos-control"), "estado"],
                                      capture_output=True, text=True, timeout=30).stdout)
    except Exception as error:   # noqa: BLE001 — sin estado no se arriesga
        return f"no se pudo leer el estado de los modelos ({type(error).__name__})"
    m = next((x for x in e.get("modelos", []) if x.get("id") == ident), None)
    if m and (m.get("activo") or m.get("trabajando") or m.get("usuarios")):
        return "el modelo está cargado o en uso"
    return None


def integridad(ident: str, ruta: str) -> dict:
    """Lo que dice la caché de integridad, solo si los archivos no cambiaron desde que se calculó."""
    archivos = _archivos_modelo(ruta) if ruta and os.path.exists(ruta) else []
    ficha = _ficha_vigente(ident, ruta, archivos)
    vigente = ficha is not None
    return {"verificada": vigente, "ok": ficha.get("ok") if vigente else None,
            "fecha": ficha.get("fecha") if vigente else None, "archivos": len(archivos),
            "con_referencia": ficha.get("con_referencia") if vigente else None,
            "accion": None if vigente else {"id": "verificar_hash", "cuando": "ocioso", "opcional": True,
                                             "motivo": "calcula la huella de sus archivos y la compara con la de Hugging Face; "
                                                       "solo con el modelo sin cargar ni en uso"}}


def _relativa(ruta: str, archivo: str) -> str:
    return os.path.basename(archivo) if archivo == ruta else os.path.relpath(archivo, ruta)


def _llamados(ruta: str, archivos: list[str], nombre: str) -> list[str]:
    exactos = [a for a in archivos if _relativa(ruta, a) == nombre]
    return exactos or [a for a in archivos if os.path.basename(a) == nombre]   # fichas que solo guardaban el nombre


def _ficha_vigente(ident: str, ruta: str, archivos: list[str]) -> dict | None:
    """La última comprobación, si desde entonces no ha cambiado ningún archivo. `distintos` se decide aquí, con el sha256 que
    se calculó y el que se espera. Una ficha sin los calculados no prueba nada de un archivo del almacén común (su nombre no
    es un sha256): sin otro sitio donde conste el calculado, ese archivo queda sin verificar."""
    from . import cache_hf, trabajos
    ficha = (util.leer_json(_dir("integridad.json"), {}) or {}).get(ident)
    firma = _firma_archivos(archivos)
    if not isinstance(ficha, dict) or not firma or ficha.get("firma") != firma:
        return None
    if ficha.get("ok") is not False:
        return ficha
    huellas, anotados, distintos = ficha.get("huellas") or {}, ficha.get("distintos") or [], []
    sin_saber = "huellas" not in ficha and len(anotados) >= 20   # esas fichas solo guardaban los veinte primeros
    for archivo in dict.fromkeys(a for d in anotados for a in _llamados(ruta, archivos, d)):
        relativa, blob = _relativa(ruta, archivo), cache_hf.blob_de(archivo)
        if relativa in huellas:
            distinto = not blob or huellas[relativa] != blob.sha256
        elif blob and blob.comun:
            calculado = trabajos._sha_en_cache(blob.real, calcular=False)
            sin_saber = sin_saber or calculado is None
            distinto = calculado is not None and calculado != blob.sha256
        else:
            distinto = True
        if distinto:
            distintos.append(relativa)
    if sin_saber and not distintos:
        return None
    return {**ficha, "ok": not distintos, "distintos": distintos}


def archivos_danados(ident: str, ruta: str) -> list[str]:
    """Los archivos que no coincidían en la última comprobación, si desde entonces no ha cambiado ninguno."""
    archivos = _archivos_modelo(ruta) if ruta and os.path.exists(ruta) else []
    ficha = _ficha_vigente(ident, ruta, archivos) or {}
    danados = set(ficha.get("distintos") or [])
    return [a for a in archivos if _relativa(ruta, a) in danados]


def ruta_modelo(ident: str) -> str:
    if ficha := _catalogo().get(ident):
        return os.path.expanduser(str(ficha.get("ruta") or ""))
    # La de uno del Estudio se guarda al comprobarlo: buscarla recorre el disco entero.
    guardada = ((util.leer_json(_dir("integridad.json"), {}) or {}).get(ident) or {}).get("ruta")
    if guardada and (rutas.volumen_caido(guardada) or os.path.exists(guardada)):
        return guardada
    return os.path.expanduser(str((catalogo_pesos().get(ident) or {}).get("ruta") or ""))


def modelos_danados() -> dict[str, list[str]]:
    """Los modelos del catálogo y del Estudio con archivos que no coincidían en su última comprobación, y cuáles son."""
    salida = {}
    for ident, ficha in (util.leer_json(_dir("integridad.json"), {}) or {}).items():
        ruta = ruta_modelo(ident) if isinstance(ficha, dict) and ficha.get("ok") is False else ""
        if ruta and not rutas.volumen_caido(ruta) and (danados := archivos_danados(ident, ruta)):
            salida[ident] = danados
    return salida


def anotar_reparado(ident: str, ruta: str, reparados: list[str]) -> None:
    """Quita esos archivos de los dañados: su contenido nuevo ya se comprobó entero. Si otro archivo ha cambiado mientras
    tanto no se anota nada y el modelo queda «sin verificar»."""
    cache = util.leer_json(_dir("integridad.json"), {}) or {}
    ficha = cache.get(ident) or {}
    firma = _firma_archivos(_archivos_modelo(ruta))
    if not ficha or [f for f in firma if f[0] not in reparados] != [f for f in ficha.get("firma") or [] if f[0] not in reparados]:
        return
    nombres = {n for a in reparados for n in (_relativa(ruta, a), os.path.basename(a))}
    quedan = [d for d in ficha.get("distintos") or [] if d not in nombres]
    cache[ident] = {**ficha, "fecha": _ahora(), "firma": firma, "distintos": quedan, "ok": not quedan}
    util.guardar_json(_dir("integridad.json"), cache, 0o600)


def verificar_integridad(ident: str, ruta: str, cancelado=lambda: False) -> dict:
    """Calcula el sha256 de cada peso y lo compara con el esperado (el blob LFS de HF, si lo hay). Nunca con el
    modelo en uso: lo comprueba antes y entre archivos. Un archivo que el disco no puede leer cuenta como dañado, salvo
    que lo que falle sea el disco entero. Si acaba en error, guarda la hora y lo que ya se sabía de esos archivos, y el
    modelo deja de ser sospechoso: repetirla enseguida daría lo mismo, así que espera a su turno normal."""
    try:
        return _comprobar_archivos(ident, ruta, cancelado)
    except (_Cancelado, rutas.VolumenCaido):   # no son un fallo del modelo, y sin el disco no se escribe nada
        raise
    except Exception as e:
        cache = util.leer_json(_dir("integridad.json"), {}) or {}
        cache[ident] = {**(cache.get(ident) or {}), "fallida": _ahora()}
        util.guardar_json(_dir("integridad.json"), cache, 0o600)
        if not isinstance(e, EnUso):
            descartar_sospecha(ident)
        raise


def comprobaciones_fallidas() -> dict[str, str]:
    """Los modelos cuya última comprobación acabó en error, con su fecha."""
    fichas = (util.leer_json(_dir("integridad.json"), {}) or {}).items()
    return {ident: ficha["fallida"] for ident, ficha in fichas if isinstance(ficha, dict) and ficha.get("fallida")}


def _comprobar_archivos(ident: str, ruta: str, cancelado) -> dict:
    import errno
    import hashlib
    if not ruta or not os.path.exists(ruta):
        if ruta:
            rutas.exigir_volumen(ruta)
        raise RuntimeError("el archivo del modelo no está")
    archivos = _archivos_modelo(ruta)
    firma = _firma_archivos(archivos)
    # Se pregunta antes de cada archivo: el inventario del Estudio, que recorre el disco, se mira una vez.
    del_estudio = None if ident in _catalogo() else (_del_estudio().get(ident) or {}).get("motor_estudio")
    resultado = {"ok": True, "con_referencia": 0, "sin_referencia": 0, "distintos": []}
    huellas = {}
    a_medias = _dir("integridad-a-medias.json")
    previo = util.leer_json(a_medias, {}) or {}
    hechos = previo.get("coinciden") or [] if previo.get("id") == ident and previo.get("firma") == firma \
        and util.reciente(previo.get("ts"), VIGENCIA_A_MEDIAS_S) else []
    for a in archivos:
        if a in hechos:
            resultado["con_referencia"] += 1
            continue
        if motivo := _uso_en_el_estudio(del_estudio) if del_estudio else en_uso(ident):
            raise EnUso(f"{motivo}: se verificará cuando esté ocioso")
        h = hashlib.sha256()
        legible = True
        try:
            with open(a, "rb") as f:
                while bloque := f.read(16 * 1024 * 1024):
                    h.update(bloque)
                    if cancelado():
                        raise _Cancelado()
        except OSError as e:
            rutas.exigir_volumen(a)
            if e.errno not in (errno.EIO, errno.ENOENT):
                raise
            legible = False
        esperado = _esperado(a)
        if esperado:
            resultado["con_referencia"] += 1
            if not legible or h.hexdigest() != esperado:
                resultado["ok"] = False
                resultado["distintos"].append(_relativa(ruta, a))
                huellas[_relativa(ruta, a)] = h.hexdigest() if legible else None
            else:   # si se interrumpe, la siguiente comprobación sigue por el archivo que toque
                hechos = [*hechos, a]
                util.guardar_json(a_medias, {"id": ident, "firma": firma, "coinciden": hechos, "ts": time.time()}, 0o600)
        elif not legible:
            raise RuntimeError(f"el disco no puede leer {os.path.basename(a)} y no hay huella con la que repararlo")
        else:
            resultado["sin_referencia"] += 1
    cache = util.leer_json(_dir("integridad.json"), {}) or {}
    cache[ident] = {"fecha": _ahora(), "ok": resultado["ok"], "firma": firma, "ruta": ruta,
                    "con_referencia": resultado["con_referencia"], "distintos": resultado["distintos"], "huellas": huellas}
    util.guardar_json(_dir("integridad.json"), cache, 0o600)
    descartar_sospecha(ident)
    return resultado


def sospechosos() -> dict[str, float]:
    """Los modelos que no cargaron por un archivo ilegible y siguen sin comprobar, con la hora de su último intento."""
    return util.leer_json(_dir("integridad-dudosos.json"), {}) or {}


def sospechar(ident: str, intento: float = 0.0) -> None:
    """Pide comprobar los archivos de ese modelo cuanto antes, desde el primero."""
    util.guardar_json(_dir("integridad-dudosos.json"), {**sospechosos(), ident: intento}, 0o600)
    if not intento:
        util.guardar_json(_dir("integridad-a-medias.json"), {}, 0o600)


def pedir_comprobacion(nombre: str, modelos: dict[str, str]) -> None:
    """Algo ha fallado al leer los archivos de un modelo: se comprueban y después se le dice a la persona qué había.
    `modelos`: `{id: ruta}` del modelo y de sus piezas, que pudo ser cualquiera."""
    util.guardar_json(_dir("integridad-pedidas.json"), {**comprobaciones_pedidas(), next(iter(modelos)): {
        "nombre": nombre, "modelos": modelos, "ts": time.time()}}, 0o600)
    for ident in modelos:
        sospechar(ident)


def comprobaciones_pedidas() -> dict[str, dict]:
    return util.leer_json(_dir("integridad-pedidas.json"), {}) or {}


def olvidar_comprobacion(ident: str) -> None:
    util.guardar_json(_dir("integridad-pedidas.json"), {k: v for k, v in comprobaciones_pedidas().items() if k != ident}, 0o600)


def descartar_sospecha(ident: str) -> None:
    if ident in (dudosos := sospechosos()):
        util.guardar_json(_dir("integridad-dudosos.json"), {k: v for k, v in dudosos.items() if k != ident}, 0o600)


# ── Reparar, estado y registros ─────────────────────────────────────────────────────────────────────────────────
REPARACIONES = {"faltante": "preparar", "roto": "reinstalar", "componente_faltante": "preparar",
                "integridad_sin_verificar": "verificar_hash", "integridad_rota": "reparar_archivos"}


def reparar(datos, *, b2=None, b9=None, salud=None) -> dict:
    """Convierte la causa de un diagnóstico en un plan tipado (no ejecuta). Solo las reparaciones registradas."""
    if not isinstance(datos, dict) or set(datos) - {"version_contrato", "objetivo", "causa_id"}:
        return _salida_plan("error", accion="reparar", error={"codigo": "entrada",
                                                             "mensaje": "campos: version_contrato, objetivo, causa_id"})
    diag = diagnosticar({k: datos.get(k) for k in ("version_contrato", "objetivo")}, salud=salud)
    if diag.get("error"):
        return _salida_plan("error", accion="reparar", error=diag["error"])
    causa = (diag.get("causa") or {}).get("codigo")
    if datos.get("causa_id") == "integridad_sin_verificar" and (diag.get("integridad") or {}).get("accion"):
        causa = "integridad_sin_verificar"   # la acción opcional de un modelo «correcto, integridad sin verificar»
        if motivo := en_uso(diag["objetivo"]["id"]):
            return _salida_plan("bloqueado", accion="reparar", objetivo=diag["objetivo"],
                                error={"codigo": "en_uso", "mensaje": f"{motivo}: se verifica cuando esté ocioso"})
    if not causa or datos.get("causa_id") != causa:
        return _salida_plan("obsoleto", accion="reparar", objetivo=diag["objetivo"],
                            error={"codigo": "obsoleto", "mensaje": "esa causa ya no es la del diagnóstico actual"})
    tipo = REPARACIONES.get(causa)
    if not tipo:
        return _salida_plan("bloqueado", accion="reparar", objetivo=diag["objetivo"],
                            error={"codigo": (causa if causa in CAUSAS else "incompatible"),
                                   "mensaje": "No hay una reparación automática disponible para esta causa"})
    if tipo in ("verificar_hash", "reparar_archivos"):
        ident = diag["objetivo"]["id"]
        nombres = []
        efectos = ["calcula la huella del archivo registrado; no modifica ningún archivo"]
        if tipo == "reparar_archivos":
            ruta = ruta_modelo(ident)
            nombres = [_relativa(ruta, a) for a in archivos_danados(ident, ruta)]
            efectos = [f"vuelve a bajar {', '.join(nombres[:5])}, comprueba su huella y solo entonces sustituye al dañado"]
        sal = _salida_plan("listo", accion="reparar", objetivo=diag["objetivo"],
                           pasos=[{"orden": 1, "accion": tipo, "via": "B25", "elemento": ident}],
                           pendientes=[{"id": n, "bytes": None} for n in nombres], efectos=efectos,
                           requiere_confirmacion=True)
        canon = {"objetivo": diag["objetivo"], "pasos": sal["pasos"], "accion": "reparar"}
        sal["plan_id"], sal["huella"] = uuid.uuid4().hex[:16], huella(canon)
        util.guardar_json(_dir("planes", f"{sal['plan_id']}.json"), {"plan": sal, "canonico": canon, "entradas_b2": {},
                                                                     "expira": time.time() + VIGENCIA_PLAN_S,
                                                                     "firma_barata": _firma_barata(diag["objetivo"])},
                          0o600)
        return sal
    return plan({"version_contrato": VERSION_CONTRATO, "objetivo": datos["objetivo"]}, b2=b2, b9=b9, accion="preparar")


_REDACTAR = re.compile(r"(hf_[A-Za-z0-9]{8,}|Bearer\s+\S+|token[=:]\s*\S+|https?://\S+)", re.I)


def leer_logs_acotados(datos) -> dict:
    """Hasta 200 registros `trabajo` del objetivo (o de un `job_id` suyo), redactados. Nunca un archivo
    libre."""
    from . import trabajos
    try:
        objetivo = objetivo_de({k: datos.get(k) for k in ("version_contrato", "objetivo")} if isinstance(datos, dict) else None)
        if set(datos) - {"version_contrato", "objetivo", "job_id", "max_registros"}:
            raise ErrorEntrada("entrada", "campos: version_contrato, objetivo, job_id?, max_registros")
        n = datos.get("max_registros", 50)
        if isinstance(n, bool) or not isinstance(n, int) or not 1 <= n <= MAX_LOGS:
            raise ErrorEntrada("entrada", f"max_registros: 1 a {MAX_LOGS}")
        job = datos.get("job_id")
        if job is not None and (not isinstance(job, str) or not re.fullmatch(r"[0-9a-f]{6,32}", job)):
            raise ErrorEntrada("entrada", "job_id no válido")
    except ErrorEntrada as e:
        return {"version_contrato": VERSION_CONTRATO, "registros": [], "error": {"codigo": e.codigo, "mensaje": e.mensaje}}
    clave = objetivo["id"]
    filas = []
    for t in sorted(trabajos.listar(), key=lambda x: str(x.get("actualizado") or ""), reverse=True):
        meta = t.get("meta") or {}
        suyo = (meta.get("motor") == clave or meta.get("motor_id") == clave
                or (meta.get("objetivo") or {}).get("id") == clave or (meta.get("receta") or {}).get("motor_id") == clave)
        if not suyo or (job and t.get("id") != job):   # un job_id solo sirve si el trabajo es del objetivo
            continue
        filas.append({"job_id": t.get("id"), "tipo": t.get("tipo"), "estado": t.get("estado"),
                      "paso": _REDACTAR.sub("[redactado]", str(t.get("paso") or ""))[:300],
                      "mensaje": _REDACTAR.sub("[redactado]", str(t.get("mensaje") or ""))[:300],
                      "error": _REDACTAR.sub("[redactado]", json.dumps(meta.get("error"), ensure_ascii=False))[:300]
                      if meta.get("error") else None, "actualizado": t.get("actualizado")})
        if len(filas) >= n:
            break
    return {"version_contrato": VERSION_CONTRATO, "objetivo": objetivo, "registros": filas, "error": None}


def _intentos() -> dict:
    return util.leer_json(_dir("intentos.json"), {}) or {}


def _ubicaciones_resumen() -> dict:
    from . import migracion
    return migracion.estado_ubicaciones()


def _migracion_hecha() -> bool:
    from . import migracion
    ub = migracion.estado_ubicaciones()
    return all(ub.get(i) == "nvme" for i in migracion.motores_de())


def _planes_recientes(carpeta: str, limite: int = 20) -> list[str]:
    """Los `limite` planes más recientes por fecha de modificación, en orden cronológico.

    El `plan_id` es aleatorio (uuid4): ordenar por nombre no representa la fecha.
    """
    if not os.path.isdir(carpeta):
        return []
    nombres = [n for n in os.listdir(carpeta) if n.endswith(".json")]

    def fecha(n: str) -> float:
        try:
            return os.path.getmtime(os.path.join(carpeta, n))
        except OSError:
            return 0.0

    nombres.sort(key=lambda n: (fecha(n), n))
    return nombres[-limite:]


def _firma_barata(objetivo: dict) -> str | None:
    """Precondiciones locales del plan: volumen, registro de motores y ubicaciones.

    Solo lecturas baratas: sin red ni recorridos, como exige `estado_resumen`. Lo que no cabe aquí (origen,
    revisión, hash remotos, espacio exacto) lo recalcula `ejecutar` antes de escribir. Sin lectura, None.
    """
    try:
        return huella({"objetivo": objetivo, "volumen": motores.nvme_montado(), "registro": motores.registro(),
                       "ubicaciones": _ubicaciones_resumen()})
    except (OSError, ValueError):
        return None


def estado_resumen() -> dict:
    """`autopiloto estado`: solo lecturas baratas (registros locales y montaje); sin sondeos ni recorridos."""
    from . import trabajos
    planes = []
    carpeta = _dir("planes")
    for n in _planes_recientes(carpeta):
        r = util.leer_json(os.path.join(carpeta, n), None) or {}
        p = r.get("plan") or {}
        # Vigente = no caducado y con huella: sin huella no hay nada que confirmar.
        vigente = time.time() < float(r.get("expira") or 0) and bool(p.get("huella"))
        objetivo_plan = p.get("objetivo") or {}
        if objetivo_plan.get("tipo") != "migracion":
            # El plan solo es propuesta si sus precondiciones locales siguen como al crearlo. Sin firma guardada
            # (plan anterior a este cambio) o sin lectura actual, no es vigente.
            firma_actual = _firma_barata(objetivo_plan)
            vigente = vigente and bool(firma_actual) and r.get("firma_barata") == firma_actual
        estado_plan = p.get("estado")
        if objetivo_plan.get("tipo") == "migracion" and _migracion_hecha():
            estado_plan, vigente = "obsoleto", False   # E2E: ya no queda nada que mover; no es una propuesta
        planes.append({"plan_id": p.get("plan_id"), "objetivo": p.get("objetivo"), "estado": estado_plan,
                       "huella": p.get("huella"), "vigente": vigente,
                       "ensayo": (r.get("ensayo") or {}).get("estado") if p.get("requiere_ensayo") else None})
    trabajos_ap = [{"job_id": t.get("id"), "estado": t.get("estado"), "paso": t.get("paso"),
                    "objetivo": (t.get("meta") or {}).get("objetivo")} for t in trabajos.listar() if t.get("tipo") == TIPO][-20:]
    return {"version_contrato": VERSION_CONTRATO, "capturado": _ahora(), "volumen_montado": motores.nvme_montado(),
            "planes": planes, "trabajos": trabajos_ap, "intentos_fallidos": sorted(_intentos()),
            "migraciones_pendientes": [{"tarea": (m.get("migracion") or {}).get("tarea"), "motor": k,
                                        "a": (m.get("migracion") or {}).get("a")}
                                       for k, m in motores.registro().items() if isinstance(m, dict) and m.get("migracion")
                                       and not motores.en_nvme(k)],
            "ubicaciones": _ubicaciones_resumen(),
            "error": None}


# ── Ejecutar (trabajo padre) ────────────────────────────────────────────────────────────────────────────────
def _salida_ejecutar(estado: str, **campos) -> dict:
    base = {"version_contrato": VERSION_CONTRATO, "job_id": None, "estado": estado, "tipo": TIPO, "cancelable": False,
            "plan_id": None, "huella": None, "error": None}
    base.update(campos)
    return base


def _lanzar(jid: str) -> None:
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) else []
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    env = {**os.environ, "PATH": rutas.PATH_COMPLETO,
           "PYTHONPATH": os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p)}
    subprocess.Popen([*lanzador, *rutas.orden_python("gestor_modelos.autopiloto", "--job", jid)], cwd=rutas.cwd_seguro(),
                     env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)


def ejecutar(datos, *, b2=None, b9=None, lanzar=None, trabajos_mod=None) -> dict:
    """Una sola confirmación (la del usuario, con la huella del plan). Revalida y crea el trabajo padre.

    Con `tipo`, solo ejecuta un plan de ese tipo de objetivo: quien pide mover los motores no instala otra cosa."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or set(datos) - {"version_contrato", "plan_id", "huella", "tipo", "confirmacion"}:
        return _salida_ejecutar("error", error={"codigo": "entrada", "mensaje": "campos: plan_id, huella, tipo?, confirmacion"})
    plan_id, h = str(datos.get("plan_id") or ""), str(datos.get("huella") or "")
    conf = datos.get("confirmacion") or {}
    if not re.fullmatch(r"[0-9a-f]{16}", plan_id) or conf.get("confirmado") is not True or conf.get("huella") != h:
        return _salida_ejecutar("error", plan_id=plan_id or None,
                                error={"codigo": "confirmacion", "mensaje": "hace falta la confirmación con la huella del plan"})
    reg = util.leer_json(_dir("planes", f"{plan_id}.json"), None)
    if not reg or reg["plan"]["huella"] != h:
        return _salida_ejecutar("error", plan_id=plan_id, error={"codigo": "plan", "mensaje": "plan desconocido o huella distinta"})
    if "tipo" in datos and datos["tipo"] != (reg["plan"].get("objetivo") or {}).get("tipo"):
        return _salida_ejecutar("error", plan_id=plan_id, huella=h,
                                error={"codigo": "plan", "mensaje": "ese plan no es de lo que se ha pedido"})
    from . import firmas
    if error := firmas.verificar(conf, accion="autopiloto.ejecutar", huella=h):
        return _salida_ejecutar("error", plan_id=plan_id, huella=h, error=error)
    if time.time() > float(reg.get("expira") or 0):
        return _salida_ejecutar("obsoleto", plan_id=plan_id, huella=h, error={"codigo": "obsoleto", "mensaje": "el plan caducó"})
    if reg["plan"]["estado"] != "listo":
        return _salida_ejecutar("error", plan_id=plan_id, huella=h, error={"codigo": "bloqueado",
                                                                          "mensaje": "un plan bloqueado no se ejecuta"})
    if h in _intentos():
        return _salida_ejecutar("error", plan_id=plan_id, huella=h,
                                error={"codigo": "ya_intentado", "mensaje": "esta huella ya falló una vez: sin un cambio de "
                                                                            "evidencia no se reintenta solo"})
    objetivo = reg["plan"]["objetivo"]
    if objetivo.get("tipo") == "migracion":
        from . import migracion
        error = migracion.comprobar_ejecucion(reg, h)
        if error:
            return _salida_ejecutar("obsoleto" if error["codigo"] == "obsoleto" else "error", plan_id=plan_id, huella=h,
                                    error=error)
        t = tm.registrar(TIPO, {"plan_id": plan_id, "huella": h, "objetivo": objetivo, "pasos": reg["plan"]["pasos"],
                                "hijos": [], "fase": "aceptado", "actor": "usuario", "modo": "migrar"})
        (lanzar or _lanzar)(t["id"])
        return _salida_ejecutar("aceptado", job_id=t["id"], cancelable=True, plan_id=plan_id, huella=h)
    if reg["plan"].get("accion") == "preparar":
        g = grafo(objetivo, b2=b2, b9=b9)
        if huella(_canonico(objetivo, g, _pasos(g))) != h:
            return _salida_ejecutar("obsoleto", plan_id=plan_id, huella=h,
                                    error={"codigo": "obsoleto", "mensaje": "el grafo cambió desde el plan: hay que revisarlo"})
        _, pre = _bytes_y_precondiciones(g)
        fallan = [p for p in pre if not p["cumple"]]
        if fallan:
            return _salida_ejecutar("error", plan_id=plan_id, huella=h,
                                    error={"codigo": "sin_espacio" if fallan[0]["codigo"] == "espacio" else "volumen_no_montado",
                                           "mensaje": fallan[0]["detalle"]})
    t = tm.registrar(TIPO, {"plan_id": plan_id, "huella": h, "objetivo": objetivo, "pasos": reg["plan"]["pasos"],
                            "hijos": [], "fase": "aceptado", "actor": "usuario"})
    (lanzar or _lanzar)(t["id"])
    return _salida_ejecutar("aceptado", job_id=t["id"], cancelable=True, plan_id=plan_id, huella=h)


def trabajo_de_pesos(accion: str, ident: str | None = None) -> dict | None:
    """El último trabajo que comprueba (`verificar_hash`) o repara (`reparar_archivos`) los archivos de un modelo, de ese
    o de cualquiera. Lleva `activo`: si aún está por hacer o en marcha."""
    from . import trabajos

    def suyo(t: dict) -> bool:
        return t.get("tipo") == TIPO and any(
            p.get("accion") == accion and ident in (None, p.get("elemento")) for p in (t.get("meta") or {}).get("pasos") or [])

    t = max(filter(suyo, trabajos.listar()), key=lambda t: float(t.get("creado") or 0), default=None)
    if t is None:
        return None
    # reloj: está arrancando; darlo por muerto lanzaría otro
    reciente = time.time() - float(t.get("creado") or 0) < PLAZO_ARRANQUE_S   # aún sin proceso: está arrancando
    return {**t, "activo": (t.get("estado") == "preparado" and reciente)
            or (t.get("estado") in ("en_curso", "cancelando") and trabajos.vivo(t))}


def iniciar_trabajo_de_pesos(accion: str, ident: str, actor: str, *, lanzar=None) -> str:
    """Lanza la comprobación o la reparación de los archivos de un modelo y devuelve su trabajo (el que ya hubiera, si lo
    hay). No es una orden de la app: la llaman el Asistente, con el plan que la persona ya ha firmado, y el vigilante."""
    from . import trabajos
    previo = trabajo_de_pesos(accion, ident)
    if previo and previo["activo"]:
        return previo["id"]
    objetivo, pasos = {"tipo": "modelo", "id": ident}, [{"orden": 1, "accion": accion, "via": "B25", "elemento": ident}]
    t = trabajos.registrar(TIPO, {"plan_id": uuid.uuid4().hex[:16], "objetivo": objetivo, "pasos": pasos, "hijos": [],
                                  "huella": huella({"objetivo": objetivo, "pasos": pasos}), "fase": "aceptado",
                                  "actor": actor})
    (lanzar or _lanzar)(t["id"])
    return t["id"]


def ensayar(datos, *, lanzar=None, trabajos_mod=None) -> dict:
    """runtimes-al-almacenamiento: la prueba en seco de un plan de migración (copia temporal en el almacenamiento de datos, verificación y comprobación
    del entorno desde la copia, que luego se borra). No cambia nada, así que no pide confirmación; `ejecutar` exige un
    ensayo correcto con la misma huella."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or set(datos) - {"version_contrato", "plan_id", "huella", "confirmacion"} \
            or datos.get("version_contrato") != VERSION_CONTRATO:
        return _salida_ejecutar("error", error={"codigo": "entrada",
                                                "mensaje": "campos: version_contrato, plan_id, huella, confirmacion?"})
    plan_id, h = str(datos.get("plan_id") or ""), str(datos.get("huella") or "")
    reg = util.leer_json(_dir("planes", f"{plan_id}.json"), None) if re.fullmatch(r"[0-9a-f]{16}", plan_id) else None
    if not reg or reg["plan"]["huella"] != h or (reg["plan"].get("objetivo") or {}).get("tipo") != "migracion":
        return _salida_ejecutar("error", plan_id=plan_id or None,
                                error={"codigo": "plan", "mensaje": "plan de migración desconocido o huella distinta"})
    if time.time() > float(reg.get("expira") or 0):
        return _salida_ejecutar("obsoleto", plan_id=plan_id, huella=h, error={"codigo": "obsoleto", "mensaje": "el plan caducó"})
    if reg["plan"]["estado"] != "listo":
        return _salida_ejecutar("error", plan_id=plan_id, huella=h, error={"codigo": "bloqueado",
                                                                          "mensaje": "un plan bloqueado no se ensaya"})
    # El ensayo tiene efectos (copia temporal de GiB y ejecuta el Python de la copia): también se confirma.
    from . import firmas
    conf = datos.get("confirmacion")
    conf = conf if isinstance(conf, dict) else {}
    if conf.get("confirmado") is not True or conf.get("huella") != h:
        return _salida_ejecutar("error", plan_id=plan_id, huella=h,
                                error={"codigo": "confirmacion", "mensaje": "hace falta la confirmación con la huella del plan"})
    if error := firmas.verificar(conf, accion="autopiloto.ensayar", huella=h):
        return _salida_ejecutar("error", plan_id=plan_id, huella=h, error=error)
    t = tm.registrar(TIPO, {"plan_id": plan_id, "huella": h, "objetivo": reg["plan"]["objetivo"], "pasos": [],
                            "hijos": [], "fase": "aceptado", "actor": "usuario", "modo": "ensayo"})
    (lanzar or _lanzar)(t["id"])
    return _salida_ejecutar("aceptado", job_id=t["id"], cancelable=True, plan_id=plan_id, huella=h)


def _registrar(entrada: dict) -> None:
    with open(_dir("registro.jsonl"), "a", encoding="utf-8") as f:
        f.write(json.dumps(entrada, ensure_ascii=False) + "\n")


def _esperar_b8(job_id: str, tm, cancelado, *, estado_b8=None, limite_s: float = 12 * 3600) -> dict:
    from . import ejecutar_plan
    inicio = time.time()
    while time.time() - inicio < limite_s:
        if cancelado():
            return {"estado": "cancelado"}
        e = (estado_b8 or ejecutar_plan.estado)(job_id) or {}
        if e.get("estado") in ("completado", "fallido", "cancelado", "hecho", "fallo"):
            return e
        time.sleep(5)
    return {"estado": "fallido", "error": {"codigo": "plazo", "mensaje": "la descarga superó el plazo"}}


def ejecutar_trabajo(jid: str, *, b2=None, b9=None, b9_iniciar=None, b8_ejecutar=None, estado_b8=None,
                     trabajos_mod=None) -> dict:
    """Cuerpo del trabajo padre: cada paso por su B (`motor instalar` instala, `plan ejecutar` descarga) tras
    comprobar que la propuesta fresca coincide con el elemento del plan. Fallo: queda el error, la huella se anota
    como intentada y no se reintenta."""
    from . import app_api, ejecutar_plan, instalar_motor, reparacion_pesos, trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(jid) or {}
    if t.get("tipo") != TIPO or t.get("estado") != "preparado":
        return {"job_id": jid, "estado": "ignorado"}
    pgid = os.getpgid(0)
    from . import procesos
    tm.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    meta = dict(t.get("meta") or {})
    if meta.get("modo") in ("ensayo", "migrar"):
        return _trabajo_migracion(jid, t, tm)
    reg = util.leer_json(_dir("planes", f"{meta['plan_id']}.json"), None) or {}
    elementos = {e["id"]: e for e in (reg.get("plan") or {}).get("elementos") or []}
    entradas = reg.get("entradas_b2") or {}

    def publicar(**c):
        meta.update(c)
        tm.actualizar(jid, meta=dict(meta), paso=c.get("paso", meta.get("paso")))

    def cancelado() -> bool:
        x = tm.leer(jid) or {}
        return x.get("estado") == "cancelando" or bool((x.get("meta") or {}).get("cancelacion_solicitada"))

    inicio = time.time()
    try:
        pasos = meta.get("pasos") or []
        for i, paso in enumerate(pasos, 1):
            if cancelado():
                raise _Cancelado()
            publicar(fase="ejecutando", paso=f"paso {i} de {len(pasos)}: {paso['accion']} {paso.get('elemento') or ''}",
                     progreso={"hechos": i - 1, "total": len(pasos), "unidad": "pasos"})
            el = elementos.get(paso.get("elemento")) or {}
            if paso["accion"] == "instalar_motor":
                ident = el["id"][len("motor:"):]
                prop = (b9 or instalar_motor.propuesta)(ident)
                if prop.get("estado") != "preparado" or prop.get("version") != el.get("version") or \
                        (prop.get("commit_esperado") or prop.get("version")) != el["origen"]["revision"] or \
                        prop.get("sha256_esperado") != el["origen"]["sha256"]:
                    raise RuntimeError(f"la propuesta para {ident} ya no coincide con el plan")
                # La propuesta fresca se re-deriva antes de firmar (igual que `motores_autoinstalar`):
                # lo vetado, con CVE, fijado o congelado no se reinstala en automático aunque el plan lo trajera.
                version_prop = prop.get("version")
                if not version_prop:
                    raise RuntimeError(f"la propuesta para {ident} no trae una «version» de texto; "
                                       "sin versión no se puede revalidar el veto ni el canal")
                if (motores._vetada(version_prop, motores.versiones_malas(ident), ident)
                        or motores._veto_cve(ident, version_prop)):
                    raise RuntimeError(f"la versión {version_prop} de {ident} está vetada o con CVE; "
                                       "el automático no la reinstala")
                canal_prop = motores.canal((motores.registro().get(ident) or {}).get("origen") or {})
                if canal_prop == motores.CANAL_CONGELADA:
                    raise RuntimeError(f"el canal de {ident} está congelado; el automático no reinstala su versión")
                if canal_prop == motores.CANAL_FIJADA:
                    raise RuntimeError(f"el canal de {ident} está fijado; el automático no reinstala su versión")
                # La huella sale de la confirmación de la propuesta; si falta, `firmar` la rechaza con
                # motivo claro en vez de reventar con un KeyError sin causa.
                huella = (prop.get("confirmacion") or {}).get("huella") or ""
                sal = (b9_iniciar or instalar_motor.iniciar)({**prop, "confirmacion": {**(prop.get("confirmacion") or {}),
                                                                                       "confirmado": True,
                                                                                       "firma": firmas_auto.firmar(
                                                                                           "motor.instalar", huella)}})
                meta["hijos"] = meta.get("hijos", []) + [{"via": "B9", "job_id": sal.get("job_id"), "elemento": el["id"]}]
                if sal.get("estado") != "completado":
                    codigo = (sal.get("error") or {}).get("codigo")
                    if codigo == "aplazada":
                        publicar(fase="completado", paso="aplazado", aplazado={"motivo": str((sal.get("error") or {})
                                                                                             .get("mensaje"))[:200]})
                        tm.actualizar(jid, estado="completado", meta=dict(meta))
                        return {"job_id": jid, "estado": "completado"}
                    raise RuntimeError(f"no se instaló {ident}: {str((sal.get('error') or {}).get('mensaje'))[:200]}")
            elif paso["accion"] == "descargar":
                entrada = entradas.get(el["id"])
                sal = (b2 or app_api.planificar)(entrada)
                if sal.get("estado") != "listo":
                    raise RuntimeError(f"ya no se prepara {el['id']}: {(sal.get('error') or {}).get('mensaje')}")
                hf = (sal.get("referencia") or {}).get("hf") or {}
                if el["tipo"] == "componente" and hf.get("revision") != el["origen"]["revision"]:
                    raise RuntimeError(f"la revisión de {el['id']} ya no es la del plan")
                if el["tipo"] == "modelo":
                    ahora = sorted(((a.get("ruta") or a.get("nombre")), a.get("sha256"), int(a.get("bytes") or 0))
                                   for a in sal.get("archivos") or [])
                    if [list(x) for x in ahora] != [list(x) for x in el.get("archivos") or []]:
                        raise RuntimeError(f"los archivos de {el['id']} ya no son los del plan")
                ej = (b8_ejecutar or ejecutar_plan.ejecutar)(sal["plan_id"], datos={"confirmacion": {
                    "confirmado": True, "huella": sal.get("huella"),
                    "firma": firmas_auto.firmar("plan.ejecutar", sal.get("huella") or "")}})
                meta["hijos"] = meta.get("hijos", []) + [{"via": "B8", "job_id": ej.get("job_id"), "elemento": el["id"]}]
                if not ej.get("job_id"):
                    raise RuntimeError(f"no se aceptó la descarga de {el['id']}")
                fin = _esperar_b8(ej["job_id"], tm, cancelado, estado_b8=estado_b8)
                if fin.get("estado") == "cancelado":
                    raise _Cancelado()
                if fin.get("estado") not in ("completado", "hecho"):
                    raise RuntimeError(f"no se completó {el['id']}: {str((fin.get('error') or {}).get('mensaje'))[:200]}")
            elif paso["accion"] == "comprobar":
                d = diagnosticar({"version_contrato": VERSION_CONTRATO, "objetivo": meta["objetivo"]})
                meta["comprobacion"] = {"estado": d["estado"], "causa": d.get("causa")}
                if d["estado"] in ("faltante", "roto", "bloqueado"):
                    raise RuntimeError(f"la comprobación final da «{d['estado']}»: {(d.get('causa') or {}).get('resumen')}")
            elif paso["accion"] == "verificar_hash":
                ident_v = paso.get("elemento")
                ruta_v = ruta_modelo(ident_v)
                if meta.get("actor") == "vigilante":
                    reparacion_pesos.ceder_el_paso()
                r = verificar_integridad(ident_v, ruta_v, cancelado)
                meta["comprobacion"] = {"estado": "coincide" if r["ok"] else "no_coincide", **r}
                if not r["ok"]:
                    raise RuntimeError(f"la huella no coincide en: {', '.join(r['distintos'][:5])}")
            elif paso["accion"] == "reparar_archivos":
                r = reparacion_pesos.reparar(
                    paso["elemento"], ruta_modelo(paso["elemento"]), cancelado=cancelado,
                    avance=lambda hechos, total: publicar(progreso={"hechos": hechos, "total": total, "unidad": "bytes"}))
                meta["comprobacion"] = {"estado": "coincide", **r}
        publicar(fase="completado", paso="completado", progreso={"hechos": len(pasos), "total": len(pasos), "unidad": "pasos"})
        tm.actualizar(jid, estado="completado", meta=dict(meta))
        _registrar({"plan_id": meta["plan_id"], "huella": meta["huella"], "objetivo": meta["objetivo"], "actor": meta.get("actor"),
                    "resultado": "completado", "hijos": meta.get("hijos"), "inicio": inicio, "fin": time.time()})
        return {"job_id": jid, "estado": "completado"}
    except reparacion_pesos.Aplazada as e:   # nada ha cambiado: se retoma cuando se pueda, no es un fallo
        publicar(fase="completado", paso="aplazado", aplazado={"codigo": e.codigo, "motivo": str(e)})
        tm.actualizar(jid, estado="completado", meta=dict(meta))
        return {"job_id": jid, "estado": "completado"}
    except _Cancelado:
        publicar(fase="cancelado", paso="cancelado", error={"codigo": "cancelado", "mensaje": "cancelado; lo descargado queda "
                                                                                             "reanudable y nada se borra"})
        tm.actualizar(jid, estado="cancelado", meta=dict(meta))
        return {"job_id": jid, "estado": "cancelado"}
    except Exception as e:   # noqa: BLE001
        mensaje = str(e)[:400] if isinstance(e, RuntimeError) else type(e).__name__
        if not any(p["accion"] in ("reparar_archivos", "verificar_hash") for p in meta.get("pasos") or []):   # repetibles
            intentos = _intentos()
            intentos[meta["huella"]] = {"fecha": _ahora(), "error": mensaje}
            util.guardar_json(_dir("intentos.json"), intentos, 0o600)
        publicar(fase="fallido", paso="fallido", error={"codigo": "ejecucion", "mensaje": mensaje},
                 rollback={"disponible": True, "estado": "se conserva la versión anterior; no se borra nada"})
        tm.actualizar(jid, estado="fallido", meta=dict(meta))
        _registrar({"plan_id": meta["plan_id"], "huella": meta["huella"], "objetivo": meta["objetivo"], "actor": meta.get("actor"),
                    "resultado": "fallido", "error": mensaje, "hijos": meta.get("hijos"), "inicio": inicio, "fin": time.time()})
        return {"job_id": jid, "estado": "fallido"}


def _trabajo_migracion(jid: str, t: dict, tm) -> dict:
    """El ensayo o la ejecución de la migración runtimes-al-almacenamiento como trabajo padre (ver `migracion`)."""
    from . import migracion
    meta = dict(t.get("meta") or {})

    def cancelado() -> bool:
        x = tm.leer(jid) or {}
        return x.get("estado") == "cancelando" or bool((x.get("meta") or {}).get("cancelacion_solicitada"))
    inicio = time.time()
    if meta["modo"] == "ensayo":
        try:
            r = migracion.ensayar_trabajo(jid, tm, cancelado)
            meta = dict((tm.leer(jid) or {}).get("meta") or meta)
            meta.update(fase="completado", paso="ensayo correcto", ensayo=r)
            tm.actualizar(jid, estado="completado", meta=meta)
            return {"job_id": jid, "estado": "completado"}
        except migracion._Cancelado:
            meta.update(fase="cancelado", paso="cancelado", error={"codigo": "cancelado", "mensaje": "ensayo cancelado"})
            tm.actualizar(jid, estado="cancelado", meta=meta)
            return {"job_id": jid, "estado": "cancelado"}
        except Exception as e:   # noqa: BLE001
            meta = dict((tm.leer(jid) or {}).get("meta") or meta)
            meta.update(fase="fallido", paso="fallido", error={"codigo": "ensayo", "mensaje": str(e)[:400]})
            tm.actualizar(jid, estado="fallido", meta=meta)
            return {"job_id": jid, "estado": "fallido"}
    r = migracion.migrar_trabajo(jid, tm, cancelado)
    meta = dict(r.get("meta") or meta)
    estado = r["estado"]
    if r.get("aplazado"):
        meta.update(fase="completado", paso="aplazado", aplazado=r["aplazado"])
    elif estado == "fallido":
        meta.update(fase="fallido", paso="fallido", error=r["error"],
                    rollback={"disponible": True, "estado": meta.get("vuelta_atras") or "antes del cambio: el origen no se tocó"})
        intentos = _intentos()
        intentos[meta["huella"]] = {"fecha": _ahora(), "error": r["error"]["mensaje"]}
        util.guardar_json(_dir("intentos.json"), intentos, 0o600)
    elif estado == "cancelado":
        meta.update(fase="cancelado", paso="cancelado",
                    error={"codigo": "cancelado", "mensaje": "cancelado tras el cambio: la migración queda hecha y probada"
                           if meta.get("cancelado_tras_conmutar") else "cancelado antes del cambio: nada cambió"})
    else:
        meta.update(fase="completado", paso="completado")
    tm.actualizar(jid, estado=estado, meta=meta)
    _registrar({"plan_id": meta["plan_id"], "huella": meta["huella"], "objetivo": meta["objetivo"], "actor": meta.get("actor"),
                "resultado": "aplazado" if r.get("aplazado") else estado, "error": (r.get("error") or {}).get("mensaje"),
                "inicio": inicio, "fin": time.time()})
    return {"job_id": jid, "estado": estado}


class _Cancelado(Exception):
    pass


def estado(job_id, *, trabajos_mod=None) -> dict | None:
    return estado_trabajo(job_id, trabajos_mod=trabajos_mod)


def estado_trabajo(job_id, *, trabajos_mod=None) -> dict | None:
    """`trabajo estado`: None si el trabajo no es del Autopiloto."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") != TIPO:
        return None
    meta = t.get("meta") or {}
    reg = t.get("estado")
    actual = {"preparado": "aceptado", "en_curso": "ejecutando"}.get(reg, reg)
    if reg == "en_curso" and not tm.vivo(t):
        actual = "fallido"
    return {"version_contrato": VERSION_CONTRATO, "job_id": t["id"], "tipo": TIPO, "estado": actual, "paso": t.get("paso"),
            "progreso": meta.get("progreso"), "aplazado": meta.get("aplazado"), "vista_previa": None, "salidas": [],
            "hijos": meta.get("hijos") or [], "plan_id": meta.get("plan_id"), "huella": meta.get("huella"),
            "comprobacion": meta.get("comprobacion"), "rollback": meta.get("rollback"),
            "cancelable": actual in ("aceptado", "ejecutando"), "error": meta.get("error"),
            # runtimes-al-almacenamiento (aditivo): el ensayo o la migración de runtimes; null en el resto de trabajos.
            "modo": meta.get("modo"),
            "migracion": {k: meta.get(k) for k in ("ensayo", "pruebas_motor", "funcional", "origenes_conservados",
                                                   "vuelta_atras", "cancelado_tras_conmutar")}
            if meta.get("modo") in ("ensayo", "migrar") else None}


def cancelar(job_id, *, trabajos_mod=None) -> dict | None:
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") != TIPO:
        return None
    if t.get("estado") in ("preparado", "en_curso"):
        tm.actualizar(str(job_id), meta={**(t.get("meta") or {}), "cancelacion_solicitada": True})
    return estado_trabajo(job_id, trabajos_mod=tm)


if __name__ == "__main__":
    import argparse
    a = argparse.ArgumentParser(description="Trabajo padre del Autopiloto")
    a.add_argument("--job", required=True)
    sys.exit(0 if ejecutar_trabajo(a.parse_args().job).get("estado") in ("completado", "cancelado") else 1)
