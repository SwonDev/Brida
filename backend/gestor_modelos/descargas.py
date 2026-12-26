"""Cola de descargas de Hugging Face y Civitai con alta automática.

`encolar()` apunta el trabajo en `descargas.json` y `lanzar_trabajador()` arranca `modelos-descargas` desacoplado
(por `acceso-almacenamiento`, el auxiliar de acceso a los volúmenes de almacenamiento). El trabajador procesa la cola de uno en uno:
metadatos → clasificación → elección de archivos que caben → espacio libre → descarga verificada → alta.
El progreso se escribe cada pocos segundos para el menú, que solo lee el archivo.
"""
from __future__ import annotations

import contextlib
import errno
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import threading
import time
import uuid

from . import avisos, cache_hf, credenciales, hardware, idioma, rutas, util
from .almacenamiento_config import nombre_visible

H = rutas.H
COLA = rutas.estado("descargas.json")
# La marca que deja `reintentar` es texto de presentación: se traduce al idioma de la orden al guardarla en
# la fila. La señal estable para `deshacer_reintento` es el campo booleano `reintento`, que solo sigue a True
# mientras la fila esté «en cola» recién reintentada: `reanudar` lo apaga en sus dos ramas y los estados
# terminales (hecho/fallo/cancelado/pendiente) lo apagan en `_actualizar`; las filas legadas con el prefijo ES
# solo se reconocen al deshacer (si el trabajador ya la tomó o el usuario la cambió, no se toca).
# Cerrojo de ESCRITURA de la cola (distinto de `descargas.json.lock`, que el trabajador retiene mientras vive).
ESCRITURA = rutas.estado("descargas.escritura.lock")
REGISTRO = rutas.estado("descargas.log")
# ACE Music: aceptación de la licencia de los pesos que el registro declara (no es la de gated del Hub).
LICENCIAS_MODELOS = rutas.estado("licencias-modelos.json")
MARGEN_GIB = 20
INTERVALO_ESPACIO = 2.0   # cada cuánto se mira si queda sitio mientras se descarga


def ruta_visible(ruta: str) -> str:
    """Ruta para mostrar al usuario: la raíz de datos de IA se nombra con el nombre del almacenamiento."""
    return ruta.replace(rutas.NVME, f"{nombre_visible('titulo')}/AI")


def resumen_hf(plan: dict) -> tuple[str, str, str]:
    """(qué, destino, después) del resumen que se le enseña a la persona antes de encolar una descarga HF
    (clasificación): el destino sale de la ruta efectiva de la caché de HF y nunca va fijado en el texto;
    el después coincide con lo que hará el alta según la clasificación."""
    c = plan["clasificacion"]
    que = idioma.texto("resumen_que", repo=plan["repo"], formato=c["formato"],
                       vision=idioma.texto("resumen_fragmento_vision") if c.get("vision") else "")
    destino = ruta_visible(rutas.HF_HUB)
    if c["tipo"] == "chat":
        despues = idioma.texto("resumen_despues_chat")
    elif c["formato"] in ("audio-mlx", "embeddings-mlx", "imagen-mflux", "pesos-motor"):
        despues = idioma.texto("resumen_despues_cache", nombre=nombre_visible("de"))
    else:
        despues = idioma.texto("resumen_despues_comfyui")
    return que, destino, despues


def _log(msg: str) -> None:
    """Anota en el registro de descargas. Sin su volumen, la línea va a la salida de errores: anotar no detiene nada."""
    from . import hf
    _exigir_aislamiento()
    linea = f"[{time.strftime('%F %T')}] {hf.ocultar_credenciales(msg)}\n"
    try:
        rutas.exigir_volumen(REGISTRO)
        os.makedirs(os.path.dirname(REGISTRO), exist_ok=True)
        with open(REGISTRO, "a", encoding="utf-8") as f:
            f.write(linea)
    except (OSError, rutas.VolumenCaido):
        sys.stderr.write(linea)


def cola() -> list[dict]:
    """Las filas de la cola. Si el disco no la deja leer, lanza: darla por vacía haría que el siguiente guardado la
    sustituyera por otra con una sola descarga. Si se lee pero está dañada, se guarda aparte, se dice y se sigue con las
    filas que se entienden."""
    rutas.exigir_volumen(COLA)
    try:
        filas, danada = _leer_cola()
        if danada:
            with _escritura():
                filas, danada = _leer_cola()
                if danada:
                    _exigir_aislamiento()
                    avisos.apartar_danado(COLA, "cola_apartada", lambda: _guardar(filas))
    except OSError as error:
        raise rutas.VolumenCaido(idioma.texto("cola_ilegible", motivo=error.strerror or type(error).__name__)) from error
    return filas


def _leer_cola() -> tuple[list[dict], bool]:
    """Las filas que se entienden y si había algo que no."""
    try:
        with open(COLA, encoding="utf-8") as f:
            crudas = json.load(f) or []
    except FileNotFoundError:
        return [], False
    except (ValueError, RecursionError):
        return [], True
    if not isinstance(crudas, list):
        return [], True
    filas = [t for t in crudas if isinstance(t, dict) and "id" in t and isinstance(t.get("estado"), str)]
    return filas, len(filas) != len(crudas)


@contextlib.contextmanager
def _escritura():
    """El cerrojo de escritura de la cola. Vive junto a ella: antes de abrirlo se comprueba su volumen. Es reentrante
    porque leerla dentro de él puede tener que apartarla."""
    rutas.exigir_volumen(COLA)
    with util.cerrojo(ESCRITURA, reentrante=True):
        yield


# Vocabulario único de los contratos: «completado» y «fallido». La cola guarda «hecho» y «fallo» por dentro (menú,
# vigilante y registros antiguos); solo se traduce en la salida de `modelos-control descargas`.
ESTADO_CONTRATO = {"hecho": "completado", "fallo": "fallido"}


def motivo_no_pausable(t: dict) -> str:
    """Motivo por el que una fila no admite pausa; cadena vacía si sí la admite."""
    if t.get("estado") == "pausada":
        return ""
    if (t.get("entrada") or {}).get("origen") == "civitai" or (t.get("plan") or {}).get("origen") == "civitai":
        return idioma.texto("motivo_pausa_civitai")
    if t.get("estado") != "descargando":
        return idioma.texto("motivo_pausa_estado")
    return ""


def cola_contrato() -> list[dict]:
    sal = []
    for t in cola():
        fila = {**t, "estado": ESTADO_CONTRATO.get(t.get("estado"), t.get("estado"))}
        motivo = motivo_no_pausable(t)
        fila["pausable"] = not motivo
        fila["motivo_no_pausable"] = motivo or None
        fila["nombre"] = _nombre(t)
        sal.append(fila)
    return sal


def _nombre(t: dict) -> str | None:
    """Qué se está bajando, para decirlo en una frase: el repositorio o, en Civitai, el nombre del modelo."""
    plan, entrada = t.get("plan") or {}, t.get("entrada") or {}
    dichos = (plan.get("nombre"), entrada.get("repo"), plan.get("repo"), (t.get("resumen") or {}).get("que"))
    return next((str(n) for n in dichos if n), None)


def con_restos() -> list[dict]:
    """La cola y, detrás, lo que otras descargas dejaron a medias en el disco. Eso ya no baja ni se cancela: se borra con la
    limpieza, que es quien da su id. Los restos de una que está en la cola son de esa fila y no se repiten."""
    from . import limpieza
    filas = cola_contrato()
    suyos = {str(f["nombre"]).casefold() for f in filas if f["estado"] in (*ACTIVOS, "pausada")}
    vista = limpieza.preparar({"version_contrato": 1, "tipos": ["descarga_a_medias"]})
    for e in vista.get("elementos") or []:
        if str(e.get("nombre")).casefold() not in suyos:
            filas.append({"id": e["id"], "nombre": e.get("nombre") or e.get("ubicacion"), "estado": "a medias",
                          "bytes_hechos": e.get("bytes"), "bytes_total": None,
                          "mensaje": idioma.texto("descarga_a_medias_como") if e.get("ejecutable") else e.get("motivo_no_ejecutable")})
    return filas


def repos_ocupados() -> set[str] | None:
    """Los repositorios, en minúsculas, de lo que se está bajando, espera o está en pausa: su archivo a medias es suyo. `None` si
    de alguna no se sabe."""
    repos: set[str] = set()
    for t in cola():
        if t["estado"] not in (*ACTIVOS, "pausada"):
            continue
        plan, entrada = t.get("plan") or {}, t.get("entrada") or {}
        suyos = {str(r).casefold() for r in (entrada.get("repo"), plan.get("repo")) if r}
        if not suyos:
            return None
        repos |= suyos
    return repos


TERMINADOS = ("hecho", "fallo", "cancelado")
VENTANA_TERMINADOS_S = 86400


def visible_en_cola(t: dict, ahora: float) -> bool:
    """Si una fila sigue en la cola: las activas siempre; las terminadas, 24 h después de su última actualización.
    Lo usan la cola al guardar y el menú de la barra al leer, para que ambos coincidan."""
    # reloj: lo terminado se sigue enseñando
    return t["estado"] not in TERMINADOS or ahora - t.get("actualizado", ahora) < VENTANA_TERMINADOS_S


def _exigir_aislamiento() -> None:
    """Una prueba sin aislamiento no escribe el estado real (incidente): falla en lugar de escribir."""
    en_prueba = os.environ.get("GESTOR_TEST_INTERNO") == "1" or "unittest" in sys.modules
    if en_prueba and not rutas.aislado():
        raise RuntimeError("escritura de descargas fuera de aislamiento: las pruebas deben lanzarse con GESTOR_PRUEBA")


def _guardar(trabajos: list[dict]) -> None:
    _exigir_aislamiento()
    ahora = time.time()
    util.guardar_json(COLA, [t for t in trabajos if visible_en_cola(t, ahora)])


FINALES_REGISTRO = ("hecho", "fallo", "cancelado", "pendiente")


def _actualizar(tid: str, *, solo_si=None, **campos) -> dict | None:
    """Cambia una fila y la devuelve. `solo_si(fila)` se mira dentro del cerrojo: si ya no se cumple no se escribe nada
    y devuelve `None`, así nadie pisa lo que la persona acaba de pausar o cancelar."""
    hecho = None
    with _escritura():
        trabajos = cola()
        for t in trabajos:
            if t["id"] == tid:
                if solo_si is not None and not solo_si(t):
                    break
                # El reintento que pidió el Asistente deja de ser deshacible al llegar a un estado terminal
                # (terminar, fallar o cancelar): la señal se apaga aunque la fila venía reintentada.
                if t.get("reintento") and campos.get("estado") in FINALES_REGISTRO and "reintento" not in campos:
                    campos["reintento"] = False
                t.update(campos, actualizado=time.time())
                _guardar(trabajos)
                hecho = t
                break
    if hecho is not None and campos.get("estado") in FINALES_REGISTRO:
        _sincronizar_registro(tid)
    return hecho


def _sincronizar_registro(tid: str) -> None:
    """El trabajo `plan ejecutar` de esta descarga (mismo id) guarda su estado final y sus contadores en el registro
    común, fuera del cerrojo de la cola (el progreso puede comprobar un SHA-256). Un fallo aquí nunca rompe la
    descarga."""
    try:
        from . import ejecutar_plan
        ejecutar_plan.sincronizar(tid)
    except Exception:
        pass


