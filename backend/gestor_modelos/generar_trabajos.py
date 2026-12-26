"""API de trabajos de generar: alta y lanzamiento, estado, salidas efímeras con su guardado y descarte, y cancelación."""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import re
import shutil
import subprocess
import time

from . import generar_construccion, idioma, motores, rutas, util
from .almacenamiento_config import aviso_sin_almacen
from .generar_procesos import _dentro
from .generar_reglas import (
    AQUI, EFIMERAS, ESTADOS_TERMINALES, INTERNOS, MAX_ARCHIVO_TRANSCRIPCION, MAX_TRANSCRIPCION, TEXTOS, TIPO, VERSION_CONTRATO,
    VIDA_EFIMERA_S, ErrorEntrada, FaltaComponente,
)
from .generar_validacion import validar

def _publica(receta: dict) -> dict:
    """La receta sin textos: lo único que va al registro de trabajos y a `trabajo estado`."""
    return {k: v for k, v in receta.items() if k not in TEXTOS and k not in INTERNOS}


# ── Contrato de salida ──────────────────────────────────────────────────────────────────────────────────────────
def _salida(estado: str, **campos) -> dict:
    sal = {"version_contrato": VERSION_CONTRATO, "job_id": None, "tipo": TIPO, "estado": estado, "paso": None,
           "cancelable": False, "progreso": {"hechos": None, "total": None, "unidad": "pasos"},
           "vista_previa": None, "salidas": [], "aplazado": None, "receta": None, "carpeta": None, "metricas": None,
           "efimero": False, "guardada": None, "efimera_huella": None,
           "red": {"usa": False, "proveedores": [], "peticiones_estimadas": 0,
                   "coste_conocido": "local: sin red ni coste de API"},
           "lee_llavero": False, "error": None,
           # Aditivo: si faltan componentes, el grupo de descarga ya preparado (una sola confirmación con
           # `generar componentes {grupo_id, confirmacion}`); si no, None.
           "componentes": None, "espera": None,
           "construccion": None}
    sal.update(campos)
    return sal


def _error(codigo: str, mensaje: str) -> dict:
    return _salida("error", error={"codigo": codigo, "mensaje": mensaje})


