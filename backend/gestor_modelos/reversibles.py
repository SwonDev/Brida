"""Vueltas atrás de `motor instalar`, `actualizar-modelo` y `limpieza`: lo que el historial declara «reversible».

Las tres siguen el mismo patrón: sin `confirmacion` preparan y devuelven la huella; con
`confirmacion: {confirmado: true, huella, firma?}` (firma según `firmas`) ejecutan. Nada se borra.

- `motor-revertir --json-stdin` `{version_contrato, motor, confirmacion?}`. Vuelve a la versión ANTERIOR que `motor
  instalar` conservó (enlace `anterior`). Primero la prueba de humo de esa versión (sin desplazar a nadie). Si pasa,
  se intercambian `actual` y `anterior`: la que se deja sigue en disco y se puede volver a ella igual. Trabajo
  `revertir_motor`.
- `actualizar-modelo revertir --json-stdin` `{version_contrato, modelo_id, confirmacion?}`. Vuelve a la revisión
  anterior, que sigue en disco mientras no se borre con `borrar-anterior`. Se prueba con el mismo motor y el mismo
  contexto (`alta.actualizar`). Si no pasa, se queda la actual. Trabajo `revertir_actualizacion`.
- `limpieza restaurar --json-stdin` `{version_contrato, operacion_id, confirmacion?}`. Devuelve desde la papelera del
  almacenamiento lo que movió una limpieza (en modo papelera) a su ruta original, si sigue libre, y, en «sin uso»,
  vuelve a dar de alta su entrada del catálogo. Inmediato (renombrados en el mismo volumen).
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import sys
import time

from . import bibliotecas, cache_hf, idioma, rutas, util
from .almacenamiento_config import nombre_visible

VERSION_CONTRATO = 1
TIPO_MOTOR = "revertir_motor"
TIPO_ACTUALIZACION = "revertir_actualizacion"
ESPERA_HUMO_S = 1800
RE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:-]{0,99}\Z")
RE_COMMIT = re.compile(r"[0-9a-f]{40}\Z")


def _huella(obj) -> str:
    return "sha256:" + hashlib.sha256(json.dumps(obj, sort_keys=True, ensure_ascii=False).encode()).hexdigest()


def _salida(estado: str, **c) -> dict:
    base = {"version_contrato": VERSION_CONTRATO, "estado": estado, "job_id": None, "de": None, "a": None,
            "efectos": [], "confirmacion": None, "error": None}
    base.update(c)
    return base


def _confirmado(conf, huella: str, accion: str) -> dict | None:
    """El error si la confirmación no vale para esta huella y acción (también la firma), o None."""
    if not isinstance(conf, dict) or conf.get("confirmado") is not True or conf.get("huella") != huella:
        return {"codigo": "confirmacion", "mensaje": "hace falta la confirmación con la huella preparada"}
    from . import firmas
    return firmas.verificar(conf, accion=accion, huella=huella)


def _lanzar(jid: str, modulo: str = "gestor_modelos.reversibles") -> None:
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) else []
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    env = {**os.environ, "PATH": rutas.PATH_COMPLETO,
           "PYTHONPATH": os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p)}
    subprocess.Popen([*lanzador, *rutas.orden_python(modulo, "--job", jid)], cwd=rutas.cwd_seguro(),
                     env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)


# ── Versión anterior de un motor ──────────────────────────────────────────────────────────────────────────
def _versiones_motor(ident: str) -> tuple[str | None, str | None, str]:
    from . import motores
    base = motores.carpeta(ident)
    leer = lambda n: os.readlink(os.path.join(base, n)) if os.path.islink(os.path.join(base, n)) else None   # noqa: E731
    return leer("actual"), leer("anterior"), base


def motor_preparar(ident: str) -> dict:
    from . import motores
    ident = motores.resolver(str(ident or ""))
    m = motores.registro().get(ident) or {}
    if m.get("gestion") != "registro":
        return _salida("error", error={"codigo": "entrada", "mensaje": "solo motores que instala Brida"})
    actual, anterior, base = _versiones_motor(ident)
    validas = set(motores._versiones_propias(ident))
    if not actual or not anterior or anterior == actual or not os.path.isdir(os.path.join(base, anterior)) \
            or "/" in anterior or anterior.startswith("."):
        return _salida("no_disponible", de=actual, a=None, error={"codigo": "sin_anterior",
                                                                  "mensaje": "no se conserva una versión anterior de este motor"})
    if validas and anterior not in validas:
        return _salida("no_disponible", de=actual, error={"codigo": "sin_anterior",
                                                          "mensaje": "la versión anterior no la instaló este registro"})
    h = _huella({"accion": "motor.revertir", "motor": ident, "de": actual, "a": anterior})
    return _salida("preparado", de=actual, a=anterior, motor=ident,
                   efectos=[f"prueba {m.get('nombre', ident)} {anterior} (la versión anterior) sin desplazar a nadie",
                            f"si pasa: {anterior} pasa a ser la activa y {actual} queda como anterior (no se borra)"],
                   confirmacion={"requerida": True, "huella": h, "confirmado": False})


def motor_revertir(datos, *, lanzar=None, trabajos_mod=None) -> dict:
    from . import trabajos
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "motor", "confirmacion"}:
        return _salida("error", error={"codigo": "entrada", "mensaje": "campos: version_contrato, motor, confirmacion?"})
    prep = motor_preparar(datos.get("motor"))
    if prep["estado"] != "preparado" or "confirmacion" not in datos:
        return prep
    if error := _confirmado(datos["confirmacion"], prep["confirmacion"]["huella"], "motor.revertir"):
        return {**prep, "estado": "error", "error": error}
    t = tm.registrar(TIPO_MOTOR, {"motor": prep["motor"], "de": prep["de"], "a": prep["a"],
                                  "huella": prep["confirmacion"]["huella"], "fase": "aceptado"})
    (lanzar or _lanzar)(t["id"])
    return {**prep, "estado": "aceptado", "job_id": t["id"]}


def _trabajo_motor(jid: str, tm, *, probar=None, dormir=time.sleep, espera_s: float = ESPERA_HUMO_S) -> dict:
    from . import humo_motores, motores
    meta = dict((tm.leer(jid) or {}).get("meta") or {})
    ident, de, a = meta["motor"], meta["de"], meta["a"]
    actual, anterior, base = _versiones_motor(ident)
    if (actual, anterior) != (de, a):
        raise RuntimeError("las versiones del motor cambiaron desde la preparación")
    binario = os.path.join(base, a, (motores.registro().get(ident) or {}).get("binario") or "")
    limite = time.monotonic() + espera_s
    while True:
        estado, detalle = (probar or humo_motores.probar)(ident, binario)
        if estado != "aplazada" or time.monotonic() >= limite:
            break
        tm.actualizar(jid, meta={**meta, "fase": "esperando", "paso": f"esperando a que nadie use un modelo ({detalle})"[:200]})
        dormir(60)
    meta["prueba"] = {"estado": estado, "detalle": str(detalle)[:300]}
    if estado == "aplazada":
        return {"estado": "completado", "aplazado": {"motivo": f"la prueba se aplazó: {detalle}"[:300]}, "meta": meta}
    if estado != "ok":
        raise RuntimeError(f"la versión {a} no pasó la prueba ({str(detalle)[:200]}); se queda {de}")
    # La conmutación es una activación. Va por `_activar`, que comprueba el veto y enlaza bajo el mismo
    # candado y sobre la identidad resuelta: una versión vetada (o un archivo de vetos ilegible) no se sirve.
    motores._activar(ident, a)            # `actual` → a; `anterior` → de
    inst = util.leer_json(motores.INSTALADOS, {}) or {}
    if ident in inst:
        inst[ident] = {**inst[ident], "version": a, "fecha": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                       "prueba": str(detalle)[:300],
                       "revertido_desde": de}
        util.guardar_json(motores.INSTALADOS, inst)
    # Con el canal «última estable verificada», la versión que la persona acaba de retirar no puede volver a
    # instalarla la pasada de la hora siguiente; queda anotada y la verificada vuelve a `a`.
    motores.retirar_version(ident, de, vuelve_a=a)
    return {"estado": "completado", "meta": meta}


# ── Revisión anterior de un modelo ──────────────────────────────────────────────────────────────────────
def actualizacion_preparar(modelo_id: str) -> dict:
    if not isinstance(modelo_id, str) or not RE_ID.fullmatch(modelo_id):
        return _salida("error", error={"codigo": "entrada", "mensaje": "modelo_id no válido"})
    over = util.leer_json(rutas.OVERRIDES, {}) or {}
    entrada = over.get(modelo_id) if isinstance(over.get(modelo_id), dict) else None
    od = (entrada or {}).get("origen_descarga") or {}
    repo, actual, anterior = od.get("repo"), od.get("commit"), od.get("anterior")
    if not entrada or not repo or not RE_COMMIT.fullmatch(str(actual or "")) or not RE_COMMIT.fullmatch(str(anterior or "")):
        return _salida("no_disponible", error={"codigo": "sin_anterior",
                                               "mensaje": "este modelo no tiene una revisión anterior de una actualización"})
    snap = bibliotecas.snapshot(repo, anterior)
    if not os.path.isdir(snap):
        return _salida("no_disponible", de=actual, a=anterior,
                       error={"codigo": "sin_anterior", "mensaje": "la revisión anterior ya no está en disco"})
    h = _huella({"accion": "actualizar_modelo.revertir", "modelo_id": modelo_id, "de": actual, "a": anterior})
    return _salida("preparado", de=actual, a=anterior, modelo_id=modelo_id,
                   efectos=[f"prueba {modelo_id} en la revisión {anterior[:12]} con el mismo motor y el mismo contexto",
                            "si pasa: la entrada del catálogo vuelve a esa revisión (puede activar la sincronización "
                            "existente) y la actual sigue en disco; si no, se queda la actual"],
                   confirmacion={"requerida": True, "huella": h, "confirmado": False})


def actualizacion_revertir(datos, *, lanzar=None, trabajos_mod=None) -> dict:
    from . import trabajos
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "modelo_id", "confirmacion"}:
        return _salida("error", error={"codigo": "entrada", "mensaje": "campos: version_contrato, modelo_id, confirmacion?"})
    prep = actualizacion_preparar(datos.get("modelo_id"))
    if prep["estado"] != "preparado" or "confirmacion" not in datos:
        return prep
    if error := _confirmado(datos["confirmacion"], prep["confirmacion"]["huella"], "actualizar_modelo.revertir"):
        return {**prep, "estado": "error", "error": error}
    from . import actualizar_modelo
    with util.cerrojo(actualizar_modelo.cerrojo()):
        if ocupado := actualizar_modelo.ocupado_por_otro(prep["modelo_id"]):
            return {**prep, "estado": "error", "error": ocupado["error"]}
        t = tm.registrar(TIPO_ACTUALIZACION, {"modelo_id": prep["modelo_id"], "de": prep["de"], "a": prep["a"],
                                              "huella": prep["confirmacion"]["huella"], "fase": "aceptado"})
    (lanzar or _lanzar)(t["id"])
    return {**prep, "estado": "aceptado", "job_id": t["id"]}


def _trabajo_actualizacion(jid: str, tm, *, actualizar=None) -> dict:
    from . import alta
    meta = dict((tm.leer(jid) or {}).get("meta") or {})
    prep = actualizacion_preparar(meta["modelo_id"])
    if prep["estado"] != "preparado" or (prep["de"], prep["a"]) != (meta["de"], meta["a"]):
        raise RuntimeError("el modelo cambió desde la preparación")
    over = util.leer_json(rutas.OVERRIDES, {}) or {}
    repo = over[meta["modelo_id"]]["origen_descarga"]["repo"]
    snap = bibliotecas.snapshot(repo, meta["a"])
    r = (actualizar or alta.actualizar)(meta["modelo_id"], repo, meta["a"], snap, {"fecha": time.strftime("%F")},
                                        trabajo=jid)
    meta["resultado"] = {"estado": r.get("estado"), "detalle": str(r.get("detalle") or "")[:300]}
    if r.get("estado") == "pendiente":
        return {"estado": "completado", "aplazado": {"motivo": str(r.get("detalle") or "")[:300]}, "meta": meta}
    if r.get("estado") != "ok":
        raise RuntimeError(str(r.get("detalle") or "no se pudo volver a la revisión anterior")[:300])
    return {"estado": "completado", "meta": meta}


# ── Restaurar una limpieza desde la papelera ─────────────────────────────────────────────────────────────
def _operacion_limpieza(operacion_id: str) -> dict | None:
    from . import operaciones
    for d in reversed(operaciones._jsonl(operaciones._ruta())):
        if d.get("fuente") == "limpieza" and d.get("operacion_id") == operacion_id:
            return d
    return None


def limpieza_preparar(operacion_id: str) -> dict:
    if not isinstance(operacion_id, str) or not re.fullmatch(r"[0-9a-f]{16}", operacion_id):
        return _salida("error", error={"codigo": "entrada", "mensaje": "operacion_id no válido"})
    op = _operacion_limpieza(operacion_id)
    if not op:
        return _salida("error", error={"codigo": "operacion", "mensaje": "limpieza desconocida"})
    if op.get("modo") != "papelera":
        return _salida("no_disponible", error={"codigo": "definitivo", "mensaje": "esa limpieza borró de forma definitiva"})
    restaurables, no = [], []
    for b in op.get("borrados") or []:
        if b.get("restaurado"):
            continue
        if not b.get("papelera") or not os.path.lexists(b["papelera"]):
            no.append({"id": b.get("id"), "motivo": "ya no está en la papelera (¿se vació?)"})
        elif os.path.lexists(b["ruta"]):
            no.append({"id": b.get("id"), "motivo": "la ruta original está ocupada"})
        else:
            restaurables.append(b)
    if not restaurables:
        return _salida("no_disponible", no_restaurables=no,
                       error={"codigo": "nada", "mensaje": "no queda nada que restaurar de esa limpieza"})
    h = _huella({"accion": "limpieza.restaurar", "operacion_id": operacion_id,
                 "elementos": sorted((b["id"], b["ruta"], b["papelera"]) for b in restaurables)})
    return _salida("preparado", operacion_id=operacion_id,
                   elementos=[{"id": b["id"], "tipo": b.get("tipo"), "bytes": b.get("bytes")} for b in restaurables],
                   no_restaurables=no, bytes=sum(int(b.get("bytes") or 0) for b in restaurables),
                   efectos=[f"devuelve {len(restaurables)} elementos de la papelera {nombre_visible('de')} a su sitio",
                            "los «sin uso» vuelven a darse de alta en el catálogo (puede activar la sincronización)"],
                   confirmacion={"requerida": True, "huella": h, "confirmado": False})


def _traer(acompanante: dict) -> None:
    """Devuelve a su sitio, si no hay ya otro, algo que una limpieza se llevó a la papelera junto a un elemento."""
    origen, ruta = acompanante.get("papelera"), acompanante["ruta"]
    if origen and os.path.lexists(origen) and not os.path.lexists(ruta):
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        os.rename(origen, ruta)


def _completar(carpeta: str) -> list[str]:
    """Trae de la papelera lo que un repositorio devuelto compartía y se fue después con otro. Devuelve los archivos que
    siguen faltándole."""
    from . import limpieza, operaciones
    faltan = cache_hf.faltan(carpeta)
    if faltan:
        for op in reversed(operaciones._jsonl(operaciones._ruta())):
            if op.get("fuente") != "limpieza":
                continue
            for b in op.get("borrados") or []:
                for a in [b, *(b.get("acompanantes") or [])]:
                    if isinstance(a, dict) and str(a.get("ruta") or "").removesuffix(cache_hf.REFERENCIAS) in faltan \
                            and limpieza.dentro(a["ruta"]):
                        _traer(a)
    return sorted(set(cache_hf.faltan(carpeta).values()))


def limpieza_restaurar(datos) -> dict:
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "operacion_id", "confirmacion"}:
        return _salida("error", error={"codigo": "entrada", "mensaje": "campos: version_contrato, operacion_id, confirmacion?"})
    prep = limpieza_preparar(datos.get("operacion_id"))
    if prep["estado"] != "preparado" or "confirmacion" not in datos:
        return prep
    if error := _confirmado(datos["confirmacion"], prep["confirmacion"]["huella"], "limpieza.restaurar"):
        return {**prep, "estado": "error", "error": error}
    from . import limpieza, operaciones
    op = _operacion_limpieza(prep["operacion_id"])
    ids = {e["id"] for e in prep["elementos"]}
    hechos, fallos, error = [], [], None
    for b in op["borrados"]:
        if b.get("id") not in ids:
            continue
        try:
            if not limpieza.dentro(b["ruta"]):
                raise OSError(f"fuera de {nombre_visible('titulo')}/AI")
            os.makedirs(os.path.dirname(b["ruta"]), exist_ok=True)
            os.rename(b["papelera"], b["ruta"])
            for a in b.get("acompanantes") or []:   # su procedencia, sus otras partes y lo suyo del almacén común
                if isinstance(a, dict) and limpieza.dentro(a.get("ruta") or "") \
                        and (limpieza.acompana(a["ruta"], b["ruta"])
                             or cache_hf.nombra_comun(a["ruta"].removesuffix(cache_hf.REFERENCIAS))):
                    _traer(a)
            if b.get("tipo") == "sin_uso" and b.get("modelo_id") and isinstance(b.get("override"), dict):
                limpieza.reponer_override(b["modelo_id"], b["override"])
            if incompletos := _completar(b["ruta"]):
                motivo = idioma.texto("cache_restaurado_incompleto", archivos=", ".join(incompletos))
                fallos.append({"id": b["id"], "motivo": motivo})
                error = {"codigo": "incompleto", "mensaje": f"{os.path.basename(b['ruta'])}: {motivo}"}
                continue
            hechos.append(b["id"])
        except OSError as e:
            fallos.append({"id": b["id"], "motivo": e.strerror or type(e).__name__})
    operaciones.registrar_restauracion(prep["operacion_id"], hechos)
    return _salida("completado" if not fallos else "parcial", operacion_id=prep["operacion_id"], restaurados=hechos,
                   fallos=fallos, error=error, confirmacion={**prep["confirmacion"], "confirmado": True})


# ── Trabajos ──────────────────────────────────────────────────────────────────────────────────────────────
def ejecutar_trabajo(jid: str, *, trabajos_mod=None, **kw) -> dict:
    from . import procesos, trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(jid) or {}
    if t.get("tipo") not in (TIPO_MOTOR, TIPO_ACTUALIZACION) or t.get("estado") != "preparado":
        return {"job_id": jid, "estado": "ignorado"}
    pgid = os.getpgid(0)
    tm.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    meta = dict(t.get("meta") or {})
    try:
        r = (_trabajo_motor if t["tipo"] == TIPO_MOTOR else _trabajo_actualizacion)(jid, tm, **kw)
        meta.update(r.get("meta") or {})
        meta.update(fase="completado", paso="aplazado" if r.get("aplazado") else "completado",
                    aplazado=r.get("aplazado"))
        tm.actualizar(jid, estado="completado", meta=meta)
        return {"job_id": jid, "estado": "completado"}
    except Exception as e:   # noqa: BLE001
        meta.update(fase="fallido", paso="fallido",
                    error={"codigo": "ejecucion", "mensaje": str(e)[:300] if isinstance(e, RuntimeError) else type(e).__name__})
        tm.actualizar(jid, estado="fallido", meta=meta)
        return {"job_id": jid, "estado": "fallido"}


def estado(job_id, *, trabajos_mod=None) -> dict | None:
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") not in (TIPO_MOTOR, TIPO_ACTUALIZACION):
        return None
    meta = t.get("meta") or {}
    reg = t.get("estado")
    actual = {"preparado": "aceptado", "en_curso": "ejecutando"}.get(reg, reg)
    if reg == "en_curso" and not tm.vivo(t):
        actual = "fallido"
    return {"version_contrato": VERSION_CONTRATO, "job_id": t["id"], "tipo": t["tipo"], "estado": actual,
            "paso": meta.get("paso"), "progreso": None, "aplazado": meta.get("aplazado"), "vista_previa": None,
            "salidas": [], "de": meta.get("de"), "a": meta.get("a"), "prueba": meta.get("prueba"),
            "resultado": meta.get("resultado"), "cancelable": False, "error": meta.get("error")}


def cancelar(job_id, *, trabajos_mod=None) -> dict | None:
    e = estado(job_id, trabajos_mod=trabajos_mod)
    if e is None:
        return None
    return {**e, "error": {"codigo": "no_cancelable", "mensaje": "una vuelta atrás no se interrumpe a medias"}}


if __name__ == "__main__":
    import argparse
    a = argparse.ArgumentParser()
    a.add_argument("--job", required=True)
    ejecutar_trabajo(a.parse_args().job)