def encolar(entrada: dict, resumen: dict | None = None) -> dict:
    """`entrada` es lo que devuelve hf.parsear_entrada(); `resumen` lo que se le enseñó al usuario."""
    t = {"id": uuid.uuid4().hex[:8], "entrada": entrada, "resumen": resumen or {}, "estado": "en cola",
         "mensaje": idioma.texto("cola_en_cola"), "bytes_total": (resumen or {}).get("bytes"), "bytes_hechos": 0,
         "creado": time.time(), "actualizado": time.time()}
    with _escritura():
        trabajos = cola()
        trabajos.append(t)
        _guardar(trabajos)
    return t


def lanzar_trabajador() -> None:
    acceso = rutas.acceso_instalado()   # el de ahora: puede haberse descartado desde que arrancó este proceso
    lanzador = [acceso] if os.path.isfile(acceso) else []
    entorno = {**os.environ, "PATH": rutas.PATH_COMPLETO}
    subprocess.Popen([*lanzador, rutas.orden_propia("modelos-descargas")], start_new_session=True,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     cwd=rutas.cwd_seguro(), env=entorno)


ACTIVOS = ("en cola", "preparando", "descargando", "verificando", "probando")


def _yo() -> dict:
    """Grupo de procesos del trabajador y su marca de inicio: sin ella, un PID reutilizado por otro programa
    podría recibir la señal de «Cancelar» (el trabajador se lanza con su propia sesión, pgid = su pid)."""
    from . import procesos
    pgid = os.getpgid(0)
    return {"pid": pgid, "inicio": procesos.inicio(pgid)}


def _es_mi_trabajador(t: dict) -> bool:
    from . import procesos
    pid = t.get("pid")
    return bool(pid) and procesos.inicio(int(pid)) is not None and procesos.inicio(int(pid)) == t.get("inicio") \
        and "modelos-descargas" in procesos.orden_de(int(pid))


MAX_CORTES = 3   # cortes seguidos sin avanzar un byte antes de dar la descarga por fallida


def _retomar(t: dict, mensaje: str) -> bool:
    """Devuelve a la cola una descarga cortada a medias, con su plan y sus tramos. `False` si ya se ha cortado
    `MAX_CORTES` veces sin avanzar: repetirla no la arreglaría."""
    hechos = int(t.get("bytes_hechos") or 0)
    cortes = 1 if hechos > int(t.get("cortes_bytes") or 0) else int(t.get("cortes") or 0) + 1
    if cortes > MAX_CORTES:
        return False
    _actualizar(t["id"], solo_si=_sigue_igual(t), estado="en cola", mensaje=mensaje, cortes=cortes, cortes_bytes=hechos)
    return True


def _sigue_igual(t: dict):
    """Para `solo_si`: la fila conserva el estado con el que se decidió. Lo que la persona haya hecho después manda."""
    return lambda fila: fila["estado"] == t["estado"]


def _almacen_caido() -> str | None:
    """Por qué no se puede descargar ahora, o `None`: la biblioteca y la caché de modelos pueden estar en discos
    distintos, y basta con que falte uno."""
    return rutas.volumen_caido(rutas.NVME) or rutas.volumen_caido(rutas.HF_HUB)


def revisar() -> bool:
    """Pone al día los trabajos activos cuyo trabajador ya no existe (se cerró, se reinició el Mac o se fue el disco):
    una transferencia a medias vuelve a la cola y sigue desde sus tramos; una prueba de motor a medias, o una
    descarga que se corta una y otra vez sin avanzar, queda fallida. Devuelve True si hay cola que atender y nadie
    lo hace; con el almacenamiento de los modelos caído no la hay, espera a que vuelva."""
    hay_cola = False
    for t in cola():
        if t["estado"] in ACTIVOS[1:] and not _es_mi_trabajador(t):
            if t["estado"] != "probando" and _retomar(t, idioma.texto("cola_reanudada_cola")):
                hay_cola = True
            else:
                _actualizar(t["id"], solo_si=_sigue_igual(t), estado="fallo",
                            mensaje=idioma.texto("cola_trabajador_detenido"))
        elif _pausada_por_espacio(t):
            if _aplicar_espacio(t["id"], (t.get("plan") or {}).get("destino"), _restantes_fila(t),
                                al_volver="en cola") == "reanudada":
                hay_cola = True
        elif t["estado"] == "en cola":
            hay_cola = True
    if not hay_cola or _almacen_caido():
        return False
    os.makedirs(os.path.dirname(COLA), exist_ok=True)
    with util.cerrojo(COLA + ".lock", no_bloqueante=True, plazo_s=0.05) as cerrojo:   # ¿hay un trabajador con el cerrojo?
        if not cerrojo.adquirido:
            return False
    return True


def cancelar(tid: str) -> str:
    for t in cola():
        if t["id"] == tid and t["estado"] not in TERMINADOS:
            if _es_mi_trabajador(t):
                try:
                    os.killpg(int(t["pid"]), signal.SIGTERM)
                except OSError:
                    pass
            if _actualizar(tid, solo_si=lambda fila: fila["estado"] not in TERMINADOS, estado="cancelado",
                           mensaje=idioma.texto("cola_cancelada"), motivo_pausa=None):
                return idioma.texto("accion_cancelada")
    return idioma.texto("accion_sin_descarga")


def quitar(tid: str) -> str:
    """Saca de la lista una descarga que ya acabó, bien o mal. No borra ningún archivo; una en marcha se cancela antes."""
    with _escritura():
        trabajos = cola()
        quedan = [t for t in trabajos if t["id"] != tid or t["estado"] not in TERMINADOS]
        if len(quedan) == len(trabajos):
            return ""
        _guardar(quedan)
    _log(f"{tid} quitada de la lista")
    return idioma.texto("accion_quitada")


def pausar(tid: str) -> str:
    """Pausa REAL de una descarga HF en curso: conserva los tramos verificados y no detiene a las que esperan en la cola.

    Solo se acepta mientras el trabajo está «descargando»: en «preparando» o «verificando» no hay red que
    detener y marcarlo como pausado sería mentir. La pausa se lee de la cola, sin señales ni nueva confirmación.
    Una pausa pedida aquí es de la persona (motivo_pausa vacío): la vigilancia de espacio no la reanuda sola,
    aunque acabe de convertir una pausa por falta de disco en manual.
    """
    if _actualizar(tid, solo_si=lambda fila: not motivo_no_pausable(fila), estado="pausada",
                   mensaje=idioma.texto("cola_pausada"), motivo_pausa=None):
        _log(f"{tid} pausada")
        return idioma.texto("accion_pausada")
    return ""


class _TurnoCedido(Exception):
    """El trabajador suelta esta descarga y sigue con la cola: está en pausa y otra espera, o la han cancelado."""


def _ceder_turno(tid: str) -> None:
    """Con otra descarga esperando, suelta la que está en pausa. Queda sin trabajador, así que cancelarla no corta lo que
    se baje después, y `reanudar` la devuelve a la cola con sus tramos."""
    with _escritura():
        trabajos = cola()
        mia = next((t for t in trabajos if t["id"] == tid), None)
        if not mia or mia["estado"] != "pausada" or not any(t["estado"] == "en cola" for t in trabajos):
            return
        mia.update(pid=None, inicio=None, actualizado=time.time())
        _guardar(trabajos)
    _log(f"{tid} en pausa: sigue la siguiente de la cola")
    raise _TurnoCedido(tid)


def reanudar(tid: str) -> str:
    """Continúa la MISMA descarga desde los tramos guardados, sin nueva confirmación."""
    for t in cola():
        if t["id"] == tid and t["estado"] == "pausada":
            # Al reanudar la fila la gobierna la persona, no el reintento del Asistente: se apaga la señal
            # para que un «deshacer reintento» tardío no mande a «fallo» una descarga ya reanudada.
            if _es_mi_trabajador(t):
                _actualizar(tid, estado="descargando", mensaje=idioma.texto("cola_reanudada"), motivo_pausa=None,
                            reintento=False)
            else:
                _actualizar(tid, estado="en cola", mensaje=idioma.texto("cola_reanudada_cola"), motivo_pausa=None,
                            reintento=False)
                lanzar_trabajador()
            _log(f"{tid} reanudada")
            return idioma.texto("accion_reanudada")
    return ""


def reintentar(tid: str) -> str:
    """Devuelve a la cola una descarga FALLIDA conservando su plan y sus tramos.

    No borra nada ni cambia la entrada: el trabajador vuelve a entrar por el mismo plan y, si los tramos
    verificados siguen en la caché, los reaprovecha. El diagnóstico y el plan del Asistente son quienes
    deciden cuándo se llama; esta función solo hace el cambio de estado y despierta al trabajador.
    """
    from . import actualizar_modelo, trabajos
    with util.cerrojo(actualizar_modelo.cerrojo()):   # el mismo con el que empieza cualquier otro cambio del modelo
        fila = next((t for t in cola() if t["id"] == tid and t.get("estado") == "fallo"), None)
        if not fila or impide_reintentar(tid):
            return ""
        _actualizar(tid, estado="en cola", mensaje=idioma.texto("cola_reintento_marca"), reintento=True, causa=None,
                    motivo_pausa=None)
        if (registro := trabajos.leer(tid)) and registro.get("tipo") == "mejora_modelo":
            # Vuelve a estar en marcha: si no, el Historial se quedaría con el fallo aunque ahora salga bien.
            trabajos.actualizar(tid, estado="en_curso", meta={**(registro.get("meta") or {}), "error": None})
    lanzar_trabajador()
    _log(f"{tid} reintentada")
    return idioma.texto("accion_reintentada")


def impide_reintentar(tid: str) -> str | None:
    """Por qué no se puede reintentar ahora: el modelo que iba a cambiar tiene otro cambio en marcha o esperando."""
    from . import actualizar_modelo
    entrada = next((t.get("entrada") or {} for t in cola() if t["id"] == tid), {})
    ident = entrada.get("actualiza") or (entrada.get("mejora") or {}).get("modelo_id")
    ocupado = actualizar_modelo.ocupado_por_otro(ident) if ident else None
    return ocupado["error"]["mensaje"] if ocupado else None


def deshacer_reintento(tid: str, mensaje_anterior: str = "") -> str:
    """Deshace el reintento SOLO si la fila sigue como la dejó `reintentar` («en cola» y su marca).

    Si el trabajador ya la tomó (preparando/descargando) o el usuario la cambió, no se toca: deshacer a
    ciegas cualquier fila no terminal mataría un trabajo ajeno. Los tramos verificados se conservan.
    """
    for t in cola():
        if t["id"] == tid and t.get("estado") == "en cola" \
                and (t.get("reintento")
                     or str(t.get("mensaje") or "").startswith("reintentada por el Asistente")):
            _actualizar(tid, estado="fallo", reintento=False,
                        mensaje=(mensaje_anterior or idioma.texto("cola_reintento_deshito"))[:300])
            _log(f"{tid} reintento deshecho")
            return idioma.texto("accion_reintento_deshito")
    return ""