def iniciar(datos, *, lanzar=None, trabajos_mod=None, benchmark: bool = False) -> dict:
    """Valida, congela la receta, registra el trabajo y lanza su proceso; no espera al resultado. `benchmark`: la
    lanza una medida estándar de `benchmark-multimedia` (queda marcada para distinguirla de una generación
    normal)."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    try:
        receta, plantilla, recurso = validar(datos)
    except FaltaComponente as e:
        grupo = _grupo_para(datos)
        sal = {**_error(e.codigo, str(e)), "componentes": grupo}
        if grupo is not None:   # preparar el grupo consultó la API de HF (y puede leer su token del llavero)
            sal.update(red={"usa": True, "proveedores": ["hf"], "peticiones_estimadas": len(grupo.get("faltan") or []),
                            "coste_conocido": "consulta de metadatos de Hugging Face; nada se descarga sin confirmar"},
                       lee_llavero=bool(grupo.get("lee_llavero")))
        return sal
    except ErrorEntrada as e:
        return _error(e.codigo, str(e))
    if motores.binario(receta["motor_id"]) is None:
        ident, m = receta["motor_id"], motores.registro().get(receta["motor_id"]) or {}
        nombre = str(m.get("nombre") or ident)
        return {**_error("motor", idioma.texto("motor_desinstalado" if m.get("desinstalado") else "motor_falta_instalar",
                                               nombre=nombre)),
                "motor": {"id": ident, "nombre": nombre, "bytes": (m.get("desinstalado") or {}).get("bytes")}}
    if not os.path.isdir(rutas.NVME):
        return _error("nvme", f"{aviso_sin_almacen()}: no se genera nada hasta que vuelva")
    meta = {"receta": _publica(receta), "fase": "aceptado", "paso": "en cola",
            "progreso": {"hechos": None, "total": None, "unidad": "pasos"}, "vista_previa": None, "salidas": [],
            "aplazado": None, "error": None, "efimero": bool(receta.get("efimero")), "guardada": None,
            **({"benchmark_multimedia": True} if benchmark else {})}
    with contextlib.suppress(Exception):   # la caducidad de las efímeras nunca impide generar
        purgar_efimeras(trabajos_mod=tm)
    t = tm.registrar(TIPO, meta)
    jid = t["id"]
    carpeta = os.path.join(rutas.GENERACIONES, EFIMERAS, jid) if receta.get("efimero") else \
        os.path.join(rutas.GENERACIONES, receta["tipo"], time.strftime("%Y-%m-%d"), jid)
    os.makedirs(carpeta, mode=0o700)
    with util.abrir_privado(os.path.join(carpeta, "receta.json"), "w") as f:
        json.dump(receta, f, ensure_ascii=False, indent=1)
    meta["carpeta"] = carpeta
    tm.actualizar(jid, meta=meta)
    try:
        (lanzar or _lanzar)(jid)
    except Exception as e:   # noqa: BLE001
        meta.update(fase="fallido", error={"codigo": "trabajador", "mensaje": f"no arrancó ({type(e).__name__})"})
        tm.actualizar(jid, estado="fallido", meta=meta)
    return estado(jid, trabajos_mod=tm)


def _grupo_para(datos: dict) -> dict | None:
    """Prepara (sin descargar nada) el grupo de componentes que le faltan al modelo para esa plantilla. Lo que
    devuelve es lo mismo que `generar componentes {modelo, plantilla}`; la descarga exige su confirmación."""
    from . import componentes as comp
    try:
        pl = datos.get("plantilla") or {}
        if str(pl.get("id")).startswith("flujo-"):
            r = comp.componentes({"version_contrato": VERSION_CONTRATO, "lote": f"flujo:{pl['id']}"})
        else:
            r = comp.componentes({"version_contrato": VERSION_CONTRATO, "modelo": (datos.get("modelo") or {}).get("id"),
                                  "plantilla": {"id": pl.get("id"), "version": pl.get("version")}})
    except Exception:   # noqa: BLE001 — sin red o sin mapa: el error de falta sigue valiendo
        return None
    return {k: r.get(k) for k in ("estado", "grupo_id", "faltan", "bytes", "efectos", "confirmacion", "red",
                                  "lee_llavero", "error")} if r.get("estado") in ("preparado", "error") else None


def _lanzar(jid: str) -> None:
    """Proceso propio (sesión nueva) por «Acceso almacenamiento», que puede leer y escribir en el volumen."""
    lanzador = [rutas.ACCESO] if os.path.isfile(rutas.ACCESO) else []
    raiz = os.path.dirname(AQUI)
    env = {**os.environ, "PATH": rutas.PATH_COMPLETO,
           "PYTHONPATH": os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p)}
    subprocess.Popen([*lanzador, *rutas.orden_python("gestor_modelos.generar", "--job", jid)], cwd=rutas.cwd_seguro(),
                     env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)


def estado(job_id, *, trabajos_mod=None) -> dict | None:
    """`trabajo estado`: None si el trabajo no es de `generar` (lo despacha otro)."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") != TIPO:
        return None
    meta = t.get("meta") or {}
    reg = t.get("estado")
    actual = {"preparado": "aceptado", "en_curso": "ejecutando", "cancelando": "cancelando"}.get(reg, reg)
    error = meta.get("error")
    if reg in ("en_curso", "cancelando") and not tm.vivo(t):
        actual = "cancelado" if reg == "cancelando" else "fallido"
        error = error or ({"codigo": "cancelado", "mensaje": "cancelado"} if actual == "cancelado" else
                          {"codigo": "trabajador", "mensaje": "el proceso del trabajo terminó sin registrar su resultado"})
    # reloj: está arrancando; darlo por muerto lanzaría otro
    elif reg == "preparado" and time.time() - float(t.get("creado") or 0) > 120:
        actual, error = "fallido", error or {"codigo": "trabajador", "mensaje": "el proceso del trabajo no arrancó"}
    if actual not in ("aceptado", "ejecutando", "cancelando", *ESTADOS_TERMINALES):
        actual = "fallido"
    oido = _transcripcion(meta.get("salidas") or []) \
        if actual == "completado" and (meta.get("receta") or {}).get("modo") == "stt" else None
    construccion = generar_construccion.estado(meta.get("carpeta")) if (meta.get("receta") or {}).get("modo") == "piezas" else None
    return _salida(actual, job_id=str(job_id), construccion=construccion, paso=meta.get("paso"), **({"resultado": {"texto": oido}} if oido else {}),
                   cancelable=actual in ("aceptado", "ejecutando"),
                   progreso=meta.get("progreso") or {"hechos": None, "total": None, "unidad": "pasos"},
                   vista_previa=meta.get("vista_previa"), salidas=list(meta.get("salidas") or []),
                   aplazado=meta.get("aplazado"), receta=meta.get("receta"), carpeta=meta.get("carpeta"), espera=meta.get("espera"),
                   metricas=meta.get("metricas"), efimero=bool(meta.get("efimero")), guardada=meta.get("guardada"),
                   efimera_huella=_huella_efimera(t) if meta.get("efimero") and not meta.get("guardada")
                   and not meta.get("descartada") and actual in ESTADOS_TERMINALES and meta.get("carpeta") else None,
                   error=error)


