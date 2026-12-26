"""Ejecutar un plan confirmado revalidándolo, con un solo ID de cola y trabajo común.

El plan se valida y se consume con `planes` (un solo uso, 15 min, hash). El trabajo NO tiene segunda
cola: se encola en `descargas` y su mismo `id` se registra en `trabajos` con PID y marca de inicio.
Sin señal verificable, la propagación es `desconocido` y nunca se promete `en_curso`/`completada`.
Las cinco órdenes de ajuste existentes solo se exponen como acción explícita con confirmación y
`propagacion=desconocido`: no generan plan local y jamás se invocan en pruebas (el runner es una costura).
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess

from . import equipo_remoto, planes, rutas, trabajos
from gestor_modelos.almacenamiento_config import aviso_sin_almacen

VERSION_CONTRATO = 1
AUTOMATIZACION = "ai.gestor-modelos-app.modelos-autodetectar → modelos-sincronizar"


def propagacion_desconocida() -> dict:
    return {
        "automatizacion": AUTOMATIZACION,
        "estado": "desconocido",
        "destinos": equipo_remoto.destinos(),
        "iniciada_por_app": False,
    }


ESTADOS = (
    "aceptado",
    "preparando",
    "descargando",
    "verificando",
    "instalando_motor",
    "probando",
    "alta",
    "propagando",
    "completado",
    "fallido",
    "cancelando",
    "cancelado",
)
NO_CANCELABLES = (
    "alta",
    "propagando",
    "completado",
    "fallido",
    "cancelado",
    "cancelando",
)
MAPA_COLA = {
    "en cola": "aceptado",
    "preparando": "preparando",
    "descargando": "descargando",
    "verificando": "verificando",
    "probando": "probando",
    "hecho": "completado",
    "instalando_motor": "instalando_motor",
    "alta": "alta",
    "propagando": "propagando",
    "fallo": "fallido",
    "cancelado": "cancelado",
    # Descargado y con la prueba aplazada (memoria ocupada por un modelo en uso); el vigilante la reintenta.
    "pendiente": "probando",
}
# La prueba aplazada se reintenta sola (mismo mecanismo que `trabajo`
# probar_pendientes).
REINTENTO = {
    "automatico": True,
    "quien": "modelos-vigilante",
    "cada_s": 600,
    "condicion": "ningún modelo respondiendo",
}
TERMINALES = ("completado", "fallido", "cancelado")
FASES_TRANSFERENCIA = ("aceptado", "preparando", "descargando", "verificando")
AJUSTES = {
    "contexto": (("ident", r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}"), ("tokens", r"\d{1,7}")),
    "razonamiento": (
        ("ident", r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}"),
        ("nivel", r"(?:auto|off|low|medium|high)"),
    ),
    "motor": (
        ("ident", r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}"),
        ("motor", r"[a-z][a-z0-9_-]{0,31}"),
    ),
    "imponer": (("ident", r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}"), ("valor", r"on|off")),
    "activar": (("repo", r"[A-Za-z0-9_.-]{1,80}/[A-Za-z0-9_.-]{1,80}"),),
    # Valores por defecto de carga de llama.cpp (Flash Attention y capas en la GPU).
    "flash": (("ident", r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}"), ("valor", r"on|off|auto")),
    "capas": (("ident", r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}"), ("valor", r"\d{1,3}")),
    "puerto": (("ident", r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}"), ("puerto", r"(?:auto|\d{1,5})")),
    "rango-puertos": (("inicio", r"\d{1,5}"), ("fin", r"\d{1,5}")),
}
# Parámetros de las formas existentes del CLI; nunca se ejecutan desde una prueba.
ARGUMENTOS_AJUSTE = {
    "contexto": ("contexto", "ident", "tokens"),
    "razonamiento": ("razonamiento", "ident", "nivel"),
    "motor": ("motor", "ident", "motor"),
    "imponer": ("imponer", "ident", "valor"),
    "activar": ("activar", "repo"),
    "flash": ("flash", "ident", "valor"),
    "capas": ("capas", "ident", "valor"),
    "puerto": ("puerto", "ident", "puerto"),
    "rango-puertos": ("puerto", "rango", "inicio", "fin"),
}
_AL_ENCENDER = "Cambia cómo se enciende. Se nota la próxima vez que arranque."
EFECTO_AJUSTE = {
    "contexto": "Cambia cuánto texto puede leer de una vez.",
    "razonamiento": "Cambia cuánto piensa antes de contestar.",
    "motor": "Cambia el motor que lo hace funcionar.",
    "imponer": "Cambia si piensa siempre igual o según cada conversación.",
    "activar": "Lo deja listo para usarlo en Brida.",
    "flash": _AL_ENCENDER,
    "capas": _AL_ENCENDER,
    "puerto": "Cambia el puerto en el que responde.",
    "rango-puertos": "Cambia los puertos que Brida puede usar.",
}


class Cancelada(RuntimeError):
    """Cancelación solicitada en una etapa segura."""


def _salida(estado="error", **campos) -> dict:
    sal = {
        "version_contrato": VERSION_CONTRATO,
        "plan_id": None,
        "job_id": None,
        "estado": estado,
        "paso": None,
        "archivos": [],
        "efectos": [],
        "propagacion": propagacion_desconocida(),
        "cancelable": False,
        "rollback": {"disponible": False, "estado": None},
        "red": {
            "usa": False,
            "proveedores": [],
            "peticiones_estimadas": None,
            "coste_conocido": None,
        },
        "lee_llavero": False,
        "aplazado": None,
        "requiere_confirmacion": True,
        "confirmacion": {"requerida": True, "huella": None, "confirmado": False},
        "error": None,
    }
    sal.update(campos)
    return sal


def _fallo(codigo, mensaje, **campos) -> dict:
    sal = _salida("error", **campos)
    sal["error"] = {"codigo": codigo, "mensaje": mensaje}
    return sal


def _revalidar_real(plan: dict) -> tuple[bool, str | None]:
    """Revisión local de condiciones que pudieron cambiar desde `planificar`; sin red ni
    secretos."""
    destino = (plan.get("destino") or {}).get("ruta") or ""
    if destino.startswith(rutas.NVME) and not os.path.isdir(rutas.NVME):
        return False, aviso_sin_almacen()
    montado = (plan.get("destino") or {}).get("volumen_montado")
    if montado is False:
        return False, "el volumen de destino dejó de estar disponible"
    referencia = plan.get("referencia") or {}
    hf = referencia.get("hf") or {}
    # `planificar` emite `hf: {"repo": null, "revision": null}` en los planes de Civitai; solo un plan de HF lleva
    # revisión.
    if hf.get("repo") and (
        not isinstance(hf.get("revision"), str)
        or not re.fullmatch(r"[0-9a-f]{40}", hf["revision"])
    ):
        return False, "la revisión del plan no es válida"
    return True, None


def _archivos_plan(plan: dict) -> list[dict]:
    salida = []
    for a in plan.get("archivos") or []:
        tam = a.get("bytes") or a.get("tam")
        sha = str(a.get("sha256") or "").strip().lower()
        salida.append(
            {
                "nombre": a.get("nombre") or os.path.basename(a.get("ruta") or ""),
                "bytes_total": int(tam) if isinstance(tam, (int, float)) else None,
                "bytes_hechos": 0,
                "sha256_esperado": sha if re.fullmatch(r"[0-9a-f]{64}", sha) else None,
                "sha256_verificado": False,
            }
        )
    return salida


def _entrada_plan(plan: dict) -> dict:
    """Reconstruye la entrada de la cola existente sin texto libre ni URL del plan."""
    ref = plan.get("referencia") or {}
    hf = ref.get("hf") or {}
    cv = ref.get("civitai") or {}
    if hf.get("repo"):
        entrada = {"origen": "hf", "repo": hf["repo"], "revision": hf.get("revision")}
        if hf.get("archivo"):   # Un archivo suelto del repo
            entrada["archivo"] = hf["archivo"]
        if hf.get("para_motor"):   # Pesos de un motor de su lista cerrada
            entrada["para_motor"] = hf["para_motor"]
        if hf.get("componente_comfyui"):   # Componente de un flujo oficial, con su carpeta
            entrada["componente_comfyui"] = hf["componente_comfyui"]
        return entrada
    if cv.get("modelo_id") or cv.get("version_id"):
        entrada = {
            "origen": "civitai",
            "modelo": cv.get("modelo_id") or cv.get("air"),
            "version": cv.get("version_id"),
        }
        if cv.get("file_id"):   # el archivo concreto elegido en `planificar`
            entrada["archivo"] = cv["file_id"]
        return entrada
    return {"origen": "desconocido"}


def _plan_para_progreso(plan: dict, cola: dict) -> dict:
    """El plan de `planificar` en la forma que espera `trabajos.progreso` (la del plan de
    `descargas.preparar`)."""
    ref = plan.get("referencia") or {}
    archivos = [a for a in (plan.get("archivos") or []) if a.get("bytes") or a.get("sha256")]
    if (ref.get("hf") or {}).get("repo"):
        return {"repo": ref["hf"]["repo"],
                "archivos_info": [{"ruta": a.get("ruta") or a.get("nombre"), "tam": a.get("bytes"),
                                   "sha256": a.get("sha256")} for a in archivos]}
    a = archivos[0] if archivos else {}
    return {"archivo": {"name": a.get("nombre"), "sha256": a.get("sha256")},
            "destino": cola.get("archivo_destino"), "bytes": a.get("bytes") or cola.get("bytes_total")}


def preparar(plan_id, *, planes_mod=None, revalidar=None, ahora=None) -> dict:
    """Validación de `planificar` sin consumir: devuelve el contrato que el usuario
    confirmó en `planificar`."""
    pm = planes_mod or planes
    plan = pm.validar(plan_id, ahora=ahora)
    if not isinstance(plan, dict):
        return _fallo(
            "plan", "plan inexistente, expirado o ya consumido", plan_id=plan_id
        )
    correcto, motivo = (revalidar or _revalidar_real)(plan)
    if not correcto:
        return _fallo(
            "revalidacion",
            motivo or "las condiciones cambiaron desde el plan",
            plan_id=plan_id,
        )
    hv = pm.huella(plan)
    sal = _salida(
        "preparado",
        plan_id=plan_id,
        archivos=_archivos_plan(plan),
        efectos=[f"Descargar y dar de alta {len(_archivos_plan(plan))} archivo(s)"],
        red=dict(plan.get("red") or {}),
        lee_llavero=bool(plan.get("lee_llavero")),
    )
    sal["confirmacion"] = {"requerida": True, "huella": hv, "confirmado": False}
    sal["pasos"] = list(plan.get("pasos") or [])
    sal["destino"] = dict(plan.get("destino") or {})
    return sal


def ejecutar(
    plan_id,
    *,
    datos=None,
    planes_mod=None,
    descargas_mod=None,
    trabajos_mod=None,
    revalidar=None,
    lanzar=None,
    pid=None,
    procesos=None,
    ahora=None,
    firma_verificada: bool = False,
) -> dict:
    """Consume el plan, encola en la cola existente y registra ese mismo id en el trabajo común. `firma_verificada`
    (solo llamadas internas, nunca desde la CLI): la firma ya se verificó para un grupo de planes cuya huella
    incluye la de este; la confirmación con la huella del plan sigue siendo obligatoria."""
    from . import descargas

    pm, dm, tm = (
        planes_mod or planes,
        descargas_mod or descargas,
        trabajos_mod or trabajos,
    )
    plan = pm.validar(plan_id, ahora=ahora)
    if not isinstance(plan, dict):
        return _fallo(
            "plan", "plan inexistente, expirado o ya consumido", plan_id=plan_id
        )
    hv = pm.huella(plan)
    # Nunca se ejecuta sin una confirmación explícita ligada a la huella del plan (la devuelven
    # `planificar` y `preparar`). Antes, sin datos, se daba por confirmado.
    conf = datos.get("confirmacion") if isinstance(datos, dict) else None
    from . import firmas
    error_firma = firmas.verificar(conf, accion="plan.ejecutar", huella=hv) \
        if isinstance(conf, dict) and conf.get("confirmado") is True and conf.get("huella") == hv \
        and not firma_verificada else None
    if error_firma:
        return _fallo("firma", error_firma["mensaje"], plan_id=plan_id)
    if (
        not isinstance(conf, dict)
        or conf.get("confirmado") is not True
        or conf.get("huella") != hv
    ):
        return _fallo(
            "confirmacion", "confirmación no ligada a este plan", plan_id=plan_id
        )
    correcto, motivo = (revalidar or _revalidar_real)(plan)
    if not correcto:
        return _fallo(
            "revalidacion",
            motivo or "las condiciones cambiaron desde el plan",
            plan_id=plan_id,
        )
    entrada = _entrada_plan(plan)
    if entrada["origen"] == "desconocido":
        return _fallo(
            "entrada", "el plan no tiene una referencia utilizable", plan_id=plan_id
        )
    if not pm.consumir(plan_id, hv, ahora=ahora):
        return _fallo(
            "plan", "el plan dejó de ser válido; vuelva a presentarlo", plan_id=plan_id
        )
    resumen = {
        "que": (plan.get("entrada") or {}).get("valor"),
        "bytes": (plan.get("destino") or {}).get("bytes_necesarios"),
    }
    t = dm.encolar(entrada, resumen)
    jid = str(t.get("id") or "")
    real = int(pid) if pid is not None else os.getpid()
    reloj = procesos or tm.procesos
    marca = reloj.inicio(real)
    meta = {
        "id": jid,
        "plan_id": plan_id,
        "huella": hv,
        "fase": "aceptado",
        "archivos": _archivos_plan(plan),
        "efectos": [f"Descargar {entrada['origen']}"],
        "propagacion": propagacion_desconocida(),
        "red": dict(plan.get("red") or {}),
        "lee_llavero": bool(plan.get("lee_llavero")),
        "destino": dict(plan.get("destino") or {}),
        "pasos": list(plan.get("pasos") or []),
        "rollback": {"disponible": False, "estado": None},
    }
    tm.registrar("ejecutar_plan", meta, pid=real, inicio=marca)
    tm.iniciar(jid, pid=real, inicio=marca)
    try:
        (lanzar or dm.lanzar_trabajador)()
    except Exception:
        tm.actualizar(jid, estado="fallido", meta=dict(meta))
        return _fallo(
            "ejecucion",
            "no se pudo iniciar el trabajador de la cola",
            job_id=jid,
            plan_id=plan_id,
        )
    sal = estado(jid, trabajos_mod=tm, descargas_mod=dm, planes_mod=pm)
    sal["confirmacion"] = {"requerida": True, "huella": hv, "confirmado": True}
    return sal


def estado(
    job_id, *, trabajos_mod=None, descargas_mod=None, planes_mod=None
) -> dict | None:
    """Traduce el registro común + la cola al contrato `plan ejecutar`; sin señal, propagación
    desconocida."""
    from . import descargas

    tm, dm, pm = (
        trabajos_mod or trabajos,
        descargas_mod or descargas,
        planes_mod or planes,
    )
    t = tm.leer(str(job_id))
    if t and t.get("tipo") == "actualizar_modelo" and trabajos_mod is None:   # Su propio contrato
        from . import actualizar_modelo
        return actualizar_modelo.estado(job_id, descargas_mod=descargas_mod)
    if t and t.get("tipo") == "mejora_modelo" and trabajos_mod is None:
        from . import mejoras_modelo
        return mejoras_modelo.estado(job_id, descargas_mod=descargas_mod)
    if not t or t.get("tipo") != "ejecutar_plan":
        return None
    meta = t.get("meta") or {}
    if t.get("estado") == "cancelando":
        t = tm.confirmar_cancelacion(str(job_id), esperar=0) or t
    cola = next((x for x in dm.cola() if str(x.get("id")) == str(job_id)), {})
    fase = MAPA_COLA.get(cola.get("estado")) or meta.get("fase") or "aceptado"
    mapa = {
        "preparado": "aceptado",
        "en_curso": fase,
        "cancelando": "cancelando",
        "cancelado": "cancelado",
        "completado": "completado",
        "fallido": "fallido",
        "hecho": "completado",
    }
    actual = mapa.get(t.get("estado"), fase)
    rec = pm.cargar(meta.get("plan_id")) if meta.get("plan_id") else None
    plan = rec.get("plan") if isinstance(rec, dict) else None
    archivos = (
        _archivos_plan(plan)
        if isinstance(plan, dict)
        else list(meta.get("archivos") or [])
    )
    if cola and isinstance(plan, dict):
        # Progreso real por archivo (blob o .part, y SHA-256 verificado) en vez de reconstruirlo a cero.
        try:
            reales = tm.progreso(cola, _plan_para_progreso(plan, cola)).get("archivos") or []
        except Exception:
            reales = []
        if reales and all(a.get("nombre") for a in reales):
            archivos = reales
    propagacion = (
        meta.get("propagacion") if isinstance(meta.get("propagacion"), dict) else {}
    )
    if propagacion.get("estado") not in (
        "no_iniciada",
        "pendiente",
        "no_aplica",
        "desconocido",
    ):
        propagacion = propagacion_desconocida()
    sal = _salida(
        actual,
        job_id=str(job_id),
        plan_id=meta.get("plan_id"),
        paso=cola.get("mensaje") or t.get("paso"),
        archivos=archivos,
        efectos=list(meta.get("efectos") or []),
        propagacion=propagacion,
        red=dict(meta.get("red") or {}),
        lee_llavero=bool(meta.get("lee_llavero", False)),
        rollback=dict(meta.get("rollback") or {"disponible": False, "estado": None}),
    )
    sal["cancelable"] = actual not in NO_CANCELABLES and t.get("estado") not in (
        "cancelado",
        "completado",
        "fallido",
        "cancelando",
    )
    if cola.get("estado") == "pendiente":
        sal["aplazado"] = {"motivo": cola.get("mensaje"), "reintento": dict(REINTENTO)}
    if isinstance(meta.get("error"), dict):
        sal["error"] = dict(meta["error"])
    elif actual == "fallido":
        # Un fallido nunca va con error null; el detalle está en `paso` (mensaje de la cola).
        sal["error"] = {"codigo": "descarga", "mensaje": "la descarga o el alta no se completó; el paso trae el detalle"}
    if cola:
        _persistir(tm, t, meta, actual, archivos, cola)
    return sal


def _persistir(tm, t, meta, actual, archivos, cola) -> None:
    """El registro atómico refleja lo que dice la cola. La cola borra los terminados a las 24 h y, sin esto, un trabajo
    completado volvía a «aceptado» con 0 bytes. Se escribe al cambiar el estado o la fase y, fuera de la
    transferencia, los contadores por archivo (no en cada sondeo de una descarga en curso). Nunca rompe la consulta."""
    nuevo = actual if actual in TERMINALES else t.get("estado")
    cambia = (nuevo, actual) != (t.get("estado"), meta.get("fase"))
    contadores = actual not in FASES_TRANSFERENCIA and list(archivos) != list(meta.get("archivos") or [])
    if not (cambia or contadores):
        return
    nueva = {**meta, "fase": actual, "archivos": list(archivos)}
    if cola.get("estado") == "pendiente":
        nueva["aplazado"] = {"motivo": cola.get("mensaje")}
    else:
        nueva.pop("aplazado", None)
    try:
        tm.actualizar(str(t["id"]), estado=nuevo, meta=nueva)
    except Exception:
        pass


def sincronizar(job_id) -> None:
    """Lo llama la cola al llegar a un estado final o a «pendiente»: deja el registro al día aunque nadie consulte."""
    t = trabajos.leer(str(job_id))
    if t and t.get("tipo") in ("ejecutar_plan", "mejora_modelo"):
        estado(job_id)


def cancelar(
    job_id, *, trabajos_mod=None, descargas_mod=None, planes_mod=None
) -> dict | None:
    """Cancela solo antes de la alta/propagación: ni HTTP ni override a medias."""
    from . import descargas

    tm, dm = trabajos_mod or trabajos, descargas_mod or descargas
    t = tm.leer(str(job_id))
    if t and t.get("tipo") == "actualizar_modelo" and trabajos_mod is None:
        from . import actualizar_modelo
        return actualizar_modelo.cancelar(job_id, descargas_mod=descargas_mod)
    if t and t.get("tipo") == "mejora_modelo" and trabajos_mod is None:
        from . import mejoras_modelo
        return mejoras_modelo.cancelar(job_id, descargas_mod=descargas_mod)
    sal = estado(job_id, trabajos_mod=tm, descargas_mod=dm, planes_mod=planes_mod)
    if sal is None:
        return None
    if not sal["cancelable"]:
        terminal = sal["estado"] in ("completado", "fallido", "cancelado")
        sal["error"] = (
            {"codigo": "terminal", "mensaje": "el trabajo ya terminó"}
            if terminal
            else {
                "codigo": "cancelacion_no_segura",
                "mensaje": "fase no cancelable sin riesgo; espere a que termine",
            }
        )
        return sal
    cola = next((x for x in dm.cola() if str(x.get("id")) == str(job_id)), None)
    if cola and cola.get("estado") not in ("hecho", "fallo", "cancelado"):
        dm.cancelar(str(job_id))
    tm.cancelar(str(job_id))
    return estado(job_id, trabajos_mod=tm, descargas_mod=dm, planes_mod=planes_mod)


def _argv_ajuste(nombre: str, p: dict) -> list[str]:
    if nombre == "rango-puertos":
        return ["puerto", "rango", str(p["inicio"]), str(p["fin"])]
    parts = ARGUMENTOS_AJUSTE[nombre]
    valores = []
    for parte in parts[1:]:
        valor = str(p.get(parte) or "").strip()
        valores.append(valor)
    return [parts[0], *valores]


def _ejecutar_orden_real(argv: list[str]) -> dict:
    """Única vía real: ruta absoluta, argumentos separados, sin shell (nunca se usa en pruebas)."""
    ruta = rutas.orden_propia("modelos-control")
    if rutas.aislado() or not os.path.isfile(ruta):
        return {"aplicado": False, "codigo": "entorno", "salida": []}
    r = subprocess.run([ruta, *argv], capture_output=True, text=True, timeout=120)
    lineas = [x.strip() for x in (r.stdout or "").splitlines() if x.strip()]
    causa = [x.strip() for x in (r.stderr or "").splitlines() if x.strip()]
    return {
        "aplicado": r.returncode == 0,
        "codigo": None if r.returncode == 0 else "orden",
        "salida": lineas[:20],
        "causa": causa[-1][:400] if r.returncode and causa else None,
    }


def _motor_bloqueado(ident: str) -> dict | None:
    """Error tipado si el motor elegido está bloqueado y nadie decidió usarlo: la app abre su ficha, que explica la
    causa y el riesgo y ofrece usarlo igualmente."""
    from . import idioma, motores
    bloqueo = motores.bloqueo_vigente(ident)
    if not bloqueo or motores.activa_autorizada(ident):
        return None
    nombre = (motores.registro().get(motores.resolver(ident)) or {}).get("nombre") or ident
    return {"codigo": "motor_bloqueado",
            "mensaje": idioma.texto("motor_bloqueado_eleccion", nombre=nombre, motivo=bloqueo.get("motivo"))}


# Flash Attention y capas en la GPU solo las lee el lanzador de llama.cpp.
MOTORES_DE_CARGA = ("flash", "capas")
MOTOR_CON_AJUSTES_DE_CARGA = "llamacpp"


def _sin_soporte_de_carga(ident: str) -> dict | None:
    """Error accionable si el modelo no existe o su motor no lee esos ajustes; None si se pueden guardar."""
    try:
        from . import estado_sistema
        spec = (estado_sistema._catalogo() or {}).get(ident)
    except Exception:   # noqa: BLE001
        spec = None
    if not isinstance(spec, dict):
        return {"codigo": "modelo", "mensaje": "el modelo no está en el catálogo"}
    if spec.get("motor") != MOTOR_CON_AJUSTES_DE_CARGA:
        return {"codigo": "motor_sin_soporte",
                "mensaje": "este ajuste de carga solo lo aplica el motor llama.cpp"}
    return None


def _aviso_vision(ident: str, motor: str) -> str | None:
    """Aviso si la persona elige un motor que no ha demostrado ver imágenes con ese modelo. No lo impide."""
    from . import comparativa_motores, prueba_vision
    spec = comparativa_motores.catalogo().get(ident) or {}
    if prueba_vision.elegible(ident, spec, motor):
        return None
    return prueba_vision.motivo(motor, prueba_vision.resultado(ident, spec, motor))


def accion_ajuste(nombre, parametros=None, *, confirmacion=None, ejecutar=None) -> dict:
    """Órdenes existentes como acción explícita: confirmación ligada, sin plan local y propagación desconocida."""
    sal = {
        "version_contrato": VERSION_CONTRATO,
        "accion": str(nombre),
        "estado": "preparado",
        "cambios": [],
        "cambio": None,
        "efectos": [],
        "propagacion": propagacion_desconocida(),
        "requiere_confirmacion": True,
        "confirmacion": {"requerida": True, "huella": None, "confirmado": False},
        "error": None,
    }
    nombre = str(nombre or "")
    if nombre not in AJUSTES:
        sal["estado"] = "error"
        sal["error"] = {"codigo": "entrada", "mensaje": "acción de ajuste no permitida"}
        return sal
    p = dict(parametros or {}) if isinstance(parametros, dict) else {}
    valores = {}
    for clave, patron in AJUSTES[nombre]:
        valor = str(p.get(clave) or "").strip()
        if not re.fullmatch(patron, valor):
            sal["estado"] = "error"
            sal["error"] = {
                "codigo": "parametros",
                "mensaje": f"parámetro no válido: {clave}",
            }
            return sal
        valores[clave] = valor
    if nombre in ("puerto", "rango-puertos"):
        from . import registro_puertos
        try:
            if nombre == "puerto" and valores["puerto"] != "auto":
                registro_puertos.validar_puerto(int(valores["puerto"]))
            if nombre == "rango-puertos":
                registro_puertos.validar_rango(int(valores["inicio"]), int(valores["fin"]))
        except ValueError as error:
            sal["estado"] = "error"
            sal["error"] = {"codigo": "parametros", "mensaje": str(error)}
            return sal
    if nombre in MOTORES_DE_CARGA and (error := _sin_soporte_de_carga(valores["ident"])):
        sal["estado"] = "error"
        sal["error"] = error
        return sal
    if nombre == "motor" and (error := _motor_bloqueado(valores["motor"])):
        sal["estado"] = "error"
        sal["error"] = error
        return sal
    hv = hashlib.sha256(
        json.dumps(
            {"accion": nombre, **valores}, sort_keys=True, ensure_ascii=False
        ).encode()
    ).hexdigest()
    sal["confirmacion"]["huella"] = hv
    # El valor vigente ANTES de aplicar, para enseñarlo, para el historial y para poder deshacerlo.
    from . import idioma_frases, operaciones
    anterior = operaciones.valor_actual(nombre, valores.get("ident") or "")
    sal["cambio"] = {"actual": anterior,
                     "propuesto": " ".join(valor for clave, valor in valores.items() if clave != "ident")}
    sal["cambios"] = [f"{idioma_frases.dicho(operaciones.TITULOS_AJUSTE.get(nombre, 'Ajuste'))}: {sal['cambio']['propuesto']}"]
    sal["efectos"] = [EFECTO_AJUSTE.get(nombre, operaciones.TITULOS_AJUSTE.get(nombre, "Ajuste"))]
    if nombre == "motor" and (aviso := _aviso_vision(valores["ident"], valores["motor"])):
        sal["efectos"].insert(0, aviso)
    if (
        not isinstance(confirmacion, dict)
        or confirmacion.get("confirmado") is not True
        or confirmacion.get("huella") != hv
    ):
        return sal
    from . import firmas
    if error_firma := firmas.verificar(confirmacion, accion=f"ajuste.{nombre}", huella=hv):
        sal["estado"] = "error"
        sal["error"] = error_firma
        return sal
    argv = _argv_ajuste(nombre, valores)
    if ejecutar is None and rutas.aislado():
        sal["estado"] = "error"
        sal["error"] = {
            "codigo": "entorno",
            "mensaje": "el entorno aislado no ejecuta ajustes reales",
        }
        return sal
    try:
        r = (ejecutar or _ejecutar_orden_real)(argv)
    except Exception:
        sal["estado"] = "error"
        sal["error"] = {
            "codigo": "ejecucion",
            "mensaje": "la orden de ajuste no se pudo completar",
        }
        return sal
    r = r if isinstance(r, dict) else {}
    sal["confirmacion"]["confirmado"] = True
    sal["estado"] = "aplicado" if r.get("aplicado") else "fallo"
    sal["salida"] = list(r.get("salida") or [])
    if r.get("aplicado"):
        try:
            operaciones.registrar_ajuste(nombre, valores, anterior)
        except OSError:
            pass   # el ajuste ya se aplicó: un fallo del historial no lo deshace
    if not r.get("aplicado"):
        sal["error"] = {
            "codigo": r.get("codigo") or "orden",
            "mensaje": r.get("causa") or "la orden de ajuste no se pudo aplicar",
        }
    return sal


__all__ = [
    "VERSION_CONTRATO",
    "propagacion_desconocida",
    "Cancelada",
    "preparar",
    "ejecutar",
    "estado",
    "cancelar",
    "accion_ajuste",
]