def _vigilar_pausa(tid: str, pausa: threading.Event, parar: threading.Event, salir: threading.Event) -> None:
    """Aplica a la red el estado de la cola: pausa, reanudación, cancelación o fallo."""
    while not salir.wait(1):
        try:
            actual = next((x for x in cola() if x["id"] == tid), None)
        except rutas.VolumenCaido:
            continue   # sin la cola no se sabe qué pide la persona: se vuelve a mirar cuando el disco conteste
        if actual is None or actual["estado"] in ("cancelado", "fallo", "hecho", "pendiente"):
            parar.set()
            return
        if actual["estado"] == "pausada":
            pausa.set()
        elif actual["estado"] == "descargando":
            pausa.clear()


def _restantes_fila(t: dict) -> int:
    """Lo que falta por bajar de una fila de la cola, según su último progreso guardado."""
    return max(0, int(t.get("bytes_total") or 0) - int(t.get("bytes_hechos") or 0))


def _error_sin_espacio(e: BaseException) -> bool:
    """Si el fallo es que el disco se llenó mientras se bajaba: se pausa la descarga, no se da por fallida."""
    texto = str(e)
    return (isinstance(e, OSError) and getattr(e, "errno", None) == errno.ENOSPC) \
        or "no hay espacio suficiente" in texto or "No space left on device" in texto


def _estado_espacio(destino: str | None, bytes_restantes: int, *, libre=None) -> tuple[bool, str | None]:
    """Si al volumen de destino no le cabe lo que falta bajar, con el margen de siempre.

    Devuelve (falta, problema). Si la carpeta no está o no se puede mirar, falta es `True` y problema dice qué
    pasa: no saber el espacio libre nunca se toma por espacio suficiente.
    """
    from . import espacio
    ruta = destino or rutas.NVME
    try:
        necesario = espacio.requerido_bytes(max(0, int(bytes_restantes)), margen_gib=MARGEN_GIB)
        if libre is not None:
            disponible = int(libre() if callable(libre) else libre)
        else:
            if not os.path.isdir(ruta):
                return True, idioma.texto("cola_espacio_sin_mirar")
            disponible = shutil.disk_usage(ruta).free
    except (OSError, ValueError):
        return True, idioma.texto("cola_espacio_sin_mirar")
    return disponible < necesario, None


def _pausada_por_espacio(t: dict) -> bool:
    return t["estado"] == "pausada" and t.get("motivo_pausa") == "espacio"


def _aplicar_espacio(tid: str, destino: str | None, restantes: int | None, *, al_volver: str, libre=None) -> str:
    """Pausa una descarga a la que no le queda sitio, o reanuda la que se pausó por eso. Devuelve qué hizo: «pausada»,
    «reanudada», «terminada» (la fila ya acabó o no está) o «igual».

    El disco se mide antes, pero se decide dentro del cerrojo con el estado de ese momento: una pausa o una cancelación
    de la persona manda siempre. Solo gobierna las filas que pausó ella misma (`motivo_pausa` es «espacio»). `al_volver`
    es el estado al reanudar: «descargando» si hay un trabajador con ella, «en cola» si no. `restantes` es `None` cuando ya
    está todo bajado."""
    falta, problema = (False, None) if restantes is None else _estado_espacio(destino, restantes, libre=libre)
    mensaje = problema or idioma.texto("cola_pausada_espacio")
    with _escritura():
        fila = next((x for x in cola() if x["id"] == tid), None)
        if fila is None or fila["estado"] in FINALES_REGISTRO:
            return "terminada"
        if falta and fila["estado"] == "descargando":
            _actualizar(tid, estado="pausada", motivo_pausa="espacio", mensaje=mensaje)
            hecho = "pausada"
        elif falta and _pausada_por_espacio(fila):
            if fila.get("mensaje") != mensaje:   # de «no cabe» a «no se puede mirar», o al revés
                _actualizar(tid, mensaje=mensaje)
            return "igual"
        elif not falta and _pausada_por_espacio(fila):
            _actualizar(tid, estado=al_volver, motivo_pausa=None, mensaje=idioma.texto("cola_reanudada_espacio"),
                        reintento=False)
            hecho = "reanudada"
        else:
            return "igual"
    _log(f"{tid} en pausa: {problema or 'falta espacio en el destino'}" if hecho == "pausada"
         else f"{tid} reanudada: hay sitio en el destino")
    return hecho


def _vigilar_espacio(tid: str, destino: str | None, total: int, medir, pausa: threading.Event,
                     parar: threading.Event, salir: threading.Event, libre=None) -> None:
    """Pausa la descarga en caliente si el disco se queda corto y la reanuda sola cuando vuelve a haber sitio."""
    while not salir.wait(INTERVALO_ESPACIO):
        try:
            restantes = max(0, int(total) - int(medir()))
        except Exception:
            restantes = max(0, int(total))
        try:
            hecho = _aplicar_espacio(tid, destino, restantes or None, al_volver="descargando", libre=libre)
        except rutas.VolumenCaido:
            continue
        if hecho == "terminada":
            parar.set()
            return
        if hecho == "pausada":
            pausa.set()
        elif hecho == "reanudada":
            pausa.clear()


# ── Preparación (también la usa el menú para el diálogo de confirmación) ─────────────────────────────
class SinMotorModalidad(ValueError):
    """El recurso es de una modalidad (voz, vídeo, 3D…) o un formato que ningún motor instalable sirve aún.
    `planificar` lo devuelve como `no_disponible` con su motivo; nunca se descarga."""

    def __init__(self, modalidad: str, mensaje: str, base: str | None = None, sin_eleccion: bool = False):
        super().__init__(mensaje)
        # `sin_eleccion`: el formato no lo sirve ningún motor, aunque la modalidad sí tenga uno (diffusers no Flux).
        self.modalidad, self.base, self.sin_eleccion = modalidad, base, sin_eleccion


def _con_config(info: dict, token: str | None) -> dict:
    """La API solo da un resumen de la configuración. Si no se pudo leer la de un GGUF, se dice: con una cuenta aproximada se
    bajaría otra versión que la que enseñan la lista y la ficha."""
    from . import hf
    resumen = dict(info.get("config") or {})
    info = hf.completar_config(info, token)
    rutas_ = {a["ruta"] for a in info["archivos"]}
    if info.get("config") == resumen and "config.json" in rutas_ and any(r.lower().endswith(".gguf") for r in rutas_):
        with contextlib.suppress(ValueError):   # mal escrita: no la va a arreglar volver a intentarlo
            real = json.loads(hf.leer_archivo(info["repo"], info["sha"], "config.json", token))
            info["config"] = {**resumen, **real} if isinstance(real, dict) else resumen
    return info


def _herencia_base(info: dict) -> dict:
    """Tarea y ficha de la primera base publicada de la lista, para clasificar derivados. Si el repositorio no publica la
    suya y la base no contesta, no se sabe qué es: el fallo sale en vez de un plan equivocado."""
    from . import hf, hf_tareas
    sin_respuesta = None
    for repo in hf_tareas.modelos_base(info)[:hf_tareas.MAX_CONSULTAS_BASE_HF]:
        try:
            datos = hf.info_modelo(repo)
        except Exception as error:
            if isinstance(error, hf.ErrorRemoto) and not isinstance(error, (hf.NoEncontrado, hf.AccesoDenegado)):
                sin_respuesta = error
            from .logs_servidor import redactar
            motivo = " ".join(str(error).split()) or type(error).__name__
            hf_tareas._registro.warning("No se pudo consultar la base de HF %s: %s", repo,
                                        redactar(hf.ocultar_credenciales(motivo))[:300])
            continue
        if datos.get("pipeline_tag") in hf_tareas.TAREAS_HF:
            return {"base_pipeline_tag": datos["pipeline_tag"],
                    "model_card_markdown": datos.get("model_card_markdown")}
    if sin_respuesta and info.get("pipeline_tag") not in hf_tareas.TAREAS_HF:
        raise sin_respuesta
    return {}


def _modalidad_preparada(info: dict, clas: dict, heredado: dict | None = None) -> str:
    from . import hf_tareas
    if clas["tipo"] == "imagen":
        return "imagen"
    modalidad = hf_tareas.clasificar({**info, **(heredado or {})})["modalidad"]
    if clas["tipo"] == "audio":   # La música por su config (MiniMax Music 3); el resto, voz o audio
        tipo = str((info.get("config") or {}).get("model_type") or "")
        if tipo == "minimax_music3" or modalidad == "musica":
            return "musica"
        return modalidad
    if clas["tipo"] == "chat":
        return "multimodal" if clas.get("vision") else (
            modalidad if modalidad in ("texto", "codigo", "vector") else "texto")
    return modalidad


EXT_PICKLE = (".pt", ".pth", ".bin", ".ckpt", ".pkl", ".pickle")
# metadatos seguros que acompañan a un componente (json, txt, jinja, tokenizer y model
# card): nunca pickle ni código. Se admiten por extensión conocida y se comprueba su contenido antes de planificar.
_NOMBRES_METADATO = ("readme.md", "tokenizer.model")      # model card y vocabulario sentencepiece
_EXT_METADATO = (".json", ".txt", ".jinja", ".tiktoken")  # el .tiktoken y el sentencepiece son formato conocido
_TOPE_METADATO = 8 * 1024 * 1024                          # los metadatos son pequeños; más que eso, no se comprueban
_RE_CONTROL = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")


def _es_metadato_seguro(ruta: str) -> bool:
    """Si la extensión o el nombre de `ruta` es el de un metadato conocido (no pickle, no código)."""
    bajo = ruta.lower()
    if bajo.endswith(_EXT_METADATO):
        return True
    return bajo.rsplit("/", 1)[-1] in _NOMBRES_METADATO