def _transcripcion(salidas: list) -> str | None:
    """El texto que oyó una transcripción, para quien no puede abrir el archivo; recortado a `MAX_TRANSCRIPCION`."""
    ruta = next((s.get("ruta") for s in salidas if str(s.get("ruta") or "").endswith((".txt", ".json"))), None)
    try:
        with open(ruta or "", encoding="utf-8") as f:
            crudo = f.read(MAX_ARCHIVO_TRANSCRIPCION)
    except (OSError, UnicodeDecodeError):
        return None
    if ruta.endswith(".json"):
        try:
            crudo = json.loads(crudo).get("texto")
        except (ValueError, AttributeError):
            return None
    if not isinstance(crudo, str):
        return None
    return crudo if len(crudo) <= MAX_TRANSCRIPCION else crudo[:MAX_TRANSCRIPCION] + "…"


def _huella_efimera(t: dict) -> str:
    """La huella que confirma `generar guardar|descartar` de esta efímera: el trabajo, su carpeta y sus salidas."""
    meta = t.get("meta") or {}
    base = json.dumps({"job_id": t.get("id"), "carpeta": meta.get("carpeta"),
                       "salidas": sorted(str((s or {}).get("ruta")) for s in meta.get("salidas") or [])}, sort_keys=True)
    return "sha256:" + hashlib.sha256(base.encode()).hexdigest()


def _confirmar_efimera(datos: dict, t: dict, accion: str) -> dict | None:
    """La `confirmacion` debe valer para esta huella y llevar la firma de Brida, o la del operador para lo suyo."""
    from . import firmas
    conf, huella = datos.get("confirmacion"), _huella_efimera(t)
    if conf is not None and (not isinstance(conf, dict) or conf.get("confirmado") is not True
                             or conf.get("huella") != huella):
        return {"codigo": "confirmacion", "mensaje": "la confirmación no vale para esta efímera (efimera_huella)"}
    error = firmas.verificar(conf, accion=accion, huella=huella)
    if error is None and firmas.firmante(conf) == "operador" \
            and ((t.get("meta") or {}).get("receta") or {}).get("origen") != "operador":
        return {"codigo": "firma", "mensaje": "la clave de operador solo guarda o descarta sus generaciones de prueba "
                                              "(origen «operador»); esta es del usuario"}
    return error


