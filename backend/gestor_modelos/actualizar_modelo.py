"""Aplicar una actualización de `actualizaciones`.

- `actualizar-modelo --json-stdin` con `{"version_contrato":1,"modelo_id"}`: prepara el plan (sin descargar nada) y
  devuelve la huella. Con `"confirmacion":{"confirmado":true,"huella"}` lo ejecuta: un trabajo `actualizar_modelo`
  en el registro común, que recorre la cola de descargas de siempre (rangos, SHA-256, acceso al disco de datos).
- La revisión nueva SUSTITUYE la entrada del catálogo con el MISMO id y conserva el contexto, el motor elegido y los
  ajustes (`alta.actualizar`). Se prueba con ese motor y ese contexto. Si pasa, la anterior sigue en disco y la app
  ofrece borrarla con huella (`actualizar-modelo borrar-anterior --json-stdin`); si falla, se vuelve sola a la
  anterior (`revertido`); si se aplaza, la reintenta el vigilante.
- En HF solo se bajan los blobs que cambian: los demás se reutilizan de la caché. En Civitai la versión nueva va
  junto a la anterior, nunca encima.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import time

from . import bibliotecas, cache_hf, equipo_remoto, idioma, limpieza, rutas, trabajos, util

VERSION_CONTRATO = 1
ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:-]{0,99}\Z")
RE_SHA = re.compile(r"[0-9a-f]{64}")
RE_COMMIT = re.compile(r"[0-9a-f]{40}")
CONSERVADOS = ("contexto", "contexto_max", "ventana_harness", "compactar_en", "parallel_slots", "razonamiento",
               "imponer", "vision", "kv_kib_por_token", "espera_s", "compartido")
MAPA_COLA = {"en cola": "aceptado", "preparando": "descargando", "descargando": "descargando",
             "verificando": "verificando", "probando": "probando", "hecho": "completado", "fallo": "fallido",
             "cancelado": "cancelado", "pendiente": "completado"}
TERMINALES = ("completado", "fallido", "cancelado")
ARRANQUE_S = 120   # un trabajo que no ha empezado en este tiempo ya no va a empezar
EFECTOS = (
    "descarga a la raíz de datos los archivos que cambian (los iguales se reutilizan de la caché)",
    "prueba con el mismo motor y el mismo contexto; si falla, se mantiene la revisión anterior",
    "si pasa: la entrada del catálogo se sustituye con el mismo id (puede activar la sincronización existente)",
    "la revisión anterior se queda en disco hasta que se borre con su propia confirmación",
)


def _propagacion_desconocida() -> dict:
    return {"automatizacion": "ai.gestor-modelos-app.modelos-autodetectar → modelos-sincronizar", "estado": "desconocido",
            "destinos": equipo_remoto.destinos(), "iniciada_por_app": False}


def _sal(estado="error", **campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": estado, "error": None, **campos}


def _fallo(codigo, mensaje, **campos) -> dict:
    return _sal("error", error={"codigo": codigo, "mensaje": mensaje}, **campos)


def _huella(obj) -> str:
    return hashlib.sha256(json.dumps(obj, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()


def _b18(modelo_id: str) -> dict | None:
    from . import actualizaciones
    cache = util.leer_json(actualizaciones.CACHE, {}) or {}
    return next((m for m in cache.get("modelos") or [] if isinstance(m, dict) and m.get("id") == modelo_id), None)


def _snapshot(repo: str, sha: str) -> str:
    return bibliotecas.snapshot(repo, sha)


def _info_hf_real(repo, revision):
    from . import credenciales, explorar
    p = explorar._Plazo(explorar.PLAZO_TOTAL_S)
    abrir = lambda url, t, s: explorar._abrir_plazo(url, t, p, s)
    try:
        return explorar._info_hf(abrir, repo, revision, None, p)
    except Exception:   # noqa: BLE001 — gated: una vez con la cuenta del Llavero
        token = credenciales.leer("hf")
        if not token:
            raise
        p2 = explorar._Plazo(explorar.PLAZO_TOTAL_S)
        return explorar._info_hf(lambda url, t, s: explorar._abrir_plazo(url, t, p2, s), repo, revision, token, p2)


def _version_cv_real(version_id):
    from . import explorar
    p = explorar._Plazo(explorar.PLAZO_TOTAL_S)
    return explorar._detalle_cv(lambda url, t, s: explorar._abrir_plazo(url, t, p, s), "model-versions",
                                version_id, None, p)


def _plan_hf(modelo_id, m, info_hf):
    over = (util.leer_json(rutas.OVERRIDES, {}) or {}).get(modelo_id)
    if not isinstance(over, dict):
        return None, _fallo("no_soportado", "solo se actualizan en el sitio los modelos que dio de alta el gestor")
    repo, de, a = m["instalado"]["repo"], m["instalado"]["revision"], (m.get("disponible") or {}).get("revision")
    if not RE_COMMIT.fullmatch(str(a or "")):
        return None, _fallo("b18", "la comprobación no da una revisión nueva válida")
    viejo = _snapshot(repo, de)
    instalados = list((over.get("origen_descarga") or {}).get("archivos") or [])
    if not instalados and os.path.isdir(viejo):
        instalados = sorted(os.path.relpath(os.path.join(r, n), viejo) for r, _, ns in os.walk(viejo) for n in ns)
    info = info_hf(repo, a)
    if info.get("sha") != a:
        return None, _fallo("b18", "el Hub ya no da esa revisión: vuelve a comprobar las actualizaciones")
    remotos = {x["ruta"]: x for x in info.get("archivos") or []}
    from . import mejoras_modelo
    faltan = [r for r in instalados if r not in remotos]
    # Una pieza que la persona activó y la versión nueva ya no trae se retira: no impide actualizar.
    retiradas = sorted(mejoras_modelo.opcionales(modelo_id, faltan))
    faltan = [r for r in faltan if r not in retiradas]
    if [r for r in faltan if r.endswith((".safetensors", ".gguf"))]:
        return None, _fallo("incompatible", "la revisión nueva ya no trae los mismos pesos: " + ", ".join(faltan[:5]))
    archivos = []
    for r in instalados:
        if r not in remotos:
            continue
        sha = (remotos[r].get("sha256") or "").lower() or None
        local = cache_hf.sha256_de(os.path.join(viejo, r)) if os.path.lexists(os.path.join(viejo, r)) else None
        archivos.append({"nombre": r, "bytes": remotos[r].get("tam"), "sha256": sha,
                         "reutilizado": bool(sha and local and sha == local)})
    pesos = lambda lista: sum(int(x.get("bytes") or 0) for x in lista if x["nombre"].endswith((".safetensors", ".gguf")))
    viejos_bytes = sum(os.path.getsize(os.path.join(viejo, x["nombre"])) for x in archivos
                       if x["nombre"].endswith((".safetensors", ".gguf")) and os.path.exists(os.path.join(viejo, x["nombre"])))
    nuevos = pesos(archivos)
    cabe = True if viejos_bytes and nuevos <= viejos_bytes * 1.05 else None
    plan = {"modelo_id": modelo_id, "origen": "huggingface", "repo": repo, "de": {"revision": de},
            "a": {"revision": a}, "archivos": archivos,
            "bytes_a_descargar": sum(int(x.get("bytes") or 0) for x in archivos if not x["reutilizado"]),
            "destino": _snapshot(repo, a), "cabe_ahora": cabe,
            "motivo_memoria": "los pesos nuevos no pesan más que los instalados" if cabe else
            "los pesos cambian de tamaño: lo decide la prueba (nunca desplaza a otro modelo)"}
    conserva = {"contexto": over.get("contexto"), "motor_elegido": over.get("motor_elegido") or over.get("motor"),
                "ajustes": sorted(k for k in CONSERVADOS if k in over)}
    avisos = [idioma.texto("mejora_no_viene", archivo=os.path.basename(r)) for r in retiradas]
    return {"plan": plan, "conserva": conserva, "anterior": {"revision": de, "ruta": viejo},
            "efectos": avisos + list(EFECTOS)}, None


def _plan_cv(modelo_id, m, version_cv):
    from . import actualizaciones
    inst = m["instalado"]
    sidecar = next((sc for sc in actualizaciones._sidecars_civitai()
                    if sc.get("modelo_id") == inst["modelo_id"] and sc.get("version_id") == inst["version_id"]), None)
    if not sidecar:
        return None, _fallo("b18", "no encuentro el recurso instalado de Civitai")
    nueva = (m.get("disponible") or {}).get("version_id")
    v = version_cv(nueva)
    from .explorar import _vetado
    if _vetado(v, (v or {}).get("model"), adultos=True):
        return None, _fallo("no_disponible", "esa versión ya no se ofrece")
    principal = next((f for f in v.get("files") or [] if isinstance(f, dict) and f.get("primary")),
                     (v.get("files") or [None])[0])
    if not isinstance(principal, dict):
        return None, _fallo("b18", "la versión nueva no tiene archivo")
    anterior = os.path.join(os.path.dirname(sidecar["_ruta"]), sidecar.get("archivo") or "")
    sha = str((principal.get("hashes") or {}).get("SHA256") or "").lower()
    plan = {"modelo_id": modelo_id, "origen": "civitai", "de": {"version_id": inst["version_id"]},
            "a": {"version_id": nueva}, "archivos": [{"nombre": principal.get("name"),
                                                     "bytes": round((principal.get("sizeKB") or 0) * 1000) or None,
                                                     "sha256": sha if RE_SHA.fullmatch(sha) else None,
                                                     "reutilizado": False}],
            "bytes_a_descargar": round((principal.get("sizeKB") or 0) * 1000) or None,
            "destino": os.path.dirname(anterior), "cabe_ahora": None, "motivo_memoria": "recurso sin motor"}
    return {"plan": plan, "conserva": None, "anterior": {"version_id": inst["version_id"], "ruta": anterior}}, None


def preparar(datos, *, info_hf=None, version_cv=None) -> dict:
    modelo_id = (datos or {}).get("modelo_id") if isinstance(datos, dict) else None
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO or not ID.fullmatch(
            str(modelo_id or "")):
        return _fallo("entrada", "falta un modelo_id válido")
    m = _b18(modelo_id)
    if not m:
        return _fallo("b18", "ese modelo no está en la última comprobación de actualizaciones")
    if m.get("estado") != "actualizacion":
        return _fallo("al_dia", f"no hay actualización disponible (estado: {m.get('estado')})")
    try:
        r, err = (_plan_hf(modelo_id, m, info_hf or _info_hf_real) if m["origen"] == "huggingface"
                  else _plan_cv(modelo_id, m, version_cv or _version_cv_real))
    except Exception as e:   # noqa: BLE001
        return _fallo("red", f"no se pudo preparar ({type(e).__name__})")
    if err:
        return err
    huella = _huella({"plan": {k: r["plan"][k] for k in ("modelo_id", "origen", "de", "a")},
                      "archivos": [(x["nombre"], x["sha256"]) for x in r["plan"]["archivos"]]})
    r.setdefault("efectos", list(EFECTOS))
    return _sal("preparado", **r, propagacion=_propagacion_desconocida(),
                confirmacion={"requerida": True, "huella": huella, "confirmado": False})


def cerrojo() -> str:
    """El de empezar a cambiar un modelo: lo comparten actualizar, volver atrás y activar o quitar una mejora."""
    return rutas.estado("actualizar-modelo.lock")


def en_marcha(modelo_id, descargas_mod=None) -> bool:
    """Si se está actualizando o volviendo a la versión anterior. De actualizar manda la fila de la cola y no el registro:
    al reintentar una descarga o restaurar un modelo solo hay fila."""
    from . import descargas, reversibles
    vivos = [t for t in trabajos.listar() if (t.get("meta") or {}).get("modelo_id") == modelo_id
             and t.get("estado") in ("preparado", "en_curso", "cancelando")]
    if any(t.get("tipo") == reversibles.TIPO_ACTUALIZACION
           # reloj: está arrancando; darlo por muerto lanzaría otro
           and (trabajos.vivo(t) or t["estado"] == "preparado" and time.time() - t["creado"] < ARRANQUE_S) for t in vivos):
        return True
    try:
        return any((x.get("entrada") or {}).get("actualiza") == modelo_id and MAPA_COLA.get(x.get("estado")) not in TERMINALES
                   for x in (descargas_mod or descargas).cola())
    except rutas.VolumenCaido:   # sin la cola solo queda lo que diga el registro
        return any(t.get("tipo") == "actualizar_modelo" for t in vivos)


def ocupado_por_otro(modelo_id, dm=None) -> dict | None:
    """La respuesta de «ocupado» si el modelo ya tiene otro cambio en marcha o una mejora esperando."""
    from . import mejoras_modelo
    if en_marcha(modelo_id, dm):
        return _fallo("ocupado", "ya hay una actualización de este modelo en marcha")
    if mejoras_modelo.espera_o_en_marcha(modelo_id, dm):
        return _fallo("ocupado", idioma.texto("mejora_en_actualizacion"))
    return None


def ejecutar(datos, *, info_hf=None, version_cv=None, descargas_mod=None, pid=None) -> dict:
    from . import descargas
    dm = descargas_mod or descargas
    sal = preparar(datos, info_hf=info_hf, version_cv=version_cv)
    if sal["estado"] != "preparado":
        return sal
    conf = datos.get("confirmacion") if isinstance(datos.get("confirmacion"), dict) else {}
    if conf.get("confirmado") is not True or conf.get("huella") != sal["confirmacion"]["huella"]:
        return {**_fallo("confirmacion", "confirmación no ligada a este plan (o el plan cambió)"),
                "confirmacion": sal["confirmacion"]}
    from . import firmas
    if error_firma := firmas.verificar(conf, accion="actualizar_modelo.ejecutar", huella=sal["confirmacion"]["huella"]):
        return {**_fallo("firma", error_firma["mensaje"]), "confirmacion": sal["confirmacion"]}
    plan = sal["plan"]
    if plan["origen"] == "huggingface":
        entrada = {"origen": "hf", "repo": plan["repo"], "revision": plan["a"]["revision"],
                   "actualiza": plan["modelo_id"], "archivos_fijos": [x["nombre"] for x in plan["archivos"]]}
    else:
        entrada = {"origen": "civitai", "version": plan["a"]["version_id"], "actualiza": plan["modelo_id"],
                   "anterior": sal["anterior"]}
    with util.cerrojo(cerrojo()):
        if ocupado := ocupado_por_otro(plan["modelo_id"], dm):   # dos peticiones a la vez: decide el cerrojo
            return ocupado
        t = dm.encolar(entrada, {"que": f"actualizar {plan['modelo_id']}", "bytes": plan["bytes_a_descargar"]})
        meta = {"id": t["id"], "modelo_id": plan["modelo_id"], "fase": "aceptado", "plan": plan,
                "conserva": sal["conserva"], "anterior": sal["anterior"], "huella": sal["confirmacion"]["huella"],
                "efectos": sal["efectos"]}
        trabajos.registrar("actualizar_modelo", meta, pid=pid or os.getpid())
        trabajos.iniciar(t["id"], pid=pid or os.getpid())
    dm.lanzar_trabajador()
    sal_e = estado(t["id"], descargas_mod=dm)
    sal_e["confirmacion"] = {**sal["confirmacion"], "confirmado": True}
    return sal_e


def huella_borrado(modelo_id, anterior: dict, bytes_) -> str:
    return _huella({"modelo_id": modelo_id, "anterior": anterior, "bytes": bytes_})


def _bytes_de(ruta: str) -> int:
    if os.path.isfile(ruta):
        return os.path.getsize(ruta)
    total = 0
    for r, _, ns in os.walk(ruta):
        for n in ns:
            try:
                total += os.path.getsize(os.path.realpath(os.path.join(r, n)))
            except OSError:
                pass
    return total


def estado(job_id, *, descargas_mod=None) -> dict | None:
    from . import descargas
    dm = descargas_mod or descargas
    t = trabajos.leer(str(job_id))
    if not t or t.get("tipo") != "actualizar_modelo":
        return None
    meta = dict(t.get("meta") or {})
    cola = next((x for x in dm.cola() if str(x.get("id")) == str(job_id)), {})
    actual = MAPA_COLA.get(cola.get("estado")) or meta.get("fase") or "aceptado"
    if t.get("estado") in ("cancelado", "fallido", "completado"):
        actual = t["estado"]
    sal = _sal(actual, job_id=str(job_id), tipo="actualizar_modelo", modelo_id=meta.get("modelo_id"),
               paso=cola.get("mensaje") or meta.get("paso"), plan=meta.get("plan"), conserva=meta.get("conserva"),
               efectos=list(meta.get("efectos") or []), propagacion=_propagacion_desconocida(),
               anterior=meta.get("anterior_final"), revertido=bool(meta.get("revertido")),
               aplazado=meta.get("aplazado"), cancelable=False)
    if cola:
        sal["revertido"] = bool(cola.get("revertido")) or sal["revertido"]
        if cola.get("estado") == "pendiente":
            sal["aplazado"] = {"motivo": cola.get("mensaje")}
        elif cola.get("estado") == "hecho":
            ant = dict(meta.get("anterior") or {})
            if ant.get("ruta") and os.path.lexists(ant["ruta"]):
                b = _bytes_de(ant["ruta"])
                sal["anterior"] = {**ant, "bytes": b, "borrable": _montada(ant["ruta"]) is None,
                                   "huella_borrado": huella_borrado(meta.get("modelo_id"), ant, b)}
        sal["cancelable"] = cola.get("estado") in ("en cola", "preparando", "descargando")
    if actual == "fallido":
        sal["error"] = ({"codigo": "prueba", "mensaje": "la revisión nueva no pasó la prueba; se mantiene la anterior"}
                        if sal["revertido"] else {"codigo": "descarga", "mensaje": "la actualización no se completó; "
                                                  "el paso trae el detalle"})
    # Como `plan ejecutar`: el registro guarda el final aunque la cola lo olvide a
    # las 24 h.
    if cola and (actual in TERMINALES or actual != meta.get("fase")):
        nuevo = actual if actual in TERMINALES else t.get("estado")
        meta.update(fase=actual, paso=sal["paso"], revertido=sal["revertido"], aplazado=sal["aplazado"],
                    anterior_final=sal["anterior"])
        try:
            trabajos.actualizar(str(job_id), estado=nuevo, meta=meta)
        except Exception:   # noqa: BLE001
            pass
    return sal


def cancelar(job_id, *, descargas_mod=None) -> dict | None:
    from . import descargas
    dm = descargas_mod or descargas
    sal = estado(job_id, descargas_mod=dm)
    if sal is None:
        return None
    if not sal["cancelable"]:
        sal["error"] = {"codigo": "terminal" if sal["estado"] in TERMINALES else "cancelacion_no_segura",
                        "mensaje": "el trabajo ya terminó" if sal["estado"] in TERMINALES
                        else "en prueba o escritura no se cancela; espere a que termine"}
        return sal
    dm.cancelar(str(job_id))   # quien descarga es el trabajador de la cola: lo para su propia cancelación
    # El PID del registro es el de la orden que lo lanzó (ya terminada): no hay nada que señalizar.
    t = trabajos.leer(str(job_id)) or {}
    trabajos.actualizar(str(job_id), estado="cancelado", meta={**(t.get("meta") or {}), "fase": "cancelado"})
    return estado(job_id, descargas_mod=dm)


# ── Borrar la anterior (solo con huella; nunca sola) ──────────────────────────────────────────────────────────
def _en_uso(ruta: str) -> bool:
    """¿La nombran el catálogo, los overrides o el registro de servicios? (la misma idea que `almacenamiento`)."""
    for fuente in (rutas.CATALOGO, rutas.OVERRIDES, rutas.SERVICIOS):
        try:
            with open(fuente, encoding="utf-8", errors="replace") as f:
                if ruta in f.read():
                    return True
        except OSError:
            continue
    return False


def _montada(ruta: str) -> str | None:
    """Por qué no se puede borrar la anterior: la enlaza, la nombra o la tiene abierta algo de fuera de la caché."""
    try:
        blobs = cache_hf.solo_de(ruta) if os.path.basename(os.path.dirname(ruta)) == "snapshots" else ()
    except OSError as e:
        return idioma.texto("cache_uso_desconocido", causa=str(e.strerror or e))
    return limpieza.motivo_en_uso(ruta, blobs)


def borrar_anterior(datos, *, ejecutar_borrado=True) -> dict:
    modelo_id = (datos or {}).get("modelo_id") if isinstance(datos, dict) else None
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO or not ID.fullmatch(
            str(modelo_id or "")):
        return _fallo("entrada", "falta un modelo_id válido")
    hecho = next((t for t in sorted(trabajos.listar(), key=lambda x: -float(x.get("actualizado") or 0))
                  if t.get("tipo") == "actualizar_modelo" and (t.get("meta") or {}).get("modelo_id") == modelo_id
                  and t.get("estado") == "completado" and (t.get("meta") or {}).get("anterior_final")), None)
    if not hecho:
        return _fallo("sin_anterior", "no hay una actualización completada de este modelo con la anterior en disco")
    ant = dict(hecho["meta"]["anterior_final"])
    ruta = str(ant.get("ruta") or "")
    pedido = {k: datos.get(k) for k in ("revision", "version_id") if datos.get(k) is not None}
    if pedido and any(ant.get(k) != v for k, v in pedido.items()):
        return _fallo("entrada", "esa no es la revisión anterior de este modelo")
    # Solo dentro de una caché de HF (una instantánea) o un archivo de Civitai de la carpeta de imagen de la persona.
    es_snapshot = any(re.fullmatch(re.escape(os.path.realpath(hub)) + r"/models--[\w.-]+--[\w.-]+/snapshots/[0-9a-f]{40}",
                                   os.path.realpath(ruta)) for hub in bibliotecas.hubs())
    es_civitai = os.path.isfile(ruta) and any(
        os.path.realpath(ruta).startswith(os.path.realpath(b.imagen) + os.sep) for b in bibliotecas.todas())
    if not (es_snapshot or es_civitai):
        return _fallo("ruta", "la anterior no está donde se espera: no se borra nada")
    if not os.path.lexists(ruta):
        return _fallo("sin_anterior", "la anterior ya no está en disco")
    if _en_uso(ruta):
        return _fallo("en_uso", "la anterior la sigue usando una entrada o un servicio: no se borra")
    try:
        if es_snapshot and cache_hf.abre_imagen(ruta):
            return _fallo("en_uso", idioma.texto("cache_revision_en_imagen"))
        if motivo := _montada(ruta):
            return _fallo("en_uso", motivo)
    except OSError as e:
        return _fallo("en_uso", idioma.texto("cache_uso_desconocido", causa=str(e.strerror or e)))
    b = _bytes_de(ruta)
    # La misma huella que ofreció `estado()`: modelo, revisión anterior, su ruta y sus bytes actuales.
    huella = huella_borrado(modelo_id, {k: v for k, v in ant.items() if k not in ("bytes", "borrable", "huella_borrado")},
                            b)
    sal = _sal("preparado", modelo_id=modelo_id, anterior={**{k: v for k, v in ant.items()
                                                               if k not in ("borrable", "huella_borrado")}, "bytes": b},
               confirmacion={"requerida": True, "huella": huella, "confirmado": False}, borrado=None)
    conf = datos.get("confirmacion") if isinstance(datos.get("confirmacion"), dict) else {}
    if conf.get("confirmado") is not True or conf.get("huella") != huella:
        return {**sal, "estado": "error", "error": {"codigo": "confirmacion",
                                                    "mensaje": "confirme el borrado de la revisión anterior"}}
    from . import firmas
    if error_firma := firmas.verificar(conf, accion="actualizar_modelo.borrar_anterior", huella=huella):
        return {**sal, "estado": "error", "error": error_firma}
    if not ejecutar_borrado:
        return sal
    # Otra vez, justo antes de quitarla: mientras la persona confirmaba, algo pudo empezar a usarla.
    if motivo := _montada(ruta):
        return _fallo("en_uso", motivo)
    borradas, liberados = [], b
    if es_snapshot:
        repo_dir = os.path.dirname(os.path.dirname(os.path.realpath(ruta)))
        blobs = cache_hf.blobs_de(ruta)
        tamanos = {os.path.realpath(x): os.path.getsize(x) for x in blobs if os.path.exists(x)}
        shutil.rmtree(ruta)
        borradas += [ruta, *cache_hf.retirar_sueltos(repo_dir, blobs)]
        liberados = sum(tamanos.get(x, 0) for x in borradas)   # lo que comparte con otra revisión o repositorio sigue ahí
    else:
        for r in (ruta, ruta + ".civitai.json", ruta + ".hf.json"):
            if os.path.isfile(r):
                os.remove(r)
                borradas.append(r)
    meta = dict(hecho["meta"])
    meta["anterior_final"] = None
    meta["anterior_borrada"] = {"rutas": borradas, "bytes_liberados": liberados}
    trabajos.actualizar(hecho["id"], meta=meta)
    from . import descargas
    return {**sal, "estado": "borrado", "confirmacion": {**sal["confirmacion"], "confirmado": True},
            "borrado": {"rutas": [descargas.ruta_visible(x) for x in borradas], "bytes_liberados": liberados}}