def _verificar_contenido_metadato(info: dict, fila: dict, archivo: str, token: str | None) -> None:
    """Comprueba el contenido de un metadato antes de planificarlo: el JSON debe parsear y el texto debe ser texto.
    Un pickle disfrazado de .json o .txt se rechaza aquí: la extensión sola no basta (esta regla)."""
    tam = int(fila.get("tam") or 0)
    if tam > _TOPE_METADATO:
        raise ValueError(f"{archivo}: metadato demasiado grande ({tam} bytes) para comprobar su contenido")
    from . import hf
    try:
        datos = hf.leer_archivo(info["repo"], info["sha"], archivo, token, max_bytes=_TOPE_METADATO)
    except Exception as e:   # noqa: BLE001
        raise ValueError(f"{archivo}: no se pudo comprobar el contenido del metadato ({type(e).__name__})") from e
    bajo = archivo.lower()
    if bajo.endswith(".json"):
        try:
            json.loads(datos.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            raise ValueError(f"{archivo}: no es JSON válido; no es un metadato seguro") from None
        return
    if bajo.endswith(".tiktoken") or bajo.rsplit("/", 1)[-1] == "tokenizer.model":
        return   # vocabularios en su formato binario conocido; la extensión es la garantía
    try:
        texto = datos.decode("utf-8")
    except UnicodeDecodeError:
        raise ValueError(f"{archivo}: no es texto UTF-8; no es un metadato seguro") from None
    if _RE_CONTROL.search(texto):
        raise ValueError(f"{archivo}: contiene caracteres de control binarios; no es un metadato seguro")


def _validar_archivo_componente(info: dict, fila: dict, archivo: str, token: str | None) -> None:
    """Guardia anti-pickle de un archivo suelto (clasificación): los pesos .safetensors/.gguf pasan; los
    metadatos seguros (json, txt, tokenizer, model card) pasan solo si su contenido se comprueba; el pickle
    (.pt, .pth, .bin, .ckpt, .pkl) y el código (.py, .onnx, .h5…) siguen rechazados siempre."""
    bajo = archivo.lower()
    if bajo.endswith(EXT_PICKLE):
        raise ValueError(f"{archivo}: un pickle (.pt, .pth, .bin, .ckpt, .pkl) nunca se descarga como componente; "
                         "solo .safetensors, .gguf y metadatos seguros")
    from . import hf
    if hf._coincide(archivo, hf.PROHIBIDOS):
        raise ValueError(f"{archivo}: código o formato ejecutable no se descarga como componente")
    if bajo.endswith((".safetensors", ".gguf")):
        return
    if _es_metadato_seguro(archivo):
        _verificar_contenido_metadato(info, fila, archivo, token)
        return
    raise ValueError(f"{archivo}: solo se admiten pesos .safetensors o .gguf y metadatos seguros "
                     "(json, txt, tokenizer y model card); nunca pickle")


def _aceptacion_pendiente(bloque: dict, token: str | None) -> dict | None:
    """Si el bloque exige aceptar una licencia en el Hub y la cuenta del usuario aún no tiene acceso, devuelve la
    ficha de aceptación (url, licencia, motivo); si no la exige o el token ya tiene acceso, `None`.

    Comprobación autenticada al propio Hub sobre el contenido de un archivo (el Hub publica los metadatos y el hash de
    DINOv3 sin token, pero el **contenido** exige haber aceptado la licencia): si `resolve` responde, el token ve el
    repo; si da 401/403, falta aceptar. Sin token o sin red no se puede confirmar, así que se mantiene pendiente
    (falla cerrado: Brida nunca acepta la licencia por el usuario)."""
    acept = bloque.get("requiere_aceptacion")
    if not isinstance(acept, dict) or not acept.get("url"):
        return None
    from . import hf
    if not token:
        return acept
    ruta = next((a["ruta"] for a in bloque.get("archivos") or [] if a.get("ruta")), None)
    if not ruta:
        return acept
    destino = hf.url(f"{bloque['repo']}/resolve/{bloque['commit']}/{ruta}")
    try:
        with hf.abrir(destino, token=token, cabeceras={"Range": "bytes=0-0"}, solo_hosts_pesos=True) as r:
            r.read(1)
        return None
    except hf.AccesoDenegado:
        return acept
    except (hf.ErrorRed, hf.ErrorRemoto, ValueError):
        return acept


class AceptacionLicenciaPendiente(ValueError):
    """ACE Music: los pesos de un motor exigen aceptar su licencia (no es gated en el Hub); la ficha va en
    «ficha», para que la app la muestre en el idioma de la persona y la acepte explícitamente."""

    def __init__(self, repo: str, ficha: dict) -> None:
        super().__init__(idioma.texto("aceptacion_licencia_pendiente", repo=repo, nombre=ficha.get("nombre")))
        self.repo = repo
        self.ficha = ficha


def _aceptacion_local(bloque: dict) -> dict | None:
    """ACE Music: la ficha de aceptación local que exige el bloque de pesos (su licencia no es gated en el Hub,
    pero exige aceptación explícita antes de bajar los pesos), o None si no la exige."""
    acept = bloque.get("requiere_aceptacion_local")
    return acept if isinstance(acept, dict) and acept.get("url") else None


def _aceptacion_local_registrada(repo: str) -> bool:
    """¿La aceptación local de la licencia de `repo` ya está guardada? Solo cuenta un registro con `aceptada` en true."""
    registro = util.leer_json(LICENCIAS_MODELOS, None)
    entrada = registro.get(repo) if isinstance(registro, dict) else None
    return isinstance(entrada, dict) and entrada.get("aceptada") is True


def _exigir_aceptacion_local(entrada: dict) -> None:
    """Puerta común de licencia para preparar, actualizar o reanudar una descarga HF."""
    repo = str(entrada.get("repo") or "")
    ficha = ficha_licencia_pesos(repo)
    if ficha and not ficha["aceptada"]:
        raise AceptacionLicenciaPendiente(repo, ficha)


def ficha_licencia_pesos(repo: str) -> dict | None:
    """ACE Music: la ficha de licencia de los pesos de `repo` según el registro (nombre, texto original, política
    de uso y resumen por idioma, con su estado de aceptación), o None si el registro no la declara. La usa la app
    antes de la primera descarga y la orden `licencia-modelo`."""
    from . import hf, motores
    hf._validar_repo(str(repo))
    for m in motores.registro().values():
        for bloque in m.get("pesos") or []:
            if bloque.get("repo", "").casefold() != repo.casefold():
                continue
            acept = _aceptacion_local(bloque)
            if not acept:
                continue
            ficha = dict(acept)
            ficha["repo"] = bloque["repo"]
            ficha["aceptada"] = _aceptacion_local_registrada(bloque["repo"])
            return ficha
    return None


def registrar_aceptacion_local(repo: str, nota: str = "") -> dict:
    """Guarda la aceptación de la licencia de un repo de pesos (escritura atómica). Solo se registra lo que el
    registro declara que se puede aceptar, y la decisión es explícita de quien llama (Brida nunca acepta por la
    persona). Devuelve la entrada guardada."""
    from . import hf
    hf._validar_repo(str(repo))
    ficha = ficha_licencia_pesos(repo)
    if not ficha:
        raise ValueError(idioma.texto("licencia_no_declarada", repo=repo))
    repo = ficha["repo"]
    registro = util.leer_json(LICENCIAS_MODELOS, None)
    if not isinstance(registro, dict):
        registro = {}
    entrada = {"aceptada": True, "repo": repo,
               "licencia": str(ficha.get("nombre") or ""), "url": str(ficha.get("url") or ""),
               "fecha": time.strftime("%F %T"), "nota": str(nota)[:200]}
    registro[repo] = entrada
    util.guardar_json(LICENCIAS_MODELOS, registro, 0o600)
    return entrada


def _preparar_pesos_motor(entrada: dict, token: str | None) -> dict:
    """Los pesos que un motor carga por su cuenta (Seed-VC), según su lista cerrada `pesos` del registro: repo, commit y
    archivos exactos. Un pickle (.pt, .pth, .bin…) solo entra si está en esa lista con su sha256 LFS y el del Hub
    coincide («pickle permitido con hash»); cualquier otro pickle sigue rechazado. Se cargan con torch ≥ 2.6 y
    TORCH_FORCE_WEIGHTS_ONLY_LOAD=1 (ver `conversion_ejecutor.py`).

    Referencia por archivo: **exactamente una** de `sha256` (contenido) o `git_oid` (SHA-1 del blob git, lo que el
    Hub publica de los archivos pequeños que no son LFS), siempre con su `bytes`. Sin referencia no se descarga nada.
    `sha256`: el Hub solo publica `lfs.sha256` de los LFS; el contraste con el Hub se hace **solo cuando el Hub aporta
    `sha256`** y el del catálogo se comprueba sobre el temporal antes de publicarlo. Para Phonon, la API pública
    `?blobs=true` da el `blobId` de los ficheros pequeños y el SHA-256 LFS sin entregar contenido ni usar cuenta.
    En otros repos restringidos, `git_oid` se contrasta con `paths-info` autenticado tras confirmar el acceso.
    Después se verifica el archivo descargado con el hash de blob git en el temporal. `bytes` se contrasta con el
    `tam` del Hub cuando lo hay."""
    from . import hf, motores
    ident = motores.resolver(str(entrada["para_motor"]))
    m = motores.registro().get(ident) or {}
    bloque = next((p for p in m.get("pesos") or [] if p.get("repo") == entrada["repo"]), None)
    if not bloque:
        raise ValueError(f"{entrada['repo']} no está en la lista cerrada de pesos de {ident}")
    commit = str(bloque.get("commit") or "")
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError(f"{entrada['repo']}: revisión flotante o no fijada; se rechaza")
    _exigir_aceptacion_local(entrada)
    pendiente = _aceptacion_pendiente(bloque, token)
    if pendiente is not None:
        raise ValueError(f"{entrada['repo']}: requiere aceptar la licencia en {pendiente['url']}; no se descarga")
    info = hf.info_modelo(entrada["repo"], commit, token)
    if info["sha"] != commit:
        raise ValueError("el Hub no devuelve el commit fijado en la lista cerrada")
    catalogo_phonon = ident == "mlx-audio" and bloque.get("catalogo_modelo") is True \
        and info.get("gated") == "auto"
    filas = {a["ruta"]: a for a in info["archivos"]}
    normales, pickles, verificar_local, verificar_oid, sin_hash_hub = [], [], {}, {}, []
    total = 0
    for a in bloque["archivos"]:
        hf._validar_ruta(a["ruta"])
        fila = filas.get(a["ruta"])
        if not fila:
            raise ValueError(f"{entrada['repo']}@{commit[:8]} no tiene {a['ruta']}")
        sha_catalogo = str(a.get("sha256") or "").lower()
        oid_catalogo = str(a.get("git_oid") or "").lower()
        if bool(sha_catalogo) == bool(oid_catalogo):
            raise ValueError(f"{a['ruta']}: hace falta exactamente una referencia (sha256 o git_oid) en la lista cerrada")
        if sha_catalogo and not re.fullmatch(r"[0-9a-f]{64}", sha_catalogo):
            raise ValueError(f"{a['ruta']}: el sha256 del catálogo no es válido")
        if oid_catalogo and not re.fullmatch(r"[0-9a-f]{40}", oid_catalogo):
            raise ValueError(f"{a['ruta']}: el oid git del catálogo no es válido")
        if not a.get("bytes") or int(a["bytes"]) <= 0:
            raise ValueError(f"{a['ruta']}: falta su tamaño en la lista cerrada")
        if int(fila["tam"]) != int(a["bytes"]):
            raise ValueError(f"{a['ruta']}: el tamaño del Hub no es el de la lista cerrada")
        sha_hub = str(fila.get("sha256") or "").lower()
        # Solo se contrasta con el Hub cuando el Hub publica hash (LFS); los no LFS no lo tienen.
        if sha_hub and sha_catalogo and sha_hub != sha_catalogo:
            raise ValueError(f"{a['ruta']}: el sha256 del Hub no es el de la lista cerrada")
        if sha_catalogo:
            verificar_local[a["ruta"]] = sha_catalogo
            if not sha_hub:
                sin_hash_hub.append(a["ruta"])   # el Hub no lo publica: se comprueba sobre el archivo bajado
        else:
            verificar_oid[a["ruta"]] = oid_catalogo
        if a["ruta"].lower().endswith(EXT_PICKLE):
            if not sha_catalogo:
                raise ValueError(f"{a['ruta']}: un pickle solo con su sha256 en la lista cerrada")
            pickles.append({"ruta": a["ruta"], "sha256": sha_catalogo, "tam": int(fila["tam"])})
        else:
            normales.append(a["ruta"])
        total += int(fila["tam"])
    if verificar_oid and not (token is None and info.get("gated") is False):
        # Repos restringidos validan los OID vía paths-info autenticado. En repos públicos, el SHA fijado de la
        # revisión ya vincula el árbol y cada OID del catálogo; el tamaño se contrasta con info_modelo y el OID se
        # vuelve a verificar sobre cada archivo descargado. Así no se exige una cuenta HF para un repo público.
        if catalogo_phonon and token is None:
            oids = {ruta: filas.get(ruta) or {} for ruta in verificar_oid}
        else:
            oids = {f["ruta"]: f for f in hf.paths_info(entrada["repo"], commit, list(verificar_oid), token)}
        bytes_catalogo = {a["ruta"]: int(a["bytes"]) for a in bloque["archivos"]}
        for ruta, esperado in verificar_oid.items():
            fila_oid = oids.get(ruta) or {}
            oid_hub = fila_oid.get("git_oid") or fila_oid.get("oid")
            tam_hub = fila_oid.get("tam")
            if not oid_hub:
                raise ValueError(f"{ruta}: paths-info no devolvió su oid en la revisión fijada")
            if str(oid_hub).lower() != esperado:
                raise ValueError(f"{ruta}: el oid del Hub no es el de la lista cerrada")
            if tam_hub is not None and int(tam_hub) != bytes_catalogo[ruta]:
                raise ValueError(f"{ruta}: el tamaño de paths-info no es el de la lista cerrada")
    clas = {"formato": "pesos-motor", "tipo": "motor", "vision": False, "motor": ident,
            "motivo": f"pesos de {m.get('nombre', ident)} (lista fija, cada archivo con su huella)"}
    return {"origen": "hf", "repo": info["repo"], "sha": info["sha"], "clasificacion": clas,
            "plan": {"patrones": [hf._patron_literal(r) for r in normales], "archivos": [*normales,
                     *[p["ruta"] for p in pickles]], "pickles": pickles, "verificar_local": verificar_local,
                     "verificar_oid": verificar_oid, "verificar_sin_hash_hub": sin_hash_hub,
                     "bytes": total, "gguf": None, "mmproj": None},
            "modalidad": (m.get("modalidades") or [None])[0], "base_motor": None, "para_motor": ident,
            "archivos_info": [filas[a["ruta"]] for a in bloque["archivos"]], "bytes": total, "destino": rutas.HF_HUB,
            "licencia": info.get("licencia"), "licencia_fuente": info.get("licencia_fuente"),
            "gated": info.get("gated"), "con_token": bool(token), "config": {}}


def _bloque_pesos_catalogo(repo: str) -> tuple[str, dict] | None:
    """Bloque de pesos fijados que también representa un modelo del catálogo del motor."""
    from . import motores
    for ident, motor in motores.registro().items():
        conocidos = {str(f.get("repo") or "").casefold() for f in motor.get("modelos_conocidos") or []}
        for bloque in motor.get("pesos") or []:
            if (bloque.get("catalogo_modelo") is True
                    and str(bloque.get("repo") or "").casefold() == repo.casefold()
                    and repo.casefold() in conocidos):
                return ident, bloque
    return None


def _mensaje_gated(repo: str, plan: dict | None, error: BaseException) -> str | None:
    """Texto accionable para una denegación HTTP de un modelo que el Hub marca gated."""
    gated = (plan or {}).get("gated")
    catalogo = _bloque_pesos_catalogo(repo)
    if catalogo and gated is None:
        gated = catalogo[1].get("gated")
    codigo = getattr(error, "codigo", None)
    if codigo not in (401, 403):
        m = re.search(r"\((401|403)\)", str(error))
        codigo = int(m.group(1)) if m else None
    if gated not in (True, "auto", "manual") or codigo not in (401, 403):
        return None
    return (f"{repo}: acepta las condiciones del modelo en https://huggingface.co/{repo} y vuelve a descargarlo; "
            "la descarga se revirtió y el modelo no quedó instalado.")


def _archivos_exactos(plan: dict) -> list[dict] | None:
    """Para una lista cerrada (`pesos-motor`), todos sus archivos con **exactamente una** referencia del catálogo
    (SHA-256 del contenido u `oid` git del blob) y su tamaño, para que la descarga los compruebe uno a uno sobre el
    archivo bajado (git_oid). Cualquier otro plan devuelve `None` y sigue el camino de siempre."""
    if (plan.get("clasificacion") or {}).get("formato") != "pesos-motor":
        return None
    info = {a["ruta"]: a for a in plan.get("archivos_info") or []}
    datos = plan["plan"]
    hashes = datos.get("verificar_local") or {}
    oids = datos.get("verificar_oid") or {}
    salida = []
    for ruta in datos["archivos"]:
        fila, sha, oid = info.get(ruta), hashes.get(ruta), oids.get(ruta)
        if not fila:
            raise RuntimeError(f"{plan['repo']}/{ruta}: falta su tamaño en la lista cerrada")
        if bool(sha) == bool(oid):
            raise RuntimeError(f"{plan['repo']}/{ruta}: hace falta exactamente una referencia (sha256 o git_oid)")
        salida.append({"ruta": ruta, "tam": int(fila["tam"]), **({"sha256": sha} if sha else {"git_oid": oid})})
    return salida


def _verificar_catalogo(plan: dict) -> list[str]:
    """Referencias del catálogo de los archivos de la lista cerrada que no cubre el Hub: el SHA-256 de los no LFS (de
    los que el Hub no publica hash) y el `oid` git de los que solo tienen esa referencia, recalculados sobre el
    archivo de la instantánea. Devuelve las discrepancias (vacía = todo bien). Los LFS ya los cubre `hf.verificar` con
    el Hub y la propia descarga los contrasta antes de publicarlos; no se releen aquí (serían decenas de GB)."""
    datos = plan.get("plan") or {}
    hashes = datos.get("verificar_local") or {}
    oids = datos.get("verificar_oid") or {}
    rutas_sin_hash = [r for r in datos.get("verificar_sin_hash_hub") or [] if r in hashes]
    if not rutas_sin_hash and not oids:
        return []
    from . import hf
    instantanea = os.path.join(rutas.HF_HUB, "models--" + plan["repo"].replace("/", "--"), "snapshots", plan["sha"])
    problemas = []
    for ruta, esperado in [(r, hashes[r]) for r in rutas_sin_hash] + list(oids.items()):
        archivo = os.path.join(instantanea, *ruta.split("/"))
        if not os.path.isfile(archivo):
            problemas.append(f"{ruta}: falta en la instantánea")
            continue
        try:
            obtenido = hf.sha256_archivo(archivo) if ruta in hashes else hf.git_oid_archivo(archivo)
        except OSError as e:
            problemas.append(f"{ruta}: no se pudo leer ({e.strerror})")
            continue
        if obtenido.lower() != str(esperado).lower():
            problemas.append(f"{ruta}: {obtenido[:12]}… distinto de la lista cerrada {str(esperado)[:12]}…")
    return problemas


def _preparar_componente(info: dict, clas: dict, archivo: str, token: str | None, carpeta: str | None = None) -> dict:
    """UN archivo de un repo de HF (componentes de MiniMax H3 de Comfy-Org, LoRA de Sentinel7/h3…), a la caché de HF de la raíz de datos (el volumen de
    datos) y enlazado en su carpeta de ComfyUI. Si la ruta es <modelo>/<versión> de Civitai (así se organiza Sentinel7/h3), sus metadatos de Civitai
    irán al sidecar para las exclusiones fijas."""
    from . import hf, hf_tareas
    hf._validar_ruta(archivo)
    fila = next((a for a in info["archivos"] if a["ruta"] == archivo), None)
    if not fila:
        raise ValueError(f"{info['repo']} no tiene el archivo {archivo[:200]}")
    _validar_archivo_componente(info, fila, archivo, token)
    if carpeta is None:
        claves = [] if "/" in archivo and archivo.split("/", 1)[0] in hf.CARPETAS_COMFY else \
            hf.claves_safetensors_remotas(info["repo"], info["sha"], archivo, token)
        carpeta = hf.carpeta_comfyui(archivo, claves)
    civitai_ids = re.fullmatch(r"(\d{1,10})/(\d{1,10})/[^/]+", archivo)
    modalidad = hf_tareas.clasificar(info)["modalidad"]
    if modalidad in ("otro", "texto", "codigo", "multimodal"):
        modalidad = "imagen"
    if re.search(r"minimax[_-]?h3|(^|[^a-z0-9])h3([^a-z0-9]|$)", f"{info['repo']} {archivo}".lower()):
        modalidad = "video"
    if re.search(r"yue2|sheetsage2|ace[_-]?step[_-]?(v)?1[._]?5|ace_1\.5", f"{info['repo']} {archivo}".lower()):
        modalidad = "musica"   # YuE2 y ACE-Step 1.5 por ComfyUI
    clas = {**clas, "formato": "componente-comfyui", "tipo": "imagen", "carpeta_comfyui": carpeta,
            "motivo": idioma.texto("clasificacion_comfyui_suelto", carpeta=carpeta)}
    return {"origen": "hf", "repo": info["repo"], "sha": info["sha"], "clasificacion": clas,
            "plan": {"patrones": [archivo], "archivos": [archivo], "bytes": int(fila["tam"]), "gguf": None,
                     "mmproj": None},
            "modalidad": modalidad, "base_motor": "comfyui" if modalidad == "musica" else None,
            "archivos_info": [fila], "bytes": int(fila["tam"]),
            "destino": rutas.HF_HUB, "licencia": info.get("licencia"), "licencia_fuente": info.get("licencia_fuente"),
            "gated": info.get("gated"), "con_token": bool(token), "config": {},
            "civitai": {"modelo_id": int(civitai_ids.group(1)), "version_id": int(civitai_ids.group(2))}
            if civitai_ids else None,
            "sensible": "not-for-all-audiences" in [str(t).lower() for t in info.get("tags") or []]}


def _veredicto_voz(clas: dict, info: dict, modalidad: str) -> dict:
    """Veredicto de encaje de un plan de voz (TTS/STT/música): el motor de destino, el subtipo y si está instalado."""
    from . import motores
    pt = str(info.get("pipeline_tag") or "")
    subtipo = "tts" if pt == "text-to-speech" else "stt" if pt == "automatic-speech-recognition" else None
    instalado = motores.instalado("mlx-audio")
    instalable = motores.instalable("mlx-audio")
    if not instalado and not instalable:
        raise SinMotorModalidad(
            modalidad,
            idioma.texto("sin_motor_voz", repo=info.get("repo", ""),
                         motivo=motores.motivo_no_instalable("mlx-audio") or idioma.texto("motivo_sin_receta")))
    return {"motor": "mlx-audio", "subtipo": subtipo, "instalado": instalado, "instalable": instalable,
            "motivo": None if instalado else idioma.texto("motivo_mlx_audio_no_instalado")}


MOTORES_EMBEDDINGS = ("egemma", "mlx-vlm-embed")


def _veredicto_embeddings(clas: dict, info: dict, entrada: dict, modalidad: str) -> dict:
    """Veredicto de encaje de un plan de embeddings: solo el modelo que sirve cada servicio de Brida.

    Cada servicio de embeddings en loopback carga un modelo concreto (el del registro); otro distinto se rechaza con el
    motivo explícito, nunca en silencio ni con un mensaje genérico.
    """
    from . import aprovision_plan, motores
    repo = str(info.get("repo") or entrada.get("repo") or "").lower()
    specs = {ident: (motores.registro().get(ident) or {}).get("modelo") or {} for ident in MOTORES_EMBEDDINGS}
    ident = next((i for i, s in specs.items() if repo in {str(s.get("repo") or "").lower(),
                                                          str(s.get("pesos") or "").lower()} - {""}), None)
    if ident is None:
        spec = specs["egemma"]
        raise SinMotorModalidad(
            modalidad,
            idioma.texto("sin_motor_embeddings_spec", repo=entrada["repo"], repo_spec=spec.get("repo"),
                         pesos=spec.get("pesos")))
    real = aprovision_plan.motor_real(ident)
    instalado = motores.instalado(ident)
    instalable = motores.instalable(real)
    if not instalado and not instalable:
        raise SinMotorModalidad(
            modalidad,
            idioma.texto("sin_motor_embeddings_instalacion", repo=entrada["repo"], motor=ident,
                         motivo=motores.motivo_no_instalable(real) or idioma.texto("motivo_sin_receta")))
    return {"motor": ident, "subtipo": None, "instalado": instalado, "instalable": instalable,
            "motivo": None if instalado else idioma.texto("motivo_embeddings_no_instalado", motor=ident)}


def preparar(entrada: dict) -> dict:
    """Metadatos y plan, sin descargar: qué es, qué archivos, cuánto ocupa, dónde va y si cabe."""
    from . import civitai, encaje, hf
    if entrada["origen"] == "hf":
        if entrada.get("para_motor"):   # Pesos de un motor (lista cerrada del registro)
            # La licencia local se acepta antes de leer credenciales, igual que en la ruta genérica.
            _exigir_aceptacion_local(entrada)
            return _preparar_pesos_motor(entrada, credenciales.leer("hf"))
        catalogo = _bloque_pesos_catalogo(str(entrada.get("repo") or ""))
        if catalogo:
            ident, bloque = catalogo
            commit = str(bloque.get("commit") or "")
            if entrada.get("revision") not in (None, "", commit):
                raise ValueError(f"{entrada['repo']}: el catálogo fija la revisión {commit}; vuelve a elegir el modelo")
            fijada = {**entrada, "para_motor": ident}
            try:
                return _preparar_pesos_motor(fijada, credenciales.leer("hf"))
            except Exception as e:
                mensaje = _mensaje_gated(str(entrada["repo"]), {"gated": bloque.get("gated")}, e)
                if mensaje:
                    raise PermissionError(mensaje) from None
                raise
        # No se consulta el Hub ni se completa la clasificación antes de la aceptación local.
        _exigir_aceptacion_local(entrada)
        token = credenciales.leer("hf")
        info = hf.info_modelo(entrada["repo"], entrada.get("revision"), token)
        info = _con_config(info, token)
        heredado = _herencia_base(info)
        clas = hf.clasificar({**info, **heredado})
        archivo_suelto = entrada.get("archivo")
        if archivo_suelto and entrada.get("componente_comfyui"):
            # Un componente que pide un flujo oficial de ComfyUI, con la carpeta del blueprint (aunque el repo,
            # entero, parezca de chat: p. ej. un codificador de texto Qwen).
            carpeta = entrada["componente_comfyui"]
            if carpeta not in hf.CARPETAS_COMFY:
                raise ValueError("carpeta de ComfyUI no admitida")
            return _preparar_componente(info, clas, archivo_suelto, token, carpeta=carpeta)
        # un repo de modelo entero (MLX, transformers, GGUF…) se descarga completo; un
        # fragmento o un metadato suyo no es un componente de ComfyUI. La unidad es el modelo con su formato real.
        if archivo_suelto and clas["tipo"] != "chat" and not hf.es_repo_modelo_completo(info, clas):
            return _preparar_componente(info, clas, archivo_suelto, token)
        # un repo de componentes (Comfy-Org: sus pesos viven en carpetas de ComfyUI) no es
        # un modelo: bajarlo entero bajaría todas las cuantizaciones y variantes. Cada componente se planifica solo.
        if hf.es_repo_componentes(info):
            raise ValueError(f"{info['repo']}: es un repositorio de componentes de ComfyUI (sus pesos viven en "
                             "carpetas como diffusion_models/ o text_encoders/); descargarlo entero bajaría todas "
                             "las cuantizaciones y variantes. Descarga los componentes que necesita tu plantilla o "
                             "flujo: cada archivo se planifica solo, con su carpeta.")
        modalidad = _modalidad_preparada(info, clas, heredado)
        if clas["tipo"] == "audio" and clas["formato"] == "audio-mlx":
            # Voz (TTS/STT) y música en MLX: plan con motor mlx-audio y veredicto de encaje.
            veredicto = _veredicto_voz(clas, info, modalidad)
            clas = {**clas, "motor": "mlx-audio", "subtipo": veredicto["subtipo"], "encaje": veredicto}
        elif clas["tipo"] == "embeddings" and clas["formato"] == "embeddings-mlx":
            # Embeddings en MLX: el servicio de Brida que carga ese modelo, y su veredicto.
            veredicto = _veredicto_embeddings(clas, info, entrada, modalidad)
            clas = {**clas, "motor": veredicto["motor"], "subtipo": None, "encaje": veredicto}
        elif clas["tipo"] == "otro" and clas.get("catalogada") and modalidad != "vector":
            # Una tarea desconocida se conserva para descargarla; aquí solo se rechazan las
            # tareas catalogadas que ningún motor planifica (reranker, whisper-transformers).
            nombre = idioma.nombre_modalidad(modalidad)
            raise SinMotorModalidad(modalidad, f"{entrada['repo']} ({nombre}): {clas['motivo']}")
        if clas["formato"] == "imagen-diffusers":
            flux = "flux" in f"{info.get('repo')} {' '.join(info.get('tags') or [])}".lower()
            raise SinMotorModalidad("imagen",
                                    idioma.texto("sin_motor_diffusers_flux" if flux else "sin_motor_diffusers"),
                                    base="flux" if flux else None, sin_eleccion=not flux)
        ya = _ya_dado_de_alta(info["repo"], info["sha"])
        if ya:
            raise ValueError(f"{info['repo']} (esa misma versión) ya está dado de alta como «{ya}»")
        if clas["formato"] == "gguf":
            from . import memoria
            perfil = memoria.perfil_para_modelos()
            plan, juicio, _ = encaje.elegir(info, clas, modalidad, perfil, encaje.evaluador(perfil),
                                            preferido=archivo_suelto)
            if juicio["cabe"] is False and not archivo_suelto:
                raise hf.NoCabe(idioma.texto("ninguna_version_cabe"))
        else:
            plan = hf.elegir_archivos(info, clas["formato"])
        for r in [plan.get("gguf"), plan.get("mmproj"), *plan["archivos"]]:
            hf._validar_ruta(r)   # nombres que vienen del Hub: nada de rutas absolutas ni «..»
        if entrada.get("archivo") and clas["formato"] == "imagen-archivo":
            plan["patrones"] = [entrada["archivo"]]
        destino = rutas.HF_HUB
        return {"origen": "hf", "repo": info["repo"], "sha": info["sha"], "clasificacion": clas, "plan": plan,
                "modalidad": modalidad, "base_motor": "flux" if clas["formato"] == "imagen-mflux" else None,
                "archivos_info": [a for a in info["archivos"] if a["ruta"] in set(plan["archivos"])],
                "bytes": plan["bytes"], "destino": destino, "licencia": info.get("licencia"),
                "licencia_fuente": info.get("licencia_fuente"), "gated": info.get("gated"), "con_token": bool(token),
                # `planificar` evalúa la memoria con el config real (antes no le llegaba y decía siempre «no
                # cabe»).
                "config": dict(info.get("config") or {}), "gguf": info.get("gguf"), "archivo_pedido": archivo_suelto,
                "archivos_repo": info["archivos"]}   # los que no se bajan también cuentan: `encaje` mira si faltan pesos
    token = credenciales.leer("civitai")
    m = None
    if not entrada.get("version"):
        m = civitai.modelo(int(entrada["modelo"]), token)
        entrada = {**entrada, "version": int((m.get("modelVersions") or [{}])[0].get("id"))}
    v = civitai.version(int(entrada["version"]), token)
    if m is None and isinstance(v.get("modelId"), int):
        # E2E: los permisos son del modelo, no de la versión; sin ellos el plan los daba vacíos. Un fallo aquí no
        # impide planificar: quedan null, como antes.
        try:
            m = civitai.modelo(int(v["modelId"]), token)
        except Exception:   # noqa: BLE001
            m = None
    # App: el archivo concreto que eligió el usuario (`archivo` o `file_id`); si no, el principal.
    fid = entrada.get("archivo", entrada.get("file_id"))
    if fid is not None and not (isinstance(fid, int) or (isinstance(fid, str) and fid.isdigit())):
        raise ValueError("el archivo de Civitai debe ser su id numérico")
    archivo = civitai.elegir_archivo(v, int(fid) if fid is not None else None)
    if not token and archivo.get("downloadUrl") and civitai.exige_cuenta(archivo["downloadUrl"]):
        raise PermissionError("Civitai exige cuenta para descargar este archivo (401): vincula la cuenta de Civitai")
    tipo = (v.get("model") or {}).get("type") or ""
    destino = civitai.destino(v, archivo, tipo)
    from . import explorar
    return {"origen": "civitai", "version": int(entrada["version"]), "file_id": archivo.get("id"),
            "modalidad": explorar._modalidad_cv(tipo, [v.get("baseModel")])[0],
            "nombre": (v.get("model") or {}).get("name"),
            "tipo": tipo, "base": v.get("baseModel"), "archivo": archivo, "bytes": int(float(archivo.get("sizeKB") or 0) * 1024),
            "destino": destino, "con_token": bool(token),
            # Lo que irá al sidecar `.civitai.json`, para enseñarlo en el plan.
            "modelo_id": v.get("modelId") if isinstance(v.get("modelId"), int) else None,
            "palabras": [str(w)[:200] for w in (v.get("trainedWords") or []) if isinstance(w, str)][:50],
            "permisos": explorar._permisos(m) if isinstance(m, dict) else None}


def _alta_componente(plan: dict, snapshot: str) -> dict:
    """Enlaza el archivo verificado en su carpeta de ComfyUI y, si viene de una versión de Civitai, escribe su sidecar
    con las marcas (minor, poi, nsfw), las palabras clave y la base. Un fallo de Civitai no tumba la descarga: sin
    ficha verificada queda una mínima `sin_verificar` y `generar` la rechaza hasta volver a darla de alta."""
    from . import civitai, imagen
    archivo = os.path.join(snapshot, plan["plan"]["archivos"][0])
    enlace = imagen.enlazar_para_comfyui(archivo, plan["clasificacion"].get("carpeta_comfyui") or "checkpoints")
    detalle = idioma.texto("detalle_componente", ruta=ruta_visible(os.path.dirname(enlace)))
    ids = plan.get("civitai")
    if not ids:   # Procedencia de HF junto al archivo, para la ficha del Estudio
        util.guardar_json(enlace + ".hf.json", {"origen": "huggingface", "repo": plan["repo"], "revision": plan["sha"],
                                                "archivo": plan["plan"]["archivos"][0], "licencia": plan.get("licencia"),
                                                "gated": plan.get("gated"), "fecha": time.strftime("%F %T")}, 0o644)
    if ids:
        try:
            token = credenciales.leer("civitai")
            v = civitai.version(int(ids["version_id"]), token)
            m = civitai.modelo(int(ids["modelo_id"]), token)
            ficha = civitai.ficha(v, None, m, sha256=cache_hf.sha256_de(archivo))
            if plan.get("sensible"):
                ficha["nsfw"] = True
            ficha["espejo"] = {"fuente": "huggingface", "repo": plan["repo"], "commit": plan["sha"],
                               "archivo": plan["plan"]["archivos"][0]}
            util.guardar_json(enlace + ".civitai.json", ficha, 0o644)
            from . import indice_instalados
            indice_instalados.anotar(enlace + ".civitai.json", ficha)
            detalle += idioma.texto("detalle_componente_ficha", modelo_id=ids["modelo_id"],
                                    version_id=ids["version_id"], base=ficha.get("baseModel"))
        except Exception as e:   # noqa: BLE001
            # Falla cerrado: una ficha mínima «sin verificar» que `generar` rechaza (sin marcas no hay exclusiones).
            util.guardar_json(enlace + ".civitai.json", {
                "origen": "civitai", "sin_verificar": True, "nombre": os.path.basename(archivo),
                "modelo_id": ids["modelo_id"], "version_id": ids["version_id"], "nsfw": bool(plan.get("sensible")),
                "espejo": {"fuente": "huggingface", "repo": plan["repo"], "commit": plan["sha"],
                           "archivo": plan["plan"]["archivos"][0]}}, 0o644)
            detalle += idioma.texto("detalle_componente_sin_ficha", error=type(e).__name__)
    return {"estado": "ok", "detalle": detalle}


def _ya_dado_de_alta(repo: str, sha: str) -> str | None:
    """Id del catálogo de chat o de imagen que ya tiene ese repo y commit (no repetir lo presente)."""
    from . import imagen
    cat = util.leer_json(rutas.CATALOGO, {}) or {}
    over = util.leer_json(rutas.OVERRIDES, {}) or {}
    for ident, spec in [*cat.get("modelos", cat).items(), *over.items(), *imagen.catalogo().items()]:
        # En el catálogo de chat `origen` es un texto («override», «escaneo»); en el de imagen, un diccionario.
        o = spec.get("origen_descarga") or (spec.get("origen") if isinstance(spec.get("origen"), dict) else {})
        if (o.get("repo") or "").lower() == repo.lower() and o.get("commit") in (sha, sha[:12]):
            return ident
        marca = f"models--{repo.replace('/', '--')}/snapshots/{sha}"
        if any(marca in str(v) for v in (spec.get("ruta"), spec.get("pesos"))):
            return ident
    return None


def _por_bajar(plan: dict) -> int:
    """Lo que esta descarga añadirá al disco: ni lo que ya está entero ni los tramos de una anterior ocupan otra vez."""
    from . import hf, rangos
    if plan["origen"] != "hf":
        return plan["bytes"]
    blobs, suyos, hechos = os.path.join(hf._carpeta_repo(rutas.HF_HUB, plan["repo"]), "blobs"), set(plan["plan"]["archivos"]), 0
    for a in plan.get("archivos_info") or []:
        if a["ruta"] in suyos and a.get("sha256"):
            blob = os.path.join(blobs, a["sha256"])
            hechos += a["tam"] if os.path.isfile(blob) and os.path.getsize(blob) == a["tam"] else rangos.bytes_de(blob)
    return max(0, plan["bytes"] - hechos)


def _espacio(bytes_necesarios: int, destino: str | None = None) -> None:
    from . import espacio
    espacio.comprobar(destino or rutas.NVME, bytes_necesarios, margen_gib=MARGEN_GIB)


def _vigilar_progreso(tid: str, medir, total: int, parar: threading.Event) -> None:
    while not parar.wait(3):
        if _almacen_caido():   # sin el disco no se lee el progreso; se deja para la vuelta siguiente
            continue
        try:
            _actualizar(tid, bytes_hechos=int(medir()), bytes_total=total)
        except Exception:
            pass


def _tomar(tid: str, **campos) -> None:
    """El trabajador se queda con la fila. Si la cancelaron mientras esperaba, la suelta sin tocarla."""
    if not _actualizar(tid, solo_si=lambda fila: fila["estado"] not in FINALES_REGISTRO, **campos, **_yo()) \
            and any(t["id"] == tid for t in cola()):
        raise _TurnoCedido(tid)


def _procesar_local(t: dict) -> None:
    """«Activar» un modelo que ya está en la caché de HF de la raíz de datos (el volumen de datos): la misma cadena de alta que una descarga
    (probar con cada motor instalado y quedarse con el más rápido), sin bajar nada."""
    from . import alta
    tid, e = t["id"], t["entrada"]
    snapshot = e["ruta"]
    # Los packs reales de MTPLX traen `mtplx-pack.json` + `mtplx_runtime.json` (comprobado en el de Inkling);
    # `MTPLX_PACK_MANIFEST.json` es el nombre antiguo que busca mcode-catalogo.
    if any(os.path.isfile(os.path.join(snapshot, f)) for f in ("mtplx-pack.json", "MTPLX_PACK_MANIFEST.json")):
        formato = "mtplx"
    else:
        formato = "mlx" if e.get("formato") == "mlx" else "hf-safetensors"
    ya = _ya_dado_de_alta(e["repo"], os.path.basename(snapshot))
    if ya:
        raise ValueError(f"{e['repo']} ya está dado de alta como «{ya}»")
    origen = {"fuente": "cache-hf-local", "repo": e["repo"], "commit": os.path.basename(snapshot),
              "fecha": time.strftime("%F %T")}
    _tomar(tid, estado="probando", mensaje=idioma.texto("estado_probando_motores"))
    res = alta.dar_de_alta(e["repo"], os.path.basename(snapshot), snapshot, formato, {}, bool(e.get("vision")),
                           origen, al_progreso=lambda m: _actualizar(tid, mensaje=m), trabajo=tid)
    estado = {"ok": "hecho", "pendiente": "pendiente"}.get(res["estado"], "fallo")
    _actualizar(tid, estado=estado, mensaje=res["detalle"], ident=res.get("ident"))
    _log(f"{tid} {estado}: {res['detalle']}")


def _procesar(t: dict) -> None:
    from . import alta, civitai, hf, imagen
    tid = t["id"]
    if t["entrada"].get("origen") == "hf":
        # La cola puede reanudarse con un plan persistido: vuelve a pasar por la puerta común antes de reutilizarlo.
        _exigir_aceptacion_local(t["entrada"])
    rutas.exigir_nvme()
    if t["entrada"].get("origen") == "local":
        return _procesar_local(t)
    pin = t["entrada"].get("pin")   # Archivos y huellas fijados, comprobados antes del alta
    if pin:
        from . import aprovision_pesos
    _tomar(tid, estado="preparando", mensaje=idioma.texto("estado_leyendo_datos"), **({"estado_pin": None} if pin else {}))
    actualiza, mejora = t["entrada"].get("actualiza"), t["entrada"].get("mejora")
    plan = t.get("plan")   # un trabajador relanzado tras una pausa reutiliza el plan guardado
    if not isinstance(plan, dict) or not plan.get("sha"):
        if pin:
            plan = aprovision_pesos.plan_fijado(t["entrada"])
        else:
            plan = _preparar_actualizacion_hf(t["entrada"]) if (actualiza or mejora) and t["entrada"].get("origen") == "hf" \
                else preparar(t["entrada"])
        _actualizar(tid, plan=plan)
    if plan["origen"] == "hf":
        # La caché existe desde antes de la primera descarga: si luego falta es que alguien la quitó, no que sea nueva.
        os.makedirs(rutas.HF_HUB, exist_ok=True)
    _espacio(_por_bajar(plan), plan.get("destino"))
    parar = threading.Event()
    pausa = threading.Event()
    salir_pausa = threading.Event()
    from . import rangos
    limitador = rangos.con_tope(rutas.ajuste("descarga_limite_mib_s"))
    if plan["origen"] == "hf":
        token = credenciales.leer("hf")
        medir = lambda: hf.bytes_descargados(rutas.HF_HUB, plan["repo"])
        hilo = threading.Thread(target=_vigilar_progreso, daemon=True, args=(tid, medir, plan["bytes"], parar))
        _actualizar(tid, estado="descargando",
                    mensaje=idioma.texto("estado_descargando", que=plan["repo"]), bytes_total=plan["bytes"])
        hilo.start()
        vigilante = threading.Thread(target=_vigilar_pausa, daemon=True, args=(tid, pausa, parar, salir_pausa))
        vigilante.start()
        # Con el disco justo, la descarga se pausa en caliente y se reanuda sola cuando vuelve a haber sitio.
        de_espacio = threading.Thread(target=_vigilar_espacio, daemon=True,
                                      args=(tid, plan.get("destino") or rutas.HF_HUB, plan["bytes"], medir,
                                            pausa, parar, salir_pausa))
        de_espacio.start()
        try:
            exactos = _archivos_exactos(plan)
            while True:
                snapshot = hf.descargar(plan["repo"], plan["sha"], plan["plan"]["patrones"], token, rutas.HF_HUB,
                                        archivos=plan.get("archivos_info"), pickles=plan["plan"].get("pickles"),
                                        pausa=pausa, limitador=limitador, exactos=exactos)
                if snapshot != rangos.PAUSADO:
                    break
                # La pausa ya paró la red; se espera a que la persona reanude y se
                # vuelve a entrar por los mismos blobs, sin nueva confirmación.
                while pausa.is_set() and not parar.is_set():
                    _ceder_turno(tid)
                    time.sleep(0.5)
                if parar.is_set():   # la cancelaron en pausa: no se vuelve a entrar
                    raise _TurnoCedido(tid)
                _actualizar(tid, solo_si=lambda fila: fila["estado"] == "descargando",
                            mensaje=idioma.texto("cola_reanudada"))
            # Se pasa a «verificando» solo si nadie la pausó o la canceló en el último instante.
            while not _actualizar(tid, solo_si=lambda fila: fila["estado"] not in ("pausada", *FINALES_REGISTRO),
                                  estado="verificando", mensaje=idioma.texto("estado_verificando"),
                                  bytes_hechos=plan["bytes"]):
                actual = next((x for x in cola() if x["id"] == tid), None)
                if not actual:
                    break
                if actual["estado"] in FINALES_REGISTRO:
                    raise _TurnoCedido(tid)
                pausa.set()
                _ceder_turno(tid)
                time.sleep(0.2)
        finally:
            salir_pausa.set()
            parar.set()
            de_espacio.join(timeout=INTERVALO_ESPACIO + 1)
        if pin:
            aprovision_pesos.comprobar_hf(t["entrada"])
        info = hf.info_modelo(plan["repo"], plan["sha"], token)
        malos = hf.verificar(rutas.HF_HUB, plan["repo"], plan["sha"], info, esperados=plan["plan"]["archivos"])
        # Lista cerrada: además del Hub (que solo cubre los LFS), comprueba el SHA-256 del catálogo sobre el archivo
        # bajado. Así un no LFS con contenido distinto al fijado (o del que el Hub no da hash) no pasa nunca.
        malos += _verificar_catalogo(plan)
        if malos:
            raise RuntimeError("archivos que no coinciden: " + ", ".join(malos[:5]))
        from . import indice_instalados
        indice_instalados.anotar_hf(plan["repo"])   # explorar lo marca instalado al momento, sin listar la caché
        origen = {"fuente": "huggingface", "repo": plan["repo"], "commit": plan["sha"], "licencia": plan.get("licencia"),
                  "fecha": time.strftime("%F %T"), "archivos": plan["plan"]["archivos"]}
        clas = plan["clasificacion"]
        if actualiza:   # El mismo id, el mismo motor y el mismo contexto; si la prueba falla, la anterior
            _actualizar(tid, estado="probando", mensaje=idioma.texto("estado_probando_revision"))
            res = alta.actualizar(actualiza, plan["repo"], plan["sha"], snapshot, origen,
                                  al_progreso=lambda m: _actualizar(tid, mensaje=m), trabajo=tid)
        elif mejora:   # una pieza de un modelo que ya está: se prueba con él y se activa
            from . import mejoras_modelo
            _actualizar(tid, estado="probando", mensaje=idioma.texto("mejora_probando"))
            res = mejoras_modelo.aplicar(mejora["modelo_id"], mejora["clase"],
                                         os.path.join(snapshot, plan["plan"]["archivos"][0]),
                                         al_progreso=lambda m: _actualizar(tid, mensaje=m), trabajo=tid)
        elif clas["tipo"] == "imagen" and clas["formato"] == "componente-comfyui":
            res = _alta_componente(plan, snapshot)
        elif clas["formato"] == "pesos-motor":
            res = {"estado": "ok", "detalle": idioma.texto("detalle_pesos_motor", motor=clas.get("motor"),
                                                           cache=nombre_visible("de"))}
        elif clas["tipo"] == "audio" and clas["formato"] == "audio-mlx":
            # Voz y música; se quedan en la caché de HF de la raíz de datos, donde las carga mlx-audio sin red.
            res = {"estado": "ok", "detalle": idioma.texto("detalle_visible_cache", motor="mlx-audio",
                                                           cache=nombre_visible("de"))}
        elif clas["tipo"] == "embeddings" and clas["formato"] == "embeddings-mlx":
            # Se quedan en la caché de HF, de donde los carga su servicio.
            res = {"estado": "ok", "detalle": idioma.texto("detalle_visible_cache", motor=clas["motor"],
                                                           cache=nombre_visible("de"))}
        elif clas["tipo"] == "imagen" and clas["formato"] == "imagen-mflux":
            # Pesos de MFLUX por componentes; se quedan en la caché de HF de la raíz de datos, donde los busca MFLUX.
            res = {"estado": "ok", "detalle": idioma.texto("detalle_visible_cache", motor="MFLUX",
                                                           cache=nombre_visible("de"))}
        elif clas["tipo"] == "imagen":
            pesos = [r for r in plan["plan"]["archivos"] if r.endswith((".safetensors", ".gguf"))]
            if not pesos:
                raise RuntimeError("el repositorio no trae ningún archivo de pesos .safetensors o .gguf")
            tam = {a["ruta"]: a["tam"] for a in info["archivos"]}
            archivo = os.path.join(snapshot, max(pesos, key=lambda r: tam.get(r, 0)))
            if rutas.ajuste("imagen_alta_automatica"):
                _actualizar(tid, estado="probando", mensaje=idioma.texto("estado_probando_imagen"))
                res = imagen.dar_de_alta(archivo, origen, al_progreso=lambda m: _actualizar(tid, mensaje=m), trabajo=tid)
            else:
                enlace = imagen.enlazar_para_comfyui(archivo)
                res = {"estado": "ok", "detalle": idioma.texto("detalle_componente",
                                                               ruta=ruta_visible(os.path.dirname(enlace)))}
        else:
            _actualizar(tid, estado="probando", mensaje=idioma.texto("estado_probando_motores"))
            res = alta.dar_de_alta(plan["repo"], plan["sha"], snapshot, clas["formato"], plan["plan"], clas["vision"],
                                   origen, al_progreso=lambda m: _actualizar(tid, mensaje=m), trabajo=tid)
    else:
        token = credenciales.leer("civitai")
        archivo = plan["archivo"]
        if actualiza and os.path.lexists(plan["destino"]):
            # La versión nueva va JUNTO a la anterior, nunca encima (la anterior se borra solo con huella).
            raiz, ext = os.path.splitext(plan["destino"])
            plan["destino"] = f"{raiz}.v{plan['version']}{ext}"
        # La ruta final queda en la cola para que `plan ejecutar` (`trabajo estado`) informe del
        # archivo real.
        _actualizar(tid, estado="descargando",
                    mensaje=idioma.texto("estado_descargando", que=plan["nombre"]), bytes_total=plan["bytes"],
                    archivo_destino=plan["destino"])
        parte = plan["destino"] + ".part"
        hilo = threading.Thread(target=_vigilar_progreso, daemon=True,
                                args=(tid, lambda: os.path.getsize(parte) if os.path.exists(parte) else 0, plan["bytes"], parar))
        hilo.start()
        try:
            comprobar = (lambda r: aprovision_pesos.comprobar_civitai(t["entrada"], archivo, r)) if pin else None
            civitai.descargar(archivo["downloadUrl"], plan["destino"], archivo["hashes"]["SHA256"], token,
                              comprobar=comprobar)
        finally:
            parar.set()
        # Descargado y con su SHA-256 comprobado: el contador se cierra (se quedaba en la última muestra).
        _actualizar(tid, bytes_hechos=plan["bytes"])
        origen = {"fuente": "civitai", "version": plan["version"], "nombre": plan["nombre"], "tipo": plan["tipo"],
                  "base": plan["base"], "fecha": time.strftime("%F %T")}
        if actualiza:
            res = {"estado": "ok", "anterior": t["entrada"].get("anterior"),
                   "detalle": idioma.texto("detalle_civitai_actualiza",
                                           archivo=os.path.basename(plan["destino"]))}
        elif plan["tipo"] == "Checkpoint" and rutas.ajuste("imagen_alta_automatica"):
            _actualizar(tid, estado="probando", mensaje=idioma.texto("estado_probando_imagen"))
            res = imagen.dar_de_alta(plan["destino"], origen, al_progreso=lambda m: _actualizar(tid, mensaje=m),
                                     trabajo=tid)
        else:
            res = {"estado": "ok", "detalle": idioma.texto("detalle_civitai_guardado",
                                                           ruta=ruta_visible(os.path.dirname(plan["destino"])))}
    estado = {"ok": "hecho", "pendiente": "pendiente", "aplazada": "pendiente"}.get(res["estado"], "fallo")
    extra = {"revertido": bool(res.get("revertido")), "anterior": res.get("anterior")} if actualiza else {}
    if res.get("memoria_gib"):
        extra["memoria_gib"] = res["memoria_gib"]
    _actualizar(tid, estado=estado, mensaje=res["detalle"], ident=res.get("ident"), **extra)
    _log(f"{tid} {estado}: {res['detalle']}")


def _preparar_actualizacion_hf(entrada: dict) -> dict:
    """Los MISMOS archivos que hay instalados, en la revisión nueva (ni otra cuantización ni archivos de más). Si la
    revisión nueva ya no tiene alguno de los pesos instalados, no se actualiza."""
    _exigir_aceptacion_local(entrada)
    from . import hf
    token = credenciales.leer("hf")
    info = hf.info_modelo(entrada["repo"], entrada["revision"], token)
    if info["sha"] != entrada["revision"]:
        raise RuntimeError("la revisión del Hub no es la del plan; vuelve a prepararlo")
    tam = {a["ruta"]: a for a in info["archivos"]}
    fijos = [r for r in entrada.get("archivos_fijos") or [] if isinstance(r, str)]
    for r in fijos:
        hf._validar_ruta(r)
    faltan = [r for r in fijos if r not in tam]
    if not fijos or [r for r in faltan if r.endswith((".safetensors", ".gguf"))]:
        raise RuntimeError("la revisión nueva ya no trae los mismos pesos: " + ", ".join(faltan[:5]))
    fijos = [r for r in fijos if r in tam]
    plan = {"patrones": [hf._patron_literal(r) for r in fijos], "archivos": fijos,
            "bytes": sum(int(tam[r].get("tam") or 0) for r in fijos),
            "gguf": next((r for r in fijos if r.endswith(".gguf") and "mmproj" not in r.lower()), None),
            "mmproj": next((r for r in fijos if "mmproj" in r.lower()), None), "cuantizacion": None}
    return {"origen": "hf", "repo": info["repo"], "sha": info["sha"], "clasificacion": hf.clasificar(info),
            "plan": plan, "archivos_info": [tam[r] for r in fijos], "bytes": plan["bytes"], "destino": rutas.HF_HUB,
            "licencia": info.get("licencia"), "licencia_fuente": info.get("licencia_fuente"),
            "gated": info.get("gated"), "con_token": bool(token), "config": dict(info.get("config") or {})}


def trabajar() -> int:
    """Procesa la cola de uno en uno. Un solo trabajador a la vez (cerrojo). Si se va el disco de la cola o el de los
    modelos, termina sin dar nada por fallido: el vigilante lo relanza cuando el disco vuelve (`revisar`)."""
    from . import alta
    if causa := rutas.volumen_caido(COLA):
        _log(causa)
        return 0
    os.makedirs(os.path.dirname(COLA), exist_ok=True)
    with util.cerrojo(COLA + ".lock", no_bloqueante=True, plazo_s=0.05) as cerrojo:
        if not cerrojo.adquirido:
            return 0   # ya hay un trabajador
        while True:
            try:
                pendiente = next((t for t in cola() if t["estado"] == "en cola"), None)
            except rutas.VolumenCaido as e:
                _log(str(e))
                return 0
            if not pendiente:
                return 0
            try:
                _procesar(pendiente)
            except _TurnoCedido:
                continue
            except Exception as e:   # el motivo va al menú, nunca un secreto (no se incluyen cabeceras)
                if causa := rutas.volumen_caido(COLA):
                    _log(f"{pendiente['id']} en espera: {causa}")
                    return 0
                if causa := _almacen_caido():
                    pin = {"estado_pin": "bloqueado"} if pendiente["entrada"].get("pin") else {}
                    _actualizar(pendiente["id"], estado="en cola", mensaje=causa, **pin)
                    _log(f"{pendiente['id']} en espera: {causa} ({e})")
                    return 0
                if pendiente["entrada"].get("origen") == "hf" and _error_sin_espacio(e):
                    # Si a la vez la pausó o la canceló la persona, se queda como ella la dejó.
                    if _actualizar(pendiente["id"], solo_si=lambda fila: fila["estado"] in ACTIVOS, estado="pausada",
                                   motivo_pausa="espacio", pid=None, inicio=None,
                                   mensaje=idioma.texto("cola_pausada_espacio")):
                        _log(f"{pendiente['id']} en pausa: falta espacio en el destino ({e})")
                    else:
                        _actualizar(pendiente["id"], solo_si=lambda fila: fila["estado"] == "pausada", pid=None, inicio=None)
                    continue
                extra = {}
                if pendiente["entrada"].get("pin"):
                    from . import aprovision_pesos   # la fila releída trae el plan que guardó el trabajo
                    fila = next((t for t in cola() if t["id"] == pendiente["id"]), pendiente)
                    extra = aprovision_pesos.al_fallar(fila, e)
                if isinstance(e, alta.NoCabe):
                    extra["causa"] = "no_cabe"
                repo = str((pendiente.get("entrada") or {}).get("repo") or "")
                fila = next((t for t in cola() if t["id"] == pendiente["id"]), pendiente)
                mensaje = _mensaje_gated(repo, fila.get("plan"), e) or str(e)
                _actualizar(pendiente["id"], estado="fallo", mensaje=mensaje[:300], **extra)
                _log(f"{pendiente['id']} fallo: {mensaje}")