def _efimera(jid, tm) -> tuple[dict | None, dict | None]:
    """El trabajo y su error si no es una efímera terminada y sin guardar cuya carpeta sigue en `.efimeras`."""
    t = tm.leer(str(jid or "")) if re.fullmatch(r"[0-9a-f]{6,32}", str(jid or "")) else None
    meta = (t or {}).get("meta") or {}
    raiz = os.path.realpath(os.path.join(rutas.GENERACIONES, EFIMERAS))
    carpeta = str(meta.get("carpeta") or "")
    if not t or t.get("tipo") != TIPO or not meta.get("efimero"):
        return None, {"codigo": "trabajo", "mensaje": "no es una generación efímera"}
    if meta.get("guardada") or meta.get("descartada"):
        return None, {"codigo": "estado", "mensaje": "ya se guardó o se descartó"}
    if t.get("estado") not in ESTADOS_TERMINALES:
        return None, {"codigo": "estado", "mensaje": "la generación aún no ha terminado"}
    if not os.path.isdir(carpeta) or os.path.islink(carpeta) or not _dentro(carpeta, raiz):
        return None, {"codigo": "carpeta", "mensaje": "su carpeta ya no está"}
    return t, None


def guardar(datos, *, trabajos_mod=None) -> dict:
    """`generar guardar --json-stdin` `{version_contrato, job_id}`: la salida efímera pasa a su carpeta de siempre
    (`generaciones/<tipo>/<fecha>/<job>`); desde entonces es una generación normal."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or set(datos) - {"version_contrato", "job_id", "confirmacion"} \
            or datos.get("version_contrato") != 1:
        return _salida("error", error={"codigo": "entrada", "mensaje": "campos: version_contrato, job_id, confirmacion?"})
    t, error = _efimera(datos.get("job_id"), tm)
    if error or (error := _confirmar_efimera(datos, t, "generar.guardar")):
        return _salida("error", job_id=datos.get("job_id"), error=error)
    meta = dict(t["meta"])
    origen = meta["carpeta"]
    fecha = time.strftime("%Y-%m-%d", time.localtime(float(t.get("creado") or time.time())))
    destino = os.path.join(rutas.GENERACIONES, (meta.get("receta") or {}).get("tipo") or "otros", fecha, t["id"])
    if os.path.lexists(destino):
        return _salida("error", job_id=t["id"], error={"codigo": "destino", "mensaje": "ya existe su carpeta definitiva"})
    os.makedirs(os.path.dirname(destino), exist_ok=True)
    os.rename(origen, destino)
    cambiar = lambda r: (destino + r[len(origen):]) if isinstance(r, str) and r.startswith(origen + os.sep) else r  # noqa: E731
    meta["salidas"] = [{**s, "ruta": cambiar(s.get("ruta"))} for s in meta.get("salidas") or []]
    if isinstance(meta.get("vista_previa"), dict):
        meta["vista_previa"] = {**meta["vista_previa"], "ruta": cambiar(meta["vista_previa"].get("ruta"))}
    # E2E: la receta del disco también apunta a la carpeta nueva; la galería lee el disco.
    ruta_receta = os.path.join(destino, "receta.json")
    receta = util.leer_json(ruta_receta, None)
    if isinstance(receta, dict) and isinstance(receta.get("salidas"), list):
        receta["salidas"] = [{**s, "ruta": cambiar(s.get("ruta"))} if isinstance(s, dict) else s
                             for s in receta["salidas"]]
        with util.abrir_privado(ruta_receta, "w") as f:
            json.dump(receta, f, ensure_ascii=False, indent=1)
    meta.update(carpeta=destino, guardada=time.strftime("%F %T"))
    tm.actualizar(t["id"], meta=meta)
    return estado(t["id"], trabajos_mod=tm)


def hacer_sitio(datos, *, trabajos_mod=None) -> dict:
    """`generar sitio --json-stdin` `{version_contrato, job_id, modelos}`: la persona acepta apagar esos modelos para que quepa una
    creación que espera memoria. Solo valen los que la propia espera nombra; los apaga la creación cuando dejan de contestar."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    modelos = datos.get("modelos") if isinstance(datos, dict) else None
    if not isinstance(datos, dict) or set(datos) != {"version_contrato", "job_id", "modelos"} or datos["version_contrato"] != 1 \
            or not isinstance(modelos, list) or not modelos or not all(isinstance(m, str) for m in modelos):
        return _salida("error", error={"codigo": "entrada", "mensaje": "campos: version_contrato, job_id, modelos"})
    t = tm.leer(str(datos["job_id"])) or {}
    meta = dict(t.get("meta") or {})
    espera = meta.get("espera") or {}
    ocupantes = {o.get("id"): o.get("nombre") for o in espera.get("ocupantes") or []}
    if t.get("tipo") != TIPO or t.get("estado") != "en_curso" or not set(modelos) <= set(ocupantes) or not espera.get("apagar"):
        return _salida("error", job_id=t.get("id"), error={"codigo": "estado", "mensaje": idioma.texto("generar_sin_espera")})
    tm.actualizar(t["id"], meta={**meta, "hacer_sitio": [{"id": m, "nombre": ocupantes[m] or m} for m in modelos]})
    return estado(t["id"], trabajos_mod=tm)


def descartar(datos, *, trabajos_mod=None) -> dict:
    """`generar descartar --json-stdin` `{version_contrato, job_id}`: borra la salida efímera sin guardar."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    if not isinstance(datos, dict) or set(datos) - {"version_contrato", "job_id", "confirmacion"} \
            or datos.get("version_contrato") != 1:
        return _salida("error", error={"codigo": "entrada", "mensaje": "campos: version_contrato, job_id, confirmacion?"})
    t, error = _efimera(datos.get("job_id"), tm)
    if error or (error := _confirmar_efimera(datos, t, "generar.descartar")):
        return _salida("error", job_id=datos.get("job_id"), error=error)
    return _descartar(t, tm)


def _descartar(t: dict, tm) -> dict:
    meta = dict(t["meta"])
    shutil.rmtree(meta["carpeta"], ignore_errors=True)
    meta.update(salidas=[], vista_previa=None, carpeta=None, descartada=time.strftime("%F %T"))
    tm.actualizar(t["id"], meta=meta)
    return estado(t["id"], trabajos_mod=tm)


def purgar_efimeras(*, trabajos_mod=None, ahora=None, vida_s: float = VIDA_EFIMERA_S) -> list[str]:
    """Descarta las efímeras terminadas, sin guardar y con más de `vida_s`; devuelve sus job_id."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    limite = (ahora or time.time()) - vida_s
    hechas = []
    for t in tm.listar():
        meta = t.get("meta") or {}
        if t.get("tipo") == TIPO and meta.get("efimero") and not meta.get("guardada") and not meta.get("descartada") \
                and t.get("estado") in ESTADOS_TERMINALES and float(t.get("actualizado") or t.get("creado") or 0) < limite:  # reloj: sin saber su edad no se borra
            # La caducidad no la inicia el usuario: no pide confirmación ni firma (es lo que se eligió al pedirla).
            viva, error = _efimera(t["id"], tm)
            if error is None and _descartar(viva, tm).get("error") is None:
                hechas.append(t["id"])
    return hechas


def cancelar(job_id, *, trabajos_mod=None) -> dict | None:
    """Cancela SOLO este trabajo: el proceso lo ve en su siguiente comprobación (≤1 s), interrumpe su prompt en
    ComfyUI (o el grupo de MFLUX) y apaga su servidor. Lo parcial se queda; borrarlo es `limpieza`, con
    huella."""
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") != TIPO:
        return None
    if t.get("estado") in ESTADOS_TERMINALES:
        sal = estado(job_id, trabajos_mod=tm)
        sal["error"] = {"codigo": "terminal", "mensaje": "el trabajo ya terminó"}
        return sal
    meta = dict(t.get("meta") or {})
    meta["cancelacion_solicitada"] = True
    if t.get("estado") == "preparado" or not tm.vivo(t):
        meta.update(fase="cancelado", paso="cancelado", error={"codigo": "cancelado", "mensaje": "cancelado"})
        tm.actualizar(str(job_id), estado="cancelado", meta=meta)
    else:
        tm.actualizar(str(job_id), estado="cancelando", meta=meta)
    return estado(job_id, trabajos_mod=tm)
